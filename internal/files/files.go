package files

import (
	"archive/zip"
	"context"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/reading"
	"github.com/autobutler-org/quark/internal/trash"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"io"
	"log"
	"net/http"
	"path"
	"path/filepath"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

// FileNode is a file or folder as the listing endpoints report it.
type FileNode struct {
	Name           string `json:"name"`
	Size           int64  `json:"size"`
	CompressedSize int64  `json:"compressedSize,omitempty"`
	IsDir          bool   `json:"isDir"`
	DeviceName     string `json:"deviceName"`
	DevicePath     string `json:"devicePath"`
	DirPath        string `json:"dirPath"` // Directory path containing the file, for easier client-side handling
	FullPath       string `json:"fullPath"`
	DeviceSerial   string `json:"deviceSerial"`
	// Devices names every device a folder exists on, when the listing merged
	// it from several; DeviceName and DeviceSerial are the first of them.
	Devices  []vfs.DeviceRef `json:"devices,omitempty"`
	FileType string          `json:"fileType"` // Kept for older clients; route viewers by file name instead
	// ModifiedAt is when the entry last changed. It is left out when the source
	// does not say, as some entries inside an archive do not.
	ModifiedAt time.Time `json:"modifiedAt,omitzero"`
}

// ErrNoFilesNamespace reports a VFS registry without the local files namespace.
// Nothing can be listed or written through a registry that does not have it.
var ErrNoFilesNamespace = errors.New("files namespace not registered")

// NotFoundError reports a path none of the sources could produce. The handler
// answers it with 404; the message reaches the client unchanged.
type NotFoundError struct {
	Err error
}

func (e *NotFoundError) Error() string { return e.Err.Error() }

func (e *NotFoundError) Unwrap() error { return e.Err }

func (e *NotFoundError) HTTPStatus() int { return http.StatusNotFound }

func (e *NotFoundError) GetStatus() int { return http.StatusNotFound }

// UnsupportedError reports something the request asked for that this build
// cannot do — an archive compressed with a method Go's archive/zip does not
// implement, say. The caller is at fault, not the server, so the handler
// answers it with 400 rather than the bare 500 it used to (#1705).
type UnsupportedError struct {
	Err error
}

func (e *UnsupportedError) Error() string { return e.Err.Error() }

func (e *UnsupportedError) Unwrap() error { return e.Err }

func (e *UnsupportedError) HTTPStatus() int { return http.StatusBadRequest }

func (e *UnsupportedError) GetStatus() int { return http.StatusBadRequest }

// InvalidRequestError reports a request that can never succeed as written —
// a path that climbs out of the files directory, say, or a batch over its
// limit. The caller is at fault, so the handler answers it with 400 (#2573).
type InvalidRequestError struct {
	Err error
}

func (e *InvalidRequestError) Error() string { return e.Err.Error() }

func (e *InvalidRequestError) Unwrap() error { return e.Err }

func (e *InvalidRequestError) HTTPStatus() int { return http.StatusBadRequest }

func (e *InvalidRequestError) GetStatus() int { return http.StatusBadRequest }

// ErrNoDevice reports a serial with no files namespace: a storage device that
// is not attached. The handler answers it with 404.
var ErrNoDevice = errors.New("storage device not found")

// FilesVFS returns the namespace holding the files of the device with this
// serial, the internal drive's for the empty serial. A registry without the
// internal drive's namespace is [ErrNoFilesNamespace]; a serial with no
// namespace of its own is a [NotFoundError] wrapping [ErrNoDevice], never the
// internal drive.
func FilesVFS(registry vfs.Registry, serial string) (vfs.VFS, error) {
	fsys, err := vfs.FilesFS(registry, serial)
	if err == nil {
		return fsys, nil
	}
	if errors.Is(err, vfs.ErrNotFound) {
		return nil, notFound(ErrNoDevice)
	}
	return nil, ErrNoFilesNamespace
}

// dbRelPath spells a path the way the photo tables key it: slash-separated,
// cleaned, no leading slash. The file routes resolve "/a.jpg" and "a.jpg" to
// the same file, so the rows have to be matched on one spelling.
func dbRelPath(p string) string {
	return strings.TrimPrefix(path.Clean("/"+filepath.ToSlash(p)), "/")
}

// movePhotoRows points favorites, backup and import records, album items, collection
// exclusions, tags, rotations, captions and key photos at a moved file, or at
// everything under a moved folder. A row whose destination already exists is
// left behind by the update and dropped afterwards: the file it named is gone.
func movePhotoRows(ctx context.Context, q db.Querier, oldSerial, oldPath, newSerial, newPath string) error {
	oldPath, newPath = dbRelPath(oldPath), dbRelPath(newPath)
	if oldPath == "" || newPath == "" || (oldSerial == newSerial && oldPath == newPath) {
		return nil
	}
	if err := q.MoveFavorites(ctx, db.MoveFavoritesParams{
		OldDeviceSerial: oldSerial, OldRelPath: oldPath,
		NewDeviceSerial: newSerial, NewRelPath: newPath,
	}); err != nil {
		return err
	}
	if err := q.DeleteFavoritesUnder(ctx, db.DeleteFavoritesUnderParams{DeviceSerial: oldSerial, RelPath: oldPath}); err != nil {
		return err
	}
	if err := q.MovePhotoBackupUploads(ctx, db.MovePhotoBackupUploadsParams{
		OldDeviceSerial: oldSerial, OldRelPath: oldPath,
		NewDeviceSerial: newSerial, NewRelPath: newPath,
	}); err != nil {
		return err
	}
	if err := q.DeletePhotoBackupUploadsUnder(ctx, db.DeletePhotoBackupUploadsUnderParams{DeviceSerial: oldSerial, RelPath: oldPath}); err != nil {
		return err
	}
	if err := q.MovePhotoImports(ctx, db.MovePhotoImportsParams{
		OldDeviceSerial: oldSerial, OldRelPath: oldPath,
		NewDeviceSerial: newSerial, NewRelPath: newPath,
	}); err != nil {
		return err
	}
	if err := q.DeletePhotoImportsUnder(ctx, db.DeletePhotoImportsUnderParams{DeviceSerial: oldSerial, RelPath: oldPath}); err != nil {
		return err
	}
	if err := q.MoveAlbumItems(ctx, db.MoveAlbumItemsParams{
		OldDeviceSerial: oldSerial, OldRelPath: oldPath,
		NewDeviceSerial: newSerial, NewRelPath: newPath,
	}); err != nil {
		return err
	}
	if err := q.DeletePhotoFromAllAlbums(ctx, db.DeletePhotoFromAllAlbumsParams{DeviceSerial: oldSerial, RelPath: oldPath}); err != nil {
		return err
	}
	if err := q.MoveAlbumExclusions(ctx, db.MoveAlbumExclusionsParams{
		OldDeviceSerial: oldSerial, OldRelPath: oldPath,
		NewDeviceSerial: newSerial, NewRelPath: newPath,
	}); err != nil {
		return err
	}
	if err := q.DeleteAlbumExclusionsUnder(ctx, db.DeleteAlbumExclusionsUnderParams{DeviceSerial: oldSerial, RelPath: oldPath}); err != nil {
		return err
	}
	if err := q.MovePhotoTagItems(ctx, db.MovePhotoTagItemsParams{
		OldDeviceSerial: oldSerial, OldRelPath: oldPath,
		NewDeviceSerial: newSerial, NewRelPath: newPath,
	}); err != nil {
		return err
	}
	if err := q.DeletePhotoTagItemsUnder(ctx, db.DeletePhotoTagItemsUnderParams{DeviceSerial: oldSerial, RelPath: oldPath}); err != nil {
		return err
	}
	// A rotation and a caption describe the file, not an account, so the
	// moved one wins: whatever was stored at the destination belonged to a
	// file that is gone (#4284, #4176).
	if err := q.DeletePhotoRotationsUnder(ctx, db.DeletePhotoRotationsUnderParams{DeviceSerial: newSerial, RelPath: newPath}); err != nil {
		return err
	}
	if err := q.MovePhotoRotations(ctx, db.MovePhotoRotationsParams{
		OldDeviceSerial: oldSerial, OldRelPath: oldPath,
		NewDeviceSerial: newSerial, NewRelPath: newPath,
	}); err != nil {
		return err
	}
	// A location or date edit describes the photo too, so the moved one
	// wins the same way (#4175, #4174).
	if err := q.DeletePhotoEditsUnder(ctx, db.DeletePhotoEditsUnderParams{DeviceSerial: newSerial, RelPath: newPath}); err != nil {
		return err
	}
	if err := q.MovePhotoEdits(ctx, db.MovePhotoEditsParams{
		OldDeviceSerial: oldSerial, OldRelPath: oldPath,
		NewDeviceSerial: newSerial, NewRelPath: newPath,
	}); err != nil {
		return err
	}
	if err := q.DeletePhotoCaptionsUnder(ctx, db.DeletePhotoCaptionsUnderParams{DeviceSerial: newSerial, RelPath: newPath}); err != nil {
		return err
	}
	if err := q.MovePhotoCaptions(ctx, db.MovePhotoCaptionsParams{
		OldDeviceSerial: oldSerial, OldRelPath: oldPath,
		NewDeviceSerial: newSerial, NewRelPath: newPath,
	}); err != nil {
		return err
	}
	// A key photo follows its Live Photo the same way (#4159): what was
	// chosen at the destination was chosen for a file that is gone.
	if err := q.DeletePhotoKeyFramesUnder(ctx, db.DeletePhotoKeyFramesUnderParams{DeviceSerial: newSerial, RelPath: newPath}); err != nil {
		return err
	}
	if err := q.MovePhotoKeyFrames(ctx, db.MovePhotoKeyFramesParams{
		OldDeviceSerial: oldSerial, OldRelPath: oldPath,
		NewDeviceSerial: newSerial, NewRelPath: newPath,
	}); err != nil {
		return err
	}
	// Hashes are dropped rather than carried: the next thumbnail at the new
	// path computes them again, and a stale row would list a duplicate that
	// is no longer there (#1666).
	return q.DeletePhotoHashesUnder(ctx, db.DeletePhotoHashesUnderParams{DeviceSerial: oldSerial, RelPath: oldPath})
}

// climbsOut reports whether the parts, joined, leave the directory they are
// relative to. Joining onto "." makes a leading slash relative, the way the
// storage layer joins a path onto the files directory.
func climbsOut(parts ...string) bool {
	rel := filepath.Join(append([]string{"."}, parts...)...)
	return rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator))
}

// invalidPath marks a path the caller should never have sent as a 400.
func invalidPath(p string) error {
	return &InvalidRequestError{Err: fmt.Errorf("invalid file path: %q", p)}
}

// notFound marks an error as a 404 for the handler.
func notFound(err error) error { return &NotFoundError{Err: err} }

// notFoundf marks a formatted message as a 404 for the handler.
func notFoundf(format string, args ...any) error {
	return &NotFoundError{Err: fmt.Errorf(format, args...)}
}

// zipMethodNames names the compression methods a zip may declare. Go's
// archive/zip implements only Store (0) and Deflate (8); everything else comes
// back as the bare "zip: unsupported compression algorithm", which tells the
// user nothing about which archive is at fault or what to do about it.
var zipMethodNames = map[uint16]string{
	1:  "Shrink",
	2:  "Reduce",
	6:  "Implode",
	9:  "Deflate64",
	12: "BZIP2",
	14: "LZMA",
	93: "Zstandard",
	95: "XZ",
	96: "JPEG",
	97: "WavPack",
	98: "PPMd",
}

// openZipEntry opens an entry, translating a method this build cannot
// decompress into an [UnsupportedError] that names the method and the fix.
func openZipEntry(f *zip.File) (io.ReadCloser, error) {
	rc, err := f.Open()
	if err == nil {
		return rc, nil
	}
	if f.Method != zip.Store && f.Method != zip.Deflate {
		name, known := zipMethodNames[f.Method]
		if !known {
			name = fmt.Sprintf("method %d", f.Method)
		}
		return nil, &UnsupportedError{Err: fmt.Errorf(
			"archive entry %s uses %s compression, which is not supported; re-create the archive using standard Deflate compression",
			f.Name, name)}
	}
	return nil, fmt.Errorf("failed to open archive entry %s: %w", f.Name, err)
}

const defaultRecentLimit = 20
const maxRecentLimit = 200

// ListFilesParams lists one directory level, merged across the devices the
// serials select.
type ListFilesParams struct {
	// Ctx bounds the listing.
	Ctx context.Context
	// Registry holds a files namespace per device; the listing fans out over
	// the ones Serials selects.
	Registry vfs.Registry
	// Access decides what the listing may show (#1903). The zero value shows
	// nothing.
	Access accessutil.Access
	// RootDir is the directory to list, empty for the storage root.
	RootDir string
	// Serials scopes the listing to those devices, empty for all of them.
	Serials []string
	// Index sizes each folder from memory when one has been built; nil walks
	// every folder listed to size it.
	Index *indexutil.FileIndex
}

// ListFilesResult is one directory level.
type ListFilesResult struct {
	Files []FileNode
}

// ListFiles returns the direct children of RootDir that the caller may see:
// what they can read, and the folders on the way to something shared with
// them deeper down. A folder they can see none of is reported as not found,
// the same as one that does not exist.
func ListFiles(params ListFilesParams) (ListFilesResult, error) {
	if climbsOut(params.RootDir) {
		return ListFilesResult{}, invalidPath(params.RootDir)
	}
	if accessutil.Canonical(params.RootDir) != "" && !params.Access.VisibleOnAny(params.Serials, params.RootDir) {
		return ListFilesResult{}, notFoundf("folder not found: %s", params.RootDir)
	}

	files, err := listFilesVFS(params.Ctx, params.Registry, params.RootDir, params.Serials, params.Index != nil)
	if err != nil {
		return ListFilesResult{}, err
	}
	if params.Index != nil {
		for i, f := range files {
			if f.IsDir {
				// A folder the index does not hold stays at zero.
				files[i].Size, _ = params.Index.FolderSize(f.DeviceSerial, f.DirPath)
			}
		}
	}
	return ListFilesResult{Files: visibleFiles(params.Access, files)}, nil
}

// visibleFiles keeps the listed files the caller may see, located by their
// files-relative DirPath.
func visibleFiles(access accessutil.Access, files []FileNode) []FileNode {
	return accessutil.VisibleChildren(accessutil.VisibleChildrenParams[FileNode]{
		Access:   access,
		Children: files,
		Locate:   func(f FileNode) (string, string) { return f.DeviceSerial, f.DirPath },
	}).Children
}

// readable reports whether the caller can read a search match. Unlike a
// folder listing, a flat result across the tree has no breadcrumbs to keep
// (#1907).
func readable(access accessutil.Access, serial, relPath string) bool {
	return access.Check(serial, relPath, accessutil.Read).Readable
}

// listFilesVFS lists files via the VFS registry, optionally scoped to specific
// device serials. skipFolderSizes leaves each folder's Size zero rather than
// walking it.
func listFilesVFS(ctx context.Context, registry vfs.Registry, rootDir string, serials []string, skipFolderSizes bool) ([]FileNode, error) {
	if _, err := FilesVFS(registry, ""); err != nil {
		return nil, err
	}
	infos, err := vfs.ListDevices(vfs.ListDevicesParams{
		Ctx: ctx, Registry: registry, Path: rootDir,
		Filter: &vfs.ListFilter{Recursive: false, SerialFilter: serials, SkipFolderSizes: skipFolderSizes},
	})
	if err != nil {
		if errors.Is(err, vfs.ErrNotFound) {
			return nil, notFoundf("folder not found: %s", rootDir)
		}
		return nil, err
	}
	result := make([]FileNode, len(infos))
	for i, fi := range infos {
		result[i] = vfsFileNode(fi)
	}
	return result, nil
}

// vfsFileNode is a VFS entry as every listing reports it.
func vfsFileNode(fi vfs.FileInfo) FileNode {
	fileType := storageutil.FileTypeFolder
	if !fi.IsDir {
		fileType = storageutil.DetermineFileTypeFromPath(fi.Path)
	}
	return FileNode{
		Name:         fi.Name,
		Size:         fi.Size,
		IsDir:        fi.IsDir,
		DeviceName:   fi.DeviceName,
		DevicePath:   fi.DevicePath,
		DirPath:      fi.Path,
		FullPath:     fi.Path,
		DeviceSerial: fi.DeviceSerial,
		Devices:      fi.Devices,
		FileType:     string(fileType),
		ModifiedAt:   fi.ModTime,
	}
}

// ParseRecentLimit reads the ?limit= query parameter for the recent listing,
// falling back to the default for anything missing or unparseable and clamping
// the page size to the maximum.
func ParseRecentLimit(raw string) int {
	if raw == "" {
		raw = strconv.Itoa(defaultRecentLimit)
	}
	limit, err := strconv.Atoi(raw)
	if err != nil || limit <= 0 {
		limit = defaultRecentLimit
	}
	if limit > maxRecentLimit {
		limit = maxRecentLimit
	}
	return limit
}

// ListRecentParams describes the newest-first listing across every managed device.
type ListRecentParams struct {
	// Ctx bounds the listing.
	Ctx context.Context
	// Registry holds a files namespace per device.
	Registry vfs.Registry
	// Serials scopes the listing to those devices, empty for all of them.
	Serials []string
	// Access drops the files the caller cannot read, before the limit applies.
	Access accessutil.Access
	// Visibility drops the caller's own private photos while their private
	// collection is locked (#3499).
	Visibility visibilityutil.View
	// Limit caps how many files come back.
	Limit int
	// Index answers the listing from memory when one has been built; nil
	// walks the VFS.
	Index *indexutil.FileIndex
}

// ListRecentResult is the newest-first page of files.
type ListRecentResult struct {
	Files []FileNode
}

// ListRecent returns the most recently modified files, newest first.
func ListRecent(params ListRecentParams) (ListRecentResult, error) {
	files, err := listAllFiles(params.Ctx, params.Registry, params.Index, params.Serials, func(vfs.FileInfo) bool { return true })
	if err != nil {
		return ListRecentResult{}, err
	}
	return ListRecentResult{Files: readableNewestFirst(params.Access, params.Visibility, files, params.Limit)}, nil
}

// readableNewestFirst drops the files the caller cannot read, orders the rest
// by modification time descending, and truncates to limit, in that order so a
// page of recent files stays full (#1907). A limit of zero or less leaves the
// listing whole.
func readableNewestFirst(access accessutil.Access, view visibilityutil.View, files []FileNode, limit int) []FileNode {
	files = slices.DeleteFunc(files, func(f FileNode) bool {
		return !access.Check(f.DeviceSerial, f.DirPath, accessutil.Read).Readable ||
			!view.Servable(f.DeviceSerial, f.DirPath)
	})
	sort.Slice(files, func(i, j int) bool {
		return files[i].ModifiedAt.After(files[j].ModifiedAt)
	})
	if limit > 0 && limit < len(files) {
		return files[:limit]
	}
	return files
}

// ListByTypeParams describes the whole-library listing of one file type.
type ListByTypeParams struct {
	// Ctx bounds the listing.
	Ctx context.Context
	// Registry holds a files namespace per device.
	Registry vfs.Registry
	// Serials scopes the listing to those devices, empty for all of them.
	Serials []string
	// Access drops the files the caller cannot read.
	Access accessutil.Access
	// Visibility drops the caller's own private photos while their private
	// collection is locked (#3499).
	Visibility visibilityutil.View
	// FileType is the type every returned file matches.
	FileType storageutil.FileType
	// MirrorSerial is the default-storage drive live sync copies the internal
	// drive onto, empty when no external drive holds the role. A file there
	// at the same path as one on the internal drive is that file's mirror,
	// and is left out so each document is listed once (#3338).
	MirrorSerial string
	// Index answers the listing from file_index when one has been built; nil
	// walks the VFS.
	Index *indexutil.FileIndex
}

// ListByTypeResult is every file of the requested type, newest first.
type ListByTypeResult struct {
	Files []FileNode
}

// ListByType returns every file whose type matches, sorted newest-first.
func ListByType(params ListByTypeParams) (ListByTypeResult, error) {
	files, err := listAllFiles(params.Ctx, params.Registry, params.Index, params.Serials, func(fi vfs.FileInfo) bool {
		return storageutil.DetermineFileTypeFromPath(fi.Path) == params.FileType
	})
	if err != nil {
		return ListByTypeResult{}, err
	}
	files = readableNewestFirst(params.Access, params.Visibility, files, 0)
	return ListByTypeResult{Files: withoutMirrorCopies(files, params.MirrorSerial)}, nil
}

// withoutMirrorCopies drops the files on mirrorSerial's drive that sit at the
// same path as a file on the internal drive. It runs after the access filter,
// so a caller who can read only the mirror copy still sees it.
func withoutMirrorCopies(files []FileNode, mirrorSerial string) []FileNode {
	if mirrorSerial == "" {
		return files
	}
	internal := make(map[string]bool)
	for _, f := range files {
		if f.DeviceSerial == "" {
			internal[f.DirPath] = true
		}
	}
	return slices.DeleteFunc(files, func(f FileNode) bool {
		return f.DeviceSerial == mirrorSerial && internal[f.DirPath]
	})
}

// listAllFiles lists every file on the devices Serials selects and returns
// the ones keep accepts, unsorted and unfiltered by access. Folders are left
// out. With an index the files come from memory and each device's root is
// stated once for its name and path; without one every device is walked.
func listAllFiles(ctx context.Context, registry vfs.Registry, index *indexutil.FileIndex, serials []string, keep func(vfs.FileInfo) bool) ([]FileNode, error) {
	if _, err := FilesVFS(registry, ""); err != nil {
		return nil, err
	}
	// make() rather than var, so an empty listing encodes as [] and not null.
	files := make([]FileNode, 0)
	if index != nil {
		var selected map[string]bool
		if len(serials) > 0 {
			selected = make(map[string]bool, len(serials))
			for _, serial := range serials {
				selected[serial] = true
			}
		}
		index.SearchEach("", selected, func(f indexutil.IndexedFile) bool {
			if storageutil.IsBackupPath(f.RelPath) {
				return true
			}
			fi := vfs.FileInfo{Name: f.Name, Path: f.RelPath, Size: f.Size, ModTime: f.ModTime, DeviceSerial: f.DeviceSerial}
			if keep(fi) {
				files = append(files, vfsFileNode(fi))
			}
			return true
		})
		devices := map[string]vfs.FileInfo{}
		for i, f := range files {
			device, ok := devices[f.DeviceSerial]
			if !ok {
				if fsys, err := FilesVFS(registry, f.DeviceSerial); err == nil {
					device, _ = fsys.Stat(ctx, "")
				}
				devices[f.DeviceSerial] = device
			}
			files[i].DeviceName, files[i].DevicePath = device.DeviceName, device.DevicePath
		}
		return files, nil
	}
	infos, err := vfs.ListDevices(vfs.ListDevicesParams{
		Ctx: ctx, Registry: registry,
		Filter: &vfs.ListFilter{Recursive: true, SerialFilter: serials},
	})
	if err != nil {
		return nil, err
	}
	for _, fi := range infos {
		if !fi.IsDir && !storageutil.IsBackupPath(fi.Path) && keep(fi) {
			files = append(files, vfsFileNode(fi))
		}
	}
	return files, nil
}

// SearchFilesParams describes a filename search across the library.
type SearchFilesParams struct {
	// Ctx bounds the listing and the stats.
	Ctx context.Context
	// Index answers the search outright when one has been built.
	Index *indexutil.FileIndex
	// Registry stats each index hit on its device's namespace, and serves the
	// listing the search falls back to when there is no index.
	Registry vfs.Registry
	// Query is the substring a file name must contain. An empty one, which
	// would match every file on the appliance, finds nothing.
	Query string
	// Serials scopes the search to those devices, empty for all of them.
	Serials []string
	// Access drops the matches the caller cannot read.
	Access accessutil.Access
	// Visibility drops the caller's own private photos while their private
	// collection is locked (#3499).
	Visibility visibilityutil.View
}

// SearchFilesResult is the set of matching files.
type SearchFilesResult struct {
	Files []FileNode
}

// MaxSearchResults caps a name search, so a query matching most of the
// appliance costs a bounded amount of work and response (#2758).
const MaxSearchResults = 500

// statFile reads a match's size and modification time; a variable so a test can prove stat never
// runs on an unreadable match.
var statFile = func(ctx context.Context, fsys vfs.VFS, p string) (vfs.FileInfo, error) {
	return fsys.Stat(ctx, p)
}

// SearchFiles finds up to MaxSearchResults files whose name contains the
// query, keeping only the ones the caller can read (#1907): from the index
// when one has been built, from a VFS listing otherwise. The
// index stays appliance-wide; a match is checked against the caller's access before
// anything about it is read from disk, and the search stops at the cap
// (#2758).
func SearchFiles(params SearchFilesParams) (SearchFilesResult, error) {
	params.Query = strings.TrimSpace(params.Query)
	if params.Query == "" {
		return SearchFilesResult{Files: []FileNode{}}, nil
	}
	if params.Index == nil {
		return searchFilesVFS(params)
	}

	serialSet := make(map[string]bool, len(params.Serials))
	for _, s := range params.Serials {
		serialSet[s] = true
	}

	// The grants alone decide the first cut, in memory and under the
	// index's lock, so a match the caller cannot read costs no disk access.
	var matches []indexutil.IndexedFile
	params.Index.SearchEach(params.Query, serialSet, func(f indexutil.IndexedFile) bool {
		if storageutil.IsBackupPath(f.RelPath) ||
			params.Access.Level(f.DeviceSerial, f.RelPath) < accessutil.Read ||
			!params.Visibility.Servable(f.DeviceSerial, f.RelPath) {
			return true
		}
		matches = append(matches, f)
		return len(matches) < MaxSearchResults
	})
	allFiles := make([]FileNode, 0, len(matches))
	for _, f := range matches {
		// The full check also refuses a path that symlinks out of what the
		// grants cover; it runs before the stat, never after.
		if !readable(params.Access, f.DeviceSerial, f.RelPath) {
			continue
		}
		// The index holds no size or modification time, which would go stale on
		// every write, so stat at search time, on the namespace of the device
		// the hit is on. A file deleted since it was indexed, or on a device
		// since detached, is skipped.
		fsys, err := FilesVFS(params.Registry, f.DeviceSerial)
		if err != nil {
			continue
		}
		info, err := statFile(params.Ctx, fsys, f.RelPath)
		if err != nil {
			continue
		}
		// DirPath must be the full relative path (e.g. "docs/notes.txt"), not
		// just the parent dir. The Flutter FileNode.apiPath getter uses
		// DirPath as the full API path, consistent with how the directory
		// listing populates it (filepath.Join(rootDir, file.Name())).
		allFiles = append(allFiles, FileNode{
			Name:         f.Name,
			Size:         info.Size,
			DirPath:      f.RelPath,
			FullPath:     f.RelPath,
			IsDir:        false,
			DeviceName:   info.DeviceName,
			DevicePath:   info.DevicePath,
			DeviceSerial: f.DeviceSerial,
			FileType:     string(storageutil.DetermineFileTypeFromPath(f.RelPath)),
			ModifiedAt:   info.ModTime,
		})
	}
	return SearchFilesResult{Files: allFiles}, nil
}

// searchFilesVFS uses VFS.List(Recursive: true) as the fallback when no file index is available.
func searchFilesVFS(params SearchFilesParams) (SearchFilesResult, error) {
	if _, err := FilesVFS(params.Registry, ""); err != nil {
		return SearchFilesResult{}, err
	}
	all, err := vfs.ListDevices(vfs.ListDevicesParams{
		Ctx: params.Ctx, Registry: params.Registry,
		Filter: &vfs.ListFilter{Recursive: true, SerialFilter: params.Serials},
	})
	if err != nil {
		return SearchFilesResult{}, err
	}
	result := make([]FileNode, 0, len(all))
	for _, fi := range all {
		if fi.IsDir || storageutil.IsBackupPath(fi.Path) {
			continue
		}
		if !strings.Contains(strings.ToLower(fi.Name), strings.ToLower(params.Query)) ||
			!readable(params.Access, fi.DeviceSerial, fi.Path) ||
			!params.Visibility.Servable(fi.DeviceSerial, fi.Path) {
			continue
		}
		result = append(result, vfsFileNode(fi))
		if len(result) == MaxSearchResults {
			break
		}
	}
	return SearchFilesResult{Files: result}, nil
}

// MoveFileParams moves or renames a file.
type MoveFileParams struct {
	// Ctx bounds the move.
	Ctx context.Context
	// Registry holds the namespaces of the devices moved between.
	Registry vfs.Registry
	// EventBus is told where the file went.
	EventBus *eventbus.Bus
	// Database holds the favorites, album items, rotations, key photos and photo folders that follow the file. Nil
	// skips that half.
	Database *db.DatabaseSqlc
	// OldFilePath and NewFilePath are the paths moved between.
	OldFilePath string
	NewFilePath string
	// OldDeviceSerial and NewDeviceSerial name the devices, empty for the
	// internal one. Two different serials make this a cross-device move.
	OldDeviceSerial string
	NewDeviceSerial string
	// BeforeOverwrite, when set, is called with NewFilePath just before the
	// move replaces a file there, while the old content is still there to
	// snapshot.
	BeforeOverwrite BeforeOverwriteFunc
}

// MoveFileResult reports a completed move.

// MoveFile moves a file and announces where it went.
func MoveFile(params MoveFileParams) error {
	for _, p := range []string{params.OldFilePath, params.NewFilePath} {
		if climbsOut(p) {
			return invalidPath(p)
		}
	}
	if err := movePath(params); err != nil {
		return err
	}

	// The file has already moved, so a failure here is logged rather than
	// reported as a failed move; the request's cancellation must not stop it.
	if params.Database != nil {
		if err := movePhotoRows(context.WithoutCancel(params.Ctx), params.Database.Queries,
			params.OldDeviceSerial, params.OldFilePath, params.NewDeviceSerial, params.NewFilePath); err != nil {
			log.Printf("quark: move cleanup: carry favorites, album items and rotations from %q to %q: %v",
				params.OldFilePath, params.NewFilePath, err)
		}
		// Each account's place, marks, collections and reading days follow a book (#4847, #4868, #4894, #4917).
		if err := reading.MovePath(context.WithoutCancel(params.Ctx), params.Database.Queries,
			params.OldDeviceSerial, params.OldFilePath, params.NewDeviceSerial, params.NewFilePath); err != nil {
			log.Printf("quark: move cleanup: carry reading state, reading days, book marks and collections from %q to %q: %v",
				params.OldFilePath, params.NewFilePath, err)
		}
		// Each account's photo folders follow a folder moved or renamed
		// (#4172).
		if _, err := photos.MoveFolderRules(photos.MoveFolderRulesParams{
			Ctx:       context.WithoutCancel(params.Ctx),
			Queries:   params.Database.Queries,
			OldSerial: params.OldDeviceSerial,
			OldPath:   params.OldFilePath,
			NewSerial: params.NewDeviceSerial,
			NewPath:   params.NewFilePath,
		}); err != nil {
			log.Printf("quark: move cleanup: carry photo folders from %q to %q: %v",
				params.OldFilePath, params.NewFilePath, err)
		}
	}
	if params.OldDeviceSerial != params.NewDeviceSerial && params.Registry != nil {
		if _, err := music.RewritePlaylistsOnMove(music.RewritePlaylistsOnMoveParams{
			Ctx:       context.WithoutCancel(params.Ctx),
			Registry:  params.Registry,
			OldSerial: params.OldDeviceSerial,
			NewSerial: params.NewDeviceSerial,
			OldPath:   params.OldFilePath,
			NewPath:   params.NewFilePath,
		}); err != nil {
			log.Printf("quark: move cleanup: rewrite music playlists from %q to %q: %v",
				params.OldFilePath, params.NewFilePath, err)
		}
	}

	// The serial lets each event stream subscriber check both paths against
	// the device they are on (#1906), and lets the file and content indexes
	// update that device rather than the internal one.
	params.EventBus.Publish(eventbus.Event{
		Kind:         eventbus.EventMove,
		Path:         params.OldFilePath,
		NewPath:      params.NewFilePath,
		DeviceSerial: params.NewDeviceSerial,
	})

	// Access rows follow the file, announced after the move they belong to
	// (#1905). Logged, not returned, for the same reason as the photo rows.
	if _, err := accessutil.MoveRows(accessutil.MoveRowsParams{
		Ctx:       context.WithoutCancel(params.Ctx),
		Database:  params.Database,
		EventBus:  params.EventBus,
		OldSerial: params.OldDeviceSerial,
		OldPath:   params.OldFilePath,
		NewSerial: params.NewDeviceSerial,
		NewPath:   params.NewFilePath,
	}); err != nil {
		log.Printf("quark: move cleanup: carry access rows from %q to %q: %v",
			params.OldFilePath, params.NewFilePath, err)
	}
	return nil
}

// CreateFolderParams creates one folder under an existing directory.
type CreateFolderParams struct {
	// Ctx bounds the create.
	Ctx context.Context
	// Registry holds the namespace of the device Serial names.
	Registry vfs.Registry
	// EventBus is told about the new folder.
	EventBus *eventbus.Bus
	// FolderDir is the directory the folder is created in.
	FolderDir string
	// FolderName is the new folder's name.
	FolderName string
	// Serial identifies the device, empty for the internal one.
	Serial string
}

// CreateFolderResult reports a created folder.
type CreateFolderResult struct {
	// Path is the folder, files-relative.
	Path string
	// Created is false when the folder was already there, which creating it
	// again does not treat as an error.
	Created bool
}

// CreateFolder creates a folder and announces it.
func CreateFolder(params CreateFolderParams) (CreateFolderResult, error) {
	folderPath := path.Join(params.FolderDir, params.FolderName)
	fsys, err := FilesVFS(params.Registry, params.Serial)
	if err != nil {
		return CreateFolderResult{}, err
	}
	existed, err := exists(params.Ctx, fsys, folderPath)
	if err != nil {
		return CreateFolderResult{}, err
	}
	if err := fsys.MkdirAll(params.Ctx, folderPath); err != nil {
		return CreateFolderResult{}, err
	}

	params.EventBus.Publish(eventbus.Event{
		Kind:         eventbus.EventNewFolder,
		Path:         folderPath,
		DeviceSerial: params.Serial,
	})
	return CreateFolderResult{Path: folderPath, Created: !existed}, nil
}

// movePath moves the file or folder itself: a rename within one device's
// namespace, or a copy and a delete between two.
func movePath(params MoveFileParams) error {
	src, err := FilesVFS(params.Registry, params.OldDeviceSerial)
	if err != nil {
		return err
	}
	sameDevice := params.OldDeviceSerial == params.NewDeviceSerial
	dst := src
	if !sameDevice {
		if dst, err = FilesVFS(params.Registry, params.NewDeviceSerial); err != nil {
			return err
		}
	}
	if params.BeforeOverwrite != nil {
		if info, err := dst.Stat(params.Ctx, params.NewFilePath); err == nil && !info.IsDir {
			defer params.BeforeOverwrite(params.NewFilePath)()
		}
	}
	if sameDevice {
		return src.Move(params.Ctx, params.OldFilePath, params.NewFilePath)
	}
	return moveBetween(params.Ctx, src, params.OldFilePath, dst, params.NewFilePath)
}

// moveBetween moves srcPath in src to dstPath in dst, two devices a rename
// cannot cross. Every file goes over through [vfs.CopyBetween], which lands it
// under its name only once it is whole, and the source goes only after
// everything has been copied: a move that fails partway leaves the source as
// it was and no half-written file under the destination.
//
// A file replaces a file already at dstPath, as a rename does. A folder is
// refused with [vfs.ErrConflict] when dstPath is taken, where a rename onto a
// folder with anything in it fails too.
func moveBetween(ctx context.Context, src vfs.VFS, srcPath string, dst vfs.VFS, dstPath string) error {
	info, err := src.Stat(ctx, srcPath)
	if err != nil {
		return err
	}
	if info.IsDir {
		taken, err := exists(ctx, dst, dstPath)
		if err != nil {
			return err
		}
		if taken {
			return fmt.Errorf("%w: %s already exists", vfs.ErrConflict, dstPath)
		}
	}
	if parent := path.Dir(cleanRelPath(dstPath)); parent != "." {
		if err := dst.MkdirAll(ctx, parent); err != nil {
			return err
		}
	}
	if !info.IsDir {
		if err := vfs.CopyBetween(ctx, src, srcPath, dst, dstPath, vfs.CopyOptions{}); err != nil {
			return err
		}
		return src.Delete(ctx, srcPath, vfs.DeleteOptions{})
	}

	entries, err := src.List(ctx, srcPath, &vfs.ListFilter{Recursive: true})
	if err != nil {
		return err
	}
	if err := dst.MkdirAll(ctx, dstPath); err != nil {
		return err
	}
	// Internal markers are intentionally absent from recursive listings. Carry
	// this one explicitly when its whole owned media subtree crosses devices.
	if photos.IsDocumentMedia(ctx, src, path.Join(srcPath, ".marker-check")) {
		if err := photos.MarkDocumentMedia(ctx, dst, dstPath); err != nil {
			return err
		}
	}
	base := cleanRelPath(srcPath)
	for _, entry := range entries {
		rel := strings.TrimPrefix(strings.TrimPrefix(entry.Path, base), "/")
		if internalPath(rel) {
			continue
		}
		target := path.Join(dstPath, rel)
		if entry.IsDir {
			err = dst.MkdirAll(ctx, target)
		} else {
			err = vfs.CopyBetween(ctx, src, entry.Path, dst, target, vfs.CopyOptions{IfNoneMatch: "*"})
		}
		if err != nil {
			return fmt.Errorf("move %s: %w", entry.Path, err)
		}
	}
	return src.Delete(ctx, srcPath, vfs.DeleteOptions{Recursive: true})
}

// internalPath reports an entry beneath one of the namespace's hidden
// bookkeeping directories. Disk-backed listings already omit these; this
// keeps cross-device moves equivalent on every VFS implementation.
func internalPath(rel string) bool {
	for _, part := range strings.Split(rel, "/") {
		if storageutil.IsInternalName(part) {
			return true
		}
	}
	return false
}

// exists reports whether something occupies p in fsys.
func exists(ctx context.Context, fsys vfs.VFS, p string) (bool, error) {
	_, err := fsys.Stat(ctx, p)
	if errors.Is(err, vfs.ErrNotFound) {
		return false, nil
	}
	return err == nil, err
}

// MaxDeleteFiles is the most paths one DeleteFiles call takes. Each path is
// access-checked and trashed in turn, so an unbounded batch is an unbounded
// amount of work for one request (#2574).
const MaxDeleteFiles = 1000

// DeleteFilesParams moves a batch of files to the device's trash.
type DeleteFilesParams struct {
	Background *sync.WaitGroup
	Registry   vfs.Registry
	EventBus   *eventbus.Bus
	Database   *db.DatabaseSqlc
	RootDir    string
	FilePaths  []string
	Serial     string
	TrashedBy  int64
}

// DeleteFilesResult reports a completed delete.

// ValidateDeleteFiles refuses a batch DeleteFiles could never carry out.
func ValidateDeleteFiles(params DeleteFilesParams) error {
	if len(params.FilePaths) > MaxDeleteFiles {
		return &InvalidRequestError{Err: fmt.Errorf(
			"too many file paths: %d, at most %d per request", len(params.FilePaths), MaxDeleteFiles)}
	}
	for _, p := range params.FilePaths {
		rel := filepath.Join(".", params.RootDir, p)
		if rel == "." || climbsOut(rel) || storageutil.IsTrashPath(rel) {
			return invalidPath(p)
		}
	}
	return nil
}

// DeleteFiles moves files to the trash and starts the cleanup their absence implies.
func DeleteFiles(params DeleteFilesParams) error {
	if err := ValidateDeleteFiles(params); err != nil {
		return err
	}
	trashed, err := trash.Trash(trash.TrashParams{
		Device: trash.Device{
			Registry: params.Registry,
			Serial:   params.Serial,
		},
		RootDir:   params.RootDir,
		Paths:     params.FilePaths,
		TrashedBy: params.TrashedBy,
	})
	err = trash.FinishDelete(trash.FinishDeleteParams{
		Background: params.Background,
		Database:   params.Database,
		EventBus:   params.EventBus,
		Serial:     params.Serial,
		RootDir:    params.RootDir,
		FilePaths:  params.FilePaths,
		Trashed:    trashed,
		TrashErr:   err,
	})
	if trash.IsDeviceNotFound(err) {
		return notFound(err)
	}
	return err
}

// ErrModifiedTimeUnsupported reports a device whose namespace cannot hold a
// file's modification time. The handler answers it with 501.
var ErrModifiedTimeUnsupported = errors.New("this device can't keep a file's modification time")

// maxModifiedTimeAhead is how far past now a modification time may be: a
// day, enough for a phone clock running ahead or in another time zone.
const maxModifiedTimeAhead = 24 * time.Hour

// SetModifiedTimeParams dates one file (#3973).
type SetModifiedTimeParams struct {
	// Ctx bounds the change.
	Ctx context.Context
	// Registry holds the namespace of the device Serial names.
	Registry vfs.Registry
	// EventBus is told the file changed. Nil skips the notification.
	EventBus *eventbus.Bus
	// Serial identifies the device, empty for the internal one.
	Serial string
	// FilePath is the file, files-relative. A folder, a trashed item, or an
	// internal path is refused.
	FilePath string
	// ModifiedAt is the new modification time: no earlier than 1970 and no
	// later than a day from now.
	ModifiedAt time.Time
}

// SetModifiedTimeResult reports a dated file.

// Info is the file as it stands after the change.

// SetModifiedTime sets a file's modification time and announces the change,
// so the file index and every open client pick up the new date. Access is the
// caller's to check.
func SetModifiedTime(params SetModifiedTimeParams) (vfs.FileInfo,

	error) {
	if climbsOut(params.FilePath) {
		return vfs.FileInfo{},

			invalidPath(params.FilePath)
	}
	rel := dbRelPath(params.FilePath)
	if rel == "" || internalPath(rel) {
		return vfs.FileInfo{},

			invalidPath(params.FilePath)
	}
	if params.ModifiedAt.Before(time.Unix(0, 0)) || params.ModifiedAt.After(time.Now().Add(maxModifiedTimeAhead)) {
		return vfs.FileInfo{},

			&InvalidRequestError{
				Err: fmt.Errorf("modification time %s is before 1970 or more than a day ahead", params.ModifiedAt.Format(time.RFC3339)),
			}
	}
	fsys, err := FilesVFS(params.Registry, params.Serial)
	if err != nil {
		return vfs.FileInfo{},

			err
	}
	setter, ok := fsys.(vfs.TimeSetter)
	if !ok {
		return vfs.FileInfo{},

			ErrModifiedTimeUnsupported
	}
	info, err := fsys.Stat(params.Ctx, rel)
	if errors.Is(err, vfs.ErrNotFound) {
		return vfs.FileInfo{},

			notFound(err)
	}
	if err != nil {
		return vfs.FileInfo{},

			err
	}
	if info.IsDir {
		return vfs.FileInfo{},

			&InvalidRequestError{Err: fmt.Errorf("%q is a folder", rel)}
	}
	if err := setter.SetModTime(params.Ctx, rel, params.ModifiedAt); err != nil {
		if errors.Is(err, vfs.ErrNotFound) {
			return vfs.FileInfo{},

				notFound(err)
		}
		return vfs.FileInfo{},

			err
	}
	info.ModTime = params.ModifiedAt

	// An upload event is what every file change publishes: the index reads
	// the file and the clients refresh the folder it is in.
	if params.EventBus != nil {
		params.EventBus.Publish(eventbus.Event{
			Kind:         eventbus.EventUpload,
			Path:         rel,
			DeviceSerial: params.Serial,
		})
	}
	return info, nil
}
