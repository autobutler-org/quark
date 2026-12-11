package photos

import (
	"errors"
	"fmt"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
)

func (r *router) setPhotoLocation(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req setPhotoLocationRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	photos := make([]DuplicatePhoto, 0, len(req.Photos))
	for _, photo := range req.Photos {
		if resp := apiutil.CheckAccess(access, photo.Serial, photo.RelPath, accessutil.Write, apiutil.ErrPhotoNotFound); resp != nil {
			return resp
		}
		if storageutil.DetermineFileTypeFromPath(photo.RelPath) != storageutil.FileTypeImage {
			return serverutil.BadRequest(fmt.Errorf("not a photo: %s", photo.RelPath))
		}
		if _, resp := r.servableView(c, photo.Serial, photo.RelPath); resp != nil {
			return resp
		}
		photos = append(photos, DuplicatePhoto{DeviceSerial: photo.Serial, RelPath: photo.RelPath})
	}

	result, err := SetLocation(SetLocationParams{
		Ctx:       c.Request.Context(),
		Queries:   r.deps.Database.Queries,
		UserID:    access.Principal().UserID,
		Photos:    photos,
		Action:    req.Action,
		Latitude:  req.Latitude,
		Longitude: req.Longitude,
	})
	if len(result.Photos) > 0 && r.deps.EventBus != nil {
		changed := make([]eventbus.PhotoRef, 0, len(result.Photos))
		for _, photo := range result.Photos {
			changed = append(changed, eventbus.PhotoRef{Serial: photo.DeviceSerial, RelPath: photo.RelPath})
		}
		r.deps.EventBus.Publish(eventbus.Event{
			Kind: eventbus.EventPhotosChanged,
			Data: eventbus.PhotosChanged{Photos: changed},
		})
	}
	switch {
	case err == nil:
		return serverutil.Ok()
	case errors.Is(err, ErrUnknownLocationAction), errors.Is(err, ErrInvalidLocation),
		errors.Is(err, ErrLocationPhotoCount):
		return serverutil.BadRequest(err)
	default:
		return serverutil.InternalServerError(err)
	}
}
