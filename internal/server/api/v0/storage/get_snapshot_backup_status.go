package v0_storage

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) getSnapshotBackupStatus(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	result, err := backup.GetSnapshotBackupStatus(backup.GetSnapshotBackupStatusParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		JobID:   c.Param("jobId"),
	})
	if errors.Is(err, backup.ErrBackupJobNotFound) {
		return serverutil.NotFound(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result.Job)
}
