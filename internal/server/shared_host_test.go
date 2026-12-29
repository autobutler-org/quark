package server

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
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

// TestSharedHost_HidesHostSettingsOnly verifies that a server on a shared host
// reports SSH, the hostname, Bluetooth and drive management as unavailable
// with reason shared_host and refuses their changes with 409, while restart,
// remote access and updates answer as they do on any single instance (#5458).
func TestSharedHost_HidesHostSettingsOnly(t *testing.T) {
	gin.SetMode(gin.TestMode)
	t.Setenv("HOME", t.TempDir())
	if err := storageutil.SetupFilesDir(); err != nil {
		t.Fatalf("SetupFilesDir: %v", err)
	}

	database := dbtest.NewDB(t)
	settingsStore := settingsutil.NewStore(database.Queries)
	svc := storageutil.NewStorageService(storageutil.NewSingleRootDetector())
	t.Cleanup(svc.WaitForProbes)
	registry := vfs.NewRegistry()
	_ = registry.Register(vfs.Namespace{
		ID:          vfs.FilesNamespace(""),
		Description: "Primary vault file store (files)",
	}, vfs.NewStorageServiceVFS(svc, vfs.FilesNamespace("")))

	deps := NewDeps().WithSharedHost()
	deps.Database = database
	deps.Settings = settingsStore
	deps.Remote = settings.NewManager(settingsStore)
	deps.StorageService = svc
	deps.VFSRegistry = registry
	deps.EventBus = eventbus.New()
	if deps.managesDrives() {
		t.Error("managesDrives() = true on a shared host")
	}

	engine := gin.New()
	policies := serverutil.NewRoutePolicies()
	middleware.Use(engine, deps.MiddlewareConfig(policies))
	setupRouters(engine, nil, deps, policies)
	t.Cleanup(deps.Background.Wait)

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

	do := func(method, path, body string) (int, map[string]any) {
		t.Helper()
		req := httptest.NewRequest(method, path, bytes.NewBufferString(body))
		req.Header.Set("Authorization", "Bearer "+setupRes.SessionToken)
		if body != "" {
			req.Header.Set("Content-Type", "application/json")
		}
		w := httptest.NewRecorder()
		engine.ServeHTTP(w, req)
		var out map[string]any
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}

	// What the machine owns: unavailable, with the reason.
	for _, path := range []string{"/api/v1/ssh/status", "/api/v1/hostname", "/api/v1/system/bluetooth"} {
		code, body := do(http.MethodGet, path, "")
		if code != http.StatusOK || body["available"] != false || body["reason"] != "shared_host" {
			t.Errorf("GET %s = %d %v, want 200 with available=false, reason=shared_host", path, code, body)
		}
	}
	code, body := do(http.MethodGet, "/api/v1/storage/devices/status", "")
	hardware, _ := body["hardware"].(map[string]any)
	if code != http.StatusOK || hardware["available"] != false || hardware["reason"] != "shared_host" {
		t.Errorf("GET /storage/devices/status = %d, hardware %v, want available=false, reason=shared_host", code, hardware)
	}
	if body["multiInstance"] != false {
		t.Errorf("GET /storage/devices/status multiInstance = %v, want false", body["multiInstance"])
	}

	for _, req := range []struct{ method, path, body string }{
		{http.MethodPut, "/api/v1/ssh/enabled", `{"enabled":true}`},
		{http.MethodPost, "/api/v1/ssh/keys", `{"key":"ssh-ed25519 mock-key test@host"}`},
		{http.MethodPut, "/api/v1/hostname", `{"hostname":"kitchen"}`},
		{http.MethodPost, "/api/v1/storage/devices/usb/SN123", ``},
		{http.MethodDelete, "/api/v1/storage/devices/usb/SN123", ``},
		{http.MethodPut, "/api/v1/storage/devices/role", `{"serial":"SN123","role":"snapshot-backup","username":"admin","password":"x"}`},
		{http.MethodGet, "/api/v1/storage/devices/camera-card?deviceSerial=SN123", ``},
		{http.MethodPost, "/api/v1/storage/devices/camera-card/import", `{"deviceSerial":"SN123"}`},
	} {
		if code, body := do(req.method, req.path, req.body); code != http.StatusConflict {
			t.Errorf("%s %s = %d (%v), want 409", req.method, req.path, code, body)
		}
	}

	// What stays Quark's own: none of it answers as multi-instance does.
	t.Setenv(admin.SupervisedEnv, "1")
	if code, body := do(http.MethodGet, "/api/v1/admin/restart", ""); code != http.StatusOK || body["available"] != true || body["restarts"] != admin.RestartsQuark {
		t.Errorf("GET /admin/restart = %d %v, want available=true, restarts=quark", code, body)
	}
	if code, body := do(http.MethodGet, "/api/v1/settings/remote-access", ""); code != http.StatusOK || body["available"] != true {
		t.Errorf("GET /settings/remote-access = %d %v, want available=true", code, body)
	}
	if code, body := do(http.MethodGet, "/api/v1/version", ""); code != http.StatusOK || body["multiInstance"] != false || body["updatesDisabled"] != false {
		t.Errorf("GET /version = %d %v, want multiInstance=false and updatesDisabled=false", code, body)
	}
}
