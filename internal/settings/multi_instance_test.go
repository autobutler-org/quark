package settings_test

import (
	"encoding/json"
	"net/http"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/settings"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/gin-gonic/gin"
)

func TestRemoteAccess_MultiInstance(t *testing.T) {
	store := testkit.NewSettingsStore(t)
	if err := store.SetRemoteAccess(true); err != nil {
		t.Fatalf("SetRemoteAccess: %v", err)
	}
	deps := settings.Deps{
		Settings:              store,
		Remote:                settings.NewManager(store),
		PairDeviceRateLimiter: ratelimitutil.NewWithRate(settings.PairDeviceRate, settings.PairDeviceBurst),
		MultiInstance:         true,
	}
	engine := testkit.NewTestEngine(
		testkit.WithMiddleware(func(c *gin.Context) {
			c.Set("username", "admin")
			c.Next()
		}),
		testkit.WithRouter(settings.NewRouter(deps), settings.NewAdminRouter(deps)),
	)

	w := testkit.DoJSON(engine, http.MethodGet, "/api/v1/settings/remote-access", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /settings/remote-access = %d: %s", w.Code, w.Body.String())
	}
	var status settings.RemoteAccessResponse
	if err := json.Unmarshal(w.Body.Bytes(), &status); err != nil {
		t.Fatal(err)
	}
	if status.Available || status.Reason != "multi_instance" || status.Enabled || status.Connected {
		t.Errorf("status = %+v, want unavailable with reason multi_instance", status)
	}

	w = testkit.DoJSON(engine, http.MethodGet, "/api/v1/settings/remote-access/diagnostics?test=true", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /settings/remote-access/diagnostics = %d: %s", w.Code, w.Body.String())
	}
	var diag settings.RemoteAccessDiagnostics
	if err := json.Unmarshal(w.Body.Bytes(), &diag); err != nil {
		t.Fatal(err)
	}
	if diag.Available || diag.Reason != "multi_instance" || diag.Test != nil {
		t.Errorf("diagnostics = %+v, want unavailable with reason multi_instance and no test", diag)
	}

	for _, tc := range []struct{ method, path, body string }{
		{http.MethodPost, "/api/v1/settings/remote-access", `{}`},
		{http.MethodDelete, "/api/v1/settings/remote-access", ``},
		{http.MethodPost, "/api/v1/settings/remote-access/devices", ``},
		{http.MethodGet, "/api/v1/settings/remote-access/paths", ``},
	} {
		w := testkit.DoJSON(engine, tc.method, tc.path, tc.body)
		if w.Code != http.StatusConflict {
			t.Errorf("%s %s = %d: %s, want 409", tc.method, tc.path, w.Code, w.Body.String())
		}
		if !strings.Contains(w.Body.String(), "multi-instance") {
			t.Errorf("%s %s body = %s, want multi-instance reason", tc.method, tc.path, w.Body.String())
		}
	}
}
