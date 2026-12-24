// Package kosync implements KOReader's Progress sync HTTP protocol (kosync) at
// /kosync/* and setup info at /api/v0/kosync/info so e-readers running
// KOReader can keep reading position in step with Quark's reading_state using
// scoped per-device passwords (#4922).
package kosync

// cspell:ignore kosync KOReader opds OPDS xpointer XPointer

import (
	"net/http"
	"strings"
	"sync/atomic"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/tlsutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// SyncPrefix is the short root URL mounted outside /api/v0 that KOReader's
// Custom sync server setting points at.
const SyncPrefix = "/kosync"

// Rate limits, field bounds, and sync constants from docs/design/koreader-sync.md.
const (
	unauthRate              = 10
	unauthBurst             = 20
	authRate                = 5
	authBurst               = 20
	kosyncGuardNamespace    = "kosync"
	maxBodyBytes            = 16 << 10 // 16 KiB
	maxDocumentLen          = 128
	maxProgressBytes        = 1024
	maxDeviceBytes          = 128
	maxDeviceIDBytes        = 128
	maxUnmatchedPerUser     = 500
	closeEchoTolerance      = 0.005
	quarkDeviceID           = "quark"
	fallbackQuarkDeviceName = "Quark"
)

// Deps holds the narrow dependencies required by the /kosync/* handlers and
// the /api/v0/kosync/info setup router.
type Deps struct {
	Database *db.DatabaseSqlc
	// LoginGuard tracks failed kosync auth attempts in an isolated key
	// namespace ("kosync") so a revoked or mistyped e-reader password never
	// locks out main Quark sign-ins. When nil, Register creates an isolated
	// guard backed by Database.
	LoginGuard  *ratelimitutil.LoginGuard
	Storage     *storageutil.StorageService
	VFSRegistry vfs.Registry
	// LANAddresses lists home-network hosts for setup instructions. Nil reads
	// tlsutil.LANAddresses.
	LANAddresses func() []string
	// RemoteURL returns the Quark's private remote-access base URL when
	// connected, or "" when remote access is off.
	RemoteURL func() string
	// UnauthLimiter bounds unauthenticated endpoints (healthcheck, register
	// refusal, missing-header probes) per client IP. Nil creates a default
	// 10 req/s, burst 20 limiter.
	UnauthLimiter *ratelimitutil.Limiter
	// AuthLimiter bounds authenticated sync requests per device password. Nil
	// creates a default 5 req/s, burst 20 limiter.
	AuthLimiter *ratelimitutil.Limiter
	// Now overrides the clock for tests; nil uses time.Now().UTC().
	Now func() time.Time
}

func (d Deps) withDefaults() Deps {
	if d.LoginGuard == nil {
		d.LoginGuard = ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{
			Database:     d.Database,
			KeyNamespace: kosyncGuardNamespace,
		})
	}
	if d.LANAddresses == nil {
		d.LANAddresses = tlsutil.LANAddresses
	}
	if d.UnauthLimiter == nil {
		d.UnauthLimiter = ratelimitutil.NewWithRate(unauthRate, unauthBurst)
	}
	if d.AuthLimiter == nil {
		d.AuthLimiter = ratelimitutil.NewWithRate(authRate, authBurst)
	}
	return d
}

// NewRouter serves the authenticated /api/v0/kosync/info setup endpoint
// mounted under the Books app grant with Huma OpenAPI 3.1 coverage.
func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps.withDefaults()}
}

// Register mounts KOReader's kosync HTTP protocol at /kosync/* directly on
// engine outside /api/v0 ahead of setupStaticRoutes, protected by its own
// dedicated middleware (private-network guard, x-auth-user / x-auth-key
// device-password verification, isolated lockout, AppBooks grant, and
// per-account accessutil visibility).
func Register(engine *gin.Engine, deps Deps) {
	h := &handler{deps: deps.withDefaults()}
	engine.Any(SyncPrefix, h.dispatch)
	engine.Any(SyncPrefix+"/*path", h.dispatch)
}

type router struct {
	deps Deps
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /kosync/info": {
		Summary:     "Get KOReader Progress sync setup info",
		Description: "Returns the KOReader Progress sync server addresses (home Wi-Fi, LAN IP fallback, and remote access when connected), the caller's username, the supported device password scopes (books:koreader or books:opds,books:koreader), and plain-language setup steps (#4922). Requires the Books app grant.",
		Tags:        []string{"kosync"},
		Response:    SetupInfo{},
		Errors:      []int{401, 403, 500},
	},
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/kosync/info", r.getSetupInfo),
	}, routeOps)
}

type handler struct {
	deps      Deps
	setupDone atomic.Bool
}

func (h *handler) now() time.Time {
	if h.deps.Now != nil {
		return h.deps.Now().UTC().Truncate(time.Second)
	}
	return time.Now().UTC().Truncate(time.Second)
}

func writeJSONError(c *gin.Context, status int, msg string) {
	c.AbortWithStatusJSON(status, gin.H{"message": msg})
}

func (h *handler) dispatch(c *gin.Context) {
	// 1. Private-network-only guard applies to every /kosync/* route,
	// including healthcheck, before touching auth or the database.
	clientIP := extractClientIP(c)
	if !isPrivateClientIP(clientIP) {
		writeJSONError(c, http.StatusForbidden, "Forbidden")
		return
	}

	// Accept both /kosync/... and /kosync//... because KOReader's Spore client
	// joins base_url with endpoint paths verbatim when a trailing slash is
	// configured.
	rel := strings.TrimLeft(c.Param("path"), "/")

	switch {
	case rel == "healthcheck":
		if c.Request.Method != http.MethodGet {
			writeJSONError(c, http.StatusMethodNotAllowed, "Method not allowed")
			return
		}
		if !h.deps.UnauthLimiter.Allow(clientIP) {
			c.Header("Retry-After", "1")
			writeJSONError(c, http.StatusTooManyRequests, "Too many requests")
			return
		}
		c.JSON(http.StatusOK, gin.H{"state": "OK"})

	case rel == "users/create":
		if c.Request.Method != http.MethodPost {
			writeJSONError(c, http.StatusMethodNotAllowed, "Method not allowed")
			return
		}
		if !h.deps.UnauthLimiter.Allow(clientIP) {
			c.Header("Retry-After", "1")
			writeJSONError(c, http.StatusTooManyRequests, "Too many requests")
			return
		}
		// Match upstream error 2005 status (402) so KOReader shows this plain
		// message when someone taps Register instead of Login.
		writeJSONError(c, http.StatusPaymentRequired, "User registration is disabled. Create a reading app password in Quark Settings.")

	case rel == "users/me":
		if c.Request.Method != http.MethodDelete {
			writeJSONError(c, http.StatusMethodNotAllowed, "Method not allowed")
			return
		}
		if !h.deps.UnauthLimiter.Allow(clientIP) {
			c.Header("Retry-After", "1")
			writeJSONError(c, http.StatusTooManyRequests, "Too many requests")
			return
		}
		writeJSONError(c, http.StatusForbidden, "Manage reading app passwords in Quark Settings.")

	case rel == "users/password":
		if c.Request.Method != http.MethodPut {
			writeJSONError(c, http.StatusMethodNotAllowed, "Method not allowed")
			return
		}
		if !h.deps.UnauthLimiter.Allow(clientIP) {
			c.Header("Retry-After", "1")
			writeJSONError(c, http.StatusTooManyRequests, "Too many requests")
			return
		}
		writeJSONError(c, http.StatusForbidden, "Manage reading app passwords in Quark Settings.")

	case rel == "users/auth":
		if c.Request.Method != http.MethodGet {
			writeJSONError(c, http.StatusMethodNotAllowed, "Method not allowed")
			return
		}
		if _, ok := h.authenticate(c, clientIP); !ok {
			return
		}
		c.JSON(http.StatusOK, gin.H{"authorized": "OK"})

	case rel == "syncs/progress":
		if c.Request.Method != http.MethodPut {
			writeJSONError(c, http.StatusMethodNotAllowed, "Method not allowed")
			return
		}
		caller, ok := h.authenticate(c, clientIP)
		if !ok {
			return
		}
		h.handlePutProgress(c, caller)

	case strings.HasPrefix(rel, "syncs/progress/"):
		doc := strings.TrimPrefix(rel, "syncs/progress/")
		if strings.Contains(doc, "/") {
			writeJSONError(c, http.StatusNotFound, "Not found")
			return
		}
		if c.Request.Method != http.MethodGet {
			writeJSONError(c, http.StatusMethodNotAllowed, "Method not allowed")
			return
		}
		caller, ok := h.authenticate(c, clientIP)
		if !ok {
			return
		}
		h.handleGetProgress(c, caller, doc)

	default:
		writeJSONError(c, http.StatusNotFound, "Not found")
	}
}
