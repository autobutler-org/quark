package v0_files

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/deviceutil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"

	"github.com/gin-gonic/gin"
)

// listFilesByType godoc
// @Summary List all files of a given type
// @Description Recursively walks all managed devices and returns files whose fileType matches the given value, sorted newest-first. A live-sync copy on the default-storage drive of a file on the internal drive is listed once, as the internal file.
// @Tags files
// @Produce json
// @Param fileType query string true "File type to filter by (e.g. qdoc, qsheet)"
// @Param serial query []string false "Filter by device serial(s)"
// @Success 200 {array} FileNodeJSON
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /files/by-type [get]
func (r *router) listFilesByType(c *gin.Context) *serverutil.Response {
	fileTypeParam := c.Query("fileType")
	if fileTypeParam == "" {
		return serverutil.BadRequest(nil)
	}
	access, view, resp := v0.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	mirror, err := deviceutil.DefaultStorageSerial(deviceutil.DefaultStorageSerialParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	result, err := fileutil.ListByType(fileutil.ListByTypeParams{
		Ctx:          c.Request.Context(),
		Registry:     r.deps.VFSRegistry,
		Serials:      c.QueryArray("serial"),
		Access:       access,
		Visibility:   view,
		FileType:     storageutil.FileType(fileTypeParam),
		Cache:        r.deps.ByTypeCache,
		MirrorSerial: mirror.Serial,
		Index:        r.deps.FileIndex,
	})
	if err != nil {
		return fileError(err)
	}
	return serverutil.Ok().WithData(result.Files)
}
