package v0_photos

// cspell:ignore photoexportutil

import (
	"errors"
	"fmt"
	"mime"
	"strconv"

	"github.com/autobutler-org/quark/internal/db"
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/photoexportutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) downloadPhotoExport(c *gin.Context) *serverutil.Response {
	photo := photoexportutil.Photo{Serial: c.Query("serial"), RelPath: c.Query("relPath")}
	if photo.RelPath == "" {
		return serverutil.BadRequest(fmt.Errorf("relPath is required"))
	}
	options := photoexportutil.Options{
		Format:   photoexportutil.Format(c.Query("format")),
		Metadata: photoutil.MetadataPolicy(c.Query("metadata")),
	}
	for name, field := range map[string]*int{"longEdge": &options.LongEdge, "quality": &options.Quality} {
		if raw := c.Query(name); raw != "" {
			v, err := strconv.Atoi(raw)
			if err != nil {
				return serverutil.BadRequest(fmt.Errorf("%s must be a whole number", name))
			}
			*field = v
		}
	}
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if _, resp := r.servableView(c, photo.Serial, photo.RelPath); resp != nil {
		return resp
	}
	release, busy := r.acquireDecode(c)
	if busy != nil {
		return busy
	}
	defer release()

	// The headers wait for the first byte, so a photo that cannot be rendered
	// is still answered with its error rather than an empty attachment.
	w := &firstWriteHeaders{c: c, headers: map[string]string{
		"Content-Type":        options.ContentType(),
		"Content-Disposition": mime.FormatMediaType("attachment", map[string]string{"filename": photoexportutil.FileName(photo.RelPath, options)}),
		"Cache-Control":       "no-store",
	}}
	var queries db.Querier
	if r.deps.Database != nil {
		queries = r.deps.Database.Queries
	}
	_, err := photoexportutil.RenderPhoto(photoexportutil.RenderPhotoParams{
		Ctx: c.Request.Context(), Queries: queries, Registry: r.deps.VFSRegistry,
		Access: access, Photo: photo, Options: options, Dst: w,
	})
	if err != nil && errors.Is(err, photoutil.ErrRenderNotStarted) {
		return photoExportError(err)
	}
	if err != nil {
		// The status is sent; all that is left is to stop.
		_ = c.Error(err)
	}
	return nil
}
