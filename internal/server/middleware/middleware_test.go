package middleware_test

import (
	"bytes"
	"context"
	"database/sql"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/downloadutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
	"github.com/gin-gonic/gin"
)

func newMiddlewareTestDB(t *testing.T) (*sql.DB, db.Querier) {
	t.Helper()
	database := dbtest.NewDB(t)
	return database.Db, database.Queries
}

// newMiddlewareEngine creates a minimal gin engine with the middleware stack
// applied and test routes declaring their own policies.
func newMiddlewareEngine(t *testing.T, cfg middleware.Config) (*gin.Engine, *serverutil.RoutePolicies) {
	t.Helper()
	if cfg.Background == nil {
		cfg.Background = &sync.WaitGroup{}
	}
	if cfg.Policies == nil {
		cfg.Policies = serverutil.NewRoutePolicies()
	}
	gin.SetMode(gin.TestMode)
	engine := gin.New()
	middleware.Use(engine, cfg)
	// The device record outlives the request; it has to land before the
	// test's database closes and its TempDir is removed (#2772).
	t.Cleanup(cfg.Background.Wait)

	ok := func(c *gin.Context) { c.Status(http.StatusOK) }
	api := engine.Group("/api/v0")
	cfg.Policies.RegisterRoute(api, serverutil.NewRoute(http.MethodGet, "/protected", ok))
	// /api/v0/events is the canonical path for ?token= query-param auth (WebSocket).
	cfg.Policies.RegisterRoute(api, serverutil.NewRoute(http.MethodGet, "/events", ok, serverutil.WithQueryToken()))
	// Thumbnails also accept ?token= — Image.network() cannot set headers.
	cfg.Policies.RegisterRoute(api, serverutil.NewRoute(http.MethodGet, "/thumbnails/*filePath", ok, serverutil.WithQueryToken()))
	cfg.Policies.RegisterRoute(api, serverutil.NewRoute(http.MethodGet, "/auth/status", ok, serverutil.WithAuthExempt()))
	engine.GET("/non-api/page", ok)
	return engine, cfg.Policies
}

func doMiddlewareReq(engine *gin.Engine, req *http.Request) *httptest.ResponseRecorder {
	w := httptest.NewRecorder()
	engine.ServeHTTP(w, req)
	return w
}

// TestTrackDevice_BackgroundAwaitsTheRecord shows the connected-device record
// a request leaves behind is owned by deps.Background(): once Wait returns the
// row is written and nothing is left to touch the database (#2772).
func TestTrackDevice_BackgroundAwaitsTheRecord(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	var bg sync.WaitGroup
	engine, _ := newMiddlewareEngine(t, middleware.Config{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}, Background: &bg})

	req := httptest.NewRequest(http.MethodGet, "/api/v0/auth/status", nil)
	req.Header.Set("User-Agent", "track-device-test")
	doMiddlewareReq(engine, req)
	bg.Wait()

	var devices int
	if err := sqlDB.QueryRow(`SELECT COUNT(*) FROM connected_devices WHERE user_agent = 'track-device-test'`).Scan(&devices); err != nil {
		t.Fatal(err)
	}
	if devices != 1 {
		t.Errorf("connected devices after Wait = %d, want 1", devices)
	}
}

// TestTrackDevice_CoalescesWritesPerDevice shows a device's requests inside one
// interval cost one connected_devices write, not one each (#2766), and that
// another device still gets its own row.
func TestTrackDevice_CoalescesWritesPerDevice(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	var bg sync.WaitGroup
	engine, _ := newMiddlewareEngine(t, middleware.Config{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}, Background: &bg})

	for _, ua := range []string{"coalesce-a", "coalesce-a", "coalesce-a", "coalesce-b"} {
		req := httptest.NewRequest(http.MethodGet, "/api/v0/auth/status", nil)
		req.Header.Set("User-Agent", ua)
		doMiddlewareReq(engine, req)
	}
	bg.Wait()

	for ua, want := range map[string]int{"coalesce-a": 1, "coalesce-b": 1} {
		var writes int
		if err := sqlDB.QueryRow(`SELECT request_count FROM connected_devices WHERE user_agent = $1`, ua).Scan(&writes); err != nil {
			t.Fatalf("%s: %v", ua, err)
		}
		if writes != want {
			t.Errorf("%s: connected_devices writes = %d, want %d", ua, writes, want)
		}
	}
}

// TestRequireAuth_NoDatabaseReturns503 verifies that when no database is
// configured, API routes return 503 (fail closed).
func TestRequireAuth_NoDatabaseReturns503(t *testing.T) {
	engine, _ := newMiddlewareEngine(t, middleware.Config{})

	req := httptest.NewRequest(http.MethodGet, "/api/v0/protected", nil)
	w := doMiddlewareReq(engine, req)
	if w.Code != http.StatusServiceUnavailable {
		t.Errorf("expected 503 (no DB), got %d", w.Code)
	}
}

// TestRequireAuth_ExemptPathsPassThrough verifies that setup/login/recover/status
// do not require authentication even with a configured DB.
func TestRequireAuth_ExemptPathsPassThrough(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	engine, _ := newMiddlewareEngine(t, middleware.Config{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}})

	for _, path := range []string{
		"/api/v0/auth/status",
	} {
		req := httptest.NewRequest(http.MethodGet, path, nil)
		w := doMiddlewareReq(engine, req)
		if w.Code == http.StatusUnauthorized {
			t.Errorf("exempt path %q returned 401; should be exempt", path)
		}
	}
}

// TestRequireAuth_NonAPIPathPassesThrough verifies that non-/api/ paths bypass
// auth entirely (e.g. static assets served by the Flutter web app).
func TestRequireAuth_NonAPIPathPassesThrough(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	engine, _ := newMiddlewareEngine(t, middleware.Config{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}})

	req := httptest.NewRequest(http.MethodGet, "/non-api/page", nil)
	w := doMiddlewareReq(engine, req)
	if w.Code == http.StatusUnauthorized {
		t.Errorf("non-API path returned 401; should be exempt from auth")
	}
	if w.Code != http.StatusOK {
		t.Errorf("expected 200, got %d", w.Code)
	}
}

// TestRequireAuth_SetupNotCompletePassesThrough verifies that API routes are
// accessible before setup is complete (the setup wizard must be reachable).
func TestRequireAuth_SetupNotCompletePassesThrough(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	engine, _ := newMiddlewareEngine(t, middleware.Config{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}})

	req := httptest.NewRequest(http.MethodGet, "/api/v0/protected", nil)
	w := doMiddlewareReq(engine, req)
	if w.Code == http.StatusUnauthorized {
		t.Errorf("pre-setup API request returned 401; should be permitted before setup is complete")
	}
}

// TestRequireAuth_UnauthorizedAfterSetup verifies that after setup is complete,
// unauthenticated requests to /api/ routes are rejected with 401.
func TestRequireAuth_UnauthorizedAfterSetup(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	ctx := context.Background()
	_, err := authutil.Setup(ctx, authutil.SetupParams{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}, Files: vfstest.NewMemVFS("files"),
		Username: "admin",
		AuthKey:  dbtest.AuthKey("SecurePass1!"), SaltSecret: dbtest.SaltSecret,
	})
	if err != nil {
		t.Fatalf("Setup: %v", err)
	}

	engine, _ := newMiddlewareEngine(t, middleware.Config{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}})

	req := httptest.NewRequest(http.MethodGet, "/api/v0/protected", nil)
	w := doMiddlewareReq(engine, req)
	if w.Code != http.StatusUnauthorized {
		t.Errorf("expected 401 after setup without auth, got %d", w.Code)
	}
}

// TestRequireAuth_BearerTokenGrantsAccess verifies a valid Bearer token in the
// Authorization header grants access to a protected route.
func TestRequireAuth_BearerTokenGrantsAccess(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	ctx := context.Background()
	result, err := authutil.Setup(ctx, authutil.SetupParams{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}, Files: vfstest.NewMemVFS("files"),
		Username: "admin",
		AuthKey:  dbtest.AuthKey("SecurePass1!"), SaltSecret: dbtest.SaltSecret,
	})
	if err != nil {
		t.Fatalf("Setup: %v", err)
	}

	engine, _ := newMiddlewareEngine(t, middleware.Config{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}})

	req := httptest.NewRequest(http.MethodGet, "/api/v0/protected", nil)
	req.Header.Set("Authorization", "Bearer "+result.SessionToken)
	w := doMiddlewareReq(engine, req)
	if w.Code != http.StatusOK {
		t.Errorf("expected 200 with valid Bearer token, got %d: %s", w.Code, w.Body.String())
	}
}

// TestRequireAuth_CookieGrantsAccess verifies a valid session cookie grants
// access to a protected route.
func TestRequireAuth_CookieGrantsAccess(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	ctx := context.Background()
	result, err := authutil.Setup(ctx, authutil.SetupParams{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}, Files: vfstest.NewMemVFS("files"),
		Username: "admin",
		AuthKey:  dbtest.AuthKey("SecurePass1!"), SaltSecret: dbtest.SaltSecret,
	})
	if err != nil {
		t.Fatalf("Setup: %v", err)
	}

	engine, _ := newMiddlewareEngine(t, middleware.Config{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}})

	req := httptest.NewRequest(http.MethodGet, "/api/v0/protected", nil)
	req.AddCookie(&http.Cookie{Name: "session", Value: result.SessionToken})
	w := doMiddlewareReq(engine, req)
	if w.Code != http.StatusOK {
		t.Errorf("expected 200 with session cookie, got %d", w.Code)
	}
}

// TestRequireAuth_QueryTokenGrantsAccess verifies a valid ?token= query param
// grants access to a protected route.
func TestRequireAuth_QueryTokenGrantsAccess(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	ctx := context.Background()
	result, err := authutil.Setup(ctx, authutil.SetupParams{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}, Files: vfstest.NewMemVFS("files"),
		Username: "admin",
		AuthKey:  dbtest.AuthKey("SecurePass1!"), SaltSecret: dbtest.SaltSecret,
	})
	if err != nil {
		t.Fatalf("Setup: %v", err)
	}

	engine, _ := newMiddlewareEngine(t, middleware.Config{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}})

	req := httptest.NewRequest(http.MethodGet,
		"/api/v0/events?token="+result.SessionToken, nil)
	w := doMiddlewareReq(engine, req)
	if w.Code != http.StatusOK {
		t.Errorf("expected 200 with ?token=, got %d", w.Code)
	}
}

// TestRequireAuth_QueryTokenGrantsThumbnailAccess verifies ?token= auth works
// for the thumbnails endpoint.
func TestRequireAuth_QueryTokenGrantsThumbnailAccess(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	ctx := context.Background()
	result, err := authutil.Setup(ctx, authutil.SetupParams{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}, Files: vfstest.NewMemVFS("files"),
		Username: "admin",
		AuthKey:  dbtest.AuthKey("SecurePass1!"), SaltSecret: dbtest.SaltSecret,
	})
	if err != nil {
		t.Fatalf("Setup: %v", err)
	}

	engine, _ := newMiddlewareEngine(t, middleware.Config{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}})

	req := httptest.NewRequest(http.MethodGet,
		"/api/v0/thumbnails/butler.png?size=sm&token="+result.SessionToken, nil)
	w := doMiddlewareReq(engine, req)
	if w.Code != http.StatusOK {
		t.Errorf("expected 200 for thumbnail with ?token=, got %d", w.Code)
	}
}

// TestRequireAuth_InvalidTokenReturns401 verifies a bogus token is rejected.
func TestRequireAuth_InvalidTokenReturns401(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	ctx := context.Background()
	_, err := authutil.Setup(ctx, authutil.SetupParams{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}, Files: vfstest.NewMemVFS("files"),
		Username: "admin",
		AuthKey:  dbtest.AuthKey("SecurePass1!"), SaltSecret: dbtest.SaltSecret,
	})
	if err != nil {
		t.Fatalf("Setup: %v", err)
	}

	engine, _ := newMiddlewareEngine(t, middleware.Config{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}})

	req := httptest.NewRequest(http.MethodGet, "/api/v0/protected", nil)
	req.Header.Set("Authorization", "Bearer totally-fake-token-that-does-not-exist")
	w := doMiddlewareReq(engine, req)
	if w.Code != http.StatusUnauthorized {
		t.Errorf("expected 401 for invalid token, got %d", w.Code)
	}
}

// TestRequireAuth_DisabledAccountReturns401 verifies a session and a password
// that worked while the account was active stop working once an admin turns
// the account off (#1908).
func TestRequireAuth_DisabledAccountReturns401(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	ctx := context.Background()
	result, err := authutil.Setup(ctx, authutil.SetupParams{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}, Files: vfstest.NewMemVFS("files"),
		Username: "admin",
		AuthKey:  dbtest.AuthKey("SecurePass1!"), SaltSecret: dbtest.SaltSecret,
	})
	if err != nil {
		t.Fatalf("Setup: %v", err)
	}
	engine, _ := newMiddlewareEngine(t, middleware.Config{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}})

	bearer := func() *http.Request {
		req := httptest.NewRequest(http.MethodGet, "/api/v0/protected", nil)
		req.Header.Set("Authorization", "Bearer "+result.SessionToken)
		return req
	}
	basic := func() *http.Request {
		req := httptest.NewRequest(http.MethodGet, "/api/v0/protected", nil)
		req.SetBasicAuth("admin", dbtest.AuthKey("SecurePass1!"))
		return req
	}
	if w := doMiddlewareReq(engine, bearer()); w.Code != http.StatusOK {
		t.Fatalf("active account bearer = %d, want 200", w.Code)
	}

	if _, err := queries.SetUserStatus(ctx, db.SetUserStatusParams{
		Username:   "admin",
		FromStatus: authutil.StatusActive,
		ToStatus:   authutil.StatusDisabled,
	}); err != nil {
		t.Fatalf("SetUserStatus: %v", err)
	}
	for name, req := range map[string]*http.Request{"bearer": bearer(), "basic": basic()} {
		if w := doMiddlewareReq(engine, req); w.Code != http.StatusUnauthorized {
			t.Errorf("disabled account %s = %d, want 401", name, w.Code)
		}
	}
}

// TestRequireAuth_BasicAuthGrantsAccess verifies HTTP Basic Auth works as a
// fallback authentication method, with the auth key as its password.
func TestRequireAuth_BasicAuthGrantsAccess(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	ctx := context.Background()
	_, err := authutil.Setup(ctx, authutil.SetupParams{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}, Files: vfstest.NewMemVFS("files"),
		Username: "admin",
		AuthKey:  dbtest.AuthKey("SecurePass1!"), SaltSecret: dbtest.SaltSecret,
	})
	if err != nil {
		t.Fatalf("Setup: %v", err)
	}

	engine, _ := newMiddlewareEngine(t, middleware.Config{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}})

	req := httptest.NewRequest(http.MethodGet, "/api/v0/protected", nil)
	req.SetBasicAuth("admin", dbtest.AuthKey("SecurePass1!"))
	w := doMiddlewareReq(engine, req)
	if w.Code != http.StatusOK {
		t.Errorf("expected 200 with Basic Auth, got %d", w.Code)
	}

	// The raw password is what an old client sends, so it answers the
	// update-the-app 426, not a 401 that reads as a wrong password (#2430).
	raw := httptest.NewRequest(http.MethodGet, "/api/v0/protected", nil)
	raw.SetBasicAuth("admin", "SecurePass1!")
	w = doMiddlewareReq(engine, raw)
	if w.Code != http.StatusUpgradeRequired || !strings.Contains(w.Body.String(), authutil.ErrAppTooOld.Error()) {
		t.Errorf("Basic Auth with the raw password = %d %s, want 426 with the update-the-app copy", w.Code, w.Body)
	}
	wrong := httptest.NewRequest(http.MethodGet, "/api/v0/protected", nil)
	wrong.SetBasicAuth("admin", dbtest.AuthKey("not-it"))
	if w := doMiddlewareReq(engine, wrong); w.Code != http.StatusUnauthorized {
		t.Errorf("Basic Auth with a wrong key = %d, want 401", w.Code)
	}
}

// TestRequireAuth_SetsUserIDOnContext verifies requireAuth puts the caller's id
// on the gin context as an int64 under "userID", for both the token path and
// the HTTP Basic path. The session-management handlers read it with
// ctxutil.Get[int64](c, "userID"); when the middleware did not set it they
// returned 401 for every authenticated request (#1763). A missing key and a
// wrong type both fail here.
func TestRequireAuth_SetsUserIDOnContext(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	ctx := context.Background()
	result, err := authutil.Setup(ctx, authutil.SetupParams{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}, Files: vfstest.NewMemVFS("files"),
		Username: "admin",
		AuthKey:  dbtest.AuthKey("SecurePass1!"), SaltSecret: dbtest.SaltSecret,
	})
	if err != nil {
		t.Fatalf("Setup: %v", err)
	}
	user, err := queries.GetUserByUsername(ctx, "admin")
	if err != nil {
		t.Fatalf("GetUserByUsername: %v", err)
	}

	var bg sync.WaitGroup
	gin.SetMode(gin.TestMode)
	engine := gin.New()
	middleware.Use(engine, middleware.Config{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}, Background: &bg})
	t.Cleanup(bg.Wait)
	var (
		gotID      int64
		gotOK      bool
		gotUser    string
		gotUserOK  bool
		gotSession string
	)
	engine.GET("/api/v0/protected", func(c *gin.Context) {
		gotID, gotOK = ctxutil.Get[int64](c, "userID")
		gotUser, gotUserOK = ctxutil.Get[string](c, "username")
		gotSession, _ = ctxutil.Get[string](c, "sessionID")
		c.Status(http.StatusOK)
	})

	// A session request names its own session for the session-management
	// handlers (#1663); Basic auth has no session to name.
	sessionID := authutil.SessionID(result.SessionToken)
	for _, tc := range []struct {
		name        string
		prepare     func(*http.Request)
		wantSession string
	}{
		{"bearer token", func(r *http.Request) {
			r.Header.Set("Authorization", "Bearer "+result.SessionToken)
		}, sessionID},
		{"session cookie", func(r *http.Request) {
			r.AddCookie(&http.Cookie{Name: "session", Value: result.SessionToken})
		}, sessionID},
		{"basic auth", func(r *http.Request) {
			r.SetBasicAuth("admin", dbtest.AuthKey("SecurePass1!"))
		}, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			gotID, gotOK, gotUser, gotUserOK, gotSession = 0, false, "", false, ""
			req := httptest.NewRequest(http.MethodGet, "/api/v0/protected", nil)
			tc.prepare(req)
			if w := doMiddlewareReq(engine, req); w.Code != http.StatusOK {
				t.Fatalf("expected 200, got %d: %s", w.Code, w.Body.String())
			}
			if !gotOK {
				t.Fatal(`requireAuth did not set "userID" on the context`)
			}
			if gotID != user.ID {
				t.Errorf("userID = %d, want %d", gotID, user.ID)
			}
			if !gotUserOK || gotUser != "admin" {
				t.Errorf(`username = %q (ok=%v), want "admin"`, gotUser, gotUserOK)
			}
			if gotSession != tc.wantSession {
				t.Errorf("sessionID = %q, want %q", gotSession, tc.wantSession)
			}
		})
	}
}

// TestRequireAuth_SetsPrincipalOnContext verifies requireAuth hands the file
// routes a principal carrying the caller's id and whether they are an admin
// (#1902). Admin status is read on every request, so a demotion takes effect
// on the next one rather than when the session ends.
func TestRequireAuth_SetsPrincipalOnContext(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	ctx := context.Background()
	result, err := authutil.Setup(ctx, authutil.SetupParams{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}, Files: vfstest.NewMemVFS("files"),
		Username: "admin",
		AuthKey:  dbtest.AuthKey("SecurePass1!"), SaltSecret: dbtest.SaltSecret,
	})
	if err != nil {
		t.Fatalf("Setup: %v", err)
	}
	user, err := queries.GetUserByUsername(ctx, "admin")
	if err != nil {
		t.Fatalf("GetUserByUsername: %v", err)
	}

	var bg sync.WaitGroup
	gin.SetMode(gin.TestMode)
	engine := gin.New()
	middleware.Use(engine, middleware.Config{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}, Background: &bg})
	t.Cleanup(bg.Wait)
	var (
		got   accessutil.Principal
		gotOK bool
	)
	engine.GET("/api/v0/protected", func(c *gin.Context) {
		got, gotOK = ctxutil.Get[accessutil.Principal](c, "principal")
		c.Status(http.StatusOK)
	})
	request := func() {
		t.Helper()
		gotOK = false
		req := httptest.NewRequest(http.MethodGet, "/api/v0/protected", nil)
		req.Header.Set("Authorization", "Bearer "+result.SessionToken)
		if w := doMiddlewareReq(engine, req); w.Code != http.StatusOK {
			t.Fatalf("expected 200, got %d: %s", w.Code, w.Body.String())
		}
		if !gotOK {
			t.Fatal(`requireAuth did not set "principal" on the context`)
		}
	}

	request()
	if want := (accessutil.Principal{UserID: user.ID, IsAdmin: true}); got != want {
		t.Errorf("admin principal = %+v, want %+v", got, want)
	}

	if err := queries.SetUserAdmin(ctx, db.SetUserAdminParams{IsAdmin: 0, Username: "admin"}); err != nil {
		t.Fatalf("SetUserAdmin: %v", err)
	}
	request()
	if want := (accessutil.Principal{UserID: user.ID}); got != want {
		t.Errorf("demoted principal = %+v, want %+v", got, want)
	}
}

// TestRequireAuth_DownloadTokenGrantsOneDownload verifies a ?downloadToken=
// authenticates exactly one download of the path it was
// issued for, runs as the user it was issued to, and is refused anywhere else
// (#2226).
func TestRequireAuth_DownloadTokenGrantsOneDownload(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	ctx := context.Background()
	if _, err := authutil.Setup(ctx, authutil.SetupParams{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}, Files: vfstest.NewMemVFS("files"),
		Username: "admin",
		AuthKey:  dbtest.AuthKey("SecurePass1!"), SaltSecret: dbtest.SaltSecret,
	}); err != nil {
		t.Fatalf("Setup: %v", err)
	}
	user, err := queries.GetUserByUsername(ctx, "admin")
	if err != nil {
		t.Fatalf("GetUserByUsername: %v", err)
	}

	tokens := downloadutil.NewTokenStore(downloadutil.NewTokenStoreParams{})
	engine, policies := newMiddlewareEngine(t, middleware.Config{
		Database:       &db.DatabaseSqlc{Db: sqlDB, Queries: queries},
		DownloadTokens: tokens,
	})
	var (
		gotUser     string
		gotViaToken bool
	)
	download := func(c *gin.Context) {
		gotUser, _ = ctxutil.Get[string](c, "username")
		gotViaToken, _ = ctxutil.Get[bool](c, "downloadToken")
		c.Status(http.StatusOK)
	}
	api := engine.Group("/api/v0")
	policies.RegisterRoute(api, serverutil.NewRoute(http.MethodGet, "/files/download", download, serverutil.WithDownloadToken()))
	policies.RegisterRoute(api, serverutil.NewRoute(http.MethodGet, "/files/download-archive-file", download, serverutil.WithDownloadToken()))
	issue := func() string {
		result, err := tokens.IssueToken(downloadutil.IssueTokenParams{
			Username: "admin", UserID: user.ID, FilePath: "users/video.mp4",
		})
		if err != nil {
			t.Fatalf("IssueToken: %v", err)
		}
		return result.Token
	}
	get := func(url string) int {
		return doMiddlewareReq(engine, httptest.NewRequest(http.MethodGet, url, nil)).Code
	}

	url := "/api/v0/files/download?filePath=users/video.mp4&downloadToken=" + issue()
	if code := get(url); code != http.StatusOK {
		t.Fatalf("first download: got %d, want 200", code)
	}
	if gotUser != "admin" || !gotViaToken {
		t.Errorf(`username = %q, downloadToken = %v; want "admin", true`, gotUser, gotViaToken)
	}
	if code := get(url); code != http.StatusUnauthorized {
		t.Errorf("reused token: got %d, want 401", code)
	}
	if code := get("/api/v0/files/download?filePath=users/other.mp4&downloadToken=" + issue()); code != http.StatusUnauthorized {
		t.Errorf("other path: got %d, want 401", code)
	}
	if code := get("/api/v0/files/download-archive-file?filePath=users/video.mp4&entryPath=a.txt&downloadToken=" + issue()); code != http.StatusOK {
		t.Errorf("archive entry: got %d, want 200", code)
	}
	if code := get("/api/v0/protected?downloadToken=" + issue()); code != http.StatusUnauthorized {
		t.Errorf("other route: got %d, want 401", code)
	}
}

// TestRequireAuth_DownloadTokenAuthenticatesASelectionForm verifies the
// selection zip, a POSTed form, takes a download token bound to its selection
// key, once (#4195).
func TestRequireAuth_DownloadTokenAuthenticatesASelectionForm(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	ctx := context.Background()
	if _, err := authutil.Setup(ctx, authutil.SetupParams{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}, Files: vfstest.NewMemVFS("files"),
		Username: "admin",
		AuthKey:  dbtest.AuthKey("SecurePass1!"), SaltSecret: dbtest.SaltSecret,
	}); err != nil {
		t.Fatalf("Setup: %v", err)
	}
	user, err := queries.GetUserByUsername(ctx, "admin")
	if err != nil {
		t.Fatalf("GetUserByUsername: %v", err)
	}
	tokens := downloadutil.NewTokenStore(downloadutil.NewTokenStoreParams{})
	engine, policies := newMiddlewareEngine(t, middleware.Config{
		Database:       &db.DatabaseSqlc{Db: sqlDB, Queries: queries},
		DownloadTokens: tokens,
	})
	var gotViaToken bool
	policies.RegisterRoute(engine.Group("/api/v0"), serverutil.NewRoute(http.MethodPost, "/files/download-selection", func(c *gin.Context) {
		gotViaToken, _ = ctxutil.Get[bool](c, "downloadToken")
		c.Status(http.StatusOK)
	}, serverutil.WithDownloadToken()))
	issued, err := tokens.IssueToken(downloadutil.IssueTokenParams{
		Username: "admin", UserID: user.ID, FilePath: "selection:abc",
	})
	if err != nil {
		t.Fatalf("IssueToken: %v", err)
	}
	post := func(query string) int {
		req := httptest.NewRequest(http.MethodPost, "/api/v0/files/download-selection?"+query, strings.NewReader(`paths=[]`))
		req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		return doMiddlewareReq(engine, req).Code
	}
	if code := post("filePath=selection:other&downloadToken=" + issued.Token); code != http.StatusUnauthorized {
		t.Errorf("another selection: got %d, want 401", code)
	}
	issued, err = tokens.IssueToken(downloadutil.IssueTokenParams{
		Username: "admin", UserID: user.ID, FilePath: "selection:abc",
	})
	if err != nil {
		t.Fatalf("IssueToken: %v", err)
	}
	if code := post("filePath=selection:abc&downloadToken=" + issued.Token); code != http.StatusOK || !gotViaToken {
		t.Errorf("selection download: got %d, downloadToken = %v; want 200, true", code, gotViaToken)
	}
	if code := post("filePath=selection:abc&downloadToken=" + issued.Token); code != http.StatusUnauthorized {
		t.Errorf("reused token: got %d, want 401", code)
	}
}

// TestRequireAuth_DownloadTokenResumesAnInterruptedDownload is #2270: the
// browser loses its connection partway through a file and retries with a
// Range header and the same token. The retry used to get a 401 because the
// first request had spent the token; now it resumes, and the token ends once
// the file has been delivered.
func TestRequireAuth_DownloadTokenResumesAnInterruptedDownload(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	ctx := context.Background()
	if _, err := authutil.Setup(ctx, authutil.SetupParams{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}, Files: vfstest.NewMemVFS("files"),
		Username: "admin",
		AuthKey:  dbtest.AuthKey("SecurePass1!"), SaltSecret: dbtest.SaltSecret,
	}); err != nil {
		t.Fatalf("Setup: %v", err)
	}
	user, err := queries.GetUserByUsername(ctx, "admin")
	if err != nil {
		t.Fatalf("GetUserByUsername: %v", err)
	}

	tokens := downloadutil.NewTokenStore(downloadutil.NewTokenStoreParams{})
	engine, policies := newMiddlewareEngine(t, middleware.Config{
		Database:       &db.DatabaseSqlc{Db: sqlDB, Queries: queries},
		DownloadTokens: tokens,
	})
	content := []byte("0123456789")
	policies.RegisterRoute(engine.Group("/api/v0"), serverutil.NewRoute(http.MethodGet, "/files/download", func(c *gin.Context) {
		if c.GetHeader("Range") == "" {
			c.Header("Accept-Ranges", "bytes")
			c.Header("Content-Length", "10")
			c.Status(http.StatusOK)
			_, _ = c.Writer.Write(content[:4])
			return
		}
		http.ServeContent(c.Writer, c.Request, "video.mp4", time.Time{}, bytes.NewReader(content))
	}, serverutil.WithDownloadToken()))
	issue := func() string {
		result, err := tokens.IssueToken(downloadutil.IssueTokenParams{
			Username: "admin", UserID: user.ID, FilePath: "users/video.mp4",
		})
		if err != nil {
			t.Fatalf("IssueToken: %v", err)
		}
		return result.Token
	}
	get := func(url, rangeHeader string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(http.MethodGet, url, nil)
		if rangeHeader != "" {
			req.Header.Set("Range", rangeHeader)
		}
		return doMiddlewareReq(engine, req)
	}

	url := "/api/v0/files/download?filePath=users/video.mp4&downloadToken=" + issue()
	if w := get(url, ""); w.Code != http.StatusOK {
		t.Fatalf("first request: got %d, want 200", w.Code)
	}
	w := get(url, "bytes=4-")
	if w.Code != http.StatusPartialContent || w.Body.String() != "456789" {
		t.Fatalf("Range retry: got %d %q, want 206 %q", w.Code, w.Body.String(), "456789")
	}
	if w := get(url, "bytes=4-"); w.Code != http.StatusUnauthorized {
		t.Errorf("retry after the file completed: got %d, want 401", w.Code)
	}

	url = "/api/v0/files/download?filePath=users/video.mp4&downloadToken=" + issue()
	if w := get(url, ""); w.Code != http.StatusOK {
		t.Fatalf("first request: got %d, want 200", w.Code)
	}
	// Firefox's Cancel then Retry discards the partial file and asks again
	// with no Range: the download restarts from zero.
	w = get(url, "")
	if w.Code != http.StatusOK || w.Body.String() != "0123" {
		t.Errorf("retry without Range: got %d %q, want 200 %q", w.Code, w.Body.String(), "0123")
	}
}

// TestRequireAuth_DownloadTokenRestartsAnInterruptedZip verifies the handler's
// "downloadInterrupted" mark reaches the token store: a folder zip cut off
// partway keeps its token, so Firefox's plain Retry gets a fresh zip, while a
// zip that completes still ends it.
func TestRequireAuth_DownloadTokenRestartsAnInterruptedZip(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	ctx := context.Background()
	if _, err := authutil.Setup(ctx, authutil.SetupParams{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}, Files: vfstest.NewMemVFS("files"),
		Username: "admin",
		AuthKey:  dbtest.AuthKey("SecurePass1!"), SaltSecret: dbtest.SaltSecret,
	}); err != nil {
		t.Fatalf("Setup: %v", err)
	}
	user, err := queries.GetUserByUsername(ctx, "admin")
	if err != nil {
		t.Fatalf("GetUserByUsername: %v", err)
	}

	tokens := downloadutil.NewTokenStore(downloadutil.NewTokenStoreParams{})
	engine, policies := newMiddlewareEngine(t, middleware.Config{
		Database:       &db.DatabaseSqlc{Db: sqlDB, Queries: queries},
		DownloadTokens: tokens,
	})
	interrupt := true
	policies.RegisterRoute(engine.Group("/api/v0"), serverutil.NewRoute(http.MethodGet, "/files/download", func(c *gin.Context) {
		c.Status(http.StatusOK)
		_, _ = c.Writer.Write([]byte("PK"))
		if interrupt {
			ctxutil.With(c, "downloadInterrupted", true)
		}
	}, serverutil.WithDownloadToken()))
	result, err := tokens.IssueToken(downloadutil.IssueTokenParams{
		Username: "admin", UserID: user.ID, FilePath: "users/big",
	})
	if err != nil {
		t.Fatalf("IssueToken: %v", err)
	}
	get := func() int {
		url := "/api/v0/files/download?filePath=users/big&downloadToken=" + result.Token
		return doMiddlewareReq(engine, httptest.NewRequest(http.MethodGet, url, nil)).Code
	}

	if code := get(); code != http.StatusOK {
		t.Fatalf("first request: got %d, want 200", code)
	}
	interrupt = false
	if code := get(); code != http.StatusOK {
		t.Fatalf("retry after an interrupted zip: got %d, want 200", code)
	}
	if code := get(); code != http.StatusUnauthorized {
		t.Errorf("retry after a complete zip: got %d, want 401", code)
	}
}

// expectUnavailable fails unless w is the 503 the middleware answers when the
// database could not be asked, with nothing of the database's error in it.
func expectUnavailable(t *testing.T, name string, w *httptest.ResponseRecorder) {
	t.Helper()
	if w.Code != http.StatusServiceUnavailable || strings.TrimSpace(w.Body.String()) != `{"error":"service unavailable"}` {
		t.Errorf("%s = %d %s, want 503 service unavailable", name, w.Code, w.Body)
	}
}

// TestRequireAuth_LookupErrorReturns503 is #2858: a session or account lookup
// the database could not answer is a 503, not the 401 an app reads as "signed
// out". A credential the database says is wrong stays a 401, and the session
// works again once the database answers.
func TestRequireAuth_LookupErrorReturns503(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	result, err := authutil.Setup(context.Background(), authutil.SetupParams{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}, Files: vfstest.NewMemVFS("files"),
		Username: "admin",
		AuthKey:  dbtest.AuthKey("SecurePass1!"), SaltSecret: dbtest.SaltSecret,
	})
	if err != nil {
		t.Fatalf("Setup: %v", err)
	}
	var bg sync.WaitGroup
	engine, _ := newMiddlewareEngine(t, middleware.Config{
		Database:   &db.DatabaseSqlc{Db: sqlDB, Queries: queries},
		Background: &bg,
	})

	get := func(prepare func(*http.Request)) *httptest.ResponseRecorder {
		req := httptest.NewRequest(http.MethodGet, "/api/v0/protected", nil)
		prepare(req)
		w := doMiddlewareReq(engine, req)
		// The connected-device record lands before a table is hidden.
		bg.Wait()
		return w
	}
	bearer := func(token string) func(*http.Request) {
		return func(r *http.Request) { r.Header.Set("Authorization", "Bearer "+token) }
	}
	basic := func(password string) func(*http.Request) {
		return func(r *http.Request) { r.SetBasicAuth("admin", password) }
	}
	// A bearer token that names no session beside a cookie that does.
	mixed := func(r *http.Request) {
		bearer("no-such-token")(r)
		r.AddCookie(&http.Cookie{Name: "session", Value: result.SessionToken})
	}

	if w := get(bearer(result.SessionToken)); w.Code != http.StatusOK {
		t.Fatalf("valid session = %d, want 200", w.Code)
	}
	if w := get(bearer("no-such-token")); w.Code != http.StatusUnauthorized {
		t.Errorf("unknown token = %d, want 401", w.Code)
	}
	if w := get(mixed); w.Code != http.StatusOK {
		t.Errorf("unknown bearer beside a valid cookie = %d, want 200", w.Code)
	}

	restore := dbtest.HideTable(t, sqlDB, "sessions")
	expectUnavailable(t, "valid session, failed lookup", get(bearer(result.SessionToken)))
	expectUnavailable(t, "unknown token, failed lookup", get(bearer("no-such-token")))
	expectUnavailable(t, "two credentials, failed lookups", get(mixed))
	// The mixed case: the account lookup still answers, so a session that
	// could not be checked beside a right key signs in, and beside a wrong
	// key it is a 503, not a 401.
	cookieAnd := func(password string) func(*http.Request) {
		return func(r *http.Request) {
			r.AddCookie(&http.Cookie{Name: "session", Value: result.SessionToken})
			basic(password)(r)
		}
	}
	if w := get(cookieAnd(dbtest.AuthKey("SecurePass1!"))); w.Code != http.StatusOK {
		t.Errorf("failed session lookup beside a right key = %d, want 200", w.Code)
	}
	expectUnavailable(t, "failed session lookup beside a wrong key", get(cookieAnd(dbtest.AuthKey("not-it"))))
	restore()
	if w := get(bearer(result.SessionToken)); w.Code != http.StatusOK {
		t.Errorf("the same session once the database answers = %d, want 200", w.Code)
	}

	restore = dbtest.HideTable(t, sqlDB, "users")
	expectUnavailable(t, "Basic auth, failed lookup", get(basic(dbtest.AuthKey("SecurePass1!"))))
	expectUnavailable(t, "Basic auth with a wrong key, failed lookup", get(basic(dbtest.AuthKey("not-it"))))
	// A raw password is refused before any lookup, so it is still a 426.
	if w := get(basic("SecurePass1!")); w.Code != http.StatusUpgradeRequired {
		t.Errorf("raw password while accounts fail = %d, want 426", w.Code)
	}
	restore()
	if w := get(basic(dbtest.AuthKey("SecurePass1!"))); w.Code != http.StatusOK {
		t.Errorf("Basic auth once the database answers = %d, want 200", w.Code)
	}
	if w := get(basic(dbtest.AuthKey("not-it"))); w.Code != http.StatusUnauthorized {
		t.Errorf("Basic auth with a wrong key = %d, want 401", w.Code)
	}
}

// TestRequireAdmin_LookupErrorReturns503 is the same rule for the admin gate
// (#2858): a member is a 403, and a role the database could not report is a
// 503, not a 403 that tells an admin they are not one.
func TestRequireAdmin_LookupErrorReturns503(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	ctx := context.Background()
	database := &db.DatabaseSqlc{Db: sqlDB, Queries: queries}
	if _, err := authutil.Setup(ctx, authutil.SetupParams{Database: database, Files: vfstest.NewMemVFS("files"),
		Username: "admin",
		AuthKey:  dbtest.AuthKey("SecurePass1!"), SaltSecret: dbtest.SaltSecret,
	}); err != nil {
		t.Fatalf("Setup: %v", err)
	}
	if _, err := queries.CreateUser(ctx, db.CreateUserParams{Username: "member"}); err != nil {
		t.Fatalf("CreateUser: %v", err)
	}

	gin.SetMode(gin.TestMode)
	engine := gin.New()
	// Stands in for requireAuth, which is what names the caller.
	engine.Use(func(c *gin.Context) {
		c = ctxutil.With(c, "username", c.Query("as"))
		c.Next()
	})
	engine.GET("/admin", middleware.RequireAdmin(database), func(c *gin.Context) {
		c.Status(http.StatusOK)
	})
	get := func(username string) *httptest.ResponseRecorder {
		return doMiddlewareReq(engine, httptest.NewRequest(http.MethodGet, "/admin?as="+username, nil))
	}

	if w := get("admin"); w.Code != http.StatusOK {
		t.Fatalf("admin = %d, want 200", w.Code)
	}
	if w := get("member"); w.Code != http.StatusForbidden {
		t.Errorf("member = %d, want 403", w.Code)
	}
	if w := get("ghost"); w.Code != http.StatusForbidden {
		t.Errorf("an account that is gone = %d, want 403", w.Code)
	}

	restore := dbtest.HideTable(t, sqlDB, "users")
	expectUnavailable(t, "admin, failed lookup", get("admin"))
	expectUnavailable(t, "member, failed lookup", get("member"))
	restore()
	if w := get("admin"); w.Code != http.StatusOK {
		t.Errorf("admin once the database answers = %d, want 200", w.Code)
	}
}

// TestRequireAuth_BasicAuthLockout verifies the Basic fallback counts wrong
// keys toward the login guard and answers a locked-out address with 429 and
// Retry-After, even for the right key, while a client sending the right key
// on every request is never throttled by the auth rate limiter (#2765).
func TestRequireAuth_BasicAuthLockout(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	database := &db.DatabaseSqlc{Db: sqlDB, Queries: queries}
	if _, err := authutil.Setup(context.Background(), authutil.SetupParams{Database: database, Files: vfstest.NewMemVFS("files"),
		Username: "admin",
		AuthKey:  dbtest.AuthKey("SecurePass1!"), SaltSecret: dbtest.SaltSecret,
	}); err != nil {
		t.Fatalf("Setup: %v", err)
	}
	engine, _ := newMiddlewareEngine(t, middleware.Config{
		Database:   database,
		LoginGuard: ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{PairThreshold: 2, BaseLockout: time.Minute}),
	})
	basic := func(password string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(http.MethodGet, "/api/v0/protected", nil)
		req.SetBasicAuth("admin", dbtest.AuthKey(password))
		return doMiddlewareReq(engine, req)
	}

	for i := range 2 * ratelimitutil.DefaultBurst {
		if w := basic("SecurePass1!"); w.Code != http.StatusOK {
			t.Fatalf("right password, request %d = %d, want 200", i, w.Code)
		}
	}
	for range 2 {
		if w := basic("wrong"); w.Code != http.StatusUnauthorized {
			t.Fatalf("wrong password = %d, want 401", w.Code)
		}
	}
	w := basic("SecurePass1!")
	if w.Code != http.StatusTooManyRequests {
		t.Fatalf("right password while locked out = %d, want 429", w.Code)
	}
	if got := w.Header().Get("Retry-After"); got != "60" {
		t.Errorf("Retry-After = %q, want 60", got)
	}
}

// TestRequireApp_LookupErrorReturns503 verifies that RequireApp returns 403
// when an account lacks a grant (including an admin) and fails closed with 503
// rather than 403 when the grant lookup fails (#4115).
func TestRequireApp_LookupErrorReturns503(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	ctx := context.Background()
	database := &db.DatabaseSqlc{Db: sqlDB, Queries: queries}
	if _, err := authutil.Setup(ctx, authutil.SetupParams{Database: database, Files: vfstest.NewMemVFS("files"),
		Username: "admin",
		AuthKey:  dbtest.AuthKey("SecurePass1!"), SaltSecret: dbtest.SaltSecret,
	}); err != nil {
		t.Fatalf("Setup: %v", err)
	}
	member, err := queries.CreateUser(ctx, db.CreateUserParams{Username: "member"})
	if err != nil {
		t.Fatalf("CreateUser: %v", err)
	}
	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{
		Database: database, Username: "admin", Apps: []string{authutil.AppChat},
	}); err != nil {
		t.Fatalf("SetUserApps(admin): %v", err)
	}
	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{
		Database: database, Username: "member", Apps: []string{authutil.AppFiles},
	}); err != nil {
		t.Fatalf("SetUserApps(member): %v", err)
	}

	adminUser, err := queries.GetUserByUsername(ctx, "admin")
	if err != nil {
		t.Fatalf("GetUserByUsername: %v", err)
	}

	gin.SetMode(gin.TestMode)
	engine := gin.New()
	engine.Use(func(c *gin.Context) {
		switch c.Query("as") {
		case "admin":
			c = ctxutil.With(c, "userID", adminUser.ID)
			c = ctxutil.With(c, "principal", accessutil.Principal{UserID: adminUser.ID, IsAdmin: true})
		case "member":
			c = ctxutil.With(c, "userID", member.ID)
			c = ctxutil.With(c, "principal", accessutil.Principal{UserID: member.ID})
		}
		c.Next()
	})
	engine.GET("/files", middleware.RequireApp(database, authutil.AppFiles), func(c *gin.Context) {
		c.Status(http.StatusOK)
	})
	get := func(as string) *httptest.ResponseRecorder {
		return doMiddlewareReq(engine, httptest.NewRequest(http.MethodGet, "/files?as="+as, nil))
	}

	if w := get("member"); w.Code != http.StatusOK {
		t.Fatalf("granted member = %d %s, want 200", w.Code, w.Body)
	}
	if w := get("admin"); w.Code != http.StatusForbidden || !strings.Contains(w.Body.String(), authutil.ErrAppNotGranted.Error()) {
		t.Fatalf("refused admin = %d %s, want 403 %q", w.Code, w.Body, authutil.ErrAppNotGranted.Error())
	}

	restore := dbtest.HideTable(t, sqlDB, "user_app_grants")
	expectUnavailable(t, "member, failed grant lookup", get("member"))
	expectUnavailable(t, "admin, failed grant lookup", get("admin"))
	restore()

	if w := get("member"); w.Code != http.StatusOK {
		t.Errorf("granted member once database answers = %d, want 200", w.Code)
	}
	if w := get("admin"); w.Code != http.StatusForbidden {
		t.Errorf("refused admin once database answers = %d, want 403", w.Code)
	}
}
