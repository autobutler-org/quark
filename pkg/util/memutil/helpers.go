package memutil

import (
	"fmt"
	"os"
	"runtime/debug"
	"strconv"
	"strings"

	"github.com/shirou/gopsutil/v4/mem"
)

func (params ApplyGoLimitParams) withDefaults() ApplyGoLimitParams {
	if params.TotalRAM == nil {
		params.TotalRAM = totalRAM
	}
	if params.Getenv == nil {
		params.Getenv = os.Getenv
	}
	if params.SetMemoryLimit == nil {
		params.SetMemoryLimit = debug.SetMemoryLimit
	}
	return params
}

// cgroupMemoryMax is where a container finds its own memory limit (cgroup v2).
// On a host this is the root cgroup, which has no such file.
const cgroupMemoryMax = "/sys/fs/cgroup/memory.max"

// totalRAM is the memory Quark may use: the machine's, or the container's
// limit when that is smaller (#5904).
func totalRAM() (uint64, error) {
	total, err := hostRAM()
	if err != nil {
		return 0, err
	}
	return capToCgroup(total, cgroupMemoryMax), nil
}

// hostRAM reads the board's RAM through gopsutil, which builds for every
// target the backend is cross-compiled for, so no build tags are needed.
func hostRAM() (uint64, error) {
	v, err := mem.VirtualMemory()
	if err != nil {
		return 0, err
	}
	if v.Total == 0 {
		return 0, fmt.Errorf("total RAM reads as zero")
	}
	return v.Total, nil
}

// capToCgroup returns the smaller of total and the limit in the memory.max
// file at path. No file, or "max" in it, means no limit.
func capToCgroup(total uint64, path string) uint64 {
	content, err := os.ReadFile(path)
	if err != nil {
		return total
	}
	limit, err := strconv.ParseUint(strings.TrimSpace(string(content)), 10, 64)
	if err != nil || limit == 0 {
		return total
	}
	return min(total, limit)
}
