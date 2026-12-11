package v0_photos

import (
	"errors"
	"fmt"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/gin-gonic/gin"
)

func (r *router) markPhotoVisibility(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	var req markPhotoVisibilityRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}
	if len(req.Photos) == 0 {
		return serverutil.BadRequest(errors.New("photos is required"))
	}

	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	for _, photo := range req.Photos {
		if !access.Check(photo.Serial, photo.RelPath, accessutil.Read).Readable {
			return serverutil.NotFound(v0.ErrPhotoNotFound)
		}
		fileType := storageutil.DetermineFileTypeFromPath(photo.RelPath)
		if fileType != storageutil.FileTypeImage && fileType != storageutil.FileTypeVideo {
			return serverutil.BadRequest(fmt.Errorf("not a photo or video: %s", photo.RelPath))
		}
	}
	view, resp := v0.LoadView(c, r.deps.Database, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}

	_, err := visibilityutil.MarkPhotos(visibilityutil.MarkPhotosParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  access.Principal().UserID,
		View:    view,
		State:   req.State,
		Marked:  *req.Marked,
		Photos:  req.Photos,
	})
	switch {
	case err == nil:
		return serverutil.Ok()
	case errors.Is(err, visibilityutil.ErrLocked):
		return serverutil.Forbidden(err)
	case errors.Is(err, visibilityutil.ErrUnknownState), errors.Is(err, visibilityutil.ErrTooManyPhotos):
		return serverutil.BadRequest(err)
	default:
		return serverutil.InternalServerError(err)
	}
}
