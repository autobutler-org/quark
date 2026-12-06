package v0_photos

import (
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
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
func lockPrivate(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
	sessionID, _ := ctxutil.Get[string](c, "sessionID")
	deps.PhotoUnlocks().Lock(sessionID)
	return serverutil.Ok().WithContentType(serverutil.ContentTypeJSON).WithData(privateStatusResponse{})
}

var lockPrivateRoute = serverutil.ApiRoute("POST", "/photos/private/lock", lockPrivate)
