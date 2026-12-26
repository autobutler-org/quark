package server

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	settingspkg "github.com/autobutler-org/quark/internal/settings"
	"github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"

	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
	"github.com/gin-gonic/gin"
)

// TestAdminGate_ApplianceRoutes mounts the real middleware and routers with
// two accounts: the founding admin and a member. Every route that changes the
// appliance for everyone refuses the member with 403 and lets the admin
// through, while the read-only routes and account-only deletion stay open.
func TestAdminGate_ApplianceRoutes(t *testing.T) {
	// Handlers the admin reaches resolve the data directory from HOME.
	t.Setenv("HOME", t.TempDir())

	database := dbtest.NewDB(t)
	settings := settingsutil.NewStore(database.Queries)
	ctx := context.Background()
	admin, err := authutil.Setup(ctx, authutil.SetupParams{Database: database, Files: vfstest.NewMemVFS("files"), Username: "admin", AuthKey: dbtest.AuthKey("admin-password"), SaltSecret: dbtest.SaltSecret})
	if err != nil {
		t.Fatalf("authutil.Setup: %v", err)
	}
	hash, err := authutil.HashKey(dbtest.AuthKey("member-password"))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "member", AuthKeyHash: hash}); err != nil {
		t.Fatalf("create member: %v", err)
	}
	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{
		Database: database, Username: "member", Apps: authutil.AllApps(),
	}); err != nil {
		t.Fatalf("grant member apps: %v", err)
	}
	member, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{Username: "member", AuthKey: dbtest.AuthKey("member-password")})
	if err != nil {
		t.Fatalf("login member: %v", err)
	}

	// SSH access and renaming report themselves unavailable, so no admin
	// request here can reach sudo on the machine running the test.
	deps := NewDeps()
	deps.Database = database
	deps.Settings = settings
	deps.Remote = settingspkg.NewManager(settings)
	deps.SSHSystem = system.SSHSystem{
		Unavailable: func() system.Reason { return system.ReasonNotService },
	}
	deps.HostnameSystem = system.HostnameSystem{
		Unavailable: func() system.Reason { return system.ReasonNotService },
		Hostname:    func() (string, error) { return "quark", nil },
	}
	deps.OTASystem = system.OTASystem{
		Unavailable: func(context.Context) system.Reason { return system.ReasonNotService },
	}
	deps.BluetoothBus = system.UnavailableBluetoothBus(system.ReasonNoAdapter)
	gin.SetMode(gin.TestMode)
	engine := gin.New()
	// The graph carries only a database, so a handler the admin reaches may
	// panic on a missing dependency. That still proves it got past the gate.
	engine.Use(gin.CustomRecoveryWithWriter(io.Discard, func(c *gin.Context, _ any) {
		c.AbortWithStatus(http.StatusInternalServerError)
	}))
	policies := serverutil.NewRoutePolicies()
	middleware.Use(engine, deps.MiddlewareConfig(policies))
	setupRouters(engine, nil, deps, policies)
	// Requests leave connected-device records running; they land before the
	// database closes (#2772).
	t.Cleanup(deps.Background.Wait)

	do := func(method, path, token string) int {
		req := httptest.NewRequest(method, path, nil)
		req.Header.Set("Authorization", "Bearer "+token)
		w := httptest.NewRecorder()
		engine.ServeHTTP(w, req)
		return w.Code
	}

	gated := []struct{ method, path string }{
		{http.MethodPost, "/api/v1/storage/devices/usb/serial-1"},
		{http.MethodDelete, "/api/v1/storage/devices/usb/serial-1"},
		{http.MethodPut, "/api/v1/storage/devices/role"},
		{http.MethodPatch, "/api/v1/storage/devices/rename"},
		{http.MethodPost, "/api/v1/storage/devices/snapshot-backup"},
		{http.MethodPost, "/api/v1/storage/devices/snapshot-backup/verify"},
		{http.MethodDelete, "/api/v1/devices/1"},
		// No body, so the admin stops at a 400 and the setting is untouched.
		{http.MethodPut, "/api/v1/settings/access-requests"},
		{http.MethodPut, "/api/v1/settings/theme-color"},
		{http.MethodGet, "/api/v1/settings/custom-domain"},
		{http.MethodPut, "/api/v1/settings/custom-domain"},
		{http.MethodDelete, "/api/v1/settings/custom-domain"},
		// No body, so the admin stops at a 400 and no account is created.
		{http.MethodPost, "/api/v1/admin/users"},
		// Nobody has requested an account, so the admin gets a 404.
		{http.MethodPut, "/api/v1/admin/approve/nobody"},
		{http.MethodPut, "/api/v1/admin/deny/nobody"},
		// No account has that name, so the admin gets a 404.
		{http.MethodPut, "/api/v1/admin/disable/nobody"},
		{http.MethodPut, "/api/v1/admin/enable/nobody"},
		{http.MethodDelete, "/api/v1/admin/users/nobody"},
		{http.MethodGet, "/api/v1/admin/groups"},
		// No body, so the admin stops at a 400 and no group is created.
		{http.MethodPost, "/api/v1/admin/groups"},
		// No group has that id, so the admin gets a 404.
		{http.MethodPut, "/api/v1/admin/groups/999"},
		{http.MethodDelete, "/api/v1/admin/groups/999"},
		{http.MethodPut, "/api/v1/admin/groups/999/members/1"},
		{http.MethodDelete, "/api/v1/admin/groups/999/members/1"},
		// No password in the body, so the admin stops at a 400 after the gate
		// and nothing is deleted.
		{http.MethodDelete, "/api/v1/auth/account?database=true"},
		{http.MethodDelete, "/api/v1/auth/account?files=true"},
		{http.MethodDelete, "/api/v1/auth/account?devices=true"},
		{http.MethodGet, "/api/v1/ssh/status"},
		// No body or no fingerprint, so the admin stops at a 400.
		{http.MethodPut, "/api/v1/ssh/enabled"},
		{http.MethodPost, "/api/v1/ssh/keys"},
		{http.MethodDelete, "/api/v1/ssh/keys"},
		{http.MethodGet, "/api/v1/hostname"},
		// No body, so the admin stops at a 400 and nothing is renamed.
		{http.MethodPut, "/api/v1/hostname"},
		{http.MethodGet, "/api/v1/updates/status"},
		// No body, so the admin stops at a 400 and settings are untouched.
		{http.MethodPut, "/api/v1/updates/settings"},
		// OTASystem reports unavailable, so the admin stops at a 409.
		{http.MethodPost, "/api/v1/updates/check"},
		{http.MethodPost, "/api/v1/updates/restart-device"},
		// The graph has no job queue, so the admin's scan is never queued.
		{http.MethodPost, "/api/v1/music/rescan"},
		// The photo index status names failed files on every device, and
		// pausing the pass is a device-wide setting (#3556).
		{http.MethodGet, "/api/v1/photos/index-status"},
		{http.MethodPost, "/api/v1/photos/index/pause"},
		{http.MethodPost, "/api/v1/photos/index/resume"},
	}
	// Bluetooth reports no adapter, so the admin stops at a 409 or 400 and
	// the radio is never touched (#5465).
	bluetooth := []struct{ method, path string }{
		{http.MethodGet, "/api/v1/system/bluetooth"},
		{http.MethodPost, "/api/v1/system/bluetooth/scan"},
		{http.MethodPost, "/api/v1/system/bluetooth/pair"},
		{http.MethodPost, "/api/v1/system/bluetooth/chime"},
		{http.MethodPost, "/api/v1/system/bluetooth/devices/AA:BB:CC:DD:EE:01/connect"},
		{http.MethodPost, "/api/v1/system/bluetooth/devices/AA:BB:CC:DD:EE:01/disconnect"},
		{http.MethodDelete, "/api/v1/system/bluetooth/devices/AA:BB:CC:DD:EE:01"},
	}
	gated = append(gated, bluetooth...)
	for _, r := range gated {
		if got := do(r.method, r.path, member.SessionToken); got != http.StatusForbidden {
			t.Errorf("member %s %s = %d, want 403", r.method, r.path, got)
		}
		// The member's 403 already proves the route is mounted behind the gate:
		// gin runs group middleware only for a matched route. Past the gate a
		// handler may answer anything, including 404 for a drive that is not
		// attached, so only 401 and 403 mean the admin was refused.
		if got := do(r.method, r.path, admin.SessionToken); got == http.StatusUnauthorized || got == http.StatusForbidden {
			t.Errorf("admin %s %s = %d, want it past the gate", r.method, r.path, got)
		}
	}

	// A display session belongs to the admin, yet never reaches the speaker
	// controls: the kiosk screen is view-only (#5465).
	adminUser, err := database.Queries.GetUserByUsername(ctx, "admin")
	if err != nil {
		t.Fatalf("GetUserByUsername admin: %v", err)
	}
	display, err := authutil.NewDisplaySession(ctx, database.Queries, adminUser.ID)
	if err != nil {
		t.Fatalf("NewDisplaySession: %v", err)
	}
	for _, r := range bluetooth {
		if got := do(r.method, r.path, display); got != http.StatusForbidden {
			t.Errorf("display session %s %s = %d, want 403", r.method, r.path, got)
		}
	}

	open := []struct{ method, path string }{
		{http.MethodGet, "/api/v1/settings/me"},
		{http.MethodGet, "/api/v1/version"},
		{http.MethodGet, "/api/v1/devices"},
		{http.MethodGet, "/api/v1/storage/devices/status"},
		// Anyone who can share needs to know who they can share with.
		{http.MethodGet, "/api/v1/access/principals"},
		// The library lists only what the caller can read.
		{http.MethodGet, "/api/v1/music/status"},
		// Account-only deletion stays self-service; with no password the
		// member's account stays in place.
		{http.MethodDelete, "/api/v1/auth/account?account=true"},
		// Every account has a vault of its own (#3459). The member has none
		// yet, so these list nothing or stop at a 400 or 409.
		{http.MethodGet, "/api/v1/vault/items"},
		{http.MethodPut, "/api/v1/vault/key"},
		{http.MethodPost, "/api/v1/vault/items"},
	}
	for _, r := range open {
		if got := do(r.method, r.path, member.SessionToken); got == http.StatusUnauthorized || got == http.StatusForbidden || got == http.StatusNotFound {
			t.Errorf("member %s %s = %d, want it open to every account", r.method, r.path, got)
		}
	}

	// The public settings answer with no session at all (#2740), and that
	// exemption is the one path: every other route under /settings, the
	// account's own settings included, still wants one.
	anonymous := func(method, path string) int {
		w := httptest.NewRecorder()
		engine.ServeHTTP(w, httptest.NewRequest(method, path, nil))
		return w.Code
	}
	if got := anonymous(http.MethodGet, "/api/v1/settings/public"); got != http.StatusOK {
		t.Errorf("anonymous GET /api/v1/settings/public = %d, want 200", got)
	}
	for _, r := range []struct{ method, path string }{
		{http.MethodGet, "/api/v1/settings/me"},
		{http.MethodPut, "/api/v1/settings/me"},
		{http.MethodPut, "/api/v1/settings/theme-color"},
		{http.MethodGet, "/api/v1/settings/features"},
		{http.MethodGet, "/api/v1/settings/remote-access"},
		{http.MethodGet, "/api/v1/settings/public/"},
		{http.MethodGet, "/api/v1/settings/public/extra"},
		{http.MethodPut, "/api/v1/settings/public"},
	} {
		if got := anonymous(r.method, r.path); got == http.StatusOK {
			t.Errorf("anonymous %s %s = 200, want it refused", r.method, r.path)
		}
	}
	for _, path := range []string{"/api/v1/settings/me", "/api/v1/settings/features"} {
		if got := anonymous(http.MethodGet, path); got != http.StatusUnauthorized {
			t.Errorf("anonymous GET %s = %d, want 401", path, got)
		}
	}
}
