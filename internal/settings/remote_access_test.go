package settings_test

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/settings"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/gin-gonic/gin"
)

// fakeRemote is a RemoteStatus with fixed answers.
type fakeRemote struct {
	enrolled, canPair bool
	status            settings.StatusResult
}

func (f fakeRemote) Enrolled() bool                { return f.enrolled }
func (f fakeRemote) CanPairDevices() bool          { return f.canPair }
func (f fakeRemote) Status() settings.StatusResult { return f.status }

func TestDiagnose(t *testing.T) {
	at := time.Date(2026, 12, 14, 9, 0, 0, 0, time.UTC)
	contact := at.Add(-time.Minute)
	connected := fakeRemote{
		enrolled: true,
		canPair:  true,
		status: settings.StatusResult{
			Connected:   true,
			RemoteURL:   "https://100.64.0.7:443",
			State:       settings.NodeConnected,
			LastContact: contact,
		},
	}

	t.Run("requested and connected", func(t *testing.T) {
		probed := ""
		got := settings.Diagnose(context.Background(), settings.DiagnoseParams{
			Requested: true,
			Remote:    connected,
			Test:      true,
			Probe:     func(_ context.Context, url string) bool { probed = url; return true },
			Now:       func() time.Time { return at },
		})
		want := settings.RemoteAccessDiagnostics{
			Available: true,
			Requested: true, Enabled: true, SetUp: true, CanPairDevices: true,
			Connected: true, State: settings.NodeConnected, AddressAssigned: true,
			LastContact: contact, Test: &settings.ConnectionTest{Answering: true, At: at}, CheckedAt: at,
		}
		if got.Test == nil || *got.Test != *want.Test {
			t.Fatalf("Test = %+v; want %+v", got.Test, want.Test)
		}
		got.Test, want.Test = nil, nil
		if got != want {
			t.Errorf("Diagnose() = %+v; want %+v", got, want)
		}
		if probed != "https://100.64.0.7:443" {
			t.Errorf("probed %q; want the remote address", probed)
		}
	})

	t.Run("requested before setup", func(t *testing.T) {
		got := settings.Diagnose(context.Background(), settings.DiagnoseParams{
			Requested: true,
			Remote:    fakeRemote{status: settings.StatusResult{State: settings.NodeStopped}},
		})
		if got.Enabled || !got.NeedsSetup || got.SetUp || got.State != settings.NodeStopped || got.Test != nil {
			t.Errorf("Diagnose() = %+v; want requested, needs setup, stopped, no test", got)
		}
	})

	t.Run("no address fails the test without dialing", func(t *testing.T) {
		got := settings.Diagnose(context.Background(), settings.DiagnoseParams{
			Requested: true,
			Remote: fakeRemote{enrolled: true, status: settings.StatusResult{
				State: settings.NodeFailed, Problem: settings.ProblemKeyRejected, Error: "raw diagnostic",
			}},
			Test:  true,
			Probe: func(context.Context, string) bool { t.Error("probed with no address"); return true },
		})
		if got.Test == nil || got.Test.Answering || got.Problem != settings.ProblemKeyRejected || got.AddressAssigned {
			t.Errorf("Diagnose() = %+v; want a failed test, keyRejected, no address", got)
		}
	})

	t.Run("a status without a state reads from connected", func(t *testing.T) {
		got := settings.Diagnose(context.Background(), settings.DiagnoseParams{
			Remote: fakeRemote{status: settings.StatusResult{Connected: true}},
		})
		if got.State != settings.NodeConnected {
			t.Errorf("State = %q; want connected", got.State)
		}
	})
}

func TestProbeRemoteURL(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "https://elsewhere.invalid/", http.StatusFound)
	}))
	defer ts.Close()
	if !settings.ProbeRemoteURL(context.Background(), ts.URL) {
		t.Error("ProbeRemoteURL(redirecting server) = false; want true without following")
	}
	// The Quark's own self-signed certificate answers too: the probe asks
	// whether it listens, not whether a CA vouches for it (#5245).
	tlsServer := httptest.NewTLSServer(http.NotFoundHandler())
	defer tlsServer.Close()
	if !settings.ProbeRemoteURL(context.Background(), tlsServer.URL) {
		t.Error("ProbeRemoteURL(self-signed TLS server) = false; want true")
	}
	closed := httptest.NewServer(http.NotFoundHandler())
	url := closed.URL
	closed.Close()
	if settings.ProbeRemoteURL(context.Background(), url) {
		t.Error("ProbeRemoteURL(closed server) = true; want false")
	}
}

// TestGetRemoteAccessDiagnostics_LeaksNothing reads diagnostics through the
// admin router with test=true against a listener standing in for the Quark's
// remote address, and checks the answer names no household, token, address
// or raw error (#3613).
func TestGetRemoteAccessDiagnostics_LeaksNothing(t *testing.T) {
	quark := httptest.NewServer(http.NotFoundHandler())
	defer quark.Close()

	store := testkit.NewSettingsStore(t)
	if err := store.SetRemoteAccess(true); err != nil {
		t.Fatal(err)
	}
	if err := store.SetHousehold("household-secret-name", "token-secret-value"); err != nil {
		t.Fatal(err)
	}
	t.Setenv("QUARK_HEADSCALE_URL", "")
	remote := settings.NewManager(store)
	t.Cleanup(remote.SetStatusForTesting(settings.StatusResult{
		Connected: true,
		RemoteURL: quark.URL,
		State:     settings.NodeConnected,
		Error:     "dial tcp 192.168.1.20:41641: tskey-auth-kSECRET",
	}))
	engine := testkit.NewTestEngine(testkit.WithRouter(settings.NewAdminRouter(settings.Deps{
		Remote:   remote,
		Settings: store,
	})))

	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodGet, "/api/v1/settings/remote-access/diagnostics?test=true", nil)
	engine.ServeHTTP(w, req)
	if w.Code != http.StatusOK {
		t.Fatalf("status = %d; body %s", w.Code, w.Body.String())
	}
	body := w.Body.String()
	for _, secret := range []string{"household-secret-name", "token-secret-value", strings.TrimPrefix(quark.URL, "http://"), "192.168.1.20", "tskey", "quark-"} {
		if strings.Contains(body, secret) {
			t.Errorf("diagnostics contain %q: %s", secret, body)
		}
	}
	var got settings.RemoteAccessDiagnostics
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	if !got.Requested || !got.Enabled || !got.SetUp || !got.CanPairDevices || !got.Connected ||
		got.State != settings.NodeConnected || !got.AddressAssigned || got.Test == nil || !got.Test.Answering {
		t.Errorf("diagnostics = %+v; want on, set up, connected, answering", got)
	}
}

var _ settings.RemoteStatus = (*settings.Manager)(nil)

type pairHarness struct {
	engine   *gin.Engine
	settings *settingsutil.Store
	remote   *settings.Manager
}

// newPairHarness mounts the non-admin settings router the way routes.go does,
// with username standing in for what requireAuth puts on the context; empty
// means an unauthenticated request. The Quark starts enrolled, on, and
// connected; each test turns off what it is about.
func newPairHarness(t *testing.T, username string) pairHarness {
	t.Helper()
	return newPairHarnessWith(t, func(*gin.Context) string { return username })
}

// newPairHarnessWith is newPairHarness with the username read from each
// request, so one engine can serve several accounts.
func newPairHarnessWith(t *testing.T, username func(*gin.Context) string) pairHarness {
	t.Helper()
	store := testkit.NewSettingsStore(t)
	if err := store.SetRemoteAccess(true); err != nil {
		t.Fatal(err)
	}
	if err := store.SetHousehold("household-abc", "token-abc"); err != nil {
		t.Fatal(err)
	}
	remote := settings.NewManager(store)
	t.Cleanup(remote.SetStatusForTesting(settings.StatusResult{Connected: true, RemoteURL: "https://100.64.0.7:443"}))
	t.Setenv("QUARK_HEADSCALE_URL", "")

	limiter := ratelimitutil.NewWithRate(settings.PairDeviceRate, settings.PairDeviceBurst)
	engine := testkit.NewTestEngine(
		testkit.WithMiddleware(func(c *gin.Context) {
			if name := username(c); name != "" {
				c = ctxutil.With(c, "username", name)
			}
			c.Next()
		}),
		testkit.WithRouter(settings.NewRouter(settings.Deps{
			PairDeviceRateLimiter: limiter,
			Remote:                remote,
			Settings:              store,
		})),
	)
	return pairHarness{engine: engine, settings: store, remote: remote}
}

// fakeProvisioner stands in for the provisioning service (provisioning/ in
// autobutler-org/iac) in pair mode and counts the requests it answers.
func fakeProvisioner(t *testing.T) *int {
	t.Helper()
	calls := 0
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls++
		var req struct {
			DeviceID       string `json:"device_id"`
			Household      string `json:"household"`
			HouseholdToken string `json:"household_token"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			t.Errorf("decode provision request: %v", err)
		}
		if req.Household != "household-abc" || req.HouseholdToken != "token-abc" || !strings.HasPrefix(req.DeviceID, "pair-") {
			t.Errorf("provision request = %+v; want pair mode with the stored household and a device id", req)
		}
		_ = json.NewEncoder(w).Encode(map[string]string{
			"auth_key": "hskey-phone", "household": req.Household, "household_token": req.HouseholdToken,
		})
	}))
	t.Cleanup(ts.Close)
	t.Setenv("QUARK_PROVISIONING_URL", ts.URL+"/provision")
	return &calls
}

const pairPath = "/api/v1/settings/remote-access/devices"

func TestPairDevice_NonAdminGetsKey(t *testing.T) {
	h := newPairHarness(t, "alice")
	calls := fakeProvisioner(t)

	w := doSettingsReq(h.engine, http.MethodPost, pairPath, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("POST returned %d; want 200: %s", w.Code, w.Body.String())
	}
	var got settings.PairDeviceResponse
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	want := settings.PairDeviceResponse{
		AuthKey:      "hskey-phone",
		ControlURL:   "https://quark.ts.autobutler.org",
		QuarkAddress: "https://100.64.0.7:443",
	}
	if got != want {
		t.Errorf("response = %+v; want %+v", got, want)
	}
	if *calls != 1 {
		t.Errorf("provisioning service called %d times; want 1", *calls)
	}
}

// TestPairDevice_Refusals verifies each state a key could not be used in is
// refused with a message saying what to do, without asking for a key.
func TestPairDevice_Refusals(t *testing.T) {
	cases := []struct {
		name    string
		arrange func(t *testing.T, h pairHarness)
		code    int
		message string
	}{
		{"custom tailnet", func(t *testing.T, _ pairHarness) {
			t.Setenv("QUARK_HEADSCALE_URL", "https://headscale.example.com")
			t.Setenv("QUARK_PROVISIONING_URL", "")
		}, http.StatusConflict, "add the device there"},
		{"remote access off", func(t *testing.T, h pairHarness) {
			if err := h.settings.SetRemoteAccess(false); err != nil {
				t.Fatal(err)
			}
		}, http.StatusConflict, "ask an admin to turn it on"},
		{"no household", func(t *testing.T, h pairHarness) {
			if err := h.settings.SetHousehold("", ""); err != nil {
				t.Fatal(err)
			}
		}, http.StatusConflict, "turn remote access off and on again"},
		{"still connecting", func(t *testing.T, h pairHarness) {
			t.Cleanup(h.remote.SetStatusForTesting(settings.StatusResult{}))
		}, http.StatusServiceUnavailable, "try again in a moment"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			h := newPairHarness(t, "alice")
			calls := fakeProvisioner(t)
			tc.arrange(t, h)

			w := doSettingsReq(h.engine, http.MethodPost, pairPath, nil)
			if w.Code != tc.code || !strings.Contains(w.Body.String(), tc.message) {
				t.Errorf("POST returned %d %s; want %d saying %q", w.Code, w.Body.String(), tc.code, tc.message)
			}
			if *calls != 0 {
				t.Errorf("provisioning service called %d times; want none", *calls)
			}
		})
	}
}

func TestPairDevice_Unauthenticated(t *testing.T) {
	h := newPairHarness(t, "")
	calls := fakeProvisioner(t)

	if w := doSettingsReq(h.engine, http.MethodPost, pairPath, nil); w.Code != http.StatusUnauthorized {
		t.Errorf("POST returned %d; want 401", w.Code)
	}
	if *calls != 0 {
		t.Errorf("provisioning service called %d times; want none", *calls)
	}
}

// TestPairDevice_LimitedPerAccount verifies one account cannot spend the
// household's key budget at the provisioning service (#3785): past
// remoteutil.PairDeviceBurst it is refused with 429 without a provisioning
// call, and another account still pairs.
func TestPairDevice_LimitedPerAccount(t *testing.T) {
	h := newPairHarnessWith(t, func(c *gin.Context) string {
		return c.GetHeader("X-Test-User")
	})
	calls := fakeProvisioner(t)
	pair := func(user string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(http.MethodPost, pairPath, nil)
		req.Header.Set("X-Test-User", user)
		w := httptest.NewRecorder()
		h.engine.ServeHTTP(w, req)
		return w
	}

	for i := range settings.PairDeviceBurst {
		if w := pair("alice"); w.Code != http.StatusOK {
			t.Fatalf("pair %d returned %d; want 200: %s", i+1, w.Code, w.Body.String())
		}
	}
	w := pair("alice")
	if w.Code != http.StatusTooManyRequests || !strings.Contains(w.Body.String(), "wait a while") {
		t.Errorf("pair past the limit returned %d %s; want 429 saying to wait", w.Code, w.Body.String())
	}
	if *calls != settings.PairDeviceBurst {
		t.Errorf("provisioning service called %d times; want %d", *calls, settings.PairDeviceBurst)
	}
	if w := pair("bob"); w.Code != http.StatusOK {
		t.Errorf("another account's pair returned %d; want 200: %s", w.Code, w.Body.String())
	}
}

// TestPairDevice_RefusalSpendsNothing verifies a request refused before the
// provisioning service is not counted against the account.
func TestPairDevice_RefusalSpendsNothing(t *testing.T) {
	h := newPairHarnessWith(t, func(*gin.Context) string { return "alice" })
	fakeProvisioner(t)
	restore := h.remote.SetStatusForTesting(settings.StatusResult{})
	for range settings.PairDeviceBurst + 1 {
		if w := doSettingsReq(h.engine, http.MethodPost, pairPath, nil); w.Code != http.StatusServiceUnavailable {
			t.Fatalf("POST while connecting returned %d; want 503", w.Code)
		}
	}
	restore()
	t.Cleanup(h.remote.SetStatusForTesting(settings.StatusResult{Connected: true, RemoteURL: "https://100.64.0.7:443"}))

	if w := doSettingsReq(h.engine, http.MethodPost, pairPath, nil); w.Code != http.StatusOK {
		t.Errorf("POST once connected returned %d; want 200: %s", w.Code, w.Body.String())
	}
}

const measurePath = "/api/v1/settings/remote-access/measure"

// measureEngine mounts the settings routes for a signed-in member. The
// server's auth middleware, not the handler, turns a signed-out caller away.
func measureEngine() *gin.Engine {
	return testkit.NewTestEngine(
		testkit.WithMiddleware(func(c *gin.Context) {
			ctxutil.With(c, "principal", accessutil.Principal{UserID: 2, IsAdmin: false})
		}),
		testkit.WithRouter(settings.NewRouter(settings.Deps{})),
	)
}

// TestRemoteAccessMeasure_SendsExactlyTheBytesAsked pins what the app times
// (#4469): the size it asked for, declared up front, never cached, to any
// signed-in account.
func TestRemoteAccessMeasure_SendsExactlyTheBytesAsked(t *testing.T) {
	// 150000 is more than two blocks, so the payload wraps the block.
	for _, n := range []int{1, 150000} {
		w := testkit.DoJSON(measureEngine(), http.MethodGet, measurePath+"?bytes="+strconv.Itoa(n), nil)
		if w.Code != http.StatusOK {
			t.Fatalf("bytes=%d: status = %d, want 200: %s", n, w.Code, w.Body.String())
		}
		if got := w.Body.Len(); got != n {
			t.Errorf("bytes=%d: body is %d bytes", n, got)
		}
		if got := w.Header().Get("Content-Length"); got != strconv.Itoa(n) {
			t.Errorf("bytes=%d: Content-Length = %q", n, got)
		}
		if got := w.Header().Get("Content-Type"); got != "application/octet-stream" {
			t.Errorf("bytes=%d: Content-Type = %q", n, got)
		}
		if got := w.Header().Get("Cache-Control"); got != "no-store" {
			t.Errorf("bytes=%d: Cache-Control = %q", n, got)
		}
	}
}

// TestRemoteAccessMeasure_DefaultsToTenMiB is the size the measurement
// plan times when the app names none.
func TestRemoteAccessMeasure_DefaultsToTenMiB(t *testing.T) {
	w := testkit.DoJSON(measureEngine(), http.MethodGet, measurePath, nil)
	if w.Code != http.StatusOK || w.Body.Len() != 10<<20 {
		t.Fatalf("status = %d with %d bytes, want 200 with %d", w.Code, w.Body.Len(), 10<<20)
	}
}

// TestRemoteAccessMeasure_PayloadDoesNotCompress guards the number itself: a
// payload of zeros would shrink under any compression on the way and report
// a speed the connection does not have.
func TestRemoteAccessMeasure_PayloadDoesNotCompress(t *testing.T) {
	w := testkit.DoJSON(measureEngine(), http.MethodGet, measurePath+"?bytes=4096", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200", w.Code)
	}
	if bytes.Count(w.Body.Bytes(), []byte{0}) > 256 {
		t.Errorf("payload is mostly zeros")
	}
}

// TestRemoteAccessMeasure_RefusesBadSizes bounds one check: nothing, a
// negative, a non-number, and anything over 32 MiB are refused.
func TestRemoteAccessMeasure_RefusesBadSizes(t *testing.T) {
	for _, raw := range []string{"0", "-1", "ten", "1.5", strconv.Itoa(32<<20 + 1)} {
		w := testkit.DoJSON(measureEngine(), http.MethodGet, measurePath+"?bytes="+raw, nil)
		if w.Code != http.StatusBadRequest {
			t.Errorf("bytes=%s: status = %d, want 400", raw, w.Code)
		}
	}
}
