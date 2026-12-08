package v0_settings

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/gin-gonic/gin"
)

// getRemoteAccess godoc
// @Summary Get remote access status
// @Description Returns whether remote access is on, which requires that setup enrolled this Quark, whether setup is still required, whether the Tailscale node has actually joined the tailnet, its remote URL once it has, the last start failure, and, once the Quark has enrolled, its household and node name for support. The household token is never returned
// @Tags settings
// @Produce json
// @Success 200 {object} RemoteAccessResponse
// @Security BearerAuth
// @Router /settings/remote-access [get]
func getRemoteAccess(c *gin.Context) *serverutil.Response {
	return serverutil.Ok().WithData(remoteAccessResponse(settingsutil.GetRemoteAccess()))
}

var getRemoteAccessRoute = serverutil.ApiRoute("GET", "/settings/remote-access", getRemoteAccess)
