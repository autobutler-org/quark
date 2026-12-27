package storageutil

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
)

// DataDirEnvVar names the environment variable that moves the data directory
// away from the default for the operating system user (#5626).
const DataDirEnvVar = "QUARK_DATA_DIR"

// StateDirEnvVar names the environment variable that keeps what belongs to
// one host out of a data directory several instances share (#5627).
const StateDirEnvVar = "QUARK_STATE_DIR"

// CacheDirName is the directory under [GetStateDir] holding every derived
// cache, each in a directory of its own.
const CacheDirName = "cache"

// GetStateDir returns the directory for what belongs to this host alone and
// can be made again: the self-signed certificate and the derived caches. It is
// [StateDirEnvVar] when that is set, and the data directory otherwise.
func GetStateDir() string {
	if dir := configuredDir(StateDirEnvVar); dir != "" {
		return dir
	}
	return GetDataDir()
}

// ValidateStateDir reports what is wrong with [StateDirEnvVar]. Unset is fine.
func ValidateStateDir() error {
	if raw := os.Getenv(StateDirEnvVar); raw != "" && configuredDir(StateDirEnvVar) == "" {
		return fmt.Errorf("%s=%q must be an absolute path to a directory of its own", StateDirEnvVar, raw)
	}
	return nil
}

// configuredDir returns the absolute path in the environment variable name,
// and "" when it is unset or not one Quark can use. [ValidateDataDir] and
// [ValidateStateDir] tell the operator about the second case.
func configuredDir(name string) string {
	dir := filepath.Clean(os.Getenv(name))
	if !filepath.IsAbs(dir) || dir == filepath.Dir(dir) {
		return ""
	}
	return dir
}

// ValidateDataDir reports what is wrong with [DataDirEnvVar], so a server
// refuses to start on it rather than quietly using the default. Quark clears
// old entries from <data dir>/tmp and moves deleted files to
// <data dir>/trash, so a directory already holding something else is refused.
// Unset is fine.
func ValidateDataDir() error {
	raw := os.Getenv(DataDirEnvVar)
	if raw == "" {
		return nil
	}
	dir := configuredDir(DataDirEnvVar)
	if dir == "" {
		return fmt.Errorf("%s=%q must be an absolute path to a directory of its own", DataDirEnvVar, raw)
	}
	entries, err := os.ReadDir(dir)
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err != nil {
		return fmt.Errorf("%s: %w", DataDirEnvVar, err)
	}
	foreign := ""
	for _, entry := range entries {
		switch entry.Name() {
		case "files":
			return nil
		case "lost+found":
			// The root of a freshly made filesystem.
		default:
			foreign = entry.Name()
		}
	}
	if foreign != "" {
		return fmt.Errorf("%s=%q holds other things (%q) and no Quark files directory. Choose an empty directory",
			DataDirEnvVar, dir, foreign)
	}
	return nil
}
