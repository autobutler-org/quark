package v0_photos

import (
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photoadjustutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// savePhotoAdjustments godoc
// @Summary Adjust a photo's light, color, levels and curves, and save it over the photo or as a copy
// @Description The Quark renders highlights, shadows, whites, blacks, local contrast, vibrance and tint, each from -1 to 1, and levels and curves for the three channels together and for red, green and blue (a curve is 2 to 16 points from 0 to 1 whose x strictly rises), from the photo itself at full size, a band of rows at a time, by the formula POST /photos/edit/adjust/preview draws with. The result finishes as POST /photos/edit does, with the same access rules: mode=replace saves it over the photo and keeps the original for revert, mode=copy writes it as a new photo. A JPEG keeps its EXIF, without the embedded thumbnail and maker note, and its color profile. The Quark saves over a JPEG or a PNG only; any other format is 422, and a copy keeps the edit as a JPEG. Adjustments that are all 0 are 400.
// @Tags photos
// @Accept json
// @Produce json
// @Param body body savePhotoAdjustmentsRequest true "The photo, how to save, and the adjustments"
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
// @Router /photos/edit/adjust [post]
func savePhotoAdjustments(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
	var req savePhotoAdjustmentsRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if err := req.Adjustments.Validate(); err != nil {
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
	result, err := photoadjustutil.Save(photoadjustutil.SaveParams{
		Ctx: c.Request.Context(), FS: fsys, Bus: deps.EventBus(), Serial: req.Serial,
		Store: deps.PhotoEdits(), Path: req.RelPath, AsCopy: req.Mode == editModeCopy,
		DestDir: req.DestDir, Adjustments: req.Adjustments,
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

var savePhotoAdjustmentsRoute = serverutil.ApiRoute("POST", "/photos/edit/adjust", savePhotoAdjustments)
