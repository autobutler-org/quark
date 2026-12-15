// cspell:ignore identityutil EFGH IJKL MNOP

package system_test

import (
	"crypto/ed25519"
	"encoding/base64"
	"net/http"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/identityutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/gin-gonic/gin"
)

// identityDeps is a Quark called "den" with a fresh identity.
func identityDeps(t *testing.T) system.IdentityDeps {
	t.Helper()
	identity, err := identityutil.LoadOrCreate(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	return system.IdentityDeps{
		Identity: identity,
		HostnameSystem: system.HostnameSystem{
			Hostname: func() (string, error) { return "den", nil },
		},
	}
}

// identityEngine mounts the routes behind the real middleware, so the
// session-free route and the per-IP sign-in limit are what production has.
func identityEngine(t *testing.T, deps system.IdentityDeps, limiter *ratelimitutil.Limiter) *gin.Engine {
	t.Helper()
	return testkit.NewAuthEngine(t, middleware.Config{AuthRateLimiter: limiter}, system.NewIdentityRouter(deps))
}

func challengeOf(b byte) ([]byte, string) {
	challenge := []byte(strings.Repeat(string(rune(b)), identityutil.MinChallengeBytes))
	return challenge, base64.RawURLEncoding.EncodeToString(challenge)
}

// A client with no session gets a signature over its own challenge that
// verifies with the Quark's key, and a key whose fingerprint is the one
// Settings shows.
func TestGetIdentity_SignsTheChallenge(t *testing.T) {
	deps := identityDeps(t)
	engine := identityEngine(t, deps, nil)
	challenge, encoded := challengeOf('a')

	w := testkit.DoGet(engine, "/api/v0/identity?challenge="+encoded)
	if w.Code != http.StatusOK {
		t.Fatalf("GET /identity = %d %s", w.Code, w.Body)
	}
	got := testkit.DecodeJSON[system.IdentityResponse](t, w)
	public, err := base64.StdEncoding.DecodeString(got.PublicKey)
	if err != nil {
		t.Fatal(err)
	}
	signature, err := base64.StdEncoding.DecodeString(got.Signature)
	if err != nil {
		t.Fatal(err)
	}
	if !identityutil.Verify(ed25519.PublicKey(public), challenge, signature) {
		t.Error("the signature does not verify over the challenge")
	}
	if got.Fingerprint != deps.Identity.Fingerprint() || got.Fingerprint != identityutil.FingerprintOf(public) {
		t.Errorf("fingerprint = %q, want the key's %q", got.Fingerprint, deps.Identity.Fingerprint())
	}
	if got.Name != "den" {
		t.Errorf("name = %q, want den", got.Name)
	}
}

func TestGetIdentity_RefusesABadChallenge(t *testing.T) {
	engine := identityEngine(t, identityDeps(t), nil)
	for name, query := range map[string]string{
		"missing":       "",
		"not base64url": "?challenge=%21%21%21",
		"too short":     "?challenge=" + base64.RawURLEncoding.EncodeToString([]byte("short")),
		"too long":      "?challenge=" + base64.RawURLEncoding.EncodeToString(make([]byte, identityutil.MaxChallengeBytes+1)),
	} {
		if w := testkit.DoGet(engine, "/api/v0/identity"+query); w.Code != http.StatusBadRequest {
			t.Errorf("%s challenge: GET /identity = %d, want 400", name, w.Code)
		}
	}
}

// The route signs for anyone, so it shares the per-IP sign-in limit.
func TestGetIdentity_RateLimited(t *testing.T) {
	engine := identityEngine(t, identityDeps(t), ratelimitutil.NewWithRate(0, 2))
	_, encoded := challengeOf('b')
	codes := make([]int, 3)
	for i := range codes {
		codes[i] = testkit.DoGet(engine, "/api/v0/identity?challenge="+encoded).Code
	}
	if codes[0] != http.StatusOK || codes[1] != http.StatusOK || codes[2] != http.StatusTooManyRequests {
		t.Errorf("codes = %v, want 200, 200, 429", codes)
	}
}

func TestIdentityRoutes_WithoutAKey(t *testing.T) {
	engine := testkit.NewTestEngine(
		testkit.WithUser(1, "alice"),
		testkit.WithRouter(system.NewIdentityRouter(system.IdentityDeps{})),
	)
	_, encoded := challengeOf('c')
	for _, path := range []string{"/api/v0/identity?challenge=" + encoded, "/api/v0/identity/connect"} {
		if w := testkit.DoGet(engine, path); w.Code != http.StatusServiceUnavailable {
			t.Errorf("GET %s with no key = %d, want 503", path, w.Code)
		}
	}
}

// Settings gets the Quark's addresses, its fingerprint and a pairing link that
// holds nothing but the home address and the fingerprint.
func TestGetConnect(t *testing.T) {
	deps := identityDeps(t)
	engine := testkit.NewTestEngine(testkit.WithUser(1, "alice"), testkit.WithRouter(system.NewIdentityRouter(deps)))

	w := testkit.DoGet(engine, "/api/v0/identity/connect")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /identity/connect = %d %s", w.Code, w.Body)
	}
	got := testkit.DecodeJSON[system.ConnectResponse](t, w)
	home := system.HomeAddress("den", 8080, false)
	want := system.ConnectResponse{
		Fingerprint: deps.Identity.Fingerprint(),
		HomeAddress: home,
		PairingLink: home + "/connect?id=" + deps.Identity.Fingerprint(),
	}
	if got != want {
		t.Errorf("GET /identity/connect = %+v, want %+v", got, want)
	}
}

func TestHomeAddress(t *testing.T) {
	for _, tc := range []struct {
		port int
		tls  bool
		want string
	}{
		{443, true, "https://den.local"},
		{8443, true, "https://den.local:8443"},
		{80, false, "http://den.local"},
		{8080, false, "http://den.local:8080"},
	} {
		if got := system.HomeAddress("den", tc.port, tc.tls); got != tc.want {
			t.Errorf("HomeAddress(den, %d, %v) = %q, want %q", tc.port, tc.tls, got, tc.want)
		}
	}
	if got := system.PairingLink("https://den.local", "ABCD-EFGH-IJKL-MNOP"); got != "https://den.local/connect?id=ABCD-EFGH-IJKL-MNOP" {
		t.Errorf("PairingLink = %q", got)
	}
}
