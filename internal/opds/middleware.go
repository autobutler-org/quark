package opds

import (
	"errors"
	"fmt"
	"net/http"
	"net/netip"
	"strconv"
	"strings"
	"sync/atomic"
	"time"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/gin-gonic/gin"
)

const (
	opdsBasicRealm = `Basic realm="Quark Books", charset="UTF-8"`

	ctxKeyAccess     = "opdsAccess"
	ctxKeyPasswordID = "opdsPasswordID"
)

var (
	// cgnatPrefix matches Tailscale / Carrier-Grade NAT addresses (100.64.0.0/10).
	cgnatPrefix = netip.MustParsePrefix("100.64.0.0/10")
	// ipv6ULAPrefix matches IPv6 Unique Local Addresses (fc00::/7), including
	// Tailscale IPv6 addresses (fd7a:115c:a1e0::/48).
	ipv6ULAPrefix = netip.MustParsePrefix("fc00::/7")
)

// isPrivateClientIP reports whether rawIP belongs to a private/local network
// allowed to reach /opds/*: loopback, RFC 1918 LAN, link-local, IPv6 ULA, or
// Tailscale CGNAT (100.64.0.0/10). Public internet IPs return false.
func isPrivateClientIP(rawIP string) bool {
	ipStr := ratelimitutil.ExtractIP(strings.TrimSpace(rawIP))
	addr, err := netip.ParseAddr(ipStr)
	if err != nil {
		return false
	}
	addr = addr.Unmap()
	return addr.IsLoopback() ||
		addr.IsPrivate() ||
		addr.IsLinkLocalUnicast() ||
		ipv6ULAPrefix.Contains(addr) ||
		cgnatPrefix.Contains(addr)
}

func (h *handler) middleware() gin.HandlerFunc {
	var setupDone atomic.Bool
	return func(c *gin.Context) {
		// 1. Private-network-only guard: refuse public client IPs with 403 and
		// no WWW-Authenticate header before touching auth or the database.
		clientIP := ratelimitutil.ExtractIP(c.ClientIP())
		if !isPrivateClientIP(clientIP) {
			c.AbortWithStatus(http.StatusForbidden)
			return
		}

		// 2. Setup & DB guard: fail closed when DB is absent or setup incomplete.
		if h.deps.Database == nil || h.deps.Database.Queries == nil {
			c.AbortWithStatus(http.StatusServiceUnavailable)
			return
		}
		ctx := c.Request.Context()
		if !setupDone.Load() {
			complete, err := authutil.IsSetupComplete(ctx, h.deps.Database.Queries)
			if err != nil || !complete {
				c.AbortWithStatus(http.StatusServiceUnavailable)
				return
			}
			setupDone.Store(true)
		}

		// 3. Challenge when Basic auth is absent (never accepts cookies, Bearer
		// tokens, query tokens, or calendar keys, and never increments lockout).
		username, password, hasBasic := c.Request.BasicAuth()
		if !hasBasic {
			if !h.deps.ProbeLimiter.Allow(clientIP) {
				c.Header("Retry-After", "1")
				c.AbortWithStatus(http.StatusTooManyRequests)
				return
			}
			c.Header("WWW-Authenticate", opdsBasicRealm)
			c.AbortWithStatus(http.StatusUnauthorized)
			return
		}

		// 4. Isolated OPDS lockout check before hitting the database.
		attempt := ratelimitutil.LoginAttempt{Account: username, IP: clientIP}
		if check := h.deps.LoginGuard.Check(attempt); check.RetryAfter > 0 {
			secs := int((check.RetryAfter + time.Second - 1) / time.Second)
			c.Header("Retry-After", strconv.Itoa(max(secs, 1)))
			c.AbortWithStatus(http.StatusTooManyRequests)
			return
		}

		// 5. Verify scoped device password (never accepts account password or authKey).
		result, err := authutil.AuthenticateDevicePassword(ctx, authutil.AuthenticateDevicePasswordParams{
			Queries:  h.deps.Database.Queries,
			Username: username,
			Password: password,
			Scope:    authutil.ScopeBooksOPDS,
		})
		switch {
		case errors.Is(err, authutil.ErrDevicePasswordRevoked):
			// Recently-revoked password: refuse with 401 without penalizing the
			// lockout guard so a sleeping e-reader cannot lock out its IP.
			c.Header("WWW-Authenticate", opdsBasicRealm)
			c.AbortWithStatus(http.StatusUnauthorized)
			return
		case errors.Is(err, authutil.ErrInvalidDevicePassword):
			h.deps.LoginGuard.RecordFailure(attempt)
			c.Header("WWW-Authenticate", opdsBasicRealm)
			c.AbortWithStatus(http.StatusUnauthorized)
			return
		case errors.Is(err, authutil.ErrUnavailable):
			c.AbortWithStatus(http.StatusServiceUnavailable)
			return
		case err != nil:
			c.AbortWithStatus(http.StatusInternalServerError)
			return
		}
		h.deps.LoginGuard.RecordSuccess(attempt)

		// 6. Enforce Books app grant.
		hasBooks, err := authutil.HasAnyApp(ctx, h.deps.Database.Queries, result.UserID, authutil.AppBooks)
		if err != nil {
			c.AbortWithStatus(http.StatusServiceUnavailable)
			return
		}
		if !hasBooks {
			c.AbortWithStatus(http.StatusForbidden)
			return
		}

		// 7. Authenticated per-credential browse rate limit.
		credKey := fmt.Sprintf("pw:%d", result.PasswordID)
		if !h.deps.BrowseLimiter.Allow(credKey) {
			c.Header("Retry-After", "1")
			c.AbortWithStatus(http.StatusTooManyRequests)
			return
		}

		// 8. Load per-account filesystem visibility (accessutil.Access).
		isAdmin, err := authutil.IsAdmin(ctx, h.deps.Database.Queries, result.Username)
		if err != nil {
			c.AbortWithStatus(http.StatusServiceUnavailable)
			return
		}
		c = ctxutil.With(c, "username", result.Username)
		c = ctxutil.With(c, "userID", result.UserID)
		c = ctxutil.With(c, "principal", accessutil.Principal{UserID: result.UserID, IsAdmin: isAdmin})
		c = ctxutil.With(c, ctxKeyPasswordID, result.PasswordID)

		access, resp := apiutil.LoadAccess(c, h.deps.Database, h.deps.Storage)
		if resp != nil {
			c.AbortWithStatus(resp.StatusCode)
			return
		}
		c = ctxutil.With(c, ctxKeyAccess, access)
		c.Next()
	}
}

func requestAccess(c *gin.Context) (accessutil.Access, bool) {
	return ctxutil.Get[accessutil.Access](c, ctxKeyAccess)
}

func requestPasswordID(c *gin.Context) int64 {
	id, _ := ctxutil.Get[int64](c, ctxKeyPasswordID)
	return id
}
