// Package middleware is the gin middleware every request passes through — CORS,
// connected-device tracking, per-IP auth rate limiting, and session auth backed
// by route-attached RoutePolicies — plus RequireAdmin for the admin group.
package middleware

import (
	"context"
	"database/sql"
	"errors"
	"log/slog"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deviceutil"
	"github.com/autobutler-org/quark/pkg/util/downloadutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-contrib/cors"
	"github.com/gin-gonic/gin"
)

// Config holds the narrow dependencies required by the middleware stack.
type Config struct {
	Database        *db.DatabaseSqlc
	AuthRateLimiter *ratelimitutil.Limiter
	LoginGuard      *ratelimitutil.LoginGuard
	DownloadTokens  *downloadutil.TokenStore
	Background      *sync.WaitGroup
	Policies        *serverutil.RoutePolicies
}

// rateLimit enforces per-IP rate limiting on routes declared with
// serverutil.WithAuthRateLimit().
func rateLimit(limiter *ratelimitutil.Limiter, policies *serverutil.RoutePolicies) gin.HandlerFunc {
	return func(c *gin.Context) {
		if !policies.Lookup(c.Request.Method, c.FullPath()).AuthRateLimit {
			c.Next()
			return
		}
		ip := ratelimitutil.ExtractIP(c.ClientIP())
		if !limiter.Allow(ip) {
			c.JSON(http.StatusTooManyRequests, gin.H{"error": "too many requests, please slow down"})
			c.Abort()
			return
		}
		c.Next()
	}
}

// trackDeviceInterval is how often one device's requests are written to
// connected_devices. The devices page is the only reader, so last_seen_at
// may lag by this much.
const trackDeviceInterval = time.Minute

// trackDeviceMaxPeers caps the peers trackDevice remembers between writes.
// The key includes the User-Agent, which a client picks freely.
const trackDeviceMaxPeers = 4096

// trackDevice records the client IP and User-Agent in connected_devices,
// which deviceutil keeps bounded, at most once per trackDeviceInterval for
// each device: a request is not a reason to flush the disk (#2766).
// request_count therefore counts those writes, not every request.
// Runs asynchronously so it never blocks the request, under background so
// whoever closes the database can wait for it (#2772).
func trackDevice(database *db.DatabaseSqlc, background *sync.WaitGroup) gin.HandlerFunc {
	type peer struct{ ip, ua string }
	var mu sync.Mutex
	lastWrite := map[peer]time.Time{}
	due := func(p peer) bool {
		now := time.Now()
		mu.Lock()
		defer mu.Unlock()
		if last, ok := lastWrite[p]; ok && now.Sub(last) < trackDeviceInterval {
			return false
		}
		if len(lastWrite) >= trackDeviceMaxPeers {
			clear(lastWrite)
		}
		lastWrite[p] = now
		return true
	}
	return func(c *gin.Context) {
		c.Next()
		if database == nil {
			return
		}
		ip := c.ClientIP()
		ua := c.Request.UserAgent()
		if !due(peer{ip, ua}) {
			return
		}
		background.Go(func() {
			ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
			defer cancel()
			if _, err := deviceutil.RecordConnectedDevice(ctx, deviceutil.RecordConnectedDeviceParams{
				Database:  database,
				IPAddress: ip,
				UserAgent: ua,
			}); err != nil {
				slog.Debug("trackDevice: upsert failed", "err", err)
			}
		})
	}
}

// requireAuth validates the request using a fallthrough chain of auth methods.
// Each method is tried in order; if one fails, the next is attempted. Only if
// ALL methods fail does the request get a 401, or a 503 when one of them
// failed because the database could not be asked (#2858).
//
// Precedence (highest to lowest):
//  1. Bearer token (Authorization: Bearer <token>)
//  2. Session cookie, unless the request is a cross-origin write; see
//     crossOriginWrite (#2156)
//  3. Query parameter (?token=, routes with serverutil.WithQueryToken())
//  4. Download token (?downloadToken=, routes with serverutil.WithDownloadToken())
//  5. Calendar link key (?calendarKey=, routes with serverutil.WithCalendarKey()),
//     behind the per-IP auth rate limiter (#4872)
//  6. HTTP Basic Auth (Authorization: Basic <base64>), whose password is the
//     account's auth key, behind the login guard: a locked-out address or
//     account answers 429 with Retry-After (#2765). A raw password answers
//     426 instead of 401 (#2430).
//
// A display session (#3435), the view-only one a phone hands to a photo frame,
// counts only on a route declared with serverutil.WithDisplayAccess(), and is
// refused with 403 anywhere else.
//
// Routes declared with serverutil.WithAuthExempt() are always allowed through.
// If no users have been set up yet, all requests are allowed through (first-boot).
func requireAuth(cfg Config) gin.HandlerFunc {
	var setupDone atomic.Bool
	return func(c *gin.Context) {
		path := c.Request.URL.Path

		// Static assets and the Flutter web app don't need auth — the client-side
		// authRedirect (lib/router.dart) gates terms and session, consulting this
		// server's status endpoint. Only /api/ routes require a session.
		if !strings.HasPrefix(path, "/api/") {
			c.Next()
			return
		}

		policy := cfg.Policies.Lookup(c.Request.Method, c.FullPath())
		if policy.AuthExempt {
			c.Next()
			return
		}

		database := cfg.Database
		if database == nil {
			// Database not yet initialized — fail closed rather than allowing
			// unauthenticated access to API/DAV routes.
			c.AbortWithStatusJSON(http.StatusServiceUnavailable,
				gin.H{"error": "service unavailable"})
			return
		}

		// Check if setup is complete. Once confirmed, cache the result so we
		// don't query the DB on every subsequent request.
		if !setupDone.Load() {
			complete, err := authutil.IsSetupComplete(c.Request.Context(), database.Queries)
			if err != nil {
				// Transient DB failure — fail closed, do not allow unauthenticated
				// access (e.g. SQLite lock or disk hiccup).
				c.AbortWithStatusJSON(http.StatusServiceUnavailable,
					gin.H{"error": "service unavailable"})
				return
			}
			if !complete {
				// Genuine pre-setup state — let the setup wizard through.
				c.Next()
				return
			}
			setupDone.Store(true)
		}

		ctx := c.Request.Context()

		type candidate struct {
			token   string
			ambient bool
		}
		var candidates []candidate
		if auth := c.GetHeader("Authorization"); strings.HasPrefix(auth, "Bearer ") {
			candidates = append(candidates, candidate{token: strings.TrimPrefix(auth, "Bearer ")})
		}
		if cookie, err := c.Cookie("session"); err == nil && cookie != "" {
			candidates = append(candidates, candidate{token: cookie, ambient: true})
		}
		if q := c.Query("token"); q != "" && policy.QueryToken {
			candidates = append(candidates, candidate{token: q})
		}

		unavailable := false
		forged := false
		displayRefused := false
		for _, candidate := range candidates {
			username, userID, err := authutil.ValidateSession(ctx, database.Queries, candidate.token)
			if err == nil {
				if candidate.ambient && crossOriginWrite(c.Request) {
					forged = true
					continue
				}
				// A display session is view-only (#3435): it reaches only the
				// routes a photo frame needs, and the handlers that serve a
				// file read the flag to refuse anything but a photo.
				display := authutil.IsDisplaySession(candidate.token)
				if display && !policy.DisplayAccess {
					displayRefused = true
					continue
				}
				c = ctxutil.With(c, apiutil.DisplaySessionKey, display)
				// Which session this is, so the session routes can mark it
				// current and spare it from "sign out everywhere else" (#1663).
				c = ctxutil.With(c, "sessionID", authutil.SessionID(candidate.token))
				authenticated(c, database.Queries, username, userID)
				return
			}
			unavailable = unavailable || errors.Is(err, authutil.ErrUnavailable)
		}

		// A download token is good for one download of the filePath and serial
		// it was issued for: the first request, then retries that resume it with
		// Range or start it over (#2270).
		if dt := c.Query("downloadToken"); dt != "" && policy.DownloadToken {
			tokens := cfg.DownloadTokens
			consumed, err := tokens.ConsumeToken(downloadutil.ConsumeTokenParams{
				Token:    dt,
				FilePath: c.Query("filePath"),
				Serial:   c.Query("serial"),
			})
			if err == nil {
				defer func() {
					interrupted, _ := ctxutil.Get[bool](c, "downloadInterrupted")
					// A HEAD delivers nothing (#4901), so it never spends
					// the token the GET after it needs.
					interrupted = interrupted || c.Request.Method == http.MethodHead
					tokens.ReleaseToken(downloadutil.ReleaseTokenParams{
						Token:       dt,
						Status:      c.Writer.Status(),
						Header:      c.Writer.Header(),
						Written:     int64(max(c.Writer.Size(), 0)),
						Interrupted: interrupted,
					})
				}()
				c = ctxutil.With(c, "downloadToken", true)
				// Whether the session that asked for the token had its private
				// photos open (#3499); visibilityutil.LoadRequest reads it.
				c = ctxutil.With(c, "privateUnlocked", consumed.PrivateUnlocked)
				authenticated(c, database.Queries, consumed.Username, consumed.UserID)
				return
			}
		}

		// A calendar link key opens the calendar feed for its account (#4872).
		// Each guess costs a token from the auth rate limiter, and a wrong,
		// turned-off or replaced key is answered as no key at all.
		if key := c.Query("calendarKey"); key != "" && policy.CalendarKey {
			if !cfg.AuthRateLimiter.Allow(ratelimitutil.ExtractIP(c.ClientIP())) {
				c.AbortWithStatusJSON(http.StatusTooManyRequests, gin.H{"error": "too many requests, please slow down"})
				return
			}
			username, userID, err := authutil.ValidateCalendarLinkKey(ctx, database.Queries, key)
			if err == nil {
				authenticated(c, database.Queries, username, userID)
				return
			}
			unavailable = unavailable || errors.Is(err, authutil.ErrUnavailable)
		}

		// Fall back to HTTP Basic Auth.
		if username, password, ok := c.Request.BasicAuth(); ok {
			result, err := authutil.AuthenticateBasic(ctx, authutil.AuthenticateBasicParams{
				Queries:  database.Queries,
				Username: username,
				Password: password,
				ClientIP: ratelimitutil.ExtractIP(c.ClientIP()),
				Guard:    cfg.LoginGuard,
			})
			var locked *authutil.TooManyAttemptsError
			if errors.As(err, &locked) {
				c.Header("Retry-After", strconv.Itoa(int((locked.RetryAfter+time.Second-1)/time.Second)))
				c.AbortWithStatusJSON(http.StatusTooManyRequests, gin.H{"error": err.Error()})
				return
			}
			if err == nil {
				authenticated(c, database.Queries, result.Username, result.UserID)
				return
			}
			if errors.Is(err, authutil.ErrAppTooOld) {
				c.AbortWithStatusJSON(http.StatusUpgradeRequired, gin.H{"error": err.Error()})
				return
			}
			unavailable = unavailable || errors.Is(err, authutil.ErrUnavailable)
		}

		// authutil logged the database's error; it stays out of the response.
		if unavailable {
			c.AbortWithStatusJSON(http.StatusServiceUnavailable, gin.H{"error": "service unavailable"})
			return
		}
		if forged {
			c.AbortWithStatusJSON(http.StatusForbidden, gin.H{"error": "cross-origin request refused"})
			return
		}
		if displayRefused {
			c.AbortWithStatusJSON(http.StatusForbidden, gin.H{"error": apiutil.ErrDisplayOnly.Error()})
			return
		}
		c.JSON(http.StatusUnauthorized, gin.H{"error": "authentication required"})
		c.Abort()
	}
}

// crossOriginWrite reports whether a browser sent r from a page on another
// origin and r can change something: a method that is not safe, or a WebSocket
// upgrade, which CORS does not cover and the events route accepts from any
// origin. It is the CSRF check on the session cookie (#2156).
func crossOriginWrite(r *http.Request) bool {
	if strings.EqualFold(r.Header.Get("Upgrade"), "websocket") {
		upgrade := *r
		upgrade.Method = http.MethodPost
		r = &upgrade
	}
	return http.NewCrossOriginProtection().Check(r) != nil
}

// authenticated puts the validated caller on the context and runs the rest of
// the chain. The principal is what the file routes check access against
// (#1902); an admin lookup that fails aborts with 503 rather than guessing.
func authenticated(c *gin.Context, queries db.Querier, username string, userID int64) {
	isAdmin, err := authutil.IsAdmin(c.Request.Context(), queries, username)
	if err != nil {
		c.AbortWithStatusJSON(http.StatusServiceUnavailable, gin.H{"error": "service unavailable"})
		return
	}
	c = ctxutil.With(c, "username", username)
	c = ctxutil.With(c, "userID", userID)
	c = ctxutil.With(c, "principal", accessutil.Principal{UserID: userID, IsAdmin: isAdmin})
	c.Next()
}

func Use(router *gin.Engine, cfg Config) {
	if cfg.AuthRateLimiter == nil {
		cfg.AuthRateLimiter = ratelimitutil.New()
	}
	if cfg.LoginGuard == nil {
		cfg.LoginGuard = ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{})
	}
	if cfg.DownloadTokens == nil {
		cfg.DownloadTokens = downloadutil.NewTokenStore(downloadutil.NewTokenStoreParams{})
	}
	if cfg.Background == nil {
		cfg.Background = &sync.WaitGroup{}
	}

	config := cors.DefaultConfig()
	config.AllowAllOrigins = true
	config.AllowMethods = []string{"POST", "GET", "PUT", "PATCH", "DELETE", "OPTIONS"}
	config.AllowHeaders = []string{
		"Authorization",
		"Content-Type",
		"Origin",
		"Accept",
		"X-Requested-With",
	}
	// The app reads whether a download's photo lost its metadata
	// (fileutil.MetadataRemovedHeader, #4177) and the next page of the books
	// listing (books.NextCursorHeader, #4886).
	config.ExposeHeaders = []string{"Content-Length", "X-Quark-Metadata-Removed", "X-Quark-Next-Cursor"}
	config.AllowCredentials = false
	config.MaxAge = 12 * time.Hour
	corsHandler := cors.New(config)
	// WebDAV (/dav and /dav/*) uses HTTP Basic auth and must never emit CORS
	// headers or answer cross-origin preflight requests (#3700).
	router.Use(func(c *gin.Context) {
		p := c.Request.URL.Path
		if p == "/dav" || strings.HasPrefix(p, "/dav/") {
			c.Next()
			return
		}
		corsHandler(c)
	})
	router.Use(trackDevice(cfg.Database, cfg.Background))
	router.Use(rateLimit(cfg.AuthRateLimiter, cfg.Policies))
	router.Use(requireAuth(cfg))
}

// RequireAdmin is a middleware that rejects requests from non-admin users with
// 403 Forbidden. It must be applied after requireAuth (which sets "username").
// A role the database could not report is a 503, not a refusal (#2858).
func RequireAdmin(database *db.DatabaseSqlc) gin.HandlerFunc {
	return func(c *gin.Context) {
		username, ok := ctxutil.Get[string](c, "username")
		if !ok || username == "" {
			c.AbortWithStatusJSON(http.StatusUnauthorized, gin.H{"error": "authentication required"})
			return
		}
		if database == nil {
			c.AbortWithStatusJSON(http.StatusServiceUnavailable, gin.H{"error": "service unavailable"})
			return
		}
		isAdmin, err := authutil.IsAdmin(c.Request.Context(), database.Queries, username)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			slog.Warn("admin lookup failed", "error", err)
			c.AbortWithStatusJSON(http.StatusServiceUnavailable, gin.H{"error": "service unavailable"})
			return
		}
		if !isAdmin {
			c.AbortWithStatusJSON(http.StatusForbidden, gin.H{"error": "admin access required"})
			return
		}
		c.Next()
	}
}

// RequireApp rejects requests from signed-in accounts that lack every named app
// grant with 403 Forbidden (#4115). It must run after requireAuth. A grant
// lookup that fails aborts with 503 rather than refusing.
func RequireApp(database *db.DatabaseSqlc, apps ...string) gin.HandlerFunc {
	return func(c *gin.Context) {
		if resp := apiutil.RequireApp(c, database, apps...); resp != nil {
			msg := "service unavailable"
			if resp.Error != nil {
				msg = resp.Error.Error()
			}
			c.AbortWithStatusJSON(resp.StatusCode, gin.H{"error": msg})
			return
		}
		c.Next()
	}
}
