package v0_photos

import (
	"bytes"
	"errors"
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/photogeometryutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// previewPhotoGeometry godoc
// @Summary Draw a small copy of a photo with its perspective and lens corrected
// @Description The editor's preview: the photo, upright, no larger than maxSide on its long side, corrected by the mapping POST /photos/edit/geometry saves with, as a JPEG with no metadata. A geometry that changes nothing draws the photo as it is; one with only distortion and vignette set draws the photo the four corners are placed on. Needs read access on the photo.
// @Tags photos
// @Accept json
// @Produce image/jpeg
// @Param body body previewPhotoGeometryRequest true "The photo, the preview's size, and the correction"
// @Success 200 {file} binary "The preview"
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 413 {object} serverutil.Response "The photo is too large to edit"
// @Failure 415 {object} serverutil.Response "The Quark cannot edit photos in this format"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Failure 503 {object} serverutil.Response "Server busy, retry"
// @Security BearerAuth
// @Router /photos/edit/geometry/preview [post]
func (r *router) previewPhotoGeometry(c *gin.Context) *serverutil.Response {
	var req previewPhotoGeometryRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if err := req.Geometry.Validate(); err != nil {
		return serverutil.BadRequest(err)
	}
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(req.Serial, req.RelPath, accessutil.Read).Readable {
		return serverutil.NotFound(v0.ErrPhotoNotFound)
	}
	if _, resp := r.servableView(c, req.Serial, req.RelPath); resp != nil {
		return resp
	}
	fsys, err := photoutil.DeviceFS(r.deps.VFSRegistry, req.Serial)
	if err != nil {
		return photoEditError(err)
	}
	f, err := fsys.Open(c.Request.Context(), req.RelPath)
	if errors.Is(err, vfs.ErrIsDirectory) {
		err = photoeditutil.ErrNotFound
	}
	if err != nil {
		return photoEditError(err)
	}
	defer func() { _ = f.Close() }()

	release, busy := r.acquireDecode(c)
	if busy != nil {
		return busy
	}
	// A preview is at most MaxPreviewSide on its long side, a JPEG of a
	// megabyte or so, so it is held whole: a failure can still answer with
	// an error rather than half an image.
	var out bytes.Buffer
	_, err = photogeometryutil.Preview(photogeometryutil.PreviewParams{
		Source: f, Name: req.RelPath, Geometry: req.Geometry, MaxSide: req.MaxSide, Dest: &out,
	})
	release()
	if err != nil {
		return photoEditError(err)
	}
	c.Header("Cache-Control", "no-store")
	c.Data(http.StatusOK, "image/jpeg", out.Bytes())
	return nil
}
