// Package hostfs holds the host-filesystem primitives shared by
// vfs.StorageServiceVFS and vfstest.LocalVFS.
package hostfs

import (
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/shirou/gopsutil/v4/disk"
)

var (
	// ErrNotFound reports a path that does not exist.
	ErrNotFound error = statusError{code: http.StatusNotFound, msg: "vfs: not found"}
	// ErrNotEmpty reports a non-recursive delete of a non-empty directory.
	ErrNotEmpty = errors.New("vfs: directory not empty")
	// ErrPermissionDenied reports an operation the namespace refuses.
	ErrPermissionDenied = errors.New("vfs: permission denied")
	// ErrConflict reports a write refused by IfNoneMatch "*".
	ErrConflict error = statusError{code: http.StatusConflict, msg: "vfs: conflict"}
	// ErrPreconditionFailed reports a write refused by its ifMatch.
	ErrPreconditionFailed error = statusError{code: http.StatusPreconditionFailed, msg: "vfs: precondition failed"}
	// ErrIsDirectory reports a file operation on a directory.
	ErrIsDirectory = errors.New("vfs: is a directory")
)

// CleanPath normalizes a namespace path: relative, slash-separated, with no
// leading or trailing slash, and "" for the root.
func CleanPath(p string) string {
	cleaned := filepath.ToSlash(filepath.Clean("/" + p))
	return strings.TrimPrefix(cleaned, "/")
}

// MapErr maps an error from the host filesystem onto the VFS contract:
// missing paths become ErrNotFound and permission failures wrap
// ErrPermissionDenied. Anything else passes through.
func MapErr(err error) error {
	switch {
	case err == nil:
		return nil
	case errors.Is(err, fs.ErrNotExist), errors.Is(err, syscall.ENOTDIR):
		return ErrNotFound
	case errors.Is(err, fs.ErrPermission):
		return fmt.Errorf("%w: %w", ErrPermissionDenied, err)
	}
	return err
}

// Open opens the host file at absPath. A directory is ErrIsDirectory.
func Open(absPath string) (*os.File, error) {
	f, err := os.Open(absPath)
	if err != nil {
		return nil, MapErr(err)
	}
	fi, err := f.Stat()
	if err != nil {
		_ = f.Close()
		return nil, MapErr(err)
	}
	if fi.IsDir() {
		_ = f.Close()
		return nil, ErrIsDirectory
	}
	return f, nil
}

// Write streams r to the host file at absPath atomically. With ifNoneMatch "*"
// an existing target is refused with ErrConflict before reading r and again
// atomically on commit. Otherwise an ifMatch, a SHA-256 in hex, refuses a
// target that does not hold that content with ErrPreconditionFailed, at the
// same two points.
func Write(absPath string, r io.Reader, ifNoneMatch, ifMatch string) error {
	if ifNoneMatch != "*" {
		if err := checkMatch(absPath, ifMatch); err != nil {
			return err
		}
		return MapErr(storageutil.WriteFileAtomicCommit(absPath, r, func(rename func() error) error {
			return replace(absPath, ifMatch, rename)
		}))
	}
	if _, err := os.Lstat(absPath); err == nil {
		return ErrConflict
	}
	err := storageutil.WriteFileAtomicExclusive(absPath, r)
	if errors.Is(err, fs.ErrExist) {
		return ErrConflict
	}
	return MapErr(err)
}

// MoveFileIn places the host file at srcAbs at dstAbs, renaming or hard-linking
// when possible and falling back to write across filesystems. ifNoneMatch and
// ifMatch are Write's.
func MoveFileIn(srcAbs, dstAbs, ifNoneMatch, ifMatch string, write func(io.Reader) error) error {
	if ifNoneMatch != "*" {
		if err := checkMatch(dstAbs, ifMatch); err != nil {
			return err
		}
	}
	if err := os.MkdirAll(filepath.Dir(dstAbs), 0o755); err != nil {
		return err
	}
	if err := os.Chmod(srcAbs, 0o644); err != nil {
		return err
	}
	if err := storageutil.SyncFile(srcAbs); err != nil {
		return err
	}
	if ifNoneMatch == "*" {
		err := os.Link(srcAbs, dstAbs)
		if err == nil {
			_ = os.Remove(srcAbs)
			return storageutil.SyncDir(filepath.Dir(dstAbs))
		}
		if errors.Is(err, fs.ErrExist) {
			return ErrConflict
		}
	} else {
		err := replace(dstAbs, ifMatch, func() error { return os.Rename(srcAbs, dstAbs) })
		if err == nil {
			return storageutil.SyncDir(filepath.Dir(dstAbs))
		}
		if errors.Is(err, ErrPreconditionFailed) {
			return err
		}
	}

	src, err := os.Open(srcAbs)
	if err != nil {
		return err
	}
	defer func() { _ = src.Close() }()
	if err := write(src); err != nil {
		return err
	}
	_ = os.Remove(srcAbs)
	return nil
}

// SetModTime sets the modification time of absPath, leaving access time intact.
func SetModTime(absPath string, modTime time.Time) error {
	return MapErr(os.Chtimes(absPath, time.Time{}, modTime))
}

// StagingDir returns tmp/<name> beside filesDir, creating it if missing.
func StagingDir(filesDir, name string) (string, error) {
	if name == "" || name == "." || name == ".." || strings.ContainsAny(name, `/\`) {
		return "", ErrPermissionDenied
	}
	dir := filepath.Join(storageutil.TmpRoot(filesDir), name)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return "", MapErr(err)
	}
	return dir, nil
}

// Delete removes the host file or directory at absPath. A non-empty directory
// is ErrNotEmpty unless recursive is true.
func Delete(absPath string, recursive bool) error {
	fi, err := os.Lstat(absPath)
	if err != nil {
		return MapErr(err)
	}
	if fi.IsDir() && recursive {
		return MapErr(os.RemoveAll(absPath))
	}
	release := LockPaths(absPath)
	err = os.Remove(absPath)
	release()
	if errors.Is(err, syscall.ENOTEMPTY) || errors.Is(err, syscall.EEXIST) {
		return ErrNotEmpty
	}
	return MapErr(err)
}

// Link creates a hard link at dstAbs pointing to the regular file at srcAbs.
func Link(srcAbs, dstAbs string) error {
	fi, err := os.Lstat(srcAbs)
	if err != nil {
		return MapErr(err)
	}
	if !fi.Mode().IsRegular() {
		return fmt.Errorf("%w: %s is not a regular file", ErrPermissionDenied, fi.Name())
	}
	return MapErr(os.Link(srcAbs, dstAbs))
}

// FreeSpace returns available bytes for writes under dir.
func FreeSpace(ctx context.Context, dir string) (uint64, error) {
	usage, err := disk.UsageWithContext(ctx, dir)
	if err != nil {
		return 0, MapErr(err)
	}
	return usage.Free, nil
}

// Append durably appends data to absPath, creating parent directories and the
// file if needed.
func Append(absPath string, data []byte) error {
	if err := os.MkdirAll(filepath.Dir(absPath), 0o755); err != nil {
		return MapErr(err)
	}
	f, err := os.OpenFile(absPath, os.O_WRONLY|os.O_CREATE|os.O_APPEND, 0o644)
	if err != nil {
		return MapErr(err)
	}
	if _, err := f.Write(data); err != nil {
		_ = f.Close()
		return MapErr(err)
	}
	if err := f.Sync(); err != nil {
		_ = f.Close()
		return MapErr(err)
	}
	return MapErr(f.Close())
}
