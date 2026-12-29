package settings

import (
	"cmp"
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"log"
	"maps"
	"net"
	"net/http"
	"net/netip"
	"os"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"golang.org/x/time/rate"
)

const defaultControlURL = "https://quark.ts.autobutler.org"

// errKeyRejected is Status's error for a node stuck in NeedsLogin.
const errKeyRejected = "the tailnet rejected the auth key, or it expired"

// errServiceUnreachable is Status's error for a node that cannot reach its
// coordination service to sign in.
const errServiceUnreachable = "the coordination service could not be reached"

// lastLoginErrorPrefix is how tailscaled's health text introduces the reason
// its last sign-in failed (the not-logged-in warning in tailscale.com/health).
const lastLoginErrorPrefix = "You are logged out. The last login error was: "

// Manager controls the host's tailscaled daemon over its Unix-socket LocalAPI
// and reads the settings store to check remote-access enrollment.
type Manager struct {
	settings *settingsutil.Store

	// switchMu makes turning remote access on, off or over to another
	// connection service one step at a time. It is taken before mu.
	switchMu sync.Mutex

	mu sync.Mutex
	// socketPath overrides QUARK_TAILSCALE_SOCKET and defaultTailscaleSocket
	// when non-empty.
	socketPath string
	// transport overrides the LocalAPI HTTP transport when non-nil (for tests).
	transport http.RoundTripper
	// netcheckFn overrides the netcheck probe when non-nil (for tests).
	netcheckFn func(context.Context) (*netcheckReport, error)

	running bool
	// stopCh is open while running and closed by stopLocked so watchPaths and
	// superviseLogin exit immediately on Stop or Disable.
	stopCh chan struct{}
	// lastErr is the most recent start or connection failure, so a boot that
	// only logged it can still be shown in Settings (#1815). Cleared by a
	// successful Start and by Disable.
	lastErr error
	// stops counts stops of the manager, so superviseLogin can tell whether a
	// Disable or Stop landed while it was provisioning a fresh key.
	stops uint64
	// lastNetcheck caches the most recent network check report.
	lastNetcheck *netcheckReport
	// testStatus, when set, is what Status reports; see SetStatusForTesting.
	testStatus *StatusResult
	// lastContact is when Status last saw the node connected, and
	// lastFailure when a start failed or Status last saw the node failing
	// (#3613). Zero until each happens.
	lastContact time.Time
	lastFailure time.Time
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

// Enrolled reports whether an admin's setup joined this Quark to a tailnet:
// it stored a household credential, or it signed in with an admin's own key or
// login, whose credential tailscaled keeps (#5656).
func (m *Manager) Enrolled() bool {
	if m == nil {
		return false
	}
	if m.settings.GetRemoteAccessConfig().AuthMode == settingsutil.RemoteAccessAuthManual {
		return true
	}
	household, _ := m.household()
	return household != ""
}

// household is the credential of the household the node is in, or two empty
// strings when it has none: before enrollment, and when it signed in with an
// admin's own key, which could belong to any household.
func (m *Manager) household() (household, token string) {
	if m.settings.GetRemoteAccessConfig().AuthMode == settingsutil.RemoteAccessAuthManual {
		return "", ""
	}
	household, token = m.settings.GetHousehold()
	if household == "" || token == "" {
		return "", ""
	}
	return household, token
}

// CanPairDevices reports whether a phone could be given a key to join: the
// Quark enrolled into a household on a connection service that provisions
// keys, rather than a tailnet the user runs (#1810), where it cannot mint
// them. It says nothing about whether the node is connected right now.
func (m *Manager) CanPairDevices() bool {
	if m == nil {
		return false
	}
	household, _ := m.household()
	return household != "" && m.config().provisioningURL != ""
}

// SupportIdentity names this Quark on the tailnet, so a user asking for help
// can tell support which registration is theirs (#4543). It never carries the
// household token, which is the credential for pairing into the household.
type SupportIdentity struct {
	// Household is the Headscale user the Quark enrolled into.
	Household string
	// NodeName is the Quark's Tailscale hostname.
	NodeName string
}

// Identity returns this Quark's household and node name, or an empty
// SupportIdentity when it has not enrolled.
func (m *Manager) Identity() SupportIdentity {
	if !m.Enrolled() {
		return SupportIdentity{}
	}
	household, _ := m.household()
	return SupportIdentity{Household: household, NodeName: nodeHostname(DeviceID())}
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
	cfg := m.config()
	if cfg.provisioningURL == "" {
		return PairDeviceResult{}, ErrCustomTailnet
	}
	if m == nil || !m.settings.GetRemoteAccess() {
		return PairDeviceResult{}, ErrRemoteAccessOff
	}
	household, token := m.household()
	if household == "" {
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
	key, err := ProvisionAuthKey(ProvisionAuthKeyParams{
		URL:            cfg.provisioningURL,
		PublicOnly:     cfg.publicOnly,
		DeviceID:       deviceID,
		Household:      household,
		HouseholdToken: token,
	})
	if err != nil {
		return PairDeviceResult{}, fmt.Errorf("provision a device key: %w", err)
	}
	return PairDeviceResult{
		AuthKey:      key.AuthKey,
		ControlURL:   cfg.controlURL,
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

// StatusResult is what the Tailscale node is doing right now.
type StatusResult struct {
	// Connected is true only once the node has authenticated and tailscaled
	// reports BackendState "Running" — not merely because Start returned.
	Connected bool
	// RemoteURL is the node's tailnet URL, set only when Connected.
	RemoteURL string
	// DNSName is the node's MagicDNS hostname (lowercase, without trailing
	// dot), set when Connected and reported by tailscaled (#1558).
	DNSName string
	// Error is the last start or connection failure, or "" if there was none.
	Error string
	// AuthURL is where an admin signs the node in, set while a connection
	// service without a provisioning service waits for that (#5656). Whoever
	// opens it decides whose tailnet the Quark joins, so only admins see it.
	AuthURL string
	// State is the node's state in our own words (#3613).
	State NodeState
	// Problem names Error's kind, one of the Problem constants, or "" when
	// Error is "". It is what a client turns into plain words; Error stays a
	// diagnostic for the log.
	Problem string
	// LastContact is when the node was last seen connected, zero if never
	// since the Quark started.
	LastContact time.Time
	// LastFailure is when a start last failed or the node was last seen
	// failing, zero if never since the Quark started.
	LastFailure time.Time
}

// NodeState is what the Quark's remote-access node is doing.
type NodeState string

// The values of NodeState.
const (
	// NodeStopped is a node that is not running: remote access is off, not
	// set up, or the Quark stopped it.
	NodeStopped NodeState = "stopped"
	// NodeStarting is a node that was asked to start and has not reached the
	// coordination service yet.
	NodeStarting NodeState = "starting"
	// NodeConnecting is a node signing in to the coordination service.
	NodeConnecting NodeState = "connecting"
	// NodeConnected is a node on the tailnet.
	NodeConnected NodeState = "connected"
	// NodeFailed is a node that could not start or was refused.
	NodeFailed NodeState = "failed"
)

// The values of StatusResult.Problem.
const (
	// ProblemCouldNotGetKey: the provisioning service gave no key.
	ProblemCouldNotGetKey = "couldNotGetKey"
	// ProblemCouldNotStart: tailscaled could not be configured or started,
	// or did not answer.
	ProblemCouldNotStart = "couldNotStart"
	// ProblemKeyRejected: the coordination service refused the node's key.
	ProblemKeyRejected = "keyRejected"
	// ProblemServiceUnreachable: the node could not reach its coordination
	// service to sign in. It keeps trying.
	ProblemServiceUnreachable = "serviceUnreachable"
	// ProblemNeedsReconnect: the Quark gave up re-enrolling; turning remote
	// access off and on again is the way out.
	ProblemNeedsReconnect = "needsReconnect"
	// ProblemUnknown is any other failure.
	ProblemUnknown = "unknown"
)

// The kinds of start failure, wrapped around the cause so Status can name
// the problem. Their text is the prefix the log has always shown.
var (
	errProvision     = errors.New("provision")
	errConfigureNode = errors.New("configure tailscaled")
	errStartNode     = errors.New("start tailscaled")
)

// problemOf names err's kind for StatusResult.Problem.
func problemOf(err error) string {
	switch {
	case err == nil:
		return ""
	case errors.Is(err, errProvision):
		return ProblemCouldNotGetKey
	case errors.Is(err, errConfigureNode), errors.Is(err, errStartNode):
		return ProblemCouldNotStart
	case errors.Is(err, errReconnect):
		return ProblemNeedsReconnect
	default:
		return ProblemUnknown
	}
}

// nodeStateFrom is the node's state from tailscaled's BackendState, whether
// that counts as connected (connectionFromStatus), whether
// this Manager runs it, and whether a failure is on record.
func nodeStateFrom(backend string, connected, running, failed bool) NodeState {
	switch {
	case connected:
		return NodeConnected
	case failed:
		return NodeFailed
	case !running:
		return NodeStopped
	case backend == stateStarting, backend == stateNeedsLogin:
		return NodeConnecting
	default:
		return NodeStarting
	}
}

// failLocked records err as the last failure, and when it happened. m.mu
// must be held.
func (m *Manager) failLocked(err error) {
	m.lastErr = err
	if err != nil {
		m.lastFailure = time.Now()
	}
}

// Start configures tailscaled's control URL and hostname, brings the node up
// with authKey (empty reuses persisted state), and starts path logging.
func (m *Manager) Start(authKey string) error {
	return m.start(startParams{authKey: authKey, login: authKey != ""})
}

// startParams is how startLocked brings the node up.
type startParams struct {
	// authKey joins with this pre-auth key.
	authKey string
	// login registers the node anew instead of reusing its saved node key.
	login bool
	// controlURL is the control server, filled in by start.
	controlURL string
}

func (m *Manager) start(params startParams) error {
	// Read before taking mu: settingsutil does database I/O.
	params.controlURL = m.config().controlURL
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.startLocked(params)
}

// Stop stops Quark's background path and login watchers without logging
// tailscaled out. It is the server shutdown path.
func (m *Manager) Stop() {
	if m == nil {
		return
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	m.stopLocked()
}

// IsRunning reports whether this Manager has started remote access and has not
// been stopped.
func (m *Manager) IsRunning() bool {
	if m == nil {
		return false
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.running
}

// Status reports whether tailscaled reached the tailnet, and the last start
// failure. The mutex is held only long enough to snapshot state; the LocalAPI
// call happens outside the lock so Stop and IsRunning are never blocked by I/O.
func (m *Manager) Status() StatusResult {
	if m == nil {
		return StatusResult{State: NodeStopped}
	}
	humanLogin := m.config().provisioningURL == ""
	m.mu.Lock()
	if m.testStatus != nil {
		defer m.mu.Unlock()
		return *m.testStatus
	}
	running := m.running
	result := StatusResult{}
	if m.lastErr != nil {
		result.Error = m.lastErr.Error()
		result.Problem = problemOf(m.lastErr)
	}
	client := m.localClientLocked()
	m.mu.Unlock()

	ctx, cancel := context.WithTimeout(context.Background(), localAPITimeout)
	defer cancel()
	backend := ""
	failingNow := false
	if st, err := client.StatusWithoutPeers(ctx); err != nil {
		if result.Error == "" && running {
			result.Error = err.Error()
			result.Problem = ProblemCouldNotStart
			failingNow = true
		}
	} else {
		backend = st.BackendState
		conn := connectionFromStatus(st)
		result.Connected, result.RemoteURL, result.DNSName = conn.Connected, conn.RemoteURL, conn.DNSName
		if humanLogin && needsInteractiveLogin(st) {
			// Nobody but an admin can sign this node in, so waiting for them
			// is not a failure.
			if running {
				result.AuthURL = st.AuthURL
			}
		} else if result.Error == "" && conn.Error != "" {
			result.Error = conn.Error
			result.Problem = conn.Problem
			failingNow = true
		}
	}
	result.State = nodeStateFrom(backend, result.Connected, running, result.Error != "")

	m.mu.Lock()
	defer m.mu.Unlock()
	if result.Connected {
		m.lastContact = time.Now()
	}
	if failingNow {
		m.lastFailure = time.Now()
	}
	result.LastContact, result.LastFailure = m.lastContact, m.lastFailure
	return result
}

// Disable turns remote access off: it logs tailscaled out of the tailnet and
// stops Quark's background watchers. tailscaled keeps its machine key so the
// next Enable rejoins as the same node with the same tailnet IPs (#2469).
// Stop is the shutdown path and keeps the node logged in; this is the user
// saying "off".
func (m *Manager) Disable() error {
	if m == nil {
		return nil
	}
	client := m.localClient()
	ctx, cancel := context.WithTimeout(context.Background(), localAPITimeout)
	// Best effort: an unreachable control server or missing tailscaled must not
	// keep remote access stuck on.
	if err := client.Logout(ctx); err != nil {
		if !isSocketNotRunning(err) {
			log.Printf("[remote] logout failed: %v", err)
			if prefErr := client.EditPrefs(ctx, localPrefsPatch{
				WantRunning:    false,
				WantRunningSet: true,
			}); prefErr != nil {
				log.Printf("[remote] stop tailscaled failed: %v", prefErr)
			}
		}
	}
	cancel()

	m.Stop()
	m.mu.Lock()
	m.lastErr = nil
	m.lastNetcheck = nil
	m.mu.Unlock()
	return nil
}

// StartProxy is a no-op now that tailscaled provides kernel WireGuard
// connectivity directly to the Quark listener without an in-process reverse
// proxy (#4605).
func (m *Manager) StartProxy(_ int, _ bool) error {
	return nil
}

// EnsureStarted is the boot path: it ensures tailscaled is up, reusing
// persisted state when tailscaled already has a node key. provisionFn is called
// only when tailscaled has no saved node key or needs login. Every failure is
// recorded for Status.
//
// It returns once tailscaled has been asked to start, before it has logged in,
// and watches the login in the background. If control rejects the persisted
// state and asks for an interactive login, the node re-enrolls once with a
// fresh key; if it still needs a login, it is stopped and Status reports why
// (#2466). On a connection service that cannot provision keys, the node stays
// up for an admin to sign it in instead (#5656).
func (m *Manager) EnsureStarted(_ int, _ bool, provisionFn func() (string, error)) error {
	m.switchMu.Lock()
	defer m.switchMu.Unlock()
	// A stored flag from before setup is not consent to connect. Enrollment
	// is what an admin's setup writes; without it, do not provision a key
	// and do not start the node (#3611).
	if !m.Enrolled() {
		log.Printf("[remote] remote access is not set up; not starting the node")
		return nil
	}
	return m.ensureStarted(false, provisionFn)
}

// Enable is the user turning remote access on. It is EnsureStarted, except
// that it always presents a fresh key from provisionFn: it follows a Disable,
// which logged the node out but kept its machine key, or a failure. With the
// same machine key and a fresh pre-auth key, Headscale re-registers the
// existing node and keeps its tailnet IPs (#2469).
func (m *Manager) Enable(_ int, _ bool, provisionFn func() (string, error)) error {
	return m.ensureStarted(true, provisionFn)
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
	// RefreshNetwork triggers a ReSTUN on tailscaled and runs a fresh network
	// check, up to NetworkRefreshTimeout, instead of reporting the last one.
	RefreshNetwork bool
}

// NetworkRefreshTimeout bounds how long PathReport waits for a network check
// it asked for. A check usually finishes in a few seconds; past this the
// report carries the last one, whose At tells the caller it is not new.
const NetworkRefreshTimeout = 10 * time.Second

// PathReport reads tailscaled's peers and the last network check, a fresh one
// when params.RefreshNetwork is set. When tailscaled is stopped or unreachable
// it reports not connected and no peers, with no error.
func (m *Manager) PathReport(params PathReportParams) (PathReportResult, error) {
	if m == nil {
		return PathReportResult{Peers: []PeerPath{}}, nil
	}
	client := m.localClient()
	ctx, cancel := context.WithTimeout(context.Background(), localAPITimeout)
	defer cancel()

	st, err := client.Status(ctx)
	if err != nil {
		if isSocketNotRunning(err) {
			return PathReportResult{Peers: []PeerPath{}}, nil
		}
		return PathReportResult{Peers: []PeerPath{}}, err
	}
	connected := connectionFromStatus(st).Connected
	if !connected {
		return PathReportResult{Connected: false, Peers: peerPathsFrom(st)}, nil
	}
	if params.RefreshNetwork {
		refreshCtx, refreshCancel := context.WithTimeout(context.Background(), NetworkRefreshTimeout)
		_ = client.ReSTUN(refreshCtx)
		m.refreshNetcheck(refreshCtx)
		refreshCancel()
		if updated, err := client.Status(ctx); err == nil {
			st = updated
			connected = connectionFromStatus(st).Connected
		}
	}
	return PathReportResult{
		Connected: connected,
		Network:   networkCheckFrom(m.cachedNetcheck(), st),
		Peers:     peerPathsFrom(st),
	}, nil
}

// pathWatchInterval is how often watchPaths reads tailscaled's peers. A path
// upgrade from relay to direct usually lands within seconds of traffic, so
// this catches each change without costing anything noticeable.
const pathWatchInterval = 15 * time.Second

func (m *Manager) cachedNetcheck() *netcheckReport {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.lastNetcheck
}

func (m *Manager) refreshNetcheck(ctx context.Context) *netcheckReport {
	m.mu.Lock()
	fn := m.netcheckFn
	prev := m.lastNetcheck
	m.mu.Unlock()

	if fn == nil {
		return prev
	}
	report, err := fn(ctx)
	if err != nil || report == nil {
		return prev
	}
	m.mu.Lock()
	m.lastNetcheck = report
	m.mu.Unlock()
	return report
}

// peerPathsFrom lists every peer in st, online first, then by OS.
func peerPathsFrom(st *localStatus) []PeerPath {
	paths := []PeerPath{}
	if st == nil {
		return paths
	}
	for _, k := range slices.Sorted(maps.Keys(st.Peer)) {
		paths = append(paths, peerPathFrom(st.Peer[k]))
	}
	slices.SortStableFunc(paths, func(a, b PeerPath) int {
		if a.Online != b.Online {
			if a.Online {
				return -1
			}
			return 1
		}
		return cmp.Compare(a.OS, b.OS)
	})
	return paths
}

// peerPathFrom classifies one peer's current path. CurAddr is set only while
// a direct path is in use; Relay is the relay region the peer homes on, which
// carries the traffic when there is no direct path.
func peerPathFrom(ps *localPeerStatus) PeerPath {
	if ps == nil {
		return PeerPath{Path: PathIdle}
	}
	p := PeerPath{
		OS:            ps.OS,
		Online:        ps.Online,
		LastHandshake: ps.LastHandshake,
		RxBytes:       ps.RxBytes,
		TxBytes:       ps.TxBytes,
	}
	switch {
	case ps.CurAddr != "":
		p.Path, p.Network = PathDirect, addressNetwork(ps.CurAddr)
	case ps.PeerRelay != "":
		p.Path = PathPeerRelay
	case ps.Relay != "" && ps.Active:
		p.Path, p.RelayRegion = PathRelay, ps.Relay
	default:
		p.Path, p.RelayRegion = PathIdle, ps.Relay
	}
	return p
}

// addressNetwork says whether addr (ip:port) is on a private network or the
// public internet. Only the class leaves this function, never the address.
func addressNetwork(addr string) string {
	ap, err := netip.ParseAddrPort(addr)
	if err != nil {
		return ""
	}
	ip := ap.Addr().Unmap()
	cgnat := netip.MustParsePrefix("100.64.0.0/10")
	if ip.IsPrivate() || ip.IsLoopback() || ip.IsLinkLocalUnicast() || cgnat.Contains(ip) {
		return NetworkLAN
	}
	return NetworkInternet
}

// networkCheckFrom summarizes r without its addresses. st supplies the
// preferred relay's region code, which r holds only as a number.
func networkCheckFrom(r *netcheckReport, st *localStatus) *NetworkCheck {
	if r == nil {
		return nil
	}
	nc := &NetworkCheck{
		At:                         r.Now,
		UDP:                        r.UDP,
		IPv4:                       r.IPv4,
		IPv6:                       r.IPv6,
		MappingVariesByDestination: optBoolString(r.MappingVariesByDestIP),
		UPnP:                       optBoolString(r.UPnP),
		NATPMP:                     optBoolString(r.PMP),
		PCP:                        optBoolString(r.PCP),
	}
	if st != nil && st.Self != nil {
		nc.PreferredRelay = st.Self.Relay
	}
	if d, ok := r.RegionLatency[r.PreferredDERP]; ok && r.PreferredDERP != 0 {
		nc.PreferredRelayLatencyMs = float64(d.Microseconds()) / 1000
	}
	return nc
}

// optBoolString is "yes", "no" or "unknown".
func optBoolString(b *bool) string {
	switch {
	case b == nil:
		return "unknown"
	case *b:
		return "yes"
	default:
		return "no"
	}
}

// describePath is one peer's path for a log line: "direct (lan)",
// "relay (nyc)", "idle".
func describePath(p PeerPath) string {
	switch {
	case p.Path == PathDirect && p.Network != "":
		return fmt.Sprintf("%s (%s)", p.Path, p.Network)
	case p.Path == PathRelay && p.RelayRegion != "":
		return fmt.Sprintf("%s (%s)", p.Path, p.RelayRegion)
	default:
		return p.Path
	}
}

// describeNetwork is a network check for a log line.
func describeNetwork(nc *NetworkCheck) string {
	parts := []string{
		fmt.Sprintf("udp=%v", nc.UDP),
		fmt.Sprintf("ipv4=%v", nc.IPv4),
		fmt.Sprintf("ipv6=%v", nc.IPv6),
		"mapping-varies-by-destination=" + nc.MappingVariesByDestination,
		"upnp=" + nc.UPnP,
		"nat-pmp=" + nc.NATPMP,
		"pcp=" + nc.PCP,
	}
	if nc.PreferredRelay != "" {
		parts = append(parts, fmt.Sprintf("relay=%s (%.1f ms)", nc.PreferredRelay, nc.PreferredRelayLatencyMs))
	}
	return strings.Join(parts, " ")
}

// pathTracker remembers each peer's last path, so watchPaths logs a change
// once. Peers are known by their node key, which never leaves the tracker;
// a log line names a peer by its OS and the order it was first seen in.
type pathTracker struct {
	last    map[string]string
	label   map[string]string
	seen    int
	network string
}

func newPathTracker() *pathTracker {
	return &pathTracker{last: map[string]string{}, label: map[string]string{}}
}

// changes compares st with the last status it saw and returns one line per
// peer whose path changed, and one when the network check changed. A path
// going idle is not a change worth a line: an idle peer keeps the path it
// had until it next sends traffic.
func (t *pathTracker) changes(st *localStatus, nc *NetworkCheck) []string {
	var lines []string
	if nc != nil {
		if d := describeNetwork(nc); d != t.network {
			t.network = d
			lines = append(lines, "network check: "+d)
		}
	}
	if st == nil {
		return lines
	}
	for _, k := range slices.Sorted(maps.Keys(st.Peer)) {
		p := peerPathFrom(st.Peer[k])
		if p.Path == PathIdle {
			continue
		}
		now := describePath(p)
		label, ok := t.label[k]
		if !ok {
			t.seen++
			label = fmt.Sprintf("%s peer %d", cmp.Or(p.OS, "unknown"), t.seen)
			t.label[k] = label
		}
		before, had := t.last[k]
		if had && before == now {
			continue
		}
		t.last[k] = now
		if had {
			lines = append(lines, fmt.Sprintf("path to %s changed: %s -> %s", label, before, now))
		} else {
			lines = append(lines, fmt.Sprintf("path to %s: %s", label, now))
		}
	}
	return lines
}

// watchPaths logs each peer's path when it is first used and whenever it
// changes between direct and relayed, and the network check when it first
// lands and whenever it changes (#3883). It runs until stopCh is closed.
func (m *Manager) watchPaths(stopCh chan struct{}) {
	tracker := newPathTracker()
	netcheckDone := false
	tick := time.NewTicker(pathWatchInterval)
	defer tick.Stop()
	for {
		select {
		case <-stopCh:
			return
		case <-tick.C:
		}
		if m.currentStopCh() != stopCh {
			return
		}
		ctx, cancel := context.WithTimeout(context.Background(), localAPITimeout)
		st, err := m.localClient().Status(ctx)
		cancel()
		if err != nil {
			continue
		}
		if !netcheckDone && connectionFromStatus(st).Connected {
			ncCtx, ncCancel := context.WithTimeout(context.Background(), NetworkRefreshTimeout)
			m.refreshNetcheck(ncCtx)
			ncCancel()
			netcheckDone = true
		}
		nc := networkCheckFrom(m.cachedNetcheck(), st)
		for _, line := range tracker.changes(st, nc) {
			log.Printf("[remote] %s", line)
		}
	}
}

// loginTimeout bounds how long superviseLogin waits for tailscaled to either
// connect or ask for an interactive login. Running out means "not proven bad",
// so the node is left running.
var (
	loginTimeout      = time.Minute
	loginPollInterval = time.Second
)

// errReconnect is Status's error once superviseLogin has given up on a node.
var errReconnect = errors.New("couldn't reconnect to remote access; turn it off and on to try again")

func (m *Manager) localClient() *localAPIClient {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.localClientLocked()
}

func (m *Manager) localClientLocked() *localAPIClient {
	sock := tailscaleSocketPath(m.socketPath)
	if m.transport != nil {
		return &localAPIClient{
			socketPath: sock,
			httpClient: &http.Client{Transport: m.transport},
		}
	}
	return newLocalAPIClient(sock)
}

// startLocked is Start's body. m.mu must be held.
func (m *Manager) startLocked(params startParams) error {
	if m.running {
		return nil
	}
	if strings.HasPrefix(params.controlURL, "http://") {
		log.Printf("[remote] WARNING: Headscale control URL is using HTTP (%s). Auth keys will be sent in plaintext. Use HTTPS in production.", params.controlURL)
	}
	client := m.localClientLocked()
	ctx, cancel := context.WithTimeout(context.Background(), localAPITimeout)
	defer cancel()

	patch := localPrefsPatch{
		ControlURL:     params.controlURL,
		ControlURLSet:  true,
		Hostname:       nodeHostname(DeviceID()),
		HostnameSet:    true,
		WantRunning:    true,
		WantRunningSet: true,
		LoggedOut:      false,
		LoggedOutSet:   true,
	}
	if err := client.EditPrefs(ctx, patch); err != nil {
		m.failLocked(fmt.Errorf("%w: %w", errConfigureNode, err))
		return m.lastErr
	}
	if err := client.Start(ctx, params.authKey); err != nil {
		m.failLocked(fmt.Errorf("%w: %w", errStartNode, err))
		return m.lastErr
	}
	if params.login {
		if err := client.LoginInteractive(ctx); err != nil {
			m.failLocked(fmt.Errorf("%w: %w", errStartNode, err))
			return m.lastErr
		}
	}
	ch := make(chan struct{})
	m.stopCh = ch
	m.running = true
	m.lastErr = nil
	go m.watchPaths(ch)
	return nil
}

// stopLocked stops background watchers and marks the manager stopped. m.mu
// must be held.
func (m *Manager) stopLocked() {
	if m.stopCh != nil {
		close(m.stopCh)
		m.stopCh = nil
	}
	m.running = false
	m.stops++
}

// restartIfUnchanged is superviseLogin's re-enroll step. It starts tailscaled
// with key, or records keyErr, but only if nothing has stopped or started the
// manager since stopIfCurrent returned gen and remote access is still on. The
// check and the start share one hold of mu, so a Disable that lands while the
// key was being provisioned always wins. It reports whether it acted.
func (m *Manager) restartIfUnchanged(gen uint64, key string, keyErr error) (bool, error) {
	// Read before taking mu: settingsutil does database I/O. Disable stops the
	// manager before the setting is written, so stops is what closes the
	// window; the setting is a second guard.
	remoteOn := m.settings.GetRemoteAccess()
	controlURL := m.config().controlURL
	m.mu.Lock()
	defer m.mu.Unlock()
	if !remoteOn || m.stops != gen || m.running {
		return false, nil
	}
	if keyErr != nil {
		m.failLocked(fmt.Errorf("%w: %w", errProvision, keyErr))
		return true, m.lastErr
	}
	if err := m.startLocked(startParams{authKey: key, login: true, controlURL: controlURL}); err != nil {
		return true, err
	}
	return true, nil
}

// ensureStarted is EnsureStarted's and Enable's body. With freshKey false,
// persisted tailscaled state stands in for a key; with it true, a key is always
// provisioned (#2469).
func (m *Manager) ensureStarted(freshKey bool, provisionFn func() (string, error)) error {
	if m.IsRunning() {
		return nil
	}

	authKey := ""
	fromState := false
	if !freshKey {
		ctx, cancel := context.WithTimeout(context.Background(), localAPITimeout)
		st, err := m.localClient().StatusWithoutPeers(ctx)
		cancel()
		if err == nil {
			if st.BackendState == stateRunning && !needsInteractiveLogin(st) {
				m.mu.Lock()
				if !m.running {
					ch := make(chan struct{})
					m.stopCh = ch
					m.running = true
					m.lastErr = nil
					go m.watchPaths(ch)
				}
				m.mu.Unlock()
				return nil
			}
			fromState = st.HaveNodeKey && !needsInteractiveLogin(st)
		}
	}

	if !fromState {
		log.Printf("[remote] provisioning a key (fresh key requested: %v)", freshKey)
		key, err := m.provisionKey(provisionFn)
		if err != nil {
			return err
		}
		authKey = key
	}

	if err := m.start(startParams{authKey: authKey, login: !fromState}); err != nil {
		return err
	}
	// Without a provisioning service there is no fresh key to fall back on: a
	// login prompt is for an admin, and stopping the node would withdraw it.
	if m.config().provisioningURL != "" {
		go m.superviseLogin(fromState, provisionFn)
	}
	return nil
}

// provisionKey calls provisionFn, recording a failure for Status.
func (m *Manager) provisionKey(provisionFn func() (string, error)) (string, error) {
	key, err := provisionFn()
	if err != nil {
		err = fmt.Errorf("%w: %w", errProvision, err)
		m.mu.Lock()
		m.failLocked(err)
		m.mu.Unlock()
		return "", err
	}
	return key, nil
}

// currentStopCh is the current run's stop channel, or nil when stopped.
func (m *Manager) currentStopCh() chan struct{} {
	if m == nil {
		return nil
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.stopCh
}

// stopIfCurrent stops the manager and records err for Status, but only if ch
// is still the current run: a Disable or another start in the meantime wins.
// It returns the stop count after its own stop, for restartIfUnchanged.
func (m *Manager) stopIfCurrent(ch chan struct{}, err error) (uint64, bool) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if ch == nil || m.stopCh != ch {
		return 0, false
	}
	m.stopLocked()
	m.failLocked(err)
	return m.stops, true
}

// superviseLogin runs after ensureStarted. If tailscaled came from persisted
// state and control asks for an interactive login (#2466), re-enroll once with
// a fresh key. If that node, or one started with a fresh key, is asked to log
// in too, stop it and leave Status an error that says what to do.
func (m *Manager) superviseLogin(fromState bool, provisionFn func() (string, error)) {
	ch := m.currentStopCh()
	if !m.waitForLoginPrompt(ch) {
		return
	}
	if fromState {
		log.Printf("[remote] the tailnet rejected the saved enrollment, re-enrolling with a fresh key")
		gen, ok := m.stopIfCurrent(ch, nil)
		if !ok {
			return
		}
		key, keyErr := provisionFn()
		acted, err := m.restartIfUnchanged(gen, key, keyErr)
		if !acted {
			log.Printf("[remote] remote access was turned off during re-enroll, not restarting")
			return
		}
		if err != nil {
			log.Printf("[remote] re-enroll failed: %v", err)
			return
		}
		ch = m.currentStopCh()
		if !m.waitForLoginPrompt(ch) {
			return
		}
	}
	if _, ok := m.stopIfCurrent(ch, errReconnect); ok {
		log.Printf("[remote] the tailnet still asks for an interactive login, stopping remote access")
		ctx, cancel := context.WithTimeout(context.Background(), localAPITimeout)
		_ = m.localClient().EditPrefs(ctx, localPrefsPatch{
			WantRunning:    false,
			WantRunningSet: true,
		})
		cancel()
	}
}

// waitForLoginPrompt polls tailscaled until it is signed in (false), control asks
// for an interactive login (true), ch stops being the current run (false), or
// loginTimeout passes (false).
func (m *Manager) waitForLoginPrompt(ch chan struct{}) bool {
	if ch == nil {
		return false
	}
	ctx, cancel := context.WithTimeout(context.Background(), loginTimeout)
	defer cancel()
	tick := time.NewTicker(loginPollInterval)
	defer tick.Stop()
	for {
		if m.currentStopCh() != ch {
			return false
		}
		if st, err := m.localClient().StatusWithoutPeers(ctx); err == nil {
			if signedIn(st) {
				return false
			}
			if needsInteractiveLogin(st) {
				return true
			}
		}
		select {
		case <-ch:
			return false
		case <-ctx.Done():
			return false
		case <-tick.C:
		}
	}
}

// needsInteractiveLogin reports whether control has asked the node for a
// human login: NeedsLogin with an auth URL. NeedsLogin alone is not enough,
// because a node presenting a fresh pre-auth key sits in NeedsLogin with no
// auth URL until its first network map arrives.
//
// A node that was connected when its coordination service forgot it stays
// Running, offline, with the auth URL beside it (#5903).
func needsInteractiveLogin(st *localStatus) bool {
	if st == nil || st.AuthURL == "" {
		return false
	}
	return st.BackendState == stateNeedsLogin || st.BackendState == stateRunning && !signedIn(st)
}

// signedIn reports whether the coordination service has the node online.
// Running alone does not say so: tailscaled stays Running on its last network
// map through an outage, and for good when the service was replaced (#5903).
func signedIn(st *localStatus) bool {
	return st.BackendState == stateRunning && (st.Self == nil || st.Self.Online)
}

// connectionFromStatus maps a tailscaled status to whether the node is on the
// tailnet and, if it is, the URL peers reach it at. Start returns before the
// node authenticates, so only BackendState "Running" counts — "Starting",
// "NeedsLogin" and the rest are not connected, whatever IP the node may
// already hold.
//
// "NeedsLogin" with an auth URL is a failure: login cannot continue without a
// human (#1876), which for a node given a pre-auth key means control rejected
// the key or it expired. Without an auth URL it is a failure only once
// tailscaled reports one (loginFailure); until then it is the brief wait before
// a fresh key's first network map, and counts as connecting.
func connectionFromStatus(st *localStatus) StatusResult {
	if st == nil {
		return StatusResult{}
	}
	// A fresh pre-auth key also sits in NeedsLogin until its first network
	// map; only an auth URL means control wants a human.
	if needsInteractiveLogin(st) {
		return StatusResult{Error: errKeyRejected, Problem: ProblemKeyRejected}
	}
	switch st.BackendState {
	case stateRunning:
		dnsName := ""
		if st.Self != nil {
			dnsName = normalizeHostname(st.Self.DNSName)
		}
		if len(st.TailscaleIPs) == 0 {
			return StatusResult{Connected: true, DNSName: dnsName}
		}
		return StatusResult{Connected: true, RemoteURL: tailnetURL(st.TailscaleIPs[0]), DNSName: dnsName}
	case stateNeedsLogin:
		return loginFailure(st.Health)
	default:
		return StatusResult{}
	}
}

// loginFailure is why tailscaled's last sign-in failed, from its health text,
// or empty when it reports no failure. Without it a mistyped key or address
// reads as connecting forever (#5865). The text can quote the key, so none of
// it is passed on.
func loginFailure(health []string) StatusResult {
	for _, text := range health {
		reason, found := strings.CutPrefix(text, lastLoginErrorPrefix)
		if !found {
			continue
		}
		// The daemon's names for a request that got no usable answer;
		// anything else is the service's own refusal.
		if strings.Contains(reason, "fetch control key") || strings.Contains(reason, "register request") {
			return StatusResult{Error: errServiceUnreachable, Problem: ProblemServiceUnreachable}
		}
		return StatusResult{Error: errKeyRejected, Problem: ProblemKeyRejected}
	}
	return StatusResult{}
}

// tailnetURL is the URL peers reach the Quark at on its tailnet address ip:
// the listener the server actually bound, over HTTPS when it serves TLS
// (#5245). The tunnel's WireGuard handshake is X25519 alone, so traffic
// recorded on a relay today could be decrypted by a future quantum computer;
// the Quark's TLS 1.3 listener negotiates the hybrid X25519MLKEM768 exchange
// inside the tunnel, which keeps that recording sealed.
func tailnetURL(ip netip.Addr) string {
	scheme := "http"
	if serverutil.ServingTLS() {
		scheme = "https"
	}
	return scheme + "://" + net.JoinHostPort(ip.String(), strconv.Itoa(serverutil.ServingPort()))
}

// nodeHostname is the Tailscale hostname for the Quark with deviceID:
// "quark-" and the first eight hex digits of the ID. It is stable across
// restarts and distinct per device, so Headscale and MagicDNS can tell one
// Quark from another (#2358, #1880) instead of suffixing a shared "quark".
func nodeHostname(deviceID string) string {
	return "quark-" + deviceID[:min(8, len(deviceID))]
}

// newPairDeviceID is a random ID for one paired device, which the
// provisioning service logs and rate-limits the key against.
func newPairDeviceID() (string, error) {
	b := make([]byte, 16)
	if _, err := rand.Read(b); err != nil {
		return "", fmt.Errorf("generate device id: %w", err)
	}
	return "pair-" + hex.EncodeToString(b), nil
}

func tailscaleSocketPath(override string) string {
	if override != "" {
		return override
	}
	if p := os.Getenv(tailscaleSocketEnv); p != "" {
		return p
	}
	return defaultTailscaleSocket
}

func statSocketPath(path string) error {
	_, err := os.Stat(path)
	return err
}
