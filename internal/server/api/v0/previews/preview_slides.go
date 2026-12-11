package v0_previews

import (
	"bytes"
	"context"
	"log/slog"
	"net/http"
	"strconv"

	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) previewSlides(c *gin.Context) *serverutil.Response {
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
	// The .qslide is held until the import returns, because the warning
	// count is a header and is known only after the last slide. It is the
	// text and layout of the deck, bounded by pptxutil's import limits; the
	// package and its pictures still stream and are never held.
	var qslide bytes.Buffer
	result, err := fileutil.PreviewSlides(fileutil.PreviewSlidesParams{
		Ctx:      ctx,
		Registry: r.deps.VFSRegistry,
		FilePath: filePath,
		Serial:   serial,
		Out:      &qslide,
	})
	if err != nil {
		slog.Error("previews: slides preview failed", "path", filePath, "err", err)
		return serverutil.ErrorResponse(err)
	}
	c.Header(importWarningsHeader, strconv.Itoa(len(result.Warnings)))
	c.Header("X-Content-Type-Options", "nosniff")
	c.Data(http.StatusOK, "application/json", qslide.Bytes())
	return nil
}
