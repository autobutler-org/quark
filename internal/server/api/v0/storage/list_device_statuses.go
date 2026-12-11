package v0_storage

import (
	"github.com/autobutler-org/quark/pkg/util/deviceutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) listDeviceStatuses(c *gin.Context) *serverutil.Response {
	result, err := deviceutil.ListStatuses(deviceutil.ListStatusesParams{
		Ctx:      c.Request.Context(),
		Storage:  r.deps.Storage,
		Database: r.deps.Database,
		Registry: r.deps.VFSRegistry,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	return serverutil.Ok().WithData(gin.H{
		"devices": result.Statuses,
		"count":   len(result.Statuses),
	})
}
