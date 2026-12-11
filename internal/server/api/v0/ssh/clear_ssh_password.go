package v0_ssh

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sshutil"

	"github.com/gin-gonic/gin"
)

func (r *router) clearSSHPassword(c *gin.Context) *serverutil.Response {
	if _, err := sshutil.ClearPassword(c.Request.Context(), sshutil.ClearPasswordParams{System: r.deps.SSHSystem}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok()
}
