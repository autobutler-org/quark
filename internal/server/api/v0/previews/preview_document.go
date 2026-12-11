package v0_previews

import (
	"context"
	"log/slog"

	"github.com/autobutler-org/quark/pkg/util/docreadutil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) previewDocument(c *gin.Context) *serverutil.Response {
	filePath, serial, refusal := r.readableDocument(c)
	if refusal != nil {
		return refusal
	}
	release, busy := r.acquireDecode(c)
	if busy != nil {
		return busy
	}
	defer release()

	ctx, cancel := context.WithTimeout(c.Request.Context(), previewDeadline)
	defer cancel()
	_, err := fileutil.PreviewDocument(fileutil.PreviewDocumentParams{
		Ctx:      ctx,
		Registry: r.deps.VFSRegistry,
		FilePath: filePath,
		Serial:   serial,
		Out:      streamWriter{c: c, contentType: docreadutil.NDJSONContentType},
	})
	if err == nil {
		return nil
	}
	if c.Writer.Written() {
		// The status is committed; the missing end line tells the client.
		slog.Warn("previews: document stream stopped partway", "path", filePath, "err", err)
		return nil
	}
	slog.Error("previews: document preview failed", "path", filePath, "err", err)
	return serverutil.ErrorResponse(err)
}
