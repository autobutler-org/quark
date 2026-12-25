// Package opds serves an OPDS 1.2 Atom book catalog at /opds, an OPDS 2.0 JSON
// catalog at /opds/v2 (and via Accept: application/opds+json on /opds), and
// setup info at /api/v0/opds/info so reading apps and e-ink devices (such as
// KOReader, PocketBook, Moon+ Reader, Panels, Cantook, and Thorium) can browse,
// search, view covers, and download books over HTTP Basic with per-device
// scoped passwords (#4921, #5483).
package opds

// cspell:ignore opds OPDS opensearch opensearchdescription KOReader PocketBook Cantook Thorium

import (
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/tlsutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// CatalogPrefix is the short root URL mounted outside /api/v0 for e-ink
// keyboards and third-party OPDS reading apps.
const CatalogPrefix = "/opds"

// CatalogV2Prefix is the OPDS 2.0 JSON catalog root mounted under /opds/v2.
const CatalogV2Prefix = "/opds/v2"

// Rate limits and concurrency bounds from docs/design/opds-catalog.md.
const (
	probeRate          = 10
	probeBurst         = 20
	browseRate         = 30
	browseBurst        = 100
	searchRate         = 2
	searchBurst        = 10
	maxSearchQueryLen  = 100
	maxStreamsPerUser  = 4
	defaultPageSize    = 50
	opdsGuardNamespace = "opds"
)

// Deps holds the narrow dependencies required by the OPDS catalog and its
// /api/v0/opds/info router.
type Deps struct {
	Database    *db.DatabaseSqlc
	IOSemaphore *iosemutil.Semaphore
	// LoginGuard tracks failed OPDS Basic auth attempts in an isolated key
	// namespace ("opds") so a misconfigured reading app never locks out main
	// Quark sign-ins. When nil, Register creates an isolated guard backed by
	// Database.
	LoginGuard  *ratelimitutil.LoginGuard
	Storage     *storageutil.StorageService
	VFSRegistry vfs.Registry
	// LANAddresses lists home-network hosts for setup instructions. Nil reads
	// tlsutil.LANAddresses.
	LANAddresses func() []string
	// RemoteURL returns the Quark's private remote-access base URL when
	// connected, or "" when remote access is off.
	RemoteURL func() string
	// ProbeLimiter bounds unauthenticated requests that trigger a 401 Basic
	// challenge. Nil creates a default 10 req/s, burst 20 limiter.
	ProbeLimiter *ratelimitutil.Limiter
	// BrowseLimiter bounds authenticated feed and cover requests per device
	// password. Nil creates a default 30 req/s, burst 100 limiter.
	BrowseLimiter *ratelimitutil.Limiter
	// SearchLimiter bounds /opds/search requests per device password. Nil
	// creates a default 2 req/s, burst 10 limiter.
	SearchLimiter *ratelimitutil.Limiter
}

func (d Deps) withDefaults() Deps {
	if d.IOSemaphore == nil {
		d.IOSemaphore = iosemutil.New()
	}
	if d.LoginGuard == nil {
		d.LoginGuard = ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{
			Database:     d.Database,
			KeyNamespace: opdsGuardNamespace,
		})
	}
	if d.LANAddresses == nil {
		d.LANAddresses = tlsutil.LANAddresses
	}
	if d.ProbeLimiter == nil {
		d.ProbeLimiter = ratelimitutil.NewWithRate(probeRate, probeBurst)
	}
	if d.BrowseLimiter == nil {
		d.BrowseLimiter = ratelimitutil.NewWithRate(browseRate, browseBurst)
	}
	if d.SearchLimiter == nil {
		d.SearchLimiter = ratelimitutil.NewWithRate(searchRate, searchBurst)
	}
	return d
}

// NewRouter serves the authenticated /api/v0/opds/info setup endpoint mounted
// under the Books app grant with Huma OpenAPI 3.1 coverage.
func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps.withDefaults()}
}

// Register mounts the OPDS 1.2 Atom catalog at /opds and /opds/* (with
// optional Accept: application/opds+json content negotiation) and the OPDS 2.0
// JSON catalog at /opds/v2 and /opds/v2/* directly on engine outside /api/v0,
// protected by their shared dedicated middleware stack (private-network guard,
// HTTP Basic device-password auth, isolated lockout, AppBooks grant, and
// per-account accessutil visibility).
func Register(engine *gin.Engine, deps Deps) {
	h := newHandler(deps.withDefaults())
	mw := h.middleware()

	mountFeeds := func(group *gin.RouterGroup, forceV2 bool) {
		group.GET("/", h.serveFeed(forceV2, h.rootFeed))
		group.GET("/continue", h.serveFeed(forceV2, h.continueFeed))
		group.GET("/recent", h.serveFeed(forceV2, h.recentFeed))
		group.GET("/all", h.serveFeed(forceV2, h.allFeed))
		group.GET("/authors", h.serveFeed(forceV2, h.authorsFeed))
		group.GET("/authors/:author", h.serveFeed(forceV2, h.authorBooksFeed))
		group.GET("/series", h.serveFeed(forceV2, h.seriesFeed))
		group.GET("/series/:series", h.serveFeed(forceV2, h.seriesBooksFeed))
		group.GET("/collections", h.serveFeed(forceV2, h.collectionsFeed))
		group.GET("/collections/:id", h.serveFeed(forceV2, h.collectionBooksFeed))
		group.GET("/formats", h.serveFeed(forceV2, h.formatsFeed))
		group.GET("/formats/:format", h.serveFeed(forceV2, h.formatBooksFeed))
		group.GET("/search", h.serveFeed(forceV2, h.searchFeed))
	}

	engine.GET(CatalogPrefix, mw, h.serveFeed(false, h.rootFeed))
	group := engine.Group(CatalogPrefix, mw)
	mountFeeds(group, false)
	group.GET("/opensearch.xml", h.opensearchXML)
	group.GET("/books/:id/cover", h.serveCover(photos.SizeLg))
	group.GET("/books/:id/thumbnail", h.serveCover(photos.SizeMd))
	group.GET("/books/:id/download/:filename", h.downloadBook)
	group.HEAD("/books/:id/download/:filename", h.downloadBook)

	group.GET("/v2", h.serveFeed(true, h.rootFeed))
	v2 := group.Group("/v2")
	mountFeeds(v2, true)
}

type router struct {
	deps Deps
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /opds/info": {
		Summary:     "Get OPDS book catalog setup info",
		Description: "Returns the OPDS 1.2 catalog addresses (home Wi-Fi, LAN IP fallback, and remote access when connected), the caller's username, the required device password scope (books:opds), and plain-language setup steps for reading apps and e-ink devices (#4921). Requires the Books app grant.",
		Tags:        []string{"opds"},
		Response:    SetupInfo{},
		Errors:      []int{401, 403, 500},
	},
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/opds/info", r.getSetupInfo),
	}, routeOps)
}

type handler struct {
	deps    Deps
	catalog *CatalogService
	streams *streamLimiter
}

func newHandler(deps Deps) *handler {
	return &handler{
		deps:    deps,
		catalog: NewCatalogService(deps.Database, deps.VFSRegistry),
		streams: newStreamLimiter(maxStreamsPerUser),
	}
}
