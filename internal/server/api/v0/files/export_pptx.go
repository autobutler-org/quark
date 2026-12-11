package v0_files

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// pptxContentType is the media type of a .pptx presentation.
const pptxContentType = "application/vnd.openxmlformats-officedocument.presentationml.presentation"

func (r *slidesRouter) exportPptx(c *gin.Context) *serverutil.Response {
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
	return writeExport(c, filePath, pptxContentType, fileutil.PptxExportName(filePath), "export: pptx export stopped partway", func() error {
		_, err := fileutil.ExportQslideToPptx(fileutil.ExportPptxParams{
			Ctx:      c.Request.Context(),
			Registry: r.deps.VFSRegistry,
			FilePath: filePath,
			Serial:   serial,
			CanRead: func(imagePath string) bool {
				return access.Check(serial, imagePath, accessutil.Read).Readable
			},
			Out: c.Writer,
		})
		return err
	})
}
