package v0_photos

import (
	"fmt"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photogeometryutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// savePhotoGeometry godoc
// @Summary Correct a photo's perspective and lens, and save it over the photo or as a copy
// @Description The Quark renders the correction from the photo itself: a keystone or four-corner perspective correction, lens distortion and vignetting, and optionally a crop to the largest clean rectangle. A JPEG keeps its EXIF and color profile. With mode=replace the result takes the photo's place, as POST /photos/edit does, and the original is kept for POST /photos/edit/revert; only a JPEG or PNG can be saved over, and any other format is 422, which a client answers by offering the copy. With mode=copy it is written as a new file beside the photo or in destDir. A photo the Quark cannot decode, such as a HEIC, is 415.
// @Tags photos
// @Accept json
// @Produce json
// @Param body body savePhotoGeometryRequest true "The photo, how to finish, and the correction"
// @Success 200 {object} savePhotoEditResponse
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 409 {object} serverutil.Response "No free name for the copy"
// @Failure 413 {object} serverutil.Response "The photo is too large to decode"
// @Failure 415 {object} serverutil.Response "The Quark cannot decode the photo"
// @Failure 422 {object} serverutil.Response "The photo's format cannot be saved over; save it as a copy"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/edit/geometry [post]
func savePhotoGeometry(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
	var req savePhotoGeometryRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}
	if !req.Mode.valid() {
		return serverutil.BadRequest(errEditMode)
	}
	if err := req.Geometry.Validate(); err != nil {
		return serverutil.BadRequest(err)
	}
	access, denied := checkEditAccess(c, deps, req.Serial, req.RelPath, req.Mode, req.DestDir)
	if denied != nil {
		return denied
	}

	fsys, err := photoutil.DeviceFS(deps.VFSRegistry(), req.Serial)
	if err != nil {
		return photoEditError(err)
	}
	asCopy := req.Mode == editModeCopy
	result, err := photogeometryutil.Save(photogeometryutil.SaveParams{
		Ctx: c.Request.Context(), FS: fsys, Bus: deps.EventBus(), Serial: req.Serial,
		Store: deps.PhotoEdits(), Path: accessutil.Canonical(req.RelPath),
		AsCopy: asCopy, DestDir: req.DestDir, Geometry: req.Geometry,
	})
	if err != nil {
		return photoEditError(err)
	}
	if asCopy {
		accessutil.RecordOwner(c.Request.Context(), deps.Database(), access, req.Serial, result.Path)
	}
	return serverutil.Ok().
		WithContentType(serverutil.ContentTypeJSON).
		WithData(savePhotoEditResponse{RelPath: result.Path})
}

var savePhotoGeometryRoute = serverutil.ApiRoute("POST", "/photos/edit/geometry", savePhotoGeometry)
