package memutil

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
)

const gib = 1 << 30

func ram(total uint64) func() (uint64, error) {
	return func() (uint64, error) { return total, nil }
}

type recordedLimit struct {
	called bool
	limit  int64
}

func (r *recordedLimit) set(limit int64) int64 {
	r.called, r.limit = true, limit
	return 0
}

func TestApplyGoLimit_DerivesFromRAM(t *testing.T) {
	var rec recordedLimit
	result, err := ApplyGoLimit(ApplyGoLimitParams{
		TotalRAM:       ram(2 * gib),
		Getenv:         func(string) string { return "" },
		SetMemoryLimit: rec.set,
	})
	if err != nil {
		t.Fatalf("ApplyGoLimit: %v", err)
	}
	want := int64(2 * gib * GoLimitPercent / 100)
	if !rec.called || rec.limit != want {
		t.Errorf("SetMemoryLimit called=%v with %d; want %d", rec.called, rec.limit, want)
	}
	if result.FromEnv || result.Limit != want || result.TotalRAM != 2*gib {
		t.Errorf("result = %+v; want a %d-byte limit derived from 2 GiB", result, want)
	}
}

// TestApplyGoLimit_EnvWins verifies a GOMEMLIMIT the operator set, which the
// runtime has already applied, is left alone.
func TestApplyGoLimit_EnvWins(t *testing.T) {
	var rec recordedLimit
	result, err := ApplyGoLimit(ApplyGoLimitParams{
		TotalRAM: func() (uint64, error) { t.Error("read RAM although GOMEMLIMIT is set"); return 0, nil },
		Getenv: func(k string) string {
			if k == "GOMEMLIMIT" {
				return "1GiB"
			}
			return ""
		},
		SetMemoryLimit: rec.set,
	})
	if err != nil {
		t.Fatalf("ApplyGoLimit: %v", err)
	}
	if rec.called && rec.limit >= 0 {
		t.Errorf("SetMemoryLimit(%d) called; want GOMEMLIMIT left in force", rec.limit)
	}
	if !result.FromEnv {
		t.Errorf("result = %+v; want FromEnv", result)
	}
}

func TestApplyGoLimit_UnknownRAMLeavesTheRuntimeAlone(t *testing.T) {
	var rec recordedLimit
	_, err := ApplyGoLimit(ApplyGoLimitParams{
		TotalRAM:       func() (uint64, error) { return 0, errors.New("no meminfo") },
		Getenv:         func(string) string { return "" },
		SetMemoryLimit: rec.set,
	})
	if err == nil {
		t.Error("ApplyGoLimit = nil error; want the RAM read's")
	}
	if rec.called {
		t.Errorf("SetMemoryLimit(%d) called with RAM unknown", rec.limit)
	}
}

func TestCapToCgroup(t *testing.T) {
	for name, tc := range map[string]struct {
		content string
		want    uint64
	}{
		"a smaller limit":     {"1468006400\n", 1468006400},
		"a limit above RAM":   {"17179869184\n", 8 * gib},
		"no limit":            {"max\n", 8 * gib},
		"nothing we can read": {"\n", 8 * gib},
	} {
		t.Run(name, func(t *testing.T) {
			path := filepath.Join(t.TempDir(), "memory.max")
			if err := os.WriteFile(path, []byte(tc.content), 0o600); err != nil {
				t.Fatal(err)
			}
			if got := capToCgroup(8*gib, path); got != tc.want {
				t.Errorf("capToCgroup = %d; want %d", got, tc.want)
			}
		})
	}
	t.Run("no file", func(t *testing.T) {
		if got := capToCgroup(8*gib, filepath.Join(t.TempDir(), "memory.max")); got != 8*gib {
			t.Errorf("capToCgroup = %d; want the RAM", got)
		}
	})
}
