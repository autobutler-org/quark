package auth

import (
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/avatarutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
	"log/slog"
	"net/http"
	"strings"
)

func (r *router) getAuthSalt(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	username := c.Query("username")
	if username == "" {
		return serverutil.BadRequest(errors.New("username is required"))
	}

	result, err := authutil.GetSalt(c.Request.Context(), r.deps.Database.Queries, authutil.GetSaltParams{
		Username:   username,
		SaltSecret: r.deps.Settings.AuthSaltSecret,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(saltResponse{Salt: result.Salt, Legacy: result.Legacy, LegacyRecovery: result.LegacyRecovery})
}

func (r *router) getAuthStatus(c *gin.Context) *serverutil.Response {
	if r.deps.Database == nil {
		return serverutil.Ok().WithData(gin.H{"setup": false})
	}

	// The status route is exempt from requireAuth, so nothing has identified
	// the caller yet. Read the same session credentials it would.
	token := strings.TrimPrefix(c.GetHeader("Authorization"), "Bearer ")
	if token == c.GetHeader("Authorization") {
		token, _ = c.Cookie("session")
	}

	status, err := authutil.GetAuthStatus(c.Request.Context(), r.deps.Database.Queries, authutil.GetAuthStatusParams{
		SessionToken: token,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	body := gin.H{"setup": status.Setup}
	if status.Setup {
		body["accessRequestsEnabled"] = r.deps.Settings.GetAccessRequestsEnabled()
	}
	if status.Authenticated {
		body["username"] = status.Username
		body["userId"] = status.UserID
		body["isAdmin"] = status.IsAdmin
		body["shortRecoveryPhrase"] = status.ShortRecoveryPhrase
		body["apps"] = status.Apps
		// Lets a newer client tell an app this Quark cannot grant from one
		// the account was denied (#5325).
		body["grantableApps"] = authutil.AllApps()
		body["appsCustomized"] = status.AppsCustomized
		body["landingApp"] = status.LandingApp
		body["pinnedApps"] = status.PinnedApps
		// Left out rather than failing the status call, which gates sign-in:
		// the app then shows initials.
		avatar, err := avatarutil.Stat(avatarutil.StatParams{DataDir: storageutil.GetDataDir(), UserID: status.UserID})
		if err != nil {
			slog.Warn("auth status: profile picture lookup failed", "error", err)
		} else if avatar.Exists {
			body["avatarUpdatedAt"] = avatar.UpdatedAt.UnixMilli()
		}
	}
	return serverutil.Ok().WithData(body)
}

func (r *router) setupAuth(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	var req newAccountBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if err := authutil.RefuseRawSecrets(req.Password); err != nil {
		return serverutil.UpgradeRequired(err)
	}

	files, err := authutil.InternalFiles(r.deps.VFSRegistry)
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	result, err := authutil.Setup(c.Request.Context(), authutil.SetupParams{
		Database:            r.deps.Database,
		Username:            req.Username,
		AuthKey:             req.AuthKey,
		RecoveryKey:         req.RecoveryKey,
		RecoveryPhraseWords: req.RecoveryPhraseWords,
		SaltSecret:          r.deps.Settings.AuthSaltSecret,
		Files:               files,
	})
	if err != nil {
		return serverutil.BadRequest(err)
	}

	setSessionCookie(c, result.SessionToken)
	return serverutil.Ok().WithData(gin.H{"token": result.SessionToken, "message": "Setup complete."})
}

func (r *router) loginUser(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	var req credentialsBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}

	result, err := authutil.Login(c.Request.Context(), r.deps.Database.Queries, authutil.LoginParams{
		Username:   req.Username,
		Password:   req.Password,
		AuthKey:    req.AuthKey,
		SaltSecret: r.deps.Settings.AuthSaltSecret,
		Guard:      r.deps.LoginGuard,
		ClientIP:   ratelimitutil.ExtractIP(c.ClientIP()),
		TotpCode:   req.TotpCode,
		Now:        r.deps.Now,
	})
	if locked := lockoutResponse(c, err); locked != nil {
		return locked
	}
	if refusal := accountRefusalResponse(err); refusal != nil {
		return refusal
	}
	if errors.Is(err, authutil.ErrTotpRequired) {
		return serverutil.NewResponse().WithStatusCode(http.StatusUnauthorized).WithData(totpChallengeResponse{
			Error:        err.Error(),
			Code:         "totp_required",
			TotpRequired: true,
		})
	}
	if errors.Is(err, authutil.ErrInvalidTotpCode) {
		return serverutil.NewResponse().WithStatusCode(http.StatusUnauthorized).WithData(totpInvalidResponse{
			Error: err.Error(),
			Code:  "invalid_totp_code",
		})
	}
	if errors.Is(err, authutil.ErrInvalidAuthKey) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.Unauthorized(err)
	}

	setSessionCookie(c, result.SessionToken)
	return serverutil.Ok().WithData(loginResponse{
		Token:          result.SessionToken,
		LegacyRecovery: result.LegacyRecovery,
	})
}

func (r *router) logoutUser(c *gin.Context) *serverutil.Response {
	if r.deps.Database == nil {
		return serverutil.Ok()
	}

	// End every session the request names. A browser can send a leftover
	// bearer beside its cookie, and requireAuth may have let the request in on
	// either (#2156).
	queries := r.deps.Database.Queries
	if token, ok := strings.CutPrefix(c.GetHeader("Authorization"), "Bearer "); ok && token != "" {
		_ = authutil.Logout(c.Request.Context(), queries, token)
	}
	if cookie, err := c.Cookie(sessionCookieName); err == nil && cookie != "" {
		_ = authutil.Logout(c.Request.Context(), queries, cookie)
	}

	clearSessionCookie(c)
	return serverutil.Ok().WithData(gin.H{"message": "logged out"})
}

func (r *router) listSessions(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	userID, failed := apiutil.CallerID(c)
	if failed != nil {
		return failed
	}

	// Absent under HTTP Basic auth, which has no session: nothing is current.
	sessionID, _ := ctxutil.Get[string](c, "sessionID")

	sessions, err := authutil.ListActiveSessions(c.Request.Context(), r.deps.Database.Queries, userID, sessionID)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if sessions == nil {
		sessions = []authutil.SessionInfo{}
	}
	return serverutil.Ok().WithData(gin.H{"sessions": sessions})
}

func (r *router) revokeSession(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	userID, failed := apiutil.CallerID(c)
	if failed != nil {
		return failed
	}

	sessionID := c.Param("id")
	if sessionID == "" {
		return serverutil.BadRequest(fmt.Errorf("session id is required"))
	}

	deleted, err := authutil.RevokeSession(c.Request.Context(), r.deps.Database.Queries, userID, sessionID)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if !deleted {
		return serverutil.NotFound(fmt.Errorf("session not found"))
	}
	return serverutil.Ok().WithData(gin.H{"revoked": true})
}

func (r *router) revokeAllSessions(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	userID, failed := apiutil.CallerID(c)
	if failed != nil {
		return failed
	}

	// Absent under HTTP Basic auth, which has no session to keep.
	sessionID, _ := ctxutil.Get[string](c, "sessionID")

	if err := authutil.RevokeOtherSessions(c.Request.Context(), r.deps.Database.Queries, userID, sessionID); err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(gin.H{"revoked": true})
}
