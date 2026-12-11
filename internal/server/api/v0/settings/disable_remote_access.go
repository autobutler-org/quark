package v0_settings

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// disableRemoteAccess godoc
// @Summary Disable remote access
// @Description Logs the Tailscale tsnet node out and stops it. Its state, with the machine key, is kept, so re-enabling rejoins as the same node with the same IP. Admin only.
// @Tags settings
// @Produce json
// @Success 200 {object} RemoteAccessResponse
// @Failure 403 {object} serverutil.Response "Forbidden"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /settings/remote-access [delete]
func (r *adminRouter) disableRemoteAccess(c *gin.Context) *serverutil.Response {
	if err := r.deps.Remote.Disable(); err != nil {
		return serverutil.InternalServerError(err)
	}
	if err := r.deps.Settings.SetRemoteAccess(false); err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(remoteAccessResponse(r.deps.Remote, false))
}
