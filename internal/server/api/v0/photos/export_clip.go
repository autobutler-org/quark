package v0_photos

import (
	"errors"
	"fmt"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// exportClip godoc
// @Summary Export a paired photo's clip
// @Description Copies the short companion clip stored beside a photo into a folder on the same device, under the clip's own name, numbered when that name is taken. A motion photo, whose video is embedded in its own file, has that video written out under the photo's name with an .mp4 extension. The photo and its clip are left as they are. Needs read access on the photo and its clip and write access on the folder; the caller owns the copy. The caller's own private photo answers 404 while their private collection is locked, and the copy carries the photo's archive and private marks.
// @Tags photos
// @Accept json
// @Produce json
// @Param body body exportClipRequest true "Export request"
// @Success 200 {object} exportClipResponse
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/export-clip [post]
func exportClip(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}

	var req exportClipRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if !access.Check(req.Serial, req.RelPath, accessutil.Read).Readable {
		return serverutil.NotFound(errNoAccess)
	}
	if !access.Check(req.Serial, accessutil.Canonical(req.DestDir), accessutil.Write).Allowed {
		return serverutil.Forbidden(errReadOnly)
	}
	// A locked private photo's clip is not copied out from under the lock
	// (#3499), and the copy carries the photo's marks.
	view, resp := servableView(c, deps, req.Serial, req.RelPath)
	if resp != nil {
		return resp
	}

	result, err := photoutil.ExportClip(photoutil.ExportClipParams{
		Ctx:      c.Request.Context(),
		Registry: deps.VFSRegistry(),
		EventBus: deps.EventBus(),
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
	accessutil.RecordOwner(c.Request.Context(), deps.Database(), access, req.Serial, result.RelPath)
	carryMarks(c, deps, view, req.Serial, req.RelPath, req.Serial, result.RelPath)

	return serverutil.Ok().
		WithContentType(serverutil.ContentTypeJSON).
		WithData(exportClipResponse{RelPath: result.RelPath})
}

var exportClipRoute = serverutil.ApiRoute("POST", "/photos/export-clip", exportClip)
