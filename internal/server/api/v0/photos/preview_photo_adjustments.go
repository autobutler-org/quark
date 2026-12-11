package v0_photos

import (
	"bytes"
	"errors"
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/photoadjustutil"
	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// previewPhotoAdjustments godoc
// @Summary Draw a small copy of a photo with light, color, levels and curves adjustments
// @Description The editor's preview: the photo, upright, no larger than maxSide on its long side, with the adjustments, levels and curves included, applied by the formula POST /photos/edit/adjust saves with, as a JPEG with no metadata. Adjustments that are all 0 draw the photo as it is. Needs read access on the photo.
// @Tags photos
// @Accept json
// @Produce image/jpeg
// @Param body body previewPhotoAdjustmentsRequest true "The photo, the preview's size, and the adjustments"
// @Success 200 {file} binary "The preview"
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 413 {object} serverutil.Response "The photo is too large to edit"
// @Failure 415 {object} serverutil.Response "The Quark cannot edit photos in this format"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Failure 503 {object} serverutil.Response "Server busy, retry"
// @Security BearerAuth
// @Router /photos/edit/adjust/preview [post]
func (r *router) previewPhotoAdjustments(c *gin.Context) *serverutil.Response {
	var req previewPhotoAdjustmentsRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if err := req.Adjustments.Validate(); err != nil {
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
	_, err = photoadjustutil.Preview(photoadjustutil.PreviewParams{
		Source: f, Name: req.RelPath, Adjustments: req.Adjustments, MaxSide: req.MaxSide, Dest: &out,
	})
	release()
	if err != nil {
		return photoEditError(err)
	}
	c.Header("Cache-Control", "no-store")
	c.Data(http.StatusOK, "image/jpeg", out.Bytes())
	return nil
}
