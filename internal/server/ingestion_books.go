package server

import (
	"context"
	"database/sql"
	"errors"
	"log"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/pkg/util/audiobookutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// bookExtractor keeps the book library (#4884) current: an upload, move,
// rename, delete or drive change updates its rows, and the pipeline's device
// walk backfills what is already there through a books.DeviceScan, which
// reads changed books on a small pool and skips unchanged ones.
type bookExtractor struct {
	db       *sql.DB
	registry vfs.Registry
	changes  *libraryChanges
}

func newBookExtractor(bus *eventbus.Bus, sqlDB *sql.DB, registry vfs.Registry) *bookExtractor {
	return &bookExtractor{
		db:       sqlDB,
		registry: registry,
		changes:  newLibraryChanges(bus, eventbus.EventBookLibraryChanged, libraryChangedDelay),
	}
}

func (*bookExtractor) Name() string { return "books" }

func (*bookExtractor) Matches(relPath string) bool {
	return books.IsBookPath(relPath) || books.IsChapterPath(relPath)
}

// logErr logs a failure unless the server is shutting down.
func (*bookExtractor) logErr(ctx context.Context, format string, args ...any) {
	if ctx.Err() == nil {
		log.Printf("[book-indexer] "+format, args...)
	}
}

func (e *bookExtractor) OnFile(ctx context.Context, file indexutil.ScannedFile) {
	fileCtx, cancel := context.WithTimeout(ctx, books.FileTimeout)
	defer cancel()
	indexed, err := books.IndexPath(fileCtx, e.db, file.FS, file.Serial, file.RelPath)
	switch {
	case err != nil && !errors.Is(err, vfs.ErrNotFound):
		e.logErr(ctx, "index %s: %v", file.RelPath, err)
	case indexed:
		e.changes.changed(file.Serial)
	}
}

func (e *bookExtractor) OnDelete(ctx context.Context, serial, relPath string) {
	n, err := books.DeletePath(ctx, e.db, serial, relPath)
	switch {
	case err != nil:
		e.logErr(ctx, "delete %s: %v", relPath, err)
	case n > 0:
		e.changes.changed(serial)
	}
	// Deleting a chapter file inside a folder audiobook updates or drops the
	// folder's row.
	if e.registry != nil && audiobookutil.IsAudioFile(relPath) {
		if folder := audiobookutil.FolderOf(relPath); folder != "" {
			if fsys, fsErr := vfs.FilesFS(e.registry, serial); fsErr == nil {
				fileCtx, cancel := context.WithTimeout(ctx, books.FileTimeout)
				changed, idxErr := books.IndexAudiobookFolder(fileCtx, e.db, fsys, serial, folder)
				cancel()
				if idxErr != nil && !errors.Is(idxErr, vfs.ErrNotFound) {
					e.logErr(ctx, "reindex audiobook folder %s: %v", folder, idxErr)
				} else if changed {
					e.changes.changed(serial)
				}
			}
		}
	}
}

func (e *bookExtractor) OnMove(ctx context.Context, fsys vfs.VFS, serial, oldPath, newPath string) {
	moved, err := books.MovePath(ctx, e.db, serial, oldPath, newPath)
	if err != nil {
		e.logErr(ctx, "move %s to %s: %v", oldPath, newPath, err)
		return
	}
	// A move drops the old rows when the destination is not a book; it is
	// cheaper to announce a change than to tell those cases apart.
	e.changes.changed(serial)
	if fsys != nil {
		if moved == 0 && e.Matches(newPath) {
			e.OnFile(ctx, indexutil.ScannedFile{Serial: serial, RelPath: newPath, FS: fsys})
		}
		indexLeftBackup(ctx, e, fsys, serial, oldPath, newPath)
		if audiobookutil.IsAudioFile(oldPath) {
			if oldDir := audiobookutil.FolderOf(oldPath); oldDir != "" {
				fileCtx, cancel := context.WithTimeout(ctx, books.FileTimeout)
				_, _ = books.IndexAudiobookFolder(fileCtx, e.db, fsys, serial, oldDir)
				cancel()
			}
		}
	}
}

func (e *bookExtractor) OnDeviceDrop(ctx context.Context, serial string) {
	if _, err := books.DropDevice(ctx, e.db, serial); err != nil {
		e.logErr(ctx, "drop %s: %v", vfs.FilesNamespace(serial), err)
		return
	}
	e.changes.flush(serial)
}

func (e *bookExtractor) BeginDeviceScan(ctx context.Context, serial string, fsys vfs.VFS) indexutil.DeviceScanSession {
	if fsys == nil {
		return nil
	}
	scan, err := books.NewDeviceScan(ctx, e.db, fsys, serial)
	if err != nil {
		e.logErr(ctx, "begin scan %s: %v", vfs.FilesNamespace(serial), err)
		return nil
	}
	return &bookScanSession{ext: e, serial: serial, scan: scan}
}

type bookScanSession struct {
	ext    *bookExtractor
	serial string
	scan   *books.DeviceScan
	err    error
}

func (s *bookScanSession) OnScannedDir(ctx context.Context, relPath string) {
	if s.err == nil {
		s.err = s.scan.Visit(ctx, vfs.FileInfo{Path: relPath, IsDir: true})
	}
}

func (s *bookScanSession) OnScannedFile(ctx context.Context, file indexutil.ScannedFile) {
	if s.err == nil {
		s.err = s.scan.Visit(ctx, file.Info)
	}
}

func (s *bookScanSession) Finish(ctx context.Context, completed bool) {
	res, err := s.scan.Finish(ctx, completed && s.err == nil)
	if err == nil {
		err = s.err
	}
	if err != nil {
		s.ext.logErr(ctx, "backfill %s: %v", vfs.FilesNamespace(s.serial), err)
	} else {
		log.Printf(
			"[book-indexer] backfill %s: scanned %d, read %d, unchanged %d, failed %d, dropped %d",
			vfs.FilesNamespace(s.serial), res.Scanned, res.Indexed, res.Unchanged, res.Failed, res.Deleted,
		)
	}
	if res.Changed() {
		s.ext.changes.flush(s.serial)
	}
}
