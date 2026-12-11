package v0_storage

import (
	"errors"
	"fmt"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/deviceutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *adminRouter) startSnapshotBackup(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	var req struct {
		// "" is built-in storage, so the field is not binding:"required".
		TargetDeviceSerial string   `json:"targetDeviceSerial"`
		SourceSerials      []string `json:"sourceSerials"`
		AcknowledgeHealth  bool     `json:"acknowledgeHealth"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}

	// A target that does not hold the role keeps the role error. A Replace soon
	// target that does is refused until acknowledgeHealth is set.
	if role, err := r.deps.Database.Queries.GetDeviceRole(c.Request.Context(), req.TargetDeviceSerial); err == nil && role == "snapshot-backup" {
		if err := deviceutil.RefuseReplaceSoonTarget(deviceutil.BackupHealthParams{
			Ctx:               c.Request.Context(),
			Storage:           r.deps.Storage,
			Serial:            req.TargetDeviceSerial,
			AcknowledgeHealth: req.AcknowledgeHealth,
		}); err != nil {
			return serverutil.ErrorResponse(err)
		}
	}
	result, err := backup.StartSnapshotBackup(backup.StartSnapshotBackupParams{
		Ctx:                c.Request.Context(),
		Queries:            r.deps.Database.Queries,
		Registry:           r.deps.VFSRegistry,
		Queue:              r.deps.JobQueue,
		UserID:             v0.OptionalCallerID(c),
		TargetDeviceSerial: req.TargetDeviceSerial,
		SourceSerials:      req.SourceSerials,
		Storage:            r.deps.Storage,
	})
	var inProgress *backup.BackupInProgressError
	switch {
	case errors.As(err, &inProgress):
		return serverutil.Conflict(err)
	case errors.Is(err, backup.ErrTargetRoleRequired),
		errors.Is(err, backup.ErrTargetNotManaged),
		errors.Is(err, backup.ErrSourceNotDataDrive):
		return serverutil.BadRequest(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}

	return serverutil.Accepted().WithData(gin.H{
		"jobId": result.JobID,
	})
}
