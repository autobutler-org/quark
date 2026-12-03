package photoeditutil

import (
	"bufio"
	"context"
	"errors"
	"hash/fnv"
	"io"
	"log/slog"
	"net/http"
	"path"
	"slices"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// cleanDir spells a folder one way: slash-separated, no leading slash, and ""
// for the root.
func cleanDir(p string) string {
	return strings.TrimPrefix(path.Clean("/"+strings.ReplaceAll(p, "\\", "/")), "/")
}

// cleanPath is cleanDir for a photo an original can sit beside. The root, and
// anything inside Quark's own bookkeeping (the trash, a version store, the
// originals folder), is refused.
func cleanPath(p string) (string, error) {
	clean := cleanDir(p)
	if clean == "" || slices.ContainsFunc(strings.Split(clean, "/"), storageutil.IsInternalName) {
		return "", ErrInvalidPath
	}
	return clean, nil
}

// names reports whether a file at p, by its extension, is in this format.
func (f format) names(p string) bool {
	return slices.Contains(f.exts, strings.ToLower(path.Ext(p)))
}

// sniff tells the format of the edited content from its first bytes, without
// consuming them.
func sniff(content *bufio.Reader) (format, error) {
	head, err := content.Peek(sniffLen)
	if err != nil && !errors.Is(err, io.EOF) {
		return format{}, err
	}
	mime := http.DetectContentType(head)
	for _, f := range formats {
		if f.mime == mime {
			return f, nil
		}
	}
	return format{}, ErrUnsupportedFormat
}

// statPhoto is nil for a file at p, and ErrNotFound for a folder or nothing.
func statPhoto(ctx context.Context, fsys vfs.VFS, p string) error {
	info, err := fsys.Stat(ctx, p)
	if err != nil {
		return notFound(err)
	}
	if info.IsDir {
		return ErrNotFound
	}
	return nil
}

func exists(ctx context.Context, fsys vfs.VFS, p string) bool {
	_, err := fsys.Stat(ctx, p)
	return err == nil
}

// removeIfEmpty removes a folder with nothing in it, so a photo whose
// original went does not leave an empty originals folder behind.
func removeIfEmpty(ctx context.Context, fsys vfs.VFS, dir string) {
	if entries, err := fsys.List(ctx, dir, nil); err == nil && len(entries) == 0 {
		_ = fsys.Delete(ctx, dir, vfs.DeleteOptions{Recursive: true})
	}
}

// notFound turns the namespace's not-found into this package's, and leaves
// every other error as it is.
func notFound(err error) error {
	if errors.Is(err, vfs.ErrNotFound) {
		return ErrNotFound
	}
	return err
}

// publishChanged tells open clients, the indexes and the backup mirror that
// the file at p has new content.
func publishChanged(bus *eventbus.Bus, serial, p string) {
	if bus != nil {
		bus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: p, DeviceSerial: serial})
	}
}

// lock takes the stripes the given photos map to, in order, and returns the
// unlock.
func (s *Store) lock(photos ...string) func() {
	stripes := make([]int, 0, len(photos))
	for _, p := range photos {
		h := fnv.New32a()
		_, _ = h.Write([]byte(p))
		stripes = append(stripes, int(h.Sum32()%lockStripes))
	}
	slices.Sort(stripes)
	stripes = slices.Compact(stripes)
	for _, i := range stripes {
		s.locks[i].Lock()
	}
	return func() {
		for _, i := range slices.Backward(stripes) {
			s.locks[i].Unlock()
		}
	}
}

// handleEvent is Watch's reaction to one event.
func (s *Store) handleEvent(params WatchParams, evt eventbus.Event) {
	fsys, err := vfs.FilesFS(params.Registry, evt.DeviceSerial)
	if err != nil {
		return
	}
	ctx := context.Background()
	switch evt.Kind {
	case eventbus.EventMove:
		if _, err := s.Follow(FollowParams{Ctx: ctx, FS: fsys, OldPath: evt.Path, NewPath: evt.NewPath}); err != nil &&
			!errors.Is(err, ErrInvalidPath) {
			slog.Warn("photo edits: could not move an original with its photo", "from", evt.Path, "to", evt.NewPath, "err", err)
		}
	case eventbus.EventDelete:
		if p, err := cleanPath(evt.Path); err == nil {
			s.pendingMu.Lock()
			s.pending[pendingDir{serial: evt.DeviceSerial, dir: cleanDir(path.Dir(p))}] = true
			s.pendingMu.Unlock()
		}
	case eventbus.EventTrashChanged:
		s.sweepPending(ctx, fsys, evt.DeviceSerial)
	}
}

// sweepPending sweeps every folder on one device a file was trashed from,
// checking the trash once for all of them. A folder is forgotten once it
// keeps no originals.
func (s *Store) sweepPending(ctx context.Context, fsys vfs.VFS, serial string) {
	trasher, ok := fsys.(vfs.Trasher)
	if !ok {
		return
	}
	s.pendingMu.Lock()
	var dirs []string
	for pending := range s.pending {
		if pending.serial == serial {
			dirs = append(dirs, pending.dir)
		}
	}
	s.pendingMu.Unlock()
	if len(dirs) == 0 {
		return
	}
	items, err := trasher.ListTrash(ctx)
	if err != nil {
		slog.Warn("photo edits: could not list the trash", "err", err)
		return
	}
	// A trashed folder takes its originals into the trash with it, so only a
	// photo trashed on its own leaves an original behind to decide about.
	restorable := make(map[string]bool, len(items))
	for _, item := range items {
		restorable[cleanDir(item.OriginalPath)] = true
	}
	for _, dir := range dirs {
		if _, err := s.Sweep(SweepParams{
			Ctx: ctx, FS: fsys, Dir: dir, Restorable: func(p string) bool { return restorable[p] },
		}); err != nil {
			slog.Warn("photo edits: could not sweep a folder", "dir", dir, "err", err)
			continue
		}
		if !exists(ctx, fsys, path.Join(dir, storageutil.OriginalsDirName)) {
			s.pendingMu.Lock()
			delete(s.pending, pendingDir{serial: serial, dir: dir})
			s.pendingMu.Unlock()
		}
	}
}
