package photos

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"slices"
	"strconv"
	"time"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/gin-gonic/gin"
)

// The look-back (#3497): an account's photos taken on this calendar day, and
// in this week, in earlier years. The photos come from date maths on the
// capture dates already recorded; whether the account shows the look-back,
// and which photos it dismissed, come from its settings
// (usersettingsutil). Nothing here needs a table of its own.

// LookBackDays is how far either side of today's date a photo from an
// earlier year may fall and still be in the look-back: three days, so the
// look-back holds the week around this day.
const LookBackDays = 3

// MaxLookBackPhotos caps the photos one look-back returns. The most recent
// years come first, so a library past the cap loses its oldest years.
const MaxLookBackPhotos = 300

// LookBackParams names the account and library to look back through and the
// day to look back from.
type LookBackParams struct {
	// Library is the listing to look through. Its Collection, Sort, Order,
	// Stacks, Offset and Limit are ignored: the look-back reads only the
	// library, never the archive or the private collection, and orders its
	// own way. Library.Queries reads the capture dates and the account's
	// settings; nil finds nothing.
	Library ListPhotosParams
	// UserID is the account whose settings apply. Zero, a caller with no
	// account, has none: the look-back is on and nothing is dismissed.
	UserID int64
	// Now is the moment to look back from.
	Now time.Time
	// UTCOffsetMinutes is the reader's offset east of UTC, so "today" and a
	// photo's day are the days the reader sees.
	UTCOffsetMinutes int
}

// LookBackPhoto is one photo in a look-back and how far back it is.
type LookBackPhoto struct {
	PhotoSummary
	// YearsAgo is how many years before this year the photo's week was.
	YearsAgo int `json:"yearsAgo"`
	// SameDay is whether the photo was taken on this very calendar day,
	// rather than elsewhere in its week.
	SameDay bool `json:"sameDay"`
}

// LookBackResult is an account's look-back.
type LookBackResult struct {
	// Enabled is false when the account turned the look-back off, and then
	// Photos is empty.
	Enabled bool
	// Photos is the photos taken within LookBackDays of this day in an
	// earlier year that the account has not dismissed: the most recent year
	// first, the same day first within a year, then in the order they were
	// taken. At most MaxLookBackPhotos.
	Photos []LookBackPhoto
	// Total is how many photos matched, the ones past the cap included.
	Total int
}

// LookBack finds the library's photos taken on this calendar day, or within
// LookBackDays of it, in earlier years (#3497). It is date maths on the
// capture dates already recorded, and nothing else: a photo whose date has
// not been read yet, a video, a photo the caller cannot read and a photo the
// account dismissed never appear, and no file is opened to read a date. On
// the 29th of February a year without one looks back to the 28th. An
// account that turned the look-back off gets nothing.
//
// Only the library is searched: the caller's archived and private photos
// stay out whatever Library.Collection says.
func LookBack(params LookBackParams) (LookBackResult, error) {
	if params.UTCOffsetMinutes < -MaxUTCOffsetMinutes || params.UTCOffsetMinutes > MaxUTCOffsetMinutes {
		return LookBackResult{}, ErrInvalidUTCOffset
	}
	library := params.Library
	library.Collection = visibilityutil.CollectionLibrary
	library.IncludeVideos = false
	empty := LookBackResult{Enabled: true, Photos: []LookBackPhoto{}}
	if library.Queries == nil {
		return empty, nil
	}
	settings, err := loadLookBackSettings(library.Ctx, library.Queries, params.UserID)
	if err != nil {
		return LookBackResult{}, err
	}
	if !settings.ShowsLookBack() {
		empty.Enabled = false
		return empty, nil
	}
	dismissed := make(map[string]bool, len(settings.LookBackDismissed))
	for _, key := range settings.LookBackDismissed {
		dismissed[key] = true
	}
	photos, err := libraryItems(library, false)
	if err != nil {
		return LookBackResult{}, err
	}
	taken, err := TakenDates(TakenDatesParams{Ctx: library.Ctx, Queries: library.Queries})
	if err != nil {
		return LookBackResult{}, err
	}

	zone := time.FixedZone("", params.UTCOffsetMinutes*60)
	today := params.Now.In(zone)
	matches := []LookBackPhoto{}
	for _, photo := range photos {
		at, ok := taken[DuplicatePhoto{DeviceSerial: photo.Serial, RelPath: accessutil.Canonical(photo.RelPath)}]
		if !ok || photo.IsVideo || dismissed[usersettingsutil.LookBackKey(photo.Serial, photo.RelPath)] {
			continue
		}
		if library.Keep != nil && !library.Keep(photo) {
			continue
		}
		photo.TakenAt = at.Unix()
		yearsAgo, gap, ok := lookBackGap(today, at.In(zone))
		if !ok {
			continue
		}
		matches = append(matches, LookBackPhoto{PhotoSummary: photo, YearsAgo: yearsAgo, SameDay: gap == 0})
	}
	slices.SortFunc(matches, func(a, b LookBackPhoto) int {
		if c := cmp.Compare(a.YearsAgo, b.YearsAgo); c != 0 {
			return c
		}
		if a.SameDay != b.SameDay {
			if a.SameDay {
				return -1
			}
			return 1
		}
		return cmp.Or(cmp.Compare(a.TakenAt, b.TakenAt), cmp.Compare(a.Serial, b.Serial), cmp.Compare(a.RelPath, b.RelPath))
	})
	total := len(matches)
	if total > MaxLookBackPhotos {
		matches = matches[:MaxLookBackPhotos]
	}
	return LookBackResult{Enabled: true, Photos: matches, Total: total}, nil
}

// DismissLookBackPhotoParams names the photo an account dismisses from its
// look-back.
type DismissLookBackPhotoParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
	Serial  string
	RelPath string
}

// DismissLookBackPhoto keeps a photo out of the account's look-back from now
// on, and reports whether it was not dismissed already. It is stored in the
// account's settings as usersettingsutil.LookBackKey writes it; past
// usersettingsutil.MaxLookBackDismissed the oldest dismissal makes way.
func DismissLookBackPhoto(params DismissLookBackPhotoParams) (bool, error) {
	settings, err := loadLookBackSettings(params.Ctx, params.Queries, params.UserID)
	if err != nil {
		return false, err
	}
	key := usersettingsutil.LookBackKey(params.Serial, params.RelPath)
	if slices.Contains(settings.LookBackDismissed, key) {
		return false, nil
	}
	settings.LookBackDismissed = append(settings.LookBackDismissed, key)
	if over := len(settings.LookBackDismissed) - usersettingsutil.MaxLookBackDismissed; over > 0 {
		settings.LookBackDismissed = settings.LookBackDismissed[over:]
	}
	if _, err := usersettingsutil.Save(params.Ctx, usersettingsutil.SaveParams{
		Queries: params.Queries, UserID: params.UserID, Settings: settings,
	}); err != nil {
		return false, fmt.Errorf("save look-back dismissal: %w", err)
	}
	return true, nil
}

// LookBackResponse is the caller's look-back: their photos from this day
// and this week in earlier years.
type LookBackResponse struct {
	// Enabled is false when the caller turned the look-back off in their
	// settings; photos is then empty.
	Enabled bool            `json:"enabled"`
	Photos  []LookBackPhoto `json:"photos"`
	// Total counts every match, the ones past the cap included.
	Total int `json:"total"`
}

func (r *router) getLookBack(c *gin.Context) *serverutil.Response {
	offset := 0
	if raw := c.Query("utcOffset"); raw != "" {
		parsed, err := strconv.Atoi(raw)
		if err != nil {
			return serverutil.BadRequest(fmt.Errorf("%w: %q", ErrInvalidUTCOffset, raw))
		}
		offset = parsed
	}
	library, resp := r.libraryParams(c)
	if resp != nil {
		return resp
	}
	result, err := LookBack(LookBackParams{
		Library:          library,
		UserID:           apiutil.OptionalCallerID(c),
		Now:              time.Now(),
		UTCOffsetMinutes: offset,
	})
	switch {
	case errors.Is(err, ErrInvalidUTCOffset):
		return serverutil.BadRequest(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(LookBackResponse(result))
}

// dismissLookBackPhotoRequest names the photo to dismiss.
type dismissLookBackPhotoRequest struct {
	// Serial is the photo's device, empty or left out for the internal drive.
	Serial string `json:"serial,omitempty"`
	// RelPath is the photo's path on its device.
	RelPath string `json:"relPath" binding:"required"`
}

func (r *router) dismissLookBackPhoto(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	var req dismissLookBackPhotoRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := apiutil.CheckAccess(access, req.Serial, req.RelPath, accessutil.Read, apiutil.ErrPhotoNotFound); resp != nil {
		return resp
	}
	if _, err := DismissLookBackPhoto(DismissLookBackPhotoParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  userID,
		Serial:  req.Serial,
		RelPath: req.RelPath,
	}); err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithStatusCode(204)
}

// loadLookBackSettings reads the account's settings, the zero Settings for
// a caller with no account.
func loadLookBackSettings(ctx context.Context, queries db.Querier, userID int64) (usersettingsutil.Settings, error) {
	if userID == 0 {
		return usersettingsutil.Settings{}, nil
	}
	result, err := usersettingsutil.Load(ctx, usersettingsutil.LoadParams{Queries: queries, UserID: userID})
	return result.Settings, err
}

// lookBackGap places a photo taken at taken against today: how many years
// back the week it falls in is, and how many days from that year's copy of
// today it was taken. ok is false when it is in no earlier year's week.
// Today's copy in the years either side of the photo's own is checked too,
// so a photo from the 2nd of January is in the week of a 30th of December.
func lookBackGap(today, taken time.Time) (yearsAgo, gap int, ok bool) {
	for year := taken.Year() - 1; year <= taken.Year()+1; year++ {
		if year >= today.Year() {
			break
		}
		day := today.Day()
		if today.Month() == time.February && day == 29 && time.Date(year, time.March, 0, 0, 0, 0, 0, time.UTC).Day() == 28 {
			day = 28
		}
		gap = civilDay(taken) - civilDay(time.Date(year, today.Month(), day, 0, 0, 0, 0, time.UTC))
		if gap >= -LookBackDays && gap <= LookBackDays {
			return today.Year() - year, gap, true
		}
	}
	return 0, 0, false
}

// civilDay numbers t's calendar date, read in t's own location, in days
// since the Unix epoch, so two dates subtract into the days between them.
func civilDay(t time.Time) int {
	return int(time.Date(t.Year(), t.Month(), t.Day(), 0, 0, 0, 0, time.UTC).Unix() / 86400)
}
