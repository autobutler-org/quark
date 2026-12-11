package v0_photos

import (
	"errors"
	"fmt"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

func (r *router) exportClip(c *gin.Context) *serverutil.Response {
	var req exportClipRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(req.Serial, req.RelPath, accessutil.Read).Readable {
		return serverutil.NotFound(v0.ErrPhotoNotFound)
	}
	if !access.Check(req.Serial, accessutil.Canonical(req.DestDir), accessutil.Write).Allowed {
		return serverutil.Forbidden(v0.ErrReadOnly)
	}
	// A locked private photo's clip is not copied out from under the lock
	// (#3499), and the copy carries the photo's marks.
	view, resp := r.servableView(c, req.Serial, req.RelPath)
	if resp != nil {
		return resp
	}

	result, err := photoutil.ExportClip(photoutil.ExportClipParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		EventBus: r.deps.EventBus,
		Serial:   req.Serial,
		RelPath:  req.RelPath,
		DestDir:  req.DestDir,
		ClipReadable: func(clip string) bool {
			return access.Check(req.Serial, clip, accessutil.Read).Readable && view.Servable(req.Serial, clip)
		},
	})
	switch {
	case errors.Is(err, photoutil.ErrNoClip):
		return serverutil.NotFound(fmt.Errorf("no clip for this photo: %s", req.RelPath))
	case errors.Is(err, vfs.ErrNotFound):
		return serverutil.NotFound(fmt.Errorf("folder not found: %s", req.DestDir))
	case errors.Is(err, photoutil.ErrNotAFolder):
		return serverutil.BadRequest(fmt.Errorf("not a folder: %s", req.DestDir))
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	accessutil.RecordOwner(c.Request.Context(), r.deps.Database, access, req.Serial, result.RelPath)
	r.carryMarks(c, view, req.Serial, req.RelPath, req.Serial, result.RelPath)

	return serverutil.Ok().WithData(exportClipResponse{RelPath: result.RelPath})
}
