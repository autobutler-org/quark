package v0_photos

import (
	"errors"
	"fmt"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/gin-gonic/gin"
)

// markPhotoVisibility godoc
// @Summary Archive photos, or put them in the private collection
// @Description Adds or removes one mark, archived or private, on up to 1000 photos or videos, for the caller alone (#3499). Nothing is deleted or moved: the files, their album items and every other account's view, an admin's included, stay as they are. An archived photo leaves the caller's library, month sections and photo search, and stays in the albums it is already in until the caller removes it there. A private photo leaves all of those and the caller's albums too, and its thumbnail, metadata and download answer 404 to the caller until they unlock the private collection with POST /photos/private/unlock. Putting a photo in the private collection never needs the unlock; taking one out does, and answers 403 while it is locked. Removing a mark restores exactly the visibility the photo had before it. Every photo must be one the caller can read, or the request answers 404 and marks nothing.
// @Tags photos
// @Accept json
// @Produce json
// @Param request body markPhotoVisibilityRequest true "The mark, whether to add or remove it, and the photos"
// @Success 200 {object} serverutil.Response
// @Failure 400 {object} serverutil.Response "Bad Request: an unknown state, no photos or more than 1000, or a file that is not a photo or video"
// @Failure 403 {object} serverutil.Response "Taking photos out of the private collection while it is locked"
// @Failure 404 {object} serverutil.Response "A photo the caller cannot read"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/visibility [post]
func markPhotoVisibility(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok || deps.Database() == nil {
		return serverutil.InternalServerError(nil)
	}

	var req markPhotoVisibilityRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}
	if len(req.Photos) == 0 {
		return serverutil.BadRequest(errors.New("photos is required"))
	}

	access, err := accessutil.LoadRequest(c, deps.Database(), deps.StorageService())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	for _, photo := range req.Photos {
		if !access.Check(photo.Serial, photo.RelPath, accessutil.Read).Readable {
			return serverutil.NotFound(errNoAccess)
		}
		fileType := storageutil.DetermineFileTypeFromPath(photo.RelPath)
		if fileType != storageutil.FileTypeImage && fileType != storageutil.FileTypeVideo {
			return serverutil.BadRequest(fmt.Errorf("not a photo or video: %s", photo.RelPath))
		}
	}
	view, err := visibilityutil.LoadRequest(c, deps.Database(), deps.PhotoUnlocks())
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	_, err = visibilityutil.MarkPhotos(visibilityutil.MarkPhotosParams{
		Ctx:     c.Request.Context(),
		Queries: deps.Database().Queries,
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

var markPhotoVisibilityRoute = serverutil.ApiRoute("POST", "/photos/visibility", markPhotoVisibility)
