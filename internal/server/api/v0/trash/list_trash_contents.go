package v0_trash

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/trashutil"
	"github.com/gin-gonic/gin"
)

// listTrashContents godoc
// @Summary List a folder in the trash
// @Description Lists what a trashed folder, or a folder inside one, holds, sorted by name. Each entry's path is relative to the trashed item and can be passed back here, to restore, or to delete. Also returns where the folder would be restored to and when the trashed item expires. A trashed item the caller cannot see is not found.
// @Tags trash
// @Produce json
// @Param serial query string false "Device serial; empty for internal storage"
// @Param trashName query string true "The trashed item"
// @Param path query string false "Path inside the trashed item; empty for the item itself"
// @Success 200 {object} listTrashContentsResponse
// @Failure 400 {object} serverutil.Response "Malformed trash name or path, or not a folder"
// @Failure 404 {object} serverutil.Response "Unknown device, trash name or path"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /trash/contents [get]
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
		return trashError(err)
	}
	if !access.CanSeeTrash(serial, trashName, recorded.Entry.OriginalPath, recorded.Entry.TrashedBy) {
		return serverutil.NotFound(storageutil.ErrTrashItemNotFound)
	}

	result, err := trashutil.ListContents(trashutil.ListContentsParams{
		Device: device,
		Ref:    storageutil.TrashRef{TrashName: trashName, Path: c.Query("path")},
	})
	if err != nil {
		return trashError(err)
	}
	return serverutil.Ok().WithData(listTrashContentsResponse{
		Items:        result.Contents.Items,
		OriginalPath: result.Contents.OriginalPath,
		ExpiresAt:    result.Contents.ExpiresAt,
	})
}
