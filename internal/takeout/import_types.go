package takeout

import (
	"archive/zip"
	"context"
	"io"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// importRun is one [Import] under way: the open archives, what was found in
// them, and what has been done so far.
type importRun struct {
	params ImportParams
	// fsys is the drive the archives are on and the photos go to.
	fsys     vfs.VFS
	archives []openedZip
	// media is every photo and video in the archives, in archive order.
	media []*mediaEntry
	// sidecars holds each folder's sidecars by name, from whichever archive
	// has them: a split export may put a photo and its sidecar in different
	// zips.
	sidecars map[string]map[string]*zip.File
	// albumTitles is each folder's album name from its metadata file.
	albumTitles map[string]string
	// photos is each distinct photo, by content hash, in the order first
	// met.
	photos []*photo
	// albums is the account's top-level albums by folded name, filled the
	// first time one is needed.
	albums map[string]db.PhotoAlbum
	// madeFolders are the folders already made in this run.
	madeFolders map[string]bool
	// total and done measure progress in bytes: every entry is read twice,
	// once to hash it and once to store it.
	total, done int64
	result      ImportResult
}

// openedZip is one archive of the export, open for the whole import.
type openedZip struct {
	path string
	file vfs.File
	zip  *zip.Reader
}

// mediaEntry is one photo or video in an archive.
type mediaEntry struct {
	file *zip.File
	// dir is the folder it is in, inside the archive.
	dir string
	// name is its file name.
	name string
	// takenAt is the capture date its sidecar gives, zero without one.
	takenAt time.Time
	// hash is its content's SHA-256 in lowercase hex.
	hash string
}

// photo is one distinct photo of the export and every place it appears: its
// year folder, and each album listing it.
type photo struct {
	hash    string
	entries []*mediaEntry
}

// folderKind is what an export folder means to the import.
type folderKind int

const (
	// folderPlain holds photos in no album: a year folder or the archive.
	folderPlain folderKind = iota
	// folderAlbum is an album.
	folderAlbum
	// folderTrash is the Google Photos trash, which is not imported.
	folderTrash
)

// contextReader stops a long copy once its context is canceled.
type contextReader struct {
	ctx context.Context
	r   io.Reader
}

// Read reads from r unless ctx is done.
func (c contextReader) Read(p []byte) (int, error) {
	if err := c.ctx.Err(); err != nil {
		return 0, err
	}
	return c.r.Read(p)
}
