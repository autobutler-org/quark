package v0_photos

import (
	"errors"
	"net/http"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/photoretouchutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// maxRetouchRequestBytes bounds the JSON body of POST /photos/edit/retouch.
// 64 freehand regions of 2,048 points each serialize to roughly 6.3 MiB, so
// 8 MiB holds any valid edit while stopping unbounded payloads.
const maxRetouchRequestBytes = 8 << 20

func (r *router) savePhotoRetouch(c *gin.Context) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxRetouchRequestBytes)
	var req savePhotoRetouchRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		if _, tooLarge := errors.AsType[*http.MaxBytesError](err); tooLarge {
			return serverutil.NewResponse().WithStatusCode(http.StatusRequestEntityTooLarge).WithError(errBodyTooLarge)
		}
		return serverutil.BadRequest(err)
	}
	retouch := req.Retouch.toRetouch()
	if err := retouch.Validate(); err != nil {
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
	result, err := photoretouchutil.Save(photoretouchutil.SaveParams{
		Ctx: c.Request.Context(), FS: fsys, Bus: r.deps.EventBus, Serial: req.Serial,
		Store: r.deps.PhotoEdits, Path: req.RelPath, AsCopy: req.Mode == editModeCopy,
		DestDir: req.DestDir, Retouch: retouch,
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
