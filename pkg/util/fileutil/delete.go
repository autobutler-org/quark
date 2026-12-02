package fileutil

import (
	"context"
	"errors"
	"fmt"
	"log"
	"path/filepath"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/trashutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// MaxDeleteFiles is the most paths one DeleteFiles call takes. Each path is
// access-checked and trashed in turn, so an unbounded batch is an unbounded
// amount of work for one request (#2574).
const MaxDeleteFiles = 1000

// DeleteFilesParams moves a batch of files to the device's trash. The
// filesystem half returns in under a second even for a large batch; the
// database and event-bus cleanup it leaves behind is dispatched in the
// background.
type DeleteFilesParams struct {
	// Registry holds the device's namespace, whose trash the files go to.
	Registry vfs.Registry
	// EventBus is told about every deleted path, and that the trash changed.
	EventBus *eventbus.Bus
	// Database holds the album membership, favorite and rotation rows to clean up. Nil
	// skips that half.
	Database *db.DatabaseSqlc
	// RootDir is the directory the paths are relative to.
	RootDir string
	// FilePaths are the files to delete.
	FilePaths []string
	// Serial identifies the device, empty for the internal one.
	Serial string
	// TrashedBy is the user deleting the files, recorded so the trash shows
	// each item to the people it concerns (#1905).
	TrashedBy int64
}

// DeleteFilesResult reports a completed delete. The background cleanup it
// started may still be running.
type DeleteFilesResult struct{}

// ValidateDeleteFiles refuses a batch DeleteFiles could never carry out: one
// over MaxDeleteFiles, or one with a path that is empty, names the files
// directory itself, climbs out of it, or reaches into the trash. It needs
// neither storage nor a database, so a handler can call it before it checks
// access to every path. The error is an [InvalidRequestError].
func ValidateDeleteFiles(params DeleteFilesParams) error {
	if len(params.FilePaths) > MaxDeleteFiles {
		return &InvalidRequestError{Err: fmt.Errorf(
			"too many file paths: %d, at most %d per request", len(params.FilePaths), MaxDeleteFiles)}
	}
	for _, p := range params.FilePaths {
		rel := filepath.Join(".", params.RootDir, p)
		if rel == "." || climbsOut(rel) || storageutil.IsTrashPath(rel) {
			return invalidPath(p)
		}
	}
	return nil
}

// DeleteFiles moves files to the trash and starts the cleanup their absence
// implies. Every device trashes, the internal one included (#1814), through its
// namespace's vfs.Trasher: vfs.VFS.Delete is permanent, and a user delete is
// "move to trash" (#2641).
func DeleteFiles(params DeleteFilesParams) (DeleteFilesResult, error) {
	if err := ValidateDeleteFiles(params); err != nil {
		return DeleteFilesResult{}, err
	}

	// A rename into the trash is a metadata-only op, microseconds on an SD card.
	trashed, err := trashutil.Trash(trashParams(params))
	return DeleteFilesResult{}, finishDelete(params, trashed, err)
}

// trashParams is the trash half of a DeleteFiles call.
func trashParams(params DeleteFilesParams) trashutil.TrashParams {
	return trashutil.TrashParams{
		Device: trashutil.Device{
			Registry: params.Registry,
			Serial:   params.Serial,
		},
		RootDir:   params.RootDir,
		Paths:     params.FilePaths,
		TrashedBy: params.TrashedBy,
	}
}

// finishDelete follows a trash of params' paths: it moves the access rows of
// whatever was trashed, then, when the trash succeeded, dispatches the event
// bus and database cleanup in the background. trashErr is the trash's error,
// returned as the handler should see it.
func finishDelete(params DeleteFilesParams, trashed trashutil.TrashResult, trashErr error) error {
	// Access rows follow each item into the trash before this returns, so
	// nothing created at the old path afterwards inherits them (#1905). That
	// includes the items a failed batch moved before it stopped.
	for _, item := range trashed.Trashed {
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
	}
	if trashErr != nil {
		if errors.Is(trashErr, storageutil.ErrDeviceNotFound) {
			return notFound(trashErr)
		}
		return trashErr
	}

	// ── Phase 2: async cleanup — event bus + DB ──────────────────────────────
	// Capture everything the goroutine needs before the context is cancelled.
	bus := params.EventBus
	database := params.Database
	serial := params.Serial
	// The paths are relative to RootDir; everything downstream (the search
	// index, the file index, the album rows) keys on the path relative to the
	// files directory.
	relPaths := make([]string, len(params.FilePaths))
	for i, p := range params.FilePaths {
		relPaths[i] = filepath.ToSlash(filepath.Join(params.RootDir, p))
	}

	go func() {
		bus.Publish(eventbus.Event{Kind: eventbus.EventTrashChanged, DeviceSerial: serial})
		for _, p := range relPaths {
			bus.Publish(eventbus.Event{
				Kind:         eventbus.EventDelete,
				Path:         p,
				DeviceSerial: serial,
			})
			if database == nil {
				continue
			}
			ctx := context.Background()
			key := dbRelPath(p)
			// Each matches the path and everything under it, so a deleted
			// folder takes its contents' rows with it.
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
			if err := database.Queries.DeletePhotoBackupUploadsUnder(ctx, db.DeletePhotoBackupUploadsUnderParams{
				DeviceSerial: serial,
				RelPath:      key,
			}); err != nil {
				log.Printf("quark: delete cleanup: remove backup records for %q (serial=%q): %v", p, serial, err)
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
			if err := database.Queries.DeletePhotoHashesUnder(ctx, db.DeletePhotoHashesUnderParams{
				DeviceSerial: serial,
				RelPath:      key,
			}); err != nil {
				log.Printf("quark: delete cleanup: remove photo hashes for %q (serial=%q): %v", p, serial, err)
			}
		}
	}()

	return nil
}
