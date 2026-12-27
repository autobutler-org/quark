package system_test

import (
	"encoding/json"
	"net/http"
	"slices"
	"sync/atomic"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/storageutil"

	"github.com/gin-gonic/gin"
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
