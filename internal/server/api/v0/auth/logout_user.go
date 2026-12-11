package v0_auth

import (
	"strings"

	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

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
