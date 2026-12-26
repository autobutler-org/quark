package kosync

import (
	"strings"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// SyncAddress is one copyable address KOReader's Custom sync server setting
// can connect to.
type SyncAddress struct {
	// Kind is "local" (mDNS .local), "lan" (private IP fallback), or "remote".
	Kind  string `json:"kind"`
	Label string `json:"label"`
	URL   string `json:"url"`
}

// SetupGuide holds plain-language steps for connecting KOReader Progress sync.
type SetupGuide struct {
	Client string `json:"client"`
	Steps  string `json:"steps"`
}

// SetupInfo is what GET /api/v1/kosync/info returns for the Reading apps &
// e-readers setup sheet.
type SetupInfo struct {
	SyncPath      string        `json:"syncPath"`
	Scope         string        `json:"scope"`
	CombinedScope string        `json:"combinedScope"`
	Username      string        `json:"username"`
	Addresses     []SyncAddress `json:"addresses"`
	Guides        []SetupGuide  `json:"guides"`
	AccuracyNote  string        `json:"accuracyNote"`
	TLSNote       string        `json:"tlsNote"`
}

func (r *router) getSetupInfo(c *gin.Context) *serverutil.Response {
	username, ok := ctxutil.Get[string](c, "username")
	if !ok || username == "" {
		return serverutil.Unauthorized(apiutil.ErrNotAuthenticated)
	}
	scheme := requestScheme(c)
	var addresses []SyncAddress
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
		addresses = append(addresses, SyncAddress{
			Kind:  kind,
			Label: label,
			URL:   scheme + "://" + host + SyncPrefix,
		})
	}
	if len(addresses) == 0 && c.Request.Host != "" {
		addresses = append(addresses, SyncAddress{
			Kind:  "local",
			Label: "Home Wi-Fi",
			URL:   scheme + "://" + c.Request.Host + SyncPrefix,
		})
	}
	if r.deps.RemoteURL != nil {
		if remote := strings.TrimRight(strings.TrimSpace(r.deps.RemoteURL()), "/"); remote != "" {
			addresses = append(addresses, SyncAddress{
				Kind:  "remote",
				Label: "Remote access",
				URL:   remote + SyncPrefix,
			})
		}
	}

	return serverutil.Ok().WithData(SetupInfo{
		SyncPath:      SyncPrefix,
		Scope:         authutil.ScopeBooksKOReader,
		CombinedScope: authutil.ScopeBooksOPDSAndKOReader,
		Username:      username,
		Addresses:     addresses,
		Guides: []SetupGuide{
			{
				Client: "KOReader (Kindle, Kobo, PocketBook, Boox, Android)",
				Steps:  "Open any book in KOReader, tap the top menu, choose Tools (wrench icon), then Progress sync. Set Custom sync server to your Quark sync address, tap Register / login, enter your Quark username and reading app password (lowercase without dashes or uppercase with dashes both work), and tap Login (do not tap Register). Turn on Auto sync and keep Document matching method on Binary when you download books from Quark's OPDS catalog.",
			},
		},
		AccuracyNote: "PDFs and comics sync to the exact page, and two KOReader devices sync to the exact spot. EPUB and other reflowable books land within a page or two between KOReader and Quark; highlights, bookmarks, and notes stay in Quark.",
		TLSNote:      "Works on home Wi-Fi and Quark Remote Access only (never over the public internet). KOReader works with Quark's home certificate out of the box.",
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
