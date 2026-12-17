//go:build !unix

package videoperf

import "os"

// AllocatedBytes falls back to logical size on non-Unix platforms.
func AllocatedBytes(path string) (int64, error) {
	info, err := os.Stat(path)
	if err != nil {
		return 0, err
	}
	return info.Size(), nil
}
