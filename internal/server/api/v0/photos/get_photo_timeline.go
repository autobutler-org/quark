package v0_photos

import (
	"errors"
	"fmt"
	"strconv"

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

func (r *router) getPhotoTimeline(c *gin.Context) *serverutil.Response {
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

	library, resp := r.libraryParams(c)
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
	return serverutil.Ok().WithData(PhotoTimelineResponse{
		Months:       result.Months,
		Total:        result.Total,
		PendingDates: result.PendingDates,
	})
}
