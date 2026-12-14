package storageutil

import (
	"path/filepath"
	"strings"
)

// BackupsDir is the folder at the root of a backup drive that holds Quark's
// backup runs and repositories.
const BackupsDir = "backups"

// IsBackupPath reports whether relPath (relative to a device's FilesDir) is
// the top-level backups folder or something inside it.
func IsBackupPath(relPath string) bool {
	clean := strings.TrimPrefix(filepath.ToSlash(filepath.Clean(relPath)), "/")
	return clean == BackupsDir || strings.HasPrefix(clean, BackupsDir+"/")
}
