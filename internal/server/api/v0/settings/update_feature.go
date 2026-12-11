package v0_settings

import (
	"errors"
	"fmt"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *adminRouter) updateFeature(c *gin.Context) *serverutil.Response {
	var body featureSetting
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}
	return serverutil.NotFound(errors.New("unknown feature flag"))
}
