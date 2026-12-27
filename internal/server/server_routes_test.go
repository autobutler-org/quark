package server

import (
	"bytes"
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/tlsutil"
	"github.com/gin-gonic/gin"
)

const loginPath = "/api/v1/auth/login"

// newLoginEngine builds the production engine with the middleware stack and a
// stub login handler, so the rate limiter sees the client IP the real server
// would.
func newLoginEngine(t *testing.T) *gin.Engine {
	t.Helper()
	gin.SetMode(gin.TestMode)
	engine, err := newEngine()
	if err != nil {
		t.Fatalf("newEngine: %v", err)
	}
	policies := serverutil.NewRoutePolicies()
	middleware.Use(engine, NewDeps().MiddlewareConfig(policies))
	policies.RegisterRoute(engine.Group("/api/v1"), serverutil.NewRoute(
		http.MethodPost, "/auth/login",
		func(c *gin.Context) { c.Status(http.StatusOK) },
		serverutil.WithAuthExempt(),
		serverutil.WithAuthRateLimit(),
	))
	return engine
}

func login(engine *gin.Engine, remoteAddr, forwardedFor string) int {
	req := httptest.NewRequest(http.MethodPost, loginPath, nil)
	req.RemoteAddr = remoteAddr
	if forwardedFor != "" {
		req.Header.Set("X-Forwarded-For", forwardedFor)
	}
	w := httptest.NewRecorder()
	engine.ServeHTTP(w, req)
	return w.Code
}

// hammerUntilLimited sends up to 50 logins and reports whether any came back
// 429. The auth limiter's burst is 10, so a single bucket trips well inside 50.
func hammerUntilLimited(engine *gin.Engine, remoteAddr string, forwardedFor func(i int) string) bool {
	for i := range 50 {
		if login(engine, remoteAddr, forwardedFor(i)) == http.StatusTooManyRequests {
			return true
		}
	}
	return false
}

// TestLoginRateLimit_SpoofedForwardedForFromRemotePeer verifies that a client
// connecting from a non-loopback address cannot dodge the login limit by
// sending a fresh X-Forwarded-For on every attempt: the header is ignored and
// every attempt counts against the peer's own bucket.
func TestLoginRateLimit_SpoofedForwardedForFromRemotePeer(t *testing.T) {
	t.Setenv("QUARK_TRUSTED_PROXIES", "")
	engine := newLoginEngine(t)

	limited := hammerUntilLimited(engine, "203.0.113.7:40000", func(i int) string {
		return fmt.Sprintf("198.51.100.%d", i)
	})
	if !limited {
		t.Fatal("rotating X-Forwarded-For from 203.0.113.7 never hit 429; the header bypassed the rate limit")
	}
}

// TestLoginRateLimit_ForwardedForFromLoopbackProxy verifies that a request
// arriving from loopback — the tsnet remote-access proxy — is attributed to
// the forwarded client, so one tailnet peer exhausting its bucket does not
// lock out another.
func TestLoginRateLimit_ForwardedForFromLoopbackProxy(t *testing.T) {
	t.Setenv("QUARK_TRUSTED_PROXIES", "")
	engine := newLoginEngine(t)

	limited := hammerUntilLimited(engine, "127.0.0.1:40000", func(int) string {
		return "100.64.0.1"
	})
	if !limited {
		t.Fatal("repeated logins forwarded for 100.64.0.1 never hit 429")
	}
	if code := login(engine, "127.0.0.1:40000", "100.64.0.2"); code == http.StatusTooManyRequests {
		t.Fatal("a second tailnet peer was rate limited by the first peer's attempts")
	}
}

// TestLoginRateLimit_TrustedProxiesOverride verifies that QUARK_TRUSTED_PROXIES
// replaces the loopback default: a peer inside the configured range is trusted
// to forward, and loopback no longer is.
func TestLoginRateLimit_TrustedProxiesOverride(t *testing.T) {
	t.Setenv("QUARK_TRUSTED_PROXIES", "10.0.0.0/8")
	engine := newLoginEngine(t)

	limited := hammerUntilLimited(engine, "10.1.2.3:40000", func(int) string {
		return "203.0.113.7"
	})
	if !limited {
		t.Fatal("repeated logins forwarded for 203.0.113.7 never hit 429")
	}
	if code := login(engine, "10.1.2.3:40000", "203.0.113.8"); code == http.StatusTooManyRequests {
		t.Fatal("a second client behind the trusted ingress was rate limited by the first")
	}

	spoofed := hammerUntilLimited(engine, "127.0.0.1:40000", func(i int) string {
		return fmt.Sprintf("198.51.100.%d", i)
	})
	if !spoofed {
		t.Fatal("loopback was still trusted to forward after QUARK_TRUSTED_PROXIES replaced the default")
	}
}

// TestNewEngine_InvalidTrustedProxies verifies that a bad QUARK_TRUSTED_PROXIES
// fails startup instead of silently trusting nothing or everything.
func TestNewEngine_InvalidTrustedProxies(t *testing.T) {
	t.Setenv("QUARK_TRUSTED_PROXIES", "10.0.0.0/8,not-an-ip")
	gin.SetMode(gin.TestMode)
	if _, err := newEngine(); err == nil {
		t.Fatal("newEngine accepted QUARK_TRUSTED_PROXIES=10.0.0.0/8,not-an-ip")
	}
}

// TestAccessLog_RedactsQueryToken verifies that a session token passed as
// ?token= — which the media, download and event-stream routes accept — never
// reaches the access log, while the rest of the request line still does
// (#2152).
func TestAccessLog_RedactsQueryToken(t *testing.T) {
	var logged bytes.Buffer
	prior := gin.DefaultWriter
	gin.DefaultWriter = &logged
	t.Cleanup(func() { gin.DefaultWriter = prior })

	gin.SetMode(gin.TestMode)
	engine, err := newEngine()
	if err != nil {
		t.Fatalf("newEngine: %v", err)
	}
	engine.GET("/api/v1/videos/stream", func(c *gin.Context) { c.Status(http.StatusOK) })

	req := httptest.NewRequest(http.MethodGet, "/api/v1/videos/stream?filePath=clip.mp4&token=live-session-token", nil)
	engine.ServeHTTP(httptest.NewRecorder(), req)

	line := logged.String()
	if strings.Contains(line, "live-session-token") {
		t.Fatalf("access log carries the session token: %q", line)
	}
	if !strings.Contains(line, "/api/v1/videos/stream?filePath=clip.mp4&token=REDACTED") {
		t.Fatalf("access log lost the request line: %q", line)
	}
}

// mountUsbDevice implements the UsbDevice calls the mount-monitor tests make;
// any other call panics on the nil embedded interface.
type mountUsbDevice struct {
	storageutil.UsbDevice
	serial, mountPath, path string
}

func (d mountUsbDevice) GetSerial() string    { return d.serial }
func (d mountUsbDevice) GetMountPath() string { return d.mountPath }
func (d mountUsbDevice) GetPath() string      { return d.path }

// TestMountedUsbSerials checks the set watchUsbDevices compares across
// hotplug events: a pulled drive leaves it, so the VFS device namespaces
// re-sync (#2639).
func TestMountedUsbSerials(t *testing.T) {
	got := mountedUsbSerials([]storageutil.UsbDevice{
		mountUsbDevice{serial: "A", mountPath: "/mnt/a"},
		mountUsbDevice{serial: "B"},
		mountUsbDevice{mountPath: "/mnt/no-serial"},
	})
	if len(got) != 1 || !got["A"] {
		t.Errorf("mountedUsbSerials = %v, want only A", got)
	}
}

// TestUsbAutoMounter_FailureWaitsForAnotherAppearance verifies that an
// unmountable drive is tried once while it remains connected. Removing and
// reconnecting it starts a new appearance and permits one more attempt
// (#3433).
func TestUsbAutoMounter_FailureWaitsForAnotherAppearance(t *testing.T) {
	device := mountUsbDevice{serial: "A", path: "/sys/bus/usb/devices/1-1"}
	calls := 0
	mounter := newUsbAutoMounter(func(storageutil.UsbDevice) (*storageutil.AutoMountResult, error) {
		calls++
		return nil, fmt.Errorf("mount failed")
	})

	for range 3 {
		outcomes := mounter.mount([]storageutil.UsbDevice{device})
		if len(outcomes) > 1 {
			t.Fatalf("one poll returned %d mount outcomes, want at most one", len(outcomes))
		}
	}
	if calls != 1 {
		t.Fatalf("mount calls while device remained connected = %d, want 1", calls)
	}

	mounter.mount(nil)
	mounter.mount([]storageutil.UsbDevice{device})
	if calls != 2 {
		t.Fatalf("mount calls after reconnect = %d, want 2", calls)
	}
}

func TestUsbAutoMounter_DeviceIdentityChangeAllowsAnotherAttempt(t *testing.T) {
	calls := 0
	mounter := newUsbAutoMounter(func(storageutil.UsbDevice) (*storageutil.AutoMountResult, error) {
		calls++
		return nil, fmt.Errorf("mount failed")
	})

	mounter.mount([]storageutil.UsbDevice{mountUsbDevice{serial: "A", path: "/org/freedesktop/UDisks2/drives/drive1"}})
	mounter.mount([]storageutil.UsbDevice{mountUsbDevice{serial: "A", path: "/org/freedesktop/UDisks2/drives/drive2"}})
	if calls != 2 {
		t.Fatalf("mount calls after identity change = %d, want 2", calls)
	}
}

func TestWatchUsbDevicesWith_InitialScanAndHotplugEvents(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	events := make(chan storageutil.UsbWatchEvent, 4)
	var mountedSerials []string
	invalidations := 0

	initialDrive := mountUsbDevice{serial: "BOOT1", path: "/org/freedesktop/UDisks2/drives/boot1"}
	hotplugDrive := mountUsbDevice{serial: "HOT2", path: "/org/freedesktop/UDisks2/drives/hot2"}

	// Queue hotplug add followed by unplug of both drives, then close channel.
	events <- storageutil.UsbWatchEvent{
		Kind: storageutil.UsbEventAdded,
		Devices: []storageutil.UsbDevice{
			mountUsbDevice{serial: "BOOT1", path: initialDrive.path, mountPath: "/media/quark/BOOT1"},
			hotplugDrive,
		},
	}
	events <- storageutil.UsbWatchEvent{
		Kind:    storageutil.UsbEventRemoved,
		Devices: []storageutil.UsbDevice{},
	}
	close(events)

	watchUsbDevicesWith(
		ctx,
		func() ([]storageutil.UsbDevice, error) {
			return []storageutil.UsbDevice{initialDrive}, nil
		},
		events,
		func(dev storageutil.UsbDevice) (*storageutil.AutoMountResult, error) {
			mountedSerials = append(mountedSerials, dev.GetSerial())
			return &storageutil.AutoMountResult{
				Serial:          dev.GetSerial(),
				MountTargetPath: "/media/quark/" + dev.GetSerial(),
			}, nil
		},
		func() {
			invalidations++
		},
	)

	if len(mountedSerials) != 2 || mountedSerials[0] != "BOOT1" || mountedSerials[1] != "HOT2" {
		t.Fatalf("mountedSerials = %v, want [BOOT1 HOT2]", mountedSerials)
	}
	// Expect 3 invalidations: startup auto-mount, hotplug auto-mount, and unplug removal.
	if invalidations != 3 {
		t.Fatalf("invalidations = %d, want 3", invalidations)
	}
}

func TestWatchUsbDevicesWith_NilEventsExitsCleanly(t *testing.T) {
	invalidations := 0
	watchUsbDevicesWith(
		context.Background(),
		func() ([]storageutil.UsbDevice, error) { return nil, nil },
		nil,
		func(storageutil.UsbDevice) (*storageutil.AutoMountResult, error) {
			t.Fatal("mountDevice should not be called when no devices exist")
			return nil, nil
		},
		func() { invalidations++ },
	)
	if invalidations != 0 {
		t.Fatalf("invalidations = %d, want 0", invalidations)
	}
}

// TestStartupProbeHandlerAndSwap verifies that the startup handler answers 200
// on /api/v1/health/live and 503 on /api/v1/health/ready until the full router
// is swapped in (#2970).
func TestStartupProbeHandlerAndSwap(t *testing.T) {
	h := newSwappableHandler(startupProbeHandler())

	do := func(method, path string) *httptest.ResponseRecorder {
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, httptest.NewRequest(method, path, nil))
		return rec
	}

	if rec := do(http.MethodGet, "/api/v1/health/live"); rec.Code != http.StatusOK {
		t.Fatalf("startup /health/live = %d, want 200", rec.Code)
	}
	if rec := do(http.MethodGet, "/api/v1/health/ready"); rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("startup /health/ready = %d, want 503", rec.Code)
	}
	if rec := do(http.MethodGet, "/api/v1/files"); rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("startup /files = %d, want 503", rec.Code)
	}

	h.Swap(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(`{"status":"ok"}`))
	}))

	if rec := do(http.MethodGet, "/api/v1/health/ready"); rec.Code != http.StatusOK {
		t.Fatalf("swapped /health/ready = %d, want 200", rec.Code)
	}
}

// TestFramePageIsMountedAheadOfTheWebApp checks the server answers /frame with the slideshow page (#3021), not with the
// web app's index.html fallback, which would show the Flutter client on a screen too weak to run it.
func TestFramePageIsMountedAheadOfTheWebApp(t *testing.T) {
	gin.SetMode(gin.TestMode)
	engine := gin.New()
	if err := setupStaticRoutes(engine); err != nil {
		t.Fatal(err)
	}
	for _, target := range []string{"/frame", "/frame/"} {
		rec := httptest.NewRecorder()
		engine.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, target, nil))
		if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), "<title>Quark Frame</title>") {
			t.Errorf("GET %s = %d, want the slideshow page: %.80s", target, rec.Code, rec.Body.String())
		}
	}
	rec := httptest.NewRecorder()
	engine.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/frame/frame.js", nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Header().Get("Content-Type"), "javascript") {
		t.Errorf("GET /frame/frame.js = %d %q", rec.Code, rec.Header().Get("Content-Type"))
	}
}

// A QUARK_LISTEN_ADDRESS that is not an IP address stops startup with an
// error naming it, before a listener opens on every interface (#5428).
func TestStartServer_RejectsAListenAddressThatIsNotAnIP(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	t.Setenv(serverutil.ListenAddressEnv, "localhost")

	err := StartServer(nil, StartOptions{Insecure: true})
	if err == nil || !strings.Contains(err.Error(), serverutil.ListenAddressEnv) {
		t.Fatalf("StartServer error = %v; want one naming %s", err, serverutil.ListenAddressEnv)
	}
}

// quark serve --tls-cert/--tls-key serves the operator's pair and writes no
// self-signed one under the data dir (#1141).
func TestCertificateGetter_OperatorPairWritesNothingToTheDataDir(t *testing.T) {
	certFile, keyFile, err := tlsutil.EnsureSelfSignedCert(t.TempDir())
	if err != nil {
		t.Fatalf("EnsureSelfSignedCert: %v", err)
	}
	dataDir := t.TempDir()
	get, served, err := certificateGetter(StartOptions{TLSCert: certFile, TLSKey: keyFile}, dataDir)
	if err != nil {
		t.Fatalf("certificateGetter: %v", err)
	}
	if served != certFile {
		t.Errorf("serving %s, want %s", served, certFile)
	}
	if _, err := get(nil); err != nil {
		t.Errorf("get: %v", err)
	}
	if _, err := os.Stat(filepath.Join(dataDir, "certs")); !os.IsNotExist(err) {
		t.Errorf("<dataDir>/certs exists (stat err %v); an operator pair must not write one", err)
	}
}

func TestCertificateGetter_RejectsBadFlags(t *testing.T) {
	certFile, keyFile, err := tlsutil.EnsureSelfSignedCert(t.TempDir())
	if err != nil {
		t.Fatalf("EnsureSelfSignedCert: %v", err)
	}
	_, otherKey, err := tlsutil.EnsureSelfSignedCert(t.TempDir())
	if err != nil {
		t.Fatalf("EnsureSelfSignedCert: %v", err)
	}
	for name, tc := range map[string]struct {
		opts StartOptions
		want string
	}{
		"cert without key":           {StartOptions{TLSCert: certFile}, "--tls-cert is set without --tls-key"},
		"key without cert":           {StartOptions{TLSKey: keyFile}, "--tls-key is set without --tls-cert"},
		"insecure with a pair":       {StartOptions{Insecure: true, TLSCert: certFile, TLSKey: keyFile}, "--insecure"},
		"multi-instance with a pair": {StartOptions{MultiInstance: true, TLSCert: certFile, TLSKey: keyFile}, "--multi-instance"},
		"multi-instance with cert":   {StartOptions{MultiInstance: true, TLSCert: certFile}, "--multi-instance"},
		"multi-instance with key":    {StartOptions{MultiInstance: true, TLSKey: keyFile}, "--multi-instance"},
		"mismatched pair":            {StartOptions{TLSCert: certFile, TLSKey: otherKey}, "--tls-cert " + certFile},
	} {
		t.Run(name, func(t *testing.T) {
			_, _, err := certificateGetter(tc.opts, t.TempDir())
			if err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Errorf("err = %v, want it to mention %q", err, tc.want)
			}
		})
	}
}

// #3086 / #2969: multi-instance mode terminates TLS at the load balancer,
// serves plain HTTP (even when combined with --insecure), and writes no
// self-signed certs or instance-local directories under dataDir.
func TestCertificateGetter_MultiInstanceServesPlainHTTPAndWritesNothing(t *testing.T) {
	for _, opts := range []StartOptions{
		{MultiInstance: true},
		{MultiInstance: true, Insecure: true},
	} {
		dataDir := t.TempDir()
		get, served, err := certificateGetter(opts, dataDir)
		if err != nil {
			t.Fatalf("certificateGetter(%+v): %v", opts, err)
		}
		if get != nil || served != "" {
			t.Errorf("certificateGetter(%+v) = (%v, %q), want (nil, \"\")", opts, get != nil, served)
		}
		for _, subdir := range []string{"certs", "tsnet", "mounts"} {
			if _, err := os.Stat(filepath.Join(dataDir, subdir)); !os.IsNotExist(err) {
				t.Errorf("<dataDir>/%s exists (stat err %v); multi-instance mode must not create it", subdir, err)
			}
		}
	}
}

func twoResetWatchInstances(t *testing.T) (resetting, watching *db.DatabaseSqlc) {
	t.Helper()
	return dbtest.NewDBPair(t)
}

func startResetWatch(t *testing.T, database *db.DatabaseSqlc) <-chan struct{} {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	reset := make(chan struct{})
	installID, err := watchInstallReset(ctx, database.Queries, 10*time.Millisecond, func() { close(reset) })
	if err != nil {
		t.Fatalf("watch: %v", err)
	}
	if installID == "" {
		t.Fatal("watch reported no install id")
	}
	return reset
}

func TestWatchInstallReset_FiresWhenAnotherInstanceResetsTheDatabase(t *testing.T) {
	resetting, watching := twoResetWatchInstances(t)
	reset := startResetWatch(t, watching)

	if err := db.ResetDatabase(resetting); err != nil {
		t.Fatalf("reset: %v", err)
	}
	select {
	case <-reset:
	case <-time.After(10 * time.Second):
		t.Fatal("the other instance was never told the install was reset")
	}
}

func TestWatchInstallReset_FiresWhenAnotherInstanceRotatesTheInstallID(t *testing.T) {
	resetting, watching := twoResetWatchInstances(t)
	reset := startResetWatch(t, watching)

	if err := resetting.Queries.RotateInstallID(t.Context(), db.NewInstallID()); err != nil {
		t.Fatalf("rotate: %v", err)
	}
	select {
	case <-reset:
	case <-time.After(10 * time.Second):
		t.Fatal("the other instance was never told the install was reset")
	}
}

func TestWatchInstallReset_StaysQuietWhileTheInstallStands(t *testing.T) {
	resetting, watching := twoResetWatchInstances(t)
	reset := startResetWatch(t, watching)

	if _, err := resetting.Db.Exec(`UPDATE calendars SET name = 'Personal' WHERE is_default = 1`); err != nil {
		t.Fatalf("write: %v", err)
	}
	select {
	case <-reset:
		t.Fatal("watch reported a reset that did not happen")
	case <-time.After(100 * time.Millisecond):
	}
}

func TestRunPeriodically_RunsOncePerIntervalAcrossInstances(t *testing.T) {
	database := dbtest.NewDB(t)
	ctx, cancel := context.WithCancel(context.Background())
	var runs atomic.Int64
	var instances sync.WaitGroup
	for range 2 {
		instances.Go(func() {
			runPeriodically(ctx, database.Queries, "test-task", time.Second, func() { runs.Add(1) })
		})
	}
	t.Cleanup(func() {
		cancel()
		instances.Wait()
	})

	testkit.Eventually(t, 5*time.Second, func() bool { return runs.Load() >= 1 })
	time.Sleep(150 * time.Millisecond)
	if got := runs.Load(); got != 1 {
		t.Fatalf("the task ran %d time(s) in its first interval, want 1", got)
	}
	if _, err := database.Db.ExecContext(ctx, `UPDATE maintenance_runs SET started_at = '2000-01-01 00:00:00' WHERE name = 'test-task'`); err != nil {
		t.Fatal(err)
	}
	testkit.Eventually(t, 5*time.Second, func() bool { return runs.Load() >= 2 })
}

func TestRunPeriodically_SkipsATaskAnotherInstanceJustRan(t *testing.T) {
	database := dbtest.NewDB(t)
	ctx := context.Background()
	if err := database.Queries.EnsureMaintenanceRun(ctx, "test-task"); err != nil {
		t.Fatal(err)
	}
	if _, err := database.Queries.ClaimMaintenanceRun(ctx, db.ClaimMaintenanceRunParams{
		Owner: "another instance", Name: "test-task", IntervalSeconds: 3600,
	}); err != nil {
		t.Fatal(err)
	}
	if claimMaintenanceTurn(ctx, database.Queries, "test-task", time.Hour, "this instance") {
		t.Fatal("claimMaintenanceTurn claimed a task another instance just ran")
	}

	runCtx, cancel := context.WithTimeout(ctx, 50*time.Millisecond)
	defer cancel()
	ran := false
	runPeriodically(runCtx, database.Queries, "test-task", time.Hour, func() { ran = true })
	if ran {
		t.Error("the task ran again inside the interval another instance ran it in")
	}
}
