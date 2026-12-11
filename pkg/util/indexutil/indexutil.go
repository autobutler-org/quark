// Package indexutil keeps the file index behind filename search: one row per
// file and folder on every managed device, with each file's name, size and
// mtime, in the database's file_index table (046_file_index). It is brought in
// line with each device's files namespace in the VFS registry at startup and
// kept current from file events. It also answers a folder's total size
// without a walk. The trash and the other internal names are never indexed.
package indexutil

import (
	"context"
	"sync"
	"sync/atomic"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// IndexedFile is one file the index holds.
type IndexedFile struct {
	// Name is the file name, with no directory.
	Name string
	// RelPath is the path within the device's files namespace, e.g.
	// "docs/notes.txt".
	RelPath string
	// DeviceSerial names the device, empty for the internal drive. The file
	// lives in the namespace vfs.FilesNamespace(DeviceSerial).
	DeviceSerial string
	// Size is the file's size in bytes when it was last indexed.
	Size int64
	// ModTime is the file's modification time when it was last indexed.
	ModTime time.Time
}

// FileIndex is the file index of every managed device, keyed by device
// serial, held in the database rather than in process memory (#2956), so every
// process on one database answers from the same index and a restart starts
// from what the last one left.
//
// A path is stored as the folder it sits in and its name, and folders have
// rows of their own, so an event naming a folder reaches everything under it
// in one statement: a delete drops the range of rows under it and a move
// rewrites their folder (#2754).
type FileIndex struct {
	database *db.DatabaseSqlc
	// lastStamp is the last indexed_at handed out, so two writes in one
	// nanosecond still stamp in order.
	lastStamp atomic.Int64
}

// NewFileIndex returns the file index held in database.
func NewFileIndex(database *db.DatabaseSqlc) *FileIndex {
	return &FileIndex{database: database}
}

// BuildAndWatchParams wires a FileIndex to the server.
type BuildAndWatchParams struct {
	// Ctx bounds the walks; nil is context.Background.
	Ctx context.Context
	// Bus carries the file events that keep the index current.
	Bus *eventbus.Bus
	// Registry holds one files namespace per managed device.
	Registry vfs.Registry
	// Storage, when set, signals that the device set changed, so a device
	// plugged in after startup is indexed once its namespace is registered,
	// and one unplugged is dropped.
	Storage *storageutil.StorageService
}

// ScannedFile is one non-internal file visited by [Pipeline] during a device
// walk or a live file mutation event.
type ScannedFile struct {
	Serial  string
	RelPath string
	FS      vfs.VFS
	Info    vfs.FileInfo
}

// Extractor is a pluggable per-kind/per-MIME consumer wired into [Pipeline].
// Every method is best-effort and must honor ctx cancellation.
type Extractor interface {
	// Name identifies the extractor in logs.
	Name() string
	// Matches reports whether this extractor cares about relPath. Files that do
	// not match are skipped without calling OnFile.
	Matches(relPath string) bool
	// OnFile handles a matching file added or modified by a live event, or
	// discovered during a device walk when the extractor does not implement
	// [DeviceScanExtractor].
	OnFile(ctx context.Context, file ScannedFile)
	// OnDelete handles the deletion of a file or folder.
	OnDelete(ctx context.Context, serial, relPath string)
	// OnMove handles a file or folder rename or move from oldRelPath to
	// newRelPath on serial.
	OnMove(ctx context.Context, fsys vfs.VFS, serial, oldRelPath, newRelPath string)
	// OnDeviceDrop handles the removal of a non-internal device's namespace.
	// The internal drive (serial == "") is never dropped.
	OnDeviceDrop(ctx context.Context, serial string)
}

// DeviceScanExtractor is optionally implemented by an [Extractor] that keeps
// per-device state across a whole-device walk (for incremental mtime/size
// skips, pruning unseen rows, or flushing debounced events).
type DeviceScanExtractor interface {
	BeginDeviceScan(ctx context.Context, serial string, fsys vfs.VFS) DeviceScanSession
}

// DeviceScanSession receives matching entries from one canonical device walk.
type DeviceScanSession interface {
	OnScannedFile(ctx context.Context, file ScannedFile)
	Finish(ctx context.Context, completed bool)
}

// DeviceScanDirSession is optionally implemented by a [DeviceScanSession] that
// also observes directories visited during a device walk.
type DeviceScanDirSession interface {
	OnScannedDir(ctx context.Context, relPath string)
}

// StartupAwareExtractor is optionally implemented by an [Extractor] that wants
// to coordinate startup scanning (such as deferring to a background job on
// first start, or starting a post-index pass once file_index is populated).
type StartupAwareExtractor interface {
	// OnStartupBegin runs before the initial device scan. Returning false
	// excludes this extractor from the inline startup walk.
	OnStartupBegin(ctx context.Context) bool
	// OnStartupComplete runs once after the initial device scan finishes and
	// file_index is up to date.
	OnStartupComplete(ctx context.Context)
}

// PipelineParams wires [NewPipeline].
type PipelineParams struct {
	Index      *FileIndex
	Bus        *eventbus.Bus
	Registry   vfs.Registry
	Storage    *storageutil.StorageService
	Extractors []Extractor
}

// Pipeline is the single canonical file scanner and event-driven ingestion
// coordinator backed by [FileIndex]. It walks each managed device once on
// startup, resync, or mount, listens once to file events on the event bus,
// updates file_index, and dispatches matching files to every [Extractor].
type Pipeline struct {
	index      *FileIndex
	bus        *eventbus.Bus
	registry   vfs.Registry
	storage    *storageutil.StorageService
	extractors []Extractor

	mu    sync.Mutex
	known map[string]bool
}

// NewPipeline builds a [Pipeline]. Call [Pipeline.Run] to scan devices and
// watch file events until ctx is canceled.
func NewPipeline(params PipelineParams) *Pipeline {
	return newPipeline(params)
}
