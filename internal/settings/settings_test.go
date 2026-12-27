package settings_test

import (
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"

	settingspkg "github.com/autobutler-org/quark/internal/settings"
	"github.com/autobutler-org/quark/internal/testkit"

	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/gin-gonic/gin"
)

type settingsHarness struct {
	engine   *gin.Engine
	settings *settingsutil.Store
	remote   *settingspkg.Manager
}

// newSettingsHarness creates a gin engine with settings routes and an isolated
// database-backed settings store.
func newSettingsHarness(t *testing.T) settingsHarness {
	t.Helper()
	t.Setenv("QUARK_TAILSCALE_SOCKET", filepath.Join(t.TempDir(), "missing.sock"))
	settings := testkit.NewSettingsStore(t)
	remote := settingspkg.NewManager(settings)
	deps := settingspkg.Deps{Settings: settings, Remote: remote}
	return settingsHarness{
		engine:   testkit.NewTestEngine(testkit.WithRouter(settingspkg.NewRouter(deps))),
		settings: settings,
		remote:   remote,
	}
}

// newSettingsHarnessWithAdmin adds the admin routes, which routes.go mounts
// behind RequireAdmin, so they can be exercised directly.
func newSettingsHarnessWithAdmin(t *testing.T) settingsHarness {
	t.Helper()
	t.Setenv("QUARK_TAILSCALE_SOCKET", filepath.Join(t.TempDir(), "missing.sock"))
	settings := testkit.NewSettingsStore(t)
	remote := settingspkg.NewManager(settings)
	deps := settingspkg.Deps{Settings: settings, Remote: remote}
	return settingsHarness{
		engine:   testkit.NewTestEngine(testkit.WithRouter(settingspkg.NewRouter(deps), settingspkg.NewAdminRouter(deps))),
		settings: settings,
		remote:   remote,
	}
}

func doSettingsReq(engine *gin.Engine, method, path string, body []byte) *httptest.ResponseRecorder {
	return testkit.DoJSON(engine, method, path, body)
}

// TestSettingsRoot_NotServed pins the removal of the automatic updates
// setting (#2792): it was the only thing GET and POST /settings carried, and
// nothing read it, so neither router serves the bare path any more.
func TestSettingsRoot_NotServed(t *testing.T) {
	h := newSettingsHarnessWithAdmin(t)

	for _, method := range []string{http.MethodGet, http.MethodPost} {
		if w := doSettingsReq(h.engine, method, "/api/v1/settings", []byte(`{"autoUpdate":true}`)); w.Code != http.StatusNotFound {
			t.Errorf("%s /settings returned %d; want 404", method, w.Code)
		}
	}
}

// TestGetRemoteAccess_StaleFlagNeedsSetup verifies a stored flag from before
// setup is not reported as on, even when a node status is standing in as
// connected. The client offers setup; this response does not turn it on (#3611).
func TestGetRemoteAccess_StaleFlagNeedsSetup(t *testing.T) {
	h := newSettingsHarness(t)
	if err := h.settings.SetRemoteAccess(true); err != nil {
		t.Fatalf("SetRemoteAccess: %v", err)
	}
	restore := h.remote.SetStatusForTesting(settingspkg.StatusResult{
		Connected: true,
		RemoteURL: "https://100.64.0.1:443",
		Error:     "stale",
	})
	t.Cleanup(restore)

	w := doSettingsReq(h.engine, http.MethodGet, "/api/v1/settings/remote-access", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("GET /settings/remote-access returned %d: %s", w.Code, w.Body.String())
	}
	var raw map[string]any
	if err := json.Unmarshal(w.Body.Bytes(), &raw); err != nil {
		t.Fatalf("unmarshal: %v\nbody: %s", err, w.Body.String())
	}
	if raw["enabled"] != false {
		t.Errorf("enabled = %v; want false until setup enrolls the Quark", raw["enabled"])
	}
	if raw["needsSetup"] != true {
		t.Errorf("needsSetup = %v; want true so the client can offer setup", raw["needsSetup"])
	}
	if raw["connected"] != false {
		t.Errorf("connected = %v; want false while setup is incomplete", raw["connected"])
	}
	if _, ok := raw["remoteUrl"]; ok {
		t.Errorf("remoteUrl = %v; want it omitted until setup is complete", raw["remoteUrl"])
	}
	if _, ok := raw["error"]; ok {
		t.Errorf("error = %v; want it omitted until setup is complete", raw["error"])
	}
}

// TestGetRemoteAccess_EnabledButNotConnected verifies the status reports the
// persisted setting as enabled while saying the node is not on the tailnet —
// the state a failed or still-authenticating boot leaves behind (#1815).
func TestGetRemoteAccess_EnabledButNotConnected(t *testing.T) {
	h := newSettingsHarness(t)
	if err := h.settings.SetRemoteAccess(true); err != nil {
		t.Fatalf("SetRemoteAccess: %v", err)
	}
	// Enrollment is what makes the flag count as on (#3611). A flag alone is
	// setup still to do.
	if err := h.settings.SetHousehold("household", "token"); err != nil {
		t.Fatalf("SetHousehold: %v", err)
	}

	w := doSettingsReq(h.engine, http.MethodGet, "/api/v1/settings/remote-access", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("GET /settings/remote-access returned %d: %s", w.Code, w.Body.String())
	}
	var raw map[string]any
	if err := json.Unmarshal(w.Body.Bytes(), &raw); err != nil {
		t.Fatalf("unmarshal: %v\nbody: %s", err, w.Body.String())
	}
	if raw["enabled"] != true {
		t.Errorf("enabled = %v; want true (the persisted setting)", raw["enabled"])
	}
	if raw["connected"] != false {
		t.Errorf("connected = %v; want false with no node running", raw["connected"])
	}
	if _, ok := raw["remoteUrl"]; ok {
		t.Errorf("remoteUrl = %v; want it omitted while not connected", raw["remoteUrl"])
	}
}

// TestGetRemoteAccess_SupportIdentity verifies an enrolled Quark reports its
// household and node name, with remote access on or off, and never the
// household token, which is the credential for pairing (#4543).
func TestGetRemoteAccess_SupportIdentity(t *testing.T) {
	for _, enabled := range []bool{true, false} {
		h := newSettingsHarness(t)
		if err := h.settings.SetRemoteAccess(enabled); err != nil {
			t.Fatalf("SetRemoteAccess: %v", err)
		}
		if err := h.settings.SetHousehold("household-0123456789abcdef", "secret-household-token"); err != nil {
			t.Fatalf("SetHousehold: %v", err)
		}

		w := doSettingsReq(h.engine, http.MethodGet, "/api/v1/settings/remote-access", nil)
		if w.Code != http.StatusOK {
			t.Fatalf("GET /settings/remote-access returned %d: %s", w.Code, w.Body.String())
		}
		var raw map[string]any
		if err := json.Unmarshal(w.Body.Bytes(), &raw); err != nil {
			t.Fatalf("unmarshal: %v\nbody: %s", err, w.Body.String())
		}
		if raw["household"] != "household-0123456789abcdef" {
			t.Errorf("enabled=%v: household = %v; want the enrolled household", enabled, raw["household"])
		}
		if nodeName, _ := raw["nodeName"].(string); !strings.HasPrefix(nodeName, "quark-") {
			t.Errorf("enabled=%v: nodeName = %v; want the quark-<id> node name", enabled, raw["nodeName"])
		}
		if strings.Contains(w.Body.String(), "secret-household-token") {
			t.Errorf("enabled=%v: response carries the household token: %s", enabled, w.Body.String())
		}
	}
}

// TestGetRemoteAccess_NoIdentityBeforeEnrollment verifies a Quark that never
// enrolled reports no household or node name.
func TestGetRemoteAccess_NoIdentityBeforeEnrollment(t *testing.T) {
	w := doSettingsReq(newSettingsHarness(t).engine, http.MethodGet, "/api/v1/settings/remote-access", nil)
	var raw map[string]any
	if err := json.Unmarshal(w.Body.Bytes(), &raw); err != nil {
		t.Fatalf("unmarshal: %v\nbody: %s", err, w.Body.String())
	}
	for _, key := range []string{"household", "nodeName"} {
		if _, ok := raw[key]; ok {
			t.Errorf("%s = %v; want it omitted before enrollment", key, raw[key])
		}
	}
}

// TestRemoteAccessToggle_NotOnPublicRouter verifies enabling and disabling
// remote access are absent from the router every signed-in user reaches; they
// live on NewAdminRouter, which routes.go mounts behind RequireAdmin.
func TestRemoteAccessToggle_NotOnPublicRouter(t *testing.T) {
	h := newSettingsHarness(t)

	for _, method := range []string{http.MethodPost, http.MethodDelete} {
		w := doSettingsReq(h.engine, method, "/api/v1/settings/remote-access", []byte("{}"))
		if w.Code != http.StatusNotFound {
			t.Errorf("%s /settings/remote-access on the public router returned %d; want 404", method, w.Code)
		}
	}
}

// newAdminHarness mounts the admin settings routes with an isolated settings
// store and a nonexistent tailscaled socket so tests never touch a real host
// daemon.
func newAdminHarness(t *testing.T) settingsHarness {
	t.Helper()
	t.Setenv("QUARK_TAILSCALE_SOCKET", filepath.Join(t.TempDir(), "missing.sock"))
	settings := testkit.NewSettingsStore(t)
	remote := settingspkg.NewManager(settings)
	t.Cleanup(func() { _ = remote.Disable() })
	return settingsHarness{
		engine:   testkit.NewTestEngine(testkit.WithRouter(settingspkg.NewAdminRouter(settingspkg.Deps{Settings: settings, Remote: remote}))),
		settings: settings,
		remote:   remote,
	}
}

// TestEnableRemoteAccess_AsksServiceWithoutSecret verifies enable no longer
// demands a key (#1876) and that any build asks the provisioning service for
// one with no secret header (#1879) — for a JSON body and for none at all.
func TestEnableRemoteAccess_AsksServiceWithoutSecret(t *testing.T) {
	h := newAdminHarness(t)
	var asked int
	provisioner := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		asked++
		if got := r.Header.Get("X-Provisioning-Secret"); got != "" {
			t.Errorf("X-Provisioning-Secret = %q; want none", got)
		}
		http.Error(w, `{"error":"rate limit exceeded"}`, http.StatusTooManyRequests)
	}))
	defer provisioner.Close()
	t.Setenv("QUARK_PROVISIONING_URL", provisioner.URL+"/provision")

	for _, body := range [][]byte{[]byte("{}"), nil} {
		w := doSettingsReq(h.engine, http.MethodPost, "/api/v1/settings/remote-access", body)
		if w.Code != http.StatusInternalServerError {
			t.Fatalf("POST %q returned %d; want 500: %s", body, w.Code, w.Body.String())
		}
	}
	if asked != 2 {
		t.Errorf("provisioning service asked %d times; want 2", asked)
	}
	if h.settings.GetRemoteAccess() {
		t.Error("remote access persisted as on after a failed enable")
	}
}

// TestEnableRemoteAccess_ProvisioningRefused verifies a key request the
// service turns down fails the enable, leaves the setting off, and is
// recorded for GET.
func TestEnableRemoteAccess_ProvisioningRefused(t *testing.T) {
	h := newAdminHarness(t)
	provisioner := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		http.Error(w, `{"error":"unauthorized"}`, http.StatusUnauthorized)
	}))
	defer provisioner.Close()
	t.Setenv("QUARK_PROVISIONING_URL", provisioner.URL+"/provision")

	w := doSettingsReq(h.engine, http.MethodPost, "/api/v1/settings/remote-access", []byte("{}"))
	if w.Code != http.StatusInternalServerError {
		t.Fatalf("POST returned %d; want 500: %s", w.Code, w.Body.String())
	}
	if strings.Contains(w.Body.String(), "401") {
		t.Errorf("body = %s; want the diagnostic kept out of the response", w.Body.String())
	}
	if h.settings.GetRemoteAccess() {
		t.Error("remote access persisted as on after a failed enable")
	}
	if got := h.remote.Status(); !strings.Contains(got.Error, "401") {
		t.Errorf("Status().Error = %q; want the provisioning failure recorded", got.Error)
	}
}

// TestGetRemoteAccessPaths_AdminOnly serves the path report on the admin
// router only, and answers a stopped node with an empty report rather than an
// error (#3883).
func TestGetRemoteAccessPaths_AdminOnly(t *testing.T) {
	if w := doSettingsReq(newSettingsHarness(t).engine, http.MethodGet, "/api/v1/settings/remote-access/paths", nil); w.Code != http.StatusNotFound {
		t.Errorf("GET /settings/remote-access/paths on the public router returned %d; want 404", w.Code)
	}

	w := doSettingsReq(newAdminHarness(t).engine, http.MethodGet, "/api/v1/settings/remote-access/paths", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("GET /settings/remote-access/paths returned %d: %s", w.Code, w.Body.String())
	}
	var got map[string]any
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if got["connected"] != false {
		t.Errorf("connected = %v; want false with no node", got["connected"])
	}
	if peers, ok := got["peers"].([]any); !ok || len(peers) != 0 {
		t.Errorf("peers = %v; want an empty list", got["peers"])
	}

	if w := doSettingsReq(newAdminHarness(t).engine, http.MethodGet, "/api/v1/settings/remote-access/paths?refresh=true", nil); w.Code != http.StatusOK {
		t.Errorf("GET /settings/remote-access/paths?refresh=true returned %d: %s; want 200 with no node", w.Code, w.Body.String())
	}
}

// TestRemoteAccess_EndToEndViaLocalAPI exercises enable, status, paths, and
// disable through the HTTP routes against a mock tailscaled Unix socket.
func TestRemoteAccess_EndToEndViaLocalAPI(t *testing.T) {
	dir, err := os.MkdirTemp("/tmp", "qk-ts-http-*")
	if err != nil {
		t.Fatalf("MkdirTemp: %v", err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	sockPath := filepath.Join(dir, "ts.sock")
	ln, err := net.Listen("unix", sockPath)
	if err != nil {
		t.Fatalf("listen unix: %v", err)
	}

	var mu sync.Mutex
	state := "Stopped"
	var ip string
	var gotAuthKey string
	var loggedOut bool

	srv := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/localapi/v0/status":
			mu.Lock()
			st := map[string]any{"BackendState": state}
			if ip != "" {
				st["TailscaleIPs"] = []string{ip}
			}
			mu.Unlock()
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(st)
		case "/localapi/v0/prefs":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{}`))
		case "/localapi/v0/start":
			var body struct {
				AuthKey string `json:"AuthKey"`
			}
			_ = json.NewDecoder(r.Body).Decode(&body)
			mu.Lock()
			gotAuthKey = body.AuthKey
			state = "Running"
			ip = "100.64.0.42"
			mu.Unlock()
			w.WriteHeader(http.StatusNoContent)
		case "/localapi/v0/login-interactive":
			w.WriteHeader(http.StatusNoContent)
		case "/localapi/v0/logout":
			mu.Lock()
			loggedOut = true
			state = "Stopped"
			ip = ""
			mu.Unlock()
			w.WriteHeader(http.StatusNoContent)
		default:
			http.NotFound(w, r)
		}
	})}
	go func() { _ = srv.Serve(ln) }()
	t.Cleanup(func() {
		_ = srv.Close()
		_ = ln.Close()
	})

	provisioner := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_ = json.NewEncoder(w).Encode(map[string]string{
			"auth_key":        "hskey-quark-1",
			"household":       "household-xyz",
			"household_token": "tok-xyz",
		})
	}))
	t.Cleanup(provisioner.Close)

	h := newSettingsHarnessWithAdmin(t)
	t.Setenv("QUARK_TAILSCALE_SOCKET", sockPath)
	t.Setenv("QUARK_PROVISIONING_URL", provisioner.URL+"/provision")

	w := doSettingsReq(h.engine, http.MethodPost, "/api/v1/settings/remote-access", []byte("{}"))
	if w.Code != http.StatusOK {
		t.Fatalf("POST /settings/remote-access = %d: %s", w.Code, w.Body.String())
	}
	var enabled settingspkg.RemoteAccessResponse
	if err := json.Unmarshal(w.Body.Bytes(), &enabled); err != nil {
		t.Fatalf("decode enable response: %v", err)
	}
	if !enabled.Enabled || !enabled.Connected || enabled.RemoteURL != "https://100.64.0.42:443" || enabled.Household != "household-xyz" {
		t.Errorf("enable response = %+v; want enabled, connected at https://100.64.0.42:443 in household-xyz", enabled)
	}
	mu.Lock()
	ak := gotAuthKey
	mu.Unlock()
	if ak != "hskey-quark-1" {
		t.Errorf("LocalAPI Start AuthKey = %q; want hskey-quark-1", ak)
	}

	w = doSettingsReq(h.engine, http.MethodDelete, "/api/v1/settings/remote-access", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("DELETE /settings/remote-access = %d: %s", w.Code, w.Body.String())
	}
	var disabled settingspkg.RemoteAccessResponse
	if err := json.Unmarshal(w.Body.Bytes(), &disabled); err != nil {
		t.Fatalf("decode disable response: %v", err)
	}
	if disabled.Enabled || disabled.Connected {
		t.Errorf("disable response = %+v; want disabled and disconnected", disabled)
	}
	mu.Lock()
	lo := loggedOut
	mu.Unlock()
	if !lo {
		t.Error("expected DELETE /settings/remote-access to call LocalAPI logout")
	}
}
