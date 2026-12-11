package v0_files

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) listRecentFiles(c *gin.Context) *serverutil.Response {
	access, view, resp := v0.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}

	result, err := fileutil.ListRecent(fileutil.ListRecentParams{
		Ctx:        c.Request.Context(),
		Registry:   r.deps.VFSRegistry,
		Serials:    c.QueryArray("serial"),
		Access:     access,
		Visibility: view,
		Limit:      fileutil.ParseRecentLimit(c.Query("limit")),
		Index:      r.deps.FileIndex,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result.Files)
}
