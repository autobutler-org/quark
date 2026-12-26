package webdav_test

// cspell:ignore webdavs Unspec

import (
	"bytes"
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"slices"
	"sync"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/settings"
	"github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/internal/webdav"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/gin-gonic/gin"
)

type recordingAvahiBus struct {
	mu       sync.Mutex
	hostName string
	failErr  error
	calls    []string
	active   []system.AvahiAddServiceParams
	closed   int
}

type recordingAvahiGroup struct {
	bus      *recordingAvahiBus
	services []system.AvahiAddServiceParams
}

func (b *recordingAvahiBus) NewEntryGroup(context.Context) (system.AvahiEntryGroup, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.calls = append(b.calls, "EntryGroupNew")
	if b.failErr != nil {
		return nil, b.failErr
	}
	return &recordingAvahiGroup{bus: b}, nil
}

func (b *recordingAvahiBus) snapshot() (calls []string, active []system.AvahiAddServiceParams, closed int) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return slices.Clone(b.calls), slices.Clone(b.active), b.closed
}

func (g *recordingAvahiGroup) HostName(context.Context) (string, error) {
	g.bus.mu.Lock()
	defer g.bus.mu.Unlock()
	return g.bus.hostName, nil
}

func (g *recordingAvahiGroup) AlternativeServiceName(_ context.Context, name string) (string, error) {
	return name + " #2", nil
}

func (g *recordingAvahiGroup) AddService(_ context.Context, params system.AvahiAddServiceParams) error {
	g.bus.mu.Lock()
	defer g.bus.mu.Unlock()
	g.bus.calls = append(g.bus.calls, "AddService")
	g.services = append(g.services, params)
	return nil
}

func (g *recordingAvahiGroup) Commit(context.Context) error {
	g.bus.mu.Lock()
	defer g.bus.mu.Unlock()
	g.bus.calls = append(g.bus.calls, "Commit")
	g.bus.active = append(g.bus.active, g.services...)
	return nil
}

func (g *recordingAvahiGroup) Reset(context.Context) error {
	g.bus.mu.Lock()
	defer g.bus.mu.Unlock()
	g.bus.calls = append(g.bus.calls, "Reset")
	g.bus.active = nil
	g.services = nil
	return nil
}

func (g *recordingAvahiGroup) Free(context.Context) error {
	g.bus.mu.Lock()
	defer g.bus.mu.Unlock()
	g.bus.calls = append(g.bus.calls, "Free")
	return nil
}

func (g *recordingAvahiGroup) Close() error {
	g.bus.mu.Lock()
	defer g.bus.mu.Unlock()
	g.bus.calls = append(g.bus.calls, "Close")
	g.bus.closed++
	return nil
}

// TestNetworkDriveToggleAndStartup_DrivesAvahiAdvertiser verifies that:
//  1. Startup with networkDriveEnabled=false in PostgreSQL does not publish _webdavs._tcp.
//  2. PUT /api/v1/settings/network-drive {"enabled":true} publishes _webdavs._tcp
//     (port 443, TXT path=/dav/files/) and opens /dav/files/; duplicate enable is idempotent.
//  3. PUT /api/v1/settings/network-drive {"enabled":false} withdraws the Avahi
//     EntryGroup immediately (Reset + Free + Close) and closes /dav/files/ (404).
//  4. Startup with networkDriveEnabled=true already stored in PostgreSQL publishes
//     _webdavs._tcp automatically when TLS is active, and stays silent when TLS
//     port is 0, in multi-instance mode, or when Avahi is unavailable.
func TestNetworkDriveToggleAndStartup_DrivesAvahiAdvertiser(t *testing.T) {
	gin.SetMode(gin.TestMode)
	ctx := context.Background()

	database := dbtest.NewDB(t)
	storage := testkit.NewTempStorage(t)
	settingsStore := settingsutil.NewStore(database.Queries)

	admin, adminSetup := testkit.CreateAdmin(t, database, "admin", "admin-secret-pw", storage.Files)
	if err := storage.Files.MkdirAll(ctx, "users/"+admin.Username); err != nil {
		t.Fatalf("mkdir admin home: %v", err)
	}
	testkit.GrantPathAccess(t, database, admin.ID, "users/"+admin.Username, accessutil.Owner)

	issued, err := authutil.CreateDevicePassword(ctx, authutil.CreateDevicePasswordParams{
		Queries: database.Queries,
		UserID:  admin.ID,
		Label:   "Linux Desktop",
		Scope:   authutil.ScopeDAVReadWrite,
	})
	if err != nil {
		t.Fatalf("CreateDevicePassword: %v", err)
	}

	bus := &recordingAvahiBus{hostName: "quark"}
	adv := system.NewWebDAVAdvertiser(system.WebDAVAdvertiserParams{
		Bus:      bus,
		TLSPort:  func() int { return 443 },
		Hostname: func() (string, error) { return "quark", nil },
	})
	t.Cleanup(func() { _ = adv.Close() })

	var bg sync.WaitGroup
	t.Cleanup(bg.Wait)

	mountEngine := func(advertiser *system.WebDAVAdvertiser, multiInstance bool) *gin.Engine {
		engine := gin.New()
		policies := serverutil.NewRoutePolicies()
		middleware.Use(engine, middleware.Config{
			Database:   database,
			Background: &bg,
			Policies:   policies,
		})

		davDeps := webdav.Deps{
			Advertiser:  advertiser,
			Background:  &bg,
			Credentials: webdav.NewDevicePasswordVerifier(database.Queries),
			Database:    database,
			Locks:       webdav.NewLockManager(),
			Settings:    settingsStore,
			Storage:     storage.Service,
			VFSRegistry: storage.Registry,
		}
		webdav.Register(engine, davDeps)

		api := engine.Group("/api/v1")
		filesGroup := api.Group("", middleware.RequireApp(database, authutil.AppFiles))
		policies.RegisterRouter(filesGroup, webdav.NewRouter(davDeps))

		adminGroup := api.Group("", middleware.RequireAdmin(database))
		policies.RegisterRouter(adminGroup, settings.NewAdminRouter(settings.Deps{
			Database:               database,
			MultiInstance:          multiInstance,
			NetworkDriveAdvertiser: advertiser,
			Remote:                 settings.NewManager(settingsStore),
			Settings:               settingsStore,
		}))
		return engine
	}

	engine := mountEngine(adv, false)

	// 1. Off by default at startup: zero Avahi D-Bus calls, /dav/files/ returns 404.
	calls, active, _ := bus.snapshot()
	if len(calls) != 0 || len(active) != 0 {
		t.Fatalf("startup with networkDriveEnabled=false ran %v (active=%v), want none", calls, active)
	}

	propfind := func() *httptest.ResponseRecorder {
		req := httptest.NewRequest("PROPFIND", "/dav/files/", nil)
		req.RemoteAddr = "127.0.0.1:54321"
		req.Header.Set("Depth", "0")
		req.SetBasicAuth(admin.Username, issued.Password)
		w := httptest.NewRecorder()
		engine.ServeHTTP(w, req)
		return w
	}
	if w := propfind(); w.Code != http.StatusNotFound {
		t.Fatalf("PROPFIND while disabled = %d, want 404", w.Code)
	}

	toggle := func(eng *gin.Engine, body string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(http.MethodPut, "/api/v1/settings/network-drive", bytes.NewBufferString(body))
		req.Header.Set("Authorization", "Bearer "+adminSetup.SessionToken)
		req.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		eng.ServeHTTP(w, req)
		return w
	}

	// 2. Admin enables Network drive: publishes _webdavs._tcp and opens /dav/files/.
	if w := toggle(engine, `{"enabled":true}`); w.Code != http.StatusOK {
		t.Fatalf("PUT enabled=true = %d: %s", w.Code, w.Body.String())
	}
	calls, active, _ = bus.snapshot()
	if !slices.Equal(calls, []string{"EntryGroupNew", "AddService", "Commit"}) {
		t.Fatalf("Avahi calls after enable = %v, want [EntryGroupNew AddService Commit]", calls)
	}
	if len(active) != 1 || active[0].Type != system.WebDAVAvahiServiceType || active[0].Port != 443 ||
		len(active[0].TXT) != 1 || string(active[0].TXT[0]) != system.WebDAVAvahiTXTPath {
		t.Fatalf("active Avahi service = %+v, want _webdavs._tcp port 443 TXT %q", active, system.WebDAVAvahiTXTPath)
	}
	if w := propfind(); w.Code != http.StatusMultiStatus {
		t.Fatalf("PROPFIND while enabled = %d, want 207", w.Code)
	}

	// Duplicate PUT enabled=true is idempotent.
	if w := toggle(engine, `{"enabled":true}`); w.Code != http.StatusOK {
		t.Fatalf("duplicate PUT enabled=true = %d", w.Code)
	}
	if callsAfterDup, _, _ := bus.snapshot(); !slices.Equal(callsAfterDup, calls) {
		t.Fatalf("duplicate enable made extra Avahi calls: %v", callsAfterDup)
	}

	// 3. Admin disables Network drive: immediately withdraws _webdavs._tcp and closes /dav/files/.
	if w := toggle(engine, `{"enabled":false}`); w.Code != http.StatusOK {
		t.Fatalf("PUT enabled=false = %d: %s", w.Code, w.Body.String())
	}
	calls, active, closed := bus.snapshot()
	if !slices.Equal(calls, []string{"EntryGroupNew", "AddService", "Commit", "Reset", "Free", "Close"}) {
		t.Fatalf("Avahi calls after disable = %v", calls)
	}
	if len(active) != 0 || closed != 1 {
		t.Fatalf("after disable active=%v closed=%d, want empty active and closed=1", active, closed)
	}
	if w := propfind(); w.Code != http.StatusNotFound {
		t.Fatalf("PROPFIND after disable = %d, want 404", w.Code)
	}

	// 4. Startup sync when networkDriveEnabled=true is already persisted in DB:
	if err := settingsStore.SetNetworkDriveEnabled(true); err != nil {
		t.Fatalf("SetNetworkDriveEnabled(true): %v", err)
	}

	// 4a. Plain-HTTP dev mode (TLSPort == 0) never publishes at startup.
	plainBus := &recordingAvahiBus{hostName: "quark"}
	plainAdv := system.NewWebDAVAdvertiser(system.WebDAVAdvertiserParams{
		Bus:     plainBus,
		TLSPort: func() int { return 0 },
	})
	_ = mountEngine(plainAdv, false)
	if c, a, _ := plainBus.snapshot(); len(c) != 0 || len(a) != 0 {
		t.Fatalf("plain-HTTP startup published Avahi: calls=%v active=%v", c, a)
	}

	// 4b. Multi-instance mode never publishes at startup or on toggle.
	miBus := &recordingAvahiBus{hostName: "quark"}
	miAdv := system.NewWebDAVAdvertiser(system.WebDAVAdvertiserParams{
		Bus:           miBus,
		MultiInstance: true,
		TLSPort:       func() int { return 443 },
	})
	miEngine := mountEngine(miAdv, true)
	if w := toggle(miEngine, `{"enabled":true}`); w.Code != http.StatusOK {
		t.Fatalf("multi-instance PUT enabled=true = %d", w.Code)
	}
	if c, a, _ := miBus.snapshot(); len(c) != 0 || len(a) != 0 {
		t.Fatalf("multi-instance published Avahi: calls=%v active=%v", c, a)
	}

	// 4c. TLS startup with networkDriveEnabled=true publishes automatically, and
	// Close() withdraws on shutdown.
	bootBus := &recordingAvahiBus{hostName: "quark"}
	bootAdv := system.NewWebDAVAdvertiser(system.WebDAVAdvertiserParams{
		Bus:     bootBus,
		TLSPort: func() int { return 8443 },
	})
	_ = mountEngine(bootAdv, false)
	_, bootActive, _ := bootBus.snapshot()
	if len(bootActive) != 1 || bootActive[0].Port != 8443 {
		t.Fatalf("startup sync active = %+v, want port 8443", bootActive)
	}
	if err := bootAdv.Close(); err != nil {
		t.Fatalf("bootAdv.Close: %v", err)
	}
	if _, afterClose, bootClosed := bootBus.snapshot(); len(afterClose) != 0 || bootClosed != 1 {
		t.Fatalf("after Close active=%v closed=%d, want empty and closed=1", afterClose, bootClosed)
	}

	// 4d. Unavailable D-Bus / Avahi never fails startup or PUT /api/v1/settings/network-drive.
	brokenBus := &recordingAvahiBus{failErr: errors.New("dbus unavailable")}
	brokenAdv := system.NewWebDAVAdvertiser(system.WebDAVAdvertiserParams{
		Bus:     brokenBus,
		TLSPort: func() int { return 443 },
	})
	brokenEngine := mountEngine(brokenAdv, false)
	if w := toggle(brokenEngine, `{"enabled":false}`); w.Code != http.StatusOK {
		t.Fatalf("toggle false with unavailable D-Bus = %d", w.Code)
	}
	if w := toggle(brokenEngine, `{"enabled":true}`); w.Code != http.StatusOK {
		t.Fatalf("toggle true with unavailable D-Bus = %d", w.Code)
	}
}
