package v0_ssh

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sshutil"

	"github.com/gin-gonic/gin"
)

func (r *router) getSSHStatus(c *gin.Context) *serverutil.Response {
	result, err := sshutil.GetStatus(c.Request.Context(), sshutil.GetStatusParams{System: r.deps.SSHSystem})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	keys := result.Keys
	if keys == nil {
		keys = []sshutil.Key{}
	}
	return serverutil.Ok().WithData(sshStatusResponse{
		Available: result.Available,
		Reason:    string(result.Reason),
		Enabled:   result.Enabled,
		Keys:      keys,
	})
}
