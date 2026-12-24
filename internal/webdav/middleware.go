package webdav

import (
	"database/sql"
	"errors"
	"log/slog"
	"net"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/gin-gonic/gin"
)

const (
	davRealm             = `Basic realm="Quark", charset="UTF-8"`
	maxXMLBodyBytes      = 1 << 20 // 1 MiB cap on PROPFIND/PROPPATCH/LOCK XML bodies
	propfindFiniteErrXML = `<?xml version="1.0" encoding="utf-8"?><D:error xmlns:D="DAV:"><D:propfind-finite-depth/></D:error>`
)

type requestAuth struct {
	userID     int64
	username   string
	scope      string
	principal  accessutil.Principal
	access     accessutil.Access
	visibility visibilityutil.View
}

const davAuthContextKey = "webdav.auth"

// isMutatingMethod reports whether an HTTP/WebDAV method can change files,
// properties, or lock state.
func isMutatingMethod(method string) bool {
	switch method {
	case http.MethodPut, http.MethodDelete, http.MethodPost,
		"MKCOL", "MOVE", "COPY", "PROPPATCH", "LOCK", "UNLOCK":
		return true
	}
	return false
}

// isXMLBodyMethod reports whether a WebDAV method parses an XML request body.
func isXMLBodyMethod(method string) bool {
	switch method {
	case "PROPFIND", "PROPPATCH", "LOCK":
		return true
	}
	return false
}

// isAllowedTransport reports whether c arrived over direct TLS, a trusted
// reverse proxy declaring HTTPS, or loopback (for local development).
func isAllowedTransport(c *gin.Context) bool {
	if c.Request.TLS != nil {
		return true
	}
	if strings.EqualFold(c.Request.Header.Get("X-Forwarded-Proto"), "https") &&
		serverutil.IsTrustedProxy(c.RemoteIP()) {
		return true
	}
	ip := net.ParseIP(ratelimitutil.ExtractIP(c.Request.RemoteAddr))
	return ip != nil && ip.IsLoopback()
}

// clearCORSHeaders removes any CORS headers defensively so /dav/ never emits
// cross-origin allowances.
func clearCORSHeaders(w http.ResponseWriter) {
	h := w.Header()
	h.Del("Access-Control-Allow-Origin")
	h.Del("Access-Control-Allow-Methods")
	h.Del("Access-Control-Allow-Headers")
	h.Del("Access-Control-Expose-Headers")
	h.Del("Access-Control-Allow-Credentials")
	h.Del("Access-Control-Max-Age")
}

func writeUnauthorized(c *gin.Context) {
	c.Header("WWW-Authenticate", davRealm)
	c.AbortWithStatus(http.StatusUnauthorized)
}

// davMiddleware enforces feature enablement, TLS/loopback transport, per-device
// Basic authentication, shared LoginGuard lockouts with 90-day revoked-hash
// grace, AppFiles grant checks, scope restrictions, accessutil/visibilityutil
// loading, Depth: infinity refusal, and XML body bounds.
func (h *handler) middleware() gin.HandlerFunc {
	return func(c *gin.Context) {
		clearCORSHeaders(c.Writer)

		// 1. Off by default until an admin turns Network drive on.
		if h.deps.Settings == nil || !h.deps.Settings.GetNetworkDriveEnabled() {
			c.AbortWithStatus(http.StatusNotFound)
			return
		}

		// 2. Refuse cleartext HTTP from non-loopback peers with 403 and no
		// WWW-Authenticate header before inspecting credentials.
		if !isAllowedTransport(c) {
			c.AbortWithStatusJSON(http.StatusForbidden, gin.H{"error": "Use the https:// address to connect"})
			return
		}

		// 3. Fail closed when the database or shared device credential store is
		// not wired.
		if h.deps.Database == nil || h.deps.Credentials == nil {
			c.AbortWithStatus(http.StatusServiceUnavailable)
			return
		}

		// 4. Require HTTP Basic auth; ignore cookies, Bearer tokens, and query
		// tokens.
		username, secret, ok := c.Request.BasicAuth()
		if !ok || strings.TrimSpace(username) == "" || secret == "" {
			writeUnauthorized(c)
			return
		}

		normUser := strings.ToLower(strings.TrimSpace(username))
		clientIP := ratelimitutil.ExtractIP(c.ClientIP())
		attempt := ratelimitutil.LoginAttempt{Account: normUser, IP: clientIP}

		// 5. Shared persistent LoginGuard check before verifying credentials.
		if h.deps.LoginGuard != nil {
			if check := h.deps.LoginGuard.Check(attempt); check.RetryAfter > 0 {
				secs := int((check.RetryAfter + time.Second - 1) / time.Second)
				c.Header("Retry-After", strconv.Itoa(max(secs, 1)))
				c.AbortWithStatus(http.StatusTooManyRequests)
				return
			}
		}

		ctx := c.Request.Context()
		cred, err := h.deps.Credentials.Verify(ctx, normUser, secret)
		if err != nil {
			slog.Warn("webdav: credential verification failed", "error", err)
			c.AbortWithStatus(http.StatusServiceUnavailable)
			return
		}

		switch cred.Status {
		case AuthRevoked:
			// Recognized revoked password within the 90-day grace window:
			// answer 401 without penalizing LoginGuard.
			writeUnauthorized(c)
			return
		case AuthValid:
			if !isValidDAVScope(cred.Scope) {
				h.recordFailedAuth(attempt)
				writeUnauthorized(c)
				return
			}
		default:
			h.recordFailedAuth(attempt)
			writeUnauthorized(c)
			return
		}

		user, err := h.deps.Database.Queries.GetUserByID(ctx, cred.UserID)
		if errors.Is(err, sql.ErrNoRows) {
			h.recordFailedAuth(attempt)
			writeUnauthorized(c)
			return
		}
		if err != nil {
			slog.Warn("webdav: user lookup failed", "error", err)
			c.AbortWithStatus(http.StatusServiceUnavailable)
			return
		}
		if !strings.EqualFold(user.Username, normUser) || user.Status != authutil.StatusActive {
			h.recordFailedAuth(attempt)
			writeUnauthorized(c)
			return
		}
		if h.deps.LoginGuard != nil {
			h.deps.LoginGuard.RecordSuccess(attempt)
		}

		// 6. Enforce the Files app grant (#4115).
		hasFiles, err := authutil.HasAnyApp(ctx, h.deps.Database.Queries, user.ID, authutil.AppFiles)
		if err != nil {
			slog.Warn("webdav: app grant lookup failed", "error", err)
			c.AbortWithStatus(http.StatusServiceUnavailable)
			return
		}
		if !hasFiles {
			c.AbortWithStatus(http.StatusForbidden)
			return
		}

		// 7. Enforce read-only scope on mutating methods.
		if !isWriteDAVScope(cred.Scope) && isMutatingMethod(c.Request.Method) {
			c.AbortWithStatus(http.StatusForbidden)
			return
		}

		// 8. Refuse PROPFIND Depth: infinity (or omitted Depth, which RFC 4918
		// §9.1 defaults to infinity) before walking the VFS.
		if c.Request.Method == "PROPFIND" {
			depth := strings.TrimSpace(c.GetHeader("Depth"))
			if depth == "" || strings.EqualFold(depth, "infinity") {
				c.Data(http.StatusForbidden, "application/xml; charset=utf-8", []byte(propfindFiniteErrXML))
				c.Abort()
				return
			}
			if depth != "0" && depth != "1" {
				c.AbortWithStatus(http.StatusBadRequest)
				return
			}
		}

		// 9. Bound XML request bodies to 1 MiB.
		if isXMLBodyMethod(c.Request.Method) && c.Request.Body != nil {
			c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxXMLBodyBytes)
		}

		isAdmin, err := authutil.IsAdmin(ctx, h.deps.Database.Queries, user.Username)
		if err != nil {
			slog.Warn("webdav: admin role lookup failed", "error", err)
			c.AbortWithStatus(http.StatusServiceUnavailable)
			return
		}
		principal := accessutil.Principal{UserID: user.ID, IsAdmin: isAdmin}

		loadedAccess, err := accessutil.Load(accessutil.LoadParams{
			Ctx:       ctx,
			Database:  h.deps.Database,
			Storage:   h.deps.Storage,
			Principal: principal,
		})
		if err != nil {
			slog.Warn("webdav: access load failed", "error", err)
			c.AbortWithStatus(http.StatusServiceUnavailable)
			return
		}
		// WebDAV carries no interactive session, so private photos always stay locked.
		loadedVisibility, err := visibilityutil.Load(visibilityutil.LoadParams{
			Ctx:      ctx,
			Queries:  h.deps.Database.Queries,
			UserID:   user.ID,
			Unlocked: false,
		})
		if err != nil {
			slog.Warn("webdav: visibility load failed", "error", err)
			c.AbortWithStatus(http.StatusServiceUnavailable)
			return
		}

		c.Set(davAuthContextKey, &requestAuth{
			userID:     user.ID,
			username:   user.Username,
			scope:      cred.Scope,
			principal:  principal,
			access:     loadedAccess.Access,
			visibility: loadedVisibility.View,
		})
		c.Next()
	}
}

func (h *handler) recordFailedAuth(attempt ratelimitutil.LoginAttempt) {
	if h.deps.LoginGuard != nil {
		h.deps.LoginGuard.RecordFailure(attempt)
	}
	// Fixed fail2ban-compatible shape matching pkg/util/authutil/helpers.go.
	slog.Warn("sign-in failed", "ip", attempt.IP)
}

func getRequestAuth(c *gin.Context) *requestAuth {
	val, ok := c.Get(davAuthContextKey)
	if !ok {
		return nil
	}
	auth, _ := val.(*requestAuth)
	return auth
}
