package v0_photos

import (
	"fmt"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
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
func revertPhotoEdit(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}

	var req revertPhotoEditRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	check := access.Check(req.Serial, req.RelPath, accessutil.Write)
	if !check.Readable {
		return serverutil.NotFound(errNoAccess)
	}
	if !check.Allowed {
		return serverutil.Forbidden(errReadOnly)
	}
	if _, resp := servableView(c, deps, req.Serial, req.RelPath); resp != nil {
		return resp
	}

	fsys, err := photoutil.DeviceFS(deps.VFSRegistry(), req.Serial)
	if err != nil {
		return photoEditError(err)
	}
	if _, err := deps.PhotoEdits().Revert(photoeditutil.RevertParams{
		Ctx: c.Request.Context(), FS: fsys, Bus: deps.EventBus(), Serial: req.Serial, Path: req.RelPath,
	}); err != nil {
		return photoEditError(err)
	}

	return serverutil.Ok()
}

var revertPhotoEditRoute = serverutil.ApiRoute("POST", "/photos/edit/revert", revertPhotoEdit)
