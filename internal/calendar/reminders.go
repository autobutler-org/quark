package calendar

import (
	"context"
	"github.com/autobutler-org/quark/internal/db"
	"slices"
	"time"
)

// reminderSlack is how far an all-day reminder, which keeps its time of day,
// can sit from one counted back from midnight in minutes: a daylight saving
// change, an hour nearly everywhere.
const reminderSlack = 3 * time.Hour

// Occurrence is one occurrence of an event, in the event's time zone.
type Occurrence struct {
	// Start and End are instants. An all-day occurrence runs from midnight
	// on its first date to midnight after its last, in the event's zone.
	Start time.Time
	End   time.Time
	// ReminderAt is when its reminder falls, or nil without one.
	ReminderAt *time.Time
}

// ExpandEventParams expands Event into the occurrences starting in [From, To).
type ExpandEventParams struct {
	Event Event
	From  time.Time
	To    time.Time
}

// ExpandEventResult carries the occurrences, by start.

// ExpandEvent turns a stored event into its occurrences starting in
// [From, To), following the app's rules (lib/utils/calendar_recurrence.dart)
// in the event's time zone rather than a viewer's. Every occurrence keeps the
// first one's local time of day, so 9 AM stays 9 AM on both sides of a
// daylight saving change. Daily, weekly, monthly and yearly step by
// RepeatInterval (default 1); weekly uses RepeatWeekdays (Monday-based weeks)
// or the start's weekday; monthly keeps the day of the month (skipping months
// without it) or a weekday position (RepeatMonthlyBy); yearly repeats on the
// same month and day with February 29 falling on February 28 in non-leap
// years; and a series stops after its RepeatUntil date on the zone's calendar.
// A one-off event is its own only occurrence.
//
// A timed reminder is ReminderMinutes before the start. An all-day one counts
// back from midnight on the clock, so 9 AM on the day is 9 AM on a 23-hour
// day too. An event with no zone, which iOS and Android still send, or one
// the zone database does not know is expanded in UTC.
func ExpandEvent(params ExpandEventParams) ([]Occurrence,

	error) {
	if err := checkRange(params.From, params.To); err != nil {
		return nil, err
	}
	return occurrences(params.Event, params.From, params.To), nil
}

// Reminder is one occurrence's reminder: Occurrence.ReminderAt is set.
type Reminder struct {
	Event      Event
	Occurrence Occurrence
}

// ListRemindersParams lists the reminders visible to ViewerID (0 sees only
// public events) falling due in [From, To).
type ListRemindersParams struct {
	Queries  db.Querier
	From     time.Time
	To       time.Time
	ViewerID int64
}

// ListRemindersResult carries the reminders, by when they fall due.

// ListReminders lists every reminder visible to ViewerID that falls due
// in [From, To), expanding repeating events as ExpandEvent does. Private
// events are included only for their owner (#4840). It does not
// know which were already sent: the caller asks for each span of time once.
func ListReminders(ctx context.Context, params ListRemindersParams) ([]Reminder,

	error) {
	if err := checkRange(params.From, params.To); err != nil {
		return nil, err
	}
	// An event can start a week after its reminder, or most of a day before
	// an all-day one's; the second day covers a date read in its own zone.
	const day = 24 * time.Hour
	events, err := listEvents(ctx, params.Queries,
		params.From.Add(-2*day), params.To.Add(MaxReminderMinutes*time.Minute+2*day), params.ViewerID)
	if err != nil {
		return nil, err
	}
	reminders := []Reminder{}
	for _, event := range events {
		if event.ReminderMinutes == nil {
			continue
		}
		lead := time.Duration(*event.ReminderMinutes) * time.Minute
		for _, o := range occurrences(event, params.From.Add(lead-reminderSlack), params.To.Add(lead+reminderSlack)) {
			if !o.ReminderAt.Before(params.From) && o.ReminderAt.Before(params.To) {
				reminders = append(reminders, Reminder{Event: event, Occurrence: o})
			}
		}
	}
	slices.SortStableFunc(reminders, func(a, b Reminder) int {
		return a.Occurrence.ReminderAt.Compare(*b.Occurrence.ReminderAt)
	})
	return reminders, nil
}

// Reminds reports whether account is reminded of the event (#4857): when
// the event is for it (IsFor: the whole household's, one naming it, or one
// naming nobody that it added), when the event names nobody and nobody added
// it (a followed calendar's, or one from before accounts), and with everyone,
// the account's CalendarRemindEveryone setting, always. The person who added
// an event for someone else is not reminded of it otherwise. The bell asks it
// directly; the app's copy is CalendarReminders.reminds in
// packages/quark_widgets, and the photo frame, which never shows a
// housemate's event (#3438), is reminded only of those that are for it.
func (e Event) Reminds(account int64, everyone bool) bool {
	if !e.VisibleTo(account) {
		return false
	}
	return everyone || e.IsFor(account) ||
		(e.OwnerID == 0 && !e.Household && len(e.People) == 0)
}

// DueRemindersParams asks which reminders UserID has due at Now.
type DueRemindersParams struct {
	Queries db.Querier
	// UserID is the account asking. It gets the reminders Event.Reminds
	// gives it.
	UserID int64
	// Everyone is the account's CalendarRemindEveryone setting (#4857): it
	// gets every event's reminder, not only those of the events it is for.
	Everyone bool
	// HiddenCalendars are the followed calendars the account hid (#4885),
	// whose reminders it does not get, as the Calendar page does not show
	// their events.
	HiddenCalendars []int64
	Now             time.Time
}

// DueRemindersResult is an account's due reminders and when that changes.
type DueRemindersResult struct {
	// Reminders are due at Now, by when they fell due.
	Reminders []Reminder
	// ChangesAt is the next time the list is different: a reminder falls
	// due or a due one stops being due. With neither within a day it is a
	// day after Now, so a caller that waits for it still looks again.
	ChangesAt time.Time
}

// dueLookahead is how far ahead DueReminders looks for the next reminder to
// fall due, and so the longest ChangesAt is after Now.
const dueLookahead = 24 * time.Hour

// DueReminders lists the reminders due at Now for UserID, by the app's rule
// (CalendarReminders.isDue in packages/quark_widgets): a reminder is due from
// its time until a timed occurrence starts, or until an all-day one's last
// date ends, so the bell and the Calendar page agree.
func DueReminders(ctx context.Context, params DueRemindersParams) (DueRemindersResult, error) {
	// The earliest a reminder still due can have fallen: a week before an
	// all-day occurrence of the longest length, and a day of slack for an
	// all-day date read in its own zone.
	furthestBack := MaxReminderMinutes*time.Minute + longestOccurrence + 24*time.Hour
	all, err := ListReminders(ctx, ListRemindersParams{
		Queries:  params.Queries,
		From:     params.Now.Add(-furthestBack),
		To:       params.Now.Add(dueLookahead),
		ViewerID: params.UserID,
	})
	if err != nil {
		return DueRemindersResult{}, err
	}
	result := DueRemindersResult{Reminders: []Reminder{}, ChangesAt: params.Now.Add(dueLookahead)}
	for _, r := range all {
		if !r.Event.Reminds(params.UserID, params.Everyone) ||
			(r.Event.ReadOnly && slices.Contains(params.HiddenCalendars, r.Event.CalendarID)) {
			continue
		}
		at := *r.Occurrence.ReminderAt
		if at.After(params.Now) {
			result.ChangesAt = earliest(result.ChangesAt, at)
			continue
		}
		until := r.Occurrence.Start
		if r.Event.AllDay {
			until = r.Occurrence.End
		}
		if until.After(params.Now) {
			result.Reminders = append(result.Reminders, r)
			result.ChangesAt = earliest(result.ChangesAt, until)
		}
	}
	return result, nil
}

func earliest(a, b time.Time) time.Time {
	if b.Before(a) {
		return b
	}
	return a
}

// occurrences is ExpandEvent without the range rules.
func occurrences(e Event, from, to time.Time) []Occurrence {
	zone := eventZone(e.TimeZone)
	first := eventFirstInZone(e, zone)
	length := e.End.Sub(e.Start)
	allDayDays := int(length / (24 * time.Hour))
	interval := max(e.RepeatInterval, 1)
	fromLocal := from.In(zone)
	fy, fm, fd := first.Date()
	hour, minute, second := first.Clock()

	var result []Occurrence
	emit := func(start time.Time) (stop bool) {
		year, month, day := start.Date()
		dateUTC := time.Date(year, month, day, 0, 0, 0, 0, time.UTC)
		if !start.Before(to) || (e.RepeatUntil != nil && dateUTC.After(*e.RepeatUntil)) {
			return true
		}
		excludedKey := start
		if e.AllDay {
			excludedKey = dateUTC
		}
		if !start.Before(from) && !isExcluded(e.ExcludedStarts, excludedKey) {
			end := start.Add(length)
			if e.AllDay {
				// The same number of dates, whatever their length in hours.
				end = start.AddDate(0, 0, allDayDays)
			}
			result = append(result, Occurrence{Start: start, End: end, ReminderAt: reminderAt(e, start)})
		}
		return false
	}

	switch e.Repeat {
	case RepeatDaily:
		for k := firstDailyStep(first, fromLocal, interval); ; k++ {
			if emit(time.Date(fy, fm, fd+k*interval, hour, minute, second, 0, zone)) {
				break
			}
		}
	case RepeatWeekly:
		weekdays := effectiveWeekdays(e.RepeatWeekdays, first.Weekday())
		firstOffset := isoWeekdayOffset(first.Weekday())
		for w := firstWeeklyStep(first, fromLocal, interval); ; w++ {
			done := false
			for _, wd := range weekdays {
				delta := w*interval*7 + (isoWeekdayOffset(wd) - firstOffset)
				if delta < 0 {
					continue
				}
				if emit(time.Date(fy, fm, fd+delta, hour, minute, second, 0, zone)) {
					done = true
					break
				}
			}
			if done {
				break
			}
		}
	case RepeatMonthly:
		for k := firstMonthlyStep(first, fromLocal, interval); ; k++ {
			ty, tm, td, exists := monthlyOccurrenceDate(first, k*interval, e.RepeatMonthlyBy)
			if !exists {
				monthStart := time.Date(ty, tm, 1, 0, 0, 0, 0, zone)
				monthStartUTC := time.Date(ty, tm, 1, 0, 0, 0, 0, time.UTC)
				if !monthStart.Before(to) || (e.RepeatUntil != nil && monthStartUTC.After(*e.RepeatUntil)) {
					break
				}
				continue
			}
			if emit(time.Date(ty, tm, td, hour, minute, second, 0, zone)) {
				break
			}
		}
	case RepeatYearly:
		for k := firstYearlyStep(first, fromLocal, interval); ; k++ {
			ty, tm, td := yearlyOccurrenceDate(first, k*interval)
			if emit(time.Date(ty, tm, td, hour, minute, second, 0, zone)) {
				break
			}
		}
	default:
		emit(first)
	}
	return result
}

// eventFirstInZone returns the event's first occurrence start in zone. An
// all-day event's stored date is midnight UTC; its day begins at zone's
// midnight.
func eventFirstInZone(e Event, zone *time.Location) time.Time {
	if e.AllDay {
		u := e.Start.UTC()
		return time.Date(u.Year(), u.Month(), u.Day(), 0, 0, 0, 0, zone)
	}
	return e.Start.In(zone)
}

// eventZone is the zone an event's occurrences are stepped in: its own, or
// UTC when it has none or the zone database does not know it. "Local" would
// be the server's zone, which says nothing about the event.
func eventZone(name string) *time.Location {
	if zone, err := time.LoadLocation(name); err == nil && name != "Local" {
		return zone
	}
	return time.UTC
}

// calendarDaysBetween counts whole calendar days from a's date to b's date,
// independent of daylight saving transitions and safe from Duration overflow.
func calendarDaysBetween(a, b time.Time) int {
	ay, am, ad := a.Date()
	by, bm, bd := b.Date()
	aDate := time.Date(ay, am, ad, 0, 0, 0, 0, time.UTC)
	bDate := time.Date(by, bm, bd, 0, 0, 0, 0, time.UTC)
	return int((bDate.Unix() - aDate.Unix()) / 86400)
}

// firstDailyStep returns a step k >= 0 such that occurrence k falls on a date
// before from's, jumping directly to the query range without walking.
func firstDailyStep(first, from time.Time, interval int) int {
	days := calendarDaysBetween(first, from)
	if days <= 1 {
		return 0
	}
	return (days - 1) / interval
}

// firstWeeklyStep returns a week-group index w >= 0 whose prior group ended at
// least two calendar days before from's date.
func firstWeeklyStep(first, from time.Time, interval int) int {
	days := calendarDaysBetween(first, from) + isoWeekdayOffset(first.Weekday())
	if days <= 1 {
		return 0
	}
	return (days - 1) / (interval * 7)
}

// firstMonthlyStep returns a month-group index k >= 0 before from's month.
func firstMonthlyStep(first, from time.Time, interval int) int {
	months := monthsBetween(first, from)
	if months <= 1 {
		return 0
	}
	return (months - 1) / interval
}

// firstYearlyStep returns a year-group index k >= 0 before from's year.
func firstYearlyStep(first, from time.Time, interval int) int {
	years := from.Year() - first.Year()
	if years <= 1 {
		return 0
	}
	return (years - 1) / interval
}

// effectiveWeekdays returns weekdays deduplicated in canonical Monday..Sunday
// order, falling back to fallback when empty.
func effectiveWeekdays(weekdays []time.Weekday, fallback time.Weekday) []time.Weekday {
	if len(weekdays) == 0 {
		return []time.Weekday{fallback}
	}
	var seen [7]bool
	for _, wd := range weekdays {
		if wd >= time.Sunday && wd <= time.Saturday {
			seen[isoWeekdayOffset(wd)] = true
		}
	}
	out := make([]time.Weekday, 0, len(weekdays))
	for i, present := range seen {
		if present {
			out = append(out, time.Weekday((i+1)%7))
		}
	}
	if len(out) == 0 {
		return []time.Weekday{fallback}
	}
	return out
}

// daysInMonth returns the number of days in (year, month).
func daysInMonth(year int, month time.Month) int {
	return time.Date(year, month+1, 0, 0, 0, 0, 0, time.UTC).Day()
}

// monthlyOccurrenceDate computes the calendar date of a monthly series'
// occurrence monthsAhead months after first, and whether that month has one.
func monthlyOccurrenceDate(first time.Time, monthsAhead int, by MonthlyBy) (year int, month time.Month, day int, exists bool) {
	target := time.Date(first.Year(), first.Month()+time.Month(monthsAhead), 1, 0, 0, 0, 0, time.UTC)
	ty, tm := target.Year(), target.Month()
	days := daysInMonth(ty, tm)
	switch by {
	case MonthlyByWeekday:
		nth := (first.Day()-1)/7 + 1
		firstWD := target.Weekday()
		td := 1 + (int(first.Weekday())-int(firstWD)+7)%7 + (nth-1)*7
		if td > days {
			return ty, tm, 0, false
		}
		return ty, tm, td, true
	case MonthlyByLastWeekday:
		lastWD := time.Date(ty, tm, days, 0, 0, 0, 0, time.UTC).Weekday()
		td := days - (int(lastWD)-int(first.Weekday())+7)%7
		return ty, tm, td, true
	default:
		if first.Day() > days {
			return ty, tm, 0, false
		}
		return ty, tm, first.Day(), true
	}
}

// yearlyOccurrenceDate computes the calendar date of a yearly series'
// occurrence yearsAhead years after first. February 29 falls on February 28 in
// non-leap years (#4814).
func yearlyOccurrenceDate(first time.Time, yearsAhead int) (year int, month time.Month, day int) {
	ty := first.Year() + yearsAhead
	tm := first.Month()
	return ty, tm, min(first.Day(), daysInMonth(ty, tm))
}

// reminderAt is when the reminder of e's occurrence at start falls, or nil
// without one.
func reminderAt(e Event, start time.Time) *time.Time {
	if e.ReminderMinutes == nil {
		return nil
	}
	at := start.Add(-time.Duration(*e.ReminderMinutes) * time.Minute)
	if e.AllDay {
		year, month, day := start.Date()
		at = time.Date(year, month, day, 0, -*e.ReminderMinutes, 0, 0, start.Location())
	}
	return &at
}
