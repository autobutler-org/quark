package settings

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
)

var testNodeIPs = []netip.Addr{netip.MustParseAddr("100.64.0.10")}

// runningNode is a node on its last network map, online or not.
func runningNode(online bool, authURL string) localStatus {
	return localStatus{
		BackendState: stateRunning,
		HaveNodeKey:  true,
		AuthURL:      authURL,
		TailscaleIPs: testNodeIPs,
		Self:         &localPeerStatus{Online: online},
	}
}

// recoveryRig is a Manager with remote access on, a mock tailscaled, and a
// connection service whose answer the test picks.
type recoveryRig struct {
	mgr         *Manager
	mock        *mockTailscaled
	settings    *settingsutil.Store
	serviceCode atomic.Int32
	provisioned atomic.Int32
}

func newRecoveryRig(t *testing.T, initial localStatus) *recoveryRig {
	t.Helper()
	origPoll := loginPollInterval
	loginPollInterval = 5 * time.Millisecond
	t.Cleanup(func() { loginPollInterval = origPoll })

	rig := &recoveryRig{
		mock:     startMockTailscaled(t, initial),
		settings: settingsutil.NewStore(dbtest.NewDB(t).Queries),
	}
	rig.serviceCode.Store(http.StatusOK)
	service := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(int(rig.serviceCode.Load()))
	}))
	t.Cleanup(service.Close)
	t.Setenv(controlURLEnv, service.URL)
	t.Setenv(provisioningURLEnv, service.URL+"/provision")
	if err := rig.settings.SetRemoteAccess(true); err != nil {
		t.Fatal(err)
	}
	if err := rig.settings.SetHousehold("household", "token"); err != nil {
		t.Fatal(err)
	}
	rig.mgr = NewManager(rig.settings)
	rig.mgr.socketPath = rig.mock.socketPath
	t.Cleanup(rig.mgr.Stop)
	return rig
}

func (r *recoveryRig) provision() (string, error) {
	r.provisioned.Add(1)
	return "tskey-fresh", nil
}

func (r *recoveryRig) starts() int {
	r.mock.mu.Lock()
	defer r.mock.mu.Unlock()
	return len(r.mock.startOpts)
}

// TestCheckConnection_ReplacedService plays what tailscaled 1.104 does when
// its Headscale server is replaced by an empty one with other keys: it stays
// Running and offline, and asks for a login only once it is started again.
func TestCheckConnection_ReplacedService(t *testing.T) {
	rig := newRecoveryRig(t, runningNode(true, ""))
	rig.mock.onStart = func(opts localStartOptions) {
		if opts.AuthKey == "" {
			rig.mock.setStatus(runningNode(false, "https://control/register/1"))
			return
		}
		rig.mock.setStatus(runningNode(true, ""))
	}
	if err := rig.mgr.EnsureStarted(0, false, rig.provision); err != nil {
		t.Fatal(err)
	}
	if offline, tried := rig.mgr.checkConnection(context.Background(), false, rig.provision); offline || tried {
		t.Fatalf("an online node: offline=%v tried=%v; want it left alone", offline, tried)
	}

	rig.mock.setStatus(runningNode(false, ""))
	offline, tried := rig.mgr.checkConnection(context.Background(), false, rig.provision)
	if !offline || tried {
		t.Fatalf("first look offline: offline=%v tried=%v; want it noted and nothing done", offline, tried)
	}
	if _, tried = rig.mgr.checkConnection(context.Background(), offline, rig.provision); !tried {
		t.Fatal("second look offline did nothing; want the node started again")
	}

	deadline := time.Now().Add(5 * time.Second)
	for rig.provisioned.Load() == 0 || !rig.mgr.IsRunning() || !rig.mgr.Status().Connected {
		if time.Now().After(deadline) {
			t.Fatalf("Status() = %+v after %d keys; want connected with a fresh key", rig.mgr.Status(), rig.provisioned.Load())
		}
		time.Sleep(5 * time.Millisecond)
	}
	if got := rig.provisioned.Load(); got != 1 {
		t.Errorf("asked for %d keys; want 1", got)
	}
}

// TestCheckConnection_OutageLeavesTheNodeAlone verifies a node offline because
// its service is down keeps running: it may still reach its peers.
func TestCheckConnection_OutageLeavesTheNodeAlone(t *testing.T) {
	rig := newRecoveryRig(t, runningNode(false, ""))
	if err := rig.mgr.EnsureStarted(0, false, rig.provision); err != nil {
		t.Fatal(err)
	}
	rig.serviceCode.Store(http.StatusBadGateway)
	if offline, tried := rig.mgr.checkConnection(context.Background(), true, rig.provision); !offline || tried {
		t.Errorf("offline=%v tried=%v; want offline and left alone", offline, tried)
	}
	if n := rig.starts(); n != 0 || rig.provisioned.Load() != 0 {
		t.Errorf("%d starts and %d keys during an outage; want none", n, rig.provisioned.Load())
	}
}

// TestCheckConnection_StartsAgainAfterAFailure verifies a start that failed is
// tried again, and that remote access an admin turned off is not.
func TestCheckConnection_StartsAgainAfterAFailure(t *testing.T) {
	rig := newRecoveryRig(t, localStatus{BackendState: stateStopped})
	rig.mock.onStart = func(localStartOptions) { rig.mock.setStatus(runningNode(true, "")) }

	if err := rig.settings.SetRemoteAccess(false); err != nil {
		t.Fatal(err)
	}
	if _, tried := rig.mgr.checkConnection(context.Background(), false, rig.provision); tried || rig.starts() != 0 {
		t.Fatal("started remote access an admin turned off")
	}
	if err := rig.settings.SetRemoteAccess(true); err != nil {
		t.Fatal(err)
	}
	if _, tried := rig.mgr.checkConnection(context.Background(), false, rig.provision); !tried || !rig.mgr.Status().Connected {
		t.Errorf("tried=%v, Status() = %+v; want it connected", tried, rig.mgr.Status())
	}
}

// TestStatus_ForgottenNodeIsNotConnected verifies a node still Running on its
// old network map, with a login waiting, reads as failed (#5903).
func TestStatus_ForgottenNodeIsNotConnected(t *testing.T) {
	rig := newRecoveryRig(t, runningNode(false, "https://control/register/1"))
	got := rig.mgr.Status()
	if got.Connected || got.State != NodeFailed || got.Problem != ProblemKeyRejected {
		t.Errorf("Status() = %+v; want failed with its key rejected", got)
	}
}

// TestEnroll_RefusedCredential verifies only a 401 for the stored credential
// gets a new household; anything else leaves the credential for next time.
func TestEnroll_RefusedCredential(t *testing.T) {
	for _, tc := range []struct {
		name          string
		refusal       int
		wantHousehold string
		wantRequests  int
	}{
		{"refused", http.StatusUnauthorized, "household-new", 2},
		{"service failing", http.StatusInternalServerError, "household-old", 1},
		{"rate limited", http.StatusTooManyRequests, "household-old", 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			settings := settingsutil.NewStore(dbtest.NewDB(t).Queries)
			if err := settings.SetHousehold("household-old", "token-old"); err != nil {
				t.Fatal(err)
			}
			requests := 0
			ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				requests++
				var req provisionRequest
				if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
					t.Error(err)
				}
				if req.Household != "" || req.HouseholdToken != "" {
					http.Error(w, "invalid household credential", tc.refusal)
					return
				}
				_ = json.NewEncoder(w).Encode(provisionResponse{AuthKey: "key", Household: "household-new", HouseholdToken: "token-new"})
			}))
			defer ts.Close()
			t.Setenv(provisioningURLEnv, ts.URL)

			result, err := Enroll(settings)
			if renewed := tc.wantHousehold == "household-new"; renewed != (err == nil && result.AuthKey == "key") {
				t.Errorf("Enroll() = %+v, %v", result, err)
			}
			if got, _ := settings.GetHousehold(); got != tc.wantHousehold || requests != tc.wantRequests {
				t.Errorf("household %q after %d requests; want %q after %d", got, requests, tc.wantHousehold, tc.wantRequests)
			}
			if got := NewManager(settings).phonesNeedPairing(); got != (tc.refusal == http.StatusUnauthorized) {
				t.Errorf("phonesNeedPairing() = %v", got)
			}
		})
	}
}

// TestRemoteAccessResponse_PhonesNeedPairing verifies the note is there only
// while connected and for a while, and goes with the service it was about.
func TestRemoteAccessResponse_PhonesNeedPairing(t *testing.T) {
	rig := newRecoveryRig(t, runningNode(true, ""))
	asks := func() bool { return remoteAccessResponse(rig.mgr, true, "").PhonesNeedPairing }
	if asks() {
		t.Error("asked for phones to pair with no household replaced")
	}
	for _, tc := range []struct {
		ago  time.Duration
		want bool
	}{{time.Hour, true}, {phonesNeedPairingFor + time.Hour, false}, {time.Hour, true}} {
		if err := rig.settings.ReplaceHousehold("new", "token", time.Now().Add(-tc.ago)); err != nil {
			t.Fatal(err)
		}
		if got := asks(); got != tc.want {
			t.Errorf("%v after the change: phonesNeedPairing = %v; want %v", tc.ago, got, tc.want)
		}
	}
	rig.mock.setStatus(runningNode(false, "https://control/register/1"))
	if asks() {
		t.Error("asked for phones to pair while the Quark itself is not connected")
	}
	rig.mock.setStatus(runningNode(true, ""))
	if err := rig.settings.SetRemoteAccessConfig(rig.settings.GetRemoteAccessConfig(), true); err != nil {
		t.Fatal(err)
	}
	if err := rig.settings.SetHousehold("other", "token"); err != nil {
		t.Fatal(err)
	}
	if asks() {
		t.Error("still asked after switching to another service")
	}
}
