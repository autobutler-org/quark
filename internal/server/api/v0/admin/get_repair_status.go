package v0_admin

import (
	"github.com/autobutler-org/quark/pkg/util/repairutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) getRepairStatus(_ *gin.Context) *serverutil.Response {
	result, err := repairutil.GetStatus(repairutil.GetStatusParams{System: r.deps.RepairSystem})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(repairStatusResponse{
		Available: result.Available,
		Reason:    string(result.Reason),
	})
}
