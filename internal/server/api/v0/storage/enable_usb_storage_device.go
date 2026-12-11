package v0_storage

import (
	"errors"

	"github.com/autobutler-org/quark/pkg/util/deviceutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *adminRouter) enableUsbStorageDevice(c *gin.Context) *serverutil.Response {
	serial := c.Param("serial")
	if serial == "" {
		return serverutil.BadRequest(errors.New("`serial` path parameter is required"))
	}

	result, err := deviceutil.Enable(deviceutil.EnableParams{
		Storage: r.deps.Storage,
		Serial:  serial,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}

	return serverutil.Ok().WithData(gin.H{
		"message":    "USB storage device mounted successfully",
		"mount_path": result.MountPath,
		"data_dir":   result.FilesDir,
	})
}
