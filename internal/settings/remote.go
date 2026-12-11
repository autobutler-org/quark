package settings

import (
	"cmp"
	"context"
	"crypto/rand"
	"crypto/tls"
	"encoding/hex"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"golang.org/x/time/rate"
	"log"
	"net"
	"net/http"
	"net/http/httputil"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"sync"
	"tailscale.com/envknob"
	"tailscale.com/ipn"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/logtail"
	"tailscale.com/net/netcheck"
	"tailscale.com/tsnet"
	"tailscale.com/types/key"
	"tailscale.com/types/opt"
	"time"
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
	key, err := ProvisionAuthKey(ProvisionAuthKeyParams{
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

// pathWatchInterval is how often watchPaths reads the node's peers. A path
// upgrade from relay to direct usually lands within seconds of traffic, so
// this catches each change without costing anything noticeable.
const pathWatchInterval = 15 * time.Second

// pathReport is PathReport for the node s.
func pathReport(ctx context.Context, s *tsnet.Server) (PathReportResult, error) {
	lc, err := s.LocalClient()
	if err != nil {
		return PathReportResult{Peers: []PeerPath{}}, err
	}
	st, err := lc.Status(ctx)
	if err != nil {
		return PathReportResult{Peers: []PeerPath{}}, err
	}
	result := PathReportResult{
		Connected: connectionFromStatus(st).Connected,
		Network:   networkCheckFrom(lastNetcheck(ctx, s), st),
		Peers:     peerPathsFrom(st),
	}
	return result, nil
}

// lastNetcheck is the node's most recent network check, nil before the first.
func lastNetcheck(ctx context.Context, s *tsnet.Server) *netcheck.Report {
	sys := s.Sys()
	if sys == nil {
		return nil
	}
	conn, ok := sys.MagicSock.GetOK()
	if !ok || conn == nil {
		return nil
	}
	return conn.GetLastNetcheckReport(ctx)
}

// refreshNetcheck asks s's node for a new network check and waits up to
// timeout for it to land.
func refreshNetcheck(s *tsnet.Server, timeout time.Duration) {
	sys := s.Sys()
	if sys == nil {
		return
	}
	conn, ok := sys.MagicSock.GetOK()
	if !ok || conn == nil {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	awaitFreshNetcheck(ctx, conn.GetLastNetcheckReport, func() { conn.ReSTUN("remote-access path report") }, netcheckPollInterval)
}

// netcheckPollInterval is how often awaitFreshNetcheck looks for the check it
// asked for.
const netcheckPollInterval = 200 * time.Millisecond

// awaitFreshNetcheck notes the last check's time, calls trigger, and polls
// last until a check newer than that lands or ctx ends. It returns the newest
// check it saw, which is the old one (or nil) when the new one never landed.
func awaitFreshNetcheck(ctx context.Context, last func(context.Context) *netcheck.Report, trigger func(), every time.Duration) *netcheck.Report {
	before := last(ctx)
	var since time.Time
	if before != nil {
		since = before.Now
	}
	trigger()
	tick := time.NewTicker(every)
	defer tick.Stop()
	for {
		if r := last(ctx); r != nil && r.Now.After(since) {
			return r
		}
		select {
		case <-ctx.Done():
			return before
		case <-tick.C:
		}
	}
}

// peerPathsFrom lists every peer in st, online first, then by OS.
func peerPathsFrom(st *ipnstate.Status) []PeerPath {
	paths := []PeerPath{}
	if st == nil {
		return paths
	}
	for _, k := range st.Peers() {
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
func peerPathFrom(ps *ipnstate.PeerStatus) PeerPath {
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
func networkCheckFrom(r *netcheck.Report, st *ipnstate.Status) *NetworkCheck {
	if r == nil {
		return nil
	}
	nc := &NetworkCheck{
		At:                         r.Now,
		UDP:                        r.UDP,
		IPv4:                       r.IPv4,
		IPv6:                       r.IPv6,
		MappingVariesByDestination: optString(r.MappingVariesByDestIP),
		UPnP:                       optString(r.UPnP),
		NATPMP:                     optString(r.PMP),
		PCP:                        optString(r.PCP),
	}
	if st != nil && st.Self != nil {
		nc.PreferredRelay = st.Self.Relay
	}
	if d, ok := r.RegionLatency[r.PreferredDERP]; ok && r.PreferredDERP != 0 {
		nc.PreferredRelayLatencyMs = float64(d.Microseconds()) / 1000
	}
	return nc
}

// optString is "yes", "no" or "unknown".
func optString(b opt.Bool) string {
	v, ok := b.Get()
	switch {
	case !ok:
		return "unknown"
	case v:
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
	last    map[key.NodePublic]string
	label   map[key.NodePublic]string
	seen    int
	network string
}

func newPathTracker() *pathTracker {
	return &pathTracker{last: map[key.NodePublic]string{}, label: map[key.NodePublic]string{}}
}

// changes compares st with the last status it saw and returns one line per
// peer whose path changed, and one when the network check changed. A path
// going idle is not a change worth a line: an idle peer keeps the path it
// had until it next sends traffic.
func (t *pathTracker) changes(st *ipnstate.Status, nc *NetworkCheck) []string {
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
	for _, k := range st.Peers() {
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
// lands and whenever it changes (#3883). It runs until s stops being the
// current node.
func (m *Manager) watchPaths(s *tsnet.Server) {
	tracker := newPathTracker()
	tick := time.NewTicker(pathWatchInterval)
	defer tick.Stop()
	for range tick.C {
		if m.currentServer() != s {
			return
		}
		lc, err := s.LocalClient()
		if err != nil {
			continue
		}
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		st, err := lc.Status(ctx)
		var nc *NetworkCheck
		if err == nil {
			nc = networkCheckFrom(lastNetcheck(ctx, s), st)
		}
		cancel()
		if err != nil {
			continue
		}
		for _, line := range tracker.changes(st, nc) {
			log.Printf("[remote] %s", line)
		}
	}
}

// loginTimeout bounds how long superviseLogin waits for a node to either
// connect or ask for an interactive login. Running out means "not proven
// bad", so the node is left running.
const loginTimeout = time.Minute

// errReconnect is Status's error once superviseLogin has given up on a node.
var errReconnect = errors.New("couldn't reconnect to remote access; turn it off and on to try again")

// startLocked is Start's body. m.mu must be held.
func (m *Manager) startLocked(authKey string) error {
	// The library uploads diagnostic logs and client metrics to its vendor
	// from the moment a node starts until the coordination server's first
	// map response, and for the life of the process if that response never
	// comes (#3786). Turn it off before a node exists. Release builds also
	// pass ts_omit_logtail, which compiles the uploader out.
	logtail.Disable()
	envknob.SetNoLogsNoSupport()
	if m.running {
		return nil
	}
	dir := stateDir()
	if err := os.MkdirAll(dir, 0700); err != nil {
		m.lastErr = fmt.Errorf("failed to create tsnet state dir: %w", err)
		return m.lastErr
	}
	m.srv = &tsnet.Server{
		Hostname:   nodeHostname(DeviceID()),
		AuthKey:    authKey,
		Dir:        dir,
		ControlURL: controlURL(),
		Logf: func(format string, args ...any) {
			log.Printf("[tsnet] "+format, args...)
		},
		// Without this, tsnet sends its interactive login URL to plain
		// log.Printf, unprefixed (#2466).
		UserLogf: func(format string, args ...any) {
			log.Printf("[tsnet] "+format, args...)
		},
	}
	if err := m.srv.Start(); err != nil {
		m.srv = nil
		m.lastErr = fmt.Errorf("failed to start tsnet: %w", err)
		return m.lastErr
	}
	m.running = true
	m.lastErr = nil
	go m.watchPaths(m.srv)
	return nil
}

// startProxyLocked is StartProxy's body. m.mu must be held.
func (m *Manager) startProxyLocked(localPort int, localTLS bool) error {
	if m.proxyLn != nil {
		return nil // already started
	}
	if m.srv == nil {
		m.lastErr = fmt.Errorf("tsnet not started")
		return m.lastErr
	}
	ln, err := m.srv.Listen("tcp", ":80")
	if err != nil {
		m.lastErr = fmt.Errorf("tsnet listen failed: %w", err)
		return m.lastErr
	}
	m.proxyLn = ln
	scheme := "http"
	if localTLS {
		scheme = "https"
	}
	target := &url.URL{
		Scheme: scheme,
		Host:   fmt.Sprintf("localhost:%d", localPort),
	}
	rp := newProxy(target, localTLS)
	go func() {
		srv := serverutil.NewHTTPServer(serverutil.NewHTTPServerParams{Handler: rp})
		if err := srv.Serve(ln); err != nil {
			log.Printf("[tsnet] proxy stopped: %v", err)
		}
	}()
	return nil
}

// stopLocked closes the proxy and the node. m.mu must be held.
func (m *Manager) stopLocked() {
	if m.proxyLn != nil {
		m.proxyLn.Close()
		m.proxyLn = nil
	}
	if m.srv != nil {
		m.srv.Close()
		m.srv = nil
	}
	m.running = false
	m.stops++
}

// restartIfUnchanged is superviseLogin's re-enroll step. It starts the node
// and proxy with key, or records keyErr, but only if nothing has stopped or
// started a node since stopIfCurrent returned gen and remote access is still
// on. The check and the start share one hold of mu, so a Disable that lands
// while the key was being provisioned always wins. It reports whether it
// acted.
func (m *Manager) restartIfUnchanged(gen uint64, key string, keyErr error, localPort int, localTLS bool) (bool, error) {
	// Read before taking mu: settingsutil does database I/O. Disable stops the
	// node before the setting is written, so stops is what closes the window;
	// the setting is a second guard.
	remoteOn := m.settings.GetRemoteAccess()
	m.mu.Lock()
	defer m.mu.Unlock()
	if !remoteOn || m.stops != gen || m.srv != nil {
		return false, nil
	}
	if keyErr != nil {
		m.lastErr = fmt.Errorf("provision: %w", keyErr)
		return true, m.lastErr
	}
	if err := m.startLocked(key); err != nil {
		return true, fmt.Errorf("start tsnet: %w", err)
	}
	if err := m.startProxyLocked(localPort, localTLS); err != nil {
		m.stopLocked()
		return true, fmt.Errorf("start proxy: %w", err)
	}
	return true, nil
}

// ensureStarted is EnsureStarted's and Enable's body. With freshKey false,
// persisted state stands in for a key; with it true, a key is always
// provisioned, and superviseLogin never deletes the state dir, because that
// state holds the machine key Headscale knows the node by (#2469).
func (m *Manager) ensureStarted(freshKey bool, localPort int, localTLS bool, provisionFn func() (string, error)) error {
	if m.IsRunning() {
		return nil
	}

	authKey := ""
	fromState := !freshKey && HasPersistedState()
	if !fromState {
		log.Printf("[remote] provisioning a key (fresh key requested: %v)", freshKey)
		key, err := m.provisionKey(provisionFn)
		if err != nil {
			return err
		}
		authKey = key
	}

	if err := m.startWithProxy(authKey, localPort, localTLS); err != nil {
		return err
	}
	go m.superviseLogin(fromState, localPort, localTLS, provisionFn)
	return nil
}

// provisionKey calls provisionFn, recording a failure for Status.
func (m *Manager) provisionKey(provisionFn func() (string, error)) (string, error) {
	key, err := provisionFn()
	if err != nil {
		err = fmt.Errorf("provision: %w", err)
		m.mu.Lock()
		m.lastErr = err
		m.mu.Unlock()
		return "", err
	}
	return key, nil
}

// startWithProxy starts the node with authKey ("" reuses persisted state) and
// then its proxy, stopping the node again if the proxy cannot listen.
func (m *Manager) startWithProxy(authKey string, localPort int, localTLS bool) error {
	if err := m.Start(authKey); err != nil {
		return fmt.Errorf("start tsnet: %w", err)
	}
	if err := m.StartProxy(localPort, localTLS); err != nil {
		m.Stop()
		return fmt.Errorf("start proxy: %w", err)
	}
	return nil
}

// currentServer is the running node, or nil.
func (m *Manager) currentServer() *tsnet.Server {
	if m == nil {
		return nil
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.srv
}

// stopIfCurrent stops the node and records err for Status, but only if s is
// still the running node: a Disable or another start in the meantime wins.
// It returns the stop count after its own stop, for restartIfUnchanged.
func (m *Manager) stopIfCurrent(s *tsnet.Server, err error) (uint64, bool) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if s == nil || m.srv != s {
		return 0, false
	}
	m.stopLocked()
	m.lastErr = err
	return m.stops, true
}

// superviseLogin runs after EnsureStarted. A node that control asks to log in
// interactively would otherwise sit there forever, with tsnet logging the
// login URL every five seconds (#2466). If the node came from persisted
// state, that state is dead: delete it and enroll once more with a fresh key.
// If that node, or one started with a fresh key, is asked to log in too, stop
// it and leave Status an error that says what to do.
func (m *Manager) superviseLogin(fromState bool, localPort int, localTLS bool, provisionFn func() (string, error)) {
	s := m.currentServer()
	if !m.waitForLoginPrompt(s) {
		return
	}
	if fromState {
		log.Printf("[remote] the tailnet rejected the saved enrollment, re-enrolling with a fresh key")
		gen, ok := m.stopIfCurrent(s, nil)
		if !ok {
			return
		}
		if err := os.RemoveAll(stateDir()); err != nil {
			m.mu.Lock()
			m.lastErr = fmt.Errorf("failed to remove tsnet state dir: %w", err)
			m.mu.Unlock()
			return
		}
		key, keyErr := provisionFn()
		acted, err := m.restartIfUnchanged(gen, key, keyErr, localPort, localTLS)
		if !acted {
			log.Printf("[remote] remote access was turned off during re-enroll, not restarting")
			return
		}
		if err != nil {
			log.Printf("[remote] re-enroll failed: %v", err)
			return
		}
		s = m.currentServer()
		if !m.waitForLoginPrompt(s) {
			return
		}
	}
	if _, ok := m.stopIfCurrent(s, errReconnect); ok {
		log.Printf("[remote] the tailnet still asks for an interactive login, stopping remote access")
	}
}

// waitForLoginPrompt polls s until it is Running (false), control asks it for
// an interactive login (true), it stops being the current node (false), or
// loginTimeout passes (false).
func (m *Manager) waitForLoginPrompt(s *tsnet.Server) bool {
	if s == nil {
		return false
	}
	lc, err := s.LocalClient()
	if err != nil {
		return false
	}
	ctx, cancel := context.WithTimeout(context.Background(), loginTimeout)
	defer cancel()
	tick := time.NewTicker(time.Second)
	defer tick.Stop()
	for {
		if m.currentServer() != s {
			return false
		}
		if st, err := lc.StatusWithoutPeers(ctx); err == nil {
			if st.BackendState == ipn.Running.String() {
				return false
			}
			if needsInteractiveLogin(st) {
				return true
			}
		}
		select {
		case <-ctx.Done():
			return false
		case <-tick.C:
		}
	}
}

// needsInteractiveLogin reports whether control has asked the node for a
// human login: NeedsLogin with an auth URL. NeedsLogin alone is not enough. A
// node with no saved key enters NeedsLogin before it presents a pre-auth key
// and stays there until its first network map, with no auth URL, even when the key
// is good (tailscale.com LocalBackend.startLocked skips cc.Login without a
// node key, and nextStateLocked keeps NeedsLogin until a network map arrives).
func needsInteractiveLogin(st *ipnstate.Status) bool {
	return st != nil && st.BackendState == ipn.NeedsLogin.String() && st.AuthURL != ""
}

// newProxy builds the reverse proxy that carries tailnet traffic to the quark
// serving on target.
func newProxy(target *url.URL, localTLS bool) *httputil.ReverseProxy {
	rp := &httputil.ReverseProxy{
		Rewrite: func(r *httputil.ProxyRequest) {
			r.SetURL(target)
			r.Out.Host = target.Host
			// Rewrite strips inbound forwarding headers; without this every
			// tailnet peer reaches the quark as 127.0.0.1 and they all share
			// one login rate-limit bucket.
			r.SetXForwarded()
		},
	}
	transport := http.DefaultTransport.(*http.Transport).Clone()
	transport.MaxIdleConnsPerHost = proxyMaxIdleConnsPerHost
	if localTLS {
		// The quark presents its own self-signed cert, and this hop is a
		// loopback connection to that same process — there is no third party to
		// authenticate, and no CA that could vouch for the cert.
		transport.TLSClientConfig = &tls.Config{InsecureSkipVerify: true}
	}
	rp.Transport = transport
	return rp
}

// proxyMaxIdleConnsPerHost is how many idle loopback connections the proxy
// keeps to the quark. The default of 2 made every request past the second in
// flight open a new connection, over TLS a full handshake each (#2755).
const proxyMaxIdleConnsPerHost = 32

// connectionFromStatus maps a tsnet status to whether the node is on the
// tailnet and, if it is, the URL peers reach it at. tsnet.Server.Start returns
// before the node authenticates, so only BackendState "Running" counts —
// "Starting", "NeedsLogin" and the rest are not connected, whatever IP the
// node may already hold.
//
// "NeedsLogin" with an auth URL is a failure: login cannot continue without a
// human (#1876), which for a node given a pre-auth key means control rejected
// the key or it expired. Without an auth URL it is the brief wait before a
// fresh key's first network map, and counts as connecting.
func connectionFromStatus(st *ipnstate.Status) StatusResult {
	if st == nil {
		return StatusResult{}
	}
	switch st.BackendState {
	case ipn.Running.String():
		if len(st.TailscaleIPs) == 0 {
			return StatusResult{Connected: true}
		}
		return StatusResult{Connected: true, RemoteURL: fmt.Sprintf("http://%s:80", st.TailscaleIPs[0])}
	case ipn.NeedsLogin.String():
		// A fresh pre-auth key also sits in NeedsLogin until its first network
		// map; only an auth URL means control wants a human.
		if needsInteractiveLogin(st) {
			return StatusResult{Error: errKeyRejected}
		}
		return StatusResult{}
	default:
		return StatusResult{}
	}
}

// nodeHostname is the tsnet hostname for the Quark with deviceID:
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

func controlURL() string {
	u := os.Getenv("QUARK_HEADSCALE_URL")
	if u == "" {
		u = defaultControlURL
	}
	if strings.HasPrefix(u, "http://") {
		log.Printf("[remote] WARNING: Headscale control URL is using HTTP (%s). Auth keys will be sent in plaintext. Use HTTPS in production.", u)
	}
	return u
}

// stateDir returns the path where tsnet should persist its state. On Linux it
// prefers the system service directory if the parent exists; otherwise it falls
// back to the user's home config directory. Directory creation is left to the
// caller (Start).
func stateDir() string {
	if runtime.GOOS == "linux" {
		svcDir := "/var/lib/quark/tsnet"
		if _, err := os.Stat(filepath.Dir(svcDir)); err == nil {
			return svcDir
		}
	}
	home, err := os.UserHomeDir()
	if err != nil {
		home = os.TempDir()
	}
	return filepath.Join(home, ".config", "quark", "tsnet")
}
