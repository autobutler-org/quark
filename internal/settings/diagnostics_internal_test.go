package settings

import (
	"errors"
	"fmt"
	"net/netip"
	"path/filepath"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
)

func TestNodeStateFrom(t *testing.T) {
	cases := []struct {
		backend         string
		running, failed bool
		want            NodeState
	}{
		{stateRunning, false, false, NodeConnected},
		{stateRunning, true, true, NodeConnected},
		{"", false, true, NodeFailed},
		{stateNeedsLogin, true, true, NodeFailed},
		{"", false, false, NodeStopped},
		{"Stopped", false, false, NodeStopped},
		{stateStarting, true, false, NodeConnecting},
		{stateNeedsLogin, true, false, NodeConnecting},
		{"NoState", true, false, NodeStarting},
	}
	for _, tc := range cases {
		if got := nodeStateFrom(tc.backend, tc.backend == stateRunning, tc.running, tc.failed); got != tc.want {
			t.Errorf("nodeStateFrom(%q, running=%v, failed=%v) = %q; want %q", tc.backend, tc.running, tc.failed, got, tc.want)
		}
	}
}

func TestProblemOf(t *testing.T) {
	cause := errors.New("boom")
	cases := []struct {
		err  error
		want string
	}{
		{nil, ""},
		{fmt.Errorf("%w: %w", errProvision, cause), ProblemCouldNotGetKey},
		{fmt.Errorf("%w: %w", errConfigureNode, cause), ProblemCouldNotStart},
		{fmt.Errorf("%w: %w", errStartNode, cause), ProblemCouldNotStart},
		{errReconnect, ProblemNeedsReconnect},
		{cause, ProblemUnknown},
	}
	for _, tc := range cases {
		if got := problemOf(tc.err); got != tc.want {
			t.Errorf("problemOf(%v) = %q; want %q", tc.err, got, tc.want)
		}
	}
	// The wrapped text is what the log has always shown.
	if got := fmt.Errorf("%w: %w", errProvision, cause).Error(); got != "provision: boom" {
		t.Errorf("wrapped provision error = %q; want %q", got, "provision: boom")
	}
}

// TestStatus_ReportsStateAndContactTimes verifies Status names the node's
// state and remembers when it was last connected and last failed (#3613).
func TestStatus_ReportsStateAndContactTimes(t *testing.T) {
	mock := startMockTailscaled(t, localStatus{
		BackendState: stateRunning,
		HaveNodeKey:  true,
		TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.7")},
	})
	mgr := NewManager(nil)
	mgr.socketPath = mock.socketPath

	got := mgr.Status()
	if got.State != NodeConnected || got.LastContact.IsZero() || !got.LastFailure.IsZero() || got.Problem != "" {
		t.Fatalf("Status() = %+v; want connected with a last contact and no failure", got)
	}
	contact := got.LastContact

	mock.setStatus(localStatus{BackendState: stateNeedsLogin, AuthURL: "https://login.example/a"})
	got = mgr.Status()
	if got.State != NodeFailed || got.Problem != ProblemKeyRejected || got.LastFailure.IsZero() || !got.LastContact.Equal(contact) {
		t.Errorf("Status() after rejection = %+v; want failed, keyRejected, a failure time and the earlier contact", got)
	}
}

// TestStatus_ProvisionFailureIsCouldNotGetKey verifies a failed key request
// reads as couldNotGetKey, failed, with a failure time.
func TestStatus_ProvisionFailureIsCouldNotGetKey(t *testing.T) {
	t.Setenv(tailscaleSocketEnv, filepath.Join(t.TempDir(), "missing.sock"))
	store := settingsutil.NewStore(dbtest.NewDB(t).Queries)
	if err := store.SetHousehold("household", "token"); err != nil {
		t.Fatalf("SetHousehold: %v", err)
	}
	mgr := NewManager(store)
	if err := mgr.EnsureStarted(0, false, func() (string, error) { return "", errors.New("no key") }); err == nil {
		t.Fatal("EnsureStarted() = nil; want the provisioning error")
	}
	got := mgr.Status()
	if got.State != NodeFailed || got.Problem != ProblemCouldNotGetKey || got.LastFailure.IsZero() {
		t.Errorf("Status() = %+v; want failed, couldNotGetKey, with a failure time", got)
	}
}

// TestStatus_NilManagerIsStopped verifies a Quark without a manager reads as
// stopped.
func TestStatus_NilManagerIsStopped(t *testing.T) {
	var mgr *Manager
	if got := mgr.Status(); got.State != NodeStopped || got.Connected {
		t.Errorf("Status() = %+v; want stopped", got)
	}
}
