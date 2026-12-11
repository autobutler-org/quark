package v0_ssh

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sshutil"

	"github.com/gin-gonic/gin"
)

func (r *router) setSSHEnabled(c *gin.Context) *serverutil.Response {
	var req setSSHEnabledBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if _, err := sshutil.SetEnabled(c.Request.Context(), sshutil.SetEnabledParams{System: r.deps.SSHSystem, Enabled: *req.Enabled}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok()
}
