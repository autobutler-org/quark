package v0_ssh

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sshutil"

	"github.com/gin-gonic/gin"
)

func (r *router) setSSHPassword(c *gin.Context) *serverutil.Response {
	var req setSSHPasswordBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if _, err := sshutil.SetPassword(c.Request.Context(), sshutil.SetPasswordParams{System: r.deps.SSHSystem, Password: req.Password}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok()
}
