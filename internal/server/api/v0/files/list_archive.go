package v0_files

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) listArchive(c *gin.Context) *serverutil.Response {
	filePath := c.Query("filePath")
	if filePath == "" {
		return serverutil.BadRequest(nil)
	}

	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(c.Query("serial"), filePath, accessutil.Read).Readable {
		return serverutil.NotFound(v0.ErrFileNotFound)
	}

	result, err := fileutil.ListArchive(fileutil.ListArchiveParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		FilePath: filePath,
		SubPath:  c.Query("subPath"),
		Serial:   c.Query("serial"),
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result.Entries)
}
