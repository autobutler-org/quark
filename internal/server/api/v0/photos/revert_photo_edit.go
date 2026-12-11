package v0_photos

import (
	"fmt"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

func (r *router) revertPhotoEdit(c *gin.Context) *serverutil.Response {
	var req revertPhotoEditRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := v0.CheckAccess(access, req.Serial, req.RelPath, accessutil.Write, v0.ErrPhotoNotFound); resp != nil {
		return resp
	}
	if _, resp := r.servableView(c, req.Serial, req.RelPath); resp != nil {
		return resp
	}

	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, req.Serial)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	if _, err := r.deps.PhotoEdits.Revert(photoeditutil.RevertParams{
		Ctx: c.Request.Context(), FS: fsys, Bus: r.deps.EventBus, Serial: req.Serial, Path: req.RelPath,
	}); err != nil {
		return serverutil.ErrorResponse(err)
	}

	return serverutil.Ok()
}
