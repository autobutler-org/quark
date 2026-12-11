package v0_photos

import (
	"errors"
	"fmt"
	"time"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// recordBackupUploads godoc
// @Summary Record the photos a device just copied to the Quark
// @Description After an upload, the device names where its photos landed, at most 1000 paths. The Quark checks each one itself: a path is recorded only when a photo is on disk there, outside the trash, and the account can read it. The answer says how many were. Recording the same path again changes nothing. The first call registers the device.
// @Tags photos
// @Accept json
// @Produce json
// @Param id path string true "The device's own id"
// @Param body body recordBackupUploadsRequest true "The platform and where the photos landed"
// @Success 200 {object} recordBackupUploadsResponse
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/backup-devices/{id}/uploads [post]
func (r *router) recordBackupUploads(c *gin.Context) *serverutil.Response {
	var req recordBackupUploadsRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := photoutil.RecordBackupUploads(photoutil.RecordBackupUploadsParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		Device: photoutil.BackupDeviceID{
			UserID:   access.Principal().UserID,
			ClientID: c.Param("id"),
			Platform: req.Platform,
		},
		Serial:   req.Serial,
		RelPaths: req.RelPaths,
		Access:   access,
		Exists:   photoutil.ExistsIn(c.Request.Context(), r.deps.VFSRegistry),
		Now:      time.Now(),
	})
	if errors.Is(err, photoutil.ErrInvalidBackupDevice) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(recordBackupUploadsResponse{Recorded: result.Recorded})
}
