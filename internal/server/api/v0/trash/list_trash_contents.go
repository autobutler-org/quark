package v0_trash

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/trashutil"
	"github.com/gin-gonic/gin"
)

func (r *router) listTrashContents(c *gin.Context) *serverutil.Response {
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	serial := c.Query("serial")
	trashName := c.Query("trashName")

	device := r.trashDevice(c, serial)
	recorded, err := trashutil.ReadEntry(trashutil.ReadEntryParams{Device: device, TrashName: trashName})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	if !access.CanSeeTrash(serial, trashName, recorded.Entry.OriginalPath, recorded.Entry.TrashedBy) {
		return serverutil.NotFound(storageutil.ErrTrashItemNotFound)
	}

	result, err := trashutil.ListContents(trashutil.ListContentsParams{
		Device: device,
		Ref:    storageutil.TrashRef{TrashName: trashName, Path: c.Query("path")},
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(listTrashContentsResponse{
		Items:        result.Contents.Items,
		OriginalPath: result.Contents.OriginalPath,
		ExpiresAt:    result.Contents.ExpiresAt,
	})
}
