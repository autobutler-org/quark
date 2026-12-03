package albumutil

import (
	"context"
	"database/sql"
	"path"
	"sort"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/favoritesutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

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
	if !parentID.Valid && strings.EqualFold(name, favoritesutil.FavoritesAlbumName) {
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
	ascending := order == photoutil.OrderAsc
	if sortBy == photoutil.SortName {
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
	if sortBy == photoutil.SortTaken {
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
	stored, err := photoutil.StackSignals(photoutil.StackSignalsParams{Ctx: ctx, Queries: queries})
	if err != nil {
		return err
	}
	key := func(item db.PhotoAlbumItem) photoutil.DuplicatePhoto {
		return photoutil.DuplicatePhoto{DeviceSerial: item.DeviceSerial, RelPath: accessutil.Canonical(item.RelPath)}
	}
	var members []photoutil.StackMember
	for _, item := range result.Items {
		if strings.HasPrefix(vfs.MimeTypeForName(item.RelPath), "video/") {
			continue
		}
		member := stored.Signals[key(item)]
		member.Photo = key(item)
		members = append(members, member)
	}
	stacks := photoutil.GroupStacks(photoutil.GroupStacksParams{Members: members}).Stacks
	result.Stacks = map[int64]photoutil.StackInfo{}
	for _, item := range result.Items {
		if info, ok := stacks[key(item)]; ok {
			result.Stacks[item.ID] = info
		}
	}
	result.Items = photoutil.OrderStacks(result.Items, key, stacks)
	return nil
}
