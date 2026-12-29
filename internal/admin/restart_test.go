package admin_test

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/admin"
	"github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/internal/testkit"

	"github.com/gin-gonic/gin"
)

func countExits(t *testing.T) *atomic.Int32 {
	t.Helper()
	exits := &atomic.Int32{}
	t.Cleanup(admin.SetRestartExitForTest(func(int) { exits.Add(1) }))
	return exits
}

func waitForExits(t *testing.T, exits *atomic.Int32, want int32) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for exits.Load() != want {
		if time.Now().After(deadline) {
			t.Fatalf("exits = %d, want %d", exits.Load(), want)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func assertConflict(t *testing.T, w *httptest.ResponseRecorder) {
	t.Helper()
	if w.Code != http.StatusConflict {
		t.Fatalf("status %d, want 409: %s", w.Code, w.Body)
	}
	var body map[string]string
	if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil || body["error"] == "" {
		t.Errorf("409 body = %s, want an error", w.Body)
	}
}

func newAdminEngine(deps admin.Deps) *gin.Engine {
	return testkit.NewTestEngine(
		testkit.WithRouter(admin.NewRouter(deps)),
	)
}

func serveRestart(engine *gin.Engine, method string) *httptest.ResponseRecorder {
	w := httptest.NewRecorder()
	engine.ServeHTTP(w, httptest.NewRequest(method, "/api/v1/admin/restart", nil))
	return w
}

func TestGetRestartStatus(t *testing.T) {
	cases := []struct {
		name         string
		invocationID string
		supervised   string
		want         string
	}{
		{"systemd invocation", "abc123", "", ""},
		{"supervised env", "", "1", ""},
		{"not supervised", "", "", "not_supervised"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Setenv("INVOCATION_ID", tc.invocationID)
			t.Setenv(admin.SupervisedEnv, tc.supervised)
			w := serveRestart(newAdminEngine(admin.Deps{}), http.MethodGet)
			if w.Code != http.StatusOK {
				t.Fatalf("status %d: %s", w.Code, w.Body)
			}
			var body map[string]any
			if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
				t.Fatal(err)
			}
			if body["restarts"] != admin.RestartsQuark {
				t.Errorf("restarts = %v, want quark", body["restarts"])
			}
			if body["reason"] != tc.want || body["available"] != (tc.want == "") {
				t.Errorf("body = %v, want reason %q", body, tc.want)
			}
		})
	}
}

func TestRestartQuarkRestartsOnce(t *testing.T) {
	t.Setenv("INVOCATION_ID", "")
	t.Setenv(admin.SupervisedEnv, "1")
	exits := countExits(t)
	engine := newAdminEngine(admin.Deps{})
	if w := serveRestart(engine, http.MethodPost); w.Code != http.StatusOK {
		t.Fatalf("status %d: %s", w.Code, w.Body)
	}
	waitForExits(t, exits, 1)
	// The process is still serving until it exits into the restart.
	assertConflict(t, serveRestart(engine, http.MethodPost))
	if exits.Load() != 1 {
		t.Errorf("exits = %d after a second request, want 1", exits.Load())
	}
}

func TestRestartQuarkConflictsWhenUnsupervised(t *testing.T) {
	t.Setenv("INVOCATION_ID", "")
	t.Setenv(admin.SupervisedEnv, "")
	exits := countExits(t)
	assertConflict(t, serveRestart(newAdminEngine(admin.Deps{}), http.MethodPost))
	if exits.Load() != 0 {
		t.Error("restarted although unsupervised")
	}
}

func TestRestart_MultiInstance(t *testing.T) {
	t.Setenv(admin.SupervisedEnv, "1")
	exits := countExits(t)
	engine := newAdminEngine(admin.Deps{MultiInstance: true})

	w := serveRestart(engine, http.MethodGet)
	if w.Code != http.StatusOK {
		t.Fatalf("GET /admin/restart = %d: %s", w.Code, w.Body)
	}
	var body map[string]any
	if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	if body["available"] != false || body["reason"] != string(admin.RestartReasonMultiInstance) {
		t.Errorf("GET /admin/restart = %v, want available=false, reason=multi_instance", body)
	}

	assertConflict(t, serveRestart(engine, http.MethodPost))
	if exits.Load() != 0 {
		t.Error("POST /admin/restart triggered exit in multi-instance mode")
	}
}

// TestRestart_Device pins what POST /admin/restart does where Quark can reboot
// its device: it reboots with or without an update staged, never falls back to
// restarting only the process, and leaves other installs alone (#5930).
func TestRestart_Device(t *testing.T) {
	cases := []struct {
		name         string
		unavailable  system.Reason
		staged       bool
		updating     bool
		rebootErr    error
		wantRestarts string
		wantCodes    []int
		wantReboots  int32
		wantExits    int32
	}{
		{name: "update staged", staged: true, wantRestarts: "device", wantCodes: []int{200, 409}, wantReboots: 1},
		{name: "nothing staged", wantRestarts: "device", wantCodes: []int{200, 409}, wantReboots: 1},
		{name: "update running", updating: true, wantRestarts: "device", wantCodes: []int{409}},
		{name: "reboot refused", rebootErr: errors.New("access denied"), wantRestarts: "device", wantCodes: []int{500, 500}, wantReboots: 2},
		{name: "not an appliance", unavailable: system.ReasonOTANotConfigured, wantRestarts: "quark", wantCodes: []int{200}, wantExits: 1},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Setenv("INVOCATION_ID", "abc123")
			exits := countExits(t)
			var reboots atomic.Int32
			stateDir := t.TempDir()
			if tc.staged {
				if err := os.WriteFile(filepath.Join(stateDir, "pending.json"), []byte(`{"target_version":"0.43.0"}`), 0o600); err != nil {
					t.Fatal(err)
				}
			}
			engine := newAdminEngine(admin.Deps{Updater: system.NewAutoUpdater(system.AutoUpdaterParams{
				OTASystem: system.OTASystem{
					Unavailable: func(context.Context) system.Reason { return tc.unavailable },
					UnitStatus: func(context.Context) (system.OTAUnitStatus, error) {
						return system.OTAUnitStatus{Loaded: true, Active: tc.updating}, nil
					},
					RebootDevice: func(context.Context) error {
						reboots.Add(1)
						return tc.rebootErr
					},
					StateDir: stateDir,
				},
			})})

			var body map[string]any
			w := serveRestart(engine, http.MethodGet)
			if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
				t.Fatal(err)
			}
			if body["available"] != true || body["restarts"] != tc.wantRestarts {
				t.Errorf("GET = %v, want available, restarts %q", body, tc.wantRestarts)
			}
			for i, want := range tc.wantCodes {
				if w := serveRestart(engine, http.MethodPost); w.Code != want {
					t.Errorf("POST %d = %d: %s; want %d", i+1, w.Code, w.Body, want)
				}
			}
			waitForExits(t, exits, tc.wantExits)
			if reboots.Load() != tc.wantReboots {
				t.Errorf("reboots = %d, want %d", reboots.Load(), tc.wantReboots)
			}
		})
	}
}
