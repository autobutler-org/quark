// Package testkit holds shared HTTP, storage, and account fixtures for
// backend handler tests.
package testkit

import (
	"context"
	"database/sql"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
	"github.com/gin-gonic/gin"
)

// EngineOption configures a Gin engine built by NewTestEngine.
type EngineOption func(*engineConfig)

// WithPrincipal injects a fixed access principal on every request.
func WithPrincipal(principal accessutil.Principal) EngineOption {
	return func(cfg *engineConfig) {
		p := principal
		cfg.principalFn = func(*gin.Context) accessutil.Principal { return p }
	}
}

// WithSystemPrincipal injects accessutil.System on every request.
func WithSystemPrincipal() EngineOption {
	return WithPrincipal(accessutil.System)
}

// WithPrincipalFunc resolves the access principal dynamically per request.
func WithPrincipalFunc(fn func(*gin.Context) accessutil.Principal) EngineOption {
	return func(cfg *engineConfig) { cfg.principalFn = fn }
}

// WithUser injects "userID" (when non-zero) and "username" (when non-empty) on
// every request.
func WithUser(userID int64, username string) EngineOption {
	return func(cfg *engineConfig) {
		cfg.userID = userID
		cfg.username = username
	}
}

// WithSession injects "sessionID" and "sessionToken" (when non-empty) on every
// request.
func WithSession(sessionID, sessionToken string) EngineOption {
	return func(cfg *engineConfig) {
		cfg.sessionID = sessionID
		cfg.sessionToken = sessionToken
	}
}

// WithMiddleware appends custom Gin middleware before route registration.
func WithMiddleware(mw ...gin.HandlerFunc) EngineOption {
	return func(cfg *engineConfig) { cfg.middleware = append(cfg.middleware, mw...) }
}

// WithRouter mounts one or more routers under /api/v1.
func WithRouter(routers ...serverutil.Router) EngineOption {
	return func(cfg *engineConfig) { cfg.routers = append(cfg.routers, routers...) }
}

// WithAdminRouter mounts one or more routers under /api/v1 behind
// middleware.RequireAdmin(database).
func WithAdminRouter(database *db.DatabaseSqlc, routers ...serverutil.Router) EngineOption {
	return func(cfg *engineConfig) {
		cfg.adminRouters = append(cfg.adminRouters, adminRouterMount{database: database, routers: routers})
	}
}

// NewTestEngine creates a Gin test engine with optional context injection,
// custom middleware, and /api/v1 routers.
func NewTestEngine(opts ...EngineOption) *gin.Engine {
	var cfg engineConfig
	for _, opt := range opts {
		if opt != nil {
			opt(&cfg)
		}
	}

	gin.SetMode(gin.TestMode)
	engine := gin.New()
	if cfg.hasContextInjection() {
		engine.Use(func(c *gin.Context) {
			if cfg.principalFn != nil {
				c = ctxutil.With(c, "principal", cfg.principalFn(c))
			}
			if cfg.userID != 0 {
				c = ctxutil.With(c, "userID", cfg.userID)
			}
			if cfg.username != "" {
				c = ctxutil.With(c, "username", cfg.username)
			}
			if cfg.sessionID != "" {
				c = ctxutil.With(c, "sessionID", cfg.sessionID)
			}
			if cfg.sessionToken != "" {
				c = ctxutil.With(c, "sessionToken", cfg.sessionToken)
			}
			c.Next()
		})
	}
	if len(cfg.middleware) > 0 {
		engine.Use(cfg.middleware...)
	}

	group := engine.Group("/api/v1")
	for _, r := range cfg.routers {
		serverutil.RegisterRouterWithGroup(group, r)
	}
	for _, admin := range cfg.adminRouters {
		adminGroup := group.Group("", middleware.RequireAdmin(admin.database))
		for _, r := range admin.routers {
			serverutil.RegisterRouterWithGroup(adminGroup, r)
		}
	}
	return engine
}

// NewAuthEngine creates a Gin test engine wired with the full production
// middleware stack (middleware.Use), route-attached policies, and cleanup to
// drain background tasks before the test's temp directory and database close.
func NewAuthEngine(t testing.TB, cfg middleware.Config, routers ...serverutil.Router) *gin.Engine {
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
	t.Cleanup(cfg.Background.Wait)
	group := engine.Group("/api/v1")
	for _, r := range routers {
		cfg.Policies.RegisterRouter(group, r)
	}
	return engine
}

// NewServer starts an httptest.Server for engine and closes it on test cleanup.
func NewServer(t testing.TB, engine *gin.Engine) *httptest.Server {
	t.Helper()
	srv := httptest.NewServer(engine)
	t.Cleanup(srv.Close)
	return srv
}

// StaticDetector implements storageutil.Detector with a fixed device list.
type StaticDetector struct {
	Devices []storageutil.Device
}

// DetectDevices returns a shallow copy of the configured devices.
func (d StaticDetector) DetectDevices() ([]storageutil.Device, error) {
	out := make([]storageutil.Device, len(d.Devices))
	copy(out, d.Devices)
	return out, nil
}

// Storage holds a temporary storage service, its VFS registry, and the on-disk
// files root for tests that exercise StorageServiceVFS.
type Storage struct {
	MountPoint string
	DataDir    string
	FilesPath  string
	Service    *storageutil.StorageService
	Registry   vfs.Registry
	Files      *vfs.StorageServiceVFS
}

// NewTempStorage creates an isolated internal storage device rooted in a
// temporary directory, with the internal files namespace registered (and any
// extra devices synced into the VFS registry).
func NewTempStorage(t testing.TB, extra ...storageutil.Device) Storage {
	t.Helper()
	mountPoint := t.TempDir()
	dataDir := filepath.Join(mountPoint, "quark", "data")
	filesPath := filepath.Join(dataDir, "files")
	if err := os.MkdirAll(filesPath, 0o755); err != nil {
		t.Fatalf("testkit: create files dir: %v", err)
	}

	devices := make([]storageutil.Device, 0, 1+len(extra))
	devices = append(devices, storageutil.Device{
		Name:       "Test Device",
		MountPoint: mountPoint,
		IsInternal: true,
	})
	devices = append(devices, extra...)

	svc := storageutil.NewStorageService(StaticDetector{Devices: devices})
	files := vfs.NewStorageServiceVFS(svc, vfs.FilesNamespace(""))
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, files); err != nil {
		t.Fatalf("testkit: register files namespace: %v", err)
	}
	if len(extra) > 0 {
		if _, err := vfs.SyncDeviceNamespaces(vfs.SyncDeviceNamespacesParams{Registry: registry, Storage: svc}); err != nil {
			t.Fatalf("testkit: sync device namespaces: %v", err)
		}
	}
	return Storage{
		MountPoint: mountPoint,
		DataDir:    dataDir,
		FilesPath:  filesPath,
		Service:    svc,
		Registry:   registry,
		Files:      files,
	}
}

// NewSystemStorage redirects HOME to a temporary directory and wires an
// internal device at "/" whose files live under that temp HOME.
func NewSystemStorage(t testing.TB) Storage {
	t.Helper()
	t.Setenv("HOME", t.TempDir())
	t.Setenv(storageutil.DataDirEnvVar, "")
	t.Setenv(storageutil.StateDirEnvVar, "")
	dataDir := storageutil.GetDataDir()
	filesPath := filepath.Join(dataDir, "files")
	if err := os.MkdirAll(filesPath, 0o755); err != nil {
		t.Fatalf("testkit: create system files dir: %v", err)
	}

	svc := storageutil.NewStorageService(StaticDetector{
		Devices: []storageutil.Device{{Name: "Internal", MountPoint: "/", IsInternal: true}},
	})
	files := vfs.NewStorageServiceVFS(svc, vfs.FilesNamespace(""))
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, files); err != nil {
		t.Fatalf("testkit: register system files namespace: %v", err)
	}
	return Storage{
		MountPoint: "/",
		DataDir:    dataDir,
		FilesPath:  filesPath,
		Service:    svc,
		Registry:   registry,
		Files:      files,
	}
}

// NewMemRegistry creates a VFS registry with an in-memory internal files
// namespace.
func NewMemRegistry(t testing.TB) (vfs.Registry, *vfstest.MemVFS) {
	t.Helper()
	mem := vfstest.NewMemVFS("files")
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, mem); err != nil {
		t.Fatalf("testkit: register mem files namespace: %v", err)
	}
	return registry, mem
}

// NewSettingsStore creates an isolated database-backed settingsutil.Store for tests.
func NewSettingsStore(t testing.TB) *settingsutil.Store {
	t.Helper()
	return settingsutil.NewStore(dbtest.NewDB(t).Queries)
}

func grantDefaultApps(t testing.TB, database *db.DatabaseSqlc, username string) {
	t.Helper()
	if _, err := authutil.ResetUserApps(context.Background(), database, username); err != nil {
		t.Fatalf("testkit: grant default apps to %q: %v", username, err)
	}
}

// CreateUser inserts a user with placeholder password hashes that follows the
// default apps, every app unless a test set them.
func CreateUser(t testing.TB, database *db.DatabaseSqlc, username string) db.User {
	t.Helper()
	user, err := database.Queries.CreateUser(context.Background(), db.CreateUserParams{
		Username:           username,
		PasswordHash:       "h",
		RecoveryPhraseHash: "r",
	})
	if err != nil {
		t.Fatalf("testkit: create user %q: %v", username, err)
	}
	grantDefaultApps(t, database, username)
	return user
}

// CreateUserWithAuthKey inserts a user whose auth key hash is derived from
// password via dbtest.AuthKey and all default app grants.
func CreateUserWithAuthKey(t testing.TB, database *db.DatabaseSqlc, username, password string) db.User {
	t.Helper()
	hash, err := authutil.HashKey(dbtest.AuthKey(password))
	if err != nil {
		t.Fatalf("testkit: hash key for %q: %v", username, err)
	}
	user, err := database.Queries.CreateUser(context.Background(), db.CreateUserParams{
		Username:           username,
		AuthKeyHash:        hash,
		RecoveryPhraseHash: "r",
	})
	if err != nil {
		t.Fatalf("testkit: create user %q: %v", username, err)
	}
	grantDefaultApps(t, database, username)
	return user
}

// CreateAdmin runs authutil.Setup to create the founding admin account and
// returns both the user record and the setup result (including SessionToken).
// When files is nil, an in-memory files namespace is used.
func CreateAdmin(t testing.TB, database *db.DatabaseSqlc, username, password string, files vfs.VFS) (db.User, *authutil.SetupResult) {
	t.Helper()
	if files == nil {
		files = vfstest.NewMemVFS("files")
	}
	ctx := context.Background()
	setup, err := authutil.Setup(ctx, authutil.SetupParams{
		Database:   database,
		Files:      files,
		Username:   username,
		AuthKey:    dbtest.AuthKey(password),
		SaltSecret: dbtest.SaltSecret,
	})
	if err != nil {
		t.Fatalf("testkit: setup admin %q: %v", username, err)
	}
	user, err := database.Queries.GetUserByUsername(ctx, username)
	if err != nil {
		t.Fatalf("testkit: fetch admin %q: %v", username, err)
	}
	return user, setup
}

// GrantPathAccess grants userID the given access level on relPath.
func GrantPathAccess(t testing.TB, database *db.DatabaseSqlc, userID int64, relPath string, level accessutil.Level) {
	t.Helper()
	if err := database.Queries.SetUserPathAccess(context.Background(), db.SetUserPathAccessParams{
		RelPath: accessutil.Canonical(relPath),
		UserID:  sql.NullInt64{Int64: userID, Valid: true},
		Level:   level.String(),
	}); err != nil {
		t.Fatalf("testkit: grant %s on %q to user %d: %v", level, relPath, userID, err)
	}
}

// NewEventBus creates a fresh event bus subscribed for the duration of the test.
func NewEventBus(t testing.TB) (*eventbus.Bus, <-chan eventbus.Event) {
	t.Helper()
	bus := eventbus.New()
	events, unsubscribe := bus.Subscribe("test")
	t.Cleanup(unsubscribe)
	return bus, events
}

// DoRequest sends an HTTP request to engine with an optional Content-Type header.
func DoRequest(engine *gin.Engine, method, path string, body io.Reader, contentType string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, path, body)
	if contentType != "" {
		req.Header.Set("Content-Type", contentType)
	}
	w := httptest.NewRecorder()
	engine.ServeHTTP(w, req)
	return w
}

// DoGet sends a GET request to engine.
func DoGet(engine *gin.Engine, path string) *httptest.ResponseRecorder {
	return DoRequest(engine, http.MethodGet, path, nil, "")
}

// DoJSON sends a request with an optional JSON payload. body may be nil, a
// string, a []byte, or any value marshaled with encoding/json.
func DoJSON(engine *gin.Engine, method, path string, body any) *httptest.ResponseRecorder {
	req := buildJSONRequest(method, path, body)
	w := httptest.NewRecorder()
	engine.ServeHTTP(w, req)
	return w
}

// DoBearer sends a JSON request authenticated with a Bearer token.
func DoBearer(engine *gin.Engine, method, path, token string, body any) *httptest.ResponseRecorder {
	req := buildJSONRequest(method, path, body)
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	w := httptest.NewRecorder()
	engine.ServeHTTP(w, req)
	return w
}

// DoCookie sends a JSON request carrying cookie.
func DoCookie(engine *gin.Engine, method, path string, cookie *http.Cookie, body any) *httptest.ResponseRecorder {
	req := buildJSONRequest(method, path, body)
	if cookie != nil {
		req.AddCookie(cookie)
	}
	w := httptest.NewRecorder()
	engine.ServeHTTP(w, req)
	return w
}

// SessionCookie builds the HTTP session cookie read by requireAuth.
func SessionCookie(token string) *http.Cookie {
	return &http.Cookie{Name: "session", Value: token}
}

// DecodeJSON decodes w's JSON body into T and fails the test on error.
func DecodeJSON[T any](t testing.TB, w *httptest.ResponseRecorder) T {
	t.Helper()
	var out T
	if err := json.Unmarshal(w.Body.Bytes(), &out); err != nil {
		t.Fatalf("testkit: decode %q: %v", w.Body.String(), err)
	}
	return out
}

// Serve sends a prebuilt *http.Request against engine and returns the recorder.
func Serve(engine *gin.Engine, req *http.Request) *httptest.ResponseRecorder {
	w := httptest.NewRecorder()
	engine.ServeHTTP(w, req)
	return w
}
