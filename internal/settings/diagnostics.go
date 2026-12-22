package settings

import (
	"context"
	"crypto/tls"
	"errors"
	"net/http"
	"time"
)

// RemoteStatus is what remote access diagnostics read about the Quark's own
// node (#3613). Manager reads it from tailscaled; a node the operating system
// manages can implement it instead without the handler changing.
type RemoteStatus interface {
	// Enrolled reports whether setup stored a household credential.
	Enrolled() bool
	// CanPairDevices reports whether a phone could be given a key to join.
	CanPairDevices() bool
	// Status is what the node is doing right now.
	Status() StatusResult
}

// ConnectionTest is the result of a Test connection: whether the Quark
// answered on its own remote address.
type ConnectionTest struct {
	// Answering is whether an HTTP request to the Quark's remote address got
	// any answer within ConnectionTestTimeout.
	Answering bool `json:"answering"`
	// At is when the test ran.
	At time.Time `json:"at"`
}

// RemoteAccessDiagnostics is the Quark's remote access in detail, for an
// admin or support (#3613). It holds no keys, tokens, names or addresses:
// the Quark's remote address is only said to be assigned or not, and a
// failure is a Problem code, its text staying in the log.
type RemoteAccessDiagnostics struct {
	// Available is whether remote access can be managed on this Quark.
	Available bool `json:"available"`
	// Reason says why remote access is unavailable, such as multi_instance.
	Reason string `json:"reason,omitempty"`
	// Requested is whether an admin has turned remote access on: the stored
	// flag, whether or not setup finished.
	Requested bool `json:"requested"`
	// Enabled is the switch Settings shows: requested and set up.
	Enabled bool `json:"enabled"`
	// NeedsSetup is requested but never set up (#3611).
	NeedsSetup bool `json:"needsSetup"`
	// SetUp is whether setup enrolled this Quark.
	SetUp bool `json:"setUp"`
	// CanPairDevices is whether phones can be given a key to join.
	CanPairDevices bool `json:"canPairDevices"`
	// Connected is whether the node is on the tailnet right now.
	Connected bool `json:"connected"`
	// State is the node's state.
	State NodeState `json:"state"`
	// Problem names the last failure, one of the Problem constants, or is
	// empty when there is none.
	Problem string `json:"problem,omitempty"`
	// AddressAssigned is whether the node has a remote address.
	AddressAssigned bool `json:"addressAssigned"`
	// LastContact is when the node was last seen connected.
	LastContact time.Time `json:"lastContact,omitzero"`
	// LastFailure is when the node last failed.
	LastFailure time.Time `json:"lastFailure,omitzero"`
	// Test is the Test connection result, set only when one was asked for.
	Test *ConnectionTest `json:"test,omitempty"`
	// CheckedAt is when this was read.
	CheckedAt time.Time `json:"checkedAt"`
}

// ConnectionTestTimeout bounds how long a Test connection waits for the
// Quark to answer on its remote address.
const ConnectionTestTimeout = 5 * time.Second

// DiagnoseParams is what Diagnose reads.
type DiagnoseParams struct {
	// Requested is the stored remote access flag.
	Requested bool
	// Remote is the node's status source.
	Remote RemoteStatus
	// Test runs a connection test.
	Test bool
	// Probe says whether the Quark answers at url. Nil uses ProbeRemoteURL.
	Probe func(ctx context.Context, url string) bool
	// Now is the clock. Nil uses time.Now.
	Now func() time.Time
}

// Diagnose reads the Quark's remote access for RemoteAccessDiagnostics, and
// with params.Test checks that the Quark answers on its remote address. A node
// with no address fails the test without dialing anything.
func Diagnose(ctx context.Context, params DiagnoseParams) RemoteAccessDiagnostics {
	now := params.Now
	if now == nil {
		now = time.Now
	}
	enrolled := params.Remote.Enrolled()
	access := DeriveAccessState(params.Requested, enrolled)
	status := params.Remote.Status()
	d := RemoteAccessDiagnostics{
		Available:       true,
		Requested:       params.Requested,
		Enabled:         access.On,
		NeedsSetup:      access.NeedsSetup,
		SetUp:           enrolled,
		CanPairDevices:  params.Remote.CanPairDevices(),
		Connected:       status.Connected,
		State:           status.State,
		Problem:         status.Problem,
		AddressAssigned: status.RemoteURL != "",
		LastContact:     status.LastContact,
		LastFailure:     status.LastFailure,
	}
	if d.State == "" {
		d.State = NodeStopped
		if status.Connected {
			d.State = NodeConnected
		}
	}
	if params.Test {
		probe := params.Probe
		if probe == nil {
			probe = ProbeRemoteURL
		}
		answering := status.RemoteURL != "" && probe(ctx, status.RemoteURL)
		d.Test = &ConnectionTest{Answering: answering, At: now()}
	}
	d.CheckedAt = now()
	return d
}

// ProbeRemoteURL reports whether anything answers an HTTP request to url
// within ConnectionTestTimeout. Any status counts: the question is whether
// the Quark is listening on its remote address, not what it says.
func ProbeRemoteURL(ctx context.Context, url string) bool {
	ctx, cancel := context.WithTimeout(ctx, ConnectionTestTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return false
	}
	// A redirect is already an answer; following it would test somewhere else.
	client := &http.Client{CheckRedirect: func(*http.Request, []*http.Request) error {
		return http.ErrUseLastResponse
	}}
	resp, err := client.Do(req)
	if err != nil {
		// The Quark presents its own self-signed certificate, which no CA
		// vouches for. A TLS server that sent one is listening (#5245).
		var unverified *tls.CertificateVerificationError
		return errors.As(err, &unverified)
	}
	_ = resp.Body.Close()
	return true
}
