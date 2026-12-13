package storageutil

import "syscall"

// FreeBytes is the space an unprivileged writer has left on the filesystem
// holding dir, so a large download can be refused before it starts (#4278).
func FreeBytes(dir string) (uint64, error) {
	var stat syscall.Statfs_t
	if err := syscall.Statfs(dir, &stat); err != nil {
		return 0, err
	}
	// Bsize is int64 on Linux and uint32 on macOS, hence the conversion.
	return uint64(stat.Bavail) * uint64(stat.Bsize), nil
}
