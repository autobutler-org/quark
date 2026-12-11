package v0_files

import (
	"errors"
	"log/slog"
	"path"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"

	"github.com/gin-gonic/gin"
)

func (r *router) convertDocument(c *gin.Context) *serverutil.Response {
	filePath := c.Query("filePath")
	if filePath == "" {
		return serverutil.BadRequest(errors.New("filePath query parameter is required"))
	}
	serial := c.Query("serial")

	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := gateReadWrite(access, serial, filePath, path.Dir(filePath)); resp != nil {
		return resp
	}

	result, err := fileutil.ConvertDocumentToQdoc(fileutil.ConvertDocumentParams{
		Ctx:             c.Request.Context(),
		Registry:        r.deps.VFSRegistry,
		EventBus:        r.deps.EventBus,
		FilePath:        filePath,
		Serial:          serial,
		Overwrite:       c.Query("overwrite") == "true",
		BeforeOverwrite: r.beforeSave(c, serial),
	})
	if err != nil {
		slog.Error("convert: document conversion failed", "path", filePath, "err", err)
		if errors.Is(err, vfs.ErrConflict) {
			return serverutil.Conflict(err)
		}
		return serverutil.ErrorResponse(err)
	}
	if !result.Replaced {
		accessutil.RecordOwner(c.Request.Context(), r.deps.Database, access, serial, result.Path)
	}

	warnings := result.Warnings
	if warnings == nil {
		warnings = []string{}
	}
	return serverutil.Ok().WithData(ConvertDocumentJSON{
		Path:      result.Path,
		Truncated: result.Truncated,
		Words:     result.Words,
		Warnings:  warnings,
	})
}
