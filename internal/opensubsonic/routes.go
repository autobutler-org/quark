// Package opensubsonic serves an OpenSubsonic v1.16.1-compatible music API at
// /rest/* (supporting both /rest/<method> and /rest/<method>.view) and setup
// info at /api/v0/opensubsonic/info so third-party music players (such as
// Symfonium, Amperfy, DSub, and play:Sub) can browse, search, stream audio
// directly without transcoding, view cached covers, scrobble, and read
// playlists using scoped per-device passwords (#3003).
package opensubsonic

// cspell:ignore opensubsonic OpenSubsonic subsonic Subsonic Symfonium Amperfy DSub formPost apiKeyAuthentication openSubsonic serverVersion

import (
	"net/http"
	"strings"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/tlsutil"
	"github.com/autobutler-org/quark/pkg/util/versionutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// RestPrefix is the standard OpenSubsonic mount path outside /api/v0.
const RestPrefix = "/rest"

// Rate limits, body caps, and concurrency bounds from docs/design/opensubsonic.md.
const (
	probeRate              = 10
	probeBurst             = 20
	browseRate             = 30
	browseBurst            = 100
	searchRate             = 2
	searchBurst            = 10
	maxFormBodyBytes       = 1 << 20 // 1 MiB
	maxSearchQueryRunes    = 100
	maxStreamsPerUser      = 4
	subsonicGuardNamespace = "subsonic"
)

// Deps holds the narrow dependencies required by the OpenSubsonic /rest/*
// handlers and the /api/v0/opensubsonic/info setup router.
type Deps struct {
	Database    *db.DatabaseSqlc
	IOSemaphore *iosemutil.Semaphore
	// LoginGuard tracks failed OpenSubsonic auth attempts in an isolated key
	// namespace ("subsonic") so a stale phone player never locks out main
	// Quark sign-ins. When nil, Register creates an isolated guard backed by
	// Database.
	LoginGuard *ratelimitutil.LoginGuard
	// NowPlaying receives scrobble?submission=false reports so third-party
	// playback appears on the household photo frame. Optional.
	NowPlaying *music.NowPlayingStore
	// EventBus receives file and music_library_changed notifications when
	// playlists, favorites, ratings, or scrobbles mutate state so the Quark
	// app does not display stale data. Optional.
	EventBus    *eventbus.Bus
	Settings    *settingsutil.Store
	Storage     *storageutil.StorageService
	VFSRegistry vfs.Registry
	// ServerVersion is reported in OpenSubsonic envelopes. Defaults to
	// versionutil.GetVersion().Semver.
	ServerVersion string
	// LANAddresses lists home-network hosts for setup instructions. Nil reads
	// tlsutil.LANAddresses.
	LANAddresses func() []string
	// RemoteURL returns the Quark's private remote-access base URL when
	// connected, or "" when remote access is off.
	RemoteURL func() string
	// ProbeLimiter bounds unauthenticated getOpenSubsonicExtensions calls.
	ProbeLimiter *ratelimitutil.Limiter
	// BrowseLimiter bounds authenticated browse, cover, and scrobble calls per
	// device password.
	BrowseLimiter *ratelimitutil.Limiter
	// SearchLimiter bounds search3 calls per device password.
	SearchLimiter *ratelimitutil.Limiter
}

func (d Deps) withDefaults() Deps {
	if d.IOSemaphore == nil {
		d.IOSemaphore = iosemutil.New()
	}
	if d.LoginGuard == nil {
		d.LoginGuard = ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{
			Database:     d.Database,
			KeyNamespace: subsonicGuardNamespace,
		})
	}
	if d.Settings == nil && d.Database != nil {
		d.Settings = settingsutil.NewStore(d.Database.Queries)
	}
	if d.ServerVersion == "" {
		if v := versionutil.GetVersion(); v != nil && v.Semver != "" {
			d.ServerVersion = v.Semver
		} else {
			d.ServerVersion = "dev"
		}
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

// NewRouter serves the authenticated /api/v0/opensubsonic/info setup endpoint
// with Huma OpenAPI 3.1 coverage.
func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps.withDefaults()}
}

// Register mounts the OpenSubsonic REST API at /rest/:method (supporting both
// /rest/<method> and /rest/<method>.view via GET, POST formPost, and HEAD)
// directly on engine outside /api/v0, protected by its own dedicated middleware
// stack (private-network guard, token+salt / apiKey device-password auth,
// isolated lockout, per-credential rate limits, and accessutil visibility).
func Register(engine *gin.Engine, deps Deps) {
	h := newHandler(deps.withDefaults())
	group := engine.Group(RestPrefix, h.middleware())
	group.GET("/:method", h.dispatch)
	group.POST("/:method", h.dispatch)
	group.HEAD("/:method", h.dispatch)
}

type router struct {
	deps Deps
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /opensubsonic/info": {
		Summary:     "Get OpenSubsonic music player setup info",
		Description: "Returns the Quark server addresses (home Wi-Fi, LAN IP fallback, and remote access when connected), the caller's username, the required device password scope (music:subsonic), and plain-language setup steps for third-party OpenSubsonic music players such as Symfonium and Amperfy (#3003).",
		Tags:        []string{"opensubsonic"},
		Response:    SetupInfo{},
		Errors:      []int{401, 500},
	},
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/opensubsonic/info", r.getSetupInfo),
	}, routeOps)
}

type handler struct {
	deps    Deps
	streams *streamLimiter
}

func newHandler(deps Deps) *handler {
	return &handler{
		deps:    deps,
		streams: newStreamLimiter(maxStreamsPerUser),
	}
}

func canonicalMethod(raw string) string {
	return strings.TrimSuffix(raw, ".view")
}

func (h *handler) dispatch(c *gin.Context) {
	method := canonicalMethod(c.Param("method"))
	if c.Request.Method == http.MethodHead && method != "stream" && method != "download" && method != "getCoverArt" {
		c.AbortWithStatus(http.StatusMethodNotAllowed)
		return
	}
	switch method {
	case "ping":
		h.handlePing(c)
	case "getLicense":
		h.handleGetLicense(c)
	case "getOpenSubsonicExtensions":
		h.handleGetOpenSubsonicExtensions(c)
	case "tokenInfo":
		h.handleTokenInfo(c)
	case "getMusicFolders":
		h.handleGetMusicFolders(c)
	case "getIndexes":
		h.handleGetIndexes(c)
	case "getMusicDirectory":
		h.handleGetMusicDirectory(c)
	case "getGenres":
		h.handleGetGenres(c)
	case "getArtists":
		h.handleGetArtists(c)
	case "getArtist":
		h.handleGetArtist(c)
	case "getAlbumList2":
		h.handleGetAlbumList2(c)
	case "getAlbum":
		h.handleGetAlbum(c)
	case "getSong":
		h.handleGetSong(c)
	case "search3":
		h.handleSearch3(c)
	case "stream":
		h.handleStream(c, false)
	case "download":
		h.handleStream(c, true)
	case "getCoverArt":
		h.handleGetCoverArt(c)
	case "scrobble":
		h.handleScrobble(c)
	case "getPlaylists":
		h.handleGetPlaylists(c)
	case "getPlaylist":
		h.handleGetPlaylist(c)
	case "createPlaylist":
		h.handleCreatePlaylist(c)
	case "updatePlaylist":
		h.handleUpdatePlaylist(c)
	case "deletePlaylist":
		h.handleDeletePlaylist(c)
	case "star":
		h.handleStar(c, true)
	case "unstar":
		h.handleStar(c, false)
	case "getStarred2":
		h.handleGetStarred2(c)
	case "setRating":
		h.handleSetRating(c)
	default:
		h.writeError(c, errCodeNotFound, "Unsupported endpoint")
	}
}
