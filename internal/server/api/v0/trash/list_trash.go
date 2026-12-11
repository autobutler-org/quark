package v0_trash

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/trashutil"
	"github.com/gin-gonic/gin"
)

func (r *router) listTrash(c *gin.Context) *serverutil.Response {
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	serial := c.Query("serial")

	result, err := trashutil.List(trashutil.ListParams{Device: r.trashDevice(c, serial)})
	if err != nil {
		return serverutil.ErrorResponse(err)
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
