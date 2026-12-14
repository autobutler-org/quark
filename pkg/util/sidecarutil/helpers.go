package sidecarutil

import (
	"context"
	"errors"
	"log/slog"
	"path"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
)

func (m *Manager) handleEvent(params WatchParams, evt eventbus.Event) {
	if m.cfg.InternalOnly && evt.DeviceSerial != "" {
		return
	}
	fsys, err := vfs.FilesFS(params.Registry, evt.DeviceSerial)
	if err != nil {
		return
	}
	ctx := context.Background()
	switch evt.Kind {
	case eventbus.EventMove:
		if _, err := m.Follow(FollowParams{
			Ctx: ctx, FS: fsys, OldPath: evt.Path, NewPath: evt.NewPath,
		}); err != nil && !errors.Is(err, ErrInvalidPath) {
			slog.Warn(m.cfg.LogPrefix+": could not move sidecar with file", "from", evt.Path, "to", evt.NewPath, "err", err)
		}
	case eventbus.EventDelete:
		if p, err := CleanPath(evt.Path, nil); err == nil {
			m.pendingMu.Lock()
			m.pending[pendingDir{serial: evt.DeviceSerial, dir: CleanDir(path.Dir(p))}] = true
			m.pendingMu.Unlock()
		}
	case eventbus.EventTrashChanged:
		m.sweepPending(ctx, fsys, evt.DeviceSerial)
	}
}

// Restorable lists the trash once and reports whether an item in it would
// restore to a path, so a sidecar whose file waits in the trash is kept for
// its return.
func Restorable(ctx context.Context, trasher vfs.Trasher) (func(p string) bool, error) {
	items, err := trasher.ListTrash(ctx)
	if err != nil {
		return nil, err
	}
	restorable := make(map[string]bool, len(items))
	for _, item := range items {
		restorable[CleanDir(item.OriginalPath)] = true
	}
	return func(p string) bool { return restorable[p] }, nil
}

func (m *Manager) sweepPending(ctx context.Context, fsys vfs.VFS, serial string) {
	trasher, ok := fsys.(vfs.Trasher)
	if !ok {
		return
	}
	m.pendingMu.Lock()
	var dirs []string
	for pending := range m.pending {
		if pending.serial == serial {
			dirs = append(dirs, pending.dir)
		}
	}
	m.pendingMu.Unlock()
	if len(dirs) == 0 {
		return
	}
	restorable, err := Restorable(ctx, trasher)
	if err != nil {
		slog.Warn(m.cfg.LogPrefix+": could not list the trash", "err", err)
		return
	}
	for _, dir := range dirs {
		if _, err := m.Sweep(SweepParams{
			Ctx: ctx, FS: fsys, Dir: dir, Restorable: restorable,
		}); err != nil {
			slog.Warn(m.cfg.LogPrefix+": could not sweep a folder", "dir", dir, "err", err)
			continue
		}
		if !Exists(ctx, fsys, path.Join(dir, m.cfg.DirName)) {
			m.pendingMu.Lock()
			delete(m.pending, pendingDir{serial: serial, dir: dir})
			m.pendingMu.Unlock()
		}
	}
}
