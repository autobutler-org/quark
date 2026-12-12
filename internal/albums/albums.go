// Package albums owns photo albums, smart collections, auto-add rules, album exports, and HTTP routes.
package albums

import (
	"context"
	"database/sql"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/favorites"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"net/http"
	"path"
	"sort"
	"strings"
	"time"
)

// Sentinel errors the caller maps onto a status code. Their text is the copy a
// client shows, so it must not be rewrapped in a way that changes it.
var (
	// ErrNameConflict reports that the album's parent already holds an album
	// with the same name ignoring case.
	ErrNameConflict error = serverutil.NewHttpError(http.StatusConflict, "an album with that name already exists here")
	// ErrNameHasSlash reports a name containing '/', the album path separator.
	ErrNameHasSlash error = serverutil.NewHttpError(http.StatusBadRequest, "album names cannot contain /")
)

// CreateAlbumParams creates a user album.
type CreateAlbumParams struct {
	Queries db.Querier
	// UserID owns the album.
	UserID int64
	Name   string
	// ParentID is invalid for a root album.
	ParentID sql.NullInt64
	// Rules, when valid, makes the album a rule-based collection (#3570):
	// the encoded rules collectionutil wrote. SmartType names the preset it
	// started from, if any. Both are left invalid for an ordinary album.
	Rules     sql.NullString
	SmartType sql.NullString
}

// CreateAlbumResult carries the created album.
type CreateAlbumResult struct {
	Album db.PhotoAlbum
}

// RenameAlbumParams renames an existing album in place.
type RenameAlbumParams struct {
	Queries db.Querier
	// UserID owns the album. Another account's album is missing.
	UserID int64
	ID     int64
	Name   string
}

// RenameAlbumResult carries the renamed album.

// MoveAlbumParams moves an existing album under a new parent.
type MoveAlbumParams struct {
	Queries db.Querier
	// UserID owns the album. Another account's album is missing.
	UserID int64
	ID     int64
	// ParentID is invalid to move the album to the root.
	ParentID sql.NullInt64
}

// MoveAlbumResult carries the moved album.

// CountItemsParams counts the items of one album that a caller can see.
type CountItemsParams struct {
	Queries db.Querier
	// Access leaves out the items the caller cannot read (#1904).
	Access  accessutil.Access
	AlbumID int64
	// Visibility leaves out the caller's private photos (#3499). The zero
	// View leaves out nothing.
	Visibility visibilityutil.View
}

// CountItemsResult carries the count.

// CountItems counts an album's items the caller can read, so an album they can
// see does not reveal how many photos it holds that they cannot, nor count
// the caller's own private photos. An admin with no private photo of their
// own is counted with one COUNT query, as before.
func CountItems(ctx context.Context, params CountItemsParams) (int64,

	error) {
	if params.Access.Principal().IsAdmin && !params.Visibility.HasPrivate() {
		count, err := params.Queries.CountAlbumItems(ctx, params.AlbumID)
		return count, err
	}
	items, err := params.Queries.ListAlbumItems(ctx, params.AlbumID)
	if err != nil {
		return 0, err
	}
	var count int64
	for _, item := range items {
		if params.Access.Check(item.DeviceSerial, item.RelPath, accessutil.Read).Readable &&
			params.Visibility.InAlbums(item.DeviceSerial, item.RelPath) {
			count++
		}
	}
	return count, nil
}

// ListItemsParams lists one album's items in the caller's chosen order.
type ListItemsParams struct {
	Queries db.Querier
	// Access leaves out the items the caller cannot read (#1904).
	Access  accessutil.Access
	AlbumID int64
	// Sort is photoutil.SortAdded (default), photoutil.SortName or
	// photoutil.SortTaken; Order is photoutil.OrderDesc (default) or
	// photoutil.OrderAsc (#2509, #2592).
	Sort  string
	Order string
	// Visibility leaves out the caller's private photos; their archived ones
	// stay in the albums they are in (#3499).
	Visibility visibilityutil.View
	// Stacks marks the RAW+JPEG pairs and bursts among the album's own items
	// and moves each stack's members together, pick first (#4184).
	Stacks bool
	// Query keeps the items whose file name, caption, or one of the
	// caller's own tags contains it, ignoring case (photos.SearchText).
	// Blank keeps every item.
	Query string
	// Keep, when set, leaves out every readable item it answers false for,
	// before sorting: the caller's tag and favorite filters (#4551).
	Keep func(serial, relPath string) bool
}

// ListItemsResult carries the items the caller can read, in the requested
// order.
type ListItemsResult struct {
	Items []db.PhotoAlbumItem
	// TakenAt maps an item's ID to its photo's EXIF capture date, under
	// photoutil.SortTaken, for the items whose date is known.
	TakenAt map[int64]time.Time
	// Stacks maps an item's ID to its place in a stack, under Stacks, for
	// the items in one.
	Stacks map[int64]photos.StackInfo
}

// ListItems returns an album's items the caller can read, sorted by Sort and
// Order. photo_album_items has no filename column, so a name sort compares
// each item's RelPath base name case-insensitively; an added-date sort uses
// the SQL query's own added_at DESC order, reversed in Go for ascending. A
// taken-date sort orders by the photo's capture date, standing in the time it
// joined the album for a photo without one.
func ListItems(ctx context.Context, params ListItemsParams) (ListItemsResult, error) {
	items, err := params.Queries.ListAlbumItems(ctx, params.AlbumID)
	if err != nil {
		return ListItemsResult{}, err
	}
	search, err := photos.SearchText(photos.SearchTextParams{
		Ctx: ctx, Queries: params.Queries,
		UserID: params.Access.Principal().UserID, Query: params.Query,
	})
	if err != nil {
		return ListItemsResult{}, err
	}
	visible := make([]db.PhotoAlbumItem, 0, len(items))
	for _, item := range items {
		if params.Access.Check(item.DeviceSerial, item.RelPath, accessutil.Read).Readable &&
			params.Visibility.InAlbums(item.DeviceSerial, item.RelPath) &&
			search.Matches(item.DeviceSerial, item.RelPath) &&
			(params.Keep == nil || params.Keep(item.DeviceSerial, item.RelPath)) {
			visible = append(visible, item)
		}
	}
	var takenAt map[int64]time.Time
	if params.Sort == photos.SortTaken {
		taken, err := photos.TakenDates(photos.TakenDatesParams{Ctx: ctx, Queries: params.Queries})
		if err != nil {
			return ListItemsResult{}, err
		}
		takenAt = map[int64]time.Time{}
		for _, item := range visible {
			key := photos.DuplicatePhoto{DeviceSerial: item.DeviceSerial, RelPath: accessutil.Canonical(item.RelPath)}
			if t, ok := taken[key]; ok {
				takenAt[item.ID] = t
			}
		}
	}
	sortItems(visible, params.Sort, params.Order, takenAt)
	result := ListItemsResult{Items: visible, TakenAt: takenAt}
	if params.Stacks {
		if err := stackItems(ctx, params.Queries, &result); err != nil {
			return ListItemsResult{}, err
		}
	}
	return result, nil
}

// CreateAlbum creates an album, refusing a name with '/' or one a sibling
// already holds.
func CreateAlbum(ctx context.Context, params CreateAlbumParams) (CreateAlbumResult, error) {
	if err := checkName(params.Name, params.ParentID); err != nil {
		return CreateAlbumResult{}, err
	}
	var album db.PhotoAlbum
	var err error
	if params.Rules.Valid {
		album, err = params.Queries.CreateCollection(ctx, db.CreateCollectionParams{
			Name:      params.Name,
			ParentID:  params.ParentID,
			UserID:    params.UserID,
			SmartType: params.SmartType,
			Rules:     params.Rules,
		})
	} else {
		album, err = params.Queries.CreateAlbum(ctx, db.CreateAlbumParams{
			Name:     params.Name,
			ParentID: params.ParentID,
			UserID:   params.UserID,
		})
	}
	if err != nil {
		return CreateAlbumResult{}, nameConflictOr(err)
	}
	return CreateAlbumResult{Album: album}, nil
}

// RenameAlbum renames an album, refusing a name with '/' or one a sibling
// already holds. Changing only the case of the album's own name is allowed.
// A missing album, or another account's, returns an error wrapping
// sql.ErrNoRows.
func RenameAlbum(ctx context.Context, params RenameAlbumParams) (db.PhotoAlbum,

	error) {
	if err := checkSlash(params.Name); err != nil {
		return db.PhotoAlbum{},

			err
	}
	current, err := params.Queries.GetAlbum(ctx, db.GetAlbumParams{ID: params.ID, UserID: params.UserID})
	if err != nil {
		return db.PhotoAlbum{},

			err
	}
	if err := checkName(params.Name, current.ParentID); err != nil {
		return db.PhotoAlbum{},

			err
	}
	album, err := params.Queries.RenameAlbum(ctx, db.RenameAlbumParams{
		Name:   params.Name,
		ID:     params.ID,
		UserID: params.UserID,
	})
	if err != nil {
		return db.PhotoAlbum{},

			nameConflictOr(err)
	}
	return album, nil
}

// MoveAlbum moves an album, refusing a parent that already holds an album with
// its name. A missing album, or another account's, returns an error wrapping
// sql.ErrNoRows.
func MoveAlbum(ctx context.Context, params MoveAlbumParams) (db.PhotoAlbum,

	error) {
	current, err := params.Queries.GetAlbum(ctx, db.GetAlbumParams{ID: params.ID, UserID: params.UserID})
	if err != nil {
		return db.PhotoAlbum{},

			err
	}
	if err := checkName(current.Name, params.ParentID); err != nil {
		return db.PhotoAlbum{},

			err
	}
	album, err := params.Queries.MoveAlbum(ctx, db.MoveAlbumParams{
		ParentID: params.ParentID,
		ID:       params.ID,
		UserID:   params.UserID,
	})
	if err != nil {
		return db.PhotoAlbum{},

			nameConflictOr(err)
	}
	return album, nil
}

// checkSlash refuses a name containing the album path separator.
func checkSlash(name string) error {
	if strings.Contains(name, "/") {
		return ErrNameHasSlash
	}
	return nil
}

// checkName applies checkSlash, then reserves the Favorites name at the root.
// Once the system album exists the unique index already refuses the name; this
// covers the window before EnsureFavoritesAlbum has run, when a user album
// taking the name would make that insert fail.
func checkName(name string, parentID sql.NullInt64) error {
	if err := checkSlash(name); err != nil {
		return err
	}
	if !parentID.Valid && strings.EqualFold(name, favorites.FavoritesAlbumName) {
		return ErrNameConflict
	}
	return nil
}

// nameConflictOr turns a unique-constraint failure into ErrNameConflict. The
// only unique index a user album can hit is idx_photo_albums_sibling_name.
func nameConflictOr(err error) error {
	if sqlutil.IsUniqueConstraintErr(err) {
		return ErrNameConflict
	}
	return err
}

// sortItems orders items by sortBy and order in place, defaulting to the
// added_at DESC order ListAlbumItems already returns for a zero-value or
// unrecognized sortBy/order (#2509). photoutil.SortTaken orders by takenAt,
// keyed by item ID, standing in added_at for an item missing from it.
func sortItems(items []db.PhotoAlbumItem, sortBy, order string, takenAt map[int64]time.Time) {
	ascending := order == photos.OrderAsc
	if sortBy == photos.SortName {
		sort.Slice(items, func(i, j int) bool {
			ni := strings.ToLower(path.Base(items[i].RelPath))
			nj := strings.ToLower(path.Base(items[j].RelPath))
			if ascending {
				return ni < nj
			}
			return ni > nj
		})
		return
	}
	if sortBy == photos.SortTaken {
		date := func(item db.PhotoAlbumItem) time.Time {
			if t, ok := takenAt[item.ID]; ok {
				return t
			}
			return item.AddedAt
		}
		sort.SliceStable(items, func(i, j int) bool {
			if ascending {
				return date(items[i]).Before(date(items[j]))
			}
			return date(items[i]).After(date(items[j]))
		})
		return
	}
	if ascending {
		sort.SliceStable(items, func(i, j int) bool {
			return items[i].AddedAt.Before(items[j].AddedAt)
		})
	}
}

// stackItems groups result's items into stacks, as the library does, and
// moves each stack's members together (#4184). Only the album's own items
// are grouped: an album holding two frames of a burst shows a stack of two.
func stackItems(ctx context.Context, queries db.Querier, result *ListItemsResult) error {
	stored, err := photos.StackSignals(photos.StackSignalsParams{Ctx: ctx, Queries: queries})
	if err != nil {
		return err
	}
	key := func(item db.PhotoAlbumItem) photos.DuplicatePhoto {
		return photos.DuplicatePhoto{DeviceSerial: item.DeviceSerial, RelPath: accessutil.Canonical(item.RelPath)}
	}
	var members []photos.StackMember
	for _, item := range result.Items {
		if strings.HasPrefix(vfs.MimeTypeForName(item.RelPath), "video/") {
			continue
		}
		member := stored[key(item)]
		member.Photo = key(item)
		members = append(members, member)
	}
	stacks := photos.GroupStacks(photos.GroupStacksParams{Members: members}).Stacks
	result.Stacks = map[int64]photos.StackInfo{}
	for _, item := range result.Items {
		if info, ok := stacks[key(item)]; ok {
			result.Stacks[item.ID] = info
		}
	}
	result.Items = photos.OrderStacks(result.Items, key, stacks)
	return nil
}
