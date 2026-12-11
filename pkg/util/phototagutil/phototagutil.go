// cspell:ignore phototagutil

// Package phototagutil is photo tags (#3567, designed in #3707): words an account types onto its photos and
// filters by. Each account has its own tags. Whoever can read a photo sees every account's tags on that photo,
// read-only, with the owning account's username; only the owner creates, renames, removes or applies one. An
// account's tag list, its counts and its filters are its own tags, counted only over photos it can read. Tags are
// typed by people, nothing is inferred from what a picture shows, and the file itself is never modified.
//
// A tag's name keeps the case it was typed in, and its key is the lowercased name, so "Garden" and "garden" are one
// tag on both database engines. Every lookup names the account: another account's tag id reads as ErrNotFound,
// the same as an id that does not exist. HTTP concerns stay with the caller, which maps the sentinel errors below
// onto status codes.
package phototagutil

import (
	"context"
	"errors"
	"net/http"
	"slices"
	"strconv"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
)

// Limits on what one account and one request may hold.
const (
	// MaxNameLength is the longest tag name, in characters, after trimming.
	MaxNameLength = 64
	// MaxTagsPerAccount is how many tags one account may have.
	MaxTagsPerAccount = 1000
	// MaxPhotosPerApply is how many photos one ApplyTags call may name.
	MaxPhotosPerApply = 1000
)

// Sentinel errors the caller maps onto a status code. Their text is the copy a
// client shows, so it must not be rewrapped in a way that changes it.
var (
	// ErrNotFound reports a tag that is not the caller's, or does not exist,
	// or a photo the caller cannot read. The two cases are not told apart.
	ErrNotFound error = serverutil.NewHttpError(http.StatusNotFound, "that tag or photo was not found")
	// ErrNameConflict reports that the account already has a tag with the
	// same name ignoring case.
	ErrNameConflict error = serverutil.NewHttpError(http.StatusConflict, "you already have a tag with that name")
	// ErrInvalidName reports a name that is empty after trimming, longer
	// than MaxNameLength characters, or holds a control character.
	ErrInvalidName error = serverutil.NewHttpError(http.StatusBadRequest, "a tag name must be 1 to 64 characters, with no control characters")
	// ErrTooManyTags reports that the account would pass MaxTagsPerAccount.
	ErrTooManyTags error = serverutil.NewHttpError(http.StatusConflict, "you can have at most 1,000 tags")
	// ErrTooManyPhotos reports a request naming more than MaxPhotosPerApply
	// photos.
	ErrTooManyPhotos error = serverutil.NewHttpError(http.StatusBadRequest, "you can tag at most 1,000 photos at once")
)

// Photo names one photo by the device it is on and its path on that device.
// It is also the key of a filter's set.
type Photo struct {
	DeviceSerial string
	RelPath      string
}

// TagCount is one of the caller's tags with how many photos the caller can
// read carry it.
type TagCount struct {
	Tag   db.PhotoTag
	Count int64
}

// TagOnPhoto is one tag on a photo, from any account.
type TagOnPhoto struct {
	ID   int64
	Name string
	// Username is the account that owns the tag.
	Username string
	// Owned reports whether the caller owns the tag, and so may change it.
	Owned bool
}

// CreateTagParams creates a tag.
type CreateTagParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// UserID owns the tag.
	UserID int64
	Name   string
}

// CreateTagResult carries the created tag.
type CreateTagResult struct {
	Tag db.PhotoTag
}

// CreateTag creates one of the account's tags. A name the account already
// has, in any case, is ErrNameConflict.
func CreateTag(params CreateTagParams) (CreateTagResult, error) {
	if err := checkDatabase(params.Database); err != nil {
		return CreateTagResult{}, err
	}
	name, key, err := normalizeName(params.Name)
	if err != nil {
		return CreateTagResult{}, err
	}
	var tag db.PhotoTag
	err = db.InTx(params.Ctx, params.Database.Db, func(q db.Querier) error {
		existing, err := q.ListPhotoTags(params.Ctx, params.UserID)
		if err != nil {
			return err
		}
		if len(existing) >= MaxTagsPerAccount {
			return ErrTooManyTags
		}
		tag, err = createTag(params.Ctx, q, params.UserID, name, key)
		return err
	})
	return CreateTagResult{Tag: tag}, err
}

// RenameTagParams renames one of the caller's tags.
type RenameTagParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// UserID owns the tag. Another account's tag is ErrNotFound.
	UserID int64
	ID     int64
	Name   string
}

// RenameTagResult carries the renamed tag.
type RenameTagResult struct {
	Tag db.PhotoTag
}

// RenameTag renames a tag in place. Renaming onto another of the account's
// tags is ErrNameConflict, never a merge; changing only the case of a name is
// allowed.
func RenameTag(params RenameTagParams) (RenameTagResult, error) {
	if err := checkDatabase(params.Database); err != nil {
		return RenameTagResult{}, err
	}
	name, key, err := normalizeName(params.Name)
	if err != nil {
		return RenameTagResult{}, err
	}
	tag, err := params.Database.Queries.RenamePhotoTag(params.Ctx, db.RenamePhotoTagParams{
		Name:    name,
		NameKey: key,
		ID:      params.ID,
		UserID:  params.UserID,
	})
	return RenameTagResult{Tag: tag}, tagErr(err)
}

// DeleteTagParams deletes one of the caller's tags.
type DeleteTagParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// UserID owns the tag. Another account's tag is ErrNotFound.
	UserID int64
	ID     int64
}

// DeleteTagResult is empty: a delete either happened or returned an error.
type DeleteTagResult struct{}

// DeleteTag deletes a tag and takes it off every photo. The photos stay.
func DeleteTag(params DeleteTagParams) (DeleteTagResult, error) {
	if err := checkDatabase(params.Database); err != nil {
		return DeleteTagResult{}, err
	}
	deleted, err := params.Database.Queries.DeletePhotoTag(params.Ctx, db.DeletePhotoTagParams{
		ID:     params.ID,
		UserID: params.UserID,
	})
	if err != nil {
		return DeleteTagResult{}, err
	}
	if deleted == 0 {
		return DeleteTagResult{}, ErrNotFound
	}
	return DeleteTagResult{}, nil
}

// ListTagsParams lists the caller's tags.
type ListTagsParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// UserID owns the tags listed.
	UserID int64
	// Access leaves out of each count the photos the caller cannot read.
	Access accessutil.Access
	// Visibility leaves out the caller's archived and private photos from each
	// count, as the library does (#3499). The zero View hides nothing.
	Visibility visibilityutil.View
}

// ListTagsResult carries the caller's tags, ordered by name ignoring case.
type ListTagsResult struct {
	Tags []TagCount
}

// ListTags lists the account's own tags, each with how many library photos it
// can read carry it. Another account's tags never appear.
func ListTags(params ListTagsParams) (ListTagsResult, error) {
	if err := checkDatabase(params.Database); err != nil {
		return ListTagsResult{}, err
	}
	tags, err := params.Database.Queries.ListPhotoTags(params.Ctx, params.UserID)
	if err != nil {
		return ListTagsResult{}, err
	}
	items, err := params.Database.Queries.ListPhotoTagItems(params.Ctx, params.UserID)
	if err != nil {
		return ListTagsResult{}, err
	}
	readable := readableCache(params.Access, params.Visibility)
	counts := make(map[int64]int64, len(tags))
	for _, item := range items {
		if readable(Photo{DeviceSerial: item.DeviceSerial, RelPath: item.RelPath}) {
			counts[item.TagID]++
		}
	}
	result := ListTagsResult{Tags: make([]TagCount, 0, len(tags))}
	for _, tag := range tags {
		result.Tags = append(result.Tags, TagCount{Tag: tag, Count: counts[tag.ID]})
	}
	return result, nil
}

// ApplyTagsParams adds and removes the caller's tags on a set of photos.
type ApplyTagsParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// UserID owns the tags applied.
	UserID int64
	// Access decides which photos may be tagged. A photo the caller cannot
	// read is skipped.
	Access accessutil.Access
	// Visibility skips photos in the caller's private collection while that
	// collection is locked (#3499). The zero View hides nothing.
	Visibility visibilityutil.View
	// Photos are the photos to change, at most MaxPhotosPerApply.
	Photos []Photo
	// Add names the tags to put on every photo. A name the account does not
	// have yet becomes a new tag.
	Add []string
	// Remove holds the ids of tags to take off every photo. An id that is not
	// the caller's fails the whole call with ErrNotFound.
	Remove []int64
}

// ApplyTagsResult says what ApplyTags did.
type ApplyTagsResult struct {
	// Added is each tag Add named, in the order named, without repeats.
	Added []db.PhotoTag
	// Created is the tags among Added that did not exist before this call.
	Created []db.PhotoTag
	// Updated is how many photos the tags were applied to.
	Updated int
	// Skipped is how many photos were left alone because the caller cannot
	// read them.
	Skipped int
}

// ApplyTags adds and removes tags on photos in one transaction: either every
// change lands or none does. Removals are applied before additions, so a tag
// both added and removed ends up on the photos.
func ApplyTags(params ApplyTagsParams) (ApplyTagsResult, error) {
	if err := checkDatabase(params.Database); err != nil {
		return ApplyTagsResult{}, err
	}
	if len(params.Photos) > MaxPhotosPerApply {
		return ApplyTagsResult{}, ErrTooManyPhotos
	}
	photos := uniquePhotos(params.Photos)
	names, err := normalizeNames(params.Add)
	if err != nil {
		return ApplyTagsResult{}, err
	}
	var readable []Photo
	for _, photo := range photos {
		if canReadPhoto(params.Access, params.Visibility, photo) {
			readable = append(readable, photo)
		}
	}

	var added, created []db.PhotoTag
	run := func(q db.Querier) error {
		remove, err := ownedTagIDs(params.Ctx, q, params.UserID, params.Remove)
		if err != nil {
			return err
		}
		added, created, err = resolveTags(params.Ctx, q, params.UserID, names)
		if err != nil {
			return err
		}
		for _, photo := range readable {
			for _, id := range remove {
				if err := q.RemovePhotoTagItem(params.Ctx, db.RemovePhotoTagItemParams{
					TagID: id, DeviceSerial: photo.DeviceSerial, RelPath: photo.RelPath,
				}); err != nil {
					return err
				}
			}
			for _, tag := range added {
				if err := q.AddPhotoTagItem(params.Ctx, db.AddPhotoTagItemParams{
					TagID: tag.ID, DeviceSerial: photo.DeviceSerial, RelPath: photo.RelPath,
				}); err != nil {
					return err
				}
			}
		}
		return nil
	}
	err = inTx(params.Ctx, params.Database.Db, run)
	if errors.Is(err, ErrNameConflict) {
		err = inTx(params.Ctx, params.Database.Db, run)
	}
	if err != nil {
		return ApplyTagsResult{}, err
	}
	return ApplyTagsResult{
		Added:   added,
		Created: created,
		Updated: len(readable),
		Skipped: len(photos) - len(readable),
	}, nil
}

// TagsOnPhotoParams lists every account's tags on one photo.
type TagsOnPhotoParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// UserID is the caller, whose own tags come back Owned.
	UserID int64
	// Access decides whether the caller may see the photo at all.
	Access accessutil.Access
	// Visibility refuses a photo in the caller's private collection while that
	// collection is locked (#3499). The zero View hides nothing.
	Visibility visibilityutil.View
	Photo      Photo
}

// TagsOnPhotoResult carries the tags on the photo, ordered by name ignoring
// case.
type TagsOnPhotoResult struct {
	Tags []TagOnPhoto
}

// TagsOnPhoto lists every account's tags on a photo the caller can read, each
// marked with whether the caller owns it. A photo the caller cannot read is
// ErrNotFound.
func TagsOnPhoto(params TagsOnPhotoParams) (TagsOnPhotoResult, error) {
	if err := checkDatabase(params.Database); err != nil {
		return TagsOnPhotoResult{}, err
	}
	photo := canonicalPhoto(params.Photo)
	if !canReadPhoto(params.Access, params.Visibility, photo) {
		return TagsOnPhotoResult{}, ErrNotFound
	}
	rows, err := params.Database.Queries.ListPhotoTagsOnPhoto(params.Ctx, db.ListPhotoTagsOnPhotoParams{
		DeviceSerial: photo.DeviceSerial,
		RelPath:      photo.RelPath,
	})
	if err != nil {
		return TagsOnPhotoResult{}, err
	}
	result := TagsOnPhotoResult{Tags: make([]TagOnPhoto, 0, len(rows))}
	for _, row := range rows {
		result.Tags = append(result.Tags, TagOnPhoto{
			ID:       row.ID,
			Name:     row.Name,
			Username: row.Username,
			Owned:    row.UserID == params.UserID,
		})
	}
	return result, nil
}

// FilterKeysParams asks which photos carry a set of the caller's tags.
type FilterKeysParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// UserID owns the tags. Another account's tag id is ErrNotFound.
	UserID int64
	TagIDs []int64
}

// FilterKeysResult is the photos carrying every tag asked for.
type FilterKeysResult struct {
	Keys map[Photo]struct{}
}

// FilterKeys returns the photos that carry every one of the tags (AND). It
// does not check access: a listing intersects the keys with the photos it
// already shows the caller. With no tag ids it returns an empty set, and a
// caller with no tag chosen does not filter at all.
func FilterKeys(params FilterKeysParams) (FilterKeysResult, error) {
	if err := checkDatabase(params.Database); err != nil {
		return FilterKeysResult{}, err
	}
	ids, err := ownedTagIDs(params.Ctx, params.Database.Queries, params.UserID, params.TagIDs)
	if err != nil || len(ids) == 0 {
		return FilterKeysResult{Keys: map[Photo]struct{}{}}, err
	}
	items, err := params.Database.Queries.ListPhotoTagItems(params.Ctx, params.UserID)
	if err != nil {
		return FilterKeysResult{}, err
	}
	matched := make(map[Photo]int)
	for _, item := range items {
		if slices.Contains(ids, item.TagID) {
			matched[Photo{DeviceSerial: item.DeviceSerial, RelPath: item.RelPath}]++
		}
	}
	keys := make(map[Photo]struct{})
	for photo, count := range matched {
		if count == len(ids) {
			keys[photo] = struct{}{}
		}
	}
	return FilterKeysResult{Keys: keys}, nil
}

// NormalizeName applies the rules a tag name follows: trimmed, 1 to
// MaxNameLength characters, no control characters, else ErrInvalidName. It
// returns the name as typed and its key, the lowercased name an account's
// tags are unique on, so a caller naming tags matches them the way the
// service does.
func NormalizeName(raw string) (name, key string, err error) {
	return normalizeName(raw)
}

// TaggedWithAnyParams asks which photos carry any of an account's tags,
// named rather than by id.
type TaggedWithAnyParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// UserID owns the tags. Only this account's tags are read, so another
	// account's tag of the same name never matches.
	UserID int64
	// Names are tag names, matched by their key. A name the account has no
	// tag for matches nothing.
	Names []string
}

// TaggedWithAnyResult is the photos carrying at least one of the tags, each
// spelled the way the access table keys it.
type TaggedWithAnyResult struct {
	Photos map[Photo]struct{}
}

// TaggedWithAny returns the photos that carry any one of the named tags (OR),
// the source of an album that fills itself by tag (#4568). Like FilterKeys it
// does not check access: the caller intersects the set with the photos the
// account can already see.
func TaggedWithAny(params TaggedWithAnyParams) (TaggedWithAnyResult, error) {
	result := TaggedWithAnyResult{Photos: map[Photo]struct{}{}}
	if len(params.Names) == 0 {
		return result, nil
	}
	if err := checkDatabase(params.Database); err != nil {
		return TaggedWithAnyResult{}, err
	}
	keys := make(map[string]bool, len(params.Names))
	for _, name := range params.Names {
		if _, key, err := normalizeName(name); err == nil {
			keys[key] = true
		}
	}
	tags, err := params.Database.Queries.ListPhotoTags(params.Ctx, params.UserID)
	if err != nil {
		return TaggedWithAnyResult{}, err
	}
	ids := make(map[int64]bool, len(keys))
	for _, tag := range tags {
		if keys[tag.NameKey] {
			ids[tag.ID] = true
		}
	}
	if len(ids) == 0 {
		return result, nil
	}
	items, err := params.Database.Queries.ListPhotoTagItems(params.Ctx, params.UserID)
	if err != nil {
		return TaggedWithAnyResult{}, err
	}
	for _, item := range items {
		if ids[item.TagID] {
			result.Photos[canonicalPhoto(Photo{DeviceSerial: item.DeviceSerial, RelPath: item.RelPath})] = struct{}{}
		}
	}
	return result, nil
}

// FilterParams asks for the predicate a photo listing narrows itself by: the
// caller's tags and favorites (#4551).
type FilterParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// UserID owns the tags and favorites. Another account's tag id is
	// ErrNotFound.
	UserID int64
	// TagIDs keeps the photos that carry every one of these tags. Empty
	// does not filter by tag.
	TagIDs []int64
	// Favorite keeps the caller's favorites.
	Favorite bool
}

// FilterResult carries the predicate.
type FilterResult struct {
	// Keep answers whether the photo at relPath on serial passes every
	// filter asked for. It is nil when no filter was asked for, so a listing
	// without one does no lookups at all.
	Keep func(serial, relPath string) bool
}

// Filter reads the caller's tagged photos and favorites into sets once, so a
// listing tests each photo it walks by membership. It does not check access:
// a listing applies Keep only to the photos it already shows the caller, so no
// filter widens what an account sees.
func Filter(params FilterParams) (FilterResult, error) {
	if len(params.TagIDs) == 0 && !params.Favorite {
		return FilterResult{}, nil
	}
	if err := checkDatabase(params.Database); err != nil {
		return FilterResult{}, err
	}
	var sets []map[Photo]struct{}
	if len(params.TagIDs) > 0 {
		tagged, err := FilterKeys(FilterKeysParams{
			Ctx: params.Ctx, Database: params.Database, UserID: params.UserID, TagIDs: params.TagIDs,
		})
		if err != nil {
			return FilterResult{}, err
		}
		sets = append(sets, canonicalSet(tagged.Keys))
	}
	if params.Favorite {
		rows, err := params.Database.Queries.ListFavorites(params.Ctx, params.UserID)
		if err != nil {
			return FilterResult{}, err
		}
		favorites := make(map[Photo]struct{}, len(rows))
		for _, row := range rows {
			favorites[canonicalPhoto(Photo{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath})] = struct{}{}
		}
		sets = append(sets, favorites)
	}
	return FilterResult{Keep: func(serial, relPath string) bool {
		photo := canonicalPhoto(Photo{DeviceSerial: serial, RelPath: relPath})
		for _, set := range sets {
			if _, ok := set[photo]; !ok {
				return false
			}
		}
		return true
	}}, nil
}

// ParseTagIDs reads the repeated tag query parameter. A value that is not a
// positive integer names no tag of anyone's, so it is ErrNotFound like an id
// that is another account's.
func ParseTagIDs(raw []string) ([]int64, error) {
	ids := make([]int64, 0, len(raw))
	for _, r := range raw {
		id, err := strconv.ParseInt(r, 10, 64)
		if err != nil || id <= 0 {
			return nil, ErrNotFound
		}
		ids = append(ids, id)
	}
	return ids, nil
}
