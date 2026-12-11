package v0_files

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/deviceutil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"

	"github.com/gin-gonic/gin"
)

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
		MirrorSerial: mirror.Serial,
		Index:        r.deps.FileIndex,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result.Files)
}
