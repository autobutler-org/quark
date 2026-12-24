// Package sidecarutil manages hidden sidecar directories kept beside user
// files (such as .quark-versions and .quark-originals): path validation,
// striped per-file locking, moving sidecars when their file moves, sweeping
// orphaned sidecars after trash purges, and watching eventbus events.
package sidecarutil

import (
	"context"
	"database/sql"
	"errors"
	"hash/fnv"
	"log/slog"
	"path"
	"slices"
	"strings"
	"sync"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// ErrInvalidPath is returned by Manager methods when a file path is empty or
// lies inside Quark's own bookkeeping directories.
var ErrInvalidPath = errors.New("sidecarutil: invalid path")

// ManagerConfig configures a hidden sidecar directory manager.
type ManagerConfig struct {
	// DirName is the hidden directory name inside each folder, e.g.
	// storageutil.VersionsDirName or storageutil.OriginalsDirName.
	DirName string
	// Subscriber is the eventbus subscriber name used by Watch.
	Subscriber string
	// LogPrefix names the feature in warning logs.
	LogPrefix string
	// InternalOnly skips events for non-empty device serials when true.
	InternalOnly bool
	// SidecarIsFile requires the sidecar entry to be a regular file (not a
	// directory) when Follow checks whether one exists.
	SidecarIsFile bool
	// Companions are suffixes of files kept beside a sidecar that belong to
	// it: "<name>.json" beside "<name>" for the suffix ".json". Follow moves
	// them with the sidecar, and Sweep removes them with it. A companion
	// whose sidecar is gone is swept as well.
	Companions []string
	// OnConflict handles moving a sidecar when a sidecar already exists at
	// the destination. When nil, the existing destination sidecar is deleted
	// before moving the source into its place.
	OnConflict func(ctx context.Context, fsys vfs.VFS, from, into string) error
	// Database, when set, layers a PostgreSQL session advisory lock behind the
	// in-process striped mutexes so concurrent instances sharing a files mount
	// serialize mutations on the same sidecar path (#2967, S5).
	Database *db.DatabaseSqlc
}

// Manager serializes per-file sidecar mutations and tracks folders whose
// trashed files may later orphan a sidecar when purged.
type Manager struct {
	cfg       ManagerConfig
	locks     [lockStripes]sync.Mutex
	pendingMu sync.Mutex
	pending   map[pendingDir]bool
}

// NewManager constructs a Manager for the configured sidecar directory.
func NewManager(cfg ManagerConfig) *Manager {
	return &Manager{
		cfg:     cfg,
		pending: make(map[pendingDir]bool),
	}
}

// CleanDir normalizes a folder path: slash-separated, no leading slash, and ""
// for the root.
func CleanDir(p string) string {
	return strings.TrimPrefix(path.Clean("/"+strings.ReplaceAll(p, "\\", "/")), "/")
}

// CleanPath validates and normalizes a file path that a sidecar may sit
// beside. The root and anything inside Quark's own bookkeeping directories
// return errInvalid (or ErrInvalidPath when errInvalid is nil).
func CleanPath(p string, errInvalid error) (string, error) {
	if errInvalid == nil {
		errInvalid = ErrInvalidPath
	}
	clean := CleanDir(p)
	if clean == "" || slices.ContainsFunc(strings.Split(clean, "/"), storageutil.IsInternalName) {
		return "", errInvalid
	}
	return clean, nil
}

// SidecarPath returns the sidecar path for file p under hidden directory dirName.
func SidecarPath(dirName, p string) string {
	return path.Join(path.Dir(p), dirName, path.Base(p))
}

// Exists reports whether p exists on fsys.
func Exists(ctx context.Context, fsys vfs.VFS, p string) bool {
	_, err := fsys.Stat(ctx, p)
	return err == nil
}

// RemoveAll deletes p recursively, treating vfs.ErrNotFound as success.
func RemoveAll(ctx context.Context, fsys vfs.VFS, p string) error {
	if err := fsys.Delete(ctx, p, vfs.DeleteOptions{Recursive: true}); err != nil && !errors.Is(err, vfs.ErrNotFound) {
		return err
	}
	return nil
}

// RemoveIfEmpty removes dir when it has no entries left.
func RemoveIfEmpty(ctx context.Context, fsys vfs.VFS, dir string) {
	if entries, err := fsys.List(ctx, dir, nil); err == nil && len(entries) == 0 {
		_ = fsys.Delete(ctx, dir, vfs.DeleteOptions{Recursive: true})
	}
}

// NotFound maps vfs.ErrNotFound to target, leaving every other error unchanged.
func NotFound(err, target error) error {
	if errors.Is(err, vfs.ErrNotFound) {
		return target
	}
	return err
}

// Path returns the sidecar path for file p.
func (m *Manager) Path(p string) string {
	return SidecarPath(m.cfg.DirName, p)
}

// Lock acquires the mutex stripes corresponding to paths in sorted order — and
// a PostgreSQL session advisory lock on a pinned connection when Database is
// configured — returning an unlock function that releases them in reverse order.
func (m *Manager) Lock(paths ...string) func() {
	stripes := make([]int, 0, len(paths))
	names := make([]string, 0, len(paths))
	for _, p := range paths {
		sidecarPath := m.Path(p)
		names = append(names, sidecarPath)
		h := fnv.New32a()
		_, _ = h.Write([]byte(sidecarPath))
		stripes = append(stripes, int(h.Sum32()%lockStripes))
	}
	slices.Sort(stripes)
	stripes = slices.Compact(stripes)
	for _, i := range stripes {
		m.locks[i].Lock()
	}

	var (
		conn     *sql.Conn
		acquired []string
	)
	if m.cfg.Database != nil && m.cfg.Database.Db != nil && len(names) > 0 {
		slices.Sort(names)
		names = slices.Compact(names)
		conn, acquired = m.acquireAdvisoryLocks(names)
	}

	return func() {
		if conn != nil {
			for _, name := range slices.Backward(acquired) {
				if _, err := conn.ExecContext(context.Background(),
					`SELECT pg_advisory_unlock(hashtextextended(current_schema() || ':sidecar:' || $1, 0))`,
					name,
				); err != nil {
					slog.Warn(m.cfg.LogPrefix+": failed to release sidecar advisory lock", "path", name, "err", err)
				}
			}
			_ = conn.Close()
		}
		for _, i := range slices.Backward(stripes) {
			m.locks[i].Unlock()
		}
	}
}

func (m *Manager) acquireAdvisoryLocks(names []string) (*sql.Conn, []string) {
	ctx := context.Background()
	conn, err := m.cfg.Database.Db.Conn(ctx)
	if err != nil {
		slog.Warn(m.cfg.LogPrefix+": failed to acquire connection for sidecar advisory lock", "err", err)
		return nil, nil
	}
	acquired := make([]string, 0, len(names))
	for _, name := range names {
		if _, err := conn.ExecContext(ctx,
			`SELECT pg_advisory_lock(hashtextextended(current_schema() || ':sidecar:' || $1, 0))`,
			name,
		); err != nil {
			slog.Warn(m.cfg.LogPrefix+": failed to acquire sidecar advisory lock", "path", name, "err", err)
			for _, held := range slices.Backward(acquired) {
				_, _ = conn.ExecContext(ctx,
					`SELECT pg_advisory_unlock(hashtextextended(current_schema() || ':sidecar:' || $1, 0))`,
					held,
				)
			}
			_ = conn.Close()
			return nil, nil
		}
		acquired = append(acquired, name)
	}
	return conn, acquired
}

// FollowParams carries a sidecar along with a moved file.
type FollowParams struct {
	Ctx        context.Context
	FS         vfs.VFS
	OldPath    string
	NewPath    string
	ErrInvalid error
}

// Follow moves the sidecar for OldPath to NewPath when the file has actually
// moved from OldPath to NewPath. Returns whether a sidecar moved.
func (m *Manager) Follow(params FollowParams) (bool, error) {
	oldPath, err := CleanPath(params.OldPath, params.ErrInvalid)
	if err != nil {
		return false, err
	}
	newPath, err := CleanPath(params.NewPath, params.ErrInvalid)
	if err != nil {
		return false, err
	}
	if oldPath == newPath {
		return false, nil
	}
	unlock := m.Lock(oldPath, newPath)
	defer unlock()

	ctx, fsys := params.Ctx, params.FS
	oldSidecar, newSidecar := m.Path(oldPath), m.Path(newPath)
	if Exists(ctx, fsys, oldPath) {
		return false, nil
	}
	if newInfo, err := fsys.Stat(ctx, newPath); err != nil || newInfo.IsDir {
		return false, nil
	}
	info, err := fsys.Stat(ctx, oldSidecar)
	hasSidecar := err == nil && (!m.cfg.SidecarIsFile || !info.IsDir)
	hasCompanion := slices.ContainsFunc(m.cfg.Companions, func(suffix string) bool {
		return Exists(ctx, fsys, oldSidecar+suffix)
	})
	if !hasSidecar && !hasCompanion {
		return false, nil
	}
	if hasSidecar {
		if m.cfg.OnConflict != nil && Exists(ctx, fsys, newSidecar) {
			err = m.cfg.OnConflict(ctx, fsys, oldSidecar, newSidecar)
		} else {
			if m.cfg.OnConflict == nil {
				if delErr := fsys.Delete(ctx, newSidecar, vfs.DeleteOptions{}); delErr != nil && !errors.Is(delErr, vfs.ErrNotFound) {
					return false, delErr
				}
			}
			err = fsys.Move(ctx, oldSidecar, newSidecar)
		}
		if err != nil {
			return false, err
		}
	} else if m.cfg.OnConflict == nil {
		// Moving a file that carries only a companion over one that had a
		// sidecar replaces that file, so drop the stale destination sidecar.
		if delErr := fsys.Delete(ctx, newSidecar, vfs.DeleteOptions{}); delErr != nil && !errors.Is(delErr, vfs.ErrNotFound) {
			return false, delErr
		}
	}
	moved := hasSidecar
	for _, suffix := range m.cfg.Companions {
		from, into := oldSidecar+suffix, newSidecar+suffix
		// What sat at into belonged to the file the move replaced.
		if err := fsys.Delete(ctx, into, vfs.DeleteOptions{}); err != nil && !errors.Is(err, vfs.ErrNotFound) {
			return moved, err
		}
		if !Exists(ctx, fsys, from) {
			continue
		}
		if err := fsys.MkdirAll(ctx, path.Dir(into)); err != nil {
			return moved, err
		}
		if err := fsys.Move(ctx, from, into); err != nil {
			return moved, err
		}
		moved = true
	}
	RemoveIfEmpty(ctx, fsys, path.Dir(oldSidecar))
	return moved, nil
}

// fileOf names the file a sidecar folder entry belongs to: the entry itself,
// or, for a companion, the entry without its suffix.
func (m *Manager) fileOf(entry string) string {
	for _, suffix := range m.cfg.Companions {
		if name, ok := strings.CutSuffix(entry, suffix); ok && name != "" {
			return name
		}
	}
	return entry
}

// SweepParams removes orphaned sidecars in one folder.
type SweepParams struct {
	Ctx        context.Context
	FS         vfs.VFS
	Dir        string
	Restorable func(p string) bool
}

// Sweep removes every sidecar in Dir whose file neither exists nor is
// restorable from trash, returning the paths of removed sidecars' files.
func (m *Manager) Sweep(params SweepParams) ([]string, error) {
	var removed []string
	ctx, fsys := params.Ctx, params.FS
	cleanD := CleanDir(params.Dir)
	sidecarDir := path.Join(cleanD, m.cfg.DirName)
	entries, err := fsys.List(ctx, sidecarDir, nil)
	if err != nil {
		if errors.Is(err, vfs.ErrNotFound) {
			return nil, nil
		}
		return nil, err
	}
	for _, entry := range entries {
		file := path.Join(cleanD, m.fileOf(entry.Name))
		if _, err := CleanPath(file, nil); err != nil || slices.Contains(removed, file) {
			continue
		}
		unlock := m.Lock(file)
		gone := !Exists(ctx, fsys, file) && (params.Restorable == nil || !params.Restorable(file))
		var removeErr error
		if gone {
			removeErr = RemoveAll(ctx, fsys, m.Path(file))
			for _, suffix := range m.cfg.Companions {
				if removeErr == nil {
					removeErr = RemoveAll(ctx, fsys, m.Path(file)+suffix)
				}
			}
		}
		unlock()
		if removeErr != nil {
			return removed, removeErr
		}
		if gone {
			removed = append(removed, file)
		}
	}
	RemoveIfEmpty(ctx, fsys, sidecarDir)
	return removed, nil
}

// WatchParams subscribes a Manager to file lifecycle events.
type WatchParams struct {
	// Ctx stops the watcher when canceled; nil watches until the bus closes.
	Ctx      context.Context
	Bus      *eventbus.Bus
	Registry vfs.Registry
}

// HandleEvent processes a single file lifecycle event synchronously.
func (m *Manager) HandleEvent(params WatchParams, evt eventbus.Event) {
	m.handleEvent(params, evt)
}

// Watch subscribes to Bus before returning and reacts to moves, deletes, and
// trash purges in a background goroutine until Ctx is canceled or Bus closes.
func (m *Manager) Watch(params WatchParams) {
	if m == nil || params.Bus == nil {
		return
	}
	ctx := params.Ctx
	if ctx == nil {
		ctx = context.Background()
	}
	events, unsub := params.Bus.Subscribe(m.cfg.Subscriber)
	go func() {
		defer unsub()
		for {
			select {
			case <-ctx.Done():
				return
			case evt, ok := <-events:
				if !ok {
					return
				}
				m.handleEvent(params, evt)
			}
		}
	}()
}
