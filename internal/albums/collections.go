package albums

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/indexutil"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"log"
	"math"
	"net/http"
	"path"
	"slices"
	"strings"
	"time"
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
	// PresetToDo is the To-Do collection (#978): the photos that reached the
	// account by an automatic import inside its review window. Quark makes it
	// once a photo arrives that way; the account cannot start, rename, move,
	// delete or convert it, only change its rules and take photos out.
	PresetToDo = "todo"
)

// DefaultReviewDays is how long a photo stays in a new To-Do collection.
// MaxReviewDays bounds the review window an ImportedRule may set.
const (
	DefaultReviewDays = 30
	MaxReviewDays     = 3650
)

// MaxRuleValues caps the entries in each list of a Rules, and
// MaxRuleValueBytes the length of each, so an album's rules stay small.
// Folders are capped by photoutil.MaxFolderRules.
const (
	MaxRuleValues     = 50
	MaxRuleValueBytes = 256
)

// Bounds on a DimensionsRule: a side up to MaxRuleDimension pixels, an
// aspect between 1:MaxRuleAspect and MaxRuleAspect:1, and a tolerance up to
// MaxAspectTolerance of the aspect.
const (
	MaxRuleDimension   = 1000000
	MaxRuleAspect      = 100.0
	MaxAspectTolerance = 0.5
)

// aspectSlack widens every aspect rule by this fraction of its aspect, so a
// rule of exactly 9:19.5 still keeps a 1170 × 2532 screenshot (0.4621, not
// 0.4615): phones round their screens to whole pixels.
const aspectSlack = 0.005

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
	Folders []photos.FolderRule `json:"folders,omitempty"`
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
	// Dimensions keeps the photos of a size and shape (#4540).
	Dimensions *DimensionsRule `json:"dimensions,omitempty"`
	// Imported keeps the photos that reached the account by an automatic
	// import, a phone backing up or a Google Photos import, inside a review
	// window (#978).
	Imported *ImportedRule `json:"imported,omitempty"`
}

// ImportedRule keeps the photos that reached the collection's owner by an
// automatic import (#978), read from photo_imports. A photo another account
// imported, or one uploaded by hand, never matches.
type ImportedRule struct {
	// Days is the review window: a photo matches for this many days after it
	// arrived. Zero keeps it for good.
	Days int `json:"days,omitempty"`
}

// DimensionsRule keeps the photos of a size and shape (#4540), read from the
// upright width and height the library index stores from each file's
// headers (photo_hashes). Every field is optional and zero leaves it open,
// but a rule sets at least one. A photo whose size is not known yet, because
// the index has not read it or its headers give none, does not match.
type DimensionsRule struct {
	// MinWidth and MaxWidth bound the upright width in pixels, each end
	// inclusive.
	MinWidth int `json:"minWidth,omitempty"`
	MaxWidth int `json:"maxWidth,omitempty"`
	// MinHeight and MaxHeight bound the upright height in pixels, each end
	// inclusive.
	MinHeight int `json:"minHeight,omitempty"`
	MaxHeight int `json:"maxHeight,omitempty"`
	// Aspect is the shape, upright width over height: 1 is square, under 1
	// taller than wide (a phone screenshot is about 0.46). Zero is any shape.
	Aspect float64 `json:"aspect,omitempty"`
	// AspectTolerance is how far a photo's shape may be from Aspect, as a
	// fraction of it: 0.1 keeps shapes within 10%. It needs an Aspect.
	AspectTolerance float64 `json:"aspectTolerance,omitempty"`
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
	folders := photos.FolderFilter{Folders: r.Folders}
	folders.Normalize()
	r.Folders = compactFolders(folders.Folders)
	r.FolderNames = cleanValues(r.FolderNames, strings.TrimSpace)
	r.FileTypes = cleanValues(r.FileTypes, func(t string) string {
		return strings.ToLower(strings.TrimPrefix(strings.TrimSpace(t), "."))
	})
	r.NamePatterns = cleanValues(r.NamePatterns, strings.TrimSpace)
	r.Tags = slices.DeleteFunc(slices.Compact(slices.Sorted(slices.Values(r.Tags))), func(id int64) bool { return id <= 0 })
	if r.Dimensions != nil && *r.Dimensions == (DimensionsRule{}) {
		r.Dimensions = nil
	}
}

// Validate refuses rules a collection cannot hold, wrapping ErrInvalidRules
// with the reason. It expects Normalize to have run.
func (r Rules) Validate() error {
	if r.Match != "" && r.Match != MatchAll && r.Match != MatchAny {
		return fmt.Errorf("%w: unknown match %q", ErrInvalidRules, r.Match)
	}
	if r.Dates == nil && len(r.Folders) == 0 && len(r.FolderNames) == 0 && !r.Favorites &&
		len(r.FileTypes) == 0 && len(r.NamePatterns) == 0 && len(r.Tags) == 0 && r.Dimensions == nil &&
		r.Imported == nil {
		return fmt.Errorf("%w: a collection needs at least one rule", ErrInvalidRules)
	}
	if r.Dates != nil {
		if err := r.Dates.validate(); err != nil {
			return err
		}
	}
	if r.Dimensions != nil {
		if err := r.Dimensions.validate(); err != nil {
			return err
		}
	}
	if r.Imported != nil && (r.Imported.Days < 0 || r.Imported.Days > MaxReviewDays) {
		return fmt.Errorf("%w: review window %d is not between 0 and %d days", ErrInvalidRules, r.Imported.Days, MaxReviewDays)
	}
	folders := photos.FolderFilter{Mode: photos.FolderModeInclude, Folders: r.Folders}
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
			NamePatterns: slices.Clone(photos.ScreenshotNamePatterns),
			FolderNames:  slices.Clone(photos.ScreenshotFolderNames),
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
	// Width and Height are its upright size in pixels, zero when not known.
	Width, Height int
	// Imported is when an automatic import brought it to the collection's
	// owner, zero for a photo that did not arrive that way.
	Imported time.Time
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
	created, err := CreateAlbum(params.Ctx, CreateAlbumParams{
		Queries:   params.Queries,
		UserID:    params.UserID,
		Name:      strings.TrimSpace(name),
		ParentID:  params.ParentID,
		Rules:     encoded,
		SmartType: smartType,
	})
	if err != nil {
		if smartType.Valid && errors.Is(err, ErrNameConflict) {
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
	Photos []photos.PhotoSummary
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
		keep = func(p photos.PhotoSummary) bool { return rulesKeep(p) && params.Keep(p.Serial, p.RelPath) }
	}
	listed, err := photos.ListPhotos(photos.ListPhotosParams{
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

// since is the earliest arrival the rule keeps at now: the zero time when it
// keeps photos for good.
func (r ImportedRule) since(now time.Time) time.Time {
	if r.Days <= 0 {
		return time.Time{}
	}
	return now.AddDate(0, 0, -r.Days)
}

// validate refuses a size or shape no photo can have, wrapping
// ErrInvalidRules with the reason.
func (d DimensionsRule) validate() error {
	for _, side := range []struct {
		name  string
		value int
	}{
		{"minimum width", d.MinWidth}, {"maximum width", d.MaxWidth},
		{"minimum height", d.MinHeight}, {"maximum height", d.MaxHeight},
	} {
		if side.value < 0 || side.value > MaxRuleDimension {
			return fmt.Errorf("%w: %s %d is not between 0 and %d pixels", ErrInvalidRules, side.name, side.value, MaxRuleDimension)
		}
	}
	if d.MaxWidth != 0 && d.MinWidth > d.MaxWidth {
		return fmt.Errorf("%w: minimum width is above the maximum", ErrInvalidRules)
	}
	if d.MaxHeight != 0 && d.MinHeight > d.MaxHeight {
		return fmt.Errorf("%w: minimum height is above the maximum", ErrInvalidRules)
	}
	if d.Aspect != 0 && !(d.Aspect >= 1/MaxRuleAspect && d.Aspect <= MaxRuleAspect) {
		return fmt.Errorf("%w: aspect %g is not between 1:%g and %g:1", ErrInvalidRules, d.Aspect, MaxRuleAspect, MaxRuleAspect)
	}
	if !(d.AspectTolerance >= 0 && d.AspectTolerance <= MaxAspectTolerance) {
		return fmt.Errorf("%w: aspect tolerance %g is not between 0 and %g", ErrInvalidRules, d.AspectTolerance, MaxAspectTolerance)
	}
	if d.AspectTolerance != 0 && d.Aspect == 0 {
		return fmt.Errorf("%w: an aspect tolerance needs an aspect", ErrInvalidRules)
	}
	return nil
}

// matches reports whether a photo of upright width × height is in the
// rule's bounds and, when it has one, near its shape. An unknown size,
// either side zero, never matches.
func (d DimensionsRule) matches(width, height int) bool {
	if width <= 0 || height <= 0 {
		return false
	}
	within := func(v, low, high int) bool { return v >= low && (high == 0 || v <= high) }
	if !within(width, d.MinWidth, d.MaxWidth) || !within(height, d.MinHeight, d.MaxHeight) {
		return false
	}
	if d.Aspect == 0 {
		return true
	}
	return math.Abs(float64(width)/float64(height)-d.Aspect) <= d.Aspect*(d.AspectTolerance+aspectSlack)
}

// validate refuses a date range Quark cannot read.
func (d DateRule) validate() error {
	if d.Field != DateTaken && d.Field != DateAdded {
		return fmt.Errorf("%w: unknown date %q", ErrInvalidRules, d.Field)
	}
	from, to, err := d.bounds()
	if err != nil {
		return err
	}
	if !from.IsZero() && !to.IsZero() && !from.Before(to) {
		return fmt.Errorf("%w: the range starts after it ends", ErrInvalidRules)
	}
	return nil
}

// bounds is the range as [from, to): from the start of From to the end of
// To, zero for an open end.
func (d DateRule) bounds() (from, to time.Time, err error) {
	if d.From != "" {
		if from, err = time.Parse(DateLayout, d.From); err != nil {
			return time.Time{}, time.Time{}, fmt.Errorf("%w: %q is not a day", ErrInvalidRules, d.From)
		}
	}
	if d.To != "" {
		if to, err = time.Parse(DateLayout, d.To); err != nil {
			return time.Time{}, time.Time{}, fmt.Errorf("%w: %q is not a day", ErrInvalidRules, d.To)
		}
		to = to.AddDate(0, 0, 1)
	}
	return from, to, nil
}

// encode normalizes and validates rules and writes them for the rules column.
// It drops a tag id that is not one of userID's tags, so a rule never names
// another account's tag, and an edit saved after a tag was deleted keeps the
// rest of the rule.
func encode(ctx context.Context, q db.Querier, userID int64, rules Rules) (sql.NullString, error) {
	rules.Normalize()
	if len(rules.Tags) > 0 {
		tags, err := q.ListPhotoTags(ctx, userID)
		if err != nil {
			return sql.NullString{}, fmt.Errorf("list tags: %w", err)
		}
		rules.Tags = slices.DeleteFunc(rules.Tags, func(id int64) bool {
			return !slices.ContainsFunc(tags, func(tag db.PhotoTag) bool { return tag.ID == id })
		})
	}
	if err := rules.Validate(); err != nil {
		return sql.NullString{}, err
	}
	raw, err := json.Marshal(rules)
	if err != nil {
		return sql.NullString{}, err
	}
	return sql.NullString{String: string(raw), Valid: true}, nil
}

// toDoPreset is the To-Do collection Quark makes for an account once a photo
// reaches it by an automatic import. It is not one of Presets: the account
// never starts it.
func toDoPreset() Preset {
	return Preset{SmartType: PresetToDo, Name: "To-Do", Rules: Rules{
		Imported: &ImportedRule{Days: DefaultReviewDays},
	}}
}

// maxToDoNames bounds the "To-Do (2)" spellings EnsureToDo tries when the
// account already has an album called To-Do.
const maxToDoNames = 20

// EnsureToDo answers the account's To-Do collection (#978), making it when
// the account has none. An album of the account's own already called
// "To-Do" keeps its name, and the collection takes "To-Do (2)" or the next
// free one.
func EnsureToDo(ctx context.Context, q db.Querier, userID int64) (db.PhotoAlbum, error) {
	result, err := Create(CreateParams{Ctx: ctx, Queries: q, UserID: userID, Preset: PresetToDo})
	if !errors.Is(err, ErrNameConflict) {
		return result.Album, err
	}
	preset := toDoPreset()
	encoded, err := encode(ctx, q, userID, preset.Rules)
	if err != nil {
		return db.PhotoAlbum{}, err
	}
	smartType := sql.NullString{String: preset.SmartType, Valid: true}
	for n := 2; n <= maxToDoNames; n++ {
		created, err := CreateAlbum(ctx, CreateAlbumParams{
			Queries: q, UserID: userID, Name: fmt.Sprintf("%s (%d)", preset.Name, n),
			Rules: encoded, SmartType: smartType,
		})
		if !errors.Is(err, ErrNameConflict) {
			return created.Album, err
		}
		// The name is taken, or a concurrent call made the collection first.
		existing, lookupErr := q.GetAlbumBySmartType(ctx, db.GetAlbumBySmartTypeParams{UserID: userID, SmartType: smartType})
		if lookupErr == nil {
			return existing, nil
		}
		if !errors.Is(lookupErr, sql.ErrNoRows) {
			return db.PhotoAlbum{}, lookupErr
		}
	}
	return db.PhotoAlbum{}, ErrNameConflict
}

// IsToDo reports whether album is an account's To-Do collection.
func IsToDo(album db.PhotoAlbum) bool {
	return album.SmartType.Valid && album.SmartType.String == PresetToDo
}

// presetFor finds a preset by its smart_type.
func presetFor(smartType string) (Preset, bool) {
	for _, preset := range append(Presets(), toDoPreset()) {
		if preset.SmartType == smartType {
			return preset, true
		}
	}
	return Preset{}, false
}

// cleanValues applies clean to each value and drops the blanks and the
// repeats, ignoring case, keeping the first spelling.
func cleanValues(values []string, clean func(string) string) []string {
	var out []string
	for _, v := range values {
		v = clean(v)
		if v != "" && !slices.ContainsFunc(out, func(o string) bool { return strings.EqualFold(o, v) }) {
			out = append(out, v)
		}
	}
	return out
}

// compactFolders drops repeated folders, which Normalize can make by cleaning
// two spellings of one path.
func compactFolders(folders []photos.FolderRule) []photos.FolderRule {
	var out []photos.FolderRule
	for _, f := range folders {
		if !slices.Contains(out, f) {
			out = append(out, f)
		}
	}
	return out
}

// conditions is one test per rule set in rules.
func conditions(rules Rules) []func(Photo) bool {
	var out []func(Photo) bool
	if rules.Dates != nil {
		from, to, err := rules.Dates.bounds()
		if err != nil {
			// Validate refuses these; a stored one that slipped past it
			// matches nothing rather than everything.
			out = append(out, func(Photo) bool { return false })
		} else {
			taken := rules.Dates.Field == DateTaken
			out = append(out, func(p Photo) bool {
				at := p.Added
				if taken && !p.Taken.IsZero() {
					at = p.Taken
				}
				return (from.IsZero() || !at.Before(from)) && (to.IsZero() || at.Before(to))
			})
		}
	}
	if len(rules.Folders) > 0 {
		folders := photos.FolderFilter{Mode: photos.FolderModeInclude, Folders: rules.Folders}
		out = append(out, func(p Photo) bool { return folders.Keeps(p.Serial, p.RelPath) })
	}
	if len(rules.FolderNames) > 0 {
		out = append(out, func(p Photo) bool { return photos.InFolderNamed(p.RelPath, rules.FolderNames) })
	}
	if rules.Favorites {
		out = append(out, func(p Photo) bool { return p.Favorite })
	}
	if len(rules.FileTypes) > 0 {
		out = append(out, func(p Photo) bool {
			ext := strings.ToLower(strings.TrimPrefix(path.Ext(p.RelPath), "."))
			return slices.Contains(rules.FileTypes, ext)
		})
	}
	if len(rules.NamePatterns) > 0 {
		out = append(out, func(p Photo) bool { return photos.NameMatchesPattern(path.Base(p.RelPath), rules.NamePatterns) })
	}
	if len(rules.Tags) > 0 {
		out = append(out, func(p Photo) bool {
			return slices.ContainsFunc(p.Tags, func(id int64) bool { return slices.Contains(rules.Tags, id) })
		})
	}
	if rules.Dimensions != nil {
		dimensions := *rules.Dimensions
		out = append(out, func(p Photo) bool { return dimensions.matches(p.Width, p.Height) })
	}
	if rules.Imported != nil {
		since := rules.Imported.since(time.Now())
		out = append(out, func(p Photo) bool { return !p.Imported.IsZero() && !p.Imported.Before(since) })
	}
	return out
}

// keeper loads what the rules need about the caller's photos (favorites,
// capture dates, the owner's own tags, sizes, the owner's imports) and the
// collection's exclusions, and answers the predicate
// photoutil.ListPhotos keeps a photo by.
func keeper(params ListParams, rules Rules) (func(photos.PhotoSummary) bool, error) {
	excluded := map[photos.DuplicatePhoto]bool{}
	rows, err := params.Queries.ListAlbumExclusions(params.Ctx, params.Album.ID)
	if err != nil {
		return nil, fmt.Errorf("list exclusions: %w", err)
	}
	for _, row := range rows {
		excluded[photos.DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: accessutil.Canonical(row.RelPath)}] = true
	}
	favorites := map[photos.DuplicatePhoto]bool{}
	if rules.Favorites {
		rows, err := params.Queries.ListFavorites(params.Ctx, params.Album.UserID.Int64)
		if err != nil {
			return nil, fmt.Errorf("list favorites: %w", err)
		}
		for _, row := range rows {
			favorites[photos.DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: accessutil.Canonical(row.RelPath)}] = true
		}
	}
	tags := map[photos.DuplicatePhoto][]int64{}
	if len(rules.Tags) > 0 {
		// Only the collection owner's tag rows: another account's tag on the
		// same photo never counts.
		rows, err := params.Queries.ListPhotoTagItems(params.Ctx, params.Album.UserID.Int64)
		if err != nil {
			return nil, fmt.Errorf("list tagged photos: %w", err)
		}
		for _, row := range rows {
			key := photos.DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: accessutil.Canonical(row.RelPath)}
			tags[key] = append(tags[key], row.TagID)
		}
	}
	var taken map[photos.DuplicatePhoto]time.Time
	if rules.Dates != nil && rules.Dates.Field == DateTaken {
		dates, err := photos.TakenDates(photos.TakenDatesParams{Ctx: params.Ctx, Queries: params.Queries})
		if err != nil {
			return nil, err
		}
		taken = dates
	}
	type size struct{ width, height int }
	sizes := map[photos.DuplicatePhoto]size{}
	if rules.Dimensions != nil {
		rows, err := params.Queries.ListPhotoSizes(params.Ctx)
		if err != nil {
			return nil, fmt.Errorf("list photo sizes: %w", err)
		}
		for _, row := range rows {
			key := photos.DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: accessutil.Canonical(row.RelPath)}
			sizes[key] = size{int(row.Width), int(row.Height)}
		}
	}
	imported := map[photos.DuplicatePhoto]time.Time{}
	if rules.Imported != nil {
		// Only the collection owner's imports: a photo another account's
		// phone backed up is not this account's to review.
		rows, err := params.Queries.ListPhotoImportsSince(params.Ctx, db.ListPhotoImportsSinceParams{
			UserID: params.Album.UserID.Int64, Since: rules.Imported.since(time.Now()),
		})
		if err != nil {
			return nil, fmt.Errorf("list imported photos: %w", err)
		}
		for _, row := range rows {
			imported[photos.DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: accessutil.Canonical(row.RelPath)}] = row.ImportedAt
		}
	}
	matcher := NewMatcher(rules)
	return func(p photos.PhotoSummary) bool {
		key := photos.DuplicatePhoto{DeviceSerial: p.Serial, RelPath: accessutil.Canonical(p.RelPath)}
		return !excluded[key] && matcher.Matches(Photo{
			Serial:   p.Serial,
			RelPath:  p.RelPath,
			Added:    time.Unix(p.MTime, 0).UTC(),
			Taken:    taken[key],
			Favorite: favorites[key],
			Tags:     tags[key],
			Width:    sizes[key].width,
			Height:   sizes[key].height,
			Imported: imported[key],
		})
	}, nil
}

var (
	// ErrInvalidRule reports a rule Validate refuses.
	ErrInvalidRule error = serverutil.NewHttpError(http.StatusBadRequest, "invalid auto-add rule")
	// ErrNotAlbum reports an album that cannot carry a rule: a collection, a
	// system album, or one that is not the caller's.
	ErrNotAlbum error = serverutil.NewHttpError(http.StatusNotFound, "album cannot fill itself")
)

// Rule chooses the photos an album fills itself with. A photo has to match
// every part that is set, and at least one part is.
type Rule struct {
	// From and To are the first and last capture day, in
	// collectionutil.DateLayout, each optional. A photo whose capture date is
	// not known goes by the day it arrived.
	From string `json:"from,omitempty"`
	To   string `json:"to,omitempty"`
	// Folders keeps what is in one of these folders, or beneath it. A folder
	// with an empty path is the whole device.
	Folders []photos.FolderRule `json:"folders,omitempty"`
	// Tags keeps what the album's owner tagged with any one of these tag
	// names, matched ignoring case. Only the owner's own tags count; a name
	// the owner has no tag for matches nothing.
	Tags []string `json:"tags,omitempty"`
}

// Normalize trims the days and the tag names and cleans the folders, dropping
// repeats; two tag names that differ only in case are one.
func (r *Rule) Normalize() {
	rules := r.collectionRules()
	rules.Normalize()
	tags := normalizeTags(r.Tags)
	*r = ruleFrom(rules)
	r.Tags = tags
}

// Validate refuses a rule with nothing in it, a day it cannot read, a range
// that ends before it starts, folders photoutil.FolderFilter refuses, a tag
// name phototagutil would refuse, or more than collectionutil.MaxRuleValues
// tags, wrapping ErrInvalidRule. It expects Normalize to have run.
func (r Rule) Validate() error {
	if !r.matchesByPlace() && len(r.Tags) == 0 {
		return fmt.Errorf("%w: a rule needs a date, a folder or a tag", ErrInvalidRule)
	}
	if len(r.Tags) > MaxRuleValues {
		return fmt.Errorf("%w: more than %d tags", ErrInvalidRule, MaxRuleValues)
	}
	for _, tag := range r.Tags {
		if _, _, err := photos.NormalizeName(tag); err != nil {
			return fmt.Errorf("%w: %w", ErrInvalidRule, err)
		}
	}
	if !r.matchesByPlace() {
		return nil
	}
	if err := r.collectionRules().Validate(); err != nil {
		return fmt.Errorf("%w: %s", ErrInvalidRule,
			strings.TrimPrefix(err.Error(), ErrInvalidRules.Error()+": "))
	}
	return nil
}

// Decode reads an album's auto_add column: nil for an album without a rule,
// and an error for one it cannot read.
func DecodeAutoAdd(raw sql.NullString) (*Rule, error) {
	if !raw.Valid {
		return nil, nil
	}
	var rule Rule
	if err := json.Unmarshal([]byte(raw.String), &rule); err != nil {
		return nil, fmt.Errorf("read auto-add rule: %w", err)
	}
	return &rule, nil
}

// SetParams sets, pauses or removes one album's rule.
type SetParams struct {
	Ctx     context.Context
	Queries db.Querier
	// UserID owns the album.
	UserID  int64
	AlbumID int64
	// Rule is the album's new rule; nil removes it, and keeps every photo it
	// added.
	Rule *Rule
	// Paused keeps the rule and stops it adding.
	Paused bool
}

// SetResult is the album with its new rule.

// Set replaces an album's rule. ErrNotAlbum for a collection, a system album,
// or an album that is not the caller's; Validate's error for a rule it
// refuses. Set adds nothing: Fill does.
func Set(params SetParams) (db.PhotoAlbum,

	error) {
	encoded := sql.NullString{}
	paused := false
	if params.Rule != nil {
		rule := *params.Rule
		rule.Normalize()
		if err := rule.Validate(); err != nil {
			return db.PhotoAlbum{},

				err
		}
		raw, err := json.Marshal(rule)
		if err != nil {
			return db.PhotoAlbum{},

				err
		}
		encoded, paused = sql.NullString{String: string(raw), Valid: true}, params.Paused
	}
	album, err := params.Queries.SetAlbumAutoAdd(params.Ctx, db.SetAlbumAutoAddParams{
		AutoAdd: encoded, AutoAddPaused: paused, ID: params.AlbumID, UserID: params.UserID,
	})
	if errors.Is(err, sql.ErrNoRows) {
		return db.PhotoAlbum{},

			ErrNotAlbum
	}
	if err != nil {
		return db.PhotoAlbum{},

			err
	}
	if params.Rule == nil {
		if err := params.Queries.DeleteAlbumExclusions(params.Ctx, album.ID); err != nil {
			return db.PhotoAlbum{},

				err
		}
	}
	return album, nil
}

// FillParams runs the albums' rules.
type FillParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// Storage and Registry find and list the devices.
	Storage  *storageutil.StorageService
	Registry vfs.Registry
	// Index answers from memory when one is built; nil walks the VFS.
	Index *indexutil.FileIndex
	// AlbumID runs one album's rule; 0 runs every rule that is on.
	AlbumID int64
}

// FillResult counts the photos added, across every album run.
type FillResult struct {
	Added int
}

// Fill adds to each album the photos its rule matches that it does not hold,
// that its owner can open and keeps in their library, and that the owner has
// not taken out of it. A paused rule, and an album whose owner is no longer
// active, add nothing. One album failing is logged and the rest still run;
// the first error is returned.
func Fill(params FillParams) (FillResult, error) {
	if params.Database == nil {
		return FillResult{}, nil
	}
	albums, err := params.Database.Queries.ListAutoAddAlbums(params.Ctx)
	if err != nil {
		return FillResult{}, fmt.Errorf("list auto-add albums: %w", err)
	}
	var result FillResult
	var firstErr error
	for _, album := range albums {
		if params.AlbumID != 0 && album.ID != params.AlbumID {
			continue
		}
		added, err := fillAlbum(params, album)
		result.Added += added
		if err != nil {
			log.Printf("[auto-add] album %d: %v", album.ID, err)
			if firstErr == nil {
				firstErr = err
			}
		}
	}
	return result, firstErr
}

// WatchParams runs Fill as files arrive.
type WatchParams struct {
	Bus  *eventbus.Bus
	Fill FillParams
	// Delay gathers a burst of events, a phone backing up hundreds of
	// photos, into one run. Zero is DefaultDelay.
	Delay time.Duration
	// OnReady, when non-nil, is called once subscriptions are registered.
	OnReady func()
}

// DefaultDelay is how long Watch waits after a file event before it fills
// the albums, so a burst of uploads is one run.
const DefaultDelay = 10 * time.Second

// Watch fills every album once, and again a Delay after each burst of
// uploads, new folders, moves, resyncs, and device changes, until Fill's
// context ends. It blocks; run it on its own goroutine.
func Watch(params WatchParams) {
	if params.Bus == nil && params.Fill.Storage == nil {
		return
	}
	delay := params.Delay
	if delay <= 0 {
		delay = DefaultDelay
	}
	maxWait := 6 * delay
	var events <-chan eventbus.Event
	if params.Bus != nil {
		var unsubscribe func()
		events, unsubscribe = params.Bus.Subscribe("album-auto-add")
		defer unsubscribe()
	}
	devicesChanged := make(chan struct{}, 1)
	if params.Fill.Storage != nil {
		params.Fill.Storage.OnDevicesChanged(func() {
			select {
			case devicesChanged <- struct{}{}:
			default:
			}
		})
	}
	if params.OnReady != nil {
		params.OnReady()
	}
	timer := time.NewTimer(delay)
	defer timer.Stop()
	pending := true
	firstPending := time.Now()
	dirty := false
	schedule := func() {
		now := time.Now()
		if !pending {
			pending = true
			firstPending = now
		}
		wait := delay
		remaining := maxWait - now.Sub(firstPending)
		if remaining <= 0 {
			dirty = true
			return
		}
		if remaining < wait {
			wait = remaining
			dirty = true
		}
		if !timer.Stop() {
			select {
			case <-timer.C:
			default:
			}
		}
		timer.Reset(wait)
	}
	for {
		select {
		case <-params.Fill.Ctx.Done():
			return
		case evt, ok := <-events:
			if !ok {
				return
			}
			if !fills(evt.Kind) {
				continue
			}
			schedule()
		case <-devicesChanged:
			schedule()
		case <-timer.C:
			pending = false
			retrigger := dirty
			dirty = false
			fill := params.Fill
			fill.AlbumID = 0
			if _, err := Fill(fill); err != nil {
				log.Printf("[auto-add] fill: %v", err)
			}
			if params.Fill.Ctx.Err() != nil {
				return
			}
			if retrigger {
				schedule()
			}
		}
	}
}

// collectionRules is the rule as a collection's rules, so the two kinds of
// album read dates and folders the same way.
func (r Rule) collectionRules() Rules {
	rules := Rules{Folders: r.Folders}
	if r.From != "" || r.To != "" {
		rules.Dates = &DateRule{Field: DateTaken, From: r.From, To: r.To}
	}
	return rules
}

// matchesByPlace reports whether the rule has a date or a folder part, the
// parts collectionutil reads; a rule of tags alone has neither.
func (r Rule) matchesByPlace() bool {
	return r.From != "" || r.To != "" || len(r.Folders) > 0
}

// normalizeTags trims each tag name and drops the empty ones and the ones
// whose lowercased spelling repeats an earlier one, keeping the first.
func normalizeTags(raw []string) []string {
	var tags []string
	seen := map[string]bool{}
	for _, tag := range raw {
		tag = strings.TrimSpace(tag)
		key := strings.ToLower(tag)
		if tag == "" || seen[key] {
			continue
		}
		seen[key] = true
		tags = append(tags, tag)
	}
	return tags
}

// ruleFrom reads back what collectionRules wrote.
func ruleFrom(rules Rules) Rule {
	rule := Rule{Folders: rules.Folders}
	if rules.Dates != nil {
		rule.From, rule.To = rules.Dates.From, rules.Dates.To
	}
	return rule
}

// fills reports whether an event of kind can bring the rules a new photo:
// a file arriving, a folder restored or extracted, a move into a folder a
// rule names, the owner's tags changing, or dropped events.
func fills(kind eventbus.EventKind) bool {
	switch kind {
	case eventbus.EventUpload, eventbus.EventNewFolder, eventbus.EventMove, eventbus.EventResync,
		eventbus.EventPhotoTagsChanged:
		return true
	}
	return false
}

// fillAlbum runs one album's rule as its owner, and answers how many photos
// it added.
func fillAlbum(params FillParams, album db.PhotoAlbum) (int, error) {
	rule, err := DecodeAutoAdd(album.AutoAdd)
	if err != nil || rule == nil {
		return 0, err
	}
	if !rule.matchesByPlace() && len(rule.Tags) == 0 {
		return 0, nil
	}
	owner := album.UserID.Int64
	if owner == 0 {
		// An album with no owner predates per-account albums (#1912) and is
		// no one's to fill: LoadCreator would answer System, which reads
		// everything.
		return 0, nil
	}
	loaded, err := accessutil.LoadCreator(accessutil.LoadCreatorParams{
		Ctx: params.Ctx, Database: params.Database, Storage: params.Storage, UserID: owner,
	})
	if errors.Is(err, accessutil.ErrCreatorInactive) {
		return 0, nil
	}
	if err != nil {
		return 0, fmt.Errorf("load the owner's access: %w", err)
	}
	var tagged map[photos.TaggedPhoto]struct{}
	if len(rule.Tags) > 0 {
		result, err := photos.TaggedWithAny(photos.TaggedWithAnyParams{
			Ctx: params.Ctx, Database: params.Database, UserID: owner, Names: rule.Tags,
		})
		if err != nil {
			return 0, fmt.Errorf("read the owner's tags: %w", err)
		}
		if len(result.Photos) == 0 {
			return 0, nil
		}
		tagged = result.Photos
	}
	view, err := visibilityutil.Load(visibilityutil.LoadParams{
		Ctx: params.Ctx, Queries: params.Database.Queries, UserID: owner,
	})
	if err != nil {
		return 0, err
	}
	held := map[photos.DuplicatePhoto]bool{}
	items, err := params.Database.Queries.ListAlbumItems(params.Ctx, album.ID)
	if err != nil {
		return 0, fmt.Errorf("list album items: %w", err)
	}
	for _, item := range items {
		held[photos.DuplicatePhoto{DeviceSerial: item.DeviceSerial, RelPath: accessutil.Canonical(item.RelPath)}] = true
	}
	var folders *photos.FolderFilter
	if len(rule.Folders) > 0 {
		folders = &photos.FolderFilter{Mode: photos.FolderModeInclude, Folders: rule.Folders}
		folders.Normalize()
	}
	needsDates := rule.From != "" || rule.To != ""
	sortBy := photos.SortAdded
	if needsDates {
		// SortTaken reads capture dates the listing has not read yet, so a
		// photo just backed up is judged by the day it was taken.
		sortBy = photos.SortTaken
	}
	listParams := photos.ListPhotosParams{
		Ctx:           params.Ctx,
		Registry:      params.Registry,
		Access:        loaded.Access,
		Sort:          sortBy,
		Queries:       params.Database.Queries,
		Limit:         math.MaxInt,
		Index:         params.Index,
		IncludeVideos: true,
		Visibility:    view.View,
		Collection:    visibilityutil.CollectionLibrary,
		Folders:       folders,
		SkipDurations: true,
	}
	var listed photos.ListPhotosResult
	prevPending := math.MaxInt
	for {
		if err := params.Ctx.Err(); err != nil {
			return 0, err
		}
		listed, err = photos.ListPhotos(listParams)
		if err != nil {
			return 0, fmt.Errorf("list photos: %w", err)
		}
		if !needsDates || listed.PendingDates == 0 || listed.PendingDates >= prevPending {
			break
		}
		prevPending = listed.PendingDates
	}
	byPlace := rule.matchesByPlace()
	matcher := NewMatcher(rule.collectionRules())
	added := 0
	for _, photo := range listed.Photos {
		relPath := accessutil.Canonical(photo.RelPath)
		if held[photos.DuplicatePhoto{DeviceSerial: photo.Serial, RelPath: relPath}] {
			continue
		}
		candidate := Photo{Serial: photo.Serial, RelPath: relPath, Added: time.Unix(photo.MTime, 0).UTC()}
		if photo.TakenAt != 0 {
			candidate.Taken = time.Unix(photo.TakenAt, 0).UTC()
		}
		if byPlace && !matcher.Matches(candidate) {
			continue
		}
		if _, ok := tagged[photos.TaggedPhoto{DeviceSerial: photo.Serial, RelPath: relPath}]; tagged != nil && !ok {
			continue
		}
		rows, err := params.Database.Queries.AutoAddPhotoToAlbum(params.Ctx, db.AutoAddPhotoToAlbumParams{
			AlbumID: album.ID, DeviceSerial: photo.Serial, RelPath: relPath,
		})
		if err != nil {
			return added, fmt.Errorf("add %s: %w", relPath, err)
		}
		added += int(rows)
	}
	return added, nil
}
