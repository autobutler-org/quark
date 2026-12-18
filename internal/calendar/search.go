package calendar

import (
	"context"
	"net/http"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

const (
	// MinSearchQueryLength is the shortest trimmed query SearchEvents accepts (#4825).
	MinSearchQueryLength = 2
	// MaxSearchResults caps how many matching events SearchEvents returns.
	MaxSearchResults = 50
)

// ErrInvalidSearchQuery reports a blank or single-character search query.
var ErrInvalidSearchQuery error = serverutil.NewHttpError(
	http.StatusBadRequest,
	"search query must be at least 2 characters",
)

// SearchEventsParams searches across the household calendar and every followed
// calendar for events whose title, location or notes contain Query.
type SearchEventsParams struct {
	Queries db.Querier
	Query   string
	// ViewerID is the signed-in caller; private events owned by anyone else
	// are excluded (#4840).
	ViewerID int64
	// Now anchors next and previous occurrences for repeating events; zero
	// uses the current UTC time.
	Now time.Time
	// Limit bounds how many events come back; values outside 1..MaxSearchResults
	// use MaxSearchResults.
	Limit int
}

// SearchResult is one matching event, with its surrounding occurrences when it
// repeats.
type SearchResult struct {
	Event Event
	// NextOccurrence is a repeating event's earliest non-excluded occurrence
	// at or after now (or on/after today for an all-day event), in UTC.
	// Nil for a one-off event or a series with no upcoming occurrence.
	NextOccurrence *time.Time
	// PreviousOccurrence is a repeating event's latest non-excluded occurrence
	// before now (or before today for an all-day event), in UTC.
	// Nil for a one-off event or a series that has not occurred yet.
	PreviousOccurrence *time.Time
}

// SearchEventsResult carries the matching calendar events.
type SearchEventsResult struct {
	Results []SearchResult
}

var searchLikeEscaper = strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`)

// searchLikePattern builds a lowercased LIKE pattern with '\' escaping so wildcards
// in user input match literally.
func searchLikePattern(q string) string {
	return "%" + searchLikeEscaper.Replace(strings.ToLower(q)) + "%"
}

// SearchEvents finds events across the household calendar and every followed
// calendar whose title, location or notes match Query case-insensitively (#4825).
// Repeating events carry their next occurrence at or after Now and their latest
// one before Now, computed without walking the whole series history.
func SearchEvents(ctx context.Context, params SearchEventsParams) (SearchEventsResult, error) {
	trimmed := strings.TrimSpace(params.Query)
	if utf8.RuneCountInString(trimmed) < MinSearchQueryLength {
		return SearchEventsResult{}, ErrInvalidSearchQuery
	}
	now := params.Now
	if now.IsZero() {
		now = time.Now().UTC()
	}
	limit := params.Limit
	if limit <= 0 || limit > MaxSearchResults {
		limit = MaxSearchResults
	}
	rows, err := params.Queries.SearchCalendarEvents(ctx, db.SearchCalendarEventsParams{
		Pattern: searchLikePattern(trimmed),
		// A day of slack keeps series whose RepeatUntil is today in another time zone.
		Today:    formatTime(now.UTC().Truncate(24 * time.Hour).Add(-24 * time.Hour)),
		ViewerID: params.ViewerID,
		Limit:    int64(limit),
	})
	if err != nil {
		return SearchEventsResult{}, err
	}
	results := make([]SearchResult, 0, len(rows))
	for _, row := range rows {
		event, err := fromRow(row.CalendarEvent, row.OwnerName, row.People)
		if err != nil {
			return SearchEventsResult{}, err
		}
		event.ReadOnly = row.Followed
		next, prev := occurrenceBounds(event, now)
		results = append(results, SearchResult{
			Event:              event,
			NextOccurrence:     next,
			PreviousOccurrence: prev,
		})
	}
	return SearchEventsResult{Results: results}, nil
}

// occurrenceBounds returns a repeating event's earliest occurrence at or after
// now and its latest occurrence before now, following ExpandEvent's time zone,
// repeat rules, RepeatUntil and ExcludedStarts without scanning past history.
func occurrenceBounds(e Event, now time.Time) (next, previous *time.Time) {
	if e.Repeat != RepeatDaily && e.Repeat != RepeatWeekly && e.Repeat != RepeatMonthly && e.Repeat != RepeatYearly {
		return nil, nil
	}
	zone := eventZone(e.TimeZone)
	first := eventFirstInZone(e, zone)
	cutoff := now.In(zone)
	if e.AllDay {
		cutoff = time.Date(cutoff.Year(), cutoff.Month(), cutoff.Day(), 0, 0, 0, 0, zone)
	}

	for k := firstStepFor(e, first, cutoff); ; k++ {
		starts, boundary := stepOccurrences(e, first, zone, k)
		if !withinRepeatUntil(e, boundary) {
			break
		}
		for _, start := range starts {
			if !withinRepeatUntil(e, start) {
				goto doneNext
			}
			if start.Before(cutoff) {
				continue
			}
			wire := occurrenceWireStart(e, start)
			if isExcluded(e.ExcludedStarts, wire) {
				continue
			}
			next = &wire
			goto doneNext
		}
	}
doneNext:

	// Clamp the backward search to RepeatUntil so an old finished series
	// jumps near its end instead of walking back from now.
	backFrom := cutoff
	if e.RepeatUntil != nil {
		untilEnd := time.Date(
			e.RepeatUntil.Year(), e.RepeatUntil.Month(), e.RepeatUntil.Day()+1,
			0, 0, 0, 0, zone,
		)
		if untilEnd.Before(backFrom) {
			backFrom = untilEnd
		}
	}
	kStop := firstStepFor(e, first, backFrom)
	for {
		_, boundary := stepOccurrences(e, first, zone, kStop)
		if !boundary.Before(cutoff) || !withinRepeatUntil(e, boundary) {
			break
		}
		kStop++
	}
	for k := kStop; k >= 0; k-- {
		starts, _ := stepOccurrences(e, first, zone, k)
		for i := len(starts) - 1; i >= 0; i-- {
			start := starts[i]
			if !start.Before(cutoff) || !withinRepeatUntil(e, start) {
				continue
			}
			wire := occurrenceWireStart(e, start)
			if isExcluded(e.ExcludedStarts, wire) {
				continue
			}
			previous = &wire
			goto donePrev
		}
	}
donePrev:
	return next, previous
}

func firstStepFor(e Event, first, target time.Time) int {
	interval := max(e.RepeatInterval, 1)
	switch e.Repeat {
	case RepeatDaily:
		return firstDailyStep(first, target, interval)
	case RepeatWeekly:
		return firstWeeklyStep(first, target, interval)
	case RepeatMonthly:
		return firstMonthlyStep(first, target, interval)
	case RepeatYearly:
		return firstYearlyStep(first, target, interval)
	default:
		return 0
	}
}

// stepOccurrences returns the chronological candidate occurrence starts in
// recurrence step k alongside the earliest boundary time of step k.
func stepOccurrences(e Event, first time.Time, zone *time.Location, k int) ([]time.Time, time.Time) {
	interval := max(e.RepeatInterval, 1)
	fy, fm, fd := first.Date()
	hour, minute, second := first.Clock()
	switch e.Repeat {
	case RepeatDaily:
		start := time.Date(fy, fm, fd+k*interval, hour, minute, second, 0, zone)
		return []time.Time{start}, start
	case RepeatWeekly:
		weekdays := effectiveWeekdays(e.RepeatWeekdays, first.Weekday())
		firstOffset := isoWeekdayOffset(first.Weekday())
		boundary := time.Date(fy, fm, fd+k*interval*7-firstOffset, 0, 0, 0, 0, zone)
		starts := make([]time.Time, 0, len(weekdays))
		for _, wd := range weekdays {
			delta := k*interval*7 + (isoWeekdayOffset(wd) - firstOffset)
			if delta < 0 {
				continue
			}
			starts = append(starts, time.Date(fy, fm, fd+delta, hour, minute, second, 0, zone))
		}
		return starts, boundary
	case RepeatMonthly:
		ty, tm, td, exists := monthlyOccurrenceDate(first, k*interval, e.RepeatMonthlyBy)
		boundary := time.Date(ty, tm, 1, 0, 0, 0, 0, zone)
		if !exists {
			return nil, boundary
		}
		return []time.Time{time.Date(ty, tm, td, hour, minute, second, 0, zone)}, boundary
	case RepeatYearly:
		ty, tm, td := yearlyOccurrenceDate(first, k*interval)
		start := time.Date(ty, tm, td, hour, minute, second, 0, zone)
		return []time.Time{start}, start
	default:
		return nil, first
	}
}

// withinRepeatUntil reports whether start's local date falls on or before e.RepeatUntil.
func withinRepeatUntil(e Event, start time.Time) bool {
	if e.RepeatUntil == nil {
		return true
	}
	year, month, day := start.Date()
	return !time.Date(year, month, day, 0, 0, 0, 0, time.UTC).After(*e.RepeatUntil)
}

// occurrenceWireStart converts an expanded occurrence start to the UTC wire
// representation: midnight UTC standing for the calendar date for an all-day
// event, or the UTC instant for a timed event.
func occurrenceWireStart(e Event, start time.Time) time.Time {
	if e.AllDay {
		year, month, day := start.Date()
		return time.Date(year, month, day, 0, 0, 0, 0, time.UTC)
	}
	return start.UTC()
}
