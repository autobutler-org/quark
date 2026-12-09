// cspell:ignore phototagutil

package phototagutil

import (
	"context"
	"database/sql"
	"errors"
	"slices"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
)

// inTx is db.InTx, replaceable in tests to exercise a concurrent conflict
// between ListPhotoTags and CreatePhotoTag on SQLite.
var inTx = db.InTx

// checkDatabase rejects a missing or uninitialized database before any query
// or transaction touches it.
func checkDatabase(database *db.DatabaseSqlc) error {
	if database == nil || database.Db == nil || database.Queries == nil {
		return accessutil.ErrNoDatabase
	}
	return nil
}

// normalizeName applies the name rules: trimmed, 1 to MaxNameLength
// characters, no control characters. It returns the name as it is shown and
// its key, the lowercased name the account's tags are unique on.
func normalizeName(raw string) (name, key string, err error) {
	name = strings.TrimSpace(raw)
	if name == "" || !utf8.ValidString(name) || utf8.RuneCountInString(name) > MaxNameLength ||
		strings.IndexFunc(name, unicode.IsControl) >= 0 {
		return "", "", ErrInvalidName
	}
	return name, strings.ToLower(name), nil
}

// normalizeNames applies normalizeName to each name and drops the ones whose
// key repeats an earlier one, keeping the first spelling.
func normalizeNames(raw []string) ([]string, error) {
	names := make([]string, 0, len(raw))
	seen := make(map[string]bool, len(raw))
	for _, r := range raw {
		name, key, err := normalizeName(r)
		if err != nil {
			return nil, err
		}
		if !seen[key] {
			seen[key] = true
			names = append(names, name)
		}
	}
	return names, nil
}

// tagErr turns a missing row into ErrNotFound and a taken name key into
// ErrNameConflict, and passes any other error through.
func tagErr(err error) error {
	switch {
	case errors.Is(err, sql.ErrNoRows):
		return ErrNotFound
	case sqlutil.IsUniqueConstraintErr(err):
		return ErrNameConflict
	}
	return err
}

// createTag inserts one tag. The caller has checked the account's limit.
func createTag(ctx context.Context, q db.Querier, userID int64, name, key string) (db.PhotoTag, error) {
	tag, err := q.CreatePhotoTag(ctx, db.CreatePhotoTagParams{UserID: userID, Name: name, NameKey: key})
	return tag, tagErr(err)
}

// ownedTagIDs checks that every id is one of the account's tags and returns
// them without repeats. One that is not is ErrNotFound.
func ownedTagIDs(ctx context.Context, q db.Querier, userID int64, ids []int64) ([]int64, error) {
	owned := make([]int64, 0, len(ids))
	seen := make(map[int64]bool, len(ids))
	for _, id := range ids {
		if seen[id] {
			continue
		}
		seen[id] = true
		if _, err := q.GetPhotoTag(ctx, db.GetPhotoTagParams{ID: id, UserID: userID}); err != nil {
			return nil, tagErr(err)
		}
		owned = append(owned, id)
	}
	return owned, nil
}

// resolveTags finds the account's tag for each name, creating the ones it
// does not have yet as long as the account stays within MaxTagsPerAccount.
// It returns every tag in the order named, and the ones it created.
func resolveTags(ctx context.Context, q db.Querier, userID int64, names []string) (tags, created []db.PhotoTag, err error) {
	if len(names) == 0 {
		return nil, nil, nil
	}
	existing, err := q.ListPhotoTags(ctx, userID)
	if err != nil {
		return nil, nil, err
	}
	byKey := make(map[string]db.PhotoTag, len(existing))
	for _, tag := range existing {
		byKey[tag.NameKey] = tag
	}
	for _, name := range names {
		key := strings.ToLower(name)
		tag, ok := byKey[key]
		if !ok {
			if len(existing)+len(created) >= MaxTagsPerAccount {
				return nil, nil, ErrTooManyTags
			}
			if tag, err = createTag(ctx, q, userID, name, key); err != nil {
				return nil, nil, err
			}
			created = append(created, tag)
		}
		tags = append(tags, tag)
	}
	return tags, created, nil
}

// canonicalPhoto spells a photo's path the way the access table keys it, so
// "/a.jpg" and "a.jpg" are one photo.
func canonicalPhoto(photo Photo) Photo {
	return Photo{DeviceSerial: photo.DeviceSerial, RelPath: accessutil.Canonical(photo.RelPath)}
}

// uniquePhotos canonicalizes each photo and drops repeats, keeping the order.
func uniquePhotos(photos []Photo) []Photo {
	out := make([]Photo, 0, len(photos))
	seen := make(map[Photo]bool, len(photos))
	for _, photo := range photos {
		photo = canonicalPhoto(photo)
		if !seen[photo] {
			seen[photo] = true
			out = append(out, photo)
		}
	}
	return out
}

// validPhotoPath reports whether a canonical path names a user file rather
// than the device root or Quark's own bookkeeping (trash, versions, originals,
// or in-flight writes).
func validPhotoPath(relPath string) bool {
	relPath = accessutil.Canonical(relPath)
	return relPath != "" && !slices.ContainsFunc(strings.Split(relPath, "/"), storageutil.IsInternalName)
}

// canReadPhoto reports whether the caller may read or tag photo on this
// request: a valid user path, readable under access, and not locked in the
// caller's private collection.
func canReadPhoto(access accessutil.Access, visibility visibilityutil.View, photo Photo) bool {
	return validPhotoPath(photo.RelPath) &&
		access.Check(photo.DeviceSerial, photo.RelPath, accessutil.Read).Readable &&
		visibility.Servable(photo.DeviceSerial, photo.RelPath)
}

// readableCache answers whether a tagged item counts in the caller's library,
// checking each photo once however many tags it carries.
func readableCache(access accessutil.Access, visibility visibilityutil.View) func(Photo) bool {
	known := make(map[Photo]bool)
	return func(photo Photo) bool {
		photo = canonicalPhoto(photo)
		readable, ok := known[photo]
		if !ok {
			readable = validPhotoPath(photo.RelPath) &&
				access.Check(photo.DeviceSerial, photo.RelPath, accessutil.Read).Readable &&
				visibility.InLibrary(photo.DeviceSerial, photo.RelPath)
			known[photo] = readable
		}
		return readable
	}
}

// canonicalSet respells every photo in keys the way the access table keys it,
// so a listing's path matches however the tag was stored.
func canonicalSet(keys map[Photo]struct{}) map[Photo]struct{} {
	out := make(map[Photo]struct{}, len(keys))
	for photo := range keys {
		out[canonicalPhoto(photo)] = struct{}{}
	}
	return out
}
