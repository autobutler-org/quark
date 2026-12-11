package v0_thumbnails

import (
	"errors"
	"fmt"
	"net/http"
	"strings"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/thumbnailutil"

	"github.com/gin-gonic/gin"
)

// putThumbnail godoc
// @Summary Upload a client-rendered thumbnail for a file
// @Description Stores the thumbnail a client rendered for a photo, video or 3D model (STL, OBJ, PLY), replacing any stored before: a JPEG or PNG with a long edge of 400 and rotation applied, in a part named "thumbnail". The sm, md and lg sizes are resized from it, and a photo's thumbnail feeds near-duplicate detection. It lives in the thumbnail cache, so a move, rename or cache clear drops it and a client renders it again on view. Needs write access on the file.
// @Tags thumbnails
// @Accept multipart/form-data
// @Param filePath path string true "Path to the photo, video or 3D model"
// @Param serial query string false "Device serial number (for device-specific files)"
// @Param thumbnail formData file true "Thumbnail JPEG or PNG, long edge 400"
// @Success 204 "No Content"
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /thumbnails/{filePath} [put]
func (r *router) putThumbnail(c *gin.Context) *serverutil.Response {
	serial := c.Query("serial")
	relPath := strings.TrimPrefix(c.Param("filePath"), "/")

	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := v0.CheckAccess(access, serial, relPath, accessutil.Write, fmt.Errorf("file not found: %s", relPath)); resp != nil {
		return resp
	}
	reader, err := c.Request.MultipartReader()
	if err != nil {
		return serverutil.BadRequest(err)
	}

	_, err = thumbnailutil.StoreClientThumbnails(thumbnailutil.StoreClientThumbnailsParams{
		Queries:  r.queries(),
		Registry: r.deps.VFSRegistry,
		Serial:   serial,
		RelPath:  relPath,
		Reader:   reader,
	})
	switch {
	case errors.Is(err, thumbnailutil.ErrSourceNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, thumbnailutil.ErrNotMedia), errors.Is(err, thumbnailutil.ErrNoThumbnail),
		errors.Is(err, thumbnailutil.ErrInvalidThumbnail):
		return serverutil.BadRequest(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}
