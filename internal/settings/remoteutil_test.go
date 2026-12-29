package settings

import (
	"errors"
	"net/http"
	"net/netip"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
)

// TestControlURL verifies default Headscale URL resolution and
// QUARK_HEADSCALE_URL overrides (both HTTPS and HTTP).
func TestControlURL(t *testing.T) {
	cases := []struct {
		name string
		env  string
		want string
	}{
		{"default when unset", "", defaultControlURL},
		{"https override", "https://my-headscale.example.com", "https://my-headscale.example.com"},
		{"http override", "http://headscale.internal:8080", "http://headscale.internal:8080"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Setenv("QUARK_HEADSCALE_URL", tc.env)
			if got := resolveRemoteConfig(settingsutil.RemoteAccessConfig{}).controlURL; got != tc.want {
				t.Errorf("controlURL() = %q; want %q", got, tc.want)
			}
		})
	}
}

// TestTailscaleSocketPath verifies override precedence: Manager field > env var
// > default NixOS services.tailscale path.
func TestTailscaleSocketPath(t *testing.T) {
	t.Setenv(tailscaleSocketEnv, "")
	if got := tailscaleSocketPath(""); got != defaultTailscaleSocket {
		t.Errorf("default socket = %q; want %q", got, defaultTailscaleSocket)
	}
	t.Setenv(tailscaleSocketEnv, "/tmp/custom.sock")
	if got := tailscaleSocketPath(""); got != "/tmp/custom.sock" {
		t.Errorf("env socket = %q; want /tmp/custom.sock", got)
	}
	if got := tailscaleSocketPath("/tmp/override.sock"); got != "/tmp/override.sock" {
		t.Errorf("override socket = %q; want /tmp/override.sock", got)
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

// TestConnectionFromStatus verifies that only BackendState "Running" counts as
// connected (#1815): Start returns before the node authenticates, and a node
// waiting on login can already hold an IP. "NeedsLogin" is reported as a
// rejected or expired key only once control sends an auth URL (#1876, #2466).
func TestConnectionFromStatus(t *testing.T) {
	needsLogin := func(reason string) *localStatus {
		return &localStatus{BackendState: stateNeedsLogin, Health: []string{"Another warning.", "You are logged out. The last login error was: " + reason}}
	}
	ip := []netip.Addr{netip.MustParseAddr("100.64.0.7")}
	cases := []struct {
		name string
		st   *localStatus
		want StatusResult
	}{
		{"nil status", nil, StatusResult{}},
		{"no state yet", &localStatus{BackendState: stateNoState}, StatusResult{}},
		{"starting", &localStatus{BackendState: stateStarting, TailscaleIPs: ip}, StatusResult{}},
		{"needs login, awaiting network map", &localStatus{BackendState: stateNeedsLogin, TailscaleIPs: ip}, StatusResult{}},
		{"needs interactive login", &localStatus{BackendState: stateNeedsLogin, AuthURL: "https://control/register/x", TailscaleIPs: ip}, StatusResult{Error: errKeyRejected, Problem: ProblemKeyRejected}},
		{"key refused", needsLogin(`handling register with auth key: failed to parse auth-key: hskey-auth-secret`), StatusResult{Error: errKeyRejected, Problem: ProblemKeyRejected}},
		{"service not found", needsLogin(`fetch control key: Get "https://gone.example.org/key?v=148": failed to resolve "gone.example.org"`), StatusResult{Error: errServiceUnreachable, Problem: ProblemServiceUnreachable}},
		{"service not answering", needsLogin(`register request: Post "https://hs.example.org/machine/register": EOF`), StatusResult{Error: errServiceUnreachable, Problem: ProblemServiceUnreachable}},
		{"logged out with no error", &localStatus{BackendState: stateNeedsLogin, Health: []string{"You are logged out."}}, StatusResult{}},
		{"running without an IP yet", &localStatus{BackendState: stateRunning}, StatusResult{Connected: true}},
		{"running", &localStatus{BackendState: stateRunning, TailscaleIPs: ip}, StatusResult{Connected: true, RemoteURL: "https://100.64.0.7:443"}},
		{"running with MagicDNS name", &localStatus{BackendState: stateRunning, TailscaleIPs: ip, Self: &localPeerStatus{DNSName: "Quark-Abcd1234.Tailnet.TS.NET."}}, StatusResult{Connected: true, RemoteURL: "https://100.64.0.7:443", DNSName: "quark-abcd1234.tailnet.ts.net"}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := connectionFromStatus(tc.st); got != tc.want {
				t.Errorf("connectionFromStatus() = %+v; want %+v", got, tc.want)
			}
		})
	}
}

// TestConnectionFromStatus_ReportsTheServingListener verifies the remote URL
// names the port and scheme the Quark actually serves (#5245): nothing listens
// on port 80 at the tailnet address, and HTTPS keeps the hybrid post-quantum
// TLS 1.3 key exchange inside the WireGuard tunnel.
func TestConnectionFromStatus_ReportsTheServingListener(t *testing.T) {
	t.Cleanup(func() { serverutil.SetServingAddr(443, true) })
	running := &localStatus{BackendState: stateRunning, TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.7")}}
	cases := []struct {
		port int
		tls  bool
		want string
	}{
		{443, true, "https://100.64.0.7:443"},
		{8443, true, "https://100.64.0.7:8443"},
		{8080, false, "http://100.64.0.7:8080"},
	}
	for _, tc := range cases {
		serverutil.SetServingAddr(tc.port, tc.tls)
		if got := connectionFromStatus(running).RemoteURL; got != tc.want {
			t.Errorf("port %d tls %v: RemoteURL = %q; want %q", tc.port, tc.tls, got, tc.want)
		}
	}
}

// TestNeedsInteractiveLogin verifies superviseLogin gives up on a node only
// when control has handed it a login URL (#2466). A node presenting a fresh
// pre-auth key sits in NeedsLogin with no URL until its first network map, and
// must be left alone.
func TestNeedsInteractiveLogin(t *testing.T) {
	cases := []struct {
		name string
		st   *localStatus
		want bool
	}{
		{"nil status", nil, false},
		{"no state yet", &localStatus{BackendState: stateNoState}, false},
		{"fresh key, awaiting network map", &localStatus{BackendState: stateNeedsLogin}, false},
		{"control asks for a login", &localStatus{BackendState: stateNeedsLogin, AuthURL: "https://control/register/x"}, true},
		{"starting", &localStatus{BackendState: stateStarting}, false},
		{"running", &localStatus{BackendState: stateRunning}, false},
		{"running and online", &localStatus{BackendState: stateRunning, AuthURL: "https://control/register/x", Self: &localPeerStatus{Online: true}}, false},
		{"running, offline and asked for a login", &localStatus{BackendState: stateRunning, AuthURL: "https://control/register/x", Self: &localPeerStatus{}}, true},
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
// being provisioned (#2466).
func TestRestartIfUnchanged(t *testing.T) {
	t.Setenv(tailscaleSocketEnv, filepath.Join(t.TempDir(), "missing.sock"))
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
	if acted, err := mgr.restartIfUnchanged(gen, "tskey-test", nil); acted || err != nil || mgr.IsRunning() {
		t.Errorf("after a stop: restartIfUnchanged() = %v, %v, running %v; want no restart", acted, err, mgr.IsRunning())
	}

	if err := settings.SetRemoteAccess(false); err != nil {
		t.Fatalf("SetRemoteAccess(false) = %v", err)
	}
	if acted, err := mgr.restartIfUnchanged(stopCount(), "tskey-test", nil); acted || err != nil || mgr.IsRunning() {
		t.Errorf("with remote access off: restartIfUnchanged() = %v, %v, running %v; want no restart", acted, err, mgr.IsRunning())
	}

	if err := settings.SetRemoteAccess(true); err != nil {
		t.Fatalf("SetRemoteAccess(true) = %v", err)
	}
	acted, err := mgr.restartIfUnchanged(stopCount(), "", errors.New("no secret"))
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
	mock := startMockTailscaled(t, localStatus{BackendState: stateStopped, HaveNodeKey: true})
	settings := settingsutil.NewStore(dbtest.NewDB(t).Queries)
	mgr := NewManager(settings)
	mgr.socketPath = mock.socketPath
	if err := settings.SetRemoteAccess(true); err != nil {
		t.Fatalf("SetRemoteAccess: %v", err)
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
	t.Setenv(tailscaleSocketEnv, filepath.Join(t.TempDir(), "missing.sock"))
	settings := settingsutil.NewStore(dbtest.NewDB(t).Queries)
	mgr := NewManager(settings)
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

// TestEnsureStarted_ReusesRunningTailscaled verifies that if tailscaled is
// already Running on boot, EnsureStarted adopts it without re-provisioning or
// disrupting the connection.
func TestEnsureStarted_ReusesRunningTailscaled(t *testing.T) {
	mock := startMockTailscaled(t, localStatus{
		BackendState: stateRunning,
		HaveNodeKey:  true,
		TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.7")},
	})
	settings := settingsutil.NewStore(dbtest.NewDB(t).Queries)
	if err := settings.SetHousehold("household", "token"); err != nil {
		t.Fatalf("SetHousehold: %v", err)
	}
	mgr := NewManager(settings)
	mgr.socketPath = mock.socketPath
	t.Cleanup(mgr.Stop)

	asked := 0
	if err := mgr.EnsureStarted(0, false, func() (string, error) {
		asked++
		return "tskey-unused", nil
	}); err != nil {
		t.Fatalf("EnsureStarted: %v", err)
	}
	if asked != 0 || !mgr.IsRunning() {
		t.Fatalf("asked=%d running=%v; want 0, true", asked, mgr.IsRunning())
	}
	mock.mu.Lock()
	starts := len(mock.startOpts)
	mock.mu.Unlock()
	if starts != 0 {
		t.Errorf("start calls = %d; want 0 when tailscaled is already Running", starts)
	}
	got := mgr.Status()
	if !got.Connected || got.RemoteURL != "https://100.64.0.7:443" || got.Error != "" {
		t.Errorf("Status() = %+v; want connected at https://100.64.0.7:443", got)
	}
}

// TestEnsureStarted_ReusesSavedNodeKey verifies that when tailscaled is Stopped
// but still holds a saved node key, EnsureStarted brings it up without calling
// provisionFn.
func TestEnsureStarted_ReusesSavedNodeKey(t *testing.T) {
	mock := startMockTailscaled(t, localStatus{
		BackendState: stateStopped,
		HaveNodeKey:  true,
	})
	mock.onStart = func(opts localStartOptions) {
		mock.setStatus(localStatus{
			BackendState: stateRunning,
			HaveNodeKey:  true,
			TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.8")},
		})
	}
	settings := settingsutil.NewStore(dbtest.NewDB(t).Queries)
	if err := settings.SetHousehold("household", "token"); err != nil {
		t.Fatalf("SetHousehold: %v", err)
	}
	mgr := NewManager(settings)
	mgr.socketPath = mock.socketPath
	t.Cleanup(mgr.Stop)

	asked := 0
	if err := mgr.EnsureStarted(0, false, func() (string, error) {
		asked++
		return "tskey-unused", nil
	}); err != nil {
		t.Fatalf("EnsureStarted: %v", err)
	}
	if asked != 0 {
		t.Errorf("provisionFn called %d times; want 0 when HaveNodeKey is true", asked)
	}
	mock.mu.Lock()
	defer mock.mu.Unlock()
	if len(mock.startOpts) != 1 || mock.startOpts[0].AuthKey != "" {
		t.Errorf("startOpts = %+v; want one Start with empty AuthKey", mock.startOpts)
	}
}

// TestEnable_ConfiguresHeadscaleAndAuthKey verifies Enable always provisions a
// fresh key (even when tailscaled has a saved node key), patches ControlURL and
// Hostname, and sends the pre-auth key to POST /localapi/v0/start (#2469).
func TestEnable_ConfiguresHeadscaleAndAuthKey(t *testing.T) {
	t.Setenv("QUARK_HEADSCALE_URL", "https://headscale.example.test")
	mock := startMockTailscaled(t, localStatus{
		BackendState: stateStopped,
		HaveNodeKey:  true,
	})
	mock.onStart = func(opts localStartOptions) {
		if opts.AuthKey == "tskey-fresh" {
			mock.setStatus(localStatus{
				BackendState: stateRunning,
				HaveNodeKey:  true,
				TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.9")},
			})
		}
	}

	mgr := NewManager(nil)
	mgr.socketPath = mock.socketPath
	t.Cleanup(mgr.Stop)

	asked := 0
	if err := mgr.Enable(0, false, func() (string, error) {
		asked++
		return "tskey-fresh", nil
	}); err != nil {
		t.Fatalf("Enable: %v", err)
	}
	if asked != 1 || !mgr.IsRunning() {
		t.Fatalf("asked=%d running=%v; want 1, true", asked, mgr.IsRunning())
	}

	mock.mu.Lock()
	patches := append([]localPrefsPatch(nil), mock.prefsPatch...)
	starts := append([]localStartOptions(nil), mock.startOpts...)
	mock.mu.Unlock()

	if len(patches) != 1 {
		t.Fatalf("prefs patches = %+v; want 1", patches)
	}
	p := patches[0]
	if !p.ControlURLSet || p.ControlURL != "https://headscale.example.test" {
		t.Errorf("ControlURL patch = %q (set=%v); want https://headscale.example.test", p.ControlURL, p.ControlURLSet)
	}
	if !p.HostnameSet || !strings.HasPrefix(p.Hostname, "quark-") {
		t.Errorf("Hostname patch = %q (set=%v); want quark-<id>", p.Hostname, p.HostnameSet)
	}
	if !p.WantRunningSet || !p.WantRunning || !p.LoggedOutSet || p.LoggedOut {
		t.Errorf("WantRunning/LoggedOut patch = %+v; want WantRunning=true, LoggedOut=false", p)
	}
	if len(starts) != 1 || starts[0].AuthKey != "tskey-fresh" {
		t.Errorf("startOpts = %+v; want AuthKey=tskey-fresh", starts)
	}

	got := mgr.Status()
	if !got.Connected || got.RemoteURL != "https://100.64.0.9:443" || got.Error != "" {
		t.Errorf("Status() = %+v; want connected at https://100.64.0.9:443", got)
	}
}

// TestStatus_ReportsStartFailureUntilDisable verifies that a failed start
// (such as an unreachable tailscaled socket) is recorded for Status to report,
// and that Disable clears it (#1815).
func TestStatus_ReportsStartFailureUntilDisable(t *testing.T) {
	missing := filepath.Join(t.TempDir(), "missing.sock")
	mgr := NewManager(nil)
	mgr.socketPath = missing

	if err := mgr.Start("tskey-test"); err == nil {
		t.Fatal("Start() = nil; want error when tailscaled socket is missing")
	}
	if got := mgr.Status(); got.Error == "" || !strings.Contains(got.Error, missing) || got.Connected || got.RemoteURL != "" {
		t.Errorf("Status() after failed start = %+v; want socket error and not connected", got)
	}

	if err := mgr.Disable(); err != nil {
		t.Fatalf("Disable() = %v", err)
	}
	if got := mgr.Status(); got.Error != "" || got.Connected {
		t.Errorf("Status() after Disable = %+v; want empty error and not connected", got)
	}
}

// TestDisable_LogsOutAndFallsBackOnError verifies Disable calls Logout and, if
// Logout fails on a live tailscaled, falls back to WantRunning=false.
func TestDisable_LogsOutAndFallsBackOnError(t *testing.T) {
	mock := startMockTailscaled(t, localStatus{
		BackendState: stateRunning,
		HaveNodeKey:  true,
		TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.7")},
	})
	mgr := NewManager(nil)
	mgr.socketPath = mock.socketPath

	if err := mgr.Start("tskey-ok"); err != nil {
		t.Fatalf("Start: %v", err)
	}
	if err := mgr.Disable(); err != nil {
		t.Fatalf("Disable: %v", err)
	}
	if mgr.IsRunning() {
		t.Error("IsRunning() = true after Disable; want false")
	}
	mock.mu.Lock()
	logouts := mock.logoutCalls
	mock.mu.Unlock()
	if logouts != 1 {
		t.Errorf("logoutCalls = %d; want 1", logouts)
	}

	// If Logout returns HTTP 500, Disable still succeeds and sets WantRunning=false.
	mock.mu.Lock()
	mock.logoutErr = http.StatusInternalServerError
	mock.prefsPatch = nil
	mock.mu.Unlock()

	if err := mgr.Disable(); err != nil {
		t.Fatalf("Disable with logout error = %v; want nil", err)
	}
	mock.mu.Lock()
	patches := append([]localPrefsPatch(nil), mock.prefsPatch...)
	mock.mu.Unlock()
	if len(patches) != 1 || !patches[0].WantRunningSet || patches[0].WantRunning {
		t.Errorf("fallback prefs patch = %+v; want WantRunning=false", patches)
	}
}

// TestEnable_ProvisionsDespitePersistedState verifies Enable asks for a fresh
// key even though tailscaled reports HaveNodeKey=true (#2469).
func TestEnable_ProvisionsDespitePersistedState(t *testing.T) {
	mock := startMockTailscaled(t, localStatus{BackendState: stateStopped, HaveNodeKey: true})
	mgr := NewManager(nil)
	mgr.socketPath = mock.socketPath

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

// TestSuperviseLogin_ReEnrollsWhenSavedKeyRejected verifies that when
// EnsureStarted reuses a saved node key and control responds with NeedsLogin +
// AuthURL, superviseLogin re-enrolls once with a fresh key (#2466).
func TestSuperviseLogin_ReEnrollsWhenSavedKeyRejected(t *testing.T) {
	origPoll, origTimeout := loginPollInterval, loginTimeout
	loginPollInterval = 5 * time.Millisecond
	loginTimeout = 2 * time.Second
	t.Cleanup(func() {
		loginPollInterval = origPoll
		loginTimeout = origTimeout
	})

	mock := startMockTailscaled(t, localStatus{
		BackendState: stateStopped,
		HaveNodeKey:  true,
	})
	mock.onStart = func(opts localStartOptions) {
		if opts.AuthKey == "" {
			// Saved key rejected by control.
			mock.setStatus(localStatus{
				BackendState: stateNeedsLogin,
				AuthURL:      "https://control/login/1",
			})
			return
		}
		mock.setStatus(localStatus{
			BackendState: stateRunning,
			HaveNodeKey:  true,
			TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.10")},
		})
	}

	settings := settingsutil.NewStore(dbtest.NewDB(t).Queries)
	if err := settings.SetRemoteAccess(true); err != nil {
		t.Fatalf("SetRemoteAccess: %v", err)
	}
	if err := settings.SetHousehold("household", "token"); err != nil {
		t.Fatalf("SetHousehold: %v", err)
	}
	mgr := NewManager(settings)
	mgr.socketPath = mock.socketPath
	t.Cleanup(mgr.Stop)

	var provisioned atomic.Int32
	if err := mgr.EnsureStarted(0, false, func() (string, error) {
		provisioned.Add(1)
		return "tskey-re-enroll", nil
	}); err != nil {
		t.Fatalf("EnsureStarted: %v", err)
	}

	deadline := time.Now().Add(time.Second)
	for time.Now().Before(deadline) {
		if st := mgr.Status(); st.Connected && st.RemoteURL == "https://100.64.0.10:443" {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	if provisioned.Load() != 1 {
		t.Errorf("provisioned = %d; want 1 fresh key on re-enroll", provisioned.Load())
	}
	if st := mgr.Status(); !st.Connected || st.RemoteURL != "https://100.64.0.10:443" {
		t.Errorf("Status() = %+v; want connected after re-enroll", st)
	}
}

// TestNodeHostname verifies the Tailscale hostname is per device and stable,
// and never the shared "quark" every node used before #2358.
func TestNodeHostname(t *testing.T) {
	id := strings.Repeat("ab12", 16)
	if got := nodeHostname(id); got != "quark-ab12ab12" {
		t.Errorf("nodeHostname() = %q; want quark-ab12ab12", got)
	}
	if nodeHostname(id) == nodeHostname(strings.Repeat("cd34", 16)) {
		t.Error("two device IDs gave one hostname")
	}
}
