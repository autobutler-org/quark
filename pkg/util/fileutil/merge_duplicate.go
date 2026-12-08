package fileutil

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"log"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/trashutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// ErrMergeNeedsDatabase reports a duplicate merge with no database to carry
// the rows in.
var ErrMergeNeedsDatabase = errors.New("merging duplicates needs a database")

// MergeDuplicateParams deletes one copy of a duplicated photo and carries what
// was done with it onto a copy that is kept (#4185).
type MergeDuplicateParams struct {
	// Ctx bounds the merge.
	Ctx context.Context
	// Registry holds the namespace of the deleted copy's device.
	Registry vfs.Registry
	// EventBus is told about the delete, as DeleteFiles tells it.
	EventBus *eventbus.Bus
	// Database holds the favorite, album, tag and rotation rows carried. Required.
	Database *db.DatabaseSqlc
	// KeepSerial and KeepPath name the copy that stays and receives the rows.
	KeepSerial string
	KeepPath   string
	// DeleteSerial and DeletePath name the copy that goes to the trash.
	DeleteSerial string
	DeletePath   string
	// TrashedBy is the user deleting the copy (#1905).
	TrashedBy int64
	// ReadableBy reports whether an account may read the kept copy. A
	// favorite, album membership or tag of an account that may not is dropped
	// with the deleted copy rather than carried. Nil carries every account's
	// rows.
	ReadableBy func(userID int64, serial, relPath string) (bool, error)
}

// MergeDuplicateResult reports a completed merge. The delete's background
// cleanup may still be running.
type MergeDuplicateResult struct{}

// MergeDuplicate moves a duplicate copy to the trash after carrying its rows
// onto the copy that is kept: every account's favorite, album membership and
// tags, for the accounts that can read the kept copy, and its rotation when
// the kept copy has none of its own. An album or tag that held both copies
// holds the kept one once, and a carried row keeps the time it was first made,
// so the album keeps its order.
//
// The carry and the trash share one transaction: a trash that fails rolls the
// carry back, so both copies and their rows stay as they were. Whatever is
// left on the deleted copy afterwards, the rows of accounts that cannot read
// the kept copy, is dropped by DeleteFiles' usual cleanup.
func MergeDuplicate(params MergeDuplicateParams) (MergeDuplicateResult, error) {
	keepPath, deletePath := dbRelPath(params.KeepPath), dbRelPath(params.DeletePath)
	if keepPath == "" || climbsOut(params.KeepPath) {
		return MergeDuplicateResult{}, invalidPath(params.KeepPath)
	}
	if params.KeepSerial == params.DeleteSerial && keepPath == deletePath {
		return MergeDuplicateResult{}, &InvalidRequestError{Err: fmt.Errorf("cannot merge %q into itself", params.KeepPath)}
	}
	deleteParams := DeleteFilesParams{
		Registry:  params.Registry,
		EventBus:  params.EventBus,
		Database:  params.Database,
		FilePaths: []string{deletePath},
		Serial:    params.DeleteSerial,
		TrashedBy: params.TrashedBy,
	}
	if err := ValidateDeleteFiles(deleteParams); err != nil {
		return MergeDuplicateResult{}, err
	}
	if params.Database == nil {
		return MergeDuplicateResult{}, ErrMergeNeedsDatabase
	}
	// The kept copy has to be there, or the merge would trash the last one.
	keepFS, err := FilesVFS(params.Registry, params.KeepSerial)
	if err != nil {
		return MergeDuplicateResult{}, notFound(err)
	}
	if _, err := keepFS.Stat(params.Ctx, keepPath); err != nil {
		if errors.Is(err, vfs.ErrNotFound) {
			return MergeDuplicateResult{}, notFound(fmt.Errorf("the copy to keep is gone: %w", err))
		}
		return MergeDuplicateResult{}, err
	}

	// Access is read before the transaction, which on SQLite holds the write
	// lock: loading an account's access reads through the pool.
	readers, err := readersOf(params, deletePath, keepPath)
	if err != nil {
		return MergeDuplicateResult{}, err
	}

	var trashed trashutil.TrashResult
	var trashErr error
	txErr := db.InTx(params.Ctx, params.Database.Db, func(q db.Querier) error {
		if err := carryPhotoRows(params.Ctx, q, params.DeleteSerial, deletePath, params.KeepSerial, keepPath, readers); err != nil {
			return err
		}
		trashed, trashErr = trashutil.Trash(trashParams(deleteParams))
		return trashErr
	})
	if trashErr == nil && len(trashed.Trashed) == 0 {
		// The carry failed and nothing was trashed.
		return MergeDuplicateResult{}, txErr
	}
	if trashErr == nil && txErr != nil {
		// The copy is in the trash but its rows did not commit onto the kept
		// one. Restoring it from the trash brings nothing back either, so the
		// delete is finished as an ordinary one.
		log.Printf("quark: merge duplicate: carry rows from %q to %q (serial=%q): %v",
			deletePath, keepPath, params.KeepSerial, txErr)
	}
	return MergeDuplicateResult{}, finishDelete(deleteParams, trashed, trashErr)
}

// readersOf reports, for every account with a favorite, album or tag on the
// deleted copy, whether it may read the kept copy. An album with no owner is
// left out, and its row dropped.
func readersOf(params MergeDuplicateParams, deletePath, keepPath string) (map[int64]bool, error) {
	q := params.Database.Queries
	favorites, err := q.ListFavoritesAt(params.Ctx, db.ListFavoritesAtParams{DeviceSerial: params.DeleteSerial, RelPath: deletePath})
	if err != nil {
		return nil, err
	}
	items, err := q.ListAlbumItemsAt(params.Ctx, db.ListAlbumItemsAtParams{DeviceSerial: params.DeleteSerial, RelPath: deletePath})
	if err != nil {
		return nil, err
	}
	tagItems, err := q.ListPhotoTagItemsAt(params.Ctx, db.ListPhotoTagItemsAtParams{DeviceSerial: params.DeleteSerial, RelPath: deletePath})
	if err != nil {
		return nil, err
	}
	accounts := make([]int64, 0, len(favorites)+len(items)+len(tagItems))
	for _, f := range favorites {
		accounts = append(accounts, f.UserID)
	}
	for _, item := range items {
		if item.UserID.Valid {
			accounts = append(accounts, item.UserID.Int64)
		}
	}
	for _, item := range tagItems {
		accounts = append(accounts, item.UserID)
	}
	readers := map[int64]bool{}
	for _, id := range accounts {
		if _, seen := readers[id]; seen {
			continue
		}
		readable := true
		if params.ReadableBy != nil {
			if readable, err = params.ReadableBy(id, params.KeepSerial, keepPath); err != nil {
				return nil, err
			}
		}
		readers[id] = readable
	}
	return readers, nil
}

// carryPhotoRows copies the favorites, album items and tags of the photo at
// from onto the photo at to, for the accounts readers allows, and its rotation
// when to has none. The rows at from stay for the delete's cleanup to drop.
func carryPhotoRows(ctx context.Context, q db.Querier, fromSerial, fromPath, toSerial, toPath string, readers map[int64]bool) error {
	favorites, err := q.ListFavoritesAt(ctx, db.ListFavoritesAtParams{DeviceSerial: fromSerial, RelPath: fromPath})
	if err != nil {
		return err
	}
	for _, f := range favorites {
		if !readers[f.UserID] {
			continue
		}
		if err := q.CopyFavorite(ctx, db.CopyFavoriteParams{
			UserID: f.UserID, DeviceSerial: toSerial, RelPath: toPath, CreatedAt: f.CreatedAt,
		}); err != nil {
			return err
		}
	}
	items, err := q.ListAlbumItemsAt(ctx, db.ListAlbumItemsAtParams{DeviceSerial: fromSerial, RelPath: fromPath})
	if err != nil {
		return err
	}
	for _, item := range items {
		if !item.UserID.Valid || !readers[item.UserID.Int64] {
			continue
		}
		if err := q.CopyAlbumItem(ctx, db.CopyAlbumItemParams{
			AlbumID: item.AlbumID, DeviceSerial: toSerial, RelPath: toPath, AddedAt: item.AddedAt,
		}); err != nil {
			return err
		}
	}
	tagItems, err := q.ListPhotoTagItemsAt(ctx, db.ListPhotoTagItemsAtParams{DeviceSerial: fromSerial, RelPath: fromPath})
	if err != nil {
		return err
	}
	for _, item := range tagItems {
		if !readers[item.UserID] {
			continue
		}
		if err := q.CopyPhotoTagItem(ctx, db.CopyPhotoTagItemParams{
			TagID: item.TagID, DeviceSerial: toSerial, RelPath: toPath, AddedAt: item.AddedAt,
		}); err != nil {
			return err
		}
	}
	// A rotation describes the file, so the kept copy's own wins.
	_, err = q.GetPhotoRotation(ctx, db.GetPhotoRotationParams{DeviceSerial: toSerial, RelPath: toPath})
	if !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	quarters, err := q.GetPhotoRotation(ctx, db.GetPhotoRotationParams{DeviceSerial: fromSerial, RelPath: fromPath})
	if errors.Is(err, sql.ErrNoRows) {
		return nil
	}
	if err != nil {
		return err
	}
	return q.UpsertPhotoRotation(ctx, db.UpsertPhotoRotationParams{
		DeviceSerial: toSerial, RelPath: toPath, RotationQuarters: quarters,
	})
}
