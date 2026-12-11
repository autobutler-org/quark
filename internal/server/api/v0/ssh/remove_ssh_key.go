package v0_ssh

import (
	"errors"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sshutil"

	"github.com/gin-gonic/gin"
)

func (r *router) removeSSHKey(c *gin.Context) *serverutil.Response {
	fingerprint := c.Query("fingerprint")
	if fingerprint == "" {
		return serverutil.BadRequest(errors.New("fingerprint is required"))
	}
	if _, err := sshutil.RemoveKey(sshutil.RemoveKeyParams{System: r.deps.SSHSystem, Fingerprint: fingerprint}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok()
}
