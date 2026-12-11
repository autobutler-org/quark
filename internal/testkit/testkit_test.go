package testkit_test

import (
	"context"
	"database/sql"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

type stubRouter struct {
	routes []*serverutil.Route
}

func (s stubRouter) Routes() []*serverutil.Route { return s.routes }

func TestNewTestEngine_InjectsContextAndRoutes(t *testing.T) {
	deps := deputil.NewDependencies()
	principal := accessutil.Principal{UserID: 42, IsAdmin: true}

	router := stubRouter{routes: []*serverutil.Route{
		serverutil.ApiRoute(http.MethodGet, "/ping", func(c *gin.Context) *serverutil.Response {
			gotDeps, hasDeps := ctxutil.Get[deputil.Dependencies](c, "deps")
			gotPrincipal, hasPrincipal := ctxutil.Get[accessutil.Principal](c, "principal")
			gotUserID, _ := ctxutil.Get[int64](c, "userID")
			gotUsername, _ := ctxutil.Get[string](c, "username")
			gotSessionID, _ := ctxutil.Get[string](c, "sessionID")
			gotSessionToken, _ := ctxutil.Get[string](c, "sessionToken")
			return serverutil.Ok().WithData(map[string]any{
				"hasDeps":      hasDeps && gotDeps != nil,
				"hasPrincipal": hasPrincipal,
				"principalID":  gotPrincipal.UserID,
				"isAdmin":      gotPrincipal.IsAdmin,
				"userID":       gotUserID,
				"username":     gotUsername,
				"sessionID":    gotSessionID,
				"sessionToken": gotSessionToken,
			})
		}),
	}}

	engine := testkit.NewTestEngine(
		testkit.WithDeps(deps),
		testkit.WithPrincipal(principal),
		testkit.WithUser(42, "alice"),
		testkit.WithSession("sid-1", "tok-1"),
		testkit.WithRouter(router),
	)

	w := testkit.DoGet(engine, "/api/v0/ping")
	if w.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200: %s", w.Code, w.Body.String())
	}
	got := testkit.DecodeJSON[map[string]any](t, w)
	if got["hasDeps"] != true || got["hasPrincipal"] != true {
		t.Fatalf("missing deps or principal: %v", got)
	}
	if got["principalID"] != float64(42) || got["isAdmin"] != true {
		t.Errorf("unexpected principal: %v", got)
	}
	if got["userID"] != float64(42) || got["username"] != "alice" {
		t.Errorf("unexpected user context: %v", got)
	}
	if got["sessionID"] != "sid-1" || got["sessionToken"] != "tok-1" {
		t.Errorf("unexpected session context: %v", got)
	}
}

func TestNewTestEngine_DynamicPrincipalAndAdminRoute(t *testing.T) {
	database := dbtest.NewDB(t)
	admin, _ := testkit.CreateAdmin(t, database, "admin", "admin-password", nil)
	member := testkit.CreateUser(t, database, "bob")
	deps := deputil.NewDependencies().WithDatabase(database)

	current := accessutil.Principal{UserID: member.ID}
	adminRouter := stubRouter{routes: []*serverutil.Route{
		serverutil.ApiRoute(http.MethodGet, "/admin-only", func(c *gin.Context) *serverutil.Response {
			return serverutil.Ok().WithData(map[string]bool{"ok": true})
		}),
	}}

	engine := testkit.NewTestEngine(
		testkit.WithDeps(deps),
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return current }),
		testkit.WithMiddleware(func(c *gin.Context) {
			if current.IsAdmin {
				c = ctxutil.With(c, "username", admin.Username)
			} else {
				c = ctxutil.With(c, "username", member.Username)
			}
			c.Next()
		}),
		testkit.WithAdminRouter(deps, adminRouter),
	)

	if w := testkit.DoGet(engine, "/api/v0/admin-only"); w.Code != http.StatusForbidden {
		t.Errorf("member status = %d, want 403", w.Code)
	}
	current = accessutil.Principal{UserID: admin.ID, IsAdmin: true}
	if w := testkit.DoGet(engine, "/api/v0/admin-only"); w.Code != http.StatusOK {
		t.Errorf("admin status = %d, want 200: %s", w.Code, w.Body.String())
	}
}

func TestNewAuthEngine_BearerAndCookieAuth(t *testing.T) {
	testkit.ResetSettings(t)
	database := dbtest.NewDB(t)
	_, setup := testkit.CreateAdmin(t, database, "admin", "secret-pass", nil)
	deps := deputil.NewDependencies().WithDatabase(database)

	router := stubRouter{routes: []*serverutil.Route{
		serverutil.ApiRoute(http.MethodPost, "/whoami", func(c *gin.Context) *serverutil.Response {
			var body map[string]string
			_ = c.ShouldBindJSON(&body)
			username, _ := ctxutil.Get[string](c, "username")
			return serverutil.Ok().WithData(map[string]string{
				"username": username,
				"echo":     body["msg"],
			})
		}),
	}}

	engine := testkit.NewAuthEngine(t, deps, router)

	// Unauthenticated request is rejected by requireAuth.
	if w := testkit.DoJSON(engine, http.MethodPost, "/api/v0/whoami", map[string]string{"msg": "hi"}); w.Code != http.StatusUnauthorized {
		t.Fatalf("unauth status = %d, want 401", w.Code)
	}

	// Bearer token passes requireAuth.
	w := testkit.DoBearer(engine, http.MethodPost, "/api/v0/whoami", setup.SessionToken, map[string]string{"msg": "bearer"})
	if w.Code != http.StatusOK {
		t.Fatalf("bearer status = %d, want 200: %s", w.Code, w.Body.String())
	}
	got := testkit.DecodeJSON[map[string]string](t, w)
	if got["username"] != "admin" || got["echo"] != "bearer" {
		t.Errorf("bearer response = %v", got)
	}

	// Session cookie passes requireAuth.
	w = testkit.DoCookie(engine, http.MethodPost, "/api/v0/whoami", testkit.SessionCookie(setup.SessionToken), `{"msg":"cookie"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("cookie status = %d, want 200: %s", w.Code, w.Body.String())
	}
	got = testkit.DecodeJSON[map[string]string](t, w)
	if got["username"] != "admin" || got["echo"] != "cookie" {
		t.Errorf("cookie response = %v", got)
	}
}

func TestStorageAndRegistryHelpers(t *testing.T) {
	ctx := context.Background()

	temp := testkit.NewTempStorage(t)
	if err := os.WriteFile(filepath.Join(temp.FilesPath, "hello.txt"), []byte("hi"), 0o644); err != nil {
		t.Fatal(err)
	}
	fs, ok := temp.Registry.Get(vfs.FilesNamespace(""))
	if !ok {
		t.Fatal("temp storage did not register internal files namespace")
	}
	rc, err := fs.Open(ctx, "hello.txt")
	if err != nil {
		t.Fatalf("Open temp file: %v", err)
	}
	data, _ := io.ReadAll(rc)
	_ = rc.Close()
	if string(data) != "hi" {
		t.Errorf("temp file content = %q, want %q", data, "hi")
	}

	sys := testkit.NewSystemStorage(t)
	if err := sys.Files.Write(ctx, "sys.txt", strings.NewReader("ok"), vfs.WriteOptions{}); err != nil {
		t.Fatalf("Write system storage: %v", err)
	}
	if _, err := os.Stat(filepath.Join(sys.FilesPath, "sys.txt")); err != nil {
		t.Fatalf("system storage file missing on disk: %v", err)
	}

	reg, mem := testkit.NewMemRegistry(t)
	if _, ok := reg.Get(vfs.FilesNamespace("")); !ok || mem == nil {
		t.Fatal("NewMemRegistry did not register files namespace")
	}
}

func TestUserAccessAndBusHelpers(t *testing.T) {
	database := dbtest.NewDB(t)
	bob := testkit.CreateUserWithAuthKey(t, database, "bob", "bob-pass")
	if bob.ID == 0 || bob.AuthKeyHash == "" {
		t.Fatalf("unexpected user: %+v", bob)
	}

	testkit.GrantPathAccess(t, database, bob.ID, "shared", accessutil.Read)
	grants, err := database.Queries.ListPathAccessForUser(context.Background(), sql.NullInt64{Int64: bob.ID, Valid: true})
	if err != nil {
		t.Fatal(err)
	}
	if len(grants) != 1 || grants[0].RelPath != "shared" {
		t.Fatalf("unexpected grants: %+v", grants)
	}

	bus, events := testkit.NewEventBus(t)
	bus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: "a.txt"})
	select {
	case evt := <-events:
		if evt.Kind != eventbus.EventUpload || evt.Path != "a.txt" {
			t.Errorf("unexpected event: %+v", evt)
		}
	default:
		t.Fatal("expected event on bus channel")
	}

	testkit.ResetSettings(t)
	if err := settingsutil.SetRemoteAccess(true); err != nil {
		t.Fatal(err)
	}
	if !settingsutil.GetRemoteAccess() {
		t.Fatal("expected isolated settings store to persist SetRemoteAccess(true)")
	}
}
