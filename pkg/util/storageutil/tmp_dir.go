package storageutil

import (
	"crypto/rand"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// tmpDirName is the scratch directory under the data dir. Upload session
// staging, device-path upload temps and transcode staging all live under
// <dataDir>/tmp/<instanceID>/, so each process owns its own subtree (#2968).
const tmpDirName = "tmp"

// InstanceIDEnvVar names the environment variable an operator can set to give
// an instance a stable identifier for its per-process tmp subtree.
const InstanceIDEnvVar = "QUARK_INSTANCE_ID"

// DefaultStaleTmpTTL is how long a sibling instance's tmp subtree (or a legacy
// top-level entry from before instance-scoped tmp) must sit untouched before a
// peer reaps it. 24 hours is conservative enough that no live upload or
// transcode is mistaken for a crashed process's leftovers (#2968).
const DefaultStaleTmpTTL = 24 * time.Hour

var (
	processInstanceOnce sync.Once
	processInstanceID   string
)

// InstanceID returns the identifier that scopes this process's temporary
// directories under <dataDir>/tmp/<instanceID>/. It honors [InstanceIDEnvVar]
// when set to a safe single path component, and otherwise falls back to a
// random per-process identifier generated once for the process lifetime.
func InstanceID() string {
	if raw := strings.TrimSpace(os.Getenv(InstanceIDEnvVar)); isValidInstanceID(raw) {
		return raw
	}
	processInstanceOnce.Do(func() {
		processInstanceID = "inst-" + strings.ToLower(rand.Text())
	})
	return processInstanceID
}

// isValidInstanceID reports whether id is safe to use as a single directory
// name under <dataDir>/tmp/.
func isValidInstanceID(id string) bool {
	if id == "" || id == "." || id == ".." || len(id) > 128 {
		return false
	}
	for _, r := range id {
		isAlphaNum := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9')
		if !isAlphaNum && r != '-' && r != '_' && r != '.' {
			return false
		}
	}
	return true
}

// InstanceTmpDir returns this instance's scratch directory under dataDir:
// <dataDir>/tmp/<instanceID>.
func InstanceTmpDir(dataDir string) string {
	return filepath.Join(filepath.Clean(dataDir), tmpDirName, InstanceID())
}

// TmpRoot is this instance's tmp directory on the device whose files directory
// is filesDir: <dataDir>/tmp/<instanceID>, beside files/ the way [TrashRoot]
// is. Scratch staged there shares the files' filesystem, so it moves into place
// by rename, sits outside the files tree where no listing, index or scan sees
// it, and stays isolated from sibling instances on a shared mount (#2968).
func TmpRoot(filesDir string) string {
	return InstanceTmpDir(filepath.Dir(filepath.Clean(filesDir)))
}

// ClearTmpDirParams names the data dir whose tmp directory is cleaned.
type ClearTmpDirParams struct {
	// DataDir is the data dir itself, not its tmp directory. It must be an
	// absolute path other than the filesystem root.
	DataDir string
	// InstanceID identifies the calling instance whose own tmp/<InstanceID>
	// directory is removed unconditionally (unless KeepSelf is true). Empty
	// defaults to [InstanceID].
	InstanceID string
	// KeepSelf leaves this instance's own tmp/<InstanceID> intact and only
	// reaps stale sibling/legacy entries, for periodic background cleanup while
	// the instance is running.
	KeepSelf bool
	// StaleTTL is the minimum age every file under a sibling instance's tmp
	// directory (or a legacy top-level entry) must have before it is reaped.
	// Zero defaults to [DefaultStaleTmpTTL] (24h). A negative value disables
	// reaping sibling and legacy entries (only clears this instance's own dir).
	StaleTTL time.Duration
	// Now overrides the current clock for tests. Zero uses time.Now().
	Now time.Time
}

// ClearTmpDirResult reports what the cleanup reclaimed.
type ClearTmpDirResult struct {
	// Removed counts the top-level entries removed from tmp.
	Removed int
	// Bytes is the size of the regular files among them.
	Bytes int64
}

// ClearTmpDir cleans <DataDir>/tmp without disturbing live sibling instances
// (#2968). It removes this instance's own tmp/<instanceID> subtree
// unconditionally (unless params.KeepSelf is set), and reaps any sibling
// tmp/<other> directory or legacy top-level entry only when nothing inside it
// has been modified within params.StaleTTL (default 24h). A missing tmp dir is
// not an error; one that is a symlink is refused, since the wipe would follow
// it somewhere that is not Quark's.
//
// An entry that cannot be removed is skipped and reported in the error; the
// rest are still removed and counted.
func ClearTmpDir(params ClearTmpDirParams) (ClearTmpDirResult, error) {
	dataDir := filepath.Clean(params.DataDir)
	if params.DataDir == "" || !filepath.IsAbs(dataDir) || dataDir == filepath.Dir(dataDir) {
		return ClearTmpDirResult{}, fmt.Errorf("refusing to clear the tmp dir of data dir %q", params.DataDir)
	}
	instanceID := params.InstanceID
	if instanceID == "" {
		instanceID = InstanceID()
	}
	if !isValidInstanceID(instanceID) {
		return ClearTmpDirResult{}, fmt.Errorf("refusing to clear tmp for invalid instance id %q", instanceID)
	}
	now := params.Now
	if now.IsZero() {
		now = time.Now()
	}
	staleTTL := params.StaleTTL
	if staleTTL == 0 {
		staleTTL = DefaultStaleTmpTTL
	}

	tmpDir := filepath.Join(dataDir, tmpDirName)
	info, err := os.Lstat(tmpDir)
	if errors.Is(err, fs.ErrNotExist) {
		return ClearTmpDirResult{}, nil
	}
	if err != nil {
		return ClearTmpDirResult{}, err
	}
	if !info.IsDir() {
		return ClearTmpDirResult{}, fmt.Errorf("refusing to clear %s: not a directory", tmpDir)
	}
	entries, err := os.ReadDir(tmpDir)
	if err != nil {
		return ClearTmpDirResult{}, err
	}

	var result ClearTmpDirResult
	var errs []error
	for _, entry := range entries {
		// ReadDir names carry no separator, so every path here is a direct
		// child of tmpDir.
		name := entry.Name()
		entryPath := filepath.Join(tmpDir, name)
		isSelf := name == instanceID
		if isSelf {
			if params.KeepSelf {
				continue
			}
		} else {
			if staleTTL < 0 {
				continue
			}
			newest, ok := newestModTime(entryPath)
			if !ok || now.Sub(newest) < staleTTL {
				continue
			}
		}
		size := regularFileBytes(entryPath)
		if err := os.RemoveAll(entryPath); err != nil {
			errs = append(errs, err)
			continue
		}
		result.Removed++
		result.Bytes += size
	}
	return result, errors.Join(errs...)
}

// newestModTime returns the most recent modification time at or beneath root
// without following symlinks. It reports false if root cannot be inspected, so
// callers conservatively treat unreadable entries as active rather than stale.
func newestModTime(root string) (time.Time, bool) {
	rootInfo, err := os.Lstat(root)
	if err != nil {
		return time.Time{}, false
	}
	newest := rootInfo.ModTime()
	if !rootInfo.IsDir() {
		return newest, true
	}
	var walkErr error
	_ = filepath.WalkDir(root, func(_ string, d fs.DirEntry, err error) error {
		if err != nil {
			walkErr = err
			return fs.SkipAll
		}
		info, infoErr := d.Info()
		if infoErr != nil {
			walkErr = infoErr
			return fs.SkipAll
		}
		if info.ModTime().After(newest) {
			newest = info.ModTime()
		}
		return nil
	})
	if walkErr != nil {
		return time.Time{}, false
	}
	return newest, true
}

// regularFileBytes sums the regular files at or under root without following
// symlinks. Best effort: it only feeds a log line.
func regularFileBytes(root string) int64 {
	var total int64
	_ = filepath.WalkDir(root, func(_ string, d fs.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		if d.Type().IsRegular() {
			if info, infoErr := d.Info(); infoErr == nil {
				total += info.Size()
			}
		}
		return nil
	})
	return total
}
