package server

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"

	"github.com/autobutler-org/quark/internal/admin"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/settings"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
	"github.com/gin-gonic/gin"
)

// TestMultiInstance_RoutesAndFilesystemIsolation verifies that a server wired
// in multi-instance mode disables every single-host feature cleanly, exposes
// multiInstance state on status/version endpoints, refuses mutations with 409,
// and creates no <dataDir>/certs/, tsnet/, or mounts/ directories (#2969, #3086).
func TestMultiInstance_RoutesAndFilesystemIsolation(t *testing.T) {
	gin.SetMode(gin.TestMode)

	home := t.TempDir()
	t.Setenv("HOME", home)
	dataDir := storageutil.GetDataDir()
	if err := storageutil.SetupFilesDir(); err != nil {
		t.Fatalf("SetupFilesDir: %v", err)
	}

	database := dbtest.NewDB(t)
	settingsStore := settingsutil.NewStore(database.Queries)
	// Even if the shared database has remote access enabled from an earlier
	// single-instance install, multi-instance mode must report unavailable and
	// never touch tailscaled.
	if err := settingsStore.SetRemoteAccess(true); err != nil {
		t.Fatalf("SetRemoteAccess: %v", err)
	}

	svc := storageutil.NewStorageService(storageutil.NewSingleRootDetector())
	registry := vfs.NewRegistry()
	_ = registry.Register(vfs.Namespace{
		ID:          vfs.FilesNamespace(""),
		Description: "Primary vault file store (files)",
	}, vfs.NewStorageServiceVFS(svc, vfs.FilesNamespace("")))

	deps := NewDeps().WithMultiInstance()
	deps.Database = database
	deps.Settings = settingsStore
	deps.Remote = settings.NewManager(settingsStore)
	deps.StorageService = svc
	deps.VFSRegistry = registry
	deps.EventBus = eventbus.New()

	// Ensure certificateGetter writes nothing under dataDir.
	getCert, certFile, err := certificateGetter(StartOptions{MultiInstance: true}, dataDir)
	if err != nil || getCert != nil || certFile != "" {
		t.Fatalf("certificateGetter(MultiInstance) = (%v, %q, %v), want (nil, \"\", nil)", getCert != nil, certFile, err)
	}

	engine := gin.New()
	policies := serverutil.NewRoutePolicies()
	middleware.Use(engine, deps.MiddlewareConfig(policies))
	setupRouters(engine, nil, deps, policies)
	t.Cleanup(deps.Background.Wait)

	// Create an admin account and session to exercise authenticated and
	// admin-only routes.
	setupRes, err := authutil.Setup(context.Background(), authutil.SetupParams{
		Database:   database,
		Files:      vfstest.NewMemVFS("files"),
		Username:   "admin",
		AuthKey:    dbtest.AuthKey("admin-password"),
		SaltSecret: dbtest.SaltSecret,
	})
	if err != nil {
		t.Fatalf("authutil.Setup: %v", err)
	}
	token := setupRes.SessionToken

	do := func(method, path, body string) *httptest.ResponseRecorder {
		t.Helper()
		var reqBody *bytes.Buffer
		if body != "" {
			reqBody = bytes.NewBufferString(body)
		} else {
			reqBody = &bytes.Buffer{}
		}
		req := httptest.NewRequest(method, path, reqBody)
		req.Header.Set("Authorization", "Bearer "+token)
		if body != "" {
			req.Header.Set("Content-Type", "application/json")
		}
		w := httptest.NewRecorder()
		engine.ServeHTTP(w, req)
		return w
	}

	decode := func(w *httptest.ResponseRecorder) map[string]any {
		t.Helper()
		var out map[string]any
		if err := json.Unmarshal(w.Body.Bytes(), &out); err != nil {
			t.Fatalf("decode %q: %v", w.Body.String(), err)
		}
		return out
	}

	// 1. Version endpoint reports multiInstance and updatesDisabled.
	w := do(http.MethodGet, "/api/v1/version", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /version = %d: %s", w.Code, w.Body.String())
	}
	ver := decode(w)
	if ver["multiInstance"] != true || ver["updatesDisabled"] != true {
		t.Errorf("GET /version = %v, want multiInstance=true and updatesDisabled=true", ver)
	}

	// 2. Remote access status and diagnostics report unavailable; mutations return 409.
	w = do(http.MethodGet, "/api/v1/settings/remote-access", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /settings/remote-access = %d: %s", w.Code, w.Body.String())
	}
	ra := decode(w)
	if ra["available"] != false || ra["reason"] != "multi_instance" || ra["enabled"] != false {
		t.Errorf("GET /settings/remote-access = %v, want available=false, reason=multi_instance, enabled=false", ra)
	}

	w = do(http.MethodGet, "/api/v1/settings/remote-access/diagnostics", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /settings/remote-access/diagnostics = %d: %s", w.Code, w.Body.String())
	}
	diag := decode(w)
	if diag["available"] != false || diag["reason"] != "multi_instance" {
		t.Errorf("GET /settings/remote-access/diagnostics = %v, want available=false, reason=multi_instance", diag)
	}

	for _, req := range []struct{ method, path, body string }{
		{http.MethodPost, "/api/v1/settings/remote-access", `{}`},
		{http.MethodDelete, "/api/v1/settings/remote-access", ``},
		{http.MethodPost, "/api/v1/settings/remote-access/devices", ``},
		{http.MethodGet, "/api/v1/settings/remote-access/paths", ``},
	} {
		w := do(req.method, req.path, req.body)
		if w.Code != http.StatusConflict {
			t.Errorf("%s %s = %d (%s), want 409", req.method, req.path, w.Code, w.Body.String())
		}
	}

	// 3. Storage exposes only the root filesystem with multiInstance=true and
	// refuses hardware USB/role/camera-card endpoints with 409.
	w = do(http.MethodGet, "/api/v1/storage/devices/status", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /storage/devices/status = %d: %s", w.Code, w.Body.String())
	}
	storageBody := decode(w)
	if storageBody["multiInstance"] != true {
		t.Errorf("GET /storage/devices/status multiInstance = %v, want true", storageBody["multiInstance"])
	}
	if devs, ok := storageBody["devices"].([]any); !ok || len(devs) != 1 {
		t.Errorf("GET /storage/devices/status devices = %v, want 1 root device", storageBody["devices"])
	}

	for _, req := range []struct{ method, path, body string }{
		{http.MethodPost, "/api/v1/storage/devices/usb/SN123", ``},
		{http.MethodDelete, "/api/v1/storage/devices/usb/SN123", ``},
		{http.MethodPut, "/api/v1/storage/devices/role", `{"serial":"SN123","role":"snapshot-backup","username":"admin","password":"x"}`},
		{http.MethodGet, "/api/v1/storage/devices/camera-card?deviceSerial=SN123", ``},
		{http.MethodPost, "/api/v1/storage/devices/camera-card/import", `{"deviceSerial":"SN123"}`},
	} {
		w := do(req.method, req.path, req.body)
		if w.Code != http.StatusConflict {
			t.Errorf("%s %s = %d (%s), want 409", req.method, req.path, w.Code, w.Body.String())
		}
	}

	// 4. SSH reports unavailable with multi_instance and refuses mutations with 409.
	w = do(http.MethodGet, "/api/v1/ssh/status", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /ssh/status = %d: %s", w.Code, w.Body.String())
	}
	sshBody := decode(w)
	if sshBody["available"] != false || sshBody["reason"] != "multi_instance" {
		t.Errorf("GET /ssh/status = %v, want available=false, reason=multi_instance", sshBody)
	}
	for _, req := range []struct{ method, path, body string }{
		{http.MethodPut, "/api/v1/ssh/enabled", `{"enabled":true}`},
		{http.MethodPost, "/api/v1/ssh/keys", `{"key":"ssh-ed25519 mock-key test@host"}`},
		{http.MethodDelete, "/api/v1/ssh/keys?fingerprint=SHA256:abc", ``},
	} {
		w := do(req.method, req.path, req.body)
		if w.Code != http.StatusConflict {
			t.Errorf("%s %s = %d (%s), want 409", req.method, req.path, w.Code, w.Body.String())
		}
	}

	// 5. Hostname reports unavailable with multi_instance, omits Avahi name,
	// and refuses PUT with 409.
	w = do(http.MethodGet, "/api/v1/hostname", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /hostname = %d: %s", w.Code, w.Body.String())
	}
	hostBody := decode(w)
	if hostBody["available"] != false || hostBody["reason"] != "multi_instance" {
		t.Errorf("GET /hostname = %v, want available=false, reason=multi_instance", hostBody)
	}
	if _, hasAdvertised := hostBody["advertisedHostname"]; hasAdvertised {
		t.Errorf("GET /hostname included advertisedHostname in multi-instance mode: %v", hostBody)
	}
	w = do(http.MethodPut, "/api/v1/hostname", `{"hostname":"kitchen"}`)
	if w.Code != http.StatusConflict {
		t.Errorf("PUT /hostname = %d (%s), want 409", w.Code, w.Body.String())
	}

	// 6. Restart reports unavailable with multi_instance and refuses POST with 409.
	t.Setenv(admin.SupervisedEnv, "1")
	var exits atomic.Int32
	t.Cleanup(admin.SetRestartExitForTest(func(int) { exits.Add(1) }))
	w = do(http.MethodGet, "/api/v1/admin/restart", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /admin/restart = %d: %s", w.Code, w.Body.String())
	}
	restartBody := decode(w)
	if restartBody["available"] != false || restartBody["reason"] != "multi_instance" {
		t.Errorf("GET /admin/restart = %v, want available=false, reason=multi_instance", restartBody)
	}
	w = do(http.MethodPost, "/api/v1/admin/restart", "")
	if w.Code != http.StatusConflict {
		t.Errorf("POST /admin/restart = %d (%s), want 409", w.Code, w.Body.String())
	}
	if exits.Load() != 0 {
		t.Errorf("POST /admin/restart triggered %d exit(s) in multi-instance mode", exits.Load())
	}

	// Wait for any background disk probe to finish before TempDir cleanup.
	svc.WaitForProbes()

	// 7. Verify no instance-specific directories were created under dataDir.
	for _, subdir := range []string{"certs", "tsnet", "mounts"} {
		if _, err := os.Stat(filepath.Join(dataDir, subdir)); !os.IsNotExist(err) {
			t.Errorf("<dataDir>/%s exists (stat err %v); multi-instance mode must not create it", subdir, err)
		}
	}
}
