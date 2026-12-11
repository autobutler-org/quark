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
