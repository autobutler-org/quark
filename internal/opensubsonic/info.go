package opensubsonic

// cspell:ignore Symfonium Amperfy DSub

import (
	"strings"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// ServerAddress is one copyable address a third-party music app can connect to.
type ServerAddress struct {
	// Kind is "local" (mDNS .local), "lan" (private IP fallback), or "remote".
	Kind  string `json:"kind"`
	Label string `json:"label"`
	URL   string `json:"url"`
}

// SetupGuide holds plain-language steps for connecting a third-party music app.
type SetupGuide struct {
	Client string `json:"client"`
	Steps  string `json:"steps"`
}

// SetupInfo is what GET /api/v1/opensubsonic/info returns for connecting
// OpenSubsonic music players such as Symfonium and Amperfy.
type SetupInfo struct {
	RestPath  string          `json:"restPath"`
	Scope     string          `json:"scope"`
	Username  string          `json:"username"`
	Addresses []ServerAddress `json:"addresses"`
	Guides    []SetupGuide    `json:"guides"`
	TLSNote   string          `json:"tlsNote"`
}

func (r *router) getSetupInfo(c *gin.Context) *serverutil.Response {
	username, ok := ctxutil.Get[string](c, "username")
	if !ok || username == "" {
		return serverutil.Unauthorized(apiutil.ErrNotAuthenticated)
	}
	scheme := requestScheme(c)
	var addresses []ServerAddress
	for _, host := range r.deps.LANAddresses() {
		host = strings.TrimSpace(host)
		if host == "" {
			continue
		}
		kind := "lan"
		label := "Home Wi-Fi (IP address)"
		if strings.HasSuffix(strings.ToLower(host), ".local") {
			kind = "local"
			label = "Home Wi-Fi"
		}
		addresses = append(addresses, ServerAddress{
			Kind:  kind,
			Label: label,
			URL:   scheme + "://" + host,
		})
	}
	if len(addresses) == 0 && c.Request.Host != "" {
		addresses = append(addresses, ServerAddress{
			Kind:  "local",
			Label: "Home Wi-Fi",
			URL:   scheme + "://" + c.Request.Host,
		})
	}
	if r.deps.RemoteURL != nil {
		if remote := strings.TrimRight(strings.TrimSpace(r.deps.RemoteURL()), "/"); remote != "" {
			addresses = append(addresses, ServerAddress{
				Kind:  "remote",
				Label: "Remote access",
				URL:   remote,
			})
		}
	}

	return serverutil.Ok().WithData(SetupInfo{
		RestPath:  RestPrefix,
		Scope:     authutil.ScopeMusicSubsonic,
		Username:  username,
		Addresses: addresses,
		Guides: []SetupGuide{
			{
				Client: "Symfonium (Android)",
				Steps:  "Open Manage media providers, tap Add media provider, choose Subsonic, and enter your Quark server address (without /rest), your username, and your music app password. You can paste it with or without dashes.",
			},
			{
				Client: "Amperfy (iPhone / iPad / Mac)",
				Steps:  "Choose Subsonic on the login screen, enter your Quark server address (without /rest), your username, and your music app password, and tap Login.",
			},
		},
		TLSNote: "Android apps like Symfonium and DSub can trust Quark's home certificate directly in their server settings. Music apps on iPhone or iPad (such as Amperfy or play:Sub) require a trusted certificate (such as Remote access or a custom certificate).",
	})
}

func requestScheme(c *gin.Context) string {
	if c == nil || c.Request == nil {
		return "https"
	}
	if c.Request.TLS != nil {
		return "https"
	}
	if strings.EqualFold(c.Request.Header.Get("X-Forwarded-Proto"), "https") && serverutil.IsTrustedProxy(c.RemoteIP()) {
		return "https"
	}
	return "http"
}
