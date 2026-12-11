package v0_photos

import (
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/photoadjustutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

func (r *router) savePhotoAdjustments(c *gin.Context) *serverutil.Response {
	var req savePhotoAdjustmentsRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if err := req.Adjustments.Validate(); err != nil {
		return serverutil.BadRequest(err)
	}
	access, view, refused := r.checkEditAccess(c, req.Serial, req.RelPath, req.Mode, req.DestDir)
	if refused != nil {
		return refused
	}
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, req.Serial)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	release, busy := r.acquireDecode(c)
	if busy != nil {
		return busy
	}
	result, err := photoadjustutil.Save(photoadjustutil.SaveParams{
		Ctx: c.Request.Context(), FS: fsys, Bus: r.deps.EventBus, Serial: req.Serial,
		Store: r.deps.PhotoEdits, Path: req.RelPath, AsCopy: req.Mode == editModeCopy,
		DestDir: req.DestDir, Adjustments: req.Adjustments,
	})
	release()
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	saved := accessutil.Canonical(result.Path)
	if req.Mode == editModeCopy {
		r.recordCopy(c, access, view, req.Serial, req.RelPath, saved)
	}

	return serverutil.Ok().WithData(savePhotoEditResponse{RelPath: saved})
}
