package v0_photos

import (
	"errors"
	"net/http"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photoretouchutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// maxRetouchRequestBytes bounds the JSON body of POST /photos/edit/retouch.
// 64 freehand regions of 2,048 points each serialize to roughly 6.3 MiB, so
// 8 MiB holds any valid edit while stopping unbounded payloads.
const maxRetouchRequestBytes = 8 << 20

// savePhotoRetouch godoc
// @Summary Blur, pixelate, remove red eye in, clone over or heal regions of a photo, and save it over the photo or as a copy
// @Description The Quark renders the edit from the photo itself, at full size: each region, a rectangle, an ellipse or a freehand shape in fractions of the upright photo, is blurred or pixelated in order, never weaker than a floor that keeps what it hides unreadable, or, for redEye, an ellipse whose red-dominant pixels have their red set to the mean of their green and blue, or, for clone, a stroke painted with a round brush (size, hardness, opacity) that copies the pixels offset away as the regions before it left them, or, for heal, the same stroke with what it copies shifted by the difference between the mean color of the ring around the stroke and that of the ring around its source, so the patch matches the spot's surroundings. The result finishes as POST /photos/edit does, with the same access rules: mode=replace saves it over the photo and keeps the original for revert, mode=copy writes it as a new photo. A JPEG keeps its EXIF, without the embedded thumbnail and maker note, and its color profile. The Quark saves over a JPEG or a PNG only; any other format is 422, and a copy keeps the edit as a JPEG.
// @Tags photos
// @Accept json
// @Produce json
// @Param body body savePhotoRetouchRequest true "The photo, how to save, and the regions"
// @Success 200 {object} savePhotoEditResponse
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 409 {object} serverutil.Response "No free name for the copy"
// @Failure 413 {object} serverutil.Response "The photo is too large to edit, or the request body is over 8 MiB"
// @Failure 415 {object} serverutil.Response "The Quark cannot edit photos in this format"
// @Failure 422 {object} serverutil.Response "The Quark cannot save over this format; save it as a copy"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Failure 503 {object} serverutil.Response "Server busy, retry"
// @Security BearerAuth
// @Router /photos/edit/retouch [post]
func savePhotoRetouch(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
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
	result, err := photoretouchutil.Save(photoretouchutil.SaveParams{
		Ctx: c.Request.Context(), FS: fsys, Bus: deps.EventBus(), Serial: req.Serial,
		Store: deps.PhotoEdits(), Path: req.RelPath, AsCopy: req.Mode == editModeCopy,
		DestDir: req.DestDir, Retouch: retouch,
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

var savePhotoRetouchRoute = serverutil.ApiRoute("POST", "/photos/edit/retouch", savePhotoRetouch)
