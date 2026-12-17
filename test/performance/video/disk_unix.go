//go:build unix

package videoperf

import (
	"fmt"
	"os"
	"syscall"
)

// AllocatedBytes reports the physical disk space allocated to path in bytes
// (st_blocks * 512 on Unix filesystems). For sparse files this is far smaller
// than the logical file size reported by os.Stat.
func AllocatedBytes(path string) (int64, error) {
	info, err := os.Stat(path)
	if err != nil {
		return 0, err
	}
	st, ok := info.Sys().(*syscall.Stat_t)
	if !ok {
		return 0, fmt.Errorf("unexpected stat sys type %T for %s", info.Sys(), path)
	}
	return st.Blocks * 512, nil
}
