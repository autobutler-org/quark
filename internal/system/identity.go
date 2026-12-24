// cspell:ignore identityutil

package system

import (
	"context"
	"encoding/base64"
	"errors"
	"fmt"
	"net/url"
	"strconv"

	"github.com/autobutler-org/quark/pkg/util/identityutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// IdentityDeps holds the dependencies of the server identity routes (#3217).
type IdentityDeps struct {
	// Identity is the Quark's server identity key. Nil when it could not be
	// loaded; the routes then answer 503.
	Identity       *identityutil.Identity
	HostnameSystem HostnameSystem
}

// NewIdentityRouter returns GET /identity, which proves to a client that it
// reached this Quark, and GET /identity/connect, what Settings shows so a
// device can connect to it without typing an address (#3217).
func NewIdentityRouter(deps IdentityDeps) serverutil.Router {
	return &identityRouter{deps: deps}
}

type identityRouter struct {
	deps IdentityDeps
}

func (r *identityRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/identity", r.getIdentity, serverutil.WithAuthExempt(), serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("GET", "/identity/connect", r.getConnect),
	}, identityRouteOps)
}

var identityRouteOps = map[string]serverutil.OperationSpec{
	"GET /identity": {
		Summary:     "Prove this is the Quark a client paired with",
		Description: "Signs the caller's challenge with this Quark's server identity key, so a client that pinned the key can tell the real Quark from an impersonator at the same or a lookalike address (#3217). challenge is 16 to 64 random bytes as base64url without padding, fresh for every check. The answer holds the Quark's name, its Ed25519 publicKey as standard base64, its fingerprint (the first 80 bits of the key's SHA-256 as base32 in four groups of four separated by hyphens), and signature, the standard base64 Ed25519 signature over the bytes of \"quark-server-identity-v1\\n\" followed by the challenge. A client trusts publicKey only when it is the key it pinned or, while pairing, when its fingerprint is the one the pairing link named, and then verifies the signature with it. Needs no session and shares the per-IP sign-in rate limit. 503 when the Quark could not load its key.",
		Tags:        []string{"identity"},
		Params: []serverutil.ParamSpec{
			{Name: "challenge", In: "query", Required: true, Description: "16 to 64 random bytes as base64url without padding"},
		},
		Response: IdentityResponse{},
		Errors:   []int{400, 429, 503},
	},
	"GET /identity/connect": {
		Summary:     "Get how a device connects to this Quark",
		Description: "What Settings shows under Connect a device (#3217): the Quark's fingerprint, homeAddress (its name on the local network, such as https://quark.local), and pairingLink, homeAddress followed by /connect?id= and the fingerprint, which Settings also shows as a QR code. The link holds only what a client needs to check it reached the real Quark: no session, key or code that signs anyone in. Open to any signed-in user. 503 when the Quark could not load its key.",
		Tags:        []string{"identity"},
		Response:    ConnectResponse{},
		Errors:      []int{401, 503},
	},
}

// IdentityResponse is a signed answer to a client's challenge.
type IdentityResponse struct {
	// Name is what the Quark is called on the local network.
	Name string `json:"name"`
	// PublicKey is the Ed25519 public key, standard base64.
	PublicKey string `json:"publicKey"`
	// Fingerprint is the short code people compare.
	Fingerprint string `json:"fingerprint"`
	// Signature is the Ed25519 signature over the context and the challenge,
	// standard base64.
	Signature string `json:"signature"`
}

// ConnectResponse is what a device needs to reach this Quark and check it is
// the real one. It holds nothing secret.
type ConnectResponse struct {
	// Fingerprint is the short code people compare.
	Fingerprint string `json:"fingerprint"`
	// HomeAddress is the Quark's address on the local network. Its remote
	// access address is left out on purpose: the app learns it on its own and
	// never shows it (#1880).
	HomeAddress string `json:"homeAddress"`
	// PairingLink is HomeAddress with the fingerprint, for the QR code.
	PairingLink string `json:"pairingLink"`
}

// errNoIdentity is the 503 while the identity key could not be loaded; the
// reason is in the log from startup.
var errNoIdentity = errors.New("this Quark's identity is not available, the Quark's log has the details")

func (r *identityRouter) getIdentity(c *gin.Context) *serverutil.Response {
	if r.deps.Identity == nil {
		return serverutil.ServiceUnavailable(errNoIdentity)
	}
	challenge, err := base64.RawURLEncoding.DecodeString(c.Query("challenge"))
	if err != nil {
		return serverutil.BadRequest(fmt.Errorf("challenge must be base64url without padding: %w", err))
	}
	signature, err := r.deps.Identity.Sign(challenge)
	if err != nil {
		return serverutil.BadRequest(err)
	}
	return serverutil.Ok().WithData(IdentityResponse{
		Name:        QuarkName(c.Request.Context(), r.deps.HostnameSystem),
		PublicKey:   base64.StdEncoding.EncodeToString(r.deps.Identity.PublicKey()),
		Fingerprint: r.deps.Identity.Fingerprint(),
		Signature:   base64.StdEncoding.EncodeToString(signature),
	})
}

func (r *identityRouter) getConnect(c *gin.Context) *serverutil.Response {
	if r.deps.Identity == nil {
		return serverutil.ServiceUnavailable(errNoIdentity)
	}
	home := HomeAddress(QuarkName(c.Request.Context(), r.deps.HostnameSystem), serverutil.ServingPort(), serverutil.ServingTLS())
	fingerprint := r.deps.Identity.Fingerprint()
	return serverutil.Ok().WithData(ConnectResponse{
		Fingerprint: fingerprint,
		HomeAddress: home,
		PairingLink: PairingLink(home, fingerprint),
	})
}

// QuarkName is the name the Quark answers to on the local network: the one
// Avahi advertises, else the system hostname, else "quark".
func QuarkName(ctx context.Context, system HostnameSystem) string {
	if name := advertisedHostname(ctx, system); name != "" {
		return name
	}
	if system.Hostname != nil {
		if name, err := system.Hostname(); err == nil && name != "" {
			return name
		}
	}
	return "quark"
}

// HomeAddress is the Quark's address on the local network: its mDNS name
// under .local, on the port it serves, which is left out when it is the
// scheme's default.
func HomeAddress(name string, port int, tls bool) string {
	scheme, defaultPort := "http", 80
	if tls {
		scheme, defaultPort = "https", 443
	}
	host := name + ".local"
	if port != defaultPort {
		host += ":" + strconv.Itoa(port)
	}
	return (&url.URL{Scheme: scheme, Host: host}).String()
}

// PairingLink is the link, and the QR code, that opens the Quark at address
// and names the identity a client should find there.
func PairingLink(address, fingerprint string) string {
	return address + "/connect?" + url.Values{"id": {fingerprint}}.Encode()
}
