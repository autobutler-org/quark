package settings_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/settings"
	"github.com/autobutler-org/quark/internal/testkit"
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
