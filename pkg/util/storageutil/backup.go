package storageutil

import (
	"path/filepath"
	"strings"
)

// BackupsDir is the folder at the root of a backup drive that holds Quark's
// backup runs and repositories.
const BackupsDir = "backups"

// ComputerBackupDir is the folder in an account's home that folder backup
// copies a computer's files to, on whichever drive it was pointed at.
const ComputerBackupDir = "Computer backup"

// IsBackupPath reports whether relPath (relative to a device's FilesDir) is
// the top-level backups folder or something inside it.
func IsBackupPath(relPath string) bool {
	clean := strings.TrimPrefix(filepath.ToSlash(filepath.Clean(relPath)), "/")
	return clean == BackupsDir || strings.HasPrefix(clean, BackupsDir+"/")
}

// IsComputerBackupPath reports whether relPath (relative to a device's
// FilesDir) is a home's [ComputerBackupDir], users/<name>/Computer backup, or
// something inside it. Files there show in Files and search but not in Books
// or Music (#5586). A folder of that name anywhere else is an ordinary one.
func IsComputerBackupPath(relPath string) bool {
	parts := strings.Split(strings.TrimPrefix(filepath.ToSlash(filepath.Clean(relPath)), "/"), "/")
	return len(parts) >= 3 && parts[0] == "users" && parts[2] == ComputerBackupDir
}
