package v0_photos

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// listBackupDevices godoc
// @Summary List the devices the account copies photos from
// @Description For each phone or computer the signed-in account has copied photos from, or that has checked in: how many of its photos are on the Quark, when it last copied one, the latest capture date among them, and what the device last said its own photo library held. A device that cannot read its library has no library. The Quark compares nothing: the reader decides whether a device is behind.
// @Tags photos
// @Produce json
// @Success 200 {object} listBackupDevicesResponse
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/backup-devices [get]
func (r *router) listBackupDevices(c *gin.Context) *serverutil.Response {
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := photoutil.ListBackupDevices(photoutil.ListBackupDevicesParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  access.Principal().UserID,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	devices := make([]backupDevice, 0, len(result.Devices))
	for _, d := range result.Devices {
		device := backupDevice{
			ID:            d.ClientID,
			Platform:      d.Platform,
			PhotoCount:    d.PhotoCount,
			LastUploadAt:  d.LastUploadAt,
			NewestTakenAt: d.NewestTakenAt,
		}
		if d.Library != nil {
			device.Library = &backupLibrary{
				Count:     d.Library.Count,
				NewestAt:  d.Library.NewestAt,
				CheckedAt: &d.Library.CheckedAt,
			}
		}
		devices = append(devices, device)
	}
	return serverutil.Ok().WithData(listBackupDevicesResponse{Devices: devices})
}
