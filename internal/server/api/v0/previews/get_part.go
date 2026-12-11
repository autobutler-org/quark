package v0_previews

import (
	"errors"
	"log/slog"
	"net/http"

	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) getPart(c *gin.Context) *serverutil.Response {
	part := c.Query("part")
	if part == "" {
		return serverutil.BadRequest(errors.New("part query parameter is required"))
	}
	filePath, serial, refusal := r.readableDocument(c)
	if refusal != nil {
		return refusal
	}

	opened, err := fileutil.OpenDocumentPart(fileutil.OpenDocumentPartParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		FilePath: filePath,
		Serial:   serial,
		Part:     part,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	defer func() {
		if err := opened.Close(); err != nil {
			slog.Warn("previews: closing a document part failed", "path", filePath, "part", part, "err", err)
		}
	}()

	c.Header("X-Content-Type-Options", "nosniff")
	c.DataFromReader(http.StatusOK, -1, opened.ContentType, opened.Reader, nil)
	return nil
}
