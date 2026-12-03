// Package middleware is the gin middleware every request passes through — dependency injection, connected-device
// tracking, and session auth with its short list of exempt paths — plus RequireAdmin for the admin group and
// RequireFeatureEnabled for the routes of a beta feature.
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

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/deviceutil"
	"github.com/autobutler-org/quark/pkg/util/downloadutil"
	"github.com/autobutler-org/quark/pkg/util/featureflagutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"

	"github.com/gin-contrib/cors"
	"github.com/gin-gonic/gin"
)

// authRateLimitedPaths are the API paths that require rate limiting.
var authRateLimitedPaths = map[string]bool{
	"/api/v0/auth/login":             true,
	"/api/v0/auth/salt":              true,
	"/api/v0/auth/setup":             true,
	"/api/v0/auth/recover":           true,
	"/api/v0/auth/recover/keys":      true,
	"/api/v0/auth/recover/vault-key": true,
	"/api/v0/auth/request-account":   true,
	"/api/v0/auth/recovery-key":      true,
	"/api/v0/auth/password":          true,
	"/api/v0/storage/devices/role":   true,
	// It re-confirms the password to open the private photo collection (#3499).
	"/api/v0/photos/private/unlock": true,
	// POST is each one's only method, and it re-confirms the admin's password.
	"/api/v0/storage/devices/snapshot-backup/restore-vault":   true,
	"/api/v0/storage/devices/snapshot-backup/restore-chat":    true,
	"/api/v0/storage/devices/snapshot-backup/restore-library": true,
}

// authRateLimitedMethods are API paths whose one method re-confirms the
// password, so it shares the sign-in limit, while a GET of the same path
// does not.
var authRateLimitedMethods = map[string]string{
	"/api/v0/vault/key": http.MethodPut,
	"/api/v0/vault":     http.MethodDelete,
}

// rateLimit is a middleware that enforces per-IP rate limiting on auth endpoints.
// The limiter lives on Dependencies, so it is constructed once with the
// dependency graph and shared by every request the server handles (#1674).
func rateLimit(deps deputil.Dependencies) gin.HandlerFunc {
	return func(c *gin.Context) {
		ip := ratelimitutil.ExtractIP(c.ClientIP())
		path := c.Request.URL.Path
		if !authRateLimitedPaths[path] && c.Request.Method != authRateLimitedMethods[path] {
			c.Next()
			return
		}
		if !deps.AuthRateLimiter().Allow(ip) {
			c.JSON(http.StatusTooManyRequests, gin.H{"error": "too many requests, please slow down"})
			c.Abort()
			return
		}
		c.Next()
	}
}

// queryTokenPrefixes lists the path prefixes for which the ?token= query
// parameter is accepted as authentication. This mechanism exists for endpoints
// where setting an Authorization header is not possible (WebSocket) or
// impractical (media streaming URLs embedded in <video>/<audio> src attributes
// and file download links). All other paths must use Bearer / cookie / Basic.
//
// Keep this list minimal. (#1332)
var queryTokenPrefixes = []string{
	"/api/v0/events",        // WebSocket — new WebSocket() cannot set headers
	"/api/v0/calendar/ical", // calendar subscription feed — Apple/Google Calendar fetch it and cannot send a header (#1151)
	"/api/v0/files",         // file download / streaming (src= attribute usage)
	"/api/v0/photos",        // photo serving
	"/api/v0/thumbnails",    // thumbnail serving (Image.network src= cannot set headers)
	"/api/v0/users",         // profile pictures (Image.network src= cannot set headers)
	"/videos/",              // video deep-link player
	"/audio/",               // audio deep-link player
}

// queryTokenAllowed returns true when ?token= auth is permitted for the given
// request path.
func queryTokenAllowed(path string) bool {
	for _, prefix := range queryTokenPrefixes {
		if strings.HasPrefix(path, prefix) {
			return true
		}
	}
	return false
}

// downloadTokenPaths are the routes that accept a ?downloadToken=
// in place of a session. The web client sends the browser there with a plain
// link, which cannot carry an Authorization header, so the browser streams the
// file to disk instead of the app holding it in memory (#2226). The token is
// bound to filePath, which on the archive route names the archive: the caller
// can read every entry of an archive they can read. On the selection route
// filePath is the selection key the token was issued for, and the handler
// checks the posted paths hash to it (#4195).
var downloadTokenPaths = map[string]bool{
	"/api/v0/files/download":              true,
	"/api/v0/files/download-archive-file": true,
	"/api/v0/files/download-selection":    true,
}

// authExemptPaths are API paths that don't require a valid session. A path is
// matched whole, so exempting /settings/public opens nothing else under
// /settings.
var authExemptPaths = map[string]bool{
	"/api/v0/auth/setup":             true,
	"/api/v0/auth/login":             true,
	"/api/v0/auth/salt":              true,
	"/api/v0/auth/recover":           true,
	"/api/v0/auth/recover/keys":      true,
	"/api/v0/auth/recover/vault-key": true,
	"/api/v0/auth/request-account":   true,
	"/api/v0/auth/status":            true,
	// The sign-in page reads the Quark's theme color before anyone has a session
	// (#2740). The handler serializes an allowlist, never settings.json.
	"/api/v0/settings/public": true,
}

func inject(deps deputil.Dependencies) gin.HandlerFunc {
	return func(c *gin.Context) {
		c = ctxutil.With(c, "deps", deps)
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
// Runs asynchronously so it never blocks the request, under
// deps.Background() so whoever closes the database can wait for it (#2772).
func trackDevice(deps deputil.Dependencies) gin.HandlerFunc {
	type peer struct{ ip, ua string }
	var mu sync.Mutex
	lastWrite := map[peer]time.Time{}
	// due reports whether p has gone an interval unrecorded, and marks it
	// recorded now so the requests arriving beside this one do not write too.
	due := func(p peer) bool {
		now := time.Now()
		mu.Lock()
		defer mu.Unlock()
		if last, ok := lastWrite[p]; ok && now.Sub(last) < trackDeviceInterval {
			return false
		}
		// ponytail: forgetting everyone at the cap costs one early write per
		// device; evict the oldest instead if that ever shows up.
		if len(lastWrite) >= trackDeviceMaxPeers {
			clear(lastWrite)
		}
		lastWrite[p] = now
		return true
	}
	return func(c *gin.Context) {
		c.Next()
		if deps.Database() == nil {
			return
		}
		ip := c.ClientIP()
		ua := c.Request.UserAgent()
		if !due(peer{ip, ua}) {
			return
		}
		deps.Background().Go(func() {
			ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
			defer cancel()
			if _, err := deviceutil.RecordConnectedDevice(ctx, deviceutil.RecordConnectedDeviceParams{
				Database:  deps.Database(),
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
//  3. Query parameter (?token=)
//  4. Download token (?downloadToken=, downloadTokenPaths only)
//  5. HTTP Basic Auth (Authorization: Basic <base64>), whose password is the
//     account's auth key, behind the login guard: a locked-out address or
//     account answers 429 with Retry-After (#2765). A raw password answers
//     426 instead of 401 (#2430).
//
// Exempt paths (setup, login, recover, status) are always allowed through.
// If no users have been set up yet, all requests are allowed through (first-boot).
//
// setupDone caches whether initial setup has been completed. Once true it is
// never re-checked, avoiding a DB query on every request.
func requireAuth(deps deputil.Dependencies) gin.HandlerFunc {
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

		if authExemptPaths[path] {
			c.Next()
			return
		}

		db := deps.Database()
		if db == nil {
			// Database not yet initialized — fail closed rather than allowing
			// unauthenticated access to API/DAV routes.
			c.AbortWithStatusJSON(http.StatusServiceUnavailable,
				gin.H{"error": "service unavailable"})
			return
		}

		// Check if setup is complete. Once confirmed, cache the result so we
		// don't query the DB on every subsequent request.
		if !setupDone.Load() {
			complete, err := authutil.IsSetupComplete(c.Request.Context(), db.Queries)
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

		// Collect all candidate tokens from headers/cookie/query.
		// Try each in order — fall through on failure.
		//
		// The ?token= query parameter is intentionally restricted to a small
		// allowlist of paths where header-based auth is not possible (WebSocket
		// event stream) or where the URL appears only in server logs that are
		// already privileged (video/audio streaming, file downloads). Accepting
		// it on all endpoints would leak session tokens into browser history,
		// HTTP proxy logs, and Gin's access log. (#1332)
		//
		// The cookie is the one credential here a browser attaches by itself, to
		// any request that reaches this origin, so it only counts on a request
		// crossOriginWrite lets through (#2156).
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
		if q := c.Query("token"); q != "" && queryTokenAllowed(path) {
			candidates = append(candidates, candidate{token: q})
		}

		// A lookup the database could not answer says nothing about the
		// credential, so it must not end in the 401 that makes an app drop its
		// session (#2858). A request can carry several credentials: a bearer
		// token and a cookie, a session and Basic. One failed lookup does not
		// end the chain, because a later credential the database can still
		// check is worth what it always was. But when none checks out, the
		// answer is 503, not 401: the one that could not be checked may be
		// valid, and only the database can say it is not.
		//
		// A valid cookie on a cross-origin write does not end the chain either:
		// the page may hold a token of its own, as the Flutter dev server's
		// does. When nothing else checks out the answer is 403, not the 401
		// that would sign a browser out of a session that is still good.
		unavailable := false
		forged := false
		for _, candidate := range candidates {
			username, userID, err := authutil.ValidateSession(ctx, db.Queries, candidate.token)
			if err == nil {
				if candidate.ambient && crossOriginWrite(c.Request) {
					forged = true
					continue
				}
				// Which session this is, so the session routes can mark it
				// current and spare it from "sign out everywhere else" (#1663).
				c = ctxutil.With(c, "sessionID", authutil.SessionID(candidate.token))
				// The calendar subscription link hands the caller their own token back (#1151).
				c = ctxutil.With(c, "sessionToken", candidate.token)
				authenticated(c, db.Queries, username, userID)
				return
			}
			unavailable = unavailable || errors.Is(err, authutil.ErrUnavailable)
		}

		// A download token is good for one download of the filePath and serial
		// it was issued for: the first request, then retries that resume it with
		// Range or start it over (#2270). The store is told what each response delivered, so it can end
		// the token once the file is complete. The handler is told too, so it
		// can send the file as an attachment.
		if dt := c.Query("downloadToken"); dt != "" && downloadTokenPaths[path] {
			tokens := deps.DownloadTokens()
			consumed, err := tokens.ConsumeToken(downloadutil.ConsumeTokenParams{
				Token:    dt,
				FilePath: c.Query("filePath"),
				Serial:   c.Query("serial"),
			})
			if err == nil {
				defer func() {
					interrupted, _ := ctxutil.Get[bool](c, "downloadInterrupted")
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
				authenticated(c, db.Queries, consumed.Username, consumed.UserID)
				return
			}
		}

		// Fall back to HTTP Basic Auth. A client sends its auth key on every
		// request, which costs one SHA-256 to check (#2765), so nothing is
		// cached and no rate-limit token is spent: the login guard stands in
		// front of it as it does in front of sign-in, and bounds wrong guesses.
		if username, password, ok := c.Request.BasicAuth(); ok {
			result, err := authutil.AuthenticateBasic(ctx, authutil.AuthenticateBasicParams{
				Queries:  db.Queries,
				Username: username,
				Password: password,
				ClientIP: ratelimitutil.ExtractIP(c.ClientIP()),
				Guard:    deps.LoginGuard(),
			})
			var locked *authutil.TooManyAttemptsError
			if errors.As(err, &locked) {
				// Whole seconds, rounded up, as the login route sends them.
				c.Header("Retry-After", strconv.Itoa(int((locked.RetryAfter+time.Second-1)/time.Second)))
				c.AbortWithStatusJSON(http.StatusTooManyRequests, gin.H{"error": err.Error()})
				return
			}
			if err == nil {
				authenticated(c, db.Queries, result.Username, result.UserID)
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
		c.JSON(http.StatusUnauthorized, gin.H{"error": "authentication required"})
		c.Abort()
	}
}

// crossOriginWrite reports whether a browser sent r from a page on another
// origin and r can change something: a method that is not safe, or a WebSocket
// upgrade, which CORS does not cover and the events route accepts from any
// origin. It is the CSRF check on the session cookie (#2156). SameSite=Strict
// already keeps the cookie off cross-site requests, but a site is wider than
// an origin: another port on this host, or a sibling subdomain, is same-site.
//
// The browser's own verdict in Sec-Fetch-Site decides when it is sent, and
// otherwise Origin has to name the host the request was addressed to. A
// request with neither did not come from a browser, so nothing rode along on
// it uninvited.
//
// ponytail: Origin is compared with the Host header, so a reverse proxy that
// rewrites Host in front of a plain-HTTP Quark, where browsers send no
// Sec-Fetch-Site, would be refused. Read X-Forwarded-Host from
// QUARK_TRUSTED_PROXIES if one ever does.
func crossOriginWrite(r *http.Request) bool {
	if strings.EqualFold(r.Header.Get("Upgrade"), "websocket") {
		// Check exempts safe methods, and an upgrade is a GET.
		upgrade := *r
		upgrade.Method = http.MethodPost
		r = &upgrade
	}
	return http.NewCrossOriginProtection().Check(r) != nil
}

// authenticated puts the validated caller on the context and runs the rest of
// the chain. The principal is what the file routes check access against
// (#1902); an admin lookup that fails aborts with 503 rather than guessing,
// because guessing wrong either locks the admin out or lets a user in.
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

func Use(router *gin.Engine, deps deputil.Dependencies) {
	// CORS: the Flutter web UI is embedded and served from the same origin, so
	// cross-origin access is only needed for native clients (iOS/Android, curl,
	// desktop apps). Those clients authenticate via Authorization: Bearer or
	// Basic — neither requires AllowCredentials.
	//
	// Combining AllowAllOrigins with AllowCredentials is rejected by browsers
	// anyway, and is a defense-in-depth problem: it signals that any origin may
	// send credentialed requests. Dropping AllowCredentials means the browser
	// will not forward session cookies cross-origin (also enforced by the
	// SameSite=Strict flag on the session cookie itself).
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
	// (fileutil.MetadataRemovedHeader, #4177).
	config.ExposeHeaders = []string{"Content-Length", "X-Quark-Metadata-Removed"}
	config.AllowCredentials = false // see comment above
	config.MaxAge = 12 * time.Hour
	router.Use(cors.New(config))
	router.Use(inject(deps))
	router.Use(trackDevice(deps))
	router.Use(rateLimit(deps))
	router.Use(requireAuth(deps))
}

// RequireAdmin is a middleware that rejects requests from non-admin users with
// 403 Forbidden. It must be applied after requireAuth (which sets "username").
// A role the database could not report is a 503, not a refusal (#2858).
func RequireAdmin(deps deputil.Dependencies) gin.HandlerFunc {
	return func(c *gin.Context) {
		username, ok := ctxutil.Get[string](c, "username")
		if !ok || username == "" {
			c.AbortWithStatusJSON(http.StatusUnauthorized, gin.H{"error": "authentication required"})
			return
		}
		db := deps.Database()
		if db == nil {
			c.AbortWithStatusJSON(http.StatusServiceUnavailable, gin.H{"error": "service unavailable"})
			return
		}
		isAdmin, err := authutil.IsAdmin(c.Request.Context(), db.Queries, username)
		// IsAdmin answers an account that has no row with sql.ErrNoRows, and
		// that account is no admin. Any other error is a failed lookup.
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

// RequireFeatureEnabled answers 404 for every route behind it while an admin
// has the beta feature flag key turned off (#2421, #2542), as if the feature
// were not there. Nothing stored is touched, so turning it back on picks up
// where it left off.
func RequireFeatureEnabled(key string) gin.HandlerFunc {
	return func(c *gin.Context) {
		if !featureflagutil.Enabled(key) {
			c.AbortWithStatusJSON(http.StatusNotFound, gin.H{"error": key + " is turned off"})
			return
		}
		c.Next()
	}
}
