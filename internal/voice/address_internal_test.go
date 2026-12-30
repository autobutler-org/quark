package voice

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/netip"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/testkit"
)

// names answers lookups from a table, and IP addresses as the system does.
func names(table map[string][]string) func(context.Context, string, string) ([]netip.Addr, error) {
	return func(ctx context.Context, network, host string) ([]netip.Addr, error) {
		if _, err := netip.ParseAddr(host); err == nil {
			return net.DefaultResolver.LookupNetIP(ctx, network, host)
		}
		var found []netip.Addr
		for _, address := range table[host] {
			found = append(found, netip.MustParseAddr(address))
		}
		if len(found) == 0 {
			return nil, errors.New("no such host")
		}
		return found, nil
	}
}

func TestPublicAddress(t *testing.T) {
	t.Parallel()
	own := ownAddress()
	lookup := names(map[string][]string{
		"quark.example.com": {"203.0.113.7"},
		"mapped.example":    {"::ffff:203.0.113.7"},
		"hosts.example":     {"127.0.0.2"},
		"both.example":      {own, "203.0.113.7"},
		"split.example":     {own},
		"docker.example":    {"192.0.2.20"},
	})
	for _, tc := range []struct{ name, address, want string }{
		{"unset", "", ""},
		{"an IP address", "203.0.113.7", "203.0.113.7"},
		{"a hostname", "quark.example.com", "203.0.113.7"},
		{"an IPv4 address written as IPv6", "mapped.example", "203.0.113.7"},
		{"the Docker host's name", "docker.example", "192.0.2.20"},
		{"a home address that isn't this machine's", "10.255.254.253", "10.255.254.253"},
		{"this machine's address beside the public one", "both.example", "203.0.113.7"},
	} {
		got, err := (&Server{ctx: t.Context(), address: tc.address, lookup: lookup}).publicAddress()
		if err != nil || got != tc.want {
			t.Errorf("%s: got %q, %v, want %q", tc.name, got, err, tc.want)
		}
	}
	for name, address := range map[string]string{
		"a name that can't be looked up":  "missing.example",
		"a URL":                           "https://quark.example.com",
		"an address with a port":          "203.0.113.7:41911",
		"loopback":                        "127.0.0.1",
		"a name in the hosts file":        "hosts.example",
		"every interface":                 "0.0.0.0",
		"a link-local address":            "169.254.1.1",
		"a multicast address":             "224.0.0.251",
		"an IPv6 address":                 "2001:db8::7",
		"a name for this machine at home": "split.example",
	} {
		if got, err := (&Server{ctx: t.Context(), address: address, lookup: lookup}).publicAddress(); err == nil {
			t.Errorf("%s: got %q, want an error", name, got)
		}
	}
}

// TestPublicAddress_SlowResolver has a resolver that never answers.
func TestPublicAddress_SlowResolver(t *testing.T) {
	t.Parallel()
	s := &Server{ctx: t.Context(), address: "quark.example.com", lookup: func(ctx context.Context, _, _ string) ([]netip.Addr, error) {
		<-ctx.Done()
		return nil, ctx.Err()
	}}
	began := time.Now()
	if got, err := s.publicAddress(); err == nil {
		t.Errorf("got %q, want an error", got)
	}
	if took := time.Since(began); took > lookupTimeout+time.Second {
		t.Errorf("gave up after %v, want %v", took, lookupTimeout)
	}
}

func TestConfig_PublicAddress(t *testing.T) {
	t.Parallel()
	for _, public := range []string{"", "203.0.113.7"} {
		var got struct {
			RTC struct {
				NodeIP            string `json:"node_ip"`
				AdvertiseInternal bool   `json:"advertise_internal_ip"`
				UseExternal       bool   `json:"use_external_ip"`
				Loopback          bool   `json:"enable_loopback_candidate"`
			} `json:"rtc"`
		}
		if err := json.Unmarshal([]byte(config("secret", 1, 2, "http://hook", public)), &got); err != nil {
			t.Fatal(err)
		}
		if rtc := got.RTC; rtc.NodeIP != public || rtc.AdvertiseInternal != (public != "") || rtc.UseExternal || !rtc.Loopback {
			t.Errorf("with the public address %q, rtc = %+v", public, rtc)
		}
	}
}

// offered reports whether LiveKit offered c the voice port at address.
func (q *quark) offered(c *app, address string) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return strings.Contains(string(c.received), " "+address+" "+strconv.Itoa(q.port)+" typ host")
}

// TestServer_PublicAddress checks what a real LiveKit offers, and that a
// changed address is offered once nobody else is in a room.
func TestServer_PublicAddress(t *testing.T) {
	q := newLiveQuark(t)
	table := map[string][]string{}
	q.voice.address, q.voice.lookup = "quark.example.com", names(table)
	plans := q.channel("plans", talks...)

	// The name can't be looked up yet: voice works at home.
	bob, _ := q.enter(plans, "bob")
	bob.talk("bob")
	testkit.Eventually(t, 5*time.Second, func() bool { return q.offered(bob, "127.0.0.1") && q.offered(bob, ownAddress()) })
	if !strings.Contains(q.logged.String(), "QUARK_VOICE_ADDRESS") {
		t.Error("nothing was logged about a name that can't be looked up")
	}

	// A call under way is left alone.
	table["quark.example.com"] = []string{"203.0.113.7"}
	first := q.voice.current()
	carol, _ := q.enter(plans, "carol")
	carol.hears("bob")
	if q.voice.current() != first || q.offered(carol, "203.0.113.7") {
		t.Error("a join restarted LiveKit under bob")
	}

	q.leave(plans, "bob")
	q.leave(plans, "carol")
	receive(t, bob.ended, "bob's connection to end")
	receive(t, carol.ended, "carol's connection to end")
	testkit.Eventually(t, 5*time.Second, func() bool { return first.idle() })

	bob, _ = q.enter(plans, "bob")
	second := q.voice.current()
	if second == first {
		t.Fatal("LiveKit still offers the old address")
	}
	carol, _ = q.enter(plans, "carol")
	bob.talk("bob")
	carol.talk("carol")
	bob.hears("carol")
	carol.hears("bob")
	for name, c := range map[string]*app{"bob": bob, "carol": carol} {
		for _, address := range []string{"203.0.113.7", "127.0.0.1", ownAddress()} {
			if !q.offered(c, address) {
				t.Errorf("%s was not offered %s", name, address)
			}
		}
	}

	// Neither the same address nor a failed lookup restarts it.
	q.leave(plans, "bob")
	q.leave(plans, "carol")
	testkit.Eventually(t, 5*time.Second, func() bool { return second.idle() })
	q.join(plans, "bob")
	delete(table, "quark.example.com")
	q.join(plans, "bob")
	if q.voice.current() != second {
		t.Error("LiveKit was restarted without a new address")
	}
	if n := q.members(plans); n != 1 {
		t.Errorf("%d people in the room, want bob alone", n)
	}
}
