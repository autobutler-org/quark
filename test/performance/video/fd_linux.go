//go:build linux

package videoperf

import "os"

// OpenFDCount returns the current process's open file descriptor count from
// /proc/self/fd on Linux.
func OpenFDCount() (int, string, error) {
	entries, err := os.ReadDir("/proc/self/fd")
	if err != nil {
		return 0, "/proc/self/fd", err
	}
	return len(entries), "/proc/self/fd", nil
}
