package v0_photos

import (
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photoretouchutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// savePhotoRetouch godoc
// @Summary Blur or pixelate regions of a photo, and save it over the photo or as a copy
// @Description The Quark renders the edit from the photo itself, at full size: each region, a rectangle, an ellipse or a freehand shape in fractions of the upright photo, is blurred or pixelated in order, never weaker than a floor that keeps what it hides unreadable. The result finishes as POST /photos/edit does, with the same access rules: mode=replace saves it over the photo and keeps the original for revert, mode=copy writes it as a new photo. A JPEG keeps its EXIF, without the embedded thumbnail and maker note, and its color profile. The Quark saves over a JPEG or a PNG only; any other format is 422, and a copy keeps the edit as a JPEG.
// @Tags photos
// @Accept json
// @Produce json
// @Param body body savePhotoRetouchRequest true "The photo, how to save, and the regions"
// @Success 200 {object} savePhotoEditResponse
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 409 {object} serverutil.Response "No free name for the copy"
// @Failure 413 {object} serverutil.Response "The photo is too large to edit"
// @Failure 415 {object} serverutil.Response "The Quark cannot edit photos in this format"
// @Failure 422 {object} serverutil.Response "The Quark cannot save over this format; save it as a copy"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/edit/retouch [post]
func savePhotoRetouch(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
	var req savePhotoRetouchRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	retouch := req.Retouch.toRetouch()
	if err := retouch.Validate(); err != nil {
		return serverutil.BadRequest(err)
	}
	access, refused := checkEditAccess(c, deps, req.RelPath, req.Serial, req.Mode, req.DestDir)
	if refused != nil {
		return refused
	}

	fsys, err := photoutil.DeviceFS(deps.VFSRegistry(), req.Serial)
	if err != nil {
		return photoEditError(err)
	}
	result, err := photoretouchutil.Save(photoretouchutil.SaveParams{
		Ctx: c.Request.Context(), FS: fsys, Bus: deps.EventBus(), Serial: req.Serial,
		Store: deps.PhotoEdits(), Path: req.RelPath, AsCopy: req.Mode == editModeCopy,
		DestDir: req.DestDir, Retouch: retouch,
	})
	if err != nil {
		return photoEditError(err)
	}
	saved := accessutil.Canonical(result.Path)
	if req.Mode == editModeCopy {
		// The copy landed under a name nothing had, so its owner row never
		// lands on an existing file.
		accessutil.RecordOwner(c.Request.Context(), deps.Database(), access, req.Serial, saved)
	}

	return serverutil.Ok().
		WithContentType(serverutil.ContentTypeJSON).
		WithData(savePhotoEditResponse{RelPath: saved})
}

var savePhotoRetouchRoute = serverutil.ApiRoute("POST", "/photos/edit/retouch", savePhotoRetouch)

// cspell:ignore photorenderutil photoretouchutil
