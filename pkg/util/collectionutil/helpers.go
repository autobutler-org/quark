package collectionutil

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"path"
	"slices"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
)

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

// presetFor finds a preset by its smart_type.
func presetFor(smartType string) (Preset, bool) {
	for _, preset := range Presets() {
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
func compactFolders(folders []photoutil.FolderRule) []photoutil.FolderRule {
	var out []photoutil.FolderRule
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
		folders := photoutil.FolderFilter{Mode: photoutil.FolderModeInclude, Folders: rules.Folders}
		out = append(out, func(p Photo) bool { return folders.Keeps(p.Serial, p.RelPath) })
	}
	if len(rules.FolderNames) > 0 {
		out = append(out, func(p Photo) bool { return inFolderNamed(p.RelPath, rules.FolderNames) })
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
		out = append(out, func(p Photo) bool { return nameMatches(path.Base(p.RelPath), rules.NamePatterns) })
	}
	if len(rules.Tags) > 0 {
		out = append(out, func(p Photo) bool {
			return slices.ContainsFunc(p.Tags, func(id int64) bool { return slices.Contains(rules.Tags, id) })
		})
	}
	return out
}

// inFolderNamed reports whether any folder above relPath has one of names,
// ignoring case.
func inFolderNamed(relPath string, names []string) bool {
	dir := path.Dir(accessutil.Canonical(relPath))
	if dir == "." {
		return false
	}
	dirs := strings.Split(dir, "/")
	return slices.ContainsFunc(dirs, func(d string) bool {
		return slices.ContainsFunc(names, func(name string) bool { return strings.EqualFold(d, name) })
	})
}

// nameMatches reports whether name matches one of patterns, ignoring case: a
// glob when the pattern has a glob character, a substring otherwise.
func nameMatches(name string, patterns []string) bool {
	name = strings.ToLower(name)
	return slices.ContainsFunc(patterns, func(pattern string) bool {
		pattern = strings.ToLower(pattern)
		if !strings.ContainsAny(pattern, "*?[") {
			return strings.Contains(name, pattern)
		}
		ok, _ := path.Match(pattern, name)
		return ok
	})
}

// keeper loads what the rules need about the caller's photos (favorites,
// capture dates, the owner's own tags) and the collection's exclusions, and answers the predicate
// photoutil.ListPhotos keeps a photo by.
func keeper(params ListParams, rules Rules) (func(photoutil.PhotoSummary) bool, error) {
	excluded := map[photoutil.DuplicatePhoto]bool{}
	rows, err := params.Queries.ListAlbumExclusions(params.Ctx, params.Album.ID)
	if err != nil {
		return nil, fmt.Errorf("list exclusions: %w", err)
	}
	for _, row := range rows {
		excluded[photoutil.DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: accessutil.Canonical(row.RelPath)}] = true
	}
	favorites := map[photoutil.DuplicatePhoto]bool{}
	if rules.Favorites {
		rows, err := params.Queries.ListFavorites(params.Ctx, params.Album.UserID.Int64)
		if err != nil {
			return nil, fmt.Errorf("list favorites: %w", err)
		}
		for _, row := range rows {
			favorites[photoutil.DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: accessutil.Canonical(row.RelPath)}] = true
		}
	}
	tags := map[photoutil.DuplicatePhoto][]int64{}
	if len(rules.Tags) > 0 {
		// Only the collection owner's tag rows: another account's tag on the
		// same photo never counts.
		rows, err := params.Queries.ListPhotoTagItems(params.Ctx, params.Album.UserID.Int64)
		if err != nil {
			return nil, fmt.Errorf("list tagged photos: %w", err)
		}
		for _, row := range rows {
			key := photoutil.DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: accessutil.Canonical(row.RelPath)}
			tags[key] = append(tags[key], row.TagID)
		}
	}
	var taken map[photoutil.DuplicatePhoto]time.Time
	if rules.Dates != nil && rules.Dates.Field == DateTaken {
		dates, err := photoutil.TakenDates(photoutil.TakenDatesParams{Ctx: params.Ctx, Queries: params.Queries})
		if err != nil {
			return nil, err
		}
		taken = dates.Dates
	}
	matcher := NewMatcher(rules)
	return func(p photoutil.PhotoSummary) bool {
		key := photoutil.DuplicatePhoto{DeviceSerial: p.Serial, RelPath: accessutil.Canonical(p.RelPath)}
		return !excluded[key] && matcher.Matches(Photo{
			Serial:   p.Serial,
			RelPath:  p.RelPath,
			Added:    time.Unix(p.MTime, 0).UTC(),
			Taken:    taken[key],
			Favorite: favorites[key],
			Tags:     tags[key],
		})
	}, nil
}
