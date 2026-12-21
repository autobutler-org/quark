package sites

import (
	"context"
	"errors"
	"io"
	"io/fs"
	"net/http"
	"path"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// siteFS is a published folder as http.FileServer reads it, for one request.
//
// It leaves out, from listings as well as from requests: names starting with a
// dot, such as .git and .env; photos any account keeps in its private
// collection (#3499); and a symlink that leads out of the folder. Photos lose
// their location, as every copy leaving the Quark does (#4177).
type siteFS struct {
	ctx    context.Context
	fsys   vfs.VFS
	access accessutil.Access
	serial string
	root   string
	// private holds the private photos under root, by path on the device.
	private map[string]bool
}

// openSite finds the folder published under slug: sql.ErrNoRows when there is
// none, and vfs.ErrNotFound when it is in the trash or its device is gone.
func openSite(ctx context.Context, deps Deps, slug string) (siteFS, error) {
	folder, err := deps.Database.Queries.GetPublishedFolderBySlug(ctx, slug)
	if err != nil {
		return siteFS{}, err
	}
	if storageutil.IsTrashPath(folder.RelPath) {
		return siteFS{}, vfs.ErrNotFound
	}
	fsys, err := vfs.FilesFS(deps.VFSRegistry, folder.DeviceSerial)
	if err != nil {
		return siteFS{}, err
	}
	access, err := accessutil.FolderReader(deps.Storage, folder.DeviceSerial, folder.RelPath)
	if err != nil {
		return siteFS{}, err
	}
	marked, err := deps.Database.Queries.ListPrivatePhotosUnder(ctx, db.ListPrivatePhotosUnderParams{
		DeviceSerial: folder.DeviceSerial, RelPath: folder.RelPath,
	})
	if err != nil {
		return siteFS{}, err
	}
	private := make(map[string]bool, len(marked))
	for _, rel := range marked {
		private[rel] = true
	}
	return siteFS{
		ctx: ctx, fsys: fsys, access: access,
		serial: folder.DeviceSerial, root: folder.RelPath, private: private,
	}, nil
}

// visible reports whether a visitor may know rel, a path on the device, exists.
func (s siteFS) visible(rel string) bool {
	return !s.private[rel] &&
		!strings.Contains(strings.TrimPrefix(rel, s.root), "/.") &&
		s.access.Check(s.serial, rel, accessutil.Read).Readable
}

// Open implements http.FileSystem.
func (s siteFS) Open(name string) (http.File, error) {
	rel := path.Join(s.root, path.Clean("/"+name))
	if !s.visible(rel) {
		return nil, fs.ErrNotExist
	}
	info, err := s.fsys.Stat(s.ctx, rel)
	if err != nil {
		return nil, openError(err)
	}
	if info.IsDir {
		return &siteFile{info: siteInfo{info}, list: func() ([]fs.FileInfo, error) { return s.list(rel) }}, nil
	}
	opened, err := files.OpenStripped(files.OpenStrippedParams{
		Ctx: s.ctx, FS: s.fsys, FilePath: rel, Info: info,
		Options: photos.StripOptions{Location: true},
	})
	if err != nil {
		return nil, openError(err)
	}
	return &siteFile{ReadSeeker: opened.File, Closer: opened.Source, info: siteInfo{info}}, nil
}

func (s siteFS) list(rel string) ([]fs.FileInfo, error) {
	entries, err := s.fsys.List(s.ctx, rel, &vfs.ListFilter{SkipFolderSizes: true})
	if err != nil {
		return nil, openError(err)
	}
	out := make([]fs.FileInfo, 0, len(entries))
	for _, entry := range entries {
		if s.visible(path.Join(rel, entry.Name)) {
			out = append(out, siteInfo{entry})
		}
	}
	return out, nil
}

// openError answers 404 for a path with nothing to serve, and for a photo
// whose location can't be removed. http.FileServer turns the rest into 500.
func openError(err error) error {
	var gone *files.NotFoundError
	if errors.Is(err, vfs.ErrNotFound) || errors.As(err, &gone) || errors.Is(err, photos.ErrCannotStrip) {
		return fs.ErrNotExist
	}
	return err
}

// siteFile is one open file or folder. A folder has no ReadSeeker or Closer.
type siteFile struct {
	io.ReadSeeker
	io.Closer
	info siteInfo
	list func() ([]fs.FileInfo, error)
}

func (f *siteFile) Close() error {
	if f.Closer == nil {
		return nil
	}
	return f.Closer.Close()
}

func (f *siteFile) Stat() (fs.FileInfo, error) { return f.info, nil }

// Readdir lists the whole folder whatever the count: http.FileServer, its only
// caller, always asks for everything.
func (f *siteFile) Readdir(int) ([]fs.FileInfo, error) {
	if f.list == nil {
		return nil, fs.ErrInvalid
	}
	return f.list()
}

// siteInfo is a vfs.FileInfo as an fs.FileInfo.
type siteInfo struct{ vfs.FileInfo }

func (i siteInfo) Name() string       { return i.FileInfo.Name }
func (i siteInfo) Size() int64        { return i.FileInfo.Size }
func (i siteInfo) ModTime() time.Time { return i.FileInfo.ModTime }
func (i siteInfo) IsDir() bool        { return i.FileInfo.IsDir }
func (i siteInfo) Sys() any           { return nil }

func (i siteInfo) Mode() fs.FileMode {
	if i.FileInfo.IsDir {
		return fs.ModeDir | 0o555
	}
	return 0o444
}
