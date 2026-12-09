package v0_photos

// cspell:ignore photoexportutil

import (
	"errors"
	"fmt"
	"mime"
	"strconv"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photoexportutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// downloadPhotoExport godoc
// @Summary Download a photo exported with a size, format, quality and metadata
// @Description Streams the photo rendered as POST /photos/export would write it, as an attachment named after the photo followed by " (export)", and writes nothing on the Quark (#4209). Needs read access on the photo.
// @Tags photos
// @Produce image/jpeg,image/png
// @Param serial query string false "Device serial"
// @Param relPath query string true "Relative path to the photo"
// @Param format query string true "jpeg or png; webp, avif and heic are 422" Enums(jpeg, png, webp, avif, heic)
// @Param longEdge query int false "Long edge in pixels; 0 or absent keeps the photo's size, which is never upscaled"
// @Param quality query int false "JPEG quality, 1-100; default 90"
// @Param metadata query string false "keep, remove-location (default) or remove-location-camera" Enums(keep, remove-location, remove-location-camera)
// @Success 200 {file} file
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 404 {object} serverutil.Response "No such photo"
// @Failure 415 {object} serverutil.Response "The Quark cannot read the photo"
// @Failure 422 {object} serverutil.Response "The Quark cannot encode that format"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Failure 503 {object} serverutil.Response "Server busy, retry"
// @Security BearerAuth
// @Router /photos/export [get]
func downloadPhotoExport(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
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
	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if _, resp := servableView(c, deps, photo.Serial, photo.RelPath); resp != nil {
		return resp
	}
	release, busy := acquireDecode(c, deps)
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
	_, err = photoexportutil.RenderPhoto(photoexportutil.RenderPhotoParams{
		Ctx: c.Request.Context(), Queries: deps.Database().Queries, Registry: deps.VFSRegistry(),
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

var downloadPhotoExportRoute = serverutil.ApiRoute("GET", "/photos/export", downloadPhotoExport)
