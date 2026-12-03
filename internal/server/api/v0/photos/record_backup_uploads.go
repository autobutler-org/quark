package v0_photos

import (
	"errors"
	"fmt"
	"time"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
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
func recordBackupUploads(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}

	var req recordBackupUploadsRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	result, err := photoutil.RecordBackupUploads(photoutil.RecordBackupUploadsParams{
		Ctx:     c.Request.Context(),
		Queries: deps.Database().Queries,
		Device: photoutil.BackupDeviceID{
			UserID:   access.Principal().UserID,
			ClientID: c.Param("id"),
			Platform: req.Platform,
		},
		Serial:   req.Serial,
		RelPaths: req.RelPaths,
		Access:   access,
		Exists:   photoutil.ExistsIn(c.Request.Context(), deps.VFSRegistry()),
		Now:      time.Now(),
	})
	if errors.Is(err, photoutil.ErrInvalidBackupDevice) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().
		WithContentType("application/json").
		WithData(recordBackupUploadsResponse{Recorded: result.Recorded})
}

var recordBackupUploadsRoute = serverutil.ApiRoute("POST", "/photos/backup-devices/:id/uploads", recordBackupUploads)
