package v0_photos

import (
	"bytes"
	"errors"
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/photoadjustutil"
	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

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
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, req.Serial)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	f, err := fsys.Open(c.Request.Context(), req.RelPath)
	if errors.Is(err, vfs.ErrIsDirectory) {
		err = photoeditutil.ErrNotFound
	}
	if err != nil {
		return serverutil.ErrorResponse(err)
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
		return serverutil.ErrorResponse(err)
	}
	c.Header("Cache-Control", "no-store")
	c.Data(http.StatusOK, "image/jpeg", out.Bytes())
	return nil
}
