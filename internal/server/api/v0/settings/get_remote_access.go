package v0_settings

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) getRemoteAccess(c *gin.Context) *serverutil.Response {
	return serverutil.Ok().WithData(remoteAccessResponse(r.deps.Remote, r.deps.Settings.GetRemoteAccess()))
}
