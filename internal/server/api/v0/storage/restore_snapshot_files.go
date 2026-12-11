package v0_storage

import (
	"errors"
	"fmt"
	"io/fs"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *adminRouter) restoreSnapshotFiles(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req restoreSnapshotFilesBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	result, err := backup.StartRestoreFiles(backup.StartRestoreFilesParams{
		Ctx:              c.Request.Context(),
		Queries:          r.deps.Database.Queries,
		Registry:         r.deps.VFSRegistry,
		Queue:            r.deps.JobQueue,
		UserID:           v0.OptionalCallerID(c),
		BackupSerial:     req.DeviceSerial,
		MissingToBuiltIn: req.MissingToBuiltIn,
		Run:              req.Run,
		Storage:          r.deps.Storage,
	})
	var notFound *fileutil.NotFoundError
	switch {
	case errors.Is(err, backup.ErrRestoreRoleRequired):
		return serverutil.BadRequest(err)
	case errors.As(err, &notFound), errors.Is(err, fs.ErrNotExist), errors.Is(err, backup.ErrNoSnapshot),
		errors.Is(err, backup.ErrRunNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, backup.ErrRestoreDevicesMissing):
		return serverutil.Conflict(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	return serverutil.Accepted().WithData(result)
}
