// cspell:words natpmp upnp

// Package remoteutil runs an embedded Tailscale node and reverse-proxies
// tailnet traffic to the local quark server.
package remoteutil

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net"
	"os"
	"sync"
	"time"

	"github.com/autobutler-org/quark/pkg/util/provisionutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"golang.org/x/time/rate"
	"tailscale.com/tsnet"
)

const defaultControlURL = "https://quark.ts.autobutler.org"

// errKeyRejected is Status's error for a node stuck in NeedsLogin.
const errKeyRejected = "the tailnet rejected the auth key, or it expired"

// Manager owns the embedded Tailscale node, its local reverse proxy, and the
// settings store used to check remote-access enrollment.
type Manager struct {
	settings *settingsutil.Store

	mu      sync.Mutex
	srv     *tsnet.Server
	proxyLn net.Listener
	running bool
	// lastErr is the most recent start or proxy failure, so a boot that only
	// logged it can still be shown in Settings (#1815). Cleared by a successful
	// Start and by Disable.
	lastErr error
	// stops counts stops of the node, so superviseLogin can tell whether a
	// Disable or Stop landed while it was provisioning a fresh key.
	stops uint64
	// testStatus, when set, is what Status reports; see SetStatusForTesting.
	testStatus *StatusResult
}

// NewManager creates a Manager backed by settings.
func NewManager(settings *settingsutil.Store) *Manager {
	return &Manager{settings: settings}
}

// PairDevice's refusals. Each says what to do next.
var (
	// ErrCustomTailnet means the Quark joins a tailnet the user runs (#1810),
	// where Quark cannot mint keys.
	ErrCustomTailnet = errors.New("this Quark is on your own tailnet; add the device there instead")
	// ErrRemoteAccessOff means an admin has not turned remote access on.
	ErrRemoteAccessOff = errors.New("remote access is off; ask an admin to turn it on in Settings")
	// ErrNoHousehold means the Quark enrolled before households (#2358), or
	// with a key an admin supplied, so it has no credential to pair with.
	ErrNoHousehold = errors.New("this Quark has no household to add devices to; an admin can turn remote access off and on again to re-enroll it")
	// ErrNotConnected means remote access is on but the node has not joined
	// the tailnet yet.
	ErrNotConnected = errors.New("remote access is still connecting; try again in a moment")
	// ErrTooManyPairs means the account has asked for more keys than
	// PairDeviceBurst allows (#3785).
	ErrTooManyPairs = errors.New("this account has set up too many devices recently; wait a while and try again")
)

// Each account's budget for PairDevice (#3785). The provisioning service
// limits a household to 30 keys an hour (#2317), so without this one account
// could spend the whole household's budget and leave everyone else unable to
// pair. A phone asks once, and again only after its key is rejected, so three
// at once covers a phone, a tablet and a retry. The limiter forgets an
// account that has been idle for 15 minutes, so the most one account can take
// is PairDeviceBurst every 15 minutes, 12 an hour.
const (
	// PairDeviceRate is the sustained keys per second: one every 30 minutes.
	PairDeviceRate = rate.Limit(1.0 / (30 * 60))
	// PairDeviceBurst is how many keys an account may ask for at once.
	PairDeviceBurst = 3
)

// AccessState is what Settings should treat remote access as. It is derived
// from the stored flag and whether setup enrolled this Quark, so a flag left
// over from before setup is not on (#3611).
type AccessState struct {
	// On is the switch: an admin turned remote access on and enrollment
	// finished. A stored flag alone is not on.
	On bool
	// NeedsSetup is a stored flag whose enrollment never finished. The client
	// offers the setup sheet. Nothing in this state turns remote access on.
	NeedsSetup bool
}

// DeriveAccessState maps the stored flag and enrollment to AccessState. It
// reads nothing, so every combination can be pinned without a Quark.
func DeriveAccessState(enabled, enrolled bool) AccessState {
	if !enabled {
		return AccessState{}
	}
	if !enrolled {
		return AccessState{NeedsSetup: true}
	}
	return AccessState{On: true}
}

// Enrolled reports whether setup stored a household credential. That
// credential is what enrollment writes, and what a Quark enabled before
// households, or with a key an admin supplied, does not have.
func (m *Manager) Enrolled() bool {
	if m == nil {
		return false
	}
	household, token := m.settings.GetHousehold()
	return household != "" && token != ""
}

// SupportIdentity names this Quark on the tailnet, so a user asking for help
// can tell support which registration is theirs (#4543). It never carries the
// household token, which is the credential for pairing into the household.
type SupportIdentity struct {
	// Household is the Headscale user the Quark enrolled into.
	Household string
	// NodeName is the Quark's tsnet hostname.
	NodeName string
}

// Identity returns this Quark's household and node name, or an empty
// SupportIdentity when it has not enrolled.
func (m *Manager) Identity() SupportIdentity {
	if !m.Enrolled() {
		return SupportIdentity{}
	}
	household, _ := m.settings.GetHousehold()
	return SupportIdentity{Household: household, NodeName: nodeHostname(provisionutil.DeviceID())}
}

// PairDeviceParams is who is asking for a key, and the limiter they spend
// it from.
type PairDeviceParams struct {
	// Account is the signed-in account asking. It is the limiter's key.
	Account string
	// Limiter is the per-account budget, normally built with PairDeviceRate
	// and PairDeviceBurst.
	Limiter *ratelimitutil.Limiter
}

// PairDeviceResult is what a device needs to join the Quark's household and
// reach it.
type PairDeviceResult struct {
	// AuthKey is a single-use pre-auth key in the Quark's household.
	AuthKey string
	// ControlURL is the Headscale server the device registers with.
	ControlURL string
	// QuarkAddress is the Quark's URL on the tailnet.
	QuarkAddress string
}

// PairDevice asks the provisioning service for a key that adds one more
// device, such as a phone, to this Quark's household (#2359). It presents the
// household credential from settings (pair mode, #2358) with a fresh random
// device ID, since each device is its own node. It fails with ErrCustomTailnet,
// ErrRemoteAccessOff, ErrNoHousehold or ErrNotConnected before any network
// call when a key could not be used, and with ErrTooManyPairs when the account
// has spent its budget. Only a request that reaches the provisioning service
// spends from the budget.
func (m *Manager) PairDevice(params PairDeviceParams) (PairDeviceResult, error) {
	control := controlURL()
	if control != defaultControlURL {
		return PairDeviceResult{}, ErrCustomTailnet
	}
	if m == nil || !m.settings.GetRemoteAccess() {
		return PairDeviceResult{}, ErrRemoteAccessOff
	}
	household, token := m.settings.GetHousehold()
	if household == "" || token == "" {
		return PairDeviceResult{}, ErrNoHousehold
	}
	status := m.Status()
	if !status.Connected || status.RemoteURL == "" {
		return PairDeviceResult{}, ErrNotConnected
	}
	if params.Limiter == nil || !params.Limiter.Allow(params.Account) {
		return PairDeviceResult{}, ErrTooManyPairs
	}
	deviceID, err := newPairDeviceID()
	if err != nil {
		return PairDeviceResult{}, err
	}
	key, err := provisionutil.ProvisionAuthKey(provisionutil.ProvisionAuthKeyParams{
		DeviceID:       deviceID,
		Household:      household,
		HouseholdToken: token,
	})
	if err != nil {
		return PairDeviceResult{}, fmt.Errorf("provision a device key: %w", err)
	}
	return PairDeviceResult{
		AuthKey:      key.AuthKey,
		ControlURL:   control,
		QuarkAddress: status.RemoteURL,
	}, nil
}

// SetStatusForTesting makes Status report s until the returned function is
// called, so a handler test can stand in a connected node without a tailnet.
func (m *Manager) SetStatusForTesting(s StatusResult) (restore func()) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.testStatus = &s
	return func() {
		m.mu.Lock()
		defer m.mu.Unlock()
		m.testStatus = nil
	}
}

// StatusResult is what the tsnet node is doing right now.
type StatusResult struct {
	// Connected is true only once the node has authenticated and tsnet reports
	// BackendState "Running" — not merely because Start returned.
	Connected bool
	// RemoteURL is the node's tailnet URL, set only when Connected.
	RemoteURL string
	// Error is the last start or proxy failure, or "" if there was none.
	Error string
}

func (m *Manager) Start(authKey string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.startLocked(authKey)
}

func (m *Manager) Stop() {
	if m == nil {
		return
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	m.stopLocked()
}

func (m *Manager) IsRunning() bool {
	if m == nil {
		return false
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.running
}

// Status reports whether the node reached the tailnet, and the last start
// failure. The mutex is held only long enough to snapshot state; the call to
// the local Tailscale backend happens outside the lock so that Stop() and
// IsRunning() are never blocked by I/O.
func (m *Manager) Status() StatusResult {
	if m == nil {
		return StatusResult{}
	}
	m.mu.Lock()
	if m.testStatus != nil {
		defer m.mu.Unlock()
		return *m.testStatus
	}
	s := m.srv
	result := StatusResult{}
	if m.lastErr != nil {
		result.Error = m.lastErr.Error()
	}
	m.mu.Unlock()
	if s == nil {
		return result
	}

	lc, err := s.LocalClient()
	if err != nil {
		return result
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	st, err := lc.StatusWithoutPeers(ctx)
	if err != nil {
		return result
	}
	conn := connectionFromStatus(st)
	result.Connected, result.RemoteURL = conn.Connected, conn.RemoteURL
	if result.Error == "" {
		result.Error = conn.Error
	}
	return result
}

// Disable turns remote access off: it logs the node out of the tailnet and
// stops it. The state dir stays, because it holds the machine key: Enable
// presents that key again with a fresh pre-auth key, and Headscale
// re-registers the same node with the same tailnet IPs (#2469). Stop is the
// shutdown path and keeps the node logged in; this is the user saying "off".
func (m *Manager) Disable() error {
	if m == nil {
		return nil
	}
	m.mu.Lock()
	s := m.srv
	m.mu.Unlock()
	if s != nil {
		if lc, err := s.LocalClient(); err == nil {
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			// Best effort: an unreachable control server must not keep the node
			// on. The node is stopped below either way.
			if err := lc.Logout(ctx); err != nil {
				log.Printf("[remote] logout failed: %v", err)
			}
			cancel()
		}
	}
	m.Stop()
	m.mu.Lock()
	m.lastErr = nil
	m.mu.Unlock()
	return nil
}

// HasPersistedState returns true if tsnet has written state to disk. That
// state holds the machine key and, unless Disable logged the node out, the
// node key that lets it reconnect without a new auth key. EnsureStarted reads
// it as "no key needed"; Enable does not, since Disable leaves it behind.
func HasPersistedState() bool {
	dir := stateDir()
	entries, err := os.ReadDir(dir)
	if err != nil {
		return false
	}
	for _, e := range entries {
		if !e.IsDir() {
			return true
		}
	}
	return false
}

// StartProxy forwards tailnet traffic to the local quark on [localPort].
// [localTLS] must match how the quark is actually serving that port — see
// serverutil.ServingTLS. Proxying plain HTTP at the TLS listener shows up as
// "TLS handshake error from 127.0.0.1" in the server log and fails every
// request. It is idempotent: if the proxy listener is already open, it
// returns nil immediately.
//
// The proxy is intentionally unauthenticated at the tsnet layer — access
// control is enforced by the proxied quark server's own auth middleware. Only
// peers on the tailnet can reach this listener.
func (m *Manager) StartProxy(localPort int, localTLS bool) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.startProxyLocked(localPort, localTLS)
}

// EnsureStarted is the boot path: it starts the tsnet node and its proxy,
// reusing persisted tsnet state. provisionFn is called only when there is no
// state, since a node that was on when the Quark stopped is still logged in.
// The proxy is started against localPort after tsnet starts successfully;
// localTLS must match how the server is serving that port. Every failure is
// recorded for Status.
//
// It returns once the node has started, before it has logged in, and watches
// the login in the background. If control rejects the persisted state and
// asks for an interactive login, the node re-enrolls once with a fresh key; if
// it still needs a login, it is stopped and Status reports why (#2466).
func (m *Manager) EnsureStarted(localPort int, localTLS bool, provisionFn func() (string, error)) error {
	// A stored flag from before setup is not consent to connect. Enrollment
	// is what an admin's setup writes; without it, do not provision a key
	// and do not start the node (#3611).
	if !m.Enrolled() {
		log.Printf("[remote] remote access is not set up; not starting the node")
		return nil
	}
	return m.ensureStarted(false, localPort, localTLS, provisionFn)
}

// Enable is the user turning remote access on. It is EnsureStarted, except
// that it always presents a fresh key from provisionFn: it follows a Disable,
// which logged the node out but kept its machine key, or a failure. With the
// same machine key and a fresh pre-auth key, Headscale re-registers the
// existing node and keeps its tailnet IPs (#2469). A node still logged in
// ignores the key and reconnects from its state.
func (m *Manager) Enable(localPort int, localTLS bool, provisionFn func() (string, error)) error {
	return m.ensureStarted(true, localPort, localTLS, provisionFn)
}

// PeerPath is how traffic between the Quark and one peer, such as a phone,
// travels right now (#3883). It holds no keys, names or full addresses, so it
// can go into a log or a support report as it is (#3613).
type PeerPath struct {
	// OS is what the peer reports itself as: "iOS", "android", "linux".
	OS string `json:"os"`
	// Online is whether the coordination server sees the peer.
	Online bool `json:"online"`
	// Path is PathDirect, PathRelay, PathPeerRelay or PathIdle.
	Path string `json:"path"`
	// Network says where a direct path goes: NetworkLAN for a private
	// address, NetworkInternet for a public one. Empty unless Path is direct.
	Network string `json:"network,omitempty"`
	// RelayRegion is the relay's region code. Set when Path is PathRelay,
	// and on an idle peer it is the region the peer homes on.
	RelayRegion string `json:"relayRegion,omitempty"`
	// LastHandshake is the last encrypted-session handshake with the peer,
	// zero when there has been none.
	LastHandshake time.Time `json:"lastHandshake,omitzero"`
	// RxBytes and TxBytes count what this node received from and sent to the
	// peer since the node started.
	RxBytes int64 `json:"rxBytes"`
	TxBytes int64 `json:"txBytes"`
}

// The values of PeerPath.Path.
const (
	// PathDirect is a peer-to-peer UDP path.
	PathDirect = "direct"
	// PathRelay goes through a public relay server.
	PathRelay = "relay"
	// PathPeerRelay goes through another node acting as a relay.
	PathPeerRelay = "peer-relay"
	// PathIdle has carried no traffic recently, so no path is chosen.
	PathIdle = "idle"
)

// The values of PeerPath.Network.
const (
	// NetworkLAN is a private, link-local or carrier-grade NAT address.
	NetworkLAN = "lan"
	// NetworkInternet is a public address.
	NetworkInternet = "internet"
)

// NetworkCheck is what the node last learned about the network it sits on
// (#3883): whether UDP gets out, whether the NAT keeps one mapping for every
// destination (hole punching needs that), and whether the router offers port
// mapping. It holds no addresses.
type NetworkCheck struct {
	// At is when the check ran.
	At time.Time `json:"at"`
	// UDP is whether a UDP round trip to a STUN server completed.
	UDP bool `json:"udp"`
	// IPv4 and IPv6 are whether a round trip completed on each family.
	IPv4 bool `json:"ipv4"`
	IPv6 bool `json:"ipv6"`
	// MappingVariesByDestination is "yes" for a NAT that picks a new public
	// port per destination (symmetric, hard to punch through), "no" for one
	// that keeps one mapping, or "unknown".
	MappingVariesByDestination string `json:"mappingVariesByDestination"`
	// UPnP, NATPMP and PCP are whether the router answered each port-mapping
	// protocol: "yes", "no" or "unknown".
	UPnP   string `json:"upnp"`
	NATPMP string `json:"natpmp"`
	PCP    string `json:"pcp"`
	// PreferredRelay is the region code of the relay this node homes on.
	PreferredRelay string `json:"preferredRelay,omitempty"`
	// PreferredRelayLatencyMs is the measured latency to it.
	PreferredRelayLatencyMs float64 `json:"preferredRelayLatencyMs,omitempty"`
}

// PathReportResult is the Quark's view of how its peers reach it.
type PathReportResult struct {
	// Connected is whether the node is on the tailnet.
	Connected bool `json:"connected"`
	// Network is the last network check, nil before the first one finishes.
	Network *NetworkCheck `json:"network,omitempty"`
	// Peers is every peer the node knows, online first.
	Peers []PeerPath `json:"peers"`
}

// PathReportParams selects what PathReport does before it reads.
type PathReportParams struct {
	// RefreshNetwork runs a new network check and waits for it, up to
	// NetworkRefreshTimeout, instead of reporting the last one. The node runs
	// one when it starts and on its own schedule after that.
	RefreshNetwork bool
}

// NetworkRefreshTimeout bounds how long PathReport waits for a network check
// it asked for. A check usually finishes in a few seconds; past this the
// report carries the last one, whose At tells the caller it is not new.
const NetworkRefreshTimeout = 10 * time.Second

// PathReport reads the running node's peers and its network check, a fresh
// one when params.RefreshNetwork is set. A stopped node reports not connected
// and no peers, with no error.
func (m *Manager) PathReport(params PathReportParams) (PathReportResult, error) {
	s := m.currentServer()
	if s == nil {
		return PathReportResult{Peers: []PeerPath{}}, nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if params.RefreshNetwork {
		refreshNetcheck(s, NetworkRefreshTimeout)
	}
	return pathReport(ctx, s)
}
