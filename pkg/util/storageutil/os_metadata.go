package storageutil

import "strings"

// IsOSMetadataName reports whether name is a desktop OS metadata sidecar or
// folder-state file written by Finder or Windows File Explorer (AppleDouble
// "._*", ".DS_Store", "desktop.ini", and "Thumbs.db", case-insensitive for
// Windows names). User dotfiles such as ".env" or ".gitignore" return false.
func IsOSMetadataName(name string) bool {
	if name == ".DS_Store" || strings.HasPrefix(name, "._") {
		return true
	}
	return strings.EqualFold(name, "desktop.ini") || strings.EqualFold(name, "Thumbs.db")
}
