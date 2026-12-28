package settings

import (
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/feeds"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/gin-gonic/gin"
)

// remoteHarness is a Quark with a mock tailscaled and a provisioning service
// that mints one household per service.
type remoteHarness struct {
	t         *testing.T
	store     *settingsutil.Store
	mock      *mockTailscaled
	mgr       *Manager
	admin     *gin.Engine
	member    *gin.Engine
	provision *httptest.Server
	asked     []provisionRequest
}

func newRemoteHarness(t *testing.T) *remoteHarness {
	t.Helper()
	t.Setenv(controlURLEnv, "")
	t.Setenv(provisioningURLEnv, "")
	t.Setenv(allowInsecureEnv, "true")
	h := &remoteHarness{t: t, store: settingsutil.NewStore(dbtest.NewDB(t).Queries)}
	h.provision = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var req provisionRequest
		_ = json.NewDecoder(r.Body).Decode(&req)
		h.asked = append(h.asked, req)
		_ = json.NewEncoder(w).Encode(provisionResponse{AuthKey: "hskey-minted", Household: "household-custom", HouseholdToken: "secret-token"})
	}))
	t.Cleanup(h.provision.Close)
	h.mock = startMockTailscaled(t, localStatus{BackendState: stateStopped})
	h.mock.onStart = func(opts localStartOptions) {
		h.mock.mu.Lock()
		haveKey := h.mock.status.HaveNodeKey
		h.mock.mu.Unlock()
		if haveKey || opts.AuthKey != "" {
			h.mock.setStatus(runningStatus())
			return
		}
		h.mock.setStatus(localStatus{BackendState: stateNeedsLogin})
	}
	h.mock.onLogin = func() {
		h.mock.mu.Lock()
		defer h.mock.mu.Unlock()
		if h.mock.status.BackendState == stateNeedsLogin {
			h.mock.status.AuthURL = "https://login.example/a/1"
		}
	}
	h.reboot()
	return h
}

func runningStatus() localStatus {
	return localStatus{BackendState: stateRunning, HaveNodeKey: true, TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.7")}}
}

// reboot replaces the Manager and routers, keeping the database and tailscaled.
func (h *remoteHarness) reboot() {
	if h.mgr != nil {
		h.mgr.Stop()
	}
	h.mgr = NewManager(h.store)
	h.mgr.socketPath = h.mock.socketPath
	h.t.Cleanup(h.mgr.Stop)
	deps := Deps{Settings: h.store, Remote: h.mgr, PairDeviceRateLimiter: ratelimitutil.NewWithRate(PairDeviceRate, PairDeviceBurst)}
	engine := func(isAdmin bool) *gin.Engine {
		return testkit.NewTestEngine(testkit.WithMiddleware(func(c *gin.Context) {
			c = ctxutil.With(c, "username", "alice")
			ctxutil.With(c, "principal", accessutil.Principal{UserID: 1, IsAdmin: isAdmin}).Next()
		}), testkit.WithRouter(NewRouter(deps), NewAdminRouter(deps)))
	}
	h.admin, h.member = engine(true), engine(false)
}

func (h *remoteHarness) boot() {
	h.t.Helper()
	if err := h.mgr.EnsureStarted(0, false, func() (string, error) {
		result, err := Enroll(h.store)
		return result.AuthKey, err
	}); err != nil {
		h.t.Fatalf("EnsureStarted: %v", err)
	}
}

func (h *remoteHarness) put(body string, code int) string {
	h.t.Helper()
	w := testkit.DoJSON(h.admin, http.MethodPut, "/api/v1/settings/remote-access/config", body)
	if w.Code != code {
		h.t.Fatalf("PUT %s = %d: %s; want %d", body, w.Code, w.Body.String(), code)
	}
	return w.Body.String()
}

func (h *remoteHarness) get(engine *gin.Engine) RemoteAccessResponse {
	h.t.Helper()
	w := testkit.DoJSON(engine, http.MethodGet, "/api/v1/settings/remote-access", "")
	var got RemoteAccessResponse
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		h.t.Fatalf("decode %s: %v", w.Body.String(), err)
	}
	return got
}

func (h *remoteHarness) lastControlURL() string {
	h.mock.mu.Lock()
	defer h.mock.mu.Unlock()
	for i := len(h.mock.prefsPatch) - 1; i >= 0; i-- {
		if h.mock.prefsPatch[i].ControlURLSet {
			return h.mock.prefsPatch[i].ControlURL
		}
	}
	return ""
}

// TestConfigure_Transitions walks default, custom Headscale, own tailnet and
// back, checking what tailscaled joins, what is stored, and what GET says.
func TestConfigure_Transitions(t *testing.T) {
	h := newRemoteHarness(t)
	if err := h.store.SetHousehold("household-autobutler", "old-token"); err != nil {
		t.Fatal(err)
	}
	if got := h.get(h.admin); got.Mode != "autobutler" || got.ControlURL != defaultControlURL {
		t.Errorf("default GET = %+v; want autobutler at %s", got, defaultControlURL)
	}

	body := h.put(`{"mode":"custom_headscale","controlUrl":"https://hs.example.org/","provisioningUrl":"`+h.provision.URL+`/provision"}`, http.StatusOK)
	if strings.Contains(body, "secret-token") || strings.Contains(body, "hskey") {
		t.Errorf("PUT response carries a credential: %s", body)
	}
	if len(h.asked) != 1 || h.asked[0].Household != "" || h.asked[0].HouseholdToken != "" {
		t.Errorf("provision requests = %+v; want one without the old service's household", h.asked)
	}
	got := h.get(h.member)
	if !got.Enabled || !got.Connected || got.Mode != "custom_headscale" || got.ControlURL != "https://hs.example.org" || got.Household != "household-custom" {
		t.Errorf("custom Headscale GET = %+v", got)
	}
	if h.lastControlURL() != "https://hs.example.org" || !h.mgr.CanPairDevices() {
		t.Errorf("control = %q, CanPairDevices = %v; want the custom server and pairing", h.lastControlURL(), h.mgr.CanPairDevices())
	}
	w := testkit.DoJSON(h.member, http.MethodPost, "/api/v1/settings/remote-access/devices", "")
	var pair PairDeviceResponse
	if err := json.Unmarshal(w.Body.Bytes(), &pair); err != nil || w.Code != http.StatusOK || pair.ControlURL != "https://hs.example.org" || pair.AuthKey != "hskey-minted" {
		t.Errorf("pair = %d %s; want a key for the custom server", w.Code, w.Body.String())
	}

	h.put(`{"mode":"custom_tailnet","authKey":"tskey-mine"}`, http.StatusOK)
	got = h.get(h.member)
	if !got.Enabled || !got.Connected || got.Mode != "custom_tailnet" || got.ControlURL != defaultTailnetControlURL || got.Household != "" {
		t.Errorf("own tailnet GET = %+v", got)
	}
	if household, token := h.store.GetHousehold(); household != "" || token != "" || h.mgr.CanPairDevices() {
		t.Errorf("household = %q, %q, CanPairDevices = %v; want forgotten and no pairing", household, token, h.mgr.CanPairDevices())
	}
	if w := testkit.DoJSON(h.member, http.MethodPost, "/api/v1/settings/remote-access/devices", ""); w.Code != http.StatusConflict {
		t.Errorf("pair on own tailnet = %d; want 409", w.Code)
	}

	t.Setenv(provisioningURLEnv, h.provision.URL)
	h.put(`{"mode":"autobutler"}`, http.StatusOK)
	got = h.get(h.member)
	if !got.Enabled || !got.Connected || got.Mode != "autobutler" || got.ControlURL != defaultControlURL || got.Household != "household-custom" {
		t.Errorf("back to default GET = %+v", got)
	}
	if h.lastControlURL() != defaultControlURL || !h.mgr.CanPairDevices() {
		t.Errorf("control = %q, CanPairDevices = %v; want the default server and pairing", h.lastControlURL(), h.mgr.CanPairDevices())
	}
}

// TestManualEnrollment_SurvivesReboot verifies a node that joined with an
// admin's key is still set up after a restart and reuses its saved node key.
func TestManualEnrollment_SurvivesReboot(t *testing.T) {
	cases := map[string]func(h *remoteHarness){
		"default service": func(h *remoteHarness) {
			if w := testkit.DoJSON(h.admin, http.MethodPost, "/api/v1/settings/remote-access", `{"authKey":"hskey-mine"}`); w.Code != http.StatusOK {
				h.t.Fatalf("POST = %d: %s", w.Code, w.Body.String())
			}
		},
		"custom Headscale": func(h *remoteHarness) {
			h.put(`{"mode":"custom_headscale","controlUrl":"https://hs.example.org","authKey":"hskey-mine"}`, http.StatusOK)
		},
		"own tailnet": func(h *remoteHarness) {
			h.put(`{"mode":"custom_tailnet","authKey":"tskey-mine"}`, http.StatusOK)
		},
	}
	for name, join := range cases {
		t.Run(name, func(t *testing.T) {
			h := newRemoteHarness(t)
			join(h)
			control := h.lastControlURL()
			h.mock.setStatus(localStatus{BackendState: stateStopped, HaveNodeKey: true})
			h.mock.mu.Lock()
			h.mock.startOpts, h.mock.prefsPatch, h.mock.loginCalls = nil, nil, 0
			h.mock.mu.Unlock()

			h.reboot()
			h.boot()
			if got := h.get(h.admin); !got.Enabled || got.NeedsSetup || !got.Connected {
				t.Errorf("GET after reboot = %+v; want on and connected", got)
			}
			if h.lastControlURL() != control {
				t.Errorf("control after reboot = %q; want %q", h.lastControlURL(), control)
			}
			h.mock.mu.Lock()
			defer h.mock.mu.Unlock()
			if len(h.mock.startOpts) != 1 || h.mock.startOpts[0].AuthKey != "" || h.mock.loginCalls != 0 {
				t.Errorf("starts = %+v, logins = %d; want one start on the saved node key", h.mock.startOpts, h.mock.loginCalls)
			}
			if len(h.asked) != 0 {
				t.Errorf("provisioning asked %d times; want none", len(h.asked))
			}
		})
	}
}

// TestInteractiveLogin_StaysUpForTheAdmin verifies a keyless join waits at the
// login URL, across a reboot too, instead of being stopped as rejected, and
// that only an admin is shown the URL.
func TestInteractiveLogin_StaysUpForTheAdmin(t *testing.T) {
	origPoll := loginPollInterval
	loginPollInterval = time.Millisecond
	t.Cleanup(func() { loginPollInterval = origPoll })
	h := newRemoteHarness(t)

	h.put(`{"mode":"custom_tailnet"}`, http.StatusOK)
	for _, stage := range []string{"after the switch", "after a reboot"} {
		time.Sleep(50 * time.Millisecond) // room for a supervisor to stop it
		got := h.get(h.admin)
		if !h.mgr.IsRunning() || !got.Enabled || got.Connected || got.Error != "" || got.AuthURL != "https://login.example/a/1" {
			t.Errorf("%s: running %v, GET = %+v; want it waiting at the login URL", stage, h.mgr.IsRunning(), got)
		}
		if state := h.mgr.Status().State; state != NodeConnecting {
			t.Errorf("%s: state = %q; want connecting", stage, state)
		}
		if got := h.get(h.member); got.AuthURL != "" {
			t.Errorf("%s: a member was shown the login URL", stage)
		}
		h.reboot()
		h.boot()
	}

	h.mock.setStatus(runningStatus())
	if got := h.get(h.admin); !got.Connected || got.AuthURL != "" {
		t.Errorf("GET once signed in = %+v; want connected with no login URL", got)
	}
}

// TestOwnTailnet_ReportsAFailedLogin verifies a join tailscaled cannot finish
// says so instead of reading as connecting, and recovers with the node (#5865).
func TestOwnTailnet_ReportsAFailedLogin(t *testing.T) {
	h := newRemoteHarness(t)
	h.put(`{"mode":"custom_tailnet","authKey":"tskey-mistyped"}`, http.StatusOK)
	h.mock.setStatus(localStatus{
		BackendState: stateNeedsLogin,
		Health:       []string{"You are logged out. The last login error was: invalid key: tskey-mistyped"},
	})
	if got := h.get(h.admin); !got.Enabled || got.Connected || got.Error != errKeyRejected {
		t.Errorf("GET = %+v; want on, not connected, with the key refused", got)
	}
	if got := h.mgr.Status(); got.State != NodeFailed || got.Problem != ProblemKeyRejected || got.LastFailure.IsZero() {
		t.Errorf("Status() = %+v; want failed, keyRejected, with a failure time", got)
	}

	// Try again starts over without the refused key, which leads to a login URL.
	if w := testkit.DoJSON(h.admin, http.MethodPost, "/api/v1/settings/remote-access", `{}`); w.Code != http.StatusOK {
		t.Fatalf("POST = %d: %s", w.Code, w.Body.String())
	}
	if got := h.get(h.admin); got.Error != "" || got.AuthURL != "https://login.example/a/1" {
		t.Errorf("GET after trying again = %+v; want a login URL and no error", got)
	}

	h.mock.setStatus(runningStatus())
	if got := h.get(h.admin); !got.Connected || got.Error != "" {
		t.Errorf("GET once joined = %+v; want connected with no error", got)
	}
}

// TestConfigure_Validation verifies a refused choice changes nothing, and that
// the provisioning service cannot be a private address.
func TestConfigure_Validation(t *testing.T) {
	h := newRemoteHarness(t)
	t.Setenv(allowInsecureEnv, "")
	const headscale = `{"mode":"custom_headscale","controlUrl":"https://hs.example.org","provisioningUrl":"`
	for _, body := range []string{
		`{}`,
		`{"mode":"direct_wireguard"}`,
		`{"mode":"autobutler","controlUrl":"https://hs.example.org"}`,
		`{"mode":"custom_headscale"}`,
		`{"mode":"custom_tailnet","provisioningUrl":"https://hs.example.org/provision"}`,
		`{"mode":"custom_headscale","controlUrl":"http://hs.example.org"}`,
		`{"mode":"custom_headscale","controlUrl":"ftp://hs.example.org"}`,
		`{"mode":"custom_headscale","controlUrl":"https://"}`,
		`{"mode":"custom_headscale","controlUrl":"https://user:pw@hs.example.org"}`,
		`{"mode":"custom_headscale","controlUrl":"https://hs.example.org?a=b"}`,
		headscale + `http://1.1.1.1/provision"}`,
		headscale + `https://localhost/provision"}`,
		headscale + `https://127.0.0.1/provision"}`,
		headscale + `https://[::1]/provision"}`,
		headscale + `https://[::ffff:127.0.0.1]/provision"}`,
		headscale + `https://192.168.1.1/provision"}`,
		headscale + `https://10.0.0.1/provision"}`,
		headscale + `https://169.254.169.254/provision"}`,
		headscale + `https://100.64.0.1/provision"}`,
	} {
		if got := h.put(body, http.StatusBadRequest); strings.Contains(got, "user:pw") {
			t.Errorf("error repeats the credentials: %s", got)
		}
	}
	if cfg := h.store.GetRemoteAccessConfig(); cfg.Mode != "autobutler" || h.store.GetRemoteAccess() {
		t.Errorf("config = %+v; want the default, still off", cfg)
	}
	h.mock.mu.Lock()
	defer h.mock.mu.Unlock()
	if h.mock.logoutCalls != 0 {
		t.Errorf("logged out %d times on refused choices; want 0", h.mock.logoutCalls)
	}
}

// TestProvisionAuthKey_PublicOnlyRefusesPrivateAddress verifies the address is
// checked when it is dialed, for a name that resolves privately later.
func TestProvisionAuthKey_PublicOnlyRefusesPrivateAddress(t *testing.T) {
	h := newRemoteHarness(t)
	_, err := ProvisionAuthKey(ProvisionAuthKeyParams{URL: h.provision.URL, PublicOnly: true})
	if !errors.Is(err, feeds.ErrForbiddenAddress) || len(h.asked) != 0 {
		t.Errorf("err = %v after %d requests; want the address refused", err, len(h.asked))
	}
}

// TestRemoteConfig_OperatorOverrides verifies the environment wins over what
// is stored, and that a stored choice is refused while it does.
func TestRemoteConfig_OperatorOverrides(t *testing.T) {
	h := newRemoteHarness(t)
	t.Setenv(controlURLEnv, "https://operator.example.org")
	h.put(`{"mode":"custom_tailnet"}`, http.StatusConflict)
	stored := settingsutil.RemoteAccessConfig{Mode: "custom_headscale", ControlURL: "https://hs.example.org", ProvisioningURL: "https://hs.example.org/provision"}
	if cfg := resolveRemoteConfig(stored); cfg.controlURL != "https://operator.example.org" || cfg.provisioningURL != "" {
		t.Errorf("config = %+v; want the operator's server without the stored key service", cfg)
	}
	t.Setenv(provisioningURLEnv, "http://10.0.0.1/provision")
	if cfg := resolveRemoteConfig(settingsutil.RemoteAccessConfig{Mode: "autobutler"}); cfg.mode != "custom_headscale" || cfg.provisioningURL != "http://10.0.0.1/provision" || cfg.publicOnly {
		t.Errorf("config = %+v; want the operator's own key service, private or not", cfg)
	}
}

// TestConfigure_LeavesADeadServer verifies a switch works when the old control
// server cannot confirm the logout: the node registers anew.
func TestConfigure_LeavesADeadServer(t *testing.T) {
	h := newRemoteHarness(t)
	h.mock.setStatus(runningStatus())
	h.mock.mu.Lock()
	h.mock.logoutErr = http.StatusInternalServerError
	h.mock.mu.Unlock()
	h.put(`{"mode":"custom_tailnet","authKey":"tskey-mine"}`, http.StatusOK)
	h.mock.mu.Lock()
	defer h.mock.mu.Unlock()
	if h.mock.loginCalls != 1 || h.mock.startOpts[len(h.mock.startOpts)-1].AuthKey != "tskey-mine" {
		t.Errorf("logins = %d, starts = %+v; want a new registration with the key", h.mock.loginCalls, h.mock.startOpts)
	}
}
