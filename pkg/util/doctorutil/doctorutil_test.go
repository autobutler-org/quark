package doctorutil_test

import (
	"context"
	"encoding/json"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/util/doctorutil"
)

func TestDeriveFeatureStatus(t *testing.T) {
	checks := map[string]doctorutil.Check{
		"ok1":     {ID: "ok1", Status: doctorutil.StatusOK},
		"ok2":     {ID: "ok2", Status: doctorutil.StatusOK},
		"deg":     {ID: "deg", Status: doctorutil.StatusDegraded},
		"missing": {ID: "missing", Status: doctorutil.StatusUnavailable},
	}

	cases := []struct {
		name     string
		checkIDs []string
		want     doctorutil.Status
	}{
		{name: "no checks is ok", checkIDs: nil, want: doctorutil.StatusOK},
		{name: "empty slice is ok", checkIDs: []string{}, want: doctorutil.StatusOK},
		{name: "all ok", checkIDs: []string{"ok1", "ok2"}, want: doctorutil.StatusOK},
		{name: "ok plus degraded", checkIDs: []string{"ok1", "deg"}, want: doctorutil.StatusDegraded},
		{name: "degraded plus ok", checkIDs: []string{"deg", "ok1"}, want: doctorutil.StatusDegraded},
		{name: "ok plus unavailable", checkIDs: []string{"ok1", "missing"}, want: doctorutil.StatusUnavailable},
		{name: "degraded plus unavailable", checkIDs: []string{"deg", "missing"}, want: doctorutil.StatusUnavailable},
		{name: "all three states", checkIDs: []string{"ok1", "deg", "missing"}, want: doctorutil.StatusUnavailable},
		{name: "missing referenced check", checkIDs: []string{"ok1", "does.not.exist"}, want: doctorutil.StatusUnavailable},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := doctorutil.DeriveFeatureStatus(tc.checkIDs, checks); got != tc.want {
				t.Errorf("DeriveFeatureStatus(%v) = %q, want %q", tc.checkIDs, got, tc.want)
			}
		})
	}
}

func TestRun_ParallelAndPerProbeTimeout(t *testing.T) {
	fixedNow := time.Date(2026, 8, 28, 22, 10, 0, 0, time.UTC)
	blockCh := make(chan struct{})
	defer close(blockCh)

	start := time.Now()
	result := doctorutil.Run(doctorutil.RunParams{
		Now:          func() time.Time { return fixedNow },
		ProbeTimeout: 60 * time.Millisecond,
		Features: []doctorutil.FeatureSpec{
			{ID: "native.feature", Name: "Native feature", Checks: nil},
			{ID: "fast.feature", Name: "Fast feature", Checks: []string{"fast.a", "fast.b"}},
			{ID: "hung.feature", Name: "Hung feature", Checks: []string{"hung.probe"}},
			{ID: "missing.feature", Name: "Missing feature", Checks: []string{"missing.bin"}},
		},
		Probes: []doctorutil.ProbeSpec{
			{
				ID:   "fast.a",
				Name: "fast-a",
				Kind: doctorutil.CheckKindBinary,
				Run: func(_ context.Context) doctorutil.Check {
					time.Sleep(25 * time.Millisecond)
					return doctorutil.Check{Status: doctorutil.StatusOK, Detail: "present"}
				},
			},
			{
				ID:   "fast.b",
				Name: "fast-b",
				Kind: doctorutil.CheckKindBinary,
				Run: func(_ context.Context) doctorutil.Check {
					time.Sleep(25 * time.Millisecond)
					return doctorutil.Check{Status: doctorutil.StatusOK, Detail: "present"}
				},
			},
			{
				ID:   "hung.probe",
				Name: "hung-tool",
				Kind: doctorutil.CheckKindProbe,
				Run: func(_ context.Context) doctorutil.Check {
					// Deliberately ignores context cancellation to prove the harness
					// degrades only this check instead of wedging the whole response.
					<-blockCh
					return doctorutil.Check{Status: doctorutil.StatusOK}
				},
			},
			{
				ID:   "missing.bin",
				Name: "missing-tool",
				Kind: doctorutil.CheckKindBinary,
				Run: func(_ context.Context) doctorutil.Check {
					return doctorutil.Check{
						Status: doctorutil.StatusUnavailable,
						Detail: "not found on PATH",
						Fix:    &doctorutil.Fix{Summary: "Install missing-tool", Command: "sudo apt install missing-tool"},
					}
				},
			},
		},
	})
	elapsed := time.Since(start)

	if elapsed > 500*time.Millisecond {
		t.Errorf("Run took %s, expected parallel execution bounded by 60ms timeout", elapsed)
	}

	rep := result.Report
	if !rep.CheckedAt.Equal(fixedNow) {
		t.Errorf("CheckedAt = %v, want %v", rep.CheckedAt, fixedNow)
	}
	if rep.Summary != (doctorutil.Summary{OK: 2, Degraded: 1, Unavailable: 1}) {
		t.Errorf("Summary = %+v, want {OK:2 Degraded:1 Unavailable:1}", rep.Summary)
	}

	byFeature := map[string]doctorutil.Feature{}
	for _, f := range rep.Features {
		byFeature[f.ID] = f
	}
	if byFeature["native.feature"].Status != doctorutil.StatusOK {
		t.Errorf("native.feature status = %q, want ok", byFeature["native.feature"].Status)
	}
	if byFeature["fast.feature"].Status != doctorutil.StatusOK {
		t.Errorf("fast.feature status = %q, want ok", byFeature["fast.feature"].Status)
	}
	if byFeature["hung.feature"].Status != doctorutil.StatusDegraded {
		t.Errorf("hung.feature status = %q, want degraded", byFeature["hung.feature"].Status)
	}
	if byFeature["missing.feature"].Status != doctorutil.StatusUnavailable {
		t.Errorf("missing.feature status = %q, want unavailable", byFeature["missing.feature"].Status)
	}

	// Verify JSON encodes empty check slices as [] rather than null.
	raw, err := json.Marshal(rep)
	if err != nil {
		t.Fatalf("json.Marshal: %v", err)
	}
	if strings.Contains(string(raw), `"checks":null`) {
		t.Errorf("JSON encoded nil checks slice: %s", raw)
	}
}

func TestDefaultFeaturesAndProbesConsistency(t *testing.T) {
	features := doctorutil.DefaultFeatures()
	probes := doctorutil.DefaultProbes(doctorutil.RunParams{GOOS: "linux"})

	probeIDs := make(map[string]bool, len(probes))
	for _, p := range probes {
		if probeIDs[p.ID] {
			t.Errorf("duplicate probe ID %q", p.ID)
		}
		probeIDs[p.ID] = true
	}

	forbiddenDependencyPrefixes := []string{"ffmpeg.", "ffprobe.", "dcraw.", "exiftool.", "restic.", "udisks2.", "tailscaled."}
	featureIDs := make(map[string]bool, len(features))
	for _, f := range features {
		if featureIDs[f.ID] {
			t.Errorf("duplicate feature ID %q", f.ID)
		}
		featureIDs[f.ID] = true
		for _, prefix := range forbiddenDependencyPrefixes {
			if strings.HasPrefix(f.ID, prefix) {
				t.Errorf("feature ID %q names a dependency rather than a capability", f.ID)
			}
		}
		for _, cid := range f.Checks {
			if !probeIDs[cid] {
				t.Errorf("feature %q references unknown check ID %q", f.ID, cid)
			}
		}
	}

	// Both video rows remain separate capability entries even with zero checks.
	if !featureIDs["video.thumbnails"] || !featureIDs["video.trim"] {
		t.Errorf("expected both video.thumbnails and video.trim in DefaultFeatures")
	}
}

func TestCache_CachesAndRefreshes(t *testing.T) {
	var runs atomic.Int32
	baseTime := time.Date(2026, 8, 28, 22, 0, 0, 0, time.UTC)

	cache := doctorutil.NewCache(doctorutil.NewCacheParams{
		RunParams: func() doctorutil.RunParams {
			n := runs.Add(1)
			return doctorutil.RunParams{
				Now: func() time.Time { return baseTime.Add(time.Duration(n) * time.Minute) },
				Features: []doctorutil.FeatureSpec{
					{ID: "f1", Name: "Feature 1", Checks: []string{"c1"}},
				},
				Probes: []doctorutil.ProbeSpec{
					{
						ID:   "c1",
						Name: "Check 1",
						Kind: doctorutil.CheckKindBinary,
						Run: func(_ context.Context) doctorutil.Check {
							return doctorutil.Check{Status: doctorutil.StatusOK, Detail: "ok"}
						},
					},
				},
			}
		},
	})

	first := cache.Get(context.Background(), false)
	if runs.Load() != 1 {
		t.Fatalf("after first Get, runs = %d, want 1", runs.Load())
	}
	// Mutating caller's copy must not corrupt cached report.
	first.Features[0].Name = "mutated"

	second := cache.Get(context.Background(), false)
	if runs.Load() != 1 {
		t.Fatalf("cached Get re-probed: runs = %d, want 1", runs.Load())
	}
	if second.Features[0].Name != "Feature 1" {
		t.Errorf("cache mutation leaked: got %q, want Feature 1", second.Features[0].Name)
	}
	if !second.CheckedAt.Equal(first.CheckedAt) {
		t.Errorf("cached CheckedAt changed: %v != %v", second.CheckedAt, first.CheckedAt)
	}

	refreshed := cache.Get(context.Background(), true)
	if runs.Load() != 2 {
		t.Fatalf("refresh Get did not re-probe: runs = %d, want 2", runs.Load())
	}
	if !refreshed.CheckedAt.After(first.CheckedAt) {
		t.Errorf("refreshed CheckedAt = %v, want after %v", refreshed.CheckedAt, first.CheckedAt)
	}
}

func TestRenderText(t *testing.T) {
	rep := doctorutil.Report{
		CheckedAt: time.Date(2026, 8, 28, 22, 10, 0, 0, time.UTC),
		Summary:   doctorutil.Summary{OK: 1, Degraded: 0, Unavailable: 2},
		Features: []doctorutil.Feature{
			{ID: "video.thumbnails", Name: "Video thumbnails", Status: doctorutil.StatusOK, Checks: []string{}},
			{ID: "backups.snapshots", Name: "Encrypted snapshot backups", Status: doctorutil.StatusUnavailable, Impact: "Snapshot backups cannot run.", Checks: []string{"bin.postgres_tools"}},
			{ID: "backups.bundle", Name: "Full server export & restore", Status: doctorutil.StatusUnavailable, Impact: "Server bundles cannot run.", Checks: []string{"bin.postgres_tools"}},
		},
		Checks: []doctorutil.Check{
			{
				ID:     "bin.postgres_tools",
				Name:   "PostgreSQL client tools",
				Kind:   doctorutil.CheckKindBinary,
				Status: doctorutil.StatusUnavailable,
				Detail: "pg_dump and pg_restore not found on PATH",
				Fix: &doctorutil.Fix{
					Summary: "Install PostgreSQL client tools",
					Command: "sudo apt install postgresql-client",
					URL:     "https://www.postgresql.org/download/",
				},
			},
		},
	}

	out := doctorutil.RenderText(rep)
	for _, want := range []string{
		"1 ok, 0 degraded, 2 unavailable",
		"[OK] Video thumbnails (video.thumbnails)",
		"[UNAVAILABLE] Encrypted snapshot backups (backups.snapshots)",
		"Unlocks: Encrypted snapshot backups, Full server export & restore",
		"Run: sudo apt install postgresql-client",
	} {
		if !strings.Contains(out, want) {
			t.Errorf("RenderText missing %q\nOutput:\n%s", want, out)
		}
	}
	// Fix command must appear once (deduped across both features).
	if count := strings.Count(out, "sudo apt install postgresql-client"); count != 1 {
		t.Errorf("fix command appeared %d times, want 1", count)
	}
}
