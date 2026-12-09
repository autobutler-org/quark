package v0_photos

import (
	"errors"
	"fmt"
	"strconv"

	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"

	"github.com/gin-gonic/gin"
)

// PhotoTimelineResponse is the library's months, in the order GET /photos
// pages it, with how many photos each holds.
type PhotoTimelineResponse struct {
	Months []photoutil.TimelineMonth `json:"months"`
	Total  int                       `json:"total"`
	// PendingDates counts the photos whose capture date has still not been
	// read, under sort=taken only. They count under their date added until
	// a later request reads them, as they sort in GET /photos.
	PendingDates int `json:"pendingDates,omitempty"`
}

// getPhotoTimeline godoc
// @Summary Count the photo library per month
// @Description How many photos each month holds, in the order GET /photos pages the same library, so a client can draw a timeline over the whole library and fetch only the page that holds a month (#4494). It takes the listing's own sort, order, serial, q, tag, favorite, includeVideos, stacks and collection, and the month at offset n of the listing is the month these counts place n in. A photo counts in the month of the date its sort orders by, cut in the caller's calendar: utcOffset is their offset east of UTC in minutes. A stack's members count in the month of the first of them. Only the date sorts, added and taken, have months.
// @Tags photos
// @Produce json
// @Param serial query string false "Device serial to filter by"
// @Param sort query string false "Sort field: added (date added) or taken (date taken) (default added)"
// @Param order query string false "Sort order: asc or desc (default desc)"
// @Param includeVideos query bool false "Count videos beside the photos (default false)"
// @Param q query string false "File name substring to keep, ignoring case. Blank counts the whole library"
// @Param collection query string false "Which photos to count: blank for the library, archived for the caller's archive, private for their private collection"
// @Param stacks query bool false "Keep each RAW+JPEG pair and burst together, as GET /photos?stacks=true lists them (default false)"
// @Param tag query []int false "Count the photos carrying every one of these tags of the caller's; repeat it for more than one" collectionFormat(multi)
// @Param favorite query bool false "Count only the caller's favorites (default false)"
// @Param utcOffset query int false "The caller's offset east of UTC in minutes, within 14 hours (default 0)"
// @Success 200 {object} PhotoTimelineResponse
// @Failure 400 {object} serverutil.Response "A sort without dates, an offset no time zone uses, or an unknown collection"
// @Failure 403 {object} serverutil.Response "collection=private while the caller's private collection is locked"
// @Failure 404 {object} serverutil.Response "A tag that is not one of the caller's"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/timeline [get]
func getPhotoTimeline(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
	// ParseSort reads anything it does not know as added, which would count
	// a name sort's library by date.
	if raw := c.Query("sort"); raw != "" && raw != photoutil.SortAdded && raw != photoutil.SortTaken {
		return serverutil.BadRequest(photoutil.ErrTimelineNeedsDateSort)
	}
	offset := 0
	if raw := c.Query("utcOffset"); raw != "" {
		parsed, err := strconv.Atoi(raw)
		if err != nil {
			return serverutil.BadRequest(fmt.Errorf("%w: %q", photoutil.ErrInvalidUTCOffset, raw))
		}
		offset = parsed
	}

	library, resp := libraryParams(c, deps)
	if resp != nil {
		return resp
	}
	result, err := photoutil.PhotoTimeline(photoutil.PhotoTimelineParams{Library: library, UTCOffsetMinutes: offset})
	switch {
	case errors.Is(err, visibilityutil.ErrLocked):
		return serverutil.Forbidden(err)
	case errors.Is(err, photoutil.ErrTimelineNeedsDateSort), errors.Is(err, photoutil.ErrInvalidUTCOffset):
		return serverutil.BadRequest(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithContentType(serverutil.ContentTypeJSON).WithData(PhotoTimelineResponse{
		Months:       result.Months,
		Total:        result.Total,
		PendingDates: result.PendingDates,
	})
}

var getPhotoTimelineRoute = serverutil.ApiRoute(
	"GET", "/photos/timeline", getPhotoTimeline,
)
