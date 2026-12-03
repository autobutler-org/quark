package v0_photos

import (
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
// @Description The Quark renders the correction from the photo itself at full size, a band of rows at a time, by the mapping POST /photos/edit/geometry/preview draws with: a keystone or four-corner perspective correction, lens distortion and vignetting, each slider from -1 to 1, and optionally a crop to the largest clean rectangle. The result finishes as POST /photos/edit does, with the same access rules: mode=replace saves it over the photo and keeps the original for revert, mode=copy writes it as a new photo. A JPEG keeps its EXIF, without the embedded thumbnail and maker note, and its color profile. The Quark saves over a JPEG or a PNG only; any other format is 422, and a copy keeps the edit as a JPEG. A geometry that changes nothing is 400.
// @Tags photos
// @Accept json
// @Produce json
// @Param body body savePhotoGeometryRequest true "The photo, how to save, and the correction"
// @Success 200 {object} savePhotoEditResponse
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 409 {object} serverutil.Response "No free name for the copy"
// @Failure 413 {object} serverutil.Response "The photo is too large to edit"
// @Failure 415 {object} serverutil.Response "The Quark cannot edit photos in this format"
// @Failure 422 {object} serverutil.Response "The Quark cannot save over this format; save it as a copy"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Failure 503 {object} serverutil.Response "Server busy, retry"
// @Security BearerAuth
// @Router /photos/edit/geometry [post]
func savePhotoGeometry(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
	var req savePhotoGeometryRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if err := req.Geometry.Validate(); err != nil {
		return serverutil.BadRequest(err)
	}
	access, view, refused := checkEditAccess(c, deps, req.Serial, req.RelPath, req.Mode, req.DestDir)
	if refused != nil {
		return refused
	}
	fsys, err := photoutil.DeviceFS(deps.VFSRegistry(), req.Serial)
	if err != nil {
		return photoEditError(err)
	}
	release, busy := acquireDecode(c, deps)
	if busy != nil {
		return busy
	}
	result, err := photogeometryutil.Save(photogeometryutil.SaveParams{
		Ctx: c.Request.Context(), FS: fsys, Bus: deps.EventBus(), Serial: req.Serial,
		Store: deps.PhotoEdits(), Path: req.RelPath, AsCopy: req.Mode == editModeCopy,
		DestDir: req.DestDir, Geometry: req.Geometry,
	})
	release()
	if err != nil {
		return photoEditError(err)
	}
	saved := accessutil.Canonical(result.Path)
	if req.Mode == editModeCopy {
		recordCopy(c, deps, access, view, req.Serial, req.RelPath, saved)
	}

	return serverutil.Ok().
		WithContentType(serverutil.ContentTypeJSON).
		WithData(savePhotoEditResponse{RelPath: saved})
}

var savePhotoGeometryRoute = serverutil.ApiRoute("POST", "/photos/edit/geometry", savePhotoGeometry)
