package v0_photos

import (
	"fmt"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// revertPhotoEdit godoc
// @Summary Revert a photo to its original
// @Description Puts back, byte for byte, the file a photo held before the first edit saved over it, and drops the kept copy. The photo keeps its path, albums and favorite. Needs write access on the photo.
// @Tags photos
// @Accept json
// @Produce json
// @Param body body revertPhotoEditRequest true "The photo to revert"
// @Success 200 {object} serverutil.Response
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 409 {object} serverutil.Response "The photo has no original to revert to"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/edit/revert [post]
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

	fsys, err := photoutil.DeviceFS(r.deps.VFSRegistry, req.Serial)
	if err != nil {
		return photoEditError(err)
	}
	if _, err := r.deps.PhotoEdits.Revert(photoeditutil.RevertParams{
		Ctx: c.Request.Context(), FS: fsys, Bus: r.deps.EventBus, Serial: req.Serial, Path: req.RelPath,
	}); err != nil {
		return photoEditError(err)
	}

	return serverutil.Ok()
}
