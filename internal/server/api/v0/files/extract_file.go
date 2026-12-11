package v0_files

import (
	"errors"
	"log/slog"
	"path"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) extractFile(c *gin.Context) *serverutil.Response {
	filePath := c.Query("filePath")
	serial := c.Query("serial")

	if filePath == "" {
		return serverutil.BadRequest(errors.New("filePath query parameter is required"))
	}

	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := gateReadWrite(access, serial, filePath, path.Dir(filePath)); resp != nil {
		return resp
	}

	extracted, err := fileutil.ExtractArchive(fileutil.ExtractArchiveParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		EventBus: r.deps.EventBus,
		FilePath: filePath,
		Serial:   serial,
	})
	if err != nil {
		// The access log only ever showed the status code, so an extraction
		// failure was undiagnosable from the server logs (#1705).
		slog.Error("extract: archive extraction failed", "path", filePath, "serial", serial, "err", err)
		return serverutil.ErrorResponse(err)
	}

	accessutil.RecordOwner(c.Request.Context(), r.deps.Database, access, serial, extracted.CreatedPath)
	return serverutil.Ok()
}
