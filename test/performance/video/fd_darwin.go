//go:build darwin

package videoperf

import "os"

// OpenFDCount returns the current process's open file descriptor count from
// /dev/fd on macOS (Darwin has no /proc/self/fd).
func OpenFDCount() (int, string, error) {
	entries, err := os.ReadDir("/dev/fd")
	if err != nil {
		return 0, "/dev/fd", err
	}
	return len(entries), "/dev/fd", nil
}
