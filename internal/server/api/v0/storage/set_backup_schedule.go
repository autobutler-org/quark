package v0_storage

import (
	"fmt"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *adminRouter) setBackupSchedule(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req setBackupScheduleBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}
	result, err := backup.SetSchedule(backup.SetScheduleParams{
		Ctx:           c.Request.Context(),
		Queries:       r.deps.Database.Queries,
		Registry:      r.deps.VFSRegistry,
		Queue:         r.deps.JobQueue,
		Storage:       r.deps.Storage,
		EventBus:      r.deps.EventBus,
		DeviceSerial:  req.DeviceSerial,
		Cadence:       req.Cadence,
		SourceSerials: req.SourceSerials,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result)
}
