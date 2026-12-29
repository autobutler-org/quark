// Package memutil sizes Quark's Go runtime memory limit from the board's RAM (#2761), or
// from the container's memory limit when that is smaller (#5904).
// `quark serve` sets the soft limit before allocating so the heap collects near its live
// set instead of growing to twice it.
package memutil

import "fmt"

// GoLimitPercent of RAM is the Go runtime's soft memory limit. The rest
// is for child processes (dcraw and exiftool for camera RAW), the page
// cache and the OS.
const GoLimitPercent = 60

// ApplyGoLimitParams configures ApplyGoLimit. Every field is optional; nil
// means the real system.
type ApplyGoLimitParams struct {
	// TotalRAM reports the RAM Quark may use, in bytes. Nil means the smaller of
	// the board's and the container's limit.
	TotalRAM func() (uint64, error)
	// Getenv reads the environment. Nil means os.Getenv.
	Getenv func(string) string
	// SetMemoryLimit sets the runtime's limit. Nil means
	// debug.SetMemoryLimit.
	SetMemoryLimit func(int64) int64
}

// ApplyGoLimitResult reports the limit in force.
type ApplyGoLimitResult struct {
	// FromEnv is true when GOMEMLIMIT was set, so the runtime's own parse of
	// it stands and nothing was changed.
	FromEnv bool
	// Limit is the limit set, in bytes; zero when FromEnv.
	Limit int64
	// TotalRAM is the RAM the limit was derived from.
	TotalRAM uint64
}

// ApplyGoLimit sets the Go runtime's soft memory limit to GoLimitPercent of
// the RAM Quark may use, unless GOMEMLIMIT is set, which wins. On an error nothing is changed and
// the runtime keeps its default of no limit.
func ApplyGoLimit(params ApplyGoLimitParams) (ApplyGoLimitResult, error) {
	p := params.withDefaults()
	if p.Getenv("GOMEMLIMIT") != "" {
		return ApplyGoLimitResult{FromEnv: true}, nil
	}
	total, err := p.TotalRAM()
	if err != nil {
		return ApplyGoLimitResult{}, fmt.Errorf("read total RAM: %w", err)
	}
	limit := int64(total * GoLimitPercent / 100)
	p.SetMemoryLimit(limit)
	return ApplyGoLimitResult{Limit: limit, TotalRAM: total}, nil
}
