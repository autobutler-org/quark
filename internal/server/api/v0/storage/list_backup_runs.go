package v0_storage

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *adminRouter) listBackupRuns(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	result, err := backup.ListDriveRuns(backup.ListDriveRunsParams{
		Ctx:          c.Request.Context(),
		Queries:      r.deps.Database.Queries,
		Registry:     r.deps.VFSRegistry,
		DeviceSerial: c.Query("deviceSerial"),
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result)
}
