// Package albumutil holds the photo album writes that carry naming rules: an
// album name cannot contain '/', and it is unique among its siblings ignoring
// case. Root albums are siblings of each other, and of the system Favorites
// album. Albums belong to one account (#1912): the siblings are that account's
// own, and another account's album reads as missing.
//
// The database enforces uniqueness with idx_photo_albums_sibling_name, so a
// concurrent request that slips past any check still fails here as
// ErrNameConflict. HTTP concerns stay with the caller, which maps the sentinel
// errors below (and sql.ErrNoRows for a missing album) onto status codes.
package albumutil

import (
	"context"
	"database/sql"
	"net/http"
	"path"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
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
type RenameAlbumResult struct {
	Album db.PhotoAlbum
}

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
type MoveAlbumResult struct {
	Album db.PhotoAlbum
}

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
type CountItemsResult struct {
	Count int64
}

// CountItems counts an album's items the caller can read, so an album they can
// see does not reveal how many photos it holds that they cannot, nor count
// the caller's own private photos. An admin with no private photo of their
// own is counted with one COUNT query, as before.
func CountItems(ctx context.Context, params CountItemsParams) (CountItemsResult, error) {
	if params.Access.Principal().IsAdmin && !params.Visibility.HasPrivate() {
		count, err := params.Queries.CountAlbumItems(ctx, params.AlbumID)
		return CountItemsResult{Count: count}, err
	}
	items, err := params.Queries.ListAlbumItems(ctx, params.AlbumID)
	if err != nil {
		return CountItemsResult{}, err
	}
	var count int64
	for _, item := range items {
		if params.Access.Check(item.DeviceSerial, item.RelPath, accessutil.Read).Readable &&
			params.Visibility.InAlbums(item.DeviceSerial, item.RelPath) {
			count++
		}
	}
	return CountItemsResult{Count: count}, nil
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
	// Query keeps the items whose file name contains it, ignoring case.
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
	Stacks map[int64]photoutil.StackInfo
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
	visible := make([]db.PhotoAlbumItem, 0, len(items))
	for _, item := range items {
		if params.Access.Check(item.DeviceSerial, item.RelPath, accessutil.Read).Readable &&
			params.Visibility.InAlbums(item.DeviceSerial, item.RelPath) &&
			photoutil.NameMatches(path.Base(item.RelPath), params.Query) &&
			(params.Keep == nil || params.Keep(item.DeviceSerial, item.RelPath)) {
			visible = append(visible, item)
		}
	}
	var takenAt map[int64]time.Time
	if params.Sort == photoutil.SortTaken {
		taken, err := photoutil.TakenDates(photoutil.TakenDatesParams{Ctx: ctx, Queries: params.Queries})
		if err != nil {
			return ListItemsResult{}, err
		}
		takenAt = map[int64]time.Time{}
		for _, item := range visible {
			key := photoutil.DuplicatePhoto{DeviceSerial: item.DeviceSerial, RelPath: accessutil.Canonical(item.RelPath)}
			if t, ok := taken.Dates[key]; ok {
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
func RenameAlbum(ctx context.Context, params RenameAlbumParams) (RenameAlbumResult, error) {
	if err := checkSlash(params.Name); err != nil {
		return RenameAlbumResult{}, err
	}
	current, err := params.Queries.GetAlbum(ctx, db.GetAlbumParams{ID: params.ID, UserID: params.UserID})
	if err != nil {
		return RenameAlbumResult{}, err
	}
	if err := checkName(params.Name, current.ParentID); err != nil {
		return RenameAlbumResult{}, err
	}
	album, err := params.Queries.RenameAlbum(ctx, db.RenameAlbumParams{
		Name:   params.Name,
		ID:     params.ID,
		UserID: params.UserID,
	})
	if err != nil {
		return RenameAlbumResult{}, nameConflictOr(err)
	}
	return RenameAlbumResult{Album: album}, nil
}

// MoveAlbum moves an album, refusing a parent that already holds an album with
// its name. A missing album, or another account's, returns an error wrapping
// sql.ErrNoRows.
func MoveAlbum(ctx context.Context, params MoveAlbumParams) (MoveAlbumResult, error) {
	current, err := params.Queries.GetAlbum(ctx, db.GetAlbumParams{ID: params.ID, UserID: params.UserID})
	if err != nil {
		return MoveAlbumResult{}, err
	}
	if err := checkName(current.Name, params.ParentID); err != nil {
		return MoveAlbumResult{}, err
	}
	album, err := params.Queries.MoveAlbum(ctx, db.MoveAlbumParams{
		ParentID: params.ParentID,
		ID:       params.ID,
		UserID:   params.UserID,
	})
	if err != nil {
		return MoveAlbumResult{}, nameConflictOr(err)
	}
	return MoveAlbumResult{Album: album}, nil
}
