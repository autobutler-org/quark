package v0_trash

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/trashutil"
	"github.com/gin-gonic/gin"
)

func (r *router) listTrashPhotos(c *gin.Context) *serverutil.Response {
	access, view, resp := v0.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	serial := c.Query("serial")

	device := r.trashDevice(c, serial)
	listed, err := trashutil.List(trashutil.ListParams{Device: device})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	visible := accessutil.VisibleTrash(accessutil.VisibleTrashParams{
		Access:       access,
		DeviceSerial: serial,
		Items:        listed.Items,
	})
	result, err := trashutil.ListPhotos(trashutil.ListPhotosParams{
		Device:     device,
		Items:      visible.Items,
		Visibility: view,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(listTrashPhotosResponse{
		RetentionDays: storageutil.TrashRetentionDays,
		Photos:        result.Photos,
	})
}
