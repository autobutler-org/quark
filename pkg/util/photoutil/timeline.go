package photoutil

import (
	"errors"
	"time"

	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
)

// MaxUTCOffsetMinutes bounds the UTC offset PhotoTimeline cuts months in: no
// time zone is further than 14 hours from UTC.
const MaxUTCOffsetMinutes = 14 * 60

// ErrTimelineNeedsDateSort is PhotoTimeline's answer under a sort that does
// not order by a date, whose months would split nothing meaningful.
var ErrTimelineNeedsDateSort = errors.New("a timeline needs sort=added or sort=taken")

// ErrInvalidUTCOffset is PhotoTimeline's answer to an offset further from
// UTC than any time zone.
var ErrInvalidUTCOffset = errors.New("utcOffset must be minutes east of UTC, within 14 hours")

// TimelineMonth is one month of the library's timeline: a calendar month and
// how many of the library's photos, in a row, fall in it.
type TimelineMonth struct {
	Year  int `json:"year"`
	Month int `json:"month"`
	Count int `json:"count"`
}

// PhotoTimelineParams names the library to count and the calendar to count
// it in.
type PhotoTimelineParams struct {
	// Library is the listing the timeline counts, exactly as ListPhotos
	// would list it. Its Offset and Limit are ignored: the timeline covers
	// every page.
	Library ListPhotosParams
	// UTCOffsetMinutes is the reader's offset east of UTC, so a photo taken
	// late on the 31st falls in the month the reader saw it in.
	UTCOffsetMinutes int
}

// PhotoTimelineResult is the library's months in the order ListPhotos pages
// them, and how many photos that is.
type PhotoTimelineResult struct {
	// Months is one entry per run of photos in the same month, in the sort's
	// order. Under a date sort each month comes once.
	Months []TimelineMonth
	// Total is the sum of the counts, and ListPhotos' Total for the same
	// library.
	Total int
	// PendingDates is ListPhotos' count of photos still undated under
	// SortTaken (#3356): until it is zero they count under their date added.
	PendingDates int
}

// PhotoTimeline counts the library's photos per month, in the order
// ListPhotos pages them (#4494), so a client can draw a scrubber over the
// whole library and fetch only the page that holds the month it jumps to.
//
// It reads the same sorted list as ListPhotos, so the photo at a given offset
// falls in the month the counts place it in. A photo is in the month of the
// date its sort orders by: its capture date under SortTaken, where known, and
// its date added otherwise. A stack's members, which the listing keeps
// together, all count in the month of the first of them, so a burst taken
// across midnight on the last of a month never splits its month in two.
func PhotoTimeline(params PhotoTimelineParams) (PhotoTimelineResult, error) {
	library := params.Library
	if library.Sort != SortAdded && library.Sort != SortTaken {
		return PhotoTimelineResult{}, ErrTimelineNeedsDateSort
	}
	if params.UTCOffsetMinutes < -MaxUTCOffsetMinutes || params.UTCOffsetMinutes > MaxUTCOffsetMinutes {
		return PhotoTimelineResult{}, ErrInvalidUTCOffset
	}
	if library.Collection == visibilityutil.CollectionPrivate && !library.Visibility.Unlocked() {
		return PhotoTimelineResult{}, visibilityutil.ErrLocked
	}
	photos, pending, err := sortedLibrary(library)
	if err != nil {
		return PhotoTimelineResult{}, err
	}

	zone := time.FixedZone("", params.UTCOffsetMinutes*60)
	months := []TimelineMonth{}
	var stackID string
	for _, photo := range photos {
		last := len(months) - 1
		if photo.StackID != "" && photo.StackID == stackID {
			months[last].Count++
			continue
		}
		stackID = photo.StackID
		at := photo.MTime
		if library.Sort == SortTaken && photo.TakenAt != 0 {
			at = photo.TakenAt
		}
		date := time.Unix(at, 0).In(zone)
		if last >= 0 && months[last].Year == date.Year() && months[last].Month == int(date.Month()) {
			months[last].Count++
			continue
		}
		months = append(months, TimelineMonth{Year: date.Year(), Month: int(date.Month()), Count: 1})
	}
	return PhotoTimelineResult{Months: months, Total: len(photos), PendingDates: pending}, nil
}
