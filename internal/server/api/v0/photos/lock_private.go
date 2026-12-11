package v0_photos

import (
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) lockPrivate(c *gin.Context) *serverutil.Response {
	sessionID, _ := ctxutil.Get[string](c, "sessionID")
	r.deps.PhotoUnlocks.Lock(sessionID)
	return serverutil.Ok().WithData(privateStatusResponse{})
}
