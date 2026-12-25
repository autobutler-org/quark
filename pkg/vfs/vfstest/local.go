package vfstest

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/internal/hostfs"
)

// errListBudgetSpent unwinds a recursive List once MaxResults is reached.
var errListBudgetSpent = errors.New("vfs: list result budget spent")

// abs converts a VFS-relative path to an absolute host path, guarding against
// path traversal attacks. Returns vfs.ErrPermissionDenied if the result would
// escape the root.
func (v *LocalVFS) abs(path string) (string, error) {
	clean := filepath.Clean(filepath.Join(v.root, filepath.FromSlash(path)))
	if clean != v.root && !strings.HasPrefix(clean, v.root+string(os.PathSeparator)) {
		return "", vfs.ErrPermissionDenied
	}
	return clean, nil
}

func hashFile(absPath string) (string, error) {
	f, err := os.Open(absPath)
	if err != nil {
		return "", err
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

func (v *LocalVFS) infoFromStat(relPath string, absPath string, fi os.FileInfo) (vfs.FileInfo, error) {
	info := vfs.FileInfo{
		Name:      fi.Name(),
		Path:      relPath,
		Size:      fi.Size(),
		IsDir:     fi.IsDir(),
		MimeType:  vfs.MimeTypeForName(fi.Name()),
		ModTime:   fi.ModTime(),
		Namespace: v.namespaceID,
	}
	if !fi.IsDir() {
		hash, err := hashFile(absPath)
		if err != nil {
			return vfs.FileInfo{}, err
		}
		info.ContentHash = hash
	}
	return info, nil
}

func (v *LocalVFS) List(ctx context.Context, path string, filter *vfs.ListFilter) ([]vfs.FileInfo, error) {
	absPath, err := v.abs(path)
	if err != nil {
		return nil, err
	}

	var results []vfs.FileInfo
	var collect func(dir string, relDir string) error

	collect = func(dir string, relDir string) error {
		entries, err := os.ReadDir(dir)
		if err != nil {
			if os.IsNotExist(err) {
				return vfs.ErrNotFound
			}
			return err
		}
		for _, entry := range entries {
			if ctx.Err() != nil {
				return ctx.Err()
			}
			if storageutil.IsInternalName(entry.Name()) {
				continue
			}

			absEntry := filepath.Join(dir, entry.Name())
			var relEntry string
			if relDir == "" {
				relEntry = entry.Name()
			} else {
				relEntry = relDir + "/" + entry.Name()
			}

			if filter != nil && filter.AfterPath != "" && relEntry <= filter.AfterPath {
				if entry.IsDir() && filter.Recursive {
					if err := collect(absEntry, relEntry); err != nil {
						return err
					}
				}
				continue
			}

			fi, err := entry.Info()
			if err != nil {
				return err
			}

			info, err := v.infoFromStat(relEntry, absEntry, fi)
			if err != nil {
				return err
			}

			if filter != nil && filter.MimePrefix != "" && !info.IsDir {
				if !strings.HasPrefix(info.MimeType, filter.MimePrefix) {
					if entry.IsDir() && filter.Recursive {
						if err := collect(absEntry, relEntry); err != nil {
							return err
						}
					}
					continue
				}
			}

			results = append(results, info)

			if filter != nil && filter.MaxResults > 0 && len(results) >= filter.MaxResults {
				return errListBudgetSpent
			}

			if entry.IsDir() && filter != nil && filter.Recursive {
				if err := collect(absEntry, relEntry); err != nil {
					return err
				}
			}
		}
		return nil
	}

	if err := collect(absPath, hostfs.CleanPath(path)); err != nil && !errors.Is(err, errListBudgetSpent) {
		return nil, err
	}

	return results, nil
}

// Stat returns file metadata for the given path.
func (v *LocalVFS) Stat(ctx context.Context, path string) (vfs.FileInfo, error) {
	absPath, err := v.abs(path)
	if err != nil {
		return vfs.FileInfo{}, err
	}
	fi, err := os.Stat(absPath)
	if err != nil {
		return vfs.FileInfo{}, hostfs.MapErr(err)
	}
	return v.infoFromStat(hostfs.CleanPath(path), absPath, fi)
}

func (v *LocalVFS) Open(ctx context.Context, path string) (vfs.File, error) {
	absPath, err := v.abs(path)
	if err != nil {
		return nil, err
	}
	return hostfs.Open(absPath)
}

// Write uses an atomic write (temp file + rename) to avoid partial writes.
func (v *LocalVFS) Write(ctx context.Context, path string, r io.Reader, opts vfs.WriteOptions) error {
	absPath, err := v.abs(path)
	if err != nil {
		return err
	}
	return hostfs.Write(absPath, r, opts.IfNoneMatch, opts.IfMatch)
}

// MoveFileIn places the host file at srcAbs at path, renaming it rather than
// copying it when it can.
func (v *LocalVFS) MoveFileIn(ctx context.Context, srcAbs string, path string, opts vfs.WriteOptions) error {
	absPath, err := v.abs(path)
	if err != nil {
		return err
	}
	return hostfs.MoveFileIn(srcAbs, absPath, opts.IfNoneMatch, opts.IfMatch, func(r io.Reader) error {
		return v.Write(ctx, path, r, opts)
	})
}

// SetModTime sets the modification time of the file at path.
func (v *LocalVFS) SetModTime(_ context.Context, path string, modTime time.Time) error {
	absPath, err := v.abs(path)
	if err != nil {
		return err
	}
	return hostfs.SetModTime(absPath, modTime)
}

// StagingDir returns tmp/<name> beside the root.
func (v *LocalVFS) StagingDir(_ context.Context, name string) (string, error) {
	return hostfs.StagingDir(v.root, name)
}

// Delete removes the file or directory at the given path. The root is
// vfs.ErrPermissionDenied.
func (v *LocalVFS) Delete(ctx context.Context, path string, opts vfs.DeleteOptions) error {
	if hostfs.CleanPath(path) == "" {
		return vfs.ErrPermissionDenied
	}
	absPath, err := v.abs(path)
	if err != nil {
		return err
	}
	return hostfs.Delete(absPath, opts.Recursive)
}

func (v *LocalVFS) MkdirAll(ctx context.Context, path string) error {
	absPath, err := v.abs(path)
	if err != nil {
		return err
	}
	return os.MkdirAll(absPath, 0o755)
}

// Move renames src to dst within the VFS root.
func (v *LocalVFS) Move(_ context.Context, src, dst string) error {
	srcAbs, err := v.abs(src)
	if err != nil {
		return err
	}
	dstAbs, err := v.abs(dst)
	if err != nil {
		return err
	}
	srcAbs = filepath.Clean(srcAbs)
	dstAbs = filepath.Clean(dstAbs)
	if err := os.MkdirAll(filepath.Dir(dstAbs), 0o755); err != nil {
		return err
	}
	defer hostfs.LockPaths(srcAbs, dstAbs)()
	return os.Rename(srcAbs, dstAbs)
}

// Link makes dst a hard link to the file at src under the root.
func (v *LocalVFS) Link(_ context.Context, src, dst string) error {
	srcAbs, err := v.abs(src)
	if err != nil {
		return err
	}
	dstAbs, err := v.abs(dst)
	if err != nil {
		return err
	}
	return hostfs.Link(filepath.Clean(srcAbs), filepath.Clean(dstAbs))
}

// FreeSpace is the bytes a write under the root can use.
func (v *LocalVFS) FreeSpace(ctx context.Context) (uint64, error) {
	return hostfs.FreeSpace(ctx, v.root)
}

// Append durably appends data to path under the root.
func (v *LocalVFS) Append(_ context.Context, path string, data []byte) error {
	absPath, err := v.abs(path)
	if err != nil {
		return err
	}
	return hostfs.Append(absPath, data)
}

// Copy copies the file at src to dst through Write.
func (v *LocalVFS) Copy(ctx context.Context, src, dst string, opts vfs.CopyOptions) error {
	return vfs.CopyBetween(ctx, v, src, v, dst, opts)
}

// HostPath returns the host path of path under the root.
func (v *LocalVFS) HostPath(_ context.Context, path string) (string, error) {
	return v.abs(path)
}

// Watch is not supported by LocalVFS and always returns vfs.ErrWatchNotSupported.
func (v *LocalVFS) Watch(ctx context.Context, path string) (<-chan vfs.WatchEvent, error) {
	return nil, vfs.ErrWatchNotSupported
}
