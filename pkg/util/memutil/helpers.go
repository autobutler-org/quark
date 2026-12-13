package memutil

import (
	"fmt"
	"os"
	"runtime/debug"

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

// totalRAM reads the board's RAM through gopsutil, which builds for every
// target the backend is cross-compiled for, so no build tags are needed.
func totalRAM() (uint64, error) {
	v, err := mem.VirtualMemory()
	if err != nil {
		return 0, err
	}
	if v.Total == 0 {
		return 0, fmt.Errorf("total RAM reads as zero")
	}
	return v.Total, nil
}
