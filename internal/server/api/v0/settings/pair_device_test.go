package v0_settings_test

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	v0_settings "github.com/autobutler-org/quark/internal/server/api/v0/settings"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/remoteutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/gin-gonic/gin"
)

type pairHarness struct {
	engine   *gin.Engine
	settings *settingsutil.Store
	remote   *remoteutil.Manager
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
	settings := testkit.NewSettingsStore(t)
	if err := settings.SetRemoteAccess(true); err != nil {
		t.Fatal(err)
	}
	if err := settings.SetHousehold("household-abc", "token-abc"); err != nil {
		t.Fatal(err)
	}
	remote := remoteutil.NewManager(settings)
	t.Cleanup(remote.SetStatusForTesting(remoteutil.StatusResult{Connected: true, RemoteURL: "http://100.64.0.7:80"}))
	t.Setenv("QUARK_HEADSCALE_URL", "")

	limiter := ratelimitutil.NewWithRate(remoteutil.PairDeviceRate, remoteutil.PairDeviceBurst)
	engine := testkit.NewTestEngine(
		testkit.WithMiddleware(func(c *gin.Context) {
			if name := username(c); name != "" {
				c = ctxutil.With(c, "username", name)
			}
			c.Next()
		}),
		testkit.WithRouter(v0_settings.NewRouter(v0_settings.Deps{
			PairDeviceRateLimiter: limiter,
			Remote:                remote,
			Settings:              settings,
		})),
	)
	return pairHarness{engine: engine, settings: settings, remote: remote}
}

// fakeProvisioner stands in for cmd/provisioning in pair mode and counts the
// requests it answers.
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

const pairPath = "/api/v0/settings/remote-access/devices"

func TestPairDevice_NonAdminGetsKey(t *testing.T) {
	h := newPairHarness(t, "alice")
	calls := fakeProvisioner(t)

	w := doSettingsReq(h.engine, http.MethodPost, pairPath, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("POST returned %d; want 200: %s", w.Code, w.Body.String())
	}
	var got v0_settings.PairDeviceResponse
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	want := v0_settings.PairDeviceResponse{
		AuthKey:      "hskey-phone",
		ControlURL:   "https://quark.ts.autobutler.org",
		QuarkAddress: "http://100.64.0.7:80",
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
			t.Cleanup(h.remote.SetStatusForTesting(remoteutil.StatusResult{}))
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

	for i := range remoteutil.PairDeviceBurst {
		if w := pair("alice"); w.Code != http.StatusOK {
			t.Fatalf("pair %d returned %d; want 200: %s", i+1, w.Code, w.Body.String())
		}
	}
	w := pair("alice")
	if w.Code != http.StatusTooManyRequests || !strings.Contains(w.Body.String(), "wait a while") {
		t.Errorf("pair past the limit returned %d %s; want 429 saying to wait", w.Code, w.Body.String())
	}
	if *calls != remoteutil.PairDeviceBurst {
		t.Errorf("provisioning service called %d times; want %d", *calls, remoteutil.PairDeviceBurst)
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
	restore := h.remote.SetStatusForTesting(remoteutil.StatusResult{})
	for range remoteutil.PairDeviceBurst + 1 {
		if w := doSettingsReq(h.engine, http.MethodPost, pairPath, nil); w.Code != http.StatusServiceUnavailable {
			t.Fatalf("POST while connecting returned %d; want 503", w.Code)
		}
	}
	restore()
	t.Cleanup(h.remote.SetStatusForTesting(remoteutil.StatusResult{Connected: true, RemoteURL: "http://100.64.0.7:80"}))

	if w := doSettingsReq(h.engine, http.MethodPost, pairPath, nil); w.Code != http.StatusOK {
		t.Errorf("POST once connected returned %d; want 200: %s", w.Code, w.Body.String())
	}
}
