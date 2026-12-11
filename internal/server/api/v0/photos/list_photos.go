// cspell:words thumbversionutil

package v0_photos

import (
	"errors"
	"time"

	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/thumbversionutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"

	"github.com/gin-gonic/gin"
)

// PaginatedPhotosResponse wraps a page of photos with pagination metadata.
type PaginatedPhotosResponse struct {
	Photos []PhotoListing `json:"photos"`
	Total  int            `json:"total"`
	Offset int            `json:"offset"`
	Limit  int            `json:"limit"`
	// PendingDates counts the photos whose capture date has still not been
	// read, under sort=taken only. They sort by their date added until a later
	// listing reads them, so a client lists again while it is above zero
	// (#3356).
	PendingDates int `json:"pendingDates,omitempty"`
	// FolderFilter is set when the caller's photo folders setting leaves
	// some folders out of the listing (#4172), so a client can say why a
	// photo in Files is not here.
	FolderFilter bool `json:"folderFilter,omitempty"`
}

// PhotoListing is one photo or video of a listing page: its summary and its
// saved rotation in quarter turns. With the mtime, the rotation is the
// thumbnail version a client puts in the thumbnail URL's v, so the URL
// changes when the photo is rotated (#4217).
type PhotoListing struct {
	photoutil.PhotoSummary
	RotationQuarters int64 `json:"rotationQuarters,omitempty"`
}

func (r *router) listPhotos(c *gin.Context) *serverutil.Response {
	params, resp := r.libraryParams(c)
	if resp != nil {
		return resp
	}
	params.AddedSince = photoutil.ParseAddedWithinDays(c.Query("addedWithinDays"), time.Now())
	params.Offset, params.Limit = photoutil.ParsePagination(c.Query("offset"), c.Query("limit"))
	result, err := photoutil.ListPhotos(params)
	if errors.Is(err, visibilityutil.ErrLocked) {
		return serverutil.Forbidden(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	photos := make([]PhotoListing, len(result.Photos))
	for i, photo := range result.Photos {
		photos[i].PhotoSummary = photo
		if params.Queries == nil {
			continue
		}
		rotation, err := thumbversionutil.Rotation(thumbversionutil.RotationParams{
			Ctx:     c.Request.Context(),
			Queries: params.Queries,
			Serial:  photo.Serial,
			RelPath: photo.RelPath,
		})
		if err != nil {
			return serverutil.InternalServerError(err)
		}
		photos[i].RotationQuarters = rotation.Quarters
	}

	return serverutil.Ok().WithData(PaginatedPhotosResponse{
		Photos:       photos,
		Total:        result.Total,
		Offset:       result.Offset,
		Limit:        result.Limit,
		PendingDates: result.PendingDates,
		FolderFilter: params.Folders.Active(),
	})
}
