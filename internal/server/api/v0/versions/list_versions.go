package v0_versions

import (
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/fileversionutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) listVersions(c *gin.Context) *serverutil.Response {
	p := c.Query("path")
	fsys, refused := r.prepare(c, p, accessutil.Read)
	if refused != nil {
		return refused
	}
	res, err := r.deps.FileVersions.List(fileversionutil.ListParams{
		Ctx:  c.Request.Context(),
		FS:   fsys,
		Path: p,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	versions := res.Versions
	if versions == nil {
		versions = []VersionJSON{}
	}
	return serverutil.Ok().WithData(ListVersionsJSON{Versions: versions})
}
