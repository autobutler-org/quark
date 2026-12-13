// cspell:words netcheck natpmp upnp

package settings

import (
	"context"
	"errors"
	"net/netip"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func boolPtr(v bool) *bool { return &v }

// TestPeerPathFrom pins how a peer's status maps to a path (#3883): a
// current address is direct, labeled by whether it is private or public; an
// active peer with none is relayed through its home region; a quiet one is
// idle.
func TestPeerPathFrom(t *testing.T) {
	cases := []struct {
		name string
		ps   localPeerStatus
		want PeerPath
	}{
		{"direct on the home network", localPeerStatus{OS: "iOS", CurAddr: "192.168.1.20:41641", Relay: "nyc", Active: true},
			PeerPath{OS: "iOS", Path: PathDirect, Network: NetworkLAN}},
		{"direct over the internet", localPeerStatus{OS: "iOS", CurAddr: "203.0.113.9:3478", Relay: "nyc", Active: true},
			PeerPath{OS: "iOS", Path: PathDirect, Network: NetworkInternet}},
		{"direct over IPv6", localPeerStatus{OS: "android", CurAddr: "[2001:db8::1]:41641", Active: true},
			PeerPath{OS: "android", Path: PathDirect, Network: NetworkInternet}},
		{"relayed", localPeerStatus{OS: "iOS", Relay: "sea", Active: true},
			PeerPath{OS: "iOS", Path: PathRelay, RelayRegion: "sea"}},
		{"through a peer relay", localPeerStatus{OS: "iOS", PeerRelay: "10.0.0.2:7777:vni:1", Relay: "sea", Active: true},
			PeerPath{OS: "iOS", Path: PathPeerRelay}},
		{"idle", localPeerStatus{OS: "iOS", Relay: "sea"},
			PeerPath{OS: "iOS", Path: PathIdle, RelayRegion: "sea"}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := peerPathFrom(&tc.ps); got != tc.want {
				t.Errorf("peerPathFrom = %+v; want %+v", got, tc.want)
			}
		})
	}
}

// TestPeerPathFrom_CarriesCounters keeps the handshake and byte counts, the
// numbers a measurement run reads.
func TestPeerPathFrom_CarriesCounters(t *testing.T) {
	hs := time.Date(2026, 11, 16, 9, 0, 0, 0, time.UTC)
	got := peerPathFrom(&localPeerStatus{Online: true, LastHandshake: hs, RxBytes: 10, TxBytes: 20})
	if !got.Online || !got.LastHandshake.Equal(hs) || got.RxBytes != 10 || got.TxBytes != 20 {
		t.Errorf("peerPathFrom = %+v; want online, the handshake and both byte counts", got)
	}
}

// TestAddressNetwork sorts addresses into private and public without
// returning them.
func TestAddressNetwork(t *testing.T) {
	for addr, want := range map[string]string{
		"10.1.2.3:1":            NetworkLAN,
		"172.16.0.1:1":          NetworkLAN,
		"192.168.0.1:1":         NetworkLAN,
		"100.100.1.1:1":         NetworkLAN,
		"169.254.1.1:1":         NetworkLAN,
		"[fd00::1]:1":           NetworkLAN,
		"[::ffff:10.0.0.1]:1":   NetworkLAN,
		"8.8.8.8:1":             NetworkInternet,
		"[2606:4700::1111]:443": NetworkInternet,
		"not an address":        "",
	} {
		if got := addressNetwork(addr); got != want {
			t.Errorf("addressNetwork(%q) = %q; want %q", addr, got, want)
		}
	}
}

// TestNetworkCheckFrom_HoldsNoAddresses maps a network check into the report
// without the public address it found (#3613's redaction rule).
func TestNetworkCheckFrom_HoldsNoAddresses(t *testing.T) {
	r := &netcheckReport{
		Now:                   time.Date(2026, 11, 16, 9, 0, 0, 0, time.UTC),
		UDP:                   true,
		IPv4:                  true,
		MappingVariesByDestIP: boolPtr(true),
		UPnP:                  boolPtr(false),
		PreferredDERP:         2,
		RegionLatency:         map[int]time.Duration{2: 23500 * time.Microsecond},
	}
	st := &localStatus{Self: &localPeerStatus{Relay: "sfo"}}
	nc := networkCheckFrom(r, st)
	want := NetworkCheck{
		At: r.Now, UDP: true, IPv4: true,
		MappingVariesByDestination: "yes", UPnP: "no", NATPMP: "unknown", PCP: "unknown",
		PreferredRelay: "sfo", PreferredRelayLatencyMs: 23.5,
	}
	if nc == nil || *nc != want {
		t.Fatalf("networkCheckFrom = %+v; want %+v", nc, want)
	}
	if networkCheckFrom(nil, st) != nil {
		t.Error("networkCheckFrom(nil) is not nil; want no check before the first one runs")
	}
}

// TestPathTracker_LogsChangesOnly logs a peer's path the first time it
// carries traffic and again only when it moves between relay and direct, and
// never puts an address or key in the line.
func TestPathTracker_LogsChangesOnly(t *testing.T) {
	phone := "nodekey:0123456789abcdef0123456789abcdef"
	st := func(ps localPeerStatus) *localStatus {
		return &localStatus{Peer: map[string]*localPeerStatus{phone: &ps}}
	}
	tr := newPathTracker()

	steps := []struct {
		ps   localPeerStatus
		want []string
	}{
		{localPeerStatus{OS: "iOS", Relay: "nyc"}, nil},
		{localPeerStatus{OS: "iOS", Relay: "nyc", Active: true}, []string{"path to iOS peer 1: relay (nyc)"}},
		{localPeerStatus{OS: "iOS", Relay: "nyc", Active: true}, nil},
		{localPeerStatus{OS: "iOS", CurAddr: "198.51.100.7:41641", Active: true},
			[]string{"path to iOS peer 1 changed: relay (nyc) -> direct (internet)"}},
		{localPeerStatus{OS: "iOS", Relay: "nyc"}, nil},
		{localPeerStatus{OS: "iOS", Relay: "nyc", Active: true},
			[]string{"path to iOS peer 1 changed: direct (internet) -> relay (nyc)"}},
	}
	for i, step := range steps {
		got := tr.changes(st(step.ps), nil)
		if strings.Join(got, "|") != strings.Join(step.want, "|") {
			t.Errorf("step %d: changes = %q; want %q", i, got, step.want)
		}
		for _, line := range got {
			if strings.Contains(line, "198.51.100.7") || strings.Contains(line, phone) {
				t.Errorf("step %d: %q holds an address or key", i, line)
			}
		}
	}
}

// TestPathTracker_LogsNetworkCheckOnChange logs the network check when it
// first lands and when a field changes, not on every read.
func TestPathTracker_LogsNetworkCheckOnChange(t *testing.T) {
	tr := newPathTracker()
	nc := &NetworkCheck{UDP: true, MappingVariesByDestination: "no", UPnP: "no", NATPMP: "no", PCP: "no", PreferredRelay: "nyc", PreferredRelayLatencyMs: 12}
	if got := tr.changes(nil, nc); len(got) != 1 || !strings.HasPrefix(got[0], "network check: udp=true") {
		t.Fatalf("first check = %q; want one network check line", got)
	}
	again := *nc
	if got := tr.changes(nil, &again); len(got) != 0 {
		t.Errorf("unchanged check = %q; want nothing", got)
	}
	again.UPnP = "yes"
	if got := tr.changes(nil, &again); len(got) != 1 || !strings.Contains(got[0], "upnp=yes") {
		t.Errorf("changed check = %q; want a line with upnp=yes", got)
	}
}

// TestPathReport_Stopped reports an unreachable tailscaled socket as not
// connected with no peers, so the endpoint answers before remote access is on.
func TestPathReport_Stopped(t *testing.T) {
	t.Setenv(tailscaleSocketEnv, filepath.Join(t.TempDir(), "missing.sock"))
	got, err := NewManager(nil).PathReport(PathReportParams{RefreshNetwork: true})
	if err != nil || got.Connected || got.Peers == nil || len(got.Peers) != 0 || got.Network != nil {
		t.Errorf("PathReport(refresh) = %+v, %v; want not connected, an empty peer list, no error", got, err)
	}
}

// TestPathReport_ConnectedWithRefresh verifies PathReport reads peers from
// tailscaled's LocalAPI, triggers ReSTUN + netcheck on RefreshNetwork=true,
// and caches the check for subsequent reads.
func TestPathReport_ConnectedWithRefresh(t *testing.T) {
	mock := startMockTailscaled(t, localStatus{
		BackendState: stateRunning,
		HaveNodeKey:  true,
		TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.7")},
		Self:         &localPeerStatus{Relay: "nyc"},
		Peer: map[string]*localPeerStatus{
			"nodekey:b": {OS: "android", Online: false, Relay: "sfo"},
			"nodekey:a": {OS: "iOS", Online: true, CurAddr: "192.168.1.20:41641", Active: true, RxBytes: 100, TxBytes: 200},
		},
	})
	mgr := NewManager(nil)
	mgr.socketPath = mock.socketPath

	checkTime := time.Date(2026, 12, 13, 8, 0, 0, 0, time.UTC)
	var netcheckCalls int
	mgr.netcheckFn = func(context.Context) (*netcheckReport, error) {
		netcheckCalls++
		return &netcheckReport{
			Now:                   checkTime,
			UDP:                   true,
			IPv4:                  true,
			MappingVariesByDestIP: boolPtr(false),
			UPnP:                  boolPtr(true),
			PreferredDERP:         1,
			RegionLatency:         map[int]time.Duration{1: 14500 * time.Microsecond},
		}, nil
	}

	// Before any refresh, peers are reported (online first) and Network is nil.
	first, err := mgr.PathReport(PathReportParams{})
	if err != nil {
		t.Fatalf("PathReport() = %v", err)
	}
	if !first.Connected || first.Network != nil {
		t.Fatalf("first report = %+v; want connected with nil Network before first check", first)
	}
	if len(first.Peers) != 2 || first.Peers[0].OS != "iOS" || first.Peers[0].Path != PathDirect || first.Peers[0].Network != NetworkLAN || first.Peers[1].OS != "android" || first.Peers[1].Path != PathIdle {
		t.Fatalf("first.Peers = %+v; want online iOS direct/lan then offline android idle", first.Peers)
	}

	// Refresh triggers ReSTUN and runs netcheck.
	refreshed, err := mgr.PathReport(PathReportParams{RefreshNetwork: true})
	if err != nil {
		t.Fatalf("PathReport(refresh) = %v", err)
	}
	if netcheckCalls != 1 {
		t.Errorf("netcheckCalls = %d; want 1", netcheckCalls)
	}
	mock.mu.Lock()
	restunCalls := mock.restunCalls
	mock.mu.Unlock()
	if restunCalls != 1 {
		t.Errorf("restunCalls = %d; want 1", restunCalls)
	}
	wantNC := NetworkCheck{
		At:                         checkTime,
		UDP:                        true,
		IPv4:                       true,
		MappingVariesByDestination: "no",
		UPnP:                       "yes",
		NATPMP:                     "unknown",
		PCP:                        "unknown",
		PreferredRelay:             "nyc",
		PreferredRelayLatencyMs:    14.5,
	}
	if refreshed.Network == nil || *refreshed.Network != wantNC {
		t.Fatalf("refreshed.Network = %+v; want %+v", refreshed.Network, wantNC)
	}

	// A failed subsequent refresh preserves the cached check rather than erasing it.
	mgr.netcheckFn = func(context.Context) (*netcheckReport, error) {
		return nil, errors.New("probe timed out")
	}
	kept, err := mgr.PathReport(PathReportParams{RefreshNetwork: true})
	if err != nil {
		t.Fatalf("PathReport(failed refresh) = %v", err)
	}
	if kept.Network == nil || *kept.Network != wantNC {
		t.Errorf("kept.Network = %+v; want previous check %+v preserved", kept.Network, wantNC)
	}
}
