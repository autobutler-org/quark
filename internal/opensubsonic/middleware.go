package opensubsonic

// cspell:ignore CGNAT jsonp JSONP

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
	ctxKeyAccess     = "opensubsonicAccess"
	ctxKeyPasswordID = "opensubsonicPasswordID"
	ctxKeyAuthMode   = "opensubsonicAuthMode"

	authModeToken  = "token"
	authModeAPIKey = "apiKey"
)

var (
	// cgnatPrefix matches Tailscale / Carrier-Grade NAT addresses (100.64.0.0/10).
	cgnatPrefix = netip.MustParsePrefix("100.64.0.0/10")
	// ipv6ULAPrefix matches IPv6 Unique Local Addresses (fc00::/7), including
	// Tailscale IPv6 addresses (fd7a:115c:a1e0::/48).
	ipv6ULAPrefix = netip.MustParsePrefix("fc00::/7")
)

// isPrivateClientIP reports whether rawIP belongs to a private/local network
// allowed to reach /rest/*: loopback, RFC 1918 LAN, link-local, IPv6 ULA, or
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
		// no Subsonic envelope before touching auth or the database.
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

		// 3. Parse query + formPost parameters (1 MiB cap) and reject JSONP.
		params, err := parseRequestParams(c)
		if errors.Is(err, errFormTooLarge) {
			c.AbortWithStatus(http.StatusRequestEntityTooLarge)
			return
		}
		if err != nil {
			h.writeError(c, errCodeGeneric, "Invalid request parameters")
			c.Abort()
			return
		}
		c = ctxutil.With(c, ctxKeyParams, params)

		formatParam := strings.ToLower(strings.TrimSpace(params.Get("f")))
		switch formatParam {
		case "", "xml":
			c = ctxutil.With(c, ctxKeyFormat, formatXML)
		case "json":
			c = ctxutil.With(c, ctxKeyFormat, formatJSON)
		case "jsonp":
			c = ctxutil.With(c, ctxKeyFormat, formatXML)
			h.writeError(c, errCodeGeneric, "JSONP format is not supported")
			c.Abort()
			return
		default:
			c = ctxutil.With(c, ctxKeyFormat, formatXML)
			h.writeError(c, errCodeGeneric, "Unsupported response format")
			c.Abort()
			return
		}

		// 4. getOpenSubsonicExtensions is unauthenticated per spec, bounded by ProbeLimiter.
		method := canonicalMethod(c.Param("method"))
		if method == "getOpenSubsonicExtensions" {
			if !h.deps.ProbeLimiter.Allow(clientIP) {
				c.Header("Retry-After", "1")
				c.AbortWithStatus(http.StatusTooManyRequests)
				return
			}
			c.Next()
			return
		}

		// 5. Authenticate strictly via music:subsonic device password (never
		// account password, authKey, session cookie, Bearer token, or OPDS password).
		apiKey := params.Get("apiKey")
		username := params.Get("u")
		token := params.Get("t")
		salt := params.Get("s")
		rawPass := params.Get("p")

		hasAPIKey := apiKey != ""
		hasLegacyParams := username != "" || token != "" || salt != "" || rawPass != ""

		if hasAPIKey && hasLegacyParams {
			h.writeError(c, errCodeConflictingAuth, "Multiple conflicting authentication mechanisms provided")
			c.Abort()
			return
		}
		if rawPass != "" {
			h.writeError(c, errCodeAuthNotSupported, "Plaintext password authentication is not supported; use token+salt or apiKey")
			c.Abort()
			return
		}

		if strings.TrimSpace(params.Get("v")) == "" || strings.TrimSpace(params.Get("c")) == "" {
			h.writeError(c, errCodeMissingParam, "Required parameter is missing")
			c.Abort()
			return
		}

		var (
			result   authutil.DevicePasswordAuthResult
			authMode string
			attempt  ratelimitutil.LoginAttempt
		)

		switch {
		case hasAPIKey:
			authMode = authModeAPIKey
			attempt = ratelimitutil.LoginAttempt{Account: "apiKey:" + clientIP, IP: clientIP}
			if check := h.deps.LoginGuard.Check(attempt); check.RetryAfter > 0 {
				secs := int((check.RetryAfter + time.Second - 1) / time.Second)
				c.Header("Retry-After", strconv.Itoa(max(secs, 1)))
				c.AbortWithStatus(http.StatusTooManyRequests)
				return
			}
			result, err = authutil.AuthenticateSubsonicAPIKey(ctx, authutil.AuthenticateSubsonicAPIKeyParams{
				Queries: h.deps.Database.Queries,
				APIKey:  apiKey,
			})
		case username != "" && token != "" && salt != "":
			authMode = authModeToken
			attempt = ratelimitutil.LoginAttempt{Account: username, IP: clientIP}
			if check := h.deps.LoginGuard.Check(attempt); check.RetryAfter > 0 {
				secs := int((check.RetryAfter + time.Second - 1) / time.Second)
				c.Header("Retry-After", strconv.Itoa(max(secs, 1)))
				c.AbortWithStatus(http.StatusTooManyRequests)
				return
			}
			if h.deps.Settings == nil {
				c.AbortWithStatus(http.StatusServiceUnavailable)
				return
			}
			sealKey, keyErr := h.deps.Settings.AuthSaltSecret()
			if keyErr != nil {
				c.AbortWithStatus(http.StatusServiceUnavailable)
				return
			}
			result, err = authutil.AuthenticateSubsonicToken(ctx, authutil.AuthenticateSubsonicTokenParams{
				Queries:  h.deps.Database.Queries,
				Username: username,
				Token:    token,
				Salt:     salt,
				SealKey:  sealKey,
			})
		default:
			h.writeError(c, errCodeMissingParam, "Required authentication parameters are missing")
			c.Abort()
			return
		}

		failCode, failMsg := errCodeWrongAuth, "Wrong username or password"
		if authMode == authModeAPIKey {
			failCode, failMsg = errCodeInvalidAPIKey, "Invalid API key"
		}
		switch {
		case errors.Is(err, authutil.ErrDevicePasswordRevoked):
			// Recently-revoked credential: refuse immediately without tripping
			// SubsonicLoginGuard so a stale phone player cannot lock out its IP.
			h.writeError(c, failCode, failMsg)
			c.Abort()
			return
		case errors.Is(err, authutil.ErrInvalidDevicePassword):
			h.deps.LoginGuard.RecordFailure(attempt)
			h.writeError(c, failCode, failMsg)
			c.Abort()
			return
		case errors.Is(err, authutil.ErrUnavailable):
			c.AbortWithStatus(http.StatusServiceUnavailable)
			return
		case err != nil:
			c.AbortWithStatus(http.StatusInternalServerError)
			return
		}
		h.deps.LoginGuard.RecordSuccess(attempt)

		// 6. Authenticated per-credential browse rate limit.
		credKey := fmt.Sprintf("pw:%d", result.PasswordID)
		if !h.deps.BrowseLimiter.Allow(credKey) {
			c.Header("Retry-After", "1")
			c.AbortWithStatus(http.StatusTooManyRequests)
			return
		}

		// 7. Load per-account filesystem visibility (accessutil.Access).
		isAdmin, err := authutil.IsAdmin(ctx, h.deps.Database.Queries, result.Username)
		if err != nil {
			c.AbortWithStatus(http.StatusServiceUnavailable)
			return
		}
		c = ctxutil.With(c, "username", result.Username)
		c = ctxutil.With(c, "userID", result.UserID)
		c = ctxutil.With(c, "principal", accessutil.Principal{UserID: result.UserID, IsAdmin: isAdmin})
		c = ctxutil.With(c, ctxKeyPasswordID, result.PasswordID)
		c = ctxutil.With(c, ctxKeyAuthMode, authMode)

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

func requestAuthMode(c *gin.Context) string {
	mode, _ := ctxutil.Get[string](c, ctxKeyAuthMode)
	return mode
}
