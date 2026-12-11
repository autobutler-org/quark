package v0_trash

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/trashutil"
	"github.com/gin-gonic/gin"
)

// listTrash godoc
// @Summary List the trash
// @Description Lists a device's trashed items, most recently trashed first, with how many days anything stays before the hourly purge deletes it. A non-admin sees what they trashed and what was trashed from a place they can read.
// @Tags trash
// @Produce json
// @Param serial query string false "Device serial; empty for internal storage"
// @Success 200 {object} listTrashResponse
// @Failure 404 {object} serverutil.Response "Unknown device"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /trash [get]
func (r *router) listTrash(c *gin.Context) *serverutil.Response {
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	serial := c.Query("serial")

	result, err := trashutil.List(trashutil.ListParams{Device: r.trashDevice(c, serial)})
	if err != nil {
		return trashError(err)
	}
	visible := accessutil.VisibleTrash(accessutil.VisibleTrashParams{
		Access:       access,
		DeviceSerial: serial,
		Items:        result.Items,
	})
	return serverutil.Ok().WithData(listTrashResponse{
		RetentionDays: storageutil.TrashRetentionDays,
		Items:         visible.Items,
	})
}
