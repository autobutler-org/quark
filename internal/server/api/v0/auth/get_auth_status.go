package v0_auth

import (
	"log/slog"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/avatarutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"

	"github.com/gin-gonic/gin"
)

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
