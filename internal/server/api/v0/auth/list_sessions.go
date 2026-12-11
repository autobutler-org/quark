package v0_auth

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// listSessions godoc
// @Summary List active sessions
// @Description Returns all non-expired sessions for the authenticated user. Each session is identified by the SHA-256 hash of its token — pass this ID to DELETE /auth/sessions/{id} to revoke a specific session. The session the request was authenticated with has current=true.
// @Tags auth
// @Produce json
// @Success 200 {object} object{sessions=[]authutil.SessionInfo}
// @Failure 401 {object} serverutil.Response
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /auth/sessions [get]
func (r *router) listSessions(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	userID, failed := v0.CallerID(c)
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
