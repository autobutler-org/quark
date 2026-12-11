package v0_versions

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/fileversionutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// restoreVersion godoc
// @Summary Restore a version
// @Description Put a version's content back in the file. The file's current content is snapshotted first, labeled "Before restore", so restoring that snapshot undoes this. The file is replaced atomically, and an upload event announces it. Needs write access on the file.
// @Tags versions
// @Produce json
// @Param id path string true "Version id"
// @Param path query string true "Files-relative path of the file"
// @Success 200 {object} RestoreJSON
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /versions/{id}/restore [post]
func (r *router) restoreVersion(c *gin.Context) *serverutil.Response {
	p := c.Query("path")
	fsys, refused := r.prepare(c, p, accessutil.Write)
	if refused != nil {
		return refused
	}
	res, err := r.deps.FileVersions.Restore(fileversionutil.RestoreParams{
		Ctx:      c.Request.Context(),
		FS:       fsys,
		EventBus: r.deps.EventBus,
		Path:     p,
		ID:       c.Param("id"),
		AuthorID: v0.OptionalCallerID(c),
	})
	if err != nil {
		return versionError(err)
	}
	return serverutil.Ok().WithData(RestoreJSON{Restored: res.Restored, Backup: res.Backup})
}
