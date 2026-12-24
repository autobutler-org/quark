package kosync

import (
	"errors"
	"fmt"
	"net/http"
	"net/netip"
	"strconv"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/gin-gonic/gin"
)

var (
	// cgnatPrefix matches Tailscale / Carrier-Grade NAT addresses (100.64.0.0/10).
	cgnatPrefix = netip.MustParsePrefix("100.64.0.0/10")
	// ipv6ULAPrefix matches IPv6 Unique Local Addresses (fc00::/7), including
	// Tailscale IPv6 addresses (fd7a:115c:a1e0::/48).
	ipv6ULAPrefix = netip.MustParsePrefix("fc00::/7")
)

func extractClientIP(c *gin.Context) string {
	return ratelimitutil.ExtractIP(c.ClientIP())
}

// isPrivateClientIP reports whether rawIP belongs to a private/local network
// allowed to reach /kosync/*: loopback, RFC 1918 LAN, link-local, IPv6 ULA, or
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

type authenticatedCaller struct {
	UserID     int64
	Username   string
	PasswordID int64
	Label      string
	Access     accessutil.Access
}

func (h *handler) authenticate(c *gin.Context, clientIP string) (authenticatedCaller, bool) {
	// 1. Setup & DB guard: fail closed when DB is absent or setup incomplete.
	if h.deps.Database == nil || h.deps.Database.Queries == nil {
		writeJSONError(c, http.StatusServiceUnavailable, "Service unavailable")
		return authenticatedCaller{}, false
	}
	ctx := c.Request.Context()
	if !h.setupDone.Load() {
		complete, err := authutil.IsSetupComplete(ctx, h.deps.Database.Queries)
		if err != nil || !complete {
			writeJSONError(c, http.StatusServiceUnavailable, "Service unavailable")
			return authenticatedCaller{}, false
		}
		h.setupDone.Store(true)
	}

	// 2. Require KOReader's x-auth-user and x-auth-key headers. Never accept
	// cookies, Bearer tokens, HTTP Basic, or query tokens.
	username := strings.TrimSpace(c.GetHeader("x-auth-user"))
	userKey := strings.TrimSpace(c.GetHeader("x-auth-key"))
	if username == "" || userKey == "" {
		if !h.deps.UnauthLimiter.Allow(clientIP) {
			c.Header("Retry-After", "1")
			writeJSONError(c, http.StatusTooManyRequests, "Too many requests")
			return authenticatedCaller{}, false
		}
		writeJSONError(c, http.StatusUnauthorized, "Unauthorized")
		return authenticatedCaller{}, false
	}

	// 3. Isolated kosync lockout check before hitting the database.
	attempt := ratelimitutil.LoginAttempt{Account: username, IP: clientIP}
	if check := h.deps.LoginGuard.Check(attempt); check.RetryAfter > 0 {
		secs := int((check.RetryAfter + time.Second - 1) / time.Second)
		c.Header("Retry-After", strconv.Itoa(max(secs, 1)))
		writeJSONError(c, http.StatusTooManyRequests, "Too many failed attempts")
		return authenticatedCaller{}, false
	}

	// 4. Verify scoped device password (books:koreader or books:opds,books:koreader).
	result, err := authutil.AuthenticateKOReaderDevicePassword(ctx, authutil.AuthenticateKOReaderDevicePasswordParams{
		Queries:  h.deps.Database.Queries,
		Username: username,
		UserKey:  userKey,
		Now:      h.deps.Now,
	})
	switch {
	case errors.Is(err, authutil.ErrDevicePasswordRevoked):
		// Recently-revoked password: refuse with 401 without penalizing the
		// lockout guard so a sleeping e-reader cannot lock out its IP.
		writeJSONError(c, http.StatusUnauthorized, "Unauthorized")
		return authenticatedCaller{}, false
	case errors.Is(err, authutil.ErrInvalidDevicePassword):
		h.deps.LoginGuard.RecordFailure(attempt)
		writeJSONError(c, http.StatusUnauthorized, "Unauthorized")
		return authenticatedCaller{}, false
	case errors.Is(err, authutil.ErrUnavailable):
		writeJSONError(c, http.StatusServiceUnavailable, "Service unavailable")
		return authenticatedCaller{}, false
	case err != nil:
		writeJSONError(c, http.StatusInternalServerError, "Internal server error")
		return authenticatedCaller{}, false
	}
	h.deps.LoginGuard.RecordSuccess(attempt)

	// 5. Enforce Books app grant.
	hasBooks, err := authutil.HasAnyApp(ctx, h.deps.Database.Queries, result.UserID, authutil.AppBooks)
	if err != nil {
		writeJSONError(c, http.StatusServiceUnavailable, "Service unavailable")
		return authenticatedCaller{}, false
	}
	if !hasBooks {
		writeJSONError(c, http.StatusForbidden, "Forbidden")
		return authenticatedCaller{}, false
	}

	// 6. Per-credential authenticated rate limit (5 req/s, burst 20).
	credKey := fmt.Sprintf("pw:%d", result.PasswordID)
	if !h.deps.AuthLimiter.Allow(credKey) {
		c.Header("Retry-After", "1")
		writeJSONError(c, http.StatusTooManyRequests, "Too many requests")
		return authenticatedCaller{}, false
	}

	// 7. Load per-account filesystem visibility (accessutil.Access).
	isAdmin, err := authutil.IsAdmin(ctx, h.deps.Database.Queries, result.Username)
	if err != nil {
		writeJSONError(c, http.StatusServiceUnavailable, "Service unavailable")
		return authenticatedCaller{}, false
	}
	c = ctxutil.With(c, "username", result.Username)
	c = ctxutil.With(c, "userID", result.UserID)
	c = ctxutil.With(c, "principal", accessutil.Principal{UserID: result.UserID, IsAdmin: isAdmin})

	access, resp := apiutil.LoadAccess(c, h.deps.Database, h.deps.Storage)
	if resp != nil {
		writeJSONError(c, resp.StatusCode, "Access check failed")
		return authenticatedCaller{}, false
	}

	return authenticatedCaller{
		UserID:     result.UserID,
		Username:   result.Username,
		PasswordID: result.PasswordID,
		Label:      result.Label,
		Access:     access,
	}, true
}
