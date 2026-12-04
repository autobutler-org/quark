package v0_photos

import (
	"fmt"
	"path"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// savePhotoEdit godoc
// @Summary Finish a photo edit: save over the photo, or save as a copy
// @Description The request body is the rendered edit, an image (JPEG, PNG, WebP, GIF or BMP), streamed. With mode=replace it takes the photo's place at the same path, so the photo keeps its albums and favorite, and the file that was there is kept out of sight for POST /photos/edit/revert; that needs write access on the photo and content in the photo's own format. With mode=copy it is written as a new file, the photo's name followed by " (edited)", numbered when taken, beside the photo or in destDir, and the photo is not touched; that needs read access on the photo and write access on the folder.
// @Tags photos
// @Accept octet-stream
// @Produce json
// @Param relPath query string true "Relative path to the photo that was edited"
// @Param serial query string false "Device serial"
// @Param mode query string true "replace or copy" Enums(replace, copy)
// @Param destDir query string false "With mode=copy, the folder on the same device the copy goes to. Default is the photo's own"
// @Param body body string true "The rendered image" format(binary)
// @Success 200 {object} savePhotoEditResponse
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 409 {object} serverutil.Response "No free name for the copy"
// @Failure 415 {object} serverutil.Response "The body is not a supported image"
// @Failure 422 {object} serverutil.Response "The body is not in the photo's own format; save it as a copy"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/edit [post]
func savePhotoEdit(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
	relPath, serial := c.Query("relPath"), c.Query("serial")
	if relPath == "" {
		return serverutil.BadRequest(fmt.Errorf("relPath is required"))
	}
	mode := editMode(c.Query("mode"))
	if mode != editModeReplace && mode != editModeCopy {
		return serverutil.BadRequest(fmt.Errorf("mode must be %s or %s", editModeReplace, editModeCopy))
	}

	// A save over the photo changes the file, so it needs write on it. A copy
	// reads the photo and writes beside it or into the folder picked (#1904).
	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	required, writes := accessutil.Write, relPath
	if mode == editModeCopy {
		required = accessutil.Read
		if writes = c.Query("destDir"); writes == "" {
			writes = path.Dir(accessutil.Canonical(relPath))
		}
	}
	check := access.Check(serial, relPath, required)
	if !check.Readable {
		return serverutil.NotFound(errNoAccess)
	}
	if !check.Allowed || !access.Check(serial, writes, accessutil.Write).Allowed {
		return serverutil.Forbidden(errReadOnly)
	}
	view, resp := servableView(c, deps, serial, relPath)
	if resp != nil {
		return resp
	}

	fsys, err := photoutil.DeviceFS(deps.VFSRegistry(), serial)
	if err != nil {
		return photoEditError(err)
	}
	saved := accessutil.Canonical(relPath)
	if mode == editModeCopy {
		result, err := deps.PhotoEdits().SaveCopy(photoeditutil.SaveCopyParams{
			Ctx: c.Request.Context(), FS: fsys, Bus: deps.EventBus(), Serial: serial,
			Path: relPath, DestDir: c.Query("destDir"), Content: c.Request.Body,
		})
		if err != nil {
			return photoEditError(err)
		}
		saved = result.Path
		// The copy landed under a name nothing had, so its owner row never
		// lands on an existing file.
		accessutil.RecordOwner(c.Request.Context(), deps.Database(), access, serial, saved)
		carryMarks(c, deps, view, serial, relPath, saved)
	} else if _, err := deps.PhotoEdits().Save(photoeditutil.SaveParams{
		Ctx: c.Request.Context(), FS: fsys, Bus: deps.EventBus(), Serial: serial,
		Path: relPath, Content: c.Request.Body,
	}); err != nil {
		return photoEditError(err)
	}

	return serverutil.Ok().
		WithContentType(serverutil.ContentTypeJSON).
		WithData(savePhotoEditResponse{RelPath: saved})
}

var savePhotoEditRoute = serverutil.ApiRoute("POST", "/photos/edit", savePhotoEdit)
