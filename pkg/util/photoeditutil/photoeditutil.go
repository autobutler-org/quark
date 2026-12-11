// Package photoeditutil finishes a photo edit (#4163). A saved edit is a
// rendered image file: Save puts it in the photo's place and keeps the file
// that was there in a hidden folder beside it (storageutil.OriginalsDirName),
// SaveCopy writes it as a new photo and leaves the original alone, and Revert
// puts the kept original back. The kept original follows its photo when the
// photo is renamed or moved, and goes once the photo leaves the trash for
// good. Every byte goes through pkg/vfs and is streamed, never held whole.
// docs/architecture/photo-edits.md is the design.
package photoeditutil

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"path"
	"sync"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

var (
	// ErrNotFound is a photo that does not exist, or is a folder.
	ErrNotFound = errors.New("photo not found")
	// ErrNoOriginal is a revert of a photo that has no kept original: it was
	// never saved over, or was reverted already.
	ErrNoOriginal = errors.New("photo has no original to revert to")
	// ErrInvalidPath is a path that is empty, or inside Quark's own
	// bookkeeping (the trash, a version store, the originals folder).
	ErrInvalidPath = errors.New("invalid photo path")
	// ErrUnsupportedFormat is edited content that is not an image in a format
	// the Quark can name: JPEG, PNG, WebP, GIF or BMP.
	ErrUnsupportedFormat = errors.New("the edited photo is not a supported image")
	// ErrFormatMismatch is a save over a photo with content in another format.
	// The photo keeps its name, so a JPEG cannot take the place of a HEIC;
	// SaveCopy can hold it instead.
	ErrFormatMismatch = errors.New("the edited photo is not in the photo's own format")
	// ErrNoFreeName is a copy that found every name it tried taken.
	ErrNoFreeName = errors.New("no free name for the edited copy")
)

// Store serializes the work on each photo's kept original. One Store serves
// the whole server, from deputil.Dependencies.
type Store struct {
	locks [lockStripes]sync.Mutex
	// pending holds the folders, per device, a file was trashed from since
	// startup: the only places a later permanent delete can orphan an original.
	pendingMu sync.Mutex
	pending   map[pendingDir]bool
}

// NewStore returns an empty Store. It starts nothing; Watch does.
func NewStore() *Store {
	return &Store{pending: make(map[pendingDir]bool)}
}

// OriginalPath is where the photo at p keeps its original once an edit has
// been saved over it. It says nothing about whether one is kept; Original does.
func OriginalPath(p string) string {
	return path.Join(path.Dir(p), storageutil.OriginalsDirName, path.Base(p))
}

// OriginalParams asks whether a photo has a kept original.
type OriginalParams struct {
	Ctx context.Context
	FS  vfs.VFS
	// Path is the photo's path on FS.
	Path string
}

// OriginalResult is a photo's kept original.
type OriginalResult struct {
	// Path is the kept original's path on the same device, empty when the
	// photo has none.
	Path string
	// Size is the kept original's size in bytes.
	Size int64
}

// Original reports the kept original of a photo. A photo that was never saved
// over has none, which is an empty result and no error.
func Original(params OriginalParams) (OriginalResult, error) {
	p, err := cleanPath(params.Path)
	if err != nil {
		return OriginalResult{}, err
	}
	info, err := params.FS.Stat(params.Ctx, OriginalPath(p))
	if errors.Is(err, vfs.ErrNotFound) || (err == nil && info.IsDir) {
		return OriginalResult{}, nil
	}
	if err != nil {
		return OriginalResult{}, err
	}
	return OriginalResult{Path: OriginalPath(p), Size: info.Size}, nil
}

// SaveParams saves an edit over a photo.
type SaveParams struct {
	Ctx context.Context
	FS  vfs.VFS
	// Bus hears that the photo changed. Nil publishes nothing.
	Bus *eventbus.Bus
	// Serial is the device FS belongs to, empty for the internal drive.
	Serial string
	// Path is the photo's path on FS.
	Path string
	// Content is the rendered edit. It is streamed and has to be an image in
	// the photo's own format.
	Content io.Reader
}

// SaveResult reports a save.
type SaveResult struct {
	// KeptOriginal is true when this save put the original aside, and false
	// when an earlier save already had: the first original is the one kept.
	KeptOriginal bool
}

// Save puts the rendered edit in the photo's place, at the same path and name,
// so everything keyed on the path (albums, favorites, shares) stays with it.
// The file that was there is copied aside first, unless an original is already
// kept, and the new bytes then replace the photo in one atomic write. A crash
// between the two leaves the photo as it was with a copy of itself kept.
func (s *Store) Save(params SaveParams) (SaveResult, error) {
	p, err := cleanPath(params.Path)
	if err != nil {
		return SaveResult{}, err
	}
	ctx, fsys := params.Ctx, params.FS
	if err := statPhoto(ctx, fsys, p); err != nil {
		return SaveResult{}, err
	}
	content := bufio.NewReaderSize(params.Content, sniffLen)
	format, err := sniff(content)
	if err != nil {
		return SaveResult{}, err
	}
	if !format.names(p) {
		return SaveResult{}, ErrFormatMismatch
	}
	unlock := s.lock(p)
	defer unlock()

	original := OriginalPath(p)
	if err := fsys.MkdirAll(ctx, path.Dir(original)); err != nil {
		return SaveResult{}, err
	}
	err = fsys.Copy(ctx, p, original, vfs.CopyOptions{IfNoneMatch: "*"})
	kept := err == nil
	if err != nil && !errors.Is(err, vfs.ErrConflict) {
		removeIfEmpty(ctx, fsys, path.Dir(original))
		return SaveResult{}, notFound(err)
	}
	if err := fsys.Write(ctx, p, content, vfs.WriteOptions{}); err != nil {
		// The photo is untouched, so an original this save put aside is a
		// second copy of it and nothing else.
		if kept {
			_ = fsys.Delete(ctx, original, vfs.DeleteOptions{})
			removeIfEmpty(ctx, fsys, path.Dir(original))
		}
		return SaveResult{}, err
	}
	publishChanged(params.Bus, params.Serial, p)
	return SaveResult{KeptOriginal: kept}, nil
}

// SaveCopyParams saves an edit as a new photo.
type SaveCopyParams struct {
	Ctx context.Context
	FS  vfs.VFS
	// Bus hears about the new file. Nil publishes nothing.
	Bus *eventbus.Bus
	// Serial is the device FS belongs to, empty for the internal drive.
	Serial string
	// Path is the path on FS of the photo that was edited.
	Path string
	// DestDir is the folder on FS the copy goes to. Empty is the photo's own.
	DestDir string
	// Content is the rendered edit, streamed.
	Content io.Reader
}

// SaveCopyResult is where the copy landed.
type SaveCopyResult struct {
	// Path is the copy's path on FS, with no leading slash.
	Path string
}

// SaveCopy writes the rendered edit as "<name> (edited).<ext>" beside the
// photo, or in DestDir, numbered " (1)", " (2)" when that name is taken. It
// never replaces a file, and the photo that was edited is not touched. The
// copy keeps the photo's extension when the content is in that format, and
// takes the content's own otherwise, so a JPEG rendered from a HEIC is named
// as a JPEG.
func (s *Store) SaveCopy(params SaveCopyParams) (SaveCopyResult, error) {
	p, err := cleanPath(params.Path)
	if err != nil {
		return SaveCopyResult{}, err
	}
	dir := path.Dir(p)
	if params.DestDir != "" {
		// The root cleans to "", which cleanPath refuses as a photo's path.
		if dir = cleanDir(params.DestDir); dir != "" {
			if dir, err = cleanPath(dir); err != nil {
				return SaveCopyResult{}, err
			}
		}
	}
	ctx, fsys := params.Ctx, params.FS
	if err := statPhoto(ctx, fsys, p); err != nil {
		return SaveCopyResult{}, err
	}
	content := bufio.NewReaderSize(params.Content, sniffLen)
	format, err := sniff(content)
	if err != nil {
		return SaveCopyResult{}, err
	}
	ext := path.Ext(p)
	if !format.names(p) {
		ext = format.ext
	}
	stem := path.Base(p)
	stem = stem[:len(stem)-len(path.Ext(p))] + " (edited)"
	for i := range maxCopyNames {
		name := stem + ext
		if i > 0 {
			name = fmt.Sprintf("%s (%d)%s", stem, i, ext)
		}
		dest := path.Join(dir, name)
		// A taken name is refused before the content is read, so the same
		// reader goes to the next name.
		err := fsys.Write(ctx, dest, content, vfs.WriteOptions{IfNoneMatch: "*"})
		if errors.Is(err, vfs.ErrConflict) {
			continue
		}
		if err != nil {
			return SaveCopyResult{}, err
		}
		publishChanged(params.Bus, params.Serial, dest)
		return SaveCopyResult{Path: dest}, nil
	}
	return SaveCopyResult{}, ErrNoFreeName
}

// RevertParams puts a photo's original back.
type RevertParams struct {
	Ctx context.Context
	FS  vfs.VFS
	// Bus hears that the photo changed. Nil publishes nothing.
	Bus *eventbus.Bus
	// Serial is the device FS belongs to, empty for the internal drive.
	Serial string
	// Path is the photo's path on FS.
	Path string
}

// RevertResult reports a revert.
type RevertResult struct{}

// Revert replaces the photo with its kept original, byte for byte, and then
// drops the kept copy. The original is written over the photo rather than
// renamed onto it, so the photo's modified time moves forward: the thumbnail
// cache and the backup mirror both read an older time as "nothing changed". A
// crash between the write and the drop leaves the photo reverted with its
// original still kept, and a second revert finishes the job.
func (s *Store) Revert(params RevertParams) (RevertResult, error) {
	p, err := cleanPath(params.Path)
	if err != nil {
		return RevertResult{}, err
	}
	unlock := s.lock(p)
	defer unlock()

	ctx, fsys := params.Ctx, params.FS
	if err := statPhoto(ctx, fsys, p); err != nil {
		return RevertResult{}, err
	}
	original := OriginalPath(p)
	src, err := fsys.Open(ctx, original)
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrIsDirectory) {
		return RevertResult{}, ErrNoOriginal
	}
	if err != nil {
		return RevertResult{}, err
	}
	err = fsys.Write(ctx, p, src, vfs.WriteOptions{})
	_ = src.Close()
	if err != nil {
		return RevertResult{}, err
	}
	if err := fsys.Delete(ctx, original, vfs.DeleteOptions{}); err != nil && !errors.Is(err, vfs.ErrNotFound) {
		slog.Warn("photo edits: could not drop a reverted photo's original", "path", original, "err", err)
	}
	removeIfEmpty(ctx, fsys, path.Dir(original))
	publishChanged(params.Bus, params.Serial, p)
	return RevertResult{}, nil
}

// FollowParams carries a kept original along with a photo that moved.
type FollowParams struct {
	Ctx     context.Context
	FS      vfs.VFS
	OldPath string
	NewPath string
}

// FollowResult reports whether an original moved.
type FollowResult struct {
	Moved bool
}

// Follow moves the kept original of the photo that was at OldPath to sit
// beside it at NewPath. It moves nothing unless the photo really left OldPath
// for NewPath: an original at OldPath whose photo is still there belongs to
// that photo. An original already at NewPath belonged to the file the move
// replaced, and gives way. A folder needs nothing: its originals travel
// inside it.
func (s *Store) Follow(params FollowParams) (FollowResult, error) {
	oldPath, err := cleanPath(params.OldPath)
	if err != nil {
		return FollowResult{}, err
	}
	newPath, err := cleanPath(params.NewPath)
	if err != nil {
		return FollowResult{}, err
	}
	if oldPath == newPath {
		return FollowResult{}, nil
	}
	unlock := s.lock(oldPath, newPath)
	defer unlock()

	ctx, fsys := params.Ctx, params.FS
	oldOriginal, newOriginal := OriginalPath(oldPath), OriginalPath(newPath)
	if info, err := fsys.Stat(ctx, oldOriginal); err != nil || info.IsDir || exists(ctx, fsys, oldPath) {
		return FollowResult{}, nil
	}
	if info, err := fsys.Stat(ctx, newPath); err != nil || info.IsDir {
		return FollowResult{}, nil
	}
	if err := fsys.Delete(ctx, newOriginal, vfs.DeleteOptions{}); err != nil && !errors.Is(err, vfs.ErrNotFound) {
		return FollowResult{}, err
	}
	if err := fsys.Move(ctx, oldOriginal, newOriginal); err != nil {
		return FollowResult{}, err
	}
	removeIfEmpty(ctx, fsys, path.Dir(oldOriginal))
	return FollowResult{Moved: true}, nil
}

// SweepParams removes the originals in one folder whose photo is gone for
// good.
type SweepParams struct {
	Ctx context.Context
	FS  vfs.VFS
	// Dir is the folder, namespace-relative; "" is the root.
	Dir string
	// Restorable reports whether the trash holds an item that would restore
	// to a path. An original whose photo is in the trash is kept for its
	// return.
	Restorable func(p string) bool
}

// SweepResult lists the photos whose originals were removed.
type SweepResult struct {
	Removed []string
}

// Sweep removes every kept original in Dir whose photo neither exists nor
// waits in the trash.
func (s *Store) Sweep(params SweepParams) (SweepResult, error) {
	var result SweepResult
	ctx, fsys := params.Ctx, params.FS
	originalsDir := path.Join(cleanDir(params.Dir), storageutil.OriginalsDirName)
	entries, err := fsys.List(ctx, originalsDir, nil)
	if err != nil {
		if errors.Is(err, vfs.ErrNotFound) {
			return result, nil
		}
		return result, err
	}
	for _, entry := range entries {
		photo := path.Join(cleanDir(params.Dir), entry.Name)
		if _, err := cleanPath(photo); err != nil {
			continue
		}
		unlock := s.lock(photo)
		gone := !exists(ctx, fsys, photo) && (params.Restorable == nil || !params.Restorable(photo))
		var removeErr error
		if gone {
			removeErr = fsys.Delete(ctx, OriginalPath(photo), vfs.DeleteOptions{Recursive: true})
		}
		unlock()
		if removeErr != nil && !errors.Is(removeErr, vfs.ErrNotFound) {
			return result, removeErr
		}
		if gone {
			result.Removed = append(result.Removed, photo)
		}
	}
	removeIfEmpty(ctx, fsys, originalsDir)
	return result, nil
}

// WatchParams keeps originals beside their photos.
type WatchParams struct {
	// Ctx stops the watcher when canceled; nil watches until the bus closes.
	Ctx context.Context
	Bus *eventbus.Bus
	// Registry holds one files namespace per device.
	Registry vfs.Registry
}

// Watch subscribes to the bus and follows every device's files: a moved
// photo's original moves with it, and once something leaves the trash for
// good, the folders a file was trashed from are swept. The subscription is
// made before Watch returns, so no event published afterwards is missed.
func (s *Store) Watch(params WatchParams) {
	if s == nil || params.Bus == nil {
		return
	}
	ctx := params.Ctx
	if ctx == nil {
		ctx = context.Background()
	}
	events, unsub := params.Bus.Subscribe("photo-edits")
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
				s.handleEvent(params, evt)
			}
		}
	}()
}
