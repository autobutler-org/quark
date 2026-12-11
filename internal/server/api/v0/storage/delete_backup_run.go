package v0_storage

import (
	"fmt"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *adminRouter) deleteBackupRun(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req deleteBackupRunBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}
	result, err := backup.DeleteRun(backup.DeleteRunParams{
		Ctx:          c.Request.Context(),
		Queries:      r.deps.Database.Queries,
		Registry:     r.deps.VFSRegistry,
		EventBus:     r.deps.EventBus,
		DeviceSerial: req.DeviceSerial,
		Run:          req.Run,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result)
}
