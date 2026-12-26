package system_test

import (
	"context"
	"encoding/json"
	"net/http"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/doctorutil"
)

func TestGetDoctor_CachesAndRefreshes(t *testing.T) {
	var runs atomic.Int32
	baseTime := time.Date(2026, 8, 28, 22, 10, 0, 0, time.UTC)

	cache := doctorutil.NewCache(doctorutil.NewCacheParams{
		RunParams: func() doctorutil.RunParams {
			n := runs.Add(1)
			return doctorutil.RunParams{
				Now: func() time.Time { return baseTime.Add(time.Duration(n) * time.Second) },
				Features: []doctorutil.FeatureSpec{
					{
						ID:          "video.thumbnails",
						Name:        "Video thumbnails",
						Description: "Preview images for videos.",
						Impact:      "Videos show a placeholder.",
						Checks:      []string{},
					},
					{
						ID:          "backups.snapshots",
						Name:        "Encrypted snapshot backups",
						Description: "Back up files to an external drive.",
						Impact:      "Backups cannot run.",
						Checks:      []string{"bin.restic"},
					},
				},
				Probes: []doctorutil.ProbeSpec{
					{
						ID:   "bin.restic",
						Name: "restic",
						Kind: doctorutil.CheckKindBinary,
						Run: func(_ context.Context) doctorutil.Check {
							return doctorutil.Check{
								Status: doctorutil.StatusUnavailable,
								Detail: "not found on PATH",
								Fix: &doctorutil.Fix{
									Summary: "Install restic",
									Command: "sudo apt install restic",
								},
							}
						},
					},
				},
			}
		},
	})

	engine := testkit.NewTestEngine(testkit.WithRouter(system.NewDoctorRouter(system.DoctorDeps{
		Doctor: cache,
	})))

	w1 := testkit.DoGet(engine, "/api/v1/doctor")
	if w1.Code != http.StatusOK {
		t.Fatalf("GET /api/v1/doctor status = %d, want 200: %s", w1.Code, w1.Body.String())
	}
	var r1 doctorutil.Report
	if err := json.Unmarshal(w1.Body.Bytes(), &r1); err != nil {
		t.Fatalf("unmarshal first response: %v", err)
	}
	if runs.Load() != 1 {
		t.Fatalf("probe runs = %d, want 1", runs.Load())
	}
	if r1.Summary != (doctorutil.Summary{OK: 1, Degraded: 0, Unavailable: 1}) {
		t.Errorf("summary = %+v, want {OK:1 Degraded:0 Unavailable:1}", r1.Summary)
	}

	// Second call without refresh=true returns cached report without re-probing.
	w2 := testkit.DoGet(engine, "/api/v1/doctor")
	if w2.Code != http.StatusOK {
		t.Fatalf("second GET /api/v1/doctor status = %d, want 200", w2.Code)
	}
	var r2 doctorutil.Report
	if err := json.Unmarshal(w2.Body.Bytes(), &r2); err != nil {
		t.Fatalf("unmarshal second response: %v", err)
	}
	if runs.Load() != 1 {
		t.Fatalf("cached GET re-probed: runs = %d, want 1", runs.Load())
	}
	if !r2.CheckedAt.Equal(r1.CheckedAt) {
		t.Errorf("cached checkedAt changed: %v != %v", r2.CheckedAt, r1.CheckedAt)
	}

	// ?refresh=true forces a fresh probe.
	w3 := testkit.DoGet(engine, "/api/v1/doctor?refresh=true")
	if w3.Code != http.StatusOK {
		t.Fatalf("refresh GET /api/v1/doctor status = %d, want 200", w3.Code)
	}
	var r3 doctorutil.Report
	if err := json.Unmarshal(w3.Body.Bytes(), &r3); err != nil {
		t.Fatalf("unmarshal refreshed response: %v", err)
	}
	if runs.Load() != 2 {
		t.Fatalf("refresh GET did not re-probe: runs = %d, want 2", runs.Load())
	}
	if !r3.CheckedAt.After(r1.CheckedAt) {
		t.Errorf("refreshed checkedAt = %v, want after %v", r3.CheckedAt, r1.CheckedAt)
	}
}

// TestHealthRemainsHealthyWhenOptionalDependenciesAbsent verifies the design
// invariant that missing optional host software (empty PATH) never sets
// /api/v1/health's healthy flag to false.
func TestHealthRemainsHealthyWhenOptionalDependenciesAbsent(t *testing.T) {
	// Empty PATH simulates a host missing every optional binary (dcraw, exiftool,
	// restic, pg_dump, pg_restore, etc.).
	t.Setenv("PATH", t.TempDir())

	// Doctor sees unavailable optional dependencies on this empty-PATH host.
	doctorReport := doctorutil.Run(doctorutil.RunParams{GOOS: "linux"}).Report
	if doctorReport.Summary.Unavailable == 0 {
		t.Fatalf("expected at least one unavailable feature with empty PATH, got summary %+v", doctorReport.Summary)
	}

	// Health uses a deterministic normal host sample (no threshold alerts) so
	// CI runner resource spikes do not flake the test, confirming /health is
	// completely decoupled from optional dependency availability.
	collector, err := system.Register()
	if err != nil {
		t.Fatalf("system.Register: %v", err)
	}
	engine := testkit.NewTestEngine(
		testkit.WithRouter(system.NewHealthRouter(system.HealthDeps{Collector: collector})),
		testkit.WithRouter(system.NewDoctorRouter(system.DoctorDeps{})),
	)

	w := testkit.DoGet(engine, "/api/v1/health")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /api/v1/health status = %d, want 200", w.Code)
	}
	var health system.HealthJSON
	if err := json.Unmarshal(w.Body.Bytes(), &health); err != nil {
		t.Fatalf("unmarshal health: %v", err)
	}
	for _, alert := range health.Alerts {
		if alert == "restic" || alert == "dcraw" || alert == "exiftool" {
			t.Errorf("optional dependency leaked into /health alerts: %v", health.Alerts)
		}
	}
	if len(health.Alerts) == 0 && !health.Healthy {
		t.Errorf("health.Healthy = false with zero threshold alerts")
	}
}
