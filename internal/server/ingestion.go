package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"log"
	"maps"
	"slices"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/searchutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"

	"github.com/autobutler-org/quark/pkg/vfs"
)

const (
	// musicRescanKind is the jobutil kind of a full music library scan.
	musicRescanKind = music.RescanKind

	// contentIndexTimeout bounds text extraction for one file.
	contentIndexTimeout = 5 * time.Second

	// libraryChangedDelay is the least time between two music_library_changed
	// (or book_library_changed) events for one device while changes keep
	// landing.
	libraryChangedDelay = 2 * time.Second
)

// ingestionSystem wires the single canonical file_index pipeline and its six
// pluggable extractors: content FTS, music metadata, book metadata, photo
// hash/EXIF backfill, content hashes of every other file, and royalty-free
// thumbnail warming.
type ingestionSystem struct {
	index    *indexutil.FileIndex
	pipeline *indexutil.Pipeline
	content  *contentExtractor
	music    *musicExtractor
	books    *bookExtractor
	photos   *photoExtractor
	hashes   *hashExtractor
	thumbs   *thumbnailExtractor
	warmer   *photos.Warmer
}

func newIngestion(deps *Deps) *ingestionSystem {
	idx := indexutil.NewFileIndex(deps.Database)
	deps.FileIndex = idx

	var sqlDB *sql.DB
	var queries db.Querier
	if deps.Database != nil {
		sqlDB = deps.Database.Db
		queries = deps.Database.Queries
	}

	warmer := photos.NewWarmer(photos.WarmerParams{
		Queries:     queries,
		Registry:    deps.VFSRegistry,
		IOSemaphore: deps.IOSemaphore,
	})

	content := newContentExtractor(sqlDB)
	music := newMusicExtractor(deps, sqlDB)
	books := newBookExtractor(deps.EventBus, sqlDB, deps.VFSRegistry)
	hashes := newHashExtractor(deps, queries, idx)
	photos := newPhotoExtractor(deps, queries, idx, warmer)
	photos.done = hashes.Trigger
	thumbs := newThumbnailExtractor(warmer, idx)

	extractors := make([]indexutil.Extractor, 0, 6)
	if sqlDB != nil {
		extractors = append(extractors, content, music, books)
	}
	if queries != nil {
		extractors = append(extractors, photos, hashes, thumbs)
	}

	pipeline := indexutil.NewPipeline(indexutil.PipelineParams{
		Index:      idx,
		Bus:        deps.EventBus,
		Registry:   deps.VFSRegistry,
		Storage:    deps.StorageService,
		Extractors: extractors,
	})

	return &ingestionSystem{
		index:    idx,
		pipeline: pipeline,
		content:  content,
		music:    music,
		books:    books,
		photos:   photos,
		hashes:   hashes,
		thumbs:   thumbs,
		warmer:   warmer,
	}
}

func (s *ingestionSystem) start(ctx context.Context, goLoop func(func())) {
	goLoop(func() { s.warmer.Run(ctx) })
	goLoop(func() { s.photos.run(ctx) })
	goLoop(func() { s.hashes.run(ctx) })
	goLoop(func() { s.pipeline.Run(ctx) })
}

func (s *ingestionSystem) stop() {
	if s.music != nil {
		s.music.stop()
	}
	if s.books != nil {
		s.books.changes.stop()
	}
}

// --- Content FTS extractor ---

type contentExtractor struct {
	db *sql.DB
}

func newContentExtractor(sqlDB *sql.DB) *contentExtractor {
	return &contentExtractor{db: sqlDB}
}

func (*contentExtractor) Name() string { return "content-fts" }

func (*contentExtractor) Matches(relPath string) bool {
	canonical := accessutil.Canonical(relPath)
	return searchutil.IsIndexable(canonical) && !storageutil.IsTrashPath(canonical) && !storageutil.IsBackupPath(canonical)
}

func (e *contentExtractor) OnFile(ctx context.Context, file indexutil.ScannedFile) {
	if e.db == nil {
		return
	}
	fileCtx, cancel := context.WithTimeout(ctx, contentIndexTimeout)
	defer cancel()
	if err := searchutil.IndexFile(fileCtx, e.db, file.FS, file.Serial, file.RelPath); err != nil && ctx.Err() == nil {
		log.Printf("[content-indexer] index %s: %v", file.RelPath, err)
	}
}

func (e *contentExtractor) OnDelete(ctx context.Context, serial, relPath string) {
	if e.db == nil {
		return
	}
	relPath = accessutil.Canonical(relPath)
	if relPath == "" {
		return
	}
	if err := searchutil.DeleteContent(ctx, e.db, serial, relPath); err != nil && ctx.Err() == nil {
		log.Printf("[content-indexer] delete %s: %v", relPath, err)
	}
}

func (e *contentExtractor) OnMove(ctx context.Context, fsys vfs.VFS, serial, oldPath, newPath string) {
	if e.db == nil {
		return
	}
	oldPath = accessutil.Canonical(oldPath)
	if oldPath == "" {
		return
	}
	e.OnDelete(ctx, serial, oldPath)

	newPath = accessutil.Canonical(newPath)
	if newPath == "" || !e.Matches(newPath) || fsys == nil {
		return
	}
	statCtx, cancel := context.WithTimeout(ctx, contentIndexTimeout)
	fi, err := fsys.Stat(statCtx, newPath)
	cancel()
	if err != nil {
		if !errors.Is(err, vfs.ErrNotFound) && ctx.Err() == nil {
			log.Printf("[content-indexer] stat %s: %v", newPath, err)
		}
		return
	}
	if fi.IsDir {
		return
	}
	e.OnFile(ctx, indexutil.ScannedFile{Serial: serial, RelPath: newPath, FS: fsys, Info: fi})
}

func (e *contentExtractor) OnDeviceDrop(ctx context.Context, serial string) {
	if e.db == nil {
		return
	}
	if err := searchutil.DeleteContentBySerial(ctx, e.db, serial); err != nil && ctx.Err() == nil {
		log.Printf("[content-indexer] drop %s: %v", vfs.FilesNamespace(serial), err)
	}
}

func (e *contentExtractor) BeginDeviceScan(_ context.Context, serial string, _ vfs.VFS) indexutil.DeviceScanSession {
	if e.db == nil {
		return nil
	}
	return &contentScanSession{ext: e, serial: serial}
}

type contentScanSession struct {
	ext     *contentExtractor
	serial  string
	scanned int
	indexed int
	failed  int
}

func (s *contentScanSession) OnScannedFile(ctx context.Context, file indexutil.ScannedFile) {
	s.scanned++
	fileCtx, cancel := context.WithTimeout(ctx, contentIndexTimeout)
	err := searchutil.IndexFile(fileCtx, s.ext.db, file.FS, file.Serial, file.RelPath)
	cancel()
	if err != nil {
		s.failed++
		return
	}
	s.indexed++
}

func (s *contentScanSession) Finish(_ context.Context, _ bool) {
	log.Printf(
		"[content-indexer] backfill %s: scanned %d, indexed %d, failed %d",
		vfs.FilesNamespace(s.serial), s.scanned, s.indexed, s.failed,
	)
}

// --- Music track metadata extractor ---

type musicExtractor struct {
	db       *sql.DB
	registry vfs.Registry
	bus      *eventbus.Bus
	jobs     *jobutil.Queue
	changes  *libraryChanges

	// scanMu serializes whole-device scans so the rescan job and pipeline walks
	// never scan the same device concurrently.
	scanMu sync.Mutex
}

func newMusicExtractor(deps *Deps, sqlDB *sql.DB) *musicExtractor {
	return &musicExtractor{
		db:       sqlDB,
		registry: deps.VFSRegistry,
		bus:      deps.EventBus,
		jobs:     deps.JobQueue,
		changes:  newLibraryChanges(deps.EventBus, eventbus.EventMusicLibraryChanged, libraryChangedDelay),
	}
}

func (*musicExtractor) Name() string { return "music" }

func (*musicExtractor) Matches(relPath string) bool {
	return (music.IsAudioPath(relPath) || music.IsPlaylistPath(relPath)) &&
		!storageutil.IsBackupPath(relPath) && !storageutil.IsComputerBackupPath(relPath)
}

func (e *musicExtractor) stop() {
	if e.changes != nil {
		e.changes.stop()
	}
}

// OnStartupBegin queues the rescan job on first start (when the library is
// empty and no scan is on record) so the first full read shows in the jobs
// badge. Subsequent starts participate in the inline incremental walk.
func (e *musicExtractor) OnStartupBegin(ctx context.Context) bool {
	if e.db == nil {
		return false
	}
	if e.firstStart(ctx) {
		if _, err := music.Rescan(music.RescanParams{Ctx: ctx, Jobs: e.jobs}); err != nil {
			log.Printf("[music-indexer] queue the first scan: %v", err)
			return true
		}
		return false
	}
	return true
}

func (*musicExtractor) OnStartupComplete(context.Context) {}

func (e *musicExtractor) firstStart(ctx context.Context) bool {
	if e.jobs == nil || e.db == nil {
		return false
	}
	count, err := db.NewQueries(e.db).CountMusicTracks(ctx, db.CountMusicTracksParams{})
	if err != nil || count > 0 {
		return false
	}
	listed, err := e.jobs.List(ctx, jobutil.ListParams{Kinds: []string{musicRescanKind}})
	return err == nil && len(listed.Jobs) == 0
}

func (e *musicExtractor) OnFile(ctx context.Context, file indexutil.ScannedFile) {
	if e.db == nil {
		return
	}
	if file.Serial == "" && music.IsPlaylistPath(file.RelPath) {
		e.changes.changed("")
		return
	}
	fileCtx, cancel := context.WithTimeout(ctx, music.FileTimeout)
	defer cancel()
	res, err := music.IndexTrack(music.IndexTrackParams{
		Ctx: fileCtx, DB: e.db, FS: file.FS, Serial: file.Serial, RelPath: file.RelPath,
	})
	if err != nil {
		if !errors.Is(err, vfs.ErrNotFound) && ctx.Err() == nil {
			log.Printf("[music-indexer] index %s: %v", file.RelPath, err)
		}
		return
	}
	if res.Indexed || res.Deleted {
		e.changes.changed(file.Serial)
	}
}

func (e *musicExtractor) OnDelete(ctx context.Context, serial, relPath string) {
	if e.db == nil {
		return
	}
	relPath = accessutil.Canonical(relPath)
	if relPath == "" {
		return
	}
	if err := music.DeletePath(music.DeletePathParams{
		Ctx: ctx, DB: e.db, Serial: serial, RelPath: relPath,
	}); err != nil {
		if ctx.Err() == nil {
			log.Printf("[music-indexer] delete %s: %v", relPath, err)
		}
		return
	}
	e.changes.changed(serial)
}

func (e *musicExtractor) OnMove(ctx context.Context, fsys vfs.VFS, serial, oldPath, newPath string) {
	if e.db == nil {
		return
	}
	oldPath = accessutil.Canonical(oldPath)
	if oldPath == "" {
		return
	}
	newPath = accessutil.Canonical(newPath)
	if newPath == "" || storageutil.IsTrashPath(newPath) || storageutil.IsBackupPath(newPath) {
		e.OnDelete(ctx, serial, oldPath)
		return
	}
	res, err := music.MovePath(music.MovePathParams{
		Ctx: ctx, DB: e.db, Serial: serial, OldPath: oldPath, NewPath: newPath,
	})
	switch {
	case err != nil:
		if ctx.Err() == nil {
			log.Printf("[music-indexer] move %s to %s: %v", oldPath, newPath, err)
		}
	case storageutil.IsComputerBackupPath(newPath):
		// MovePath dropped the rows; the file still plays, so playlists below
		// follow it there.
		e.changes.changed(serial)
	case res.Moved == 0:
		if fsys != nil && music.IsAudioPath(newPath) {
			e.OnFile(ctx, indexutil.ScannedFile{Serial: serial, RelPath: newPath, FS: fsys})
		}
	case music.IsAudioPath(oldPath) && !music.IsAudioPath(newPath):
		e.OnDelete(ctx, serial, newPath)
	default:
		e.changes.changed(serial)
	}
	indexLeftBackup(ctx, e, fsys, serial, oldPath, newPath)
	if serial == "" && (music.IsPlaylistPath(oldPath) || music.IsPlaylistPath(newPath)) {
		e.changes.changed("")
	}
	if e.registry != nil && (res.Moved > 0 || music.IsAudioPath(oldPath) || isMovedDir(ctx, fsys, newPath)) {
		rewritten, rwErr := music.RewritePlaylistsOnMove(music.RewritePlaylistsOnMoveParams{
			Ctx:       ctx,
			Registry:  e.registry,
			OldSerial: serial,
			NewSerial: serial,
			OldPath:   oldPath,
			NewPath:   newPath,
		})
		if rwErr != nil {
			if ctx.Err() == nil {
				log.Printf("[music-indexer] rewrite playlists on move %s to %s: %v", oldPath, newPath, rwErr)
			}
		} else if rewritten > 0 {
			e.changes.changed("")
		}
	}
}

// indexLeftBackup indexes the files of a folder that was moved out of a
// computer's backup. They had no rows in ext's library for the move to
// rewrite, and the move names only the folder (#5586).
func indexLeftBackup(ctx context.Context, ext indexutil.Extractor, fsys vfs.VFS, serial, oldPath, newPath string) {
	if newPath == "" || storageutil.IsTrashPath(newPath) || storageutil.IsComputerBackupPath(newPath) ||
		!storageutil.IsComputerBackupPath(oldPath) || !isMovedDir(ctx, fsys, newPath) {
		return
	}
	if err := vfs.Walk(ctx, fsys, newPath, func(fi vfs.FileInfo) error {
		if !fi.IsDir && ext.Matches(fi.Path) {
			ext.OnFile(ctx, indexutil.ScannedFile{Serial: serial, RelPath: fi.Path, FS: fsys, Info: fi})
		}
		return nil
	}); err != nil && ctx.Err() == nil {
		log.Printf("[ingestion] index %s after its move for %s: %v", newPath, ext.Name(), err)
	}
}

func isMovedDir(ctx context.Context, fsys vfs.VFS, relPath string) bool {
	if fsys == nil {
		return false
	}
	info, err := fsys.Stat(ctx, relPath)
	return err == nil && info.IsDir
}

func (e *musicExtractor) OnDeviceDrop(ctx context.Context, serial string) {
	if e.db == nil {
		return
	}
	if err := music.DropDevice(music.DropDeviceParams{
		Ctx: ctx, DB: e.db, Serial: serial,
	}); err != nil {
		if ctx.Err() == nil {
			log.Printf("[music-indexer] drop %s: %v", vfs.FilesNamespace(serial), err)
		}
		return
	}
	e.changes.flush(serial)
}

func (e *musicExtractor) BeginDeviceScan(ctx context.Context, serial string, fsys vfs.VFS) indexutil.DeviceScanSession {
	if e.db == nil || fsys == nil {
		return nil
	}
	e.scanMu.Lock()
	scan, err := music.NewDeviceScan(music.DeviceScanParams{
		Ctx: ctx, DB: e.db, FS: fsys, Serial: serial,
	})
	if err != nil {
		e.scanMu.Unlock()
		if ctx.Err() == nil {
			log.Printf("[music-indexer] begin scan %s: %v", vfs.FilesNamespace(serial), err)
		}
		return nil
	}
	return &musicScanSession{ext: e, serial: serial, scan: scan}
}

type musicScanSession struct {
	ext    *musicExtractor
	serial string
	scan   *music.DeviceScan
	err    error
}

func (s *musicScanSession) OnScannedDir(ctx context.Context, relPath string) {
	if s.err != nil {
		return
	}
	if err := s.scan.Visit(ctx, vfs.FileInfo{Path: relPath, IsDir: true}); err != nil {
		s.err = err
	}
}

func (s *musicScanSession) OnScannedFile(ctx context.Context, file indexutil.ScannedFile) {
	if s.err != nil {
		return
	}
	if err := s.scan.Visit(ctx, file.Info); err != nil {
		s.err = err
	}
}

func (s *musicScanSession) Finish(ctx context.Context, completed bool) {
	defer s.ext.scanMu.Unlock()
	res, err := s.scan.Finish(ctx, completed && s.err == nil)
	if err == nil {
		err = s.err
	}
	if err != nil {
		if ctx.Err() == nil {
			log.Printf("[music-indexer] backfill %s: %v", vfs.FilesNamespace(s.serial), err)
		}
	} else {
		log.Printf(
			"[music-indexer] backfill %s: scanned %d, read %d, unchanged %d, failed %d, dropped %d",
			vfs.FilesNamespace(s.serial), res.Scanned, res.Indexed, res.Unchanged, res.Failed, res.Deleted,
		)
	}
	if res.Indexed > 0 || res.Deleted > 0 {
		s.ext.changes.flush(s.serial)
	}
}

// rescanHandler is the jobutil Handler for musicRescanKind.
func (e *musicExtractor) rescanHandler() jobutil.Handler {
	return jobutil.Handler{
		Run: func(ctx context.Context, _ json.RawMessage, report func(float64)) error {
			return e.rescan(ctx, report)
		},
	}
}

// rescan backfills every device and announces each one as it finishes.
func (e *musicExtractor) rescan(ctx context.Context, report func(float64)) error {
	total, err := db.NewQueries(e.db).CountMusicTracks(ctx, db.CountMusicTracksParams{})
	if err != nil {
		return err
	}
	namespaces := vfs.FilesNamespaces(e.registry)
	serials := slices.Sorted(maps.Keys(namespaces))
	scanned := 0
	var errs []error
	for i, serial := range serials {
		before := scanned
		res, err := e.backfillDevice(ctx, serial, namespaces[serial], func(r music.BackfillDeviceResult) {
			report(rescanProgress(before+r.Scanned, total, i, len(serials)))
		})
		scanned += res.Scanned
		if res.Indexed == 0 && res.Deleted == 0 {
			e.changes.flush(serial)
		}
		if ctxErr := ctx.Err(); ctxErr != nil {
			return ctxErr
		}
		if err != nil {
			errs = append(errs, err)
		}
		report(rescanProgress(scanned, total, i+1, len(serials)))
	}
	return errors.Join(errs...)
}

func (e *musicExtractor) backfillDevice(ctx context.Context, serial string, fsys vfs.VFS, progress func(music.BackfillDeviceResult)) (music.BackfillDeviceResult, error) {
	e.scanMu.Lock()
	defer e.scanMu.Unlock()
	res, err := music.BackfillDevice(music.BackfillDeviceParams{
		Ctx: ctx, DB: e.db, FS: fsys, Serial: serial, Progress: progress,
	})
	if err != nil {
		log.Printf("[music-indexer] backfill %s: %v", vfs.FilesNamespace(serial), err)
	} else {
		log.Printf(
			"[music-indexer] backfill %s: scanned %d, read %d, unchanged %d, failed %d, dropped %d",
			vfs.FilesNamespace(serial), res.Scanned, res.Indexed, res.Unchanged, res.Failed, res.Deleted,
		)
	}
	if res.Indexed > 0 || res.Deleted > 0 {
		e.changes.flush(serial)
	}
	return res, err
}

func rescanProgress(scanned int, total int64, devicesDone, devices int) float64 {
	if total > 0 {
		return min(float64(scanned)/float64(total), 0.99)
	}
	if devices == 0 {
		return 0
	}
	return min(float64(devicesDone)/float64(devices), 0.99)
}

// libraryChanges publishes a library's changed event (music_library_changed,
// book_library_changed) for a device at most once per delay while changes
// keep landing; flush publishes immediately.
type libraryChanges struct {
	bus   *eventbus.Bus
	kind  eventbus.EventKind
	delay time.Duration

	mu      sync.Mutex
	stopped bool
	pending map[string]*time.Timer
}

func newLibraryChanges(bus *eventbus.Bus, kind eventbus.EventKind, delay time.Duration) *libraryChanges {
	return &libraryChanges{bus: bus, kind: kind, delay: delay, pending: map[string]*time.Timer{}}
}

func (c *libraryChanges) changed(serial string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.stopped {
		return
	}
	if _, ok := c.pending[serial]; ok {
		return
	}
	var timer *time.Timer
	timer = time.AfterFunc(c.delay, func() {
		c.mu.Lock()
		mine := !c.stopped && c.pending[serial] == timer
		if mine {
			delete(c.pending, serial)
		}
		c.mu.Unlock()
		if mine {
			c.publish(serial)
		}
	})
	c.pending[serial] = timer
}

func (c *libraryChanges) flush(serial string) {
	c.mu.Lock()
	stopped := c.stopped
	if timer, ok := c.pending[serial]; ok {
		timer.Stop()
		delete(c.pending, serial)
	}
	c.mu.Unlock()
	if !stopped {
		c.publish(serial)
	}
}

func (c *libraryChanges) stop() {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.stopped = true
	for serial, timer := range c.pending {
		timer.Stop()
		delete(c.pending, serial)
	}
}

func (c *libraryChanges) publish(serial string) {
	if c.bus != nil {
		c.bus.Publish(eventbus.Event{Kind: c.kind, DeviceSerial: serial})
	}
}

// --- Photo hash/EXIF/location backfill extractor ---

type photoExtractor struct {
	queries  db.Querier
	registry vfs.Registry
	ioSem    *iosemutil.Semaphore
	control  *photos.IndexControl
	bus      *eventbus.Bus
	index    *indexutil.FileIndex
	warmer   *photos.Warmer
	trigger  chan struct{}
	// done, when set, hears each pass end.
	done func()
}

func newPhotoExtractor(deps *Deps, queries db.Querier, idx *indexutil.FileIndex, warmer *photos.Warmer) *photoExtractor {
	return &photoExtractor{
		queries:  queries,
		registry: deps.VFSRegistry,
		ioSem:    deps.IOSemaphore,
		control:  deps.PhotoIndex,
		bus:      deps.EventBus,
		index:    idx,
		warmer:   warmer,
		trigger:  make(chan struct{}, 1),
	}
}

func (*photoExtractor) Name() string        { return "photo-hashes" }
func (*photoExtractor) Matches(string) bool { return false }
func (*photoExtractor) OnFile(context.Context, indexutil.ScannedFile) {
}
func (*photoExtractor) OnDelete(context.Context, string, string)                {}
func (*photoExtractor) OnMove(context.Context, vfs.VFS, string, string, string) {}
func (*photoExtractor) OnDeviceDrop(context.Context, string)                    {}
func (*photoExtractor) OnStartupBegin(context.Context) bool                     { return false }
func (e *photoExtractor) OnStartupComplete(context.Context)                     { e.Trigger() }
func (e *photoExtractor) BeginDeviceScan(context.Context, string, vfs.VFS) indexutil.DeviceScanSession {
	return &photoScanSession{ext: e}
}

type photoScanSession struct {
	ext *photoExtractor
}

func (*photoScanSession) OnScannedFile(context.Context, indexutil.ScannedFile) {}
func (s *photoScanSession) Finish(_ context.Context, completed bool) {
	if completed {
		s.ext.Trigger()
	}
}

// Trigger schedules a photo hash/EXIF backfill pass, coalescing concurrent
// triggers into one run.
func (e *photoExtractor) Trigger() {
	select {
	case e.trigger <- struct{}{}:
	default:
	}
}

func (e *photoExtractor) run(ctx context.Context) {
	for {
		select {
		case <-ctx.Done():
			return
		case <-e.trigger:
			e.backfill(ctx)
		}
	}
}

func (e *photoExtractor) backfill(ctx context.Context) {
	if e.queries == nil || ctx.Err() != nil {
		return
	}
	var decodeSem *iosemutil.Semaphore
	if e.ioSem != nil {
		decodeSem = e.ioSem.For(iosemutil.Decode)
	}
	var warm func(photos.DuplicatePhoto)
	if e.warmer != nil {
		warm = func(photo photos.DuplicatePhoto) {
			e.warmer.Enqueue(ctx, photos.WarmItem{Serial: photo.DeviceSerial, RelPath: photo.RelPath})
		}
	}
	res, err := photos.BackfillHashes(photos.BackfillHashesParams{
		Ctx:         ctx,
		Queries:     e.queries,
		Registry:    e.registry,
		IOSemaphore: decodeSem,
		Control:     e.control,
		EventBus:    e.bus,
		Index:       e.index,
		Warm:        warm,
	})
	if e.done != nil {
		e.done()
	}
	if err != nil {
		if ctx.Err() == nil {
			log.Printf("[photo-hashes] backfill: %v", err)
		}
		return
	}
	log.Printf("[photo-hashes] backfill: scanned %d, hashed %d, dated %d, failed %d", res.Scanned, res.Hashed, res.Dated, res.Failed)
}

// --- Content hash extractor ---

// hashPassDelay is how long after a file changes its content hash is read, so
// a run of changes costs one pass (#5577).
const hashPassDelay = time.Minute

// hashExtractor hashes the files no upload or photo pass did, so the Quark
// recognizes any file it holds. A pass finds its own work in the database: an
// event only starts one.
type hashExtractor struct {
	params  files.HashFilesParams
	delay   time.Duration
	trigger chan struct{}
}

func newHashExtractor(deps *Deps, queries db.Querier, idx *indexutil.FileIndex) *hashExtractor {
	return &hashExtractor{
		params: files.HashFilesParams{
			Queries: queries, Registry: deps.VFSRegistry, Index: idx,
			IOSemaphore: deps.IOSemaphore.For(iosemutil.Copy), PhotoIndex: deps.PhotoIndex,
		},
		delay:   hashPassDelay,
		trigger: make(chan struct{}, 1),
	}
}

func (*hashExtractor) Name() string { return "file-hashes" }
func (*hashExtractor) Matches(relPath string) bool {
	return !storageutil.IsTrashPath(relPath) && !storageutil.IsBackupPath(relPath)
}
func (e *hashExtractor) OnFile(context.Context, indexutil.ScannedFile)           { e.Trigger() }
func (*hashExtractor) OnDelete(context.Context, string, string)                  {}
func (e *hashExtractor) OnMove(context.Context, vfs.VFS, string, string, string) { e.Trigger() }

// OnDeviceDrop keeps an unplugged drive's hashes, so plugging it back in does
// not read all of it again.
func (*hashExtractor) OnDeviceDrop(context.Context, string) {}

func (e *hashExtractor) BeginDeviceScan(_ context.Context, serial string, _ vfs.VFS) indexutil.DeviceScanSession {
	return &hashScanSession{ext: e, serial: serial}
}

type hashScanSession struct {
	ext    *hashExtractor
	serial string
}

func (*hashScanSession) OnScannedFile(context.Context, indexutil.ScannedFile) {}

// Finish drops the hashes of files that went away behind Quark's back, which
// only a whole walk can tell.
func (s *hashScanSession) Finish(ctx context.Context, completed bool) {
	if completed {
		if _, err := s.ext.params.Queries.DeleteOrphanFileHashes(ctx, s.serial); err != nil && ctx.Err() == nil {
			log.Printf("[file-hashes] drop hashes of missing files on %s: %v", vfs.FilesNamespace(s.serial), err)
		}
	}
	s.ext.Trigger()
}

// Trigger schedules a pass, coalescing with one already due.
func (e *hashExtractor) Trigger() {
	select {
	case e.trigger <- struct{}{}:
	default:
	}
}

func (e *hashExtractor) run(ctx context.Context) {
	if e.params.Queries == nil {
		return
	}
	params := e.params
	params.Ctx = ctx
	for {
		select {
		case <-ctx.Done():
			return
		case <-e.trigger:
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(e.delay):
		}
		// What asked for a pass during the wait is covered by this one.
		select {
		case <-e.trigger:
		default:
		}
		res, err := files.HashFiles(params)
		if ctx.Err() != nil {
			return
		}
		if err != nil {
			log.Printf("[file-hashes] pass: %v", err)
		}
		if res.Hashed > 0 || res.Failed > 0 {
			log.Printf("[file-hashes] pass: hashed %d, failed %d, deferred %d", res.Hashed, res.Failed, res.Deferred)
		}
		if res.Deferred > 0 {
			e.Trigger()
		}
	}
}

// --- Royalty-free thumbnail warmer extractor ---

type thumbnailExtractor struct {
	warmer *photos.Warmer
	index  *indexutil.FileIndex
}

func newThumbnailExtractor(warmer *photos.Warmer, idx *indexutil.FileIndex) *thumbnailExtractor {
	return &thumbnailExtractor{warmer: warmer, index: idx}
}

func (*thumbnailExtractor) Name() string { return "thumbnail-warmer" }

// Matches enforces the #2378 licensing boundary via thumbnailutil.Warms,
// skipping video, 3D models, non-images, and trash.
func (*thumbnailExtractor) Matches(relPath string) bool {
	return photos.Warms(relPath)
}

func (e *thumbnailExtractor) OnFile(ctx context.Context, file indexutil.ScannedFile) {
	if e.warmer == nil {
		return
	}
	e.warmer.Enqueue(ctx, photos.WarmItem{Serial: file.Serial, RelPath: file.RelPath})
}

func (*thumbnailExtractor) OnDelete(context.Context, string, string) {}

func (e *thumbnailExtractor) OnMove(ctx context.Context, _ vfs.VFS, serial, _, newPath string) {
	if e.warmer == nil {
		return
	}
	newPath = accessutil.Canonical(newPath)
	if newPath == "" || storageutil.IsTrashPath(newPath) || storageutil.IsBackupPath(newPath) {
		return
	}
	if photos.Warms(newPath) {
		e.warmer.Enqueue(ctx, photos.WarmItem{Serial: serial, RelPath: newPath})
		return
	}
	if e.index == nil {
		return
	}
	for _, f := range e.index.FilesUnder(serial, newPath) {
		if ctx.Err() != nil {
			return
		}
		if photos.Warms(f.RelPath) {
			e.warmer.Enqueue(ctx, photos.WarmItem{Serial: serial, RelPath: f.RelPath})
		}
	}
}

func (*thumbnailExtractor) OnDeviceDrop(context.Context, string) {}

// BeginDeviceScan returns nil so startup/mount warming runs after
// photoExtractor finishes hashing rather than competing for decode slots.
func (*thumbnailExtractor) BeginDeviceScan(context.Context, string, vfs.VFS) indexutil.DeviceScanSession {
	return nil
}
