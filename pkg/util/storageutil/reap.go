package storageutil

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// DefaultStaleWriteTempTTL is how old an orphaned .vfs-write-* temp file (or
// .vfs-write-* staging directory, or .quark-probe-* file) must be before
// [ReapStaleWriteTemps] removes it. 24 hours is long enough that no live
// upload, extraction, or conversion is mistaken for a crash leftover (#2968).
const DefaultStaleWriteTempTTL = 24 * time.Hour

// ReapStaleWriteTempsParams configures [ReapStaleWriteTemps].
type ReapStaleWriteTempsParams struct {
	// Root is the directory tree to walk (typically a device's files directory).
	// It must be an absolute path other than the filesystem root. If Root is a
	// symlink (as in shared-mount setups), it is resolved once before walking.
	Root string
	// MaxAge is the minimum age a matching temp entry must have before it is
	// removed. Zero defaults to [DefaultStaleWriteTempTTL] (24h).
	MaxAge time.Duration
	// Now overrides the current clock for tests. Zero uses time.Now().
	Now time.Time
}

// ReapStaleWriteTempsResult reports what [ReapStaleWriteTemps] reclaimed.
type ReapStaleWriteTempsResult struct {
	// Removed counts the orphaned temp files and staging directories removed.
	Removed int
	// Bytes is the size of the regular files among them.
	Bytes int64
}

// ReapStaleWriteTemps walks params.Root and removes any orphaned
// [WriteTempPrefix] (`.vfs-write-*`) file or directory and any orphaned
// [ProbeTempPrefix] (`.quark-probe-*`) file that has been untouched for at
// least params.MaxAge (default 24h). A missing root is not an error. Symlinks
// inside Root are never followed.
func ReapStaleWriteTemps(ctx context.Context, params ReapStaleWriteTempsParams) (ReapStaleWriteTempsResult, error) {
	root := filepath.Clean(params.Root)
	if params.Root == "" || !filepath.IsAbs(root) || root == filepath.Dir(root) {
		return ReapStaleWriteTempsResult{}, fmt.Errorf("refusing to reap write temps under %q", params.Root)
	}
	if _, err := os.Stat(root); errors.Is(err, fs.ErrNotExist) {
		return ReapStaleWriteTempsResult{}, nil
	} else if err != nil {
		return ReapStaleWriteTempsResult{}, err
	}
	walkRoot, err := filepath.EvalSymlinks(root)
	if err != nil {
		return ReapStaleWriteTempsResult{}, err
	}
	maxAge := params.MaxAge
	if maxAge <= 0 {
		maxAge = DefaultStaleWriteTempTTL
	}
	now := params.Now
	if now.IsZero() {
		now = time.Now()
	}

	var result ReapStaleWriteTempsResult
	var errs []error
	walkErr := filepath.WalkDir(walkRoot, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			if d != nil && d.IsDir() {
				return fs.SkipDir
			}
			return nil
		}
		if ctx != nil && ctx.Err() != nil {
			return ctx.Err()
		}
		if p == walkRoot {
			return nil
		}
		name := d.Name()
		isWriteTemp := strings.HasPrefix(name, WriteTempPrefix)
		isProbeTemp := !d.IsDir() && strings.HasPrefix(name, ProbeTempPrefix)
		if !isWriteTemp && !isProbeTemp {
			return nil
		}

		if d.IsDir() {
			newest, ok := newestModTime(p)
			if !ok || now.Sub(newest) < maxAge {
				return fs.SkipDir
			}
			size := regularFileBytes(p)
			if err := os.RemoveAll(p); err != nil {
				errs = append(errs, err)
			} else {
				result.Removed++
				result.Bytes += size
			}
			return fs.SkipDir
		}

		info, infoErr := d.Info()
		if infoErr != nil || now.Sub(info.ModTime()) < maxAge {
			return nil
		}
		size := info.Size()
		if err := os.Remove(p); err != nil && !errors.Is(err, fs.ErrNotExist) {
			errs = append(errs, err)
			return nil
		}
		result.Removed++
		result.Bytes += size
		return nil
	})
	if walkErr != nil {
		errs = append(errs, walkErr)
	}
	return result, errors.Join(errs...)
}
