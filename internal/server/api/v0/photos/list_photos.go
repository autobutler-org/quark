// cspell:words thumbversionutil

package v0_photos

import (
	"errors"
	"time"

	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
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

// listPhotos godoc
// @Summary List photos
// @Description Finds all photos across all managed devices with pagination support. With includeVideos=true videos are listed beside them; a video carries isVideo and, where its headers parse, durationMs; a Live Photo's companion video is not listed on its own but sets its photo's hasLiveVideo. Videos sort by their date added under sort=taken. Each item carries rotationQuarters when the photo has been rotated, so a client can name the thumbnail version, mtime and rotationQuarters joined by a dot, in the thumbnail URL. Under sort=taken each photo carries its EXIF capture date as takenAt, read on the spot for a photo never read before, and pendingDates counts those left for a later listing. q keeps the photos whose file name contains that text, ignoring case, and total counts those matches. The caller's own archived and private photos are left out of the library and its search; collection=archived lists their archive instead, and collection=private their private collection, which answers 403 until POST /photos/private/unlock opens it. Another account's marks change nothing in this listing. With stacks=true a RAW+JPEG pair or a burst carries stackId and stackKind (raw or burst), and its members arrive together, the pick first; total still counts every photo. The caller's photo folders setting (photoFolders in /settings/me) leaves out the folders it excludes, or everything outside the folders it includes, and folderFilter is true while it does. addedWithinDays keeps the photos added in that many days, by the date sort=added orders by, for the Recently added view, and total counts those. tag keeps the photos that carry every listed tag of the caller's own, and favorite=true keeps the caller's favorites; both apply after the access check and with every other filter, before sorting and paging, so total counts the matches. Another account's tags never filter.
// @Tags photos
// @Produce json
// @Param offset query int false "Pagination offset (default 0)"
// @Param limit query int false "Page size (default 50, max 200)"
// @Param serial query string false "Device serial to filter by"
// @Param sort query string false "Sort field: added (date added), taken (date taken), name, or size (file size, for the storage view's biggest items) (default added)"
// @Param order query string false "Sort order: asc or desc (default desc)"
// @Param includeVideos query bool false "List videos beside the photos (default false, for clients that only open images)"
// @Param q query string false "File name substring to keep, ignoring case. Blank lists the whole library"
// @Param collection query string false "Which photos to list: blank for the library, archived for the caller's archive, private for their private collection"
// @Param stacks query bool false "Mark RAW+JPEG pairs and bursts and list each one's members together (default false)"
// @Param addedWithinDays query int false "Keep the photos added in this many days; missing or not positive keeps every photo"
// @Param tag query []int false "Keep the photos carrying every one of these tags of the caller's; repeat it for more than one" collectionFormat(multi)
// @Param favorite query bool false "Keep only the caller's favorites (default false)"
// @Success 200 {object} PaginatedPhotosResponse
// @Failure 400 {object} serverutil.Response "Unknown collection"
// @Failure 403 {object} serverutil.Response "collection=private while the caller's private collection is locked"
// @Failure 404 {object} serverutil.Response "A tag that is not one of the caller's"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos [get]
func listPhotos(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}

	params, resp := libraryParams(c, deps)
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

	return serverutil.Ok().WithContentType(serverutil.ContentTypeJSON).WithData(PaginatedPhotosResponse{
		Photos:       photos,
		Total:        result.Total,
		Offset:       result.Offset,
		Limit:        result.Limit,
		PendingDates: result.PendingDates,
		FolderFilter: params.Folders.Active(),
	})
}

var listPhotosRoute = serverutil.ApiRoute(
	"GET", "/photos", listPhotos,
)
