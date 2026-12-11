package v0_photos

import (
	"fmt"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

func (r *router) savePhotoEdit(c *gin.Context) *serverutil.Response {
	relPath, serial := c.Query("relPath"), c.Query("serial")
	if relPath == "" {
		return serverutil.BadRequest(fmt.Errorf("relPath is required"))
	}
	mode := editMode(c.Query("mode"))
	access, view, refused := r.checkEditAccess(c, serial, relPath, mode, c.Query("destDir"))
	if refused != nil {
		return refused
	}

	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, serial)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	saved := accessutil.Canonical(relPath)
	if mode == editModeCopy {
		result, err := r.deps.PhotoEdits.SaveCopy(photoeditutil.SaveCopyParams{
			Ctx: c.Request.Context(), FS: fsys, Bus: r.deps.EventBus, Serial: serial,
			Path: relPath, DestDir: c.Query("destDir"), Content: c.Request.Body,
		})
		if err != nil {
			return serverutil.ErrorResponse(err)
		}
		saved = result.Path
		r.recordCopy(c, access, view, serial, relPath, saved)
	} else if _, err := r.deps.PhotoEdits.Save(photoeditutil.SaveParams{
		Ctx: c.Request.Context(), FS: fsys, Bus: r.deps.EventBus, Serial: serial,
		Path: relPath, Content: c.Request.Body,
	}); err != nil {
		return serverutil.ErrorResponse(err)
	}

	return serverutil.Ok().WithData(savePhotoEditResponse{RelPath: saved})
}
