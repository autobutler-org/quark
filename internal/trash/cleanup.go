package trash

import (
	"context"
	"errors"
	"log"
	"path/filepath"
	"strings"
	"sync"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/reading"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// FinishDeleteParams describes post-trash access row updates, event publishing, and async DB cleanup.
type FinishDeleteParams struct {
	Background *sync.WaitGroup
	Database   *db.DatabaseSqlc
	EventBus   *eventbus.Bus
	Serial     string
	RootDir    string
	FilePaths  []string
	Trashed    TrashResult
	TrashErr   error
}

// FinishDelete moves access rows and book corrections for trashed items into the
// trash, returns any trash error, publishes the trash-changed and delete events
// synchronously, and schedules async DB cleanup for the deleted paths.
func FinishDelete(params FinishDeleteParams) error {
	for _, item := range params.Trashed.Trashed {
		if _, rowErr := accessutil.MoveRows(accessutil.MoveRowsParams{
			Ctx:       context.Background(),
			Database:  params.Database,
			EventBus:  params.EventBus,
			OldSerial: params.Serial,
			OldPath:   item.OriginalPath,
			NewSerial: params.Serial,
			NewPath:   storageutil.TrashPath(item.TrashName, ""),
		}); rowErr != nil {
			log.Printf("quark: delete cleanup: move access rows for %q into the trash (serial=%q): %v",
				item.OriginalPath, params.Serial, rowErr)
		}
		if params.Database == nil {
			continue
		}
		if rowErr := reading.MoveBookEdits(context.Background(), params.Database.Queries, params.Serial, item.OriginalPath,
			params.Serial, storageutil.TrashPath(item.TrashName, "")); rowErr != nil {
			log.Printf("quark: delete cleanup: move book corrections for %q into the trash (serial=%q): %v",
				item.OriginalPath, params.Serial, rowErr)
		}
	}
	if params.TrashErr != nil {
		return params.TrashErr
	}

	bus := params.EventBus
	database := params.Database
	serial := params.Serial
	relPaths := make([]string, len(params.FilePaths))
	for i, p := range params.FilePaths {
		relPaths[i] = filepath.ToSlash(filepath.Join(params.RootDir, p))
	}

	// Publish before returning so HTTP handlers never answer before the event
	// stream knows the files are gone; Publish never blocks.
	if bus != nil {
		bus.Publish(eventbus.Event{Kind: eventbus.EventTrashChanged, DeviceSerial: serial})
		for _, p := range relPaths {
			bus.Publish(eventbus.Event{
				Kind:         eventbus.EventDelete,
				Path:         p,
				DeviceSerial: serial,
			})
		}
	}
	if database == nil || len(relPaths) == 0 {
		return nil
	}

	// Drop backup upload provenance and content hashes synchronously before
	// returning so known-hashes and backup-devices immediately reflect the
	// delete without a stale-read window (#3701).
	syncCtx := context.Background()
	for _, p := range relPaths {
		key := strings.TrimPrefix(filepath.ToSlash(filepath.Clean(p)), "/")
		if key == "." {
			key = ""
		}
		if err := database.Queries.DeletePhotoBackupUploadsUnder(syncCtx, db.DeletePhotoBackupUploadsUnderParams{
			DeviceSerial: serial,
			RelPath:      key,
		}); err != nil {
			log.Printf("quark: delete cleanup: remove backup records for %q (serial=%q): %v", p, serial, err)
		}
		if err := database.Queries.DeletePhotoHashesUnder(syncCtx, db.DeletePhotoHashesUnderParams{
			DeviceSerial: serial,
			RelPath:      key,
		}); err != nil {
			log.Printf("quark: delete cleanup: remove photo hashes for %q (serial=%q): %v", p, serial, err)
		}
		if err := database.Queries.DeleteFileHashesUnder(syncCtx, db.DeleteFileHashesUnderParams{
			DeviceSerial: serial,
			RelPath:      key,
		}); err != nil {
			log.Printf("quark: delete cleanup: remove file hashes for %q (serial=%q): %v", p, serial, err)
		}
	}
	if _, err := database.Queries.BumpPhotoHashEpoch(syncCtx); err != nil {
		log.Printf("quark: delete cleanup: bump photo hash epoch: %v", err)
	}

	cleanup := func() {
		for _, p := range relPaths {
			ctx := context.Background()
			key := strings.TrimPrefix(filepath.ToSlash(filepath.Clean(p)), "/")
			if key == "." {
				key = ""
			}
			if err := database.Queries.DeletePhotoFromAllAlbums(ctx, db.DeletePhotoFromAllAlbumsParams{
				DeviceSerial: serial,
				RelPath:      key,
			}); err != nil {
				log.Printf("quark: delete cleanup: remove album items for %q (serial=%q): %v", p, serial, err)
			}
			if err := database.Queries.DeleteAlbumExclusionsUnder(ctx, db.DeleteAlbumExclusionsUnderParams{
				DeviceSerial: serial,
				RelPath:      key,
			}); err != nil {
				log.Printf("quark: delete cleanup: remove collection exclusions for %q (serial=%q): %v", p, serial, err)
			}
			if err := database.Queries.DeleteFavoritesUnder(ctx, db.DeleteFavoritesUnderParams{
				DeviceSerial: serial,
				RelPath:      key,
			}); err != nil {
				log.Printf("quark: delete cleanup: remove favorites for %q (serial=%q): %v", p, serial, err)
			}
			if err := reading.DeleteUnder(ctx, database.Queries, serial, key); err != nil {
				log.Printf("quark: delete cleanup: update reading state, reading days, book marks and collection items for %q (serial=%q): %v", p, serial, err)
			}
			if err := database.Queries.DeletePhotoImportsUnder(ctx, db.DeletePhotoImportsUnderParams{
				DeviceSerial: serial,
				RelPath:      key,
			}); err != nil {
				log.Printf("quark: delete cleanup: remove import records for %q (serial=%q): %v", p, serial, err)
			}
			if err := database.Queries.DeletePhotoTagItemsUnder(ctx, db.DeletePhotoTagItemsUnderParams{
				DeviceSerial: serial,
				RelPath:      key,
			}); err != nil {
				log.Printf("quark: delete cleanup: remove tags for %q (serial=%q): %v", p, serial, err)
			}
			if err := database.Queries.DeletePhotoRotationsUnder(ctx, db.DeletePhotoRotationsUnderParams{
				DeviceSerial: serial,
				RelPath:      key,
			}); err != nil {
				log.Printf("quark: delete cleanup: remove rotation for %q (serial=%q): %v", p, serial, err)
			}
			if err := database.Queries.DeletePhotoEditsUnder(ctx, db.DeletePhotoEditsUnderParams{
				DeviceSerial: serial,
				RelPath:      key,
			}); err != nil {
				log.Printf("quark: delete cleanup: remove photo edits for %q (serial=%q): %v", p, serial, err)
			}
			if err := database.Queries.DeletePhotoCaptionsUnder(ctx, db.DeletePhotoCaptionsUnderParams{
				DeviceSerial: serial,
				RelPath:      key,
			}); err != nil {
				log.Printf("quark: delete cleanup: remove caption for %q (serial=%q): %v", p, serial, err)
			}
			if err := database.Queries.DeletePhotoKeyFramesUnder(ctx, db.DeletePhotoKeyFramesUnderParams{
				DeviceSerial: serial,
				RelPath:      key,
			}); err != nil {
				log.Printf("quark: delete cleanup: remove key photos for %q (serial=%q): %v", p, serial, err)
			}
		}
	}
	if params.Background != nil {
		params.Background.Go(cleanup)
	} else {
		go cleanup()
	}

	return nil
}

// DropBookEdits forgets the corrections (#5228) to books deleted from the trash
// for good. paths are the items removed, each a storageutil.TrashPath. The
// files are gone by now, so a failure is logged rather than returned.
func DropBookEdits(ctx context.Context, database *db.DatabaseSqlc, serial string, paths []string) {
	if database == nil {
		return
	}
	for _, p := range paths {
		if err := database.Queries.DeleteBookEditsUnder(ctx, db.DeleteBookEditsUnderParams{
			DeviceSerial: serial,
			RelPath:      accessutil.Canonical(p),
		}); err != nil {
			log.Printf("quark: trash: remove book corrections for %q (serial=%q): %v", p, serial, err)
		}
	}
}

// IsDeviceNotFound reports whether err wraps storageutil.ErrDeviceNotFound.
func IsDeviceNotFound(err error) bool {
	return errors.Is(err, storageutil.ErrDeviceNotFound)
}
