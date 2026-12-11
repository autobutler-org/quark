package v0_storage

import (
	"errors"
	"fmt"

	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *adminRouter) verifySnapshotBackup(c *gin.Context) *serverutil.Response {
	var req verifySnapshotBackupBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	result, err := backup.VerifyBackup(backup.VerifyBackupParams{
		Ctx:          c.Request.Context(),
		Registry:     r.deps.VFSRegistry,
		DeviceSerial: req.DeviceSerial,
		Full:         req.Full,
		Run:          req.Run,
	})
	var notFound *fileutil.NotFoundError
	switch {
	case errors.As(err, &notFound), errors.Is(err, backup.ErrRunNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, backup.ErrNoManifest):
		return serverutil.BadRequest(err)
	case err != nil:
		return serverutil.BadRequest(fmt.Errorf("verify failed: %w", err))
	}

	return serverutil.Ok().WithData(result)
}
