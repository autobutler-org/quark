package testkit_test

import (
	"archive/zip"
	"bytes"
	"context"
	"database/sql"
	"image/color"
	"image/jpeg"
	"image/png"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

type stubRouter struct {
	routes []*serverutil.Route
}

func (s stubRouter) Routes() []*serverutil.Route { return s.routes }

func TestNewTestEngine_InjectsContextAndRoutes(t *testing.T) {
	principal := accessutil.Principal{UserID: 42, IsAdmin: true}

	router := stubRouter{routes: []*serverutil.Route{
		serverutil.ApiRoute(http.MethodGet, "/ping", func(c *gin.Context) *serverutil.Response {
			gotPrincipal, hasPrincipal := ctxutil.Get[accessutil.Principal](c, "principal")
			gotUserID, _ := ctxutil.Get[int64](c, "userID")
			gotUsername, _ := ctxutil.Get[string](c, "username")
			gotSessionID, _ := ctxutil.Get[string](c, "sessionID")
			gotSessionToken, _ := ctxutil.Get[string](c, "sessionToken")
			return serverutil.Ok().WithData(map[string]any{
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
		testkit.WithPrincipal(principal),
		testkit.WithUser(42, "alice"),
		testkit.WithSession("sid-1", "tok-1"),
		testkit.WithRouter(router),
	)

	w := testkit.DoGet(engine, "/api/v1/ping")
	if w.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200: %s", w.Code, w.Body.String())
	}
	got := testkit.DecodeJSON[map[string]any](t, w)
	if got["hasPrincipal"] != true {
		t.Fatalf("missing principal: %v", got)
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

	current := accessutil.Principal{UserID: member.ID}
	adminRouter := stubRouter{routes: []*serverutil.Route{
		serverutil.ApiRoute(http.MethodGet, "/admin-only", func(c *gin.Context) *serverutil.Response {
			return serverutil.Ok().WithData(map[string]bool{"ok": true})
		}),
	}}

	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return current }),
		testkit.WithMiddleware(func(c *gin.Context) {
			if current.IsAdmin {
				c = ctxutil.With(c, "username", admin.Username)
			} else {
				c = ctxutil.With(c, "username", member.Username)
			}
			c.Next()
		}),
		testkit.WithAdminRouter(database, adminRouter),
	)

	if w := testkit.DoGet(engine, "/api/v1/admin-only"); w.Code != http.StatusForbidden {
		t.Errorf("member status = %d, want 403", w.Code)
	}
	current = accessutil.Principal{UserID: admin.ID, IsAdmin: true}
	if w := testkit.DoGet(engine, "/api/v1/admin-only"); w.Code != http.StatusOK {
		t.Errorf("admin status = %d, want 200: %s", w.Code, w.Body.String())
	}
}

func TestNewAuthEngine_BearerAndCookieAuth(t *testing.T) {
	database := dbtest.NewDB(t)
	_, setup := testkit.CreateAdmin(t, database, "admin", "secret-pass", nil)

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

	engine := testkit.NewAuthEngine(t, middleware.Config{Database: database}, router)

	// Unauthenticated request is rejected by requireAuth.
	if w := testkit.DoJSON(engine, http.MethodPost, "/api/v1/whoami", map[string]string{"msg": "hi"}); w.Code != http.StatusUnauthorized {
		t.Fatalf("unauth status = %d, want 401", w.Code)
	}

	// Bearer token passes requireAuth.
	w := testkit.DoBearer(engine, http.MethodPost, "/api/v1/whoami", setup.SessionToken, map[string]string{"msg": "bearer"})
	if w.Code != http.StatusOK {
		t.Fatalf("bearer status = %d, want 200: %s", w.Code, w.Body.String())
	}
	got := testkit.DecodeJSON[map[string]string](t, w)
	if got["username"] != "admin" || got["echo"] != "bearer" {
		t.Errorf("bearer response = %v", got)
	}

	// Session cookie passes requireAuth.
	w = testkit.DoCookie(engine, http.MethodPost, "/api/v1/whoami", testkit.SessionCookie(setup.SessionToken), `{"msg":"cookie"}`)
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

	settings := testkit.NewSettingsStore(t)
	if err := settings.SetRemoteAccess(true); err != nil {
		t.Fatal(err)
	}
	if !settings.GetRemoteAccess() {
		t.Fatal("expected isolated settings store to persist SetRemoteAccess(true)")
	}
}

func TestFixtureHelpers(t *testing.T) {
	jpg := testkit.SolidJPEG(t, 4, 3, nil)
	img, err := jpeg.Decode(bytes.NewReader(jpg))
	if err != nil {
		t.Fatalf("decode jpeg: %v", err)
	}
	if b := img.Bounds(); b.Dx() != 4 || b.Dy() != 3 {
		t.Errorf("jpeg bounds = %v, want 4x3", b)
	}

	wantColor := color.RGBA{R: 12, G: 34, B: 56, A: 255}
	rawPNG := testkit.SolidPNG(t, 2, 5, wantColor)
	pngImg, err := png.Decode(bytes.NewReader(rawPNG))
	if err != nil {
		t.Fatalf("decode png: %v", err)
	}
	if b := pngImg.Bounds(); b.Dx() != 2 || b.Dy() != 5 {
		t.Errorf("png bounds = %v, want 2x5", b)
	}
	if r, g, b, a := pngImg.At(1, 2).RGBA(); uint8(r>>8) != wantColor.R || uint8(g>>8) != wantColor.G || uint8(b>>8) != wantColor.B || uint8(a>>8) != wantColor.A {
		t.Errorf("png pixel = (%d,%d,%d,%d), want %+v", r>>8, g>>8, b>>8, a>>8, wantColor)
	}

	z := testkit.ZipBytes(t, map[string][]byte{
		"b/two.txt": []byte("two"),
		"a.txt":     []byte("one"),
	})
	zr, err := zip.NewReader(bytes.NewReader(z), int64(len(z)))
	if err != nil {
		t.Fatalf("open zip: %v", err)
	}
	if len(zr.File) != 2 || zr.File[0].Name != "a.txt" || zr.File[1].Name != "b/two.txt" {
		t.Fatalf("zip entries = %v, want sorted [a.txt b/two.txt]", zr.File)
	}
	rc, err := zr.File[0].Open()
	if err != nil {
		t.Fatal(err)
	}
	got, _ := io.ReadAll(rc)
	_ = rc.Close()
	if string(got) != "one" {
		t.Errorf("a.txt = %q, want %q", got, "one")
	}

	root := t.TempDir()
	full := testkit.WriteFile(t, root, "nested/dir/file.txt", []byte("payload"))
	disk, err := os.ReadFile(full)
	if err != nil {
		t.Fatalf("read written file: %v", err)
	}
	if string(disk) != "payload" {
		t.Errorf("written file = %q, want %q", disk, "payload")
	}
}

func TestMultipartHelpers(t *testing.T) {
	router := stubRouter{routes: []*serverutil.Route{
		serverutil.ApiRoute(http.MethodPost, "/upload", func(c *gin.Context) *serverutil.Response {
			var filename, content string
			if fh, err := c.FormFile("file"); err == nil {
				filename = fh.Filename
				f, err := fh.Open()
				if err != nil {
					return serverutil.InternalServerError(err)
				}
				defer f.Close()
				b, _ := io.ReadAll(f)
				content = string(b)
			}
			return serverutil.Ok().WithData(map[string]string{
				"auth":     c.GetHeader("Authorization"),
				"filename": filename,
				"content":  content,
				"note":     c.PostForm("note"),
			})
		}),
	}}
	engine := testkit.NewTestEngine(testkit.WithRouter(router))

	w := testkit.DoMultipart(t, engine, http.MethodPost, "/api/v1/upload", "file", "hello.txt", []byte("abc"), map[string]string{"note": "hi"})
	if w.Code != http.StatusOK {
		t.Fatalf("DoMultipart status = %d: %s", w.Code, w.Body.String())
	}
	got := testkit.DecodeJSON[map[string]string](t, w)
	if got["filename"] != "hello.txt" || got["content"] != "abc" || got["note"] != "hi" || got["auth"] != "" {
		t.Errorf("DoMultipart = %v", got)
	}

	w = testkit.DoMultipart(t, engine, http.MethodPost, "/api/v1/upload", "", "", nil, map[string]string{"note": "only-field"})
	if w.Code != http.StatusOK {
		t.Fatalf("DoMultipart fields-only status = %d: %s", w.Code, w.Body.String())
	}
	got = testkit.DecodeJSON[map[string]string](t, w)
	if got["filename"] != "" || got["note"] != "only-field" {
		t.Errorf("DoMultipart fields-only = %v", got)
	}

	w = testkit.DoBearerMultipart(t, engine, http.MethodPost, "/api/v1/upload", "tok-123", "file", "pic.bin", []byte("xyz"), nil)
	if w.Code != http.StatusOK {
		t.Fatalf("DoBearerMultipart status = %d: %s", w.Code, w.Body.String())
	}
	got = testkit.DecodeJSON[map[string]string](t, w)
	if got["auth"] != "Bearer tok-123" || got["filename"] != "pic.bin" || got["content"] != "xyz" {
		t.Errorf("DoBearerMultipart = %v", got)
	}
}

type failingTB struct {
	testing.TB
	failed atomic.Bool
}

func (f *failingTB) Helper() {}
func (f *failingTB) Fatalf(string, ...any) {
	f.failed.Store(true)
}

func TestEventually(t *testing.T) {
	testkit.Eventually(t, 50*time.Millisecond, func() bool { return true })

	var ready atomic.Bool
	go func() {
		time.Sleep(15 * time.Millisecond)
		ready.Store(true)
	}()
	testkit.Eventually(t, time.Second, ready.Load)

	stub := &failingTB{TB: t}
	testkit.Eventually(stub, 20*time.Millisecond, func() bool { return false })
	if !stub.failed.Load() {
		t.Fatal("expected Eventually to fail on timeout")
	}
}
