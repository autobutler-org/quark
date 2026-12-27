package system_test

import (
	"context"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/doctorutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
	"github.com/shirou/gopsutil/v4/disk"
)

// newHealthEngine creates a gin engine with the health routes registered.
// Uses healthutil.Register() which attaches to the default no-op OTel provider —
// safe for unit tests and avoids real process monitoring.
func newHealthEngineWithReady(t *testing.T, database *db.DatabaseSqlc, ready *atomic.Bool) *gin.Engine {
	t.Helper()
	collector, err := system.Register()
	if err != nil {
		t.Fatalf("healthutil.Register() failed: %v", err)
	}
	return testkit.NewTestEngine(testkit.WithRouter(system.NewHealthRouter(system.HealthDeps{
		Collector: collector,
		Database:  database,
		Ready:     ready,
	})))
}

func newHealthEngine(t *testing.T, database *db.DatabaseSqlc) *gin.Engine {
	t.Helper()
	return newHealthEngineWithReady(t, database, nil)
}

// TestGetHealth_ResponseShape verifies GET /health returns 200 with all
// required fields, non-null arrays for alerts and cpuCorePercents, a matching
// cpuCoreCount, and a non-empty hostname.
func TestGetHealth_ResponseShape(t *testing.T) {
	engine := newHealthEngine(t, nil)
	w := testkit.DoGet(engine, "/api/v1/health")
	if w.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", w.Code, w.Body.String())
	}

	var raw map[string]any
	if err := json.Unmarshal(w.Body.Bytes(), &raw); err != nil {
		t.Fatalf("failed to parse JSON body: %v", err)
	}
	requiredFields := []string{
		"healthy", "alerts", "cpuPercent", "cpuCorePercents",
		"cpuCoreCount", "memPercent", "memUsedBytes", "memTotalBytes",
		"diskPercent", "diskUsedBytes", "diskTotalBytes",
		"temperatureCelsius", "hostname", "instanceId",
	}
	for _, field := range requiredFields {
		if _, ok := raw[field]; !ok {
			t.Errorf("missing field %q in health response", field)
		}
	}

	var body struct {
		Alerts          []any     `json:"alerts"`
		CPUCorePercents []float64 `json:"cpuCorePercents"`
		CPUCoreCount    int       `json:"cpuCoreCount"`
		Hostname        string    `json:"hostname"`
		InstanceID      string    `json:"instanceId"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
		t.Fatalf("failed to decode typed body: %v", err)
	}
	if want := storageutil.InstanceID(); body.InstanceID != want {
		t.Errorf("instanceId = %q, want %q", body.InstanceID, want)
	}
	if body.Alerts == nil {
		t.Error("alerts must be a JSON array (not null) — Flutter client expects []")
	}
	if body.CPUCorePercents == nil {
		t.Error("cpuCorePercents must be a JSON array (not null)")
	}
	if len(body.CPUCorePercents) != body.CPUCoreCount {
		t.Errorf("cpuCoreCount=%d does not match len(cpuCorePercents)=%d",
			body.CPUCoreCount, len(body.CPUCorePercents))
	}
	if body.Hostname == "" {
		t.Error("expected non-empty hostname")
	}
}

// /health says when the database stops answering, and says nothing about it
// while it answers.
func TestGetHealth_ReportsTheDatabase(t *testing.T) {
	const alert = "The PostgreSQL database is not answering"
	for _, tc := range []struct {
		name   string
		closed bool
	}{
		{name: "open"},
		{name: "closed", closed: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			database := dbtest.NewDB(t)
			if tc.closed {
				database.Db.Close()
			}
			engine := newHealthEngine(t, database)

			var body struct {
				Healthy bool     `json:"healthy"`
				Alerts  []string `json:"alerts"`
			}
			if err := json.Unmarshal(testkit.DoGet(engine, "/api/v1/health").Body.Bytes(), &body); err != nil {
				t.Fatal(err)
			}
			if got := slices.Contains(body.Alerts, alert); got != tc.closed {
				t.Errorf("alerts %q, want the database alert: %v", body.Alerts, tc.closed)
			}
			// The host may raise alerts of its own, so only a closed database
			// decides healthy here.
			if tc.closed && body.Healthy {
				t.Error("healthy with the database closed")
			}
		})
	}
}

// TestHealthProbes verifies GET /api/v1/health/live and /api/v1/health/ready
// across startup, ready, draining, and database-down states (#2970).
func TestHealthProbes(t *testing.T) {
	t.Run("live answers 200 even when unready and without a database", func(t *testing.T) {
		var ready atomic.Bool
		engine := newHealthEngineWithReady(t, nil, &ready)
		w := testkit.DoGet(engine, "/api/v1/health/live")
		if w.Code != http.StatusOK {
			t.Fatalf("GET /health/live = %d: %s", w.Code, w.Body.String())
		}
		var body system.ProbeJSON
		if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil || body.Status != "ok" {
			t.Fatalf("body = %q (err=%v), want status=ok", w.Body.String(), err)
		}
	})

	t.Run("ready tracks startup gate, DB ping, and drain flip", func(t *testing.T) {
		database := dbtest.NewDB(t)
		var ready atomic.Bool
		engine := newHealthEngineWithReady(t, database, &ready)

		// Startup: not yet ready -> 503.
		if w := testkit.DoGet(engine, "/api/v1/health/ready"); w.Code != http.StatusServiceUnavailable {
			t.Fatalf("GET /health/ready before ready = %d, want 503", w.Code)
		}

		// Startup complete + DB reachable -> 200.
		ready.Store(true)
		w := testkit.DoGet(engine, "/api/v1/health/ready")
		if w.Code != http.StatusOK {
			t.Fatalf("GET /health/ready when ready = %d: %s", w.Code, w.Body.String())
		}
		var body system.ProbeJSON
		if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil || body.Status != "ok" {
			t.Fatalf("body = %q (err=%v), want status=ok", w.Body.String(), err)
		}

		// SIGTERM drain starts -> 503 immediately.
		ready.Store(false)
		if w := testkit.DoGet(engine, "/api/v1/health/ready"); w.Code != http.StatusServiceUnavailable {
			t.Fatalf("GET /health/ready while draining = %d, want 503", w.Code)
		}

		// Ready flag true again, but DB closed -> 503.
		ready.Store(true)
		database.Db.Close()
		if w := testkit.DoGet(engine, "/api/v1/health/ready"); w.Code != http.StatusServiceUnavailable {
			t.Fatalf("GET /health/ready with closed DB = %d, want 503", w.Code)
		}
	})

	t.Run("ready returns 503 when database is nil", func(t *testing.T) {
		var ready atomic.Bool
		ready.Store(true)
		engine := newHealthEngineWithReady(t, nil, &ready)
		if w := testkit.DoGet(engine, "/api/v1/health/ready"); w.Code != http.StatusServiceUnavailable {
			t.Fatalf("GET /health/ready with nil DB = %d, want 503", w.Code)
		}
	})
}

// TestCurrentHealth_CPUCorePercentsConsistency verifies that if CPUCorePercents
// is populated its length is > 0 (at least one core reported).
func TestCurrentHealth_CPUCorePercentsConsistency(t *testing.T) {
	c, _ := system.Register()
	h := c.CurrentHealth()

	if h.CPUCorePercents != nil && len(h.CPUCorePercents) == 0 {
		t.Error("CPUCorePercents is non-nil but empty — should have at least one element")
	}
}

// TestCurrentHealth_TemperatureNonNegative verifies the temperature field is
// never negative (0 is the sentinel for "unavailable").
func TestCurrentHealth_TemperatureNonNegative(t *testing.T) {
	c, _ := system.Register()
	h := c.CurrentHealth()

	if h.TemperatureCelsius < 0 {
		t.Errorf("TemperatureCelsius = %.2f; expected >= 0 (0 means unavailable)", h.TemperatureCelsius)
	}
}

// TestCurrentHealth_Hostname checks the sample carries the host's name, which
// the health handler reports without reaching for os itself.
func TestCurrentHealth_Hostname(t *testing.T) {
	want, err := os.Hostname()
	if err != nil {
		t.Skipf("os.Hostname: %v", err)
	}
	c, _ := system.Register()
	if got := c.CurrentHealth().Hostname; got != want {
		t.Errorf("Hostname = %q, want %q", got, want)
	}
}

// TestCurrentHealth_ConcurrentCallers pins that one Collector serves
// concurrent requests: GET /health is called by every open Files page, so two
// land at once all the time. Run under -race; the CPU "high since" marker was
// read and written with no lock.
func TestCurrentHealth_ConcurrentCallers(t *testing.T) {
	c, err := system.Register()
	if err != nil {
		t.Fatal(err)
	}
	var wg sync.WaitGroup
	for i := 0; i < 4; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			c.CurrentHealth()
		}()
	}
	wg.Wait()
}

// #2467: health sized the disk from "/" while the Devices page sized the
// internal device from the filesystem holding the data directory, so the two
// disagreed whenever the data directory was a mount of its own. Run on a
// filesystem this machine really has apart from root.
func TestCurrentHealth_DiskIsTheDataDirFilesystem(t *testing.T) {
	const shm = "/dev/shm"
	root, rootErr := disk.Usage("/")
	want, shmErr := disk.Usage(shm)
	if rootErr != nil || shmErr != nil || root.Total == want.Total {
		t.Skip("no /dev/shm sized apart from /")
	}
	// The data directory follows HOME, and need not exist yet.
	t.Setenv("HOME", filepath.Join(shm, "quark-2467-health-missing"))
	if got := storageutil.DataFilesystemPath(); got != shm {
		t.Skipf("the data directory resolves to %s, not under HOME", got)
	}

	c, err := system.Register()
	if err != nil {
		t.Fatal(err)
	}
	if got := c.CurrentHealth().DiskTotalBytes; got != want.Total {
		t.Errorf("DiskTotalBytes = %d, want %s's %d (/ is %d)", got, shm, want.Total, root.Total)
	}
}

func newVersionEngine(t *testing.T) *gin.Engine {
	t.Helper()
	return testkit.NewTestEngine(testkit.WithRouter(system.NewVersionRouter()))
}

// TestGetInstalledVersion_ResponseShape verifies the response contains the
// expected JSON keys.
func TestGetInstalledVersion_ResponseShape(t *testing.T) {
	engine := newVersionEngine(t)

	w := testkit.DoGet(engine, "/api/v1/version")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /version returned %d", w.Code)
	}
	var raw map[string]any
	json.Unmarshal(w.Body.Bytes(), &raw)
	for _, field := range []string{"semver", "gitCommit", "goVersion", "buildDate", "multiInstance", "updatesDisabled"} {
		if _, ok := raw[field]; !ok {
			t.Errorf("response missing field %q", field)
		}
	}
	if raw["multiInstance"] != false || raw["updatesDisabled"] != false {
		t.Errorf("single-instance defaults = (%v, %v), want (false, false)", raw["multiInstance"], raw["updatesDisabled"])
	}
}

func TestGetInstalledVersion_MultiInstance(t *testing.T) {
	engine := testkit.NewTestEngine(testkit.WithRouter(system.NewVersionRouter(system.VersionDeps{MultiInstance: true})))
	w := testkit.DoGet(engine, "/api/v1/version")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /version returned %d", w.Code)
	}
	var raw map[string]any
	if err := json.Unmarshal(w.Body.Bytes(), &raw); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	if raw["multiInstance"] != true || raw["updatesDisabled"] != true {
		t.Errorf("multi-instance response = %v, want multiInstance=true, updatesDisabled=true", raw)
	}
}

// TestGetSbom_ResponseShape verifies the SBOM response has the expected
// top-level JSON structure.
func TestGetSbom_ResponseShape(t *testing.T) {
	engine := newVersionEngine(t)

	w := testkit.DoGet(engine, "/api/v1/sbom")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /sbom returned %d", w.Code)
	}
	var raw map[string]any
	json.Unmarshal(w.Body.Bytes(), &raw)
	for _, field := range []string{"goVersion", "main", "dependencies"} {
		if _, ok := raw[field]; !ok {
			t.Errorf("SBOM response missing field %q", field)
		}
	}
}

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
