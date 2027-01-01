package vfs

import (
	"context"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs/internal/hostfs"
)

// serialSet builds a set from a slice for O(1) lookup.
func serialSet(serials []string) map[string]bool {
	set := make(map[string]bool, len(serials))
	for _, s := range serials {
		set[s] = true
	}
	return set
}

// List returns the contents of the given directory path on this namespace's
// device. The internal namespace covers every managed device without a serial,
// deduplicating folders between them; [ListDevices] is the listing across
// every device.
//
// filter.Recursive walks the whole subtree. It used to be silently ignored:
// the implementation always delegated to a
// single-level os.ReadDir, so every caller asking for a recursive listing —
// the Docs page, Recent files, filename search, folder download — only ever
// saw files sitting at the storage root (#1605).
func (v *StorageServiceVFS) List(ctx context.Context, path string, filter *ListFilter) ([]FileInfo, error) {
	devices, err := v.svc.GetManagedRoots()
	if err != nil {
		return nil, err
	}

	// Build serial filter set once (empty map = no filter).
	var allowedSerials map[string]bool
	if filter != nil && len(filter.SerialFilter) > 0 {
		allowedSerials = serialSet(filter.SerialFilter)
	}

	recursive := filter != nil && filter.Recursive
	skipFolderSizes := filter != nil && filter.SkipFolderSizes
	maxResults := 0
	if filter != nil {
		maxResults = filter.MaxResults
	}

	// Deduplicate directories (keep first occurrence, show all files). Keyed by
	// the path relative to the listing root rather than the base name, so two
	// distinct subfolders that happen to share a name survive a recursive walk.
	seenDirs := make(map[string]bool)
	out := make([]FileInfo, 0)

	full := func() bool { return maxResults > 0 && len(out) >= maxResults }

	// add applies dedup and the per-entry filters. Filtering happens here, as
	// each entry is produced, so MaxResults can stop a recursive walk instead of
	// materializing the whole library and truncating afterwards.
	add := func(f walkedFile) {
		if f.Info.IsDir() {
			if seenDirs[f.RelPath] {
				return
			}
			seenDirs[f.RelPath] = true
		}
		fi := deviceFileInfoToVFS(f.Info, v.namespaceID, path, f.RelPath)
		if !matchesFilter(fi, filter) {
			return
		}
		out = append(out, fi)
	}

	sawListing := false

	for _, device := range devices {
		if full() {
			break
		}
		serial := rootSerial(device)
		if serial != v.serial || (allowedSerials != nil && !allowedSerials[serial]) {
			continue
		}
		fullDir, err := storageutil.SafeJoin(device.FilesDir, path)
		if err != nil {
			continue
		}

		err = v.listDevice(ctx, fullDir, device, serial, recursive, skipFolderSizes, add, full)
		if err != nil {
			if ctx != nil && ctx.Err() != nil {
				return nil, ctx.Err()
			}
			if storageutil.IsDeviceIO(err) {
				return nil, err
			}
			continue
		}
		sawListing = true
	}

	// A path no device produced — the device is gone, or never had it — is
	// not found; only the namespace root lists empty.
	if path != "" && !sawListing {
		return nil, ErrNotFound
	}

	return out, nil
}

// listDevice feeds one device's entries under fullDir to add, walking the whole
// subtree when recursive is set and stopping as soon as full reports the result
// budget is spent. skipFolderSizes leaves a single level's folders unsized.
func (v *StorageServiceVFS) listDevice(
	ctx context.Context,
	fullDir string,
	device storageutil.ManagedDevice,
	serial string,
	recursive bool,
	skipFolderSizes bool,
	add func(walkedFile),
	full func() bool,
) error {
	if !recursive {
		files, err := hostListDir(fullDir, device.Name, device.DataDir, serial, skipFolderSizes)
		if err != nil {
			return err
		}
		for _, f := range files {
			if full() {
				break
			}
			// At a single level the relative path is just the entry name.
			add(walkedFile{Info: f, RelPath: f.Name()})
		}
		return nil
	}

	return hostWalkDir(ctx, fullDir, device.Name, device.DataDir, serial,
		func(f walkedFile) error {
			add(f)
			if full() {
				return fs.SkipAll
			}
			return nil
		},
	)
}

// matchesFilter applies the per-entry filters. AfterPath and MimePrefix were
// both declared on ListFilter and honored by other implementations while this
// one dropped them, the same way it dropped Recursive (#1605).
func matchesFilter(fi FileInfo, filter *ListFilter) bool {
	if filter == nil {
		return true
	}
	if filter.AfterPath != "" && fi.Path <= filter.AfterPath {
		return false
	}
	// Directories have no meaningful MIME type, so a MIME filter never applies
	// to them — matching LocalVFS, which lets directories through.
	if filter.MimePrefix != "" && !fi.IsDir && !strings.HasPrefix(fi.MimeType, filter.MimePrefix) {
		return false
	}
	return true
}

// deviceFilesDir resolves the base directory and managed device metadata for
// this namespace in a single device lookup, preferring the managed device's
// files directory over the default. Only the internal namespace has a default:
// a device namespace whose device is gone is [ErrNotFound].
func (v *StorageServiceVFS) deviceFilesDir() (string, *storageutil.ManagedDevice, error) {
	device, err := v.svc.FindManagedDeviceBySerial(v.serial)
	if err != nil {
		return "", nil, err
	}
	if device != nil && device.FilesDir != "" {
		return device.FilesDir, device, nil
	}
	if v.serial != "" {
		return "", nil, ErrNotFound
	}
	dir, err := storageutil.GetFilesDir()
	return dir, device, err
}

// filesDir resolves the base directory for this namespace.
func (v *StorageServiceVFS) filesDir() (string, error) {
	dir, _, err := v.deviceFilesDir()
	return dir, err
}

// Stat returns metadata for a single path. Only a path that does not exist
// is [ErrNotFound]; a permission failure is [ErrPermissionDenied] (#2640). A
// ".trash/..." path names something in the trash (see [Trasher]).
func (v *StorageServiceVFS) Stat(_ context.Context, path string) (FileInfo, error) {
	filesDir, device, err := v.deviceFilesDir()
	if err != nil {
		return FileInfo{}, err
	}
	absPath, err := resolveIn(filesDir, path, true)
	if err != nil {
		return FileInfo{}, err
	}
	fi, err := os.Stat(absPath)
	if err != nil {
		return FileInfo{}, hostfs.MapErr(err)
	}
	info := FileInfo{
		Name:         fi.Name(),
		Path:         hostfs.CleanPath(path),
		IsDir:        fi.IsDir(),
		Size:         fi.Size(),
		ModTime:      fi.ModTime(),
		MimeType:     MimeTypeForName(fi.Name()),
		Namespace:    v.namespaceID,
		DeviceSerial: v.serial,
	}
	if device != nil {
		info.DeviceName = device.Name
		info.DevicePath = device.DataDir
	}
	return info, nil
}

// Open returns the file at the given path. It resolves the path the way Stat
// and Write do, against the managed device's files directory, which may differ
// from the default one — see #1538, where re-deriving from GetFilesDir() made
// Stat and Open disagree and downloads returned an empty body. A directory is
// [ErrIsDirectory]. A ".trash/..." path opens something in the trash, the way
// Stat finds it.
func (v *StorageServiceVFS) Open(_ context.Context, path string) (File, error) {
	absPath, err := v.resolveRead(path)
	if err != nil {
		return nil, err
	}
	return hostfs.Open(absPath)
}

// Write writes a file into the files directory of the managed device that
// backs this namespace. The internal namespace falls back to the default files
// directory when no device is present; a device namespace does not. Resolving
// the same way Stat and Open do keeps a written file findable by a subsequent
// read (#1538).
//
// The bytes stream into a temp file beside the destination and are renamed
// into place: writing straight to the real name put a growing, half-written
// file in every listing for the length of an upload (#1828). With IfNoneMatch
// "*" a taken name is refused in the same step (#2640), and with IfMatch a
// file whose content is not the one expected (#5388).
func (v *StorageServiceVFS) Write(_ context.Context, path string, r io.Reader, opts WriteOptions) error {
	absPath, err := v.resolve(path)
	if err != nil {
		return err
	}
	return hostfs.Write(absPath, r, opts.IfNoneMatch, opts.IfMatch)
}

// MoveFileIn places the host file at srcAbs at path, renaming it rather than
// copying it when it can. See [FileMover].
func (v *StorageServiceVFS) MoveFileIn(ctx context.Context, srcAbs string, path string, opts WriteOptions) error {
	absPath, err := v.resolve(path)
	if err != nil {
		return err
	}
	return hostfs.MoveFileIn(srcAbs, absPath, opts.IfNoneMatch, opts.IfMatch, func(r io.Reader) error {
		return v.Write(ctx, path, r, opts)
	})
}

// SetModTime sets the modification time of the file at path. A ".trash/..."
// path is [ErrPermissionDenied], as for every change. See [TimeSetter].
func (v *StorageServiceVFS) SetModTime(_ context.Context, path string, modTime time.Time) error {
	absPath, err := v.resolve(path)
	if err != nil {
		return err
	}
	return hostfs.SetModTime(absPath, modTime)
}

// StagingDir returns tmp/<name> beside this namespace's files directory, on
// its device. A device namespace whose device is gone is [ErrNotFound]. See
// [FileMover].
func (v *StorageServiceVFS) StagingDir(_ context.Context, name string) (string, error) {
	filesDir, err := v.filesDir()
	if err != nil {
		return "", err
	}
	return hostfs.StagingDir(filesDir, name)
}

// resolve turns a namespace path into the host path under this namespace's
// files directory, for an operation that changes it. A path escaping it is
// [ErrPermissionDenied], and so is a ".trash/..." path: the trash changes
// only through [Trasher]. A device namespace whose device is gone is
// [ErrNotFound].
func (v *StorageServiceVFS) resolve(path string) (string, error) {
	filesDir, err := v.filesDir()
	if err != nil {
		return "", err
	}
	return resolveIn(filesDir, path, false)
}

// resolveRead is resolve for an operation that only reads: a ".trash/..."
// path resolves into the device's trash, which sits beside its files
// directory (#2173), the way access, search and thumbnail rows address a
// trashed item.
func (v *StorageServiceVFS) resolveRead(path string) (string, error) {
	filesDir, err := v.filesDir()
	if err != nil {
		return "", err
	}
	return resolveIn(filesDir, path, true)
}

// resolveIn resolves path against an already-resolved filesDir.
func resolveIn(filesDir, path string, allowTrash bool) (string, error) {
	if rel := hostfs.CleanPath(path); storageutil.IsTrashPath(rel) {
		if !allowTrash {
			return "", ErrPermissionDenied
		}
		trashPath, err := joinTrashPath(filesDir, rel)
		if err != nil {
			return "", ErrPermissionDenied
		}
		return trashPath, nil
	}
	// filepath.Clean before SafeJoin so static analyzers (CodeQL go/path-injection)
	// can follow the traversal guard rather than seeing tainted data reach the disk.
	safePath, err := storageutil.SafeJoin(filesDir, filepath.Clean(path))
	if err != nil {
		return "", ErrPermissionDenied
	}
	return filepath.Clean(safePath), nil
}

// Delete removes the file or directory at path. A directory with entries is
// [ErrNotEmpty] unless opts.Recursive is set, and the namespace root is
// [ErrPermissionDenied].
func (v *StorageServiceVFS) Delete(_ context.Context, path string, opts DeleteOptions) error {
	if hostfs.CleanPath(path) == "" {
		return ErrPermissionDenied
	}
	absPath, err := v.resolve(path)
	if err != nil {
		return err
	}
	return hostfs.Delete(absPath, opts.Recursive)
}

// MkdirAll creates a directory (and parents) in the vault.
func (v *StorageServiceVFS) MkdirAll(_ context.Context, path string) error {
	filesDir, err := v.filesDir()
	if err != nil {
		return err
	}
	return hostMkdirAll(filesDir, path)
}

// Move renames src to dst on this namespace's device.
func (v *StorageServiceVFS) Move(_ context.Context, src, dst string) error {
	filesDir, err := v.filesDir()
	if err != nil {
		return err
	}
	return hostMove(filesDir, src, dst)
}

// Link makes dst a hard link to the file at src on this namespace's device.
// See [Linker].
func (v *StorageServiceVFS) Link(_ context.Context, src, dst string) error {
	filesDir, err := v.filesDir()
	if err != nil {
		return err
	}
	srcAbs, err := resolveIn(filesDir, src, false)
	if err != nil {
		return err
	}
	dstAbs, err := resolveIn(filesDir, dst, false)
	if err != nil {
		return err
	}
	return hostfs.Link(srcAbs, dstAbs)
}

// FreeSpace is the bytes a write to this namespace's device can use. See
// [SpaceReporter].
func (v *StorageServiceVFS) FreeSpace(ctx context.Context) (uint64, error) {
	filesDir, err := v.filesDir()
	if err != nil {
		return 0, err
	}
	return hostfs.FreeSpace(ctx, filesDir)
}

// Append durably appends data to path on this namespace's device. See
// [Appender].
func (v *StorageServiceVFS) Append(_ context.Context, path string, data []byte) error {
	absPath, err := v.resolve(path)
	if err != nil {
		return err
	}
	return hostfs.Append(absPath, data)
}

// Copy copies the file at src to dst through Write. See [VFS.Copy].
func (v *StorageServiceVFS) Copy(ctx context.Context, src, dst string, opts CopyOptions) error {
	return copyFile(ctx, v, src, v, dst, opts)
}

// HostPath returns the host path of path on this namespace's device, in the
// trash for a ".trash/..." path. A device namespace whose device is gone is
// [ErrNotFound]. See [HostPather].
func (v *StorageServiceVFS) HostPath(_ context.Context, path string) (string, error) {
	return v.resolveRead(path)
}

// Watch is not supported by this implementation.
func (v *StorageServiceVFS) Watch(_ context.Context, _ string) (<-chan WatchEvent, error) {
	return nil, ErrWatchNotSupported
}

// deviceFileInfoToVFS converts a storageutil.DeviceFileInfo to a vfs.FileInfo.
// relPath is the entry's path relative to the listing root — the entry name for
// a single-level listing, "sub/deep.qdoc" for a recursive one. Callers such as
// the folder-download zip builder trim the requested path off Path to get an
// archive-relative name, so it has to carry the full subtree path.
func deviceFileInfoToVFS(f *storageutil.DeviceFileInfo, nsID, dirPath, relPath string) FileInfo {
	mimeType := MimeTypeForName(f.Name())
	return FileInfo{
		Name:      f.Name(),
		Path:      hostfs.CleanPath(filepath.Join(dirPath, relPath)),
		Size:      f.Size(),
		IsDir:     f.IsDir(),
		MimeType:  mimeType,
		ModTime:   f.ModTime(),
		Namespace: nsID,

		DeviceSerial: f.DeviceSerial,
		DeviceName:   f.DeviceName,
		DevicePath:   f.DevicePath,
	}
}
