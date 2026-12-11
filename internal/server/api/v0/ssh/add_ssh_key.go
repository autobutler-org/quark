package v0_ssh

import (
	"net/http"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sshutil"

	"github.com/gin-gonic/gin"
)

func (r *router) addSSHKey(c *gin.Context) *serverutil.Response {
	var req addSSHKeyBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	result, err := sshutil.AddKey(sshutil.AddKeyParams{System: r.deps.SSHSystem, Key: req.Key})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithStatusCode(http.StatusCreated).WithData(result.Key)
}
