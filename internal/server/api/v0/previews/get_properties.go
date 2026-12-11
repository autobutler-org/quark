package v0_previews

import (
	"log/slog"

	"github.com/autobutler-org/quark/pkg/util/docpropsutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) getProperties(c *gin.Context) *serverutil.Response {
	filePath, serial, refusal := r.readableDocument(c)
	if refusal != nil {
		return refusal
	}
	result, err := docpropsutil.Read(docpropsutil.ReadParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		FilePath: filePath,
		Serial:   serial,
	})
	if err != nil {
		slog.Warn("previews: reading document properties failed", "path", filePath, "err", err)
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result.Properties)
}
