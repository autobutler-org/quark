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

// reportBackupLibrary godoc
// @Summary Report what a device's own photo library holds
// @Description A device says how many photos its library holds and when the newest was made, so the account can see whether it has photos the Quark does not. A device that cannot read its library sends no library, which clears what it said before. The first report registers the device. The id is one the app makes up and keeps on the device: 8 to 64 letters, digits, hyphens or underscores.
// @Tags photos
// @Accept json
// @Produce json
// @Param id path string true "The device's own id"
// @Param body body reportBackupLibraryRequest true "The platform and the library"
// @Success 204 {object} serverutil.Response "No Content"
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/backup-devices/{id} [put]
func reportBackupLibrary(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}

	var req reportBackupLibraryRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	var library *photoutil.BackupLibrary
	if req.Library != nil {
		library = &photoutil.BackupLibrary{Count: req.Library.Count, NewestAt: req.Library.NewestAt}
	}
	_, err = photoutil.ReportBackupLibrary(photoutil.ReportBackupLibraryParams{
		Ctx:     c.Request.Context(),
		Queries: deps.Database().Queries,
		Device: photoutil.BackupDeviceID{
			UserID:   access.Principal().UserID,
			ClientID: c.Param("id"),
			Platform: req.Platform,
		},
		Library: library,
		Now:     time.Now(),
	})
	if errors.Is(err, photoutil.ErrInvalidBackupDevice) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithStatusCode(204)
}

var reportBackupLibraryRoute = serverutil.ApiRoute("PUT", "/photos/backup-devices/:id", reportBackupLibrary)
