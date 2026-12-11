package v0_photos

// cspell:ignore photoexportutil

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/photoexportutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) exportPhotos(c *gin.Context) *serverutil.Response {
	var req exportPhotosRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid export request"))
	}
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}

	if len(req.Photos) != 1 {
		view, resp := v0.LoadView(c, r.deps.Database, r.deps.PhotoUnlocks)
		if resp != nil {
			return resp
		}
		for _, photo := range req.Photos {
			if !view.Servable(photo.Serial, photo.RelPath) {
				return serverutil.NotFound(v0.ErrPhotoNotFound)
			}
		}
		result, err := photoexportutil.StartExport(photoexportutil.StartExportParams{
			Ctx: c.Request.Context(), Queue: r.deps.JobQueue, Access: access,
			Photos: req.Photos, Options: req.Options, Folder: req.Folder,
		})
		if err != nil {
			return photoExportError(err)
		}
		return serverutil.Accepted().WithData(exportPhotosResponse{JobID: result.JobID})
	}

	photo := req.Photos[0]
	view, resp := r.servableView(c, photo.Serial, photo.RelPath)
	if resp != nil {
		return resp
	}
	release, busy := r.acquireDecode(c)
	if busy != nil {
		return busy
	}
	result, err := photoexportutil.ExportPhoto(photoexportutil.ExportPhotoParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, Registry: r.deps.VFSRegistry, EventBus: r.deps.EventBus,
		Access: access, Photo: photo, Options: req.Options, Folder: req.Folder,
	})
	release()
	if err != nil {
		return photoExportError(err)
	}
	r.carryMarks(c, view, photo.Serial, photo.RelPath, result.Serial, result.RelPath)
	return serverutil.Ok().WithData(exportPhotosResponse{Serial: result.Serial, RelPath: result.RelPath})
}
