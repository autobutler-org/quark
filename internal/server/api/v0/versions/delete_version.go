package v0_versions

import (
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/fileversionutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) deleteVersion(c *gin.Context) *serverutil.Response {
	p := c.Query("path")
	fsys, refused := r.prepare(c, p, accessutil.Write)
	if refused != nil {
		return refused
	}
	if _, err := r.deps.FileVersions.Delete(fileversionutil.DeleteParams{
		Ctx:  c.Request.Context(),
		FS:   fsys,
		Path: p,
		ID:   c.Param("id"),
	}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok()
}
