package v0_storage

import (
	"errors"

	"github.com/autobutler-org/quark/pkg/util/deviceutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *adminRouter) disableUsbStorageDevice(c *gin.Context) *serverutil.Response {
	serial := c.Param("serial")
	if serial == "" {
		return serverutil.BadRequest(errors.New("`serial` path parameter is required"))
	}

	if _, err := deviceutil.Disable(deviceutil.DisableParams{
		Storage: r.deps.Storage,
		Serial:  serial,
	}); err != nil {
		return serverutil.ErrorResponse(err)
	}

	return serverutil.Ok().WithData(gin.H{
		"message": "USB storage device unmounted successfully",
	})
}
