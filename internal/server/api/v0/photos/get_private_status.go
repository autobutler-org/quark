package v0_photos

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) getPrivateStatus(c *gin.Context) *serverutil.Response {
	sessionID, _ := ctxutil.Get[string](c, "sessionID")
	return serverutil.Ok().WithData(privateStatus(r.deps.PhotoUnlocks.ExpiresAt(sessionID, v0.OptionalCallerID(c))))
}
