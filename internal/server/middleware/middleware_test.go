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

func setupAdmin(t *testing.T, sqlDB *sql.DB, queries db.Querier) (*authutil.SetupResult, db.User) {
	t.Helper()
	ctx := context.Background()
	result, err := authutil.Setup(ctx, authutil.SetupParams{
		Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}, Files: vfstest.NewMemVFS("files"),
		Username: "admin", AuthKey: dbtest.AuthKey("SecurePass1!"), SaltSecret: dbtest.SaltSecret,
	})
	if err != nil {
		t.Fatalf("Setup: %v", err)
	}
	user, err := queries.GetUserByUsername(ctx, "admin")
	if err != nil {
		t.Fatalf("GetUserByUsername: %v", err)
	}
	return result, user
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
	api := engine.Group("/api/v1")
	cfg.Policies.RegisterRoute(api, serverutil.NewRoute(http.MethodGet, "/protected", ok))
	// /api/v1/events is the canonical path for ?token= query-param auth (WebSocket).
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

// TestTrackDevice verifies the connected-device record is awaited via
// deps.Background() (#2772) and coalesced per device inside one interval (#2766).
func TestTrackDevice(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	var bg sync.WaitGroup
	engine, _ := newMiddlewareEngine(t, middleware.Config{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}, Background: &bg})

	t.Run("background awaits the record", func(t *testing.T) {
		req := httptest.NewRequest(http.MethodGet, "/api/v1/auth/status", nil)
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
	})

	t.Run("coalesces writes per device", func(t *testing.T) {
		for _, ua := range []string{"coalesce-a", "coalesce-a", "coalesce-a", "coalesce-b"} {
			req := httptest.NewRequest(http.MethodGet, "/api/v1/auth/status", nil)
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
	})
}

// TestRequireAuth_NoDatabaseReturns503 verifies that when no database is
// configured, API routes return 503 (fail closed).
func TestRequireAuth_NoDatabaseReturns503(t *testing.T) {
	engine, _ := newMiddlewareEngine(t, middleware.Config{})

	req := httptest.NewRequest(http.MethodGet, "/api/v1/protected", nil)
	w := doMiddlewareReq(engine, req)
	if w.Code != http.StatusServiceUnavailable {
		t.Errorf("expected 503 (no DB), got %d", w.Code)
	}
}

// TestRequireAuth_PreSetup verifies non-API paths and pre-setup API routes
// pass through without requiring authentication.
func TestRequireAuth_PreSetup(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	engine, _ := newMiddlewareEngine(t, middleware.Config{Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries}})

	for _, tc := range []struct {
		name string
		path string
	}{
		{"non-API path passes through", "/non-api/page"},
		{"setup not complete passes through", "/api/v1/protected"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			w := doMiddlewareReq(engine, httptest.NewRequest(http.MethodGet, tc.path, nil))
			if w.Code == http.StatusUnauthorized {
				t.Errorf("%s returned 401; should be permitted", tc.path)
			}
			if w.Code != http.StatusOK {
				t.Errorf("expected 200, got %d", w.Code)
			}
		})
	}
}

// TestRequireAuth_CredentialsAndContext checks credential paths, exempt routes,
// unauthenticated 401, context keys (#1763, #1663), and Basic auth lockout (#2765)
// against one configured database.
func TestRequireAuth_CredentialsAndContext(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	database := &db.DatabaseSqlc{Db: sqlDB, Queries: queries}
	result, user := setupAdmin(t, sqlDB, queries)

	engine, _ := newMiddlewareEngine(t, middleware.Config{Database: database})

	t.Run("credentials", func(t *testing.T) {
		cases := []struct {
			name     string
			path     string
			prepare  func(*http.Request)
			wantCode int
			wantBody string
		}{
			{
				name:     "unauthorized after setup",
				path:     "/api/v1/protected",
				wantCode: http.StatusUnauthorized,
			},
			{
				name:     "exempt path without credentials",
				path:     "/api/v1/auth/status",
				wantCode: http.StatusOK,
			},
			{
				name:     "bearer token",
				path:     "/api/v1/protected",
				prepare:  func(r *http.Request) { r.Header.Set("Authorization", "Bearer "+result.SessionToken) },
				wantCode: http.StatusOK,
			},
			{
				name:     "session cookie",
				path:     "/api/v1/protected",
				prepare:  func(r *http.Request) { r.AddCookie(&http.Cookie{Name: "session", Value: result.SessionToken}) },
				wantCode: http.StatusOK,
			},
			{
				name:     "query token on events",
				path:     "/api/v1/events?token=" + result.SessionToken,
				wantCode: http.StatusOK,
			},
			{
				name:     "query token on thumbnails",
				path:     "/api/v1/thumbnails/butler.png?size=sm&token=" + result.SessionToken,
				wantCode: http.StatusOK,
			},
			{
				name:     "invalid bearer token",
				path:     "/api/v1/protected",
				prepare:  func(r *http.Request) { r.Header.Set("Authorization", "Bearer totally-fake-token-that-does-not-exist") },
				wantCode: http.StatusUnauthorized,
			},
			{
				name:     "basic auth with auth key",
				path:     "/api/v1/protected",
				prepare:  func(r *http.Request) { r.SetBasicAuth("admin", dbtest.AuthKey("SecurePass1!")) },
				wantCode: http.StatusOK,
			},
			{
				name:     "basic auth with raw password returns 426",
				path:     "/api/v1/protected",
				prepare:  func(r *http.Request) { r.SetBasicAuth("admin", "SecurePass1!") },
				wantCode: http.StatusUpgradeRequired,
				wantBody: authutil.ErrAppTooOld.Error(),
			},
			{
				name:     "basic auth with wrong key",
				path:     "/api/v1/protected",
				prepare:  func(r *http.Request) { r.SetBasicAuth("admin", dbtest.AuthKey("not-it")) },
				wantCode: http.StatusUnauthorized,
			},
		}
		for _, tc := range cases {
			t.Run(tc.name, func(t *testing.T) {
				req := httptest.NewRequest(http.MethodGet, tc.path, nil)
				if tc.prepare != nil {
					tc.prepare(req)
				}
				w := doMiddlewareReq(engine, req)
				if w.Code != tc.wantCode {
					t.Errorf("status = %d, want %d: %s", w.Code, tc.wantCode, w.Body.String())
				}
				if tc.wantBody != "" && !strings.Contains(w.Body.String(), tc.wantBody) {
					t.Errorf("body = %q, want substring %q", w.Body.String(), tc.wantBody)
				}
			})
		}
	})

	t.Run("sets userID on context", func(t *testing.T) {
		var bg sync.WaitGroup
		gin.SetMode(gin.TestMode)
		ctxEngine := gin.New()
		middleware.Use(ctxEngine, middleware.Config{Database: database, Background: &bg})
		t.Cleanup(bg.Wait)
		var (
			gotID      int64
			gotOK      bool
			gotUser    string
			gotUserOK  bool
			gotSession string
		)
		ctxEngine.GET("/api/v1/protected", func(c *gin.Context) {
			gotID, gotOK = ctxutil.Get[int64](c, "userID")
			gotUser, gotUserOK = ctxutil.Get[string](c, "username")
			gotSession, _ = ctxutil.Get[string](c, "sessionID")
			c.Status(http.StatusOK)
		})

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
				req := httptest.NewRequest(http.MethodGet, "/api/v1/protected", nil)
				tc.prepare(req)
				if w := doMiddlewareReq(ctxEngine, req); w.Code != http.StatusOK {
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
	})

	t.Run("basic auth lockout", func(t *testing.T) {
		lockEngine, _ := newMiddlewareEngine(t, middleware.Config{
			Database:   database,
			LoginGuard: ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{PairThreshold: 2, BaseLockout: time.Minute}),
		})
		basic := func(password string) *httptest.ResponseRecorder {
			req := httptest.NewRequest(http.MethodGet, "/api/v1/protected", nil)
			req.SetBasicAuth("admin", dbtest.AuthKey(password))
			return doMiddlewareReq(lockEngine, req)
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
	})
}

// TestRequireAuth_AccountStateChanges checks that admin demotion updates the
// request principal immediately (#1902) and disabling an account invalidates
// both session and Basic credentials (#1908).
func TestRequireAuth_AccountStateChanges(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	ctx := context.Background()
	database := &db.DatabaseSqlc{Db: sqlDB, Queries: queries}
	result, user := setupAdmin(t, sqlDB, queries)

	var bg sync.WaitGroup
	gin.SetMode(gin.TestMode)
	engine := gin.New()
	middleware.Use(engine, middleware.Config{Database: database, Background: &bg})
	t.Cleanup(bg.Wait)
	var (
		got   accessutil.Principal
		gotOK bool
	)
	engine.GET("/api/v1/protected", func(c *gin.Context) {
		got, gotOK = ctxutil.Get[accessutil.Principal](c, "principal")
		c.Status(http.StatusOK)
	})
	bearer := func() *http.Request {
		req := httptest.NewRequest(http.MethodGet, "/api/v1/protected", nil)
		req.Header.Set("Authorization", "Bearer "+result.SessionToken)
		return req
	}
	basic := func() *http.Request {
		req := httptest.NewRequest(http.MethodGet, "/api/v1/protected", nil)
		req.SetBasicAuth("admin", dbtest.AuthKey("SecurePass1!"))
		return req
	}

	t.Run("sets principal and reflects demotion", func(t *testing.T) {
		request := func() {
			t.Helper()
			gotOK = false
			if w := doMiddlewareReq(engine, bearer()); w.Code != http.StatusOK {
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
	})

	t.Run("disabled account returns 401", func(t *testing.T) {
		if w := doMiddlewareReq(engine, bearer()); w.Code != http.StatusOK {
			t.Fatalf("active account bearer = %d, want 200", w.Code)
		}
		if _, err := queries.SetUserStatus(ctx, db.SetUserStatusParams{
			Username: "admin", FromStatus: authutil.StatusActive, ToStatus: authutil.StatusDisabled,
		}); err != nil {
			t.Fatalf("SetUserStatus: %v", err)
		}
		for name, req := range map[string]*http.Request{"bearer": bearer(), "basic": basic()} {
			if w := doMiddlewareReq(engine, req); w.Code != http.StatusUnauthorized {
				t.Errorf("disabled account %s = %d, want 401", name, w.Code)
			}
		}
	})
}

// TestRequireAuth_DownloadTokens verifies single-use, selection-form, range-resume,
// and interrupted-zip download token behavior (#2226, #4195, #2270) over one DB.
func TestRequireAuth_DownloadTokens(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	database := &db.DatabaseSqlc{Db: sqlDB, Queries: queries}
	_, user := setupAdmin(t, sqlDB, queries)

	newStore := func() (*downloadutil.TokenStore, func(string) string) {
		tokens := downloadutil.NewTokenStore(downloadutil.NewTokenStoreParams{})
		issue := func(filePath string) string {
			result, err := tokens.IssueToken(downloadutil.IssueTokenParams{
				Username: "admin", UserID: user.ID, FilePath: filePath,
			})
			if err != nil {
				t.Fatalf("IssueToken: %v", err)
			}
			return result.Token
		}
		return tokens, issue
	}

	t.Run("grants one download", func(t *testing.T) {
		tokens, issue := newStore()
		engine, policies := newMiddlewareEngine(t, middleware.Config{Database: database, DownloadTokens: tokens})
		var (
			gotUser     string
			gotViaToken bool
		)
		download := func(c *gin.Context) {
			gotUser, _ = ctxutil.Get[string](c, "username")
			gotViaToken, _ = ctxutil.Get[bool](c, "downloadToken")
			c.Status(http.StatusOK)
		}
		api := engine.Group("/api/v1")
		policies.RegisterRoute(api, serverutil.NewRoute(http.MethodGet, "/files/download", download, serverutil.WithDownloadToken()))
		policies.RegisterRoute(api, serverutil.NewRoute(http.MethodGet, "/files/download-archive-file", download, serverutil.WithDownloadToken()))
		get := func(url string) int {
			return doMiddlewareReq(engine, httptest.NewRequest(http.MethodGet, url, nil)).Code
		}

		url := "/api/v1/files/download?filePath=users/video.mp4&downloadToken=" + issue("users/video.mp4")
		if code := get(url); code != http.StatusOK {
			t.Fatalf("first download: got %d, want 200", code)
		}
		if gotUser != "admin" || !gotViaToken {
			t.Errorf(`username = %q, downloadToken = %v; want "admin", true`, gotUser, gotViaToken)
		}
		if code := get(url); code != http.StatusUnauthorized {
			t.Errorf("reused token: got %d, want 401", code)
		}
		if code := get("/api/v1/files/download?filePath=users/other.mp4&downloadToken=" + issue("users/video.mp4")); code != http.StatusUnauthorized {
			t.Errorf("other path: got %d, want 401", code)
		}
		if code := get("/api/v1/files/download-archive-file?filePath=users/video.mp4&entryPath=a.txt&downloadToken=" + issue("users/video.mp4")); code != http.StatusOK {
			t.Errorf("archive entry: got %d, want 200", code)
		}
		if code := get("/api/v1/protected?downloadToken=" + issue("users/video.mp4")); code != http.StatusUnauthorized {
			t.Errorf("other route: got %d, want 401", code)
		}
	})

	t.Run("authenticates a selection form", func(t *testing.T) {
		tokens, issue := newStore()
		engine, policies := newMiddlewareEngine(t, middleware.Config{Database: database, DownloadTokens: tokens})
		var gotViaToken bool
		policies.RegisterRoute(engine.Group("/api/v1"), serverutil.NewRoute(http.MethodPost, "/files/download-selection", func(c *gin.Context) {
			gotViaToken, _ = ctxutil.Get[bool](c, "downloadToken")
			c.Status(http.StatusOK)
		}, serverutil.WithDownloadToken()))
		post := func(query string) int {
			req := httptest.NewRequest(http.MethodPost, "/api/v1/files/download-selection?"+query, strings.NewReader(`paths=[]`))
			req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
			return doMiddlewareReq(engine, req).Code
		}
		if code := post("filePath=selection:other&downloadToken=" + issue("selection:abc")); code != http.StatusUnauthorized {
			t.Errorf("another selection: got %d, want 401", code)
		}
		tok := issue("selection:abc")
		if code := post("filePath=selection:abc&downloadToken=" + tok); code != http.StatusOK || !gotViaToken {
			t.Errorf("selection download: got %d, downloadToken = %v; want 200, true", code, gotViaToken)
		}
		if code := post("filePath=selection:abc&downloadToken=" + tok); code != http.StatusUnauthorized {
			t.Errorf("reused token: got %d, want 401", code)
		}
	})

	t.Run("resumes an interrupted download", func(t *testing.T) {
		tokens, issue := newStore()
		engine, policies := newMiddlewareEngine(t, middleware.Config{Database: database, DownloadTokens: tokens})
		content := []byte("0123456789")
		policies.RegisterRoute(engine.Group("/api/v1"), serverutil.NewRoute(http.MethodGet, "/files/download", func(c *gin.Context) {
			if c.GetHeader("Range") == "" {
				c.Header("Accept-Ranges", "bytes")
				c.Header("Content-Length", "10")
				c.Status(http.StatusOK)
				_, _ = c.Writer.Write(content[:4])
				return
			}
			http.ServeContent(c.Writer, c.Request, "video.mp4", time.Time{}, bytes.NewReader(content))
		}, serverutil.WithDownloadToken()))
		get := func(url, rangeHeader string) *httptest.ResponseRecorder {
			req := httptest.NewRequest(http.MethodGet, url, nil)
			if rangeHeader != "" {
				req.Header.Set("Range", rangeHeader)
			}
			return doMiddlewareReq(engine, req)
		}

		url := "/api/v1/files/download?filePath=users/video.mp4&downloadToken=" + issue("users/video.mp4")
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

		url = "/api/v1/files/download?filePath=users/video.mp4&downloadToken=" + issue("users/video.mp4")
		if w := get(url, ""); w.Code != http.StatusOK {
			t.Fatalf("first request: got %d, want 200", w.Code)
		}
		w = get(url, "")
		if w.Code != http.StatusOK || w.Body.String() != "0123" {
			t.Errorf("retry without Range: got %d %q, want 200 %q", w.Code, w.Body.String(), "0123")
		}
	})

	t.Run("restarts an interrupted zip", func(t *testing.T) {
		tokens, issue := newStore()
		engine, policies := newMiddlewareEngine(t, middleware.Config{Database: database, DownloadTokens: tokens})
		interrupt := true
		policies.RegisterRoute(engine.Group("/api/v1"), serverutil.NewRoute(http.MethodGet, "/files/download", func(c *gin.Context) {
			c.Status(http.StatusOK)
			_, _ = c.Writer.Write([]byte("PK"))
			if interrupt {
				ctxutil.With(c, "downloadInterrupted", true)
			}
		}, serverutil.WithDownloadToken()))
		tok := issue("users/big")
		get := func() int {
			url := "/api/v1/files/download?filePath=users/big&downloadToken=" + tok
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
	})
}

// expectUnavailable fails unless w is the 503 the middleware answers when the
// database could not be asked, with nothing of the database's error in it.
func expectUnavailable(t *testing.T, name string, w *httptest.ResponseRecorder) {
	t.Helper()
	if w.Code != http.StatusServiceUnavailable || strings.TrimSpace(w.Body.String()) != `{"error":"service unavailable"}` {
		t.Errorf("%s = %d %s, want 503 service unavailable", name, w.Code, w.Body)
	}
}

// TestLookupErrorReturns503 checks that auth, admin, and app-grant lookup
// failures fail closed with 503 instead of 401/403 (#2858, #4115).
func TestLookupErrorReturns503(t *testing.T) {
	sqlDB, queries := newMiddlewareTestDB(t)
	ctx := context.Background()
	database := &db.DatabaseSqlc{Db: sqlDB, Queries: queries}
	result, adminUser := setupAdmin(t, sqlDB, queries)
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

	t.Run("requireAuth", func(t *testing.T) {
		var bg sync.WaitGroup
		engine, _ := newMiddlewareEngine(t, middleware.Config{Database: database, Background: &bg})
		get := func(prepare func(*http.Request)) *httptest.ResponseRecorder {
			req := httptest.NewRequest(http.MethodGet, "/api/v1/protected", nil)
			prepare(req)
			w := doMiddlewareReq(engine, req)
			bg.Wait()
			return w
		}
		bearer := func(token string) func(*http.Request) {
			return func(r *http.Request) { r.Header.Set("Authorization", "Bearer "+token) }
		}
		basic := func(password string) func(*http.Request) {
			return func(r *http.Request) { r.SetBasicAuth("admin", password) }
		}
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
	})

	t.Run("requireAdmin", func(t *testing.T) {
		gin.SetMode(gin.TestMode)
		engine := gin.New()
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
	})

	t.Run("requireApp", func(t *testing.T) {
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
	})
}
