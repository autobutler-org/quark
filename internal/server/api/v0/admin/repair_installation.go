package v0_admin

import (
	"errors"

	"github.com/autobutler-org/quark/pkg/util/repairutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/updateutil"

	"github.com/gin-gonic/gin"
)

func (r *router) repairInstallation(_ *gin.Context) *serverutil.Response {
	if _, err := repairutil.Repair(repairutil.RepairParams{System: r.deps.RepairSystem}); err != nil {
		if errors.Is(err, repairutil.ErrUnavailable) || errors.Is(err, updateutil.ErrUpdateInProgress) {
			return serverutil.Conflict(err)
		}
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok()
}
