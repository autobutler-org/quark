package opds

// cspell:ignore KOReader PocketBook Kobo

import (
	"strings"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// CatalogAddress is one copyable address a reading app can connect to.
type CatalogAddress struct {
	// Kind is "local" (mDNS .local), "lan" (private IP fallback), or "remote".
	Kind  string `json:"kind"`
	Label string `json:"label"`
	URL   string `json:"url"`
}

// SetupGuide holds plain-language steps for connecting a reading app.
type SetupGuide struct {
	Client string `json:"client"`
	Steps  string `json:"steps"`
}

// SetupInfo is what GET /api/v1/opds/info returns for the Reading apps &
// e-readers setup sheet.
type SetupInfo struct {
	CatalogPath string           `json:"catalogPath"`
	Scope       string           `json:"scope"`
	Username    string           `json:"username"`
	Addresses   []CatalogAddress `json:"addresses"`
	Guides      []SetupGuide     `json:"guides"`
	TLSNote     string           `json:"tlsNote"`
}

func (r *router) getSetupInfo(c *gin.Context) *serverutil.Response {
	username, ok := ctxutil.Get[string](c, "username")
	if !ok || username == "" {
		return serverutil.Unauthorized(apiutil.ErrNotAuthenticated)
	}
	scheme := requestScheme(c)
	var addresses []CatalogAddress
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
		addresses = append(addresses, CatalogAddress{
			Kind:  kind,
			Label: label,
			URL:   scheme + "://" + host + CatalogPrefix,
		})
	}
	if len(addresses) == 0 && c.Request.Host != "" {
		addresses = append(addresses, CatalogAddress{
			Kind:  "local",
			Label: "Home Wi-Fi",
			URL:   scheme + "://" + c.Request.Host + CatalogPrefix,
		})
	}
	if r.deps.RemoteURL != nil {
		if remote := strings.TrimRight(strings.TrimSpace(r.deps.RemoteURL()), "/"); remote != "" {
			addresses = append(addresses, CatalogAddress{
				Kind:  "remote",
				Label: "Remote access",
				URL:   remote + CatalogPrefix,
			})
		}
	}

	return serverutil.Ok().WithData(SetupInfo{
		CatalogPath: CatalogPrefix,
		Scope:       authutil.ScopeBooksOPDS,
		Username:    username,
		Addresses:   addresses,
		Guides: []SetupGuide{
			{
				Client: "KOReader",
				Steps:  "Open the top menu, choose Search, then OPDS catalog, tap +, and enter Quark as the name along with the catalog address, your username, and your reading app password. You can type the password in lowercase without dashes.",
			},
			{
				Client: "Moon+ Reader",
				Steps:  "Open Net Library, tap Add new catalog, enter the catalog address, your username, and your reading app password, and turn on Trust self-signed SSL if you are on home Wi-Fi.",
			},
			{
				Client: "Kobo",
				Steps:  "Kobo's built-in reader does not support OPDS catalogs on its own. Install KOReader on your Kobo, then open the top menu, choose Search, then OPDS catalog, tap +, and enter the catalog address, your username, and your reading app password.",
			},
			{
				Client: "PocketBook, iPhone, and iPad apps",
				Steps:  "Open your reading app, add an OPDS catalog or network library, and enter the catalog address, your username, and your reading app password. You can type the password in lowercase without dashes.",
			},
		},
		TLSNote: "KOReader and Moon+ Reader work with Quark's home certificate right away. Reading apps on iPhone or iPad and some stock PocketBook readers need a trusted certificate (such as Remote access or a custom certificate).",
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
