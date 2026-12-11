package v0_files

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// xlsxContentType is the media type of an .xlsx workbook.
const xlsxContentType = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"

func (r *router) exportXlsx(c *gin.Context) *serverutil.Response {
	filePath := c.Query("filePath")
	if filePath == "" {
		return serverutil.BadRequest(errors.New("filePath query parameter is required"))
	}
	serial := c.Query("serial")

	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(serial, filePath, accessutil.Read).Readable {
		return serverutil.NotFound(v0.ErrFileNotFound)
	}
	return writeExport(c, filePath, xlsxContentType, fileutil.XlsxExportName(filePath), "export: xlsx export stopped partway", func() error {
		_, err := fileutil.ExportQsheetToXlsx(fileutil.ExportXlsxParams{
			Ctx:      c.Request.Context(),
			Registry: r.deps.VFSRegistry,
			FilePath: filePath,
			Serial:   serial,
			Out:      c.Writer,
		})
		return err
	})
}
