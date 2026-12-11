package v0_settings

import (
	"fmt"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *adminRouter) updateAccessRequests(c *gin.Context) *serverutil.Response {
	var body accessRequestsSetting
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}
	if err := r.deps.Settings.SetAccessRequestsEnabled(*body.Enabled); err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(body)
}
