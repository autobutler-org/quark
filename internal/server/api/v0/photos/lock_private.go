package v0_photos

import (
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// lockPrivate godoc
// @Summary Close the private photo collection
// @Description Locks the caller's private collection on this session now, before its 10 minutes are up (#3499). Locking one that is already locked is not an error.
// @Tags photos
// @Produce json
// @Success 200 {object} privateStatusResponse
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/private/lock [post]
func (r *router) lockPrivate(c *gin.Context) *serverutil.Response {
	sessionID, _ := ctxutil.Get[string](c, "sessionID")
	r.deps.PhotoUnlocks.Lock(sessionID)
	return serverutil.Ok().WithData(privateStatusResponse{})
}
