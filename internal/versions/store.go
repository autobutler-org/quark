package versions

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sidecarutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"io"
	"log/slog"
	"net/http"
	"path"
	"regexp"
	"slices"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

// Kind says how a snapshot came to be.
type Kind string

const (
	// KindAuto is a snapshot taken on the user's behalf: before a save, or
	// before a restore. Retention prunes these.
	KindAuto Kind = "auto"
	// KindNamed is a snapshot the user asked for and labeled. Retention keeps
	// these until the user deletes them.
	KindNamed Kind = "named"
)

// Retention and pacing. They live here, together, so the whole policy reads
// in one place.
const (
	// AutoSnapshotInterval is the least time between two auto snapshots of
	// one file. Editors save every few seconds; a history entry per save
	// would bury the ones worth going back to.
	AutoSnapshotInterval = 10 * time.Minute
	// MaxAutoVersions is how many auto snapshots a file keeps, unless its
	// folder sets its own Policy.
	MaxAutoVersions = 50
	// MaxAutoAge is how long an auto snapshot is kept, unless its folder sets
	// its own Policy.
	MaxAutoAge = 90 * 24 * time.Hour
	// MaxStoreBytes bounds one file's store. Auto snapshots are pruned,
	// oldest first, to stay under it; a named snapshot that cannot fit is
	// refused, and so is a file larger than it.
	MaxStoreBytes int64 = 256 << 20
	// MaxLabelLength bounds a named snapshot's label, in characters.
	MaxLabelLength = 100
	// BeforeRestoreLabel labels the snapshot a restore takes of what it
	// replaces, which is what makes a restore undoable.
	BeforeRestoreLabel = "Before restore"
)

var (
	// ErrInvalidPath reports a path that names no file a store can sit beside:
	// empty, the files root, or inside Quark's own bookkeeping.
	ErrInvalidPath error = serverutil.NewHttpError(http.StatusBadRequest, "fileversionutil: invalid path")
	// ErrInvalidID reports a version id not in the shape the store mints.
	ErrInvalidID error = serverutil.NewHttpError(http.StatusBadRequest, "fileversionutil: invalid version id")
	// ErrInvalidLabel reports a label that is too long or carries control
	// characters, or a named snapshot without one.
	ErrInvalidLabel error = serverutil.NewHttpError(http.StatusBadRequest, "fileversionutil: invalid label")
	// ErrInvalidKind reports a kind that is neither auto nor named.
	ErrInvalidKind error = serverutil.NewHttpError(http.StatusBadRequest, "fileversionutil: invalid kind")
	// ErrNotFound reports a file, or a version of it, that does not exist.
	ErrNotFound error = serverutil.NewHttpError(http.StatusNotFound, "fileversionutil: not found")
	// ErrNotAFile reports a path that is a folder.
	ErrNotAFile error = serverutil.NewHttpError(http.StatusBadRequest, "fileversionutil: not a file")
	// ErrNotNamed reports a delete of an auto snapshot; retention owns those.
	ErrNotNamed error = serverutil.NewHttpError(http.StatusBadRequest, "fileversionutil: only named versions can be deleted")
	// ErrNotKept refuses to replace a file whose old content could not be
	// kept first ([Store.KeepReplaced]).
	ErrNotKept error = serverutil.NewHttpError(http.StatusInternalServerError, "the old copy could not be kept as a version, so the file was not replaced")
	// ErrTooLarge reports a snapshot that cannot fit in the store: a file
	// over MaxStoreBytes, or a named snapshot the named ones already fill.
	ErrTooLarge error = serverutil.NewHttpError(http.StatusRequestEntityTooLarge, "fileversionutil: version history is full")
)

// Version is one snapshot of a file.
type Version struct {
	ID        string    `json:"id"`
	CreatedAt time.Time `json:"createdAt"`
	Size      int64     `json:"size"`
	SHA256    string    `json:"sha256"`
	Kind      Kind      `json:"kind"`
	Label     string    `json:"label,omitempty"`
	// AuthorID is the account that took the snapshot, zero for the system.
	AuthorID int64 `json:"authorId,omitempty"`
}

// Store serializes the work on each file's history. One Store serves the
// whole server, from server.Deps.
type Store struct {
	now     func() time.Time
	sidecar *sidecarutil.Manager
	// beforeRestoreWrite, when set, runs inside Restore between its
	// "Before restore" snapshot and its write. Tests hold a restore there.
	beforeRestoreWrite func()
}

// NewStoreParams builds a Store.
type NewStoreParams struct {
	// Database, when set, layers PostgreSQL advisory locks behind the local
	// striped mutexes so concurrent instances serialize snapshots on one file
	// (#2967, S5).
	Database *db.DatabaseSqlc
	// Now is the clock. Nil is time.Now.
	Now func() time.Time
}

// NewStore returns an empty Store. It starts nothing; Watch does.
func NewStore(params NewStoreParams) *Store {
	now := params.Now
	if now == nil {
		now = time.Now
	}
	return &Store{
		now: now,
		sidecar: sidecarutil.NewManager(sidecarutil.ManagerConfig{
			DirName:      storageutil.VersionsDirName,
			Subscriber:   "file-versions",
			LogPrefix:    "versions",
			InternalOnly: true,
			OnConflict:   mergeStore,
			Database:     params.Database,
		}),
	}
}

// IsVersioned reports whether saving over the file at p snapshots it first:
// the documents Quark's own editors save, .qslide, .qsheet and .qdoc.
func IsVersioned(p string) bool {
	switch strings.ToLower(path.Ext(p)) {
	case ".qslide", ".qsheet", ".qdoc":
		return true
	}
	return false
}

// SnapshotParams snapshots one file.
type SnapshotParams struct {
	Ctx context.Context
	// FS is the namespace the file is in.
	FS vfs.VFS
	// Path is the file, namespace-relative.
	Path string
	// Kind is auto or named. An auto snapshot within AutoSnapshotInterval of
	// the last one is skipped.
	Kind Kind
	// Label names a named snapshot, and is required for one.
	Label string
	// AuthorID is who asked.
	AuthorID int64
}

// SnapshotResult reports a snapshot.
type SnapshotResult struct {
	// Version is the snapshot that holds the file's content: the new one, or
	// when nothing was copied, the existing one that already stands for it.
	Version Version
	// Created is false when nothing was copied: the content matched the
	// newest snapshot, or an auto snapshot was too soon after the last.
	Created bool
}

// Snapshot copies the file's current content into its store, then prunes.
func (s *Store) Snapshot(params SnapshotParams) (SnapshotResult, error) {
	p, err := cleanPath(params.Path)
	if err != nil {
		return SnapshotResult{}, err
	}
	label, err := checkSnapshotRequest(params.Kind, params.Label)
	if err != nil {
		return SnapshotResult{}, err
	}
	unlock := s.sidecar.Lock(p)
	defer unlock()
	return s.snapshotLocked(snapshotRequest{
		ctx: params.Ctx, fsys: params.FS, path: p, kind: params.Kind, label: label, authorID: params.AuthorID,
	})
}

// ListParams lists a file's versions.
type ListParams struct {
	Ctx  context.Context
	FS   vfs.VFS
	Path string
}

// ListResult is a file's versions, newest first. A file with no history has
// none.
type ListResult struct {
	Versions []Version
}

// List returns a file's versions.
func (s *Store) List(params ListParams) (ListResult, error) {
	p, err := cleanPath(params.Path)
	if err != nil {
		return ListResult{}, err
	}
	versions, err := readIndex(params.Ctx, params.FS, storeDir(p))
	return ListResult{Versions: versions}, err
}

// OpenParams opens one version's content.
type OpenParams struct {
	Ctx  context.Context
	FS   vfs.VFS
	Path string
	ID   string
}

// OpenResult streams a version's content. The caller closes File.
type OpenResult struct {
	// File is the snapshot itself, so it seeks: a range request reads only
	// what it asks for, and a zip reader takes it as an io.ReaderAt sized by
	// Version.Size without buffering it.
	File    vfs.File
	Version Version
	// ModTime is when the snapshot was written.
	ModTime time.Time
}

// Open returns the file holding a version's content.
func (s *Store) Open(params OpenParams) (OpenResult, error) {
	p, err := cleanPath(params.Path)
	if err != nil {
		return OpenResult{}, err
	}
	if !validID(params.ID) {
		return OpenResult{}, ErrInvalidID
	}
	dir := storeDir(p)
	version, err := findVersion(params.Ctx, params.FS, dir, params.ID)
	if err != nil {
		return OpenResult{}, err
	}
	snap := snapPath(dir, version.ID)
	// The size a download announces is the snapshot's own, not what the
	// index claims.
	info, err := params.FS.Stat(params.Ctx, snap)
	if err != nil {
		return OpenResult{}, notFound(err)
	}
	version.Size = info.Size
	f, err := params.FS.Open(params.Ctx, snap)
	if err != nil {
		return OpenResult{}, notFound(err)
	}
	return OpenResult{File: f, Version: version, ModTime: info.ModTime}, nil
}

// RestoreParams puts a version back.
type RestoreParams struct {
	Ctx context.Context
	FS  vfs.VFS
	// EventBus is told the file changed. Nil tells nobody.
	EventBus *eventbus.Bus
	Path     string
	ID       string
	AuthorID int64
}

// RestoreResult reports a restore.
type RestoreResult struct {
	// Restored is the version now in the file.
	Restored Version
	// Backup holds what the file held before; restoring it undoes this.
	Backup Version
}

// Restore snapshots the file's current content, then replaces the file with
// the version, atomically, through the namespace's write.
func (s *Store) Restore(params RestoreParams) (RestoreResult, error) {
	p, err := cleanPath(params.Path)
	if err != nil {
		return RestoreResult{}, err
	}
	if !validID(params.ID) {
		return RestoreResult{}, ErrInvalidID
	}
	unlock := s.sidecar.Lock(p)
	defer unlock()

	dir := storeDir(p)
	target, err := findVersion(params.Ctx, params.FS, dir, params.ID)
	if err != nil {
		return RestoreResult{}, err
	}
	backup, err := s.snapshotLocked(snapshotRequest{
		ctx: params.Ctx, fsys: params.FS, path: p, kind: KindAuto, label: BeforeRestoreLabel,
		authorID: params.AuthorID, force: true, pinned: target.ID,
	})
	if err != nil {
		return RestoreResult{}, err
	}
	if s.beforeRestoreWrite != nil {
		s.beforeRestoreWrite()
	}
	rc, err := params.FS.Open(params.Ctx, snapPath(dir, target.ID))
	if err != nil {
		return RestoreResult{}, notFound(err)
	}
	defer func() { _ = rc.Close() }()
	if err := params.FS.Write(params.Ctx, p, rc, vfs.WriteOptions{}); err != nil {
		return RestoreResult{}, err
	}
	if params.EventBus != nil {
		params.EventBus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: p})
	}
	return RestoreResult{Restored: target, Backup: backup.Version}, nil
}

// DeleteParams deletes one named version.
type DeleteParams struct {
	Ctx  context.Context
	FS   vfs.VFS
	Path string
	ID   string
}

// DeleteResult reports a delete.

// Delete removes a named version. Auto versions are retention's to remove.
func (s *Store) Delete(params DeleteParams) error {
	p, err := cleanPath(params.Path)
	if err != nil {
		return err
	}
	if !validID(params.ID) {
		return ErrInvalidID
	}
	unlock := s.sidecar.Lock(p)
	defer unlock()

	dir := storeDir(p)
	versions, err := readIndex(params.Ctx, params.FS, dir)
	if err != nil {
		return err
	}
	i := indexOf(versions, params.ID)
	if i < 0 {
		return ErrNotFound
	}
	if versions[i].Kind != KindNamed {
		return ErrNotNamed
	}
	removed := versions[i]
	versions = append(versions[:i], versions[i+1:]...)
	return commit(params.Ctx, params.FS, dir, versions, []Version{removed})
}

// PruneParams applies retention to one file's store.
type PruneParams struct {
	Ctx  context.Context
	FS   vfs.VFS
	Path string
}

// PruneResult lists the versions retention removed.
type PruneResult struct {
	Removed []Version
}

// Prune removes the auto snapshots retention no longer keeps, and any
// snapshot file the index does not list. Snapshot runs it after every copy.
func (s *Store) Prune(params PruneParams) (PruneResult, error) {
	p, err := cleanPath(params.Path)
	if err != nil {
		return PruneResult{}, err
	}
	unlock := s.sidecar.Lock(p)
	defer unlock()
	dir := storeDir(p)
	versions, err := readIndex(params.Ctx, params.FS, dir)
	if err != nil {
		return PruneResult{}, err
	}
	policy, _ := readPolicy(params.Ctx, params.FS, sidecarutil.CleanDir(path.Dir(p)))
	kept, removed := prune(versions, s.now(), "", policy)
	return PruneResult{Removed: removed}, commit(params.Ctx, params.FS, dir, kept, removed)
}

// FollowParams carries a store along with a file that moved.
type FollowParams struct {
	Ctx     context.Context
	FS      vfs.VFS
	OldPath string
	NewPath string
}

// FollowResult reports whether a store moved.
type FollowResult struct {
	Moved bool
}

// Follow moves the store of the file that was at OldPath to sit beside it at
// NewPath. It moves nothing unless the file really left OldPath for NewPath:
// a store at OldPath whose file is still there belongs to that file. A store
// already at NewPath belonged to the file the move replaced; the two are
// merged, so the snapshot taken of the replaced file is not lost with it.
func (s *Store) Follow(params FollowParams) (FollowResult, error) {
	moved, err := s.sidecar.Follow(sidecarutil.FollowParams{
		Ctx:        params.Ctx,
		FS:         params.FS,
		OldPath:    params.OldPath,
		NewPath:    params.NewPath,
		ErrInvalid: ErrInvalidPath,
	})
	return FollowResult{Moved: moved}, err
}

// SweepParams removes the stores in one folder whose file is gone for good.
type SweepParams struct {
	Ctx context.Context
	FS  vfs.VFS
	// Dir is the folder, namespace-relative; "" is the root.
	Dir string
	// Restorable reports whether the trash holds an item that would restore
	// to a path. A store whose file is in the trash is kept for its return.
	Restorable func(p string) bool
}

// SweepResult lists the files whose stores were removed.
type SweepResult struct {
	Removed []string
}

// Sweep removes every store in Dir whose file neither exists nor waits in
// the trash.
func (s *Store) Sweep(params SweepParams) (SweepResult, error) {
	removed, err := s.sidecar.Sweep(sidecarutil.SweepParams{
		Ctx:        params.Ctx,
		FS:         params.FS,
		Dir:        params.Dir,
		Restorable: params.Restorable,
	})
	return SweepResult{Removed: removed}, err
}

// BeforeSaveParams builds the hook an upload or in-place editor calls before
// it overwrites a file.
type BeforeSaveParams struct {
	Ctx      context.Context
	FS       vfs.VFS
	AuthorID int64
	// AllFiles snapshots any file regardless of IsVersioned (used for in-place
	// metadata edits such as audio tags). When false, only IsVersioned
	// documents (.qslide, .qsheet, .qdoc) are snapshotted.
	AllFiles bool
	// Force bypasses AutoSnapshotInterval so every distinct edit records a
	// restorable snapshot (identical bytes are still deduplicated).
	Force bool
	// IfMatch is the SHA-256, in hex, a conditional save expects the file to
	// have. A file with other content is not snapshotted, because the write
	// that follows refuses to replace it.
	IfMatch string
}

// BeforeSave returns the hook an upload runs before it saves over the file at
// a path: an auto snapshot of the old content, for the documents IsVersioned
// names (or every file when AllFiles is true). A failure is logged and never
// fails the save.
//
// The hook returns a release the save calls once its write has landed or
// failed, and holds the file's lock until then. The snapshot and the write
// that follows it are then one step to a restore, which takes the same lock:
// a restore either finishes before the save snapshots, or waits for the save
// and backs up what it wrote. Without that, a save landing between a
// restore's snapshot and its write was replaced with no history entry
// (#4716). The lock is held while the save streams in from the client; only
// versioned documents take it, and they are small.
func (s *Store) BeforeSave(params BeforeSaveParams) func(p string) (release func()) {
	return func(p string) func() {
		if !params.AllFiles && !IsVersioned(p) {
			return func() {}
		}
		clean, err := cleanPath(p)
		if err != nil {
			slog.Warn("versions: could not snapshot before a save", "path", p, "err", err)
			return func() {}
		}
		unlock := s.sidecar.Lock(clean)
		if params.IfMatch != "" {
			if sum, err := hashFile(params.Ctx, params.FS, clean); err != nil || !strings.EqualFold(sum, params.IfMatch) {
				return unlock
			}
		}
		if _, err := s.snapshotLocked(snapshotRequest{
			ctx: params.Ctx, fsys: params.FS, path: clean, kind: KindAuto, authorID: params.AuthorID, force: params.Force,
		}); err != nil {
			slog.Warn("versions: could not snapshot before a save", "path", p, "err", err)
		}
		return unlock
	}
}

// KeepReplacedParams names the copy a backup is about to replace.
type KeepReplacedParams struct {
	Ctx      context.Context
	FS       vfs.VFS
	Path     string
	AuthorID int64
	// SHA256 is the hash, in hex, of the copy the replacement expects.
	SHA256 string
}

// KeepReplaced snapshots a file of any type before a backup replaces it
// (#5576). Unlike the [Store.BeforeSave] hook it is not limited to one version
// every AutoSnapshotInterval, and it fails when the content cannot be kept, so
// the caller must not replace the file then: [ErrNotKept] when the snapshot
// fails, or [vfs.ErrPreconditionFailed], with nothing snapshotted, when the
// file is gone or no longer holds SHA256.
//
// On success it returns a release and holds the file's lock until the caller
// runs it, once its write has landed or failed, as BeforeSave does.
func (s *Store) KeepReplaced(params KeepReplacedParams) (release func(), err error) {
	clean, err := cleanPath(params.Path)
	if err != nil {
		return nil, notKept(params.Path, err)
	}
	unlock := s.sidecar.Lock(clean)
	defer func() {
		if err != nil {
			unlock()
		}
	}()
	sum, err := hashFile(params.Ctx, params.FS, clean)
	switch {
	case errors.Is(err, ErrNotFound), err == nil && !strings.EqualFold(sum, params.SHA256):
		return nil, vfs.ErrPreconditionFailed
	case err != nil:
		return nil, notKept(params.Path, err)
	}
	kept, err := s.snapshotLocked(snapshotRequest{
		ctx: params.Ctx, fsys: params.FS, path: clean, kind: KindAuto, authorID: params.AuthorID, force: true,
	})
	if err != nil {
		return nil, notKept(params.Path, err)
	}
	if !strings.EqualFold(kept.Version.SHA256, params.SHA256) {
		// The file changed between the hash and the copy.
		return nil, vfs.ErrPreconditionFailed
	}
	return unlock, nil
}

// notKept logs why a snapshot failed and answers [ErrNotKept].
func notKept(p string, cause error) error {
	slog.Warn("versions: could not keep the copy a backup replaces", "path", p, "err", cause)
	return ErrNotKept
}

// WatchParams keeps stores beside their files.
type WatchParams struct {
	// Ctx stops the watcher when canceled; nil watches until the bus closes.
	Ctx context.Context
	Bus *eventbus.Bus
	// Registry holds the files namespace the stores are in.
	Registry vfs.Registry
}

// Watch subscribes to the bus and follows the internal device's files: a
// moved file's store moves with it, and once something leaves the trash for
// good, the folders a file was trashed from are swept. The subscription is
// made before Watch returns, so no event published afterwards is missed.
func (s *Store) Watch(params WatchParams) {
	if s == nil {
		return
	}
	s.sidecar.Watch(sidecarutil.WatchParams{Ctx: params.Ctx, Bus: params.Bus, Registry: params.Registry})
}

// maxIndexBytes bounds what is read of an index. The store writes a few KiB at
// most; anything bigger was not written by it.
const maxIndexBytes = 1 << 20

// indexName is the index's file name inside a store.
const indexName = "index.json"

// snapExt ends every snapshot's file name. It is no document extension, so
// the content search never indexes a snapshot as a second copy of the file.
const snapExt = ".snap"

// idStampLayout is the UTC timestamp a version id starts with.
const idStampLayout = "20060102T150405Z"

// indexFile is index.json.
type indexFile struct {
	Versions []Version `json:"versions"`
}

// snapshotRequest is a snapshot, already validated, run under the file's lock.
type snapshotRequest struct {
	ctx      context.Context
	fsys     vfs.VFS
	path     string
	kind     Kind
	label    string
	authorID int64
	// force skips the auto rate limit, for the snapshot a restore takes.
	force bool
	// pinned is a version retention must keep this time: the one a restore
	// is about to read.
	pinned string
}

// countingWriter counts what passes through it.
type countingWriter struct {
	n int64
}

func (w *countingWriter) Write(p []byte) (int, error) {
	w.n += int64(len(p))
	return len(p), nil
}

// idPattern is the only shape a version id takes. An id is checked against it
// before it reaches a path, so no id can name anything outside its store.
var idPattern = regexp.MustCompile(`^[0-9]{8}T[0-9]{6}Z-[0-9a-f]{8}$`)

func validID(id string) bool {
	return idPattern.MatchString(id)
}

// newID mints an id: the time, which sorts, and 32 random bits, which keep two
// snapshots in one second apart.
func newID(now time.Time) (string, error) {
	var suffix [4]byte
	if _, err := rand.Read(suffix[:]); err != nil {
		return "", err
	}
	return now.UTC().Format(idStampLayout) + "-" + hex.EncodeToString(suffix[:]), nil
}

func cleanPath(p string) (string, error) {
	return sidecarutil.CleanPath(p, ErrInvalidPath)
}

func storeDir(p string) string {
	return sidecarutil.SidecarPath(storageutil.VersionsDirName, p)
}

func snapPath(dir, id string) string {
	return path.Join(dir, id+snapExt)
}

// checkSnapshotRequest validates a kind and its label, and returns the label
// trimmed.
func checkSnapshotRequest(kind Kind, label string) (string, error) {
	if kind != KindAuto && kind != KindNamed {
		return "", ErrInvalidKind
	}
	label = strings.TrimSpace(label)
	if kind == KindNamed && label == "" {
		return "", ErrInvalidLabel
	}
	if utf8.RuneCountInString(label) > MaxLabelLength || !utf8.ValidString(label) ||
		strings.ContainsFunc(label, unicode.IsControl) {
		return "", ErrInvalidLabel
	}
	return label, nil
}

// snapshotLocked is Snapshot with the file's lock held.
func (s *Store) snapshotLocked(req snapshotRequest) (SnapshotResult, error) {
	ctx, fsys, p := req.ctx, req.fsys, req.path
	info, err := fsys.Stat(ctx, p)
	if err != nil {
		return SnapshotResult{}, notFound(err)
	}
	if info.IsDir {
		return SnapshotResult{}, ErrNotAFile
	}
	if info.Size > MaxStoreBytes {
		return SnapshotResult{}, ErrTooLarge
	}
	dir := storeDir(p)
	versions, err := readIndex(ctx, fsys, dir)
	if err != nil {
		return SnapshotResult{}, err
	}
	now := s.now().UTC()
	if req.kind == KindAuto && !req.force {
		if i := slices.IndexFunc(versions, isAuto); i >= 0 && now.Sub(versions[i].CreatedAt) < AutoSnapshotInterval {
			return SnapshotResult{Version: versions[i]}, nil
		}
	}

	sum, err := hashFile(ctx, fsys, p)
	if err != nil {
		return SnapshotResult{}, err
	}
	if len(versions) > 0 && versions[0].SHA256 == sum {
		// Nothing new to copy. A name given to content the newest auto
		// snapshot already holds is put on that snapshot.
		if req.kind == KindNamed && versions[0].Kind == KindAuto {
			versions[0].Kind, versions[0].Label, versions[0].AuthorID = KindNamed, req.label, req.authorID
			if err := commit(ctx, fsys, dir, versions, nil); err != nil {
				return SnapshotResult{}, err
			}
		}
		return SnapshotResult{Version: versions[0]}, nil
	}
	if req.kind == KindNamed && namedBytes(versions)+info.Size > MaxStoreBytes {
		return SnapshotResult{}, ErrTooLarge
	}

	version, err := copySnapshot(req, dir, now)
	if err != nil {
		return SnapshotResult{}, err
	}
	versions = append([]Version{version}, versions...)
	policy, _ := readPolicy(ctx, fsys, sidecarutil.CleanDir(path.Dir(p)))
	kept, removed := prune(versions, now, req.pinned, policy)
	if err := commit(ctx, fsys, dir, kept, removed); err != nil {
		return SnapshotResult{}, err
	}
	return SnapshotResult{Version: version, Created: true}, nil
}

// copySnapshot streams the file into a new snapshot and describes it. The
// hash and size are of the bytes copied, whatever the file held before.
func copySnapshot(req snapshotRequest, dir string, now time.Time) (Version, error) {
	ctx, fsys := req.ctx, req.fsys
	id, err := newID(now)
	if err != nil {
		return Version{}, err
	}
	rc, err := fsys.Open(ctx, req.path)
	if err != nil {
		return Version{}, notFound(err)
	}
	defer func() { _ = rc.Close() }()
	h := sha256.New()
	var counted countingWriter
	// One byte over the bound says the file grew past it after the Stat.
	body := io.TeeReader(io.LimitReader(rc, MaxStoreBytes+1), io.MultiWriter(h, &counted))
	target := snapPath(dir, id)
	if err := fsys.Write(ctx, target, body, vfs.WriteOptions{}); err != nil {
		return Version{}, err
	}
	if counted.n > MaxStoreBytes {
		_ = fsys.Delete(ctx, target, vfs.DeleteOptions{})
		return Version{}, ErrTooLarge
	}
	return Version{
		ID: id, CreatedAt: now, Size: counted.n, SHA256: hex.EncodeToString(h.Sum(nil)),
		Kind: req.kind, Label: req.label, AuthorID: req.authorID,
	}, nil
}

func isAuto(v Version) bool { return v.Kind == KindAuto }

func namedBytes(versions []Version) int64 {
	var n int64
	for _, v := range versions {
		if v.Kind == KindNamed {
			n += v.Size
		}
	}
	return n
}

// prune applies retention to versions, newest first, and returns what it
// keeps and what it removes. Named versions, the newest version and the
// pinned one are always kept; auto versions go when they are past the
// folder's policy, its count or its age, and then oldest first while the
// store is over MaxStoreBytes.
func prune(versions []Version, now time.Time, pinned string, policy Policy) (kept, removed []Version) {
	autos := 0
	var total int64
	for i, v := range versions {
		keep := v.Kind == KindNamed || i == 0 || v.ID == pinned ||
			(autos < policy.MaxVersions && now.Sub(v.CreatedAt) <= policy.maxAge())
		if !keep {
			removed = append(removed, v)
			continue
		}
		if v.Kind == KindAuto {
			autos++
		}
		total += v.Size
		kept = append(kept, v)
	}
	for i := len(kept) - 1; i > 0 && total > MaxStoreBytes; i-- {
		if v := kept[i]; v.Kind == KindAuto && v.ID != pinned {
			total -= v.Size
			removed = append(removed, v)
			kept = slices.Delete(kept, i, i+1)
		}
	}
	return kept, removed
}

// readIndex reads a store's index, newest first. A missing store has no
// versions. An index that will not parse is rebuilt from the snapshots in the
// store, so a damaged index loses labels, never content. Entries with an id
// the store would not mint are dropped.
func readIndex(ctx context.Context, fsys vfs.VFS, dir string) ([]Version, error) {
	rc, err := fsys.Open(ctx, path.Join(dir, indexName))
	if err != nil {
		if errors.Is(err, vfs.ErrNotFound) {
			return nil, nil
		}
		return nil, err
	}
	defer func() { _ = rc.Close() }()
	var buf bytes.Buffer
	n, err := io.Copy(&buf, io.LimitReader(rc, maxIndexBytes+1))
	if err != nil {
		return nil, err
	}
	var index indexFile
	if n > maxIndexBytes || json.Unmarshal(buf.Bytes(), &index) != nil {
		slog.Warn("versions: rebuilding an unreadable index", "store", dir)
		return rebuildIndex(ctx, fsys, dir)
	}
	return slices.DeleteFunc(index.Versions, func(v Version) bool {
		return !validID(v.ID) || (v.Kind != KindAuto && v.Kind != KindNamed)
	}), nil
}

// rebuildIndex lists the snapshots in a store as auto versions, newest first,
// dated by their ids.
func rebuildIndex(ctx context.Context, fsys vfs.VFS, dir string) ([]Version, error) {
	entries, err := fsys.List(ctx, dir, nil)
	if err != nil {
		return nil, err
	}
	var versions []Version
	for _, entry := range entries {
		id := strings.TrimSuffix(entry.Name, snapExt)
		if entry.IsDir || !strings.HasSuffix(entry.Name, snapExt) || !validID(id) {
			continue
		}
		created, err := time.Parse(idStampLayout, id[:len(idStampLayout)])
		if err != nil {
			continue
		}
		versions = append(versions, Version{ID: id, CreatedAt: created, Size: entry.Size, Kind: KindAuto})
	}
	slices.SortFunc(versions, func(a, b Version) int { return strings.Compare(b.ID, a.ID) })
	return versions, nil
}

func indexOf(versions []Version, id string) int {
	return slices.IndexFunc(versions, func(v Version) bool { return v.ID == id })
}

func findVersion(ctx context.Context, fsys vfs.VFS, dir, id string) (Version, error) {
	versions, err := readIndex(ctx, fsys, dir)
	if err != nil {
		return Version{}, err
	}
	i := indexOf(versions, id)
	if i < 0 {
		return Version{}, ErrNotFound
	}
	return versions[i], nil
}

// commit writes a store's index, then deletes the snapshots it no longer
// lists: removed, and any stray a crash left between those two steps. The
// index goes first, so it never lists a snapshot that is gone. A store left
// with no versions is removed whole.
func commit(ctx context.Context, fsys vfs.VFS, dir string, versions, removed []Version) error {
	if len(versions) == 0 {
		if err := sidecarutil.RemoveAll(ctx, fsys, dir); err != nil {
			return err
		}
		sidecarutil.RemoveIfEmpty(ctx, fsys, path.Dir(dir))
		return nil
	}
	body, err := json.Marshal(indexFile{Versions: versions})
	if err != nil {
		return err
	}
	if err := fsys.Write(ctx, path.Join(dir, indexName), bytes.NewReader(body), vfs.WriteOptions{}); err != nil {
		return err
	}
	for _, v := range removed {
		if err := fsys.Delete(ctx, snapPath(dir, v.ID), vfs.DeleteOptions{}); err != nil && !errors.Is(err, vfs.ErrNotFound) {
			return err
		}
	}
	entries, err := fsys.List(ctx, dir, nil)
	if err != nil {
		return err
	}
	for _, entry := range entries {
		if entry.Name == indexName || indexOf(versions, strings.TrimSuffix(entry.Name, snapExt)) >= 0 {
			continue
		}
		if err := sidecarutil.RemoveAll(ctx, fsys, path.Join(dir, entry.Name)); err != nil {
			return err
		}
	}
	return nil
}

// mergeStore moves the snapshots of the store at from into the store at into
// and lists both histories there, newest first. Ids start with their time, so
// sorting by id is sorting by time.
func mergeStore(ctx context.Context, fsys vfs.VFS, from, into string) error {
	moved, err := readIndex(ctx, fsys, from)
	if err != nil {
		return err
	}
	kept, err := readIndex(ctx, fsys, into)
	if err != nil {
		return err
	}
	for _, v := range moved {
		if err := fsys.Move(ctx, snapPath(from, v.ID), snapPath(into, v.ID)); err != nil {
			return err
		}
	}
	versions := slices.Concat(moved, kept)
	slices.SortStableFunc(versions, func(a, b Version) int { return strings.Compare(b.ID, a.ID) })
	if err := commit(ctx, fsys, into, versions, nil); err != nil {
		return err
	}
	return sidecarutil.RemoveAll(ctx, fsys, from)
}

// hashFile is the SHA-256 of a file's content, streamed.
func hashFile(ctx context.Context, fsys vfs.VFS, p string) (string, error) {
	rc, err := fsys.Open(ctx, p)
	if err != nil {
		return "", notFound(err)
	}
	defer func() { _ = rc.Close() }()
	h := sha256.New()
	if _, err := io.Copy(h, rc); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

func notFound(err error) error {
	return sidecarutil.NotFound(err, ErrNotFound)
}
