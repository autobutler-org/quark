// Package collectionutil is rule-based photo collections (#3570): an album whose photos are chosen by rules over
// what Quark already knows about each file, rather than picked by hand. The rules read where a file is, its name and
// type, its dates, whether the account starred it and which of its own tags it carries (#4541); never what the picture
// shows. A collection holds no album items:
// its members are worked out each time it is listed, so no file is copied or moved. The account can take a photo out
// of a collection by hand (an exclusion), and can convert the collection into an ordinary album, which pins its
// members as album items.
//
// The two presets, Screenshots and Documents, are collections like any other, with rules the account can see and
// edit. Their file-name and folder clues are here so that other features looking for screenshots (#3500, #4178) read
// the same ones.
package collectionutil

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"net/http"
	"path"
	"slices"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/albumutil"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// How a collection combines its rules: a photo has to pass every one
// (MatchAll, also the empty string), or any one (MatchAny).
const (
	MatchAll = "all"
	MatchAny = "any"
)

// The dates a DateRule reads. DateTaken is the capture date from the photo's
// headers, and the date added for a photo whose capture date is not known.
const (
	DateTaken = "taken"
	DateAdded = "added"
)

// DateLayout is how a DateRule writes a day.
const DateLayout = "2006-01-02"

// The presets an account can start a collection from. Each is also the
// album's smart_type, so an account has at most one of each.
const (
	PresetScreenshots = "screenshots"
	PresetDocuments   = "documents"
)

// MaxRuleValues caps the entries in each list of a Rules, and
// MaxRuleValueBytes the length of each, so an album's rules stay small.
// Folders are capped by photoutil.MaxFolderRules.
const (
	MaxRuleValues     = 50
	MaxRuleValueBytes = 256
)

var (
	// ErrInvalidRules reports rules Validate refuses.
	ErrInvalidRules error = serverutil.NewHttpError(http.StatusBadRequest, "invalid collection rules")
	// ErrNotCollection reports an album that is not a rule-based collection,
	// or not the caller's.
	ErrNotCollection error = serverutil.NewHttpError(http.StatusNotFound, "album is not a collection")
	// ErrUnknownPreset reports a preset name Quark does not have.
	ErrUnknownPreset error = serverutil.NewHttpError(http.StatusBadRequest, "unknown collection preset")
)

// Rules choose a collection's photos. Every rule is optional, but a
// collection has at least one. Inside one rule a photo needs to match one of
// its values; across rules, Match decides.
type Rules struct {
	// Match is MatchAll (also empty) or MatchAny.
	Match string `json:"match,omitempty"`
	// Dates keeps the photos taken, or added, in a range of days.
	Dates *DateRule `json:"dates,omitempty"`
	// Folders keeps what is in one of these folders, or beneath it. A rule
	// with an empty path is the whole device.
	Folders []photoutil.FolderRule `json:"folders,omitempty"`
	// FolderNames keeps what sits in a folder with one of these names, at any
	// depth on any device, ignoring case: "Screenshots" matches
	// DCIM/Screenshots and Pictures/screenshots/2024.
	FolderNames []string `json:"folderNames,omitempty"`
	// Favorites keeps only the account's favorites.
	Favorites bool `json:"favorites,omitempty"`
	// FileTypes keeps the files with one of these extensions, lowercase and
	// without the dot: "png", "heic".
	FileTypes []string `json:"fileTypes,omitempty"`
	// NamePatterns keeps the files whose name matches one of these, ignoring
	// case. A pattern with *, ? or [ is a glob over the whole name
	// ("Screenshot*"); any other matches a name that contains it.
	NamePatterns []string `json:"namePatterns,omitempty"`
	// Tags keeps the photos carrying one of these of the account's own tags
	// (#4541), by tag id, so a renamed tag stays in the rule and a deleted one
	// matches nothing. Saving the rules drops an id that is not the account's.
	Tags []int64 `json:"tags,omitempty"`
}

// DateRule is a range of days, each end inclusive and optional. Days are UTC.
type DateRule struct {
	// Field is DateTaken or DateAdded.
	Field string `json:"field"`
	// From and To are days in DateLayout; an empty one leaves that end open.
	From string `json:"from,omitempty"`
	To   string `json:"to,omitempty"`
}

// Normalize writes the rules the way Validate and the matcher compare them:
// values trimmed, file types lowercase without a dot, folders cleaned, and
// blanks and repeats dropped.
func (r *Rules) Normalize() {
	r.Match = strings.ToLower(strings.TrimSpace(r.Match))
	if r.Match == MatchAll {
		r.Match = ""
	}
	if r.Dates != nil {
		r.Dates.Field = strings.ToLower(strings.TrimSpace(r.Dates.Field))
		r.Dates.From = strings.TrimSpace(r.Dates.From)
		r.Dates.To = strings.TrimSpace(r.Dates.To)
		if r.Dates.From == "" && r.Dates.To == "" {
			r.Dates = nil
		}
	}
	folders := photoutil.FolderFilter{Folders: r.Folders}
	folders.Normalize()
	r.Folders = compactFolders(folders.Folders)
	r.FolderNames = cleanValues(r.FolderNames, strings.TrimSpace)
	r.FileTypes = cleanValues(r.FileTypes, func(t string) string {
		return strings.ToLower(strings.TrimPrefix(strings.TrimSpace(t), "."))
	})
	r.NamePatterns = cleanValues(r.NamePatterns, strings.TrimSpace)
	r.Tags = slices.DeleteFunc(slices.Compact(slices.Sorted(slices.Values(r.Tags))), func(id int64) bool { return id <= 0 })
}

// Validate refuses rules a collection cannot hold, wrapping ErrInvalidRules
// with the reason. It expects Normalize to have run.
func (r Rules) Validate() error {
	if r.Match != "" && r.Match != MatchAll && r.Match != MatchAny {
		return fmt.Errorf("%w: unknown match %q", ErrInvalidRules, r.Match)
	}
	if r.Dates == nil && len(r.Folders) == 0 && len(r.FolderNames) == 0 && !r.Favorites &&
		len(r.FileTypes) == 0 && len(r.NamePatterns) == 0 && len(r.Tags) == 0 {
		return fmt.Errorf("%w: a collection needs at least one rule", ErrInvalidRules)
	}
	if r.Dates != nil {
		if err := r.Dates.validate(); err != nil {
			return err
		}
	}
	folders := photoutil.FolderFilter{Mode: photoutil.FolderModeInclude, Folders: r.Folders}
	if err := folders.Validate(); err != nil {
		return fmt.Errorf("%w: %w", ErrInvalidRules, err)
	}
	if len(r.Tags) > MaxRuleValues {
		return fmt.Errorf("%w: more than %d tags", ErrInvalidRules, MaxRuleValues)
	}
	for name, values := range map[string][]string{
		"folder names": r.FolderNames, "file types": r.FileTypes, "name patterns": r.NamePatterns,
	} {
		if len(values) > MaxRuleValues {
			return fmt.Errorf("%w: more than %d %s", ErrInvalidRules, MaxRuleValues, name)
		}
		for _, v := range values {
			if len(v) > MaxRuleValueBytes {
				return fmt.Errorf("%w: one of the %s is longer than %d bytes", ErrInvalidRules, name, MaxRuleValueBytes)
			}
		}
	}
	for _, name := range r.FolderNames {
		if strings.Contains(name, "/") {
			return fmt.Errorf("%w: folder name %q has a /", ErrInvalidRules, name)
		}
		if name == "." || name == ".." {
			return fmt.Errorf("%w: folder name %q is not a folder name", ErrInvalidRules, name)
		}
	}
	for _, t := range r.FileTypes {
		if strings.ContainsAny(t, "/. ") {
			return fmt.Errorf("%w: file type %q is not an extension", ErrInvalidRules, t)
		}
	}
	for _, p := range r.NamePatterns {
		if _, err := path.Match(p, ""); err != nil {
			return fmt.Errorf("%w: name pattern %q is not a pattern", ErrInvalidRules, p)
		}
	}
	return nil
}

// Decode reads an album's rules column. It answers nil for an ordinary
// album, and an error for rules it cannot read.
func Decode(raw sql.NullString) (*Rules, error) {
	if !raw.Valid {
		return nil, nil
	}
	var rules Rules
	if err := json.Unmarshal([]byte(raw.String), &rules); err != nil {
		return nil, fmt.Errorf("read collection rules: %w", err)
	}
	return &rules, nil
}

// Preset is a collection Quark offers ready-made.
type Preset struct {
	// SmartType is the preset's name, and the album's smart_type.
	SmartType string
	// Name is what the album is called when the account starts it.
	Name string
	// Rules are where it starts; the account can change them.
	Rules Rules
}

// Screenshot clues, read from the file and where it is, never from the
// picture: phones and computers name a screenshot "Screenshot_…" or "Screen
// Shot …", and Android files them in a Screenshots folder.
var (
	ScreenshotNamePatterns = []string{"Screenshot*", "Screen Shot*", "Screen_Shot*"}
	ScreenshotFolderNames  = []string{"Screenshots", "Screen Shots"}
)

// Document clues: the folders scans and receipts are usually filed in, and
// the names scanning apps give their pictures.
var (
	DocumentFolderNames  = []string{"Documents", "Scans", "Receipts"}
	DocumentNamePatterns = []string{"Scan_*", "Scan *", "CamScanner*"}
)

// Presets are the collections Quark offers ready-made, in the order the app
// lists them.
func Presets() []Preset {
	return []Preset{
		{SmartType: PresetScreenshots, Name: "Screenshots", Rules: Rules{
			Match:        MatchAny,
			NamePatterns: slices.Clone(ScreenshotNamePatterns),
			FolderNames:  slices.Clone(ScreenshotFolderNames),
		}},
		{SmartType: PresetDocuments, Name: "Documents", Rules: Rules{
			Match:        MatchAny,
			FolderNames:  slices.Clone(DocumentFolderNames),
			NamePatterns: slices.Clone(DocumentNamePatterns),
		}},
	}
}

// Photo is what the matcher reads about one file: values already known, so
// it never opens a file.
type Photo struct {
	// Serial is the file's device, empty for the internal drive.
	Serial string
	// RelPath is the file's path on that device.
	RelPath string
	// Added is when the file arrived (its modification time), and Taken its
	// capture date, zero when not known.
	Added time.Time
	Taken time.Time
	// Favorite is whether the account starred it.
	Favorite bool
	// Tags are the ids of the account's own tags on it.
	Tags []int64
}

// Matcher answers whether a photo belongs to a collection. Build one with
// NewMatcher.
type Matcher struct {
	any        bool
	conditions []func(Photo) bool
}

// NewMatcher compiles rules for Matches. Rules with no rule in them match
// nothing.
func NewMatcher(rules Rules) Matcher {
	return Matcher{any: rules.Match == MatchAny, conditions: conditions(rules)}
}

// Matches reports whether photo belongs to the collection.
func (m Matcher) Matches(photo Photo) bool {
	if len(m.conditions) == 0 {
		return false
	}
	for _, condition := range m.conditions {
		if condition(photo) == m.any {
			return m.any
		}
	}
	return !m.any
}

// CreateParams starts a collection, from rules the account wrote or from a
// preset.
type CreateParams struct {
	Ctx     context.Context
	Queries db.Querier
	// UserID owns the collection.
	UserID int64
	// Preset, when set, starts the collection from that preset, and Name and
	// Rules are ignored. Starting a preset the account already has answers
	// the one it has.
	Preset string
	// Name and Rules make a collection of the account's own.
	Name  string
	Rules Rules
	// ParentID is the ordinary album the collection sits in; invalid for the
	// top level.
	ParentID sql.NullInt64
}

// CreateResult is the collection.
type CreateResult struct {
	Album db.PhotoAlbum
	// Existed is true when the preset was already started, and Album is that
	// one.
	Existed bool
}

// Create starts a collection. Its name follows the rules an album's does
// (albumutil.ErrNameHasSlash, albumutil.ErrNameConflict), and its rules
// Validate's.
func Create(params CreateParams) (CreateResult, error) {
	name, rules, smartType := params.Name, params.Rules, sql.NullString{}
	if params.Preset != "" {
		preset, ok := presetFor(params.Preset)
		if !ok {
			return CreateResult{}, fmt.Errorf("%w: %q", ErrUnknownPreset, params.Preset)
		}
		existing, err := params.Queries.GetAlbumBySmartType(params.Ctx, db.GetAlbumBySmartTypeParams{
			UserID: params.UserID, SmartType: sql.NullString{String: preset.SmartType, Valid: true},
		})
		if err == nil {
			return CreateResult{Album: existing, Existed: true}, nil
		}
		if !errors.Is(err, sql.ErrNoRows) {
			return CreateResult{}, err
		}
		name, rules, smartType = preset.Name, preset.Rules, sql.NullString{String: preset.SmartType, Valid: true}
	}
	encoded, err := encode(params.Ctx, params.Queries, params.UserID, rules)
	if err != nil {
		return CreateResult{}, err
	}
	created, err := albumutil.CreateAlbum(params.Ctx, albumutil.CreateAlbumParams{
		Queries:   params.Queries,
		UserID:    params.UserID,
		Name:      strings.TrimSpace(name),
		ParentID:  params.ParentID,
		Rules:     encoded,
		SmartType: smartType,
	})
	if err != nil {
		if smartType.Valid && errors.Is(err, albumutil.ErrNameConflict) {
			existing, lookupErr := params.Queries.GetAlbumBySmartType(params.Ctx, db.GetAlbumBySmartTypeParams{
				UserID: params.UserID, SmartType: smartType,
			})
			if lookupErr == nil {
				return CreateResult{Album: existing, Existed: true}, nil
			}
			if !errors.Is(lookupErr, sql.ErrNoRows) {
				return CreateResult{}, lookupErr
			}
		}
		return CreateResult{}, err
	}
	return CreateResult{Album: created.Album}, nil
}

// SetRulesParams replaces one collection's rules.
type SetRulesParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
	AlbumID int64
	Rules   Rules
}

// SetRulesResult is the collection with its new rules.
type SetRulesResult struct {
	Album db.PhotoAlbum
}

// SetRules replaces a collection's rules. ErrNotCollection for an ordinary
// album, or one that is not the caller's.
func SetRules(params SetRulesParams) (SetRulesResult, error) {
	encoded, err := encode(params.Ctx, params.Queries, params.UserID, params.Rules)
	if err != nil {
		return SetRulesResult{}, err
	}
	album, err := params.Queries.SetAlbumRules(params.Ctx, db.SetAlbumRulesParams{
		Rules: encoded, ID: params.AlbumID, UserID: params.UserID,
	})
	if errors.Is(err, sql.ErrNoRows) {
		return SetRulesResult{}, ErrNotCollection
	}
	if err != nil {
		return SetRulesResult{}, err
	}
	return SetRulesResult{Album: album}, nil
}

// ListParams lists one collection's photos.
type ListParams struct {
	Ctx      context.Context
	Queries  db.Querier
	Registry vfs.Registry
	// Index answers from memory when one is built; nil walks the VFS.
	Index *indexutil.FileIndex
	// Access leaves out what the caller cannot open, so it is never listed
	// or counted.
	Access accessutil.Access
	// Visibility leaves out the caller's archived and private photos, as the
	// library does (#3499).
	Visibility visibilityutil.View
	// Album is the collection, already loaded for the caller.
	Album db.PhotoAlbum
	// Sort and Order are photoutil's; Offset and Limit page the result.
	Sort   string
	Order  string
	Offset int
	Limit  int
	// Stacks marks RAW+JPEG pairs and bursts, as the library does (#4184).
	Stacks bool
	// Query keeps the photos whose file name contains it, ignoring case.
	Query string
	// Keep, when set, narrows the collection further after its rules: the
	// caller's tag and favorite filters (#4551).
	Keep func(serial, relPath string) bool
}

// ListResult is a page of the collection, and how many photos it holds.
type ListResult struct {
	Photos []photoutil.PhotoSummary
	Total  int
}

// List works out a collection's photos: every photo of the library, videos
// included, that the caller can open and the rules keep, less the
// exclusions. ErrNotCollection for an ordinary album.
func List(params ListParams) (ListResult, error) {
	rules, err := Decode(params.Album.Rules)
	if err != nil {
		return ListResult{}, err
	}
	if rules == nil {
		return ListResult{}, ErrNotCollection
	}
	keep, err := keeper(params, *rules)
	if err != nil {
		return ListResult{}, err
	}
	if params.Keep != nil {
		rulesKeep := keep
		keep = func(p photoutil.PhotoSummary) bool { return rulesKeep(p) && params.Keep(p.Serial, p.RelPath) }
	}
	listed, err := photoutil.ListPhotos(photoutil.ListPhotosParams{
		Ctx:           params.Ctx,
		Registry:      params.Registry,
		Access:        params.Access,
		Sort:          params.Sort,
		Order:         params.Order,
		Queries:       params.Queries,
		Query:         params.Query,
		Offset:        params.Offset,
		Limit:         params.Limit,
		Index:         params.Index,
		IncludeVideos: true,
		Visibility:    params.Visibility,
		Collection:    visibilityutil.CollectionLibrary,
		Stacks:        params.Stacks,
		Keep:          keep,
		SkipDurations: true,
	})
	if err != nil {
		return ListResult{}, err
	}
	return ListResult{Photos: listed.Photos, Total: listed.Total}, nil
}

// ExclusionParams names one photo of one collection. The caller has already
// checked the collection is theirs.
type ExclusionParams struct {
	Ctx          context.Context
	Queries      db.Querier
	AlbumID      int64
	DeviceSerial string
	RelPath      string
}

// Exclude takes a photo out of a collection whatever its rules say. Taking
// out a photo already out changes nothing.
func Exclude(params ExclusionParams) error {
	return params.Queries.AddAlbumExclusion(params.Ctx, db.AddAlbumExclusionParams{
		AlbumID: params.AlbumID, DeviceSerial: params.DeviceSerial, RelPath: accessutil.Canonical(params.RelPath),
	})
}

// Restore undoes Exclude: the photo is in the collection again when its
// rules keep it.
func Restore(params ExclusionParams) error {
	return params.Queries.RemoveAlbumExclusion(params.Ctx, db.RemoveAlbumExclusionParams{
		AlbumID: params.AlbumID, DeviceSerial: params.DeviceSerial, RelPath: accessutil.Canonical(params.RelPath),
	})
}

// ListExclusionsParams lists the photos taken out of one collection.
type ListExclusionsParams struct {
	Ctx     context.Context
	Queries db.Querier
	// Access leaves out what the caller cannot open.
	Access accessutil.Access
	// Visibility leaves out the caller's archived and private photos, as the
	// collection listing does (#3499).
	Visibility visibilityutil.View
	AlbumID    int64
}

// ListExclusionsResult is the exclusions, most recent first.
type ListExclusionsResult struct {
	Exclusions []db.PhotoAlbumExclusion
}

// ListExclusions lists the photos taken out of a collection that the caller
// can still open and see in their library.
func ListExclusions(params ListExclusionsParams) (ListExclusionsResult, error) {
	rows, err := params.Queries.ListAlbumExclusions(params.Ctx, params.AlbumID)
	if err != nil {
		return ListExclusionsResult{}, err
	}
	rows = slices.DeleteFunc(rows, func(row db.PhotoAlbumExclusion) bool {
		return !params.Access.Check(row.DeviceSerial, row.RelPath, accessutil.Read).Readable ||
			!params.Visibility.InLibrary(row.DeviceSerial, row.RelPath)
	})
	return ListExclusionsResult{Exclusions: rows}, nil
}

// ConvertParams makes one collection an ordinary album.
type ConvertParams struct {
	ListParams
	// DB runs the conversion in one transaction.
	DB *sql.DB
}

// ConvertResult is the album, and how many photos were pinned into it.
type ConvertResult struct {
	Album  db.PhotoAlbum
	Pinned int
}

// Convert makes a collection an ordinary album holding the photos it holds
// now, as album items: its rules and exclusions go, and later photos that
// would have matched stay out. Only photos the caller can open are pinned.
// ErrNotCollection for an ordinary album.
func Convert(params ConvertParams) (ConvertResult, error) {
	list := params.ListParams
	list.Offset, list.Limit, list.Stacks = 0, math.MaxInt, false
	members, err := List(list)
	if err != nil {
		return ConvertResult{}, err
	}
	var album db.PhotoAlbum
	err = db.InTx(params.Ctx, params.DB, func(q db.Querier) error {
		var err error
		album, err = q.ConvertCollectionToAlbum(params.Ctx, db.ConvertCollectionToAlbumParams{
			ID: params.Album.ID, UserID: params.Album.UserID.Int64,
		})
		if errors.Is(err, sql.ErrNoRows) {
			return ErrNotCollection
		}
		if err != nil {
			return err
		}
		if err := q.DeleteAlbumExclusions(params.Ctx, album.ID); err != nil {
			return err
		}
		for _, photo := range members.Photos {
			if _, err := q.AddPhotoToAlbum(params.Ctx, db.AddPhotoToAlbumParams{
				AlbumID: album.ID, DeviceSerial: photo.Serial, RelPath: photo.RelPath,
			}); err != nil {
				return err
			}
		}
		return nil
	})
	if err != nil {
		return ConvertResult{}, err
	}
	return ConvertResult{Album: album, Pinned: len(members.Photos)}, nil
}
