// Package sharedlibrary owns the household's shared photo library (#4181): a folder in one group's own folder that
// every member of the group adds photos to and takes them out of. It holds the setting that turns the library on and
// the move in and out. internal/photos lists what is in it.
package sharedlibrary

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"path"
	"slices"
	"strings"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// The two ways a photo moves.
const (
	ActionAdd    = "add"
	ActionRemove = "remove"
)

// Why a photo was left where it was.
const (
	SkipReadOnly     = "read_only"
	SkipAlreadyThere = "already_there"
	// SkipNotFound covers a photo that is missing and one the caller may not
	// see, so the answer never says which.
	SkipNotFound = "not_found"
	SkipFailed   = "failed"
)

// maxNames bounds how many numbered names a move tries.
const maxNames = 10000

// MovePhotosParams moves photos into the shared library or out of it.
type MovePhotosParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	Registry vfs.Registry
	EventBus *eventbus.Bus
	// Access and View are the caller's: what they may change, and which
	// photos are in their locked private collection.
	Access accessutil.Access
	View   visibilityutil.View
	// Library is the shared library, which the caller has been found to be in.
	Library photos.SharedLibrary
	Action  string
	// DestDir is the folder on the internal drive the photos go in, by year
	// and month: the library, or the caller's own Photos folder.
	DestDir string
	Photos  []photos.PhotoRef
}

// MovedPhoto is a photo that moved, and where it is now.
type MovedPhoto struct {
	Serial    string `json:"serial"`
	RelPath   string `json:"relPath"`
	NewSerial string `json:"newSerial"`
	NewPath   string `json:"newPath"`
}

// SkippedPhoto is a photo that stayed, and why.
type SkippedPhoto struct {
	Serial  string `json:"serial"`
	RelPath string `json:"relPath"`
	Reason  string `json:"reason" enum:"read_only,already_there,not_found,failed"`
}

// MovePhotos moves each photo with the files that are one photo with it, a
// Live Photo's video or the other half of a RAW+JPEG pair. It goes through
// [files.MoveFile], so favorites, albums, edits and access rows follow. A
// person given a photo by itself, or who uploaded it into the library, keeps
// that access wherever it moves, as with any other move.
func MovePhotos(params MovePhotosParams) (moved []MovedPhoto, skipped []SkippedPhoto, err error) {
	m := mover{params: params, folders: map[photos.PhotoRef]folder{}, moved: map[photos.PhotoRef]string{}}
	if m.dst, err = files.FilesVFS(params.Registry, ""); err != nil {
		return nil, nil, err
	}
	moved, skipped = []MovedPhoto{}, []SkippedPhoto{}
	for _, photo := range params.Photos {
		if err := params.Ctx.Err(); err != nil {
			return nil, nil, err
		}
		if newPath, reason := m.move(photo.Serial, accessutil.Canonical(photo.RelPath)); reason != "" {
			skipped = append(skipped, SkippedPhoto{Serial: photo.Serial, RelPath: photo.RelPath, Reason: reason})
		} else {
			moved = append(moved, MovedPhoto{Serial: photo.Serial, RelPath: photo.RelPath, NewPath: newPath})
		}
	}
	return moved, skipped, nil
}

// folder is the names of one folder's files, by [photos.StemKey].
type folder map[string][]string

// mover is one MovePhotos call.
type mover struct {
	params MovePhotosParams
	dst    vfs.VFS
	// folders are the folders read so far, a photo's own and the ones they
	// go to, so a selection from one folder lists it once.
	folders map[photos.PhotoRef]folder
	// moved is where each file went, so the second half of a pair the caller
	// selected both halves of is answered with where it already is.
	moved map[photos.PhotoRef]string
}

// move moves the photo at p, a canonical path, and returns its new path or
// why it stayed.
func (m *mover) move(serial, p string) (newPath, skip string) {
	if at, ok := m.moved[photos.PhotoRef{Serial: serial, RelPath: p}]; ok {
		return at, ""
	}
	src, info, ok := m.find(serial, p)
	if !ok {
		return "", SkipNotFound
	}
	if m.params.Library.Contains(serial, p) == (m.params.Action == ActionAdd) {
		return "", SkipAlreadyThere
	}
	if !m.params.Access.Check(serial, p, accessutil.Write).Allowed {
		return "", SkipReadOnly
	}
	newPath, err := m.moveGroup(src, serial, p, info)
	if err != nil {
		slog.Error("shared library: could not move a photo", "path", p, "serial", serial, "err", err)
		return "", SkipFailed
	}
	return newPath, ""
}

// find looks up a photo or video the caller can see. Anything else, a folder,
// a document, the trash or a backup included, is not found.
func (m *mover) find(serial, p string) (vfs.VFS, vfs.FileInfo, bool) {
	fileType := storageutil.DetermineFileTypeFromPath(p)
	if (fileType != storageutil.FileTypeImage && fileType != storageutil.FileTypeVideo) ||
		storageutil.IsBackupPath(p) || slices.ContainsFunc(strings.Split(p, "/"), storageutil.IsInternalName) ||
		!m.params.Access.Check(serial, p, accessutil.Read).Readable || !m.params.View.Servable(serial, p) {
		return nil, vfs.FileInfo{}, false
	}
	src, err := files.FilesVFS(m.params.Registry, serial)
	if err != nil {
		return nil, vfs.FileInfo{}, false
	}
	info, err := src.Stat(m.params.Ctx, p)
	if err != nil || info.IsDir {
		return nil, vfs.FileInfo{}, false
	}
	return src, info, true
}

// moveGroup moves the photo at p and its paired files into the month it was
// taken in, and returns the photo's new path.
func (m *mover) moveGroup(src vfs.VFS, serial, p string, info vfs.FileInfo) (string, error) {
	taken, err := photos.CaptureDate(m.params.Ctx, m.params.Database.Queries, m.params.Registry, serial, p)
	if err != nil {
		return "", err
	}
	if taken.IsZero() {
		taken = info.ModTime.Local()
	}
	dir, name := path.Dir(p), path.Base(p)
	siblings, err := m.list(src, serial, dir)
	if err != nil {
		return "", err
	}
	group := []string{name}
	for _, other := range photos.PairedFiles(name, siblings[photos.StemKey(name)]) {
		at := path.Join(dir, other)
		// A half the caller may not change, or marked private when this one
		// is not, stays behind.
		if _, moved := m.moved[photos.PhotoRef{Serial: serial, RelPath: at}]; moved ||
			!m.params.Access.Check(serial, at, accessutil.Write).Allowed ||
			(m.params.View.Private(serial, at) && !m.params.View.Private(serial, p)) {
			continue
		}
		group = append(group, other)
	}
	targets, err := m.reserve(path.Join(m.params.DestDir, taken.Format("2006/01")), group)
	if err != nil {
		return "", err
	}
	for i, target := range targets {
		from := path.Join(dir, group[i])
		if err := files.MoveFile(files.MoveFileParams{
			Ctx: m.params.Ctx, Registry: m.params.Registry, EventBus: m.params.EventBus, Database: m.params.Database,
			OldFilePath: from, NewFilePath: target, OldDeviceSerial: serial,
		}); err != nil {
			if i == 0 {
				m.release(src, dir, group, targets)
				return "", err
			}
			// The photo itself has moved, so its other half is only logged.
			slog.Error("shared library: could not move a photo's other file", "path", from, "serial", serial, "err", err)
			m.release(src, dir, group[i:i+1], targets[i:i+1])
			continue
		}
		m.moved[photos.PhotoRef{Serial: serial, RelPath: from}] = target
	}
	return targets[0], nil
}

// list reads the names of the files in one folder, once.
func (m *mover) list(fsys vfs.VFS, serial, dir string) (folder, error) {
	key := photos.PhotoRef{Serial: serial, RelPath: dir}
	if names, ok := m.folders[key]; ok {
		return names, nil
	}
	entries, err := fsys.List(m.params.Ctx, dir, nil)
	if err != nil && !errors.Is(err, vfs.ErrNotFound) {
		return nil, fmt.Errorf("list %s: %w", dir, err)
	}
	names := folder{}
	for _, entry := range entries {
		if !entry.IsDir {
			names.add(entry.Name)
		}
	}
	m.folders[key] = names
	return names, nil
}

func (f folder) add(name string) {
	f[photos.StemKey(name)] = append(f[photos.StemKey(name)], name)
}

// reserve takes a free name in dir for each file of a group, all numbered
// alike, by writing an empty file there that nothing may already hold. The
// move then replaces that file, so two people adding IMG_1.jpg at once never
// overwrite each other. A name is also passed over when a file there would
// pair up with the group by its stem.
func (m *mover) reserve(dir string, group []string) ([]string, error) {
	there, err := m.list(m.dst, "", dir)
	if err != nil {
		return nil, err
	}
next:
	for n := range maxNames {
		names := make([]string, len(group))
		for i, name := range group {
			names[i] = numbered(name, n)
			same := there[photos.StemKey(names[i])]
			if slices.ContainsFunc(same, func(s string) bool { return strings.EqualFold(s, names[i]) }) ||
				len(photos.PairedFiles(names[i], same)) > 0 {
				continue next
			}
		}
		targets := make([]string, 0, len(names))
		for _, name := range names {
			target := path.Join(dir, name)
			err := m.dst.Write(m.params.Ctx, target, strings.NewReader(""), vfs.WriteOptions{IfNoneMatch: "*"})
			if err != nil {
				m.drop(targets)
				if errors.Is(err, vfs.ErrConflict) {
					continue next
				}
				return nil, fmt.Errorf("reserve %s: %w", target, err)
			}
			targets = append(targets, target)
		}
		for _, name := range names {
			there.add(name)
		}
		return targets, nil
	}
	return nil, fmt.Errorf("no free name for %s in %s", group[0], dir)
}

// numbered is name with " (n)" before its extension, or name itself for 0.
func numbered(name string, n int) string {
	if n == 0 {
		return name
	}
	ext := path.Ext(name)
	return fmt.Sprintf("%s (%d)%s", strings.TrimSuffix(name, ext), n, ext)
}

// release gives back the names of files that did not move. A move can fail
// after the file arrived, so a name that holds something is kept unless its
// source is still there: it may be the only copy.
func (m *mover) release(src vfs.VFS, dir string, group, targets []string) {
	ctx := context.WithoutCancel(m.params.Ctx)
	for i, target := range targets {
		held, err := m.dst.Stat(ctx, target)
		if err != nil {
			continue
		}
		if _, err := src.Stat(ctx, path.Join(dir, group[i])); held.Size == 0 || err == nil {
			m.drop([]string{target})
		}
	}
}

// drop removes reserved names nothing was moved onto.
func (m *mover) drop(targets []string) {
	for _, target := range targets {
		if err := m.dst.Delete(context.WithoutCancel(m.params.Ctx), target, vfs.DeleteOptions{}); err != nil {
			slog.Error("shared library: could not remove a reserved name", "path", target, "err", err)
		}
	}
}
