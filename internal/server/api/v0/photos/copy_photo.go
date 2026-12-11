package v0_photos

import (
	"errors"
	"fmt"
	"path"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// copyPhoto godoc
// @Summary Duplicate a photo file
// @Description Creates a copy of the photo in the same directory with a non-conflicting name (e.g. photo_copy.jpg). Needs read access on the photo and write access on its folder; the caller owns the copy.
// @Tags photos
// @Accept json
// @Produce json
// @Param body body copyPhotoRequest true "Copy request"
// @Success 200 {object} copyPhotoResponse
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/copy [post]
func (r *router) copyPhoto(c *gin.Context) *serverutil.Response {
	var req copyPhotoRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	// The copy lands beside the original, so it needs read on the photo and
	// write on its folder. Both writers pick a name nothing had, so the copy is
	// always new and its owner row never lands on an existing file (#1904).
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(req.Serial, req.RelPath, accessutil.Read).Readable {
		return serverutil.NotFound(v0.ErrPhotoNotFound)
	}
	if !access.Check(req.Serial, path.Dir(accessutil.Canonical(req.RelPath)), accessutil.Write).Allowed {
		return serverutil.Forbidden(v0.ErrReadOnly)
	}
	view, resp := r.servableView(c, req.Serial, req.RelPath)
	if resp != nil {
		return resp
	}

	result, err := photoutil.CopyPhoto(photoutil.CopyPhotoParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		EventBus: r.deps.EventBus,
		Serial:   req.Serial,
		RelPath:  req.RelPath,
	})
	if errors.Is(err, vfs.ErrNotFound) {
		return serverutil.NotFound(fmt.Errorf("photo not found: %s", req.RelPath))
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	accessutil.RecordOwner(c.Request.Context(), r.deps.Database, access, req.Serial, result.RelPath)
	r.carryMarks(c, view, req.Serial, req.RelPath, req.Serial, result.RelPath)

	return serverutil.Ok().WithData(copyPhotoResponse{RelPath: result.RelPath})
}
