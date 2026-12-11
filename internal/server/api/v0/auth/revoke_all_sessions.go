package v0_auth

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// revokeAllSessions godoc
// @Summary Revoke all other sessions (sign out everywhere else)
// @Description Deletes every session of the authenticated user except the one the request was authenticated with. A request authenticated without a session (HTTP Basic) has none to keep, so every session is deleted.
// @Tags auth
// @Produce json
// @Success 200 {object} object{revoked=bool}
// @Failure 401 {object} serverutil.Response
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /auth/sessions [delete]
func (r *router) revokeAllSessions(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	userID, failed := v0.CallerID(c)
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
