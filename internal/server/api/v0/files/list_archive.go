package v0_files

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// listArchive godoc
// @Summary List contents of an archive file at a given virtual path
// @Description Opens the archive at filePath and returns the direct children of subPath as FileNodeJSON entries. No data is extracted to disk — only archive headers are read. An archive that trips a safety limit (entry count, entry or total decompressed size, folder depth), names an entry outside itself, or needs a password is refused with 400 and a message saying which.
// @Tags files
// @Produce json
// @Param filePath query string true "Path to the archive file (relative to device files directory)"
// @Param subPath query string false "Virtual subdirectory inside the archive to list (empty = root)"
// @Param serial query string false "Device serial number"
// @Success 200 {array} FileNodeJSON
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /files/list-archive [get]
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
		return fileError(err)
	}
	return serverutil.Ok().WithData(result.Entries)
}
