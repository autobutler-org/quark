package photos

// cspell:ignore IPTC kenox

import (
	"context"
	"errors"
	"fmt"
	"path"
	"strings"
	"unicode/utf8"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/bep/imagemeta"
)

// MaxCaptionRunes bounds a typed caption (#4176). A caption is a sentence or
// two; anything longer is a document, and the bound keeps a search over every
// caption cheap. An embedded caption is cut to the same length.
const MaxCaptionRunes = 2000

// placeholderCaptions are what cameras write into EXIF ImageDescription when
// nobody described the photo, folded to lower case. Showing one as a caption
// would put the camera's make on thousands of photos.
var placeholderCaptions = map[string]bool{
	"olympus digital camera":       true,
	"sony dsc":                     true,
	"samsung camera pictures":      true,
	"default":                      true,
	"image":                        true,
	"exif_jpeg_picture":            true,
	"digital camera":               true,
	"<kenox s630  / samsung s630>": true,
	"lg phone":                     true,
}

// readCaption is the caption the decoded tags carry: XMP dc:description
// first, then IPTC Caption-Abstract, then EXIF ImageDescription, the first
// that says something. imagemeta keys an XMP tag by its local name, and
// several languages of dc:description arrive as a slice, of which the first
// is the default.
func readCaption(tags *imagemeta.Tags) string {
	candidates := []any{
		tagValue(tags.XMP(), "Description"),
		tagValue(tags.IPTC(), "Caption-Abstract"),
		tagValue(tags.EXIF(), "ImageDescription"),
	}
	for _, v := range candidates {
		if caption := cleanCaption(v); caption != "" {
			return caption
		}
	}
	return ""
}

// tagValue is the value of tag in m, nil when it is missing.
func tagValue(m map[string]imagemeta.TagInfo, tag string) any {
	if ti, ok := m[tag]; ok {
		return ti.Value
	}
	return nil
}

// cleanCaption turns one tag value into a caption: text, trimmed, with NULs
// a fixed-width EXIF field pads with removed, and no camera placeholder.
func cleanCaption(v any) string {
	var s string
	switch v := v.(type) {
	case string:
		s = v
	case []string:
		if len(v) > 0 {
			s = v[0]
		}
	case []any:
		if len(v) > 0 {
			s, _ = v[0].(string)
		}
	}
	s = strings.TrimSpace(strings.ReplaceAll(s, "\x00", ""))
	if !utf8.ValidString(s) {
		s = strings.ToValidUTF8(s, "")
	}
	if s == "" || placeholderCaptions[strings.ToLower(s)] {
		return ""
	}
	return truncateRunes(s, MaxCaptionRunes)
}

// truncateRunes cuts s to at most n runes.
func truncateRunes(s string, n int) string {
	if utf8.RuneCountInString(s) <= n {
		return s
	}
	return string([]rune(s)[:n])
}

// SaveCaptionParams is the caption to keep for one photo.
type SaveCaptionParams struct {
	// Ctx bounds the database write.
	Ctx context.Context
	// Queries writes the caption.
	Queries db.Querier
	// Serial is the device serial the file belongs to, empty for local files.
	Serial string
	// RelPath is the photo's path relative to its files directory, spelled
	// any way a request spells it.
	RelPath string
	// Caption is what was typed. It is trimmed; blank removes the typed
	// caption, so the one the file carries shows again.
	Caption string
}

// ErrCaptionTooLong reports a caption over [MaxCaptionRunes]. Callers map it
// to a 400.
var ErrCaptionTooLong = errors.New("caption is too long")

// SaveCaption stores the caption typed onto a photo, or removes it when the
// caption is blank (#4176). The caption belongs to the photo, not the
// account: the caller has checked that whoever typed it may change the
// photo. The file is never written. It returns the caption as stored:
// trimmed, and empty once it was removed.
func SaveCaption(params SaveCaptionParams) (string, error) {
	caption := strings.TrimSpace(params.Caption)
	if utf8.RuneCountInString(caption) > MaxCaptionRunes {
		return "", ErrCaptionTooLong
	}
	relPath := accessutil.Canonical(params.RelPath)
	if caption == "" {
		return "", params.Queries.DeletePhotoCaption(params.Ctx, db.DeletePhotoCaptionParams{
			DeviceSerial: params.Serial, RelPath: relPath,
		})
	}
	if err := params.Queries.UpsertPhotoCaption(params.Ctx, db.UpsertPhotoCaptionParams{
		DeviceSerial: params.Serial, RelPath: relPath, Caption: caption,
	}); err != nil {
		return "", err
	}
	return caption, nil
}

// SearchTextParams is one search of the photo library.
type SearchTextParams struct {
	// Ctx bounds the database reads.
	Ctx context.Context
	// Queries reads captions and tags. Nil searches file names alone.
	Queries db.Querier
	// UserID is the account searching: its own tags are matched, never
	// another account's (#3567).
	UserID int64
	// Query is the text typed into the search field.
	Query string
}

// SearchTextResult answers, for each photo, whether it matches a search.
type SearchTextResult struct {
	query string
	// hits are the photos whose caption or one of whose tags contains
	// query.
	hits map[DuplicatePhoto]bool
}

// SearchText is the Photos search (#4176): a photo matches when its file
// name, its caption (the typed one, or else the one its file carries), or
// one of the searcher's own tags on it contains the query, ignoring case. A
// blank query matches everything and reads nothing. Captions and tags are
// read once, from the database, so no file is opened; the caller still
// checks access to each photo it lists.
func SearchText(params SearchTextParams) (SearchTextResult, error) {
	query := strings.ToLower(strings.TrimSpace(params.Query))
	result := SearchTextResult{query: query}
	if query == "" || params.Queries == nil {
		return result, nil
	}
	result.hits = map[DuplicatePhoto]bool{}
	captions, err := params.Queries.ListPhotoCaptionTexts(params.Ctx)
	if err != nil {
		return SearchTextResult{}, fmt.Errorf("list captions: %w", err)
	}
	for _, row := range captions {
		if strings.Contains(strings.ToLower(row.Caption), query) {
			result.hits[DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: accessutil.Canonical(row.RelPath)}] = true
		}
	}
	if params.UserID == 0 {
		return result, nil
	}
	tags, err := params.Queries.ListPhotoTags(params.Ctx, params.UserID)
	if err != nil {
		return SearchTextResult{}, fmt.Errorf("list tags: %w", err)
	}
	matching := map[int64]bool{}
	for _, tag := range tags {
		if strings.Contains(strings.ToLower(tag.Name), query) {
			matching[tag.ID] = true
		}
	}
	if len(matching) == 0 {
		return result, nil
	}
	items, err := params.Queries.ListPhotoTagItems(params.Ctx, params.UserID)
	if err != nil {
		return SearchTextResult{}, fmt.Errorf("list tagged photos: %w", err)
	}
	for _, item := range items {
		if matching[item.TagID] {
			result.hits[DuplicatePhoto{DeviceSerial: item.DeviceSerial, RelPath: accessutil.Canonical(item.RelPath)}] = true
		}
	}
	return result, nil
}

// Matches reports whether the photo at relPath on serial matches the search.
func (r SearchTextResult) Matches(serial, relPath string) bool {
	if r.query == "" {
		return true
	}
	return NameMatches(path.Base(relPath), r.query) ||
		r.hits[DuplicatePhoto{DeviceSerial: serial, RelPath: accessutil.Canonical(relPath)}]
}
