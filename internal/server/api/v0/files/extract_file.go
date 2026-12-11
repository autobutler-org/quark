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

// extractFile godoc
// @Summary Extract an archive in place
// @Description Extracts a zip, tar, compressed tar (gz, bz2, xz, zst), rar or 7z archive, or a cbz, cb7, jar, apk or whl, into a new folder beside it named after the archive without its extension, numbered when that name is taken; a bare .gz, .bz2, .xz or .zst decompresses to a new file beside it. Nothing appears under the new name until the extraction is complete. Needs read access on the archive and write access on its directory; the caller owns what is extracted. An archive that trips a safety limit (entry count, entry or total decompressed size, folder depth), names an entry outside itself, or needs a password is refused with 400 and a message saying which.
// @Tags files
// @Produce json
// @Param filePath query string true "Path to the archive to extract"
// @Param serial query string false "Device serial number"
// @Success 200 {object} serverutil.Response "OK"
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /files/extract [post]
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
		return fileError(err)
	}

	accessutil.RecordOwner(c.Request.Context(), r.deps.Database, access, serial, extracted.CreatedPath)
	return serverutil.Ok()
}
