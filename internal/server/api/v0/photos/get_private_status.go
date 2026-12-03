package v0_photos

import (
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// getPrivateStatus godoc
// @Summary Whether the private photo collection is open
// @Description Reports whether the caller's private collection is unlocked on this session, and until when (#3499). It is locked on every other session, and after a restart.
// @Tags photos
// @Produce json
// @Success 200 {object} privateStatusResponse
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/private [get]
func getPrivateStatus(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	sessionID, _ := ctxutil.Get[string](c, "sessionID")
	return serverutil.Ok().WithContentType(serverutil.ContentTypeJSON).
		WithData(privateStatus(deps.PhotoUnlocks().ExpiresAt(sessionID, principal.UserID)))
}

var getPrivateStatusRoute = serverutil.ApiRoute("GET", "/photos/private", getPrivateStatus)
