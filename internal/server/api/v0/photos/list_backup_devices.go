package v0_photos

import (
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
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
func listBackupDevices(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	result, err := photoutil.ListBackupDevices(photoutil.ListBackupDevicesParams{
		Ctx:     c.Request.Context(),
		Queries: deps.Database().Queries,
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
	return serverutil.Ok().
		WithContentType("application/json").
		WithData(listBackupDevicesResponse{Devices: devices})
}

var listBackupDevicesRoute = serverutil.ApiRoute("GET", "/photos/backup-devices", listBackupDevices)
