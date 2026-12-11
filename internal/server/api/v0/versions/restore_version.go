package v0_versions

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/fileversionutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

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
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(RestoreJSON{Restored: res.Restored, Backup: res.Backup})
}
