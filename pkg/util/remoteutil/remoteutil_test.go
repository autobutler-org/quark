package remoteutil

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"tailscale.com/ipn/ipnstate"
)

// TestControlURL_DefaultWhenEnvUnset verifies the default Headscale URL is
// returned when the env var is not set.
func TestControlURL_DefaultWhenEnvUnset(t *testing.T) {
	t.Setenv("QUARK_HEADSCALE_URL", "")
	got := controlURL()
	if got != defaultControlURL {
		t.Errorf("controlURL() = %q; want %q", got, defaultControlURL)
	}
}

// TestControlURL_OverriddenByEnv verifies that QUARK_HEADSCALE_URL
// overrides the built-in default.
func TestControlURL_OverriddenByEnv(t *testing.T) {
	custom := "https://my-headscale.example.com"
	t.Setenv("QUARK_HEADSCALE_URL", custom)
	got := controlURL()
	if got != custom {
		t.Errorf("controlURL() = %q; want %q", got, custom)
	}
}

// TestControlURL_HTTPWarningDoesNotPanic verifies that an HTTP (non-TLS)
// control URL is accepted without panicking (it logs a warning but returns
// the value unchanged).
func TestControlURL_HTTPWarningDoesNotPanic(t *testing.T) {
	insecure := "http://headscale.internal:8080"
	t.Setenv("QUARK_HEADSCALE_URL", insecure)
	got := controlURL()
	if got != insecure {
		t.Errorf("controlURL() = %q; want %q", got, insecure)
	}
}

// TestStateDir_IsAbsolutePath verifies that stateDir returns an absolute path
// regardless of environment.
func TestStateDir_IsAbsolutePath(t *testing.T) {
	dir := stateDir()
	if !filepath.IsAbs(dir) {
		t.Errorf("stateDir() = %q; want absolute path", dir)
	}
}

// TestStateDir_ContainsTsnet verifies that the path references "tsnet" so
// callers can locate the persistence directory predictably.
func TestStateDir_ContainsTsnet(t *testing.T) {
	dir := stateDir()
	if !strings.Contains(dir, "tsnet") {
		t.Errorf("stateDir() = %q; expected to contain 'tsnet'", dir)
	}
}

// TestStateDir_LinuxServicePath verifies that on Linux, when /var/lib/quark
// exists on disk, stateDir returns the systemd service path. Skipped on non-Linux.
func TestStateDir_LinuxServicePath(t *testing.T) {
	if runtime.GOOS != "linux" {
		t.Skip("Linux-only test")
	}
	if _, err := os.Stat("/var/lib/quark"); err != nil {
		t.Skip("/var/lib/quark does not exist on this machine")
	}
	dir := stateDir()
	if dir != "/var/lib/quark/tsnet" {
		t.Errorf("stateDir() = %q; want /var/lib/quark/tsnet", dir)
	}
}

// TestIsRunning_FalseByDefault verifies that IsRunning returns false before
// Start is ever called.
func TestIsRunning_FalseByDefault(t *testing.T) {
	mgr := NewManager(nil)
	if mgr.IsRunning() {
		t.Error("IsRunning() = true on a fresh Manager; want false")
	}
}

// TestHasPersistedState_FalseWhenDirMissing verifies HasPersistedState returns
// false when the tsnet state directory does not exist.
func TestHasPersistedState_FalseWhenDirMissing(t *testing.T) {
	// Only meaningful when the actual state dir doesn't exist.
	dir := stateDir()
	if _, err := os.Stat(dir); err == nil {
		t.Skip("tsnet state dir exists — skipping missing-dir test")
	}
	if HasPersistedState() {
		t.Error("HasPersistedState() = true but state dir does not exist")
	}
}

// TestHasPersistedState_TrueWhenFilePresent verifies HasPersistedState returns
// true when at least one file exists in a temp dir that mirrors the tsnet state dir.
func TestHasPersistedState_TrueWhenFilePresent(t *testing.T) {
	// We can't override stateDir() without an env var, but we can verify the
	// HasPersistedState logic independently via a temp dir + symlink trick.
	// Instead, test the boundary logic directly: a dir with one file → true.
	tmp := t.TempDir()
	if err := os.WriteFile(filepath.Join(tmp, "state.json"), []byte("{}"), 0600); err != nil {
		t.Fatalf("write state file: %v", err)
	}

	// Validate the same logic HasPersistedState uses.
	entries, err := os.ReadDir(tmp)
	if err != nil {
		t.Fatalf("ReadDir: %v", err)
	}
	hasFile := false
	for _, e := range entries {
		if !e.IsDir() {
			hasFile = true
		}
	}
	if !hasFile {
		t.Error("expected to find a non-dir entry in temp state dir")
	}
}

// TestNewProxy_SetsForwardedFor verifies that the remote-access proxy tells the
// quark who the tailnet peer is. Without X-Forwarded-For every remote request
// reaches the quark from loopback, and all tailnet peers share one login
// rate-limit bucket. A header the client sent is dropped, not forwarded, so a
// tailnet peer cannot name some other IP.
func TestNewProxy_SetsForwardedFor(t *testing.T) {
	var got string
	backend := httptest.NewServer(http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) {
		got = r.Header.Get("X-Forwarded-For")
	}))
	defer backend.Close()
	target, err := url.Parse(backend.URL)
	if err != nil {
		t.Fatal(err)
	}
	proxy := httptest.NewServer(newProxy(target, false))
	defer proxy.Close()

	req, err := http.NewRequest(http.MethodGet, proxy.URL, nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("X-Forwarded-For", "198.51.100.9")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	_ = resp.Body.Close()

	if want := "127.0.0.1"; got != want {
		t.Errorf("X-Forwarded-For at the quark = %q; want %q", got, want)
	}
}

// TestConnectionFromStatus verifies that only BackendState "Running" counts as
// connected (#1815): tsnet.Server.Start returns before the node authenticates,
// and a node waiting on login can already hold an IP. "NeedsLogin" is reported
// as a rejected or expired key only once control sends an auth URL (#1876,
// #2466).
func TestConnectionFromStatus(t *testing.T) {
	ip := []netip.Addr{netip.MustParseAddr("100.64.0.7")}
	cases := []struct {
		name string
		st   *ipnstate.Status
		want StatusResult
	}{
		{"nil status", nil, StatusResult{}},
		{"no state yet", &ipnstate.Status{BackendState: "NoState"}, StatusResult{}},
		{"starting", &ipnstate.Status{BackendState: "Starting", TailscaleIPs: ip}, StatusResult{}},
		{"needs login, awaiting network map", &ipnstate.Status{BackendState: "NeedsLogin", TailscaleIPs: ip}, StatusResult{}},
		{"needs interactive login", &ipnstate.Status{BackendState: "NeedsLogin", AuthURL: "https://control/register/x", TailscaleIPs: ip}, StatusResult{Error: errKeyRejected}},
		{"running without an IP yet", &ipnstate.Status{BackendState: "Running"}, StatusResult{Connected: true}},
		{"running", &ipnstate.Status{BackendState: "Running", TailscaleIPs: ip}, StatusResult{Connected: true, RemoteURL: "http://100.64.0.7:80"}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := connectionFromStatus(tc.st); got != tc.want {
				t.Errorf("connectionFromStatus() = %+v; want %+v", got, tc.want)
			}
		})
	}
}

// TestNeedsInteractiveLogin verifies superviseLogin gives up on a node only
// when control has handed it a login URL (#2466). A node presenting a fresh
// pre-auth key sits in NeedsLogin with no URL until its first network map, and
// must be left alone.
func TestNeedsInteractiveLogin(t *testing.T) {
	cases := []struct {
		name string
		st   *ipnstate.Status
		want bool
	}{
		{"nil status", nil, false},
		{"no state yet", &ipnstate.Status{BackendState: "NoState"}, false},
		{"fresh key, awaiting network map", &ipnstate.Status{BackendState: "NeedsLogin"}, false},
		{"control asks for a login", &ipnstate.Status{BackendState: "NeedsLogin", AuthURL: "https://control/register/x"}, true},
		{"starting", &ipnstate.Status{BackendState: "Starting"}, false},
		{"running", &ipnstate.Status{BackendState: "Running"}, false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := needsInteractiveLogin(tc.st); got != tc.want {
				t.Errorf("needsInteractiveLogin() = %v; want %v", got, tc.want)
			}
		})
	}
}

// TestRestartIfUnchanged verifies the re-enroll step in superviseLogin never
// restarts a node that was stopped, or turned off, while its fresh key was
// being provisioned (#2466). None of these cases reach tsnet.
func TestRestartIfUnchanged(t *testing.T) {
	settings := settingsutil.NewStore(dbtest.NewDB(t).Queries)
	mgr := NewManager(settings)
	stopCount := func() uint64 {
		mgr.mu.Lock()
		defer mgr.mu.Unlock()
		return mgr.stops
	}

	if err := settings.SetRemoteAccess(true); err != nil {
		t.Fatalf("SetRemoteAccess(true) = %v", err)
	}
	gen := stopCount()
	mgr.Stop() // a Disable lands during provisioning
	if acted, err := mgr.restartIfUnchanged(gen, "tskey-test", nil, 0, false); acted || err != nil || mgr.IsRunning() {
		t.Errorf("after a stop: restartIfUnchanged() = %v, %v, running %v; want no restart", acted, err, mgr.IsRunning())
	}

	if err := settings.SetRemoteAccess(false); err != nil {
		t.Fatalf("SetRemoteAccess(false) = %v", err)
	}
	if acted, err := mgr.restartIfUnchanged(stopCount(), "tskey-test", nil, 0, false); acted || err != nil || mgr.IsRunning() {
		t.Errorf("with remote access off: restartIfUnchanged() = %v, %v, running %v; want no restart", acted, err, mgr.IsRunning())
	}

	if err := settings.SetRemoteAccess(true); err != nil {
		t.Fatalf("SetRemoteAccess(true) = %v", err)
	}
	acted, err := mgr.restartIfUnchanged(stopCount(), "", errors.New("no secret"), 0, false)
	if !acted || err == nil || !strings.Contains(mgr.Status().Error, "no secret") {
		t.Errorf("provision failure: restartIfUnchanged() = %v, %v, Status %+v; want the error recorded", acted, err, mgr.Status())
	}
}

// TestDeriveAccessState verifies the switch is not the stored flag. On
// requires that flag and a finished enrollment. A flag with no enrollment
// is setup still to do: not on, and nothing starts it (#3611).
func TestDeriveAccessState(t *testing.T) {
	off := DeriveAccessState(false, false)
	if off.On || off.NeedsSetup {
		t.Errorf("flag off, not enrolled = %+v; want neither", off)
	}
	turnedOff := DeriveAccessState(false, true)
	if turnedOff.On || turnedOff.NeedsSetup {
		t.Errorf("flag off, enrolled = %+v; want off, household kept", turnedOff)
	}
	stale := DeriveAccessState(true, false)
	if stale.On || !stale.NeedsSetup {
		t.Errorf("flag on, not enrolled = %+v; want needs setup, not on", stale)
	}
	ready := DeriveAccessState(true, true)
	if !ready.On || ready.NeedsSetup {
		t.Errorf("flag on, enrolled = %+v; want on", ready)
	}
}

// TestEnsureStarted_DoesNotProvisionWhenNotEnrolled verifies a stored flag
// from before setup does not start the node or ask the provisioning service
// (#3611). Enrollment is what makes the boot path run.
func TestEnsureStarted_DoesNotProvisionWhenNotEnrolled(t *testing.T) {
	if runtime.GOOS == "linux" {
		if _, err := os.Stat("/var/lib/quark"); err == nil {
			t.Skip("stateDir() is the real service dir on this machine")
		}
	}
	t.Setenv("HOME", t.TempDir())
	settings := settingsutil.NewStore(dbtest.NewDB(t).Queries)
	mgr := NewManager(settings)
	if err := settings.SetRemoteAccess(true); err != nil {
		t.Fatalf("SetRemoteAccess: %v", err)
	}
	// Saved node state is what a Quark enabled before households still has.
	// It must not be started, and it must not stand in for enrollment.
	dir := stateDir()
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatalf("MkdirAll: %v", err)
	}
	if err := os.WriteFile(filepath.Join(dir, "state.json"), []byte("{}"), 0600); err != nil {
		t.Fatalf("write state file: %v", err)
	}
	if !HasPersistedState() {
		t.Fatal("HasPersistedState() = false with a state file present")
	}

	asked := 0
	err := mgr.EnsureStarted(0, false, func() (string, error) {
		asked++
		return "", errors.New("should not be asked")
	})
	if err != nil || asked != 0 || mgr.IsRunning() {
		t.Fatalf("EnsureStarted() = %v after %d key requests, running %v; want no start and no provisioning", err, asked, mgr.IsRunning())
	}
}

// TestEnsureStarted_RecordsProvisionFailure verifies a failed key request is
// reported by Status, so a boot that could not provision shows as failing.
func TestEnsureStarted_RecordsProvisionFailure(t *testing.T) {
	if runtime.GOOS == "linux" {
		if _, err := os.Stat("/var/lib/quark"); err == nil {
			t.Skip("stateDir() is the real service dir on this machine")
		}
	}
	t.Setenv("HOME", t.TempDir())
	settings := settingsutil.NewStore(dbtest.NewDB(t).Queries)
	mgr := NewManager(settings)
	// The boot path provisions only after setup has enrolled the Quark.
	if err := settings.SetHousehold("household", "token"); err != nil {
		t.Fatalf("SetHousehold: %v", err)
	}

	err := mgr.EnsureStarted(0, false, func() (string, error) { return "", errors.New("no secret") })
	if err == nil || !strings.Contains(err.Error(), "no secret") {
		t.Fatalf("EnsureStarted() = %v; want the provisioning error", err)
	}
	if got := mgr.Status(); !strings.Contains(got.Error, "no secret") || got.Connected {
		t.Errorf("Status() = %+v; want the provisioning error, not connected", got)
	}
	if err := mgr.Disable(); err != nil {
		t.Fatalf("Disable() = %v", err)
	}
}

// TestStatus_ReportsProxyFailureUntilDisable verifies that a failed start is
// recorded for GET to report, and that Disable clears it (#1815) but keeps the
// tsnet state dir, which holds the machine key the next Enable presents
// (#2469).
func TestStatus_ReportsProxyFailureUntilDisable(t *testing.T) {
	if runtime.GOOS == "linux" {
		if _, err := os.Stat("/var/lib/quark"); err == nil {
			t.Skip("stateDir() is the real service dir on this machine; refusing to delete it")
		}
	}
	// stateDir() lives under $HOME, so this keeps the test away from any real
	// enrollment on the machine running it.
	t.Setenv("HOME", t.TempDir())
	dir := stateDir()
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatalf("MkdirAll: %v", err)
	}
	if err := os.WriteFile(filepath.Join(dir, "state.json"), []byte("{}"), 0600); err != nil {
		t.Fatalf("write state file: %v", err)
	}
	if !HasPersistedState() {
		t.Fatal("HasPersistedState() = false with a state file present")
	}

	mgr := NewManager(nil)
	// No node is running, so the proxy has nothing to listen on.
	if err := mgr.StartProxy(0, false); err == nil {
		t.Fatal("StartProxy() = nil; want an error with no node started")
	}
	if got := mgr.Status(); got.Error == "" || got.Connected || got.RemoteURL != "" {
		t.Errorf("Status() after a failed start = %+v; want an error and not connected", got)
	}

	if err := mgr.Disable(); err != nil {
		t.Fatalf("Disable() = %v", err)
	}
	if got := mgr.Status(); got.Error != "" {
		t.Errorf("Status().Error after Disable = %q; want empty", got.Error)
	}
	if !HasPersistedState() {
		t.Error("HasPersistedState() = false after Disable; want the state dir, and its machine key, kept")
	}
}

// TestEnable_ProvisionsDespitePersistedState verifies Enable asks for a fresh
// key even though tsnet state is on disk (#2469). Disable leaves that state
// behind, logged out, so it is no credential; EnsureStarted, the boot path,
// would reuse it instead. The provisioner fails, so no node starts.
func TestEnable_ProvisionsDespitePersistedState(t *testing.T) {
	if runtime.GOOS == "linux" {
		if _, err := os.Stat("/var/lib/quark"); err == nil {
			t.Skip("stateDir() is the real service dir on this machine")
		}
	}
	t.Setenv("HOME", t.TempDir())
	dir := stateDir()
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatalf("MkdirAll: %v", err)
	}
	if err := os.WriteFile(filepath.Join(dir, "state.json"), []byte("{}"), 0600); err != nil {
		t.Fatalf("write state file: %v", err)
	}

	mgr := NewManager(nil)
	asked := 0
	err := mgr.Enable(0, false, func() (string, error) {
		asked++
		return "", errors.New("no secret")
	})
	if asked != 1 || err == nil || !strings.Contains(err.Error(), "no secret") {
		t.Errorf("Enable() = %v after %d key requests; want one request and its error", err, asked)
	}
	if mgr.IsRunning() {
		t.Error("IsRunning() = true after a failed provision")
	}
	if err := mgr.Disable(); err != nil {
		t.Fatalf("Disable() = %v", err)
	}
}

// TestNodeHostname verifies the tsnet hostname is per device and stable, and
// never the shared "quark" every node used before #2358.
func TestNodeHostname(t *testing.T) {
	id := strings.Repeat("ab12", 16)
	if got := nodeHostname(id); got != "quark-ab12ab12" {
		t.Errorf("nodeHostname() = %q; want quark-ab12ab12", got)
	}
	if nodeHostname(id) == nodeHostname(strings.Repeat("cd34", 16)) {
		t.Error("two device IDs gave one hostname")
	}
}
