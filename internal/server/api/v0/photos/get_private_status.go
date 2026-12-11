package v0_photos

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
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
func (r *router) getPrivateStatus(c *gin.Context) *serverutil.Response {
	sessionID, _ := ctxutil.Get[string](c, "sessionID")
	return serverutil.Ok().WithData(privateStatus(r.deps.PhotoUnlocks.ExpiresAt(sessionID, v0.OptionalCallerID(c))))
}
