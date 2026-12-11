package v0_settings

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *adminRouter) disableRemoteAccess(c *gin.Context) *serverutil.Response {
	if err := r.deps.Remote.Disable(); err != nil {
		return serverutil.InternalServerError(err)
	}
	if err := r.deps.Settings.SetRemoteAccess(false); err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(remoteAccessResponse(r.deps.Remote, false))
}
