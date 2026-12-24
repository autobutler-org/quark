// Package calendar owns calendar events, recurrence, reminders, iCalendar import/export, and HTTP routes.
package calendar

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"io"
	"net/http"
	"slices"
	"sort"
	"strings"
	"time"
	// Embed IANA timezone data for hosts without a system tzdata package.
	_ "time/tzdata"
	"unicode/utf8"
)

// Repeat is how an event repeats: never, or a simple preset.
type Repeat string

// The repeat presets. Weekly keeps the weekday of the first occurrence unless
// RepeatWeekdays names a set of weekdays, monthly keeps its day of the month
// (skipping months without it) unless RepeatMonthlyBy picks a weekday position,
// and yearly repeats on the same month and day (with February 29 falling on
// February 28 in non-leap years).
const (
	RepeatNone    Repeat = "none"
	RepeatDaily   Repeat = "daily"
	RepeatWeekly  Repeat = "weekly"
	RepeatMonthly Repeat = "monthly"
	RepeatYearly  Repeat = "yearly"
)

// MonthlyBy is how a monthly series picks its day in each month (#4814): by
// the start's day of the month (default), by its ordinal weekday (first
// Monday, fourth Thursday), or by the last such weekday of the month.
type MonthlyBy string

const (
	MonthlyByDate        MonthlyBy = ""
	MonthlyByWeekday     MonthlyBy = "weekday"
	MonthlyByLastWeekday MonthlyBy = "last_weekday"
)

// EventKind marks special calendar events that use a short form and display an
// age or year count on occurrences (#4820). Empty is an ordinary event.
type EventKind string

const (
	// KindEvent is an ordinary calendar event.
	KindEvent EventKind = ""
	// KindBirthday is an all-day yearly birthday event titled "[Name]'s birthday".
	KindBirthday EventKind = "birthday"
	// KindAnniversary is an all-day yearly anniversary event titled "[Name]'s anniversary".
	KindAnniversary EventKind = "anniversary"
)

// NoBirthYear is the sentinel year stored in a birthday or anniversary's first
// date when the year was omitted (#4820). 1604 is a Gregorian leap year, so
// February 29 stays valid across PostgreSQL, Go, Dart, JavaScript and
// iCalendar without a separate column.
const NoBirthYear = 1604

// The limits an event is held to.
const (
	MaxTitleLength    = 200
	MaxLocationLength = 500
	MaxNotesLength    = 10000
	MaxTimeZoneLength = 64
	// ColorCount is the number of event colors the app offers; ColorIndex
	// picks one of them. Migration 025 repeats this and the reminder bounds
	// below as CHECKs on calendar_events: change them together.
	ColorCount = 6
	// MaxReminderMinutes is a week before the start.
	MaxReminderMinutes = 7 * 24 * 60
	// MinAllDayReminderMinutes lets an all-day event's reminder fall on its
	// own day, up to a minute before midnight: -540 is 9 AM on the day.
	MinAllDayReminderMinutes = -(24*60 - 1)
	// MaxListRange bounds one ListEvents call.
	MaxListRange = 400 * 24 * time.Hour
	// MaxExcludedStarts is how many occurrence starts one series may skip.
	MaxExcludedStarts = 100
	// MaxRepeatInterval caps "every N" repeats (#4814).
	MaxRepeatInterval = 99
	// MaxPeople is how many accounts one event may name (#4833).
	MaxPeople = 100
	// DeletedRetentionDays is how long a soft-deleted event is kept before
	// Quark permanently removes it (#4828). Not configurable.
	DeletedRetentionDays = 30
	// DeletedRetention is DeletedRetentionDays as a duration.
	DeletedRetention = DeletedRetentionDays * 24 * time.Hour
)

// ErrInvalidEvent reports an event that breaks one of the rules above. It is
// wrapped with the rule that failed, and that text is the copy a client shows.
var ErrInvalidEvent error = serverutil.NewHttpError(http.StatusBadRequest, "invalid event")

// ErrReadOnlyEvent refuses a change to an event of a followed calendar
// (#4882): the calendar's owner keeps it, and the next refresh would undo the
// change anyway.
var ErrReadOnlyEvent error = serverutil.NewHttpError(http.StatusForbidden, "events from a followed calendar cannot be changed")

// ErrPrivateNotOwner refuses turning private on or off on an event the caller
// does not own (#4840).
var ErrPrivateNotOwner error = serverutil.NewHttpError(http.StatusForbidden, "only the event's owner can make it private")

// EventInput is what a caller sets on an event, for a create or an update.
type EventInput struct {
	Title    string
	Notes    string
	Location string
	Start    time.Time
	End      time.Time
	AllDay   bool
	// TimeZone is the IANA zone the event was made in, when the client knows
	// it, and empty when it does not; any other name is rejected. ExpandEvent
	// steps a series' occurrences in it.
	TimeZone string
	// Repeat is RepeatNone when empty.
	Repeat Repeat
	// RepeatInterval is how many periods (days, weeks, months or years) pass
	// between occurrences, 1 to MaxRepeatInterval (#4814). Zero defaults to 1,
	// and a one-off event stores 1.
	RepeatInterval int
	// RepeatWeekdays are the weekdays a weekly series repeats on (#4814).
	// Empty repeats on the first occurrence's weekday. Only valid for
	// RepeatWeekly; dropped on a one-off event.
	RepeatWeekdays []time.Weekday
	// RepeatMonthlyBy chooses whether a monthly series repeats by day of
	// month (MonthlyByDate), by ordinal weekday (MonthlyByWeekday) or by the
	// last such weekday (MonthlyByLastWeekday) (#4814). Only valid for
	// RepeatMonthly; dropped on a one-off event.
	RepeatMonthlyBy MonthlyBy
	// RepeatUntil is the last date an occurrence may start on, inclusive:
	// midnight UTC standing for that calendar date, like an all-day date. Nil
	// repeats forever. It must not fall before the first occurrence's date,
	// and a one-off event drops it.
	RepeatUntil *time.Time
	// ReminderMinutes counts back from Start; nil is no reminder.
	ReminderMinutes *int
	// ColorIndex is the color someone gave the event, 0 to ColorCount-1, or
	// nil for Automatic: the color of the people it is for (#4838).
	ColorIndex *int
	// ExcludedStarts are occurrence starts a series skips, UTC to the second.
	// Nil on a one-off event and on a series that skips nothing.
	ExcludedStarts []time.Time
	// People is who the event is for (#4833). Nil names nobody on a create
	// and keeps the event's people on an update.
	People *People
	// Kind marks a birthday or anniversary (#4820); empty is an ordinary event.
	Kind EventKind
	// Private restricts the event so only its owner can see or change it
	// (#4840). Nil defaults to false on a create and keeps the event's value
	// on an update.
	Private *bool
	// ClientUID is an optional client-generated idempotency key for creates
	// (#4890), at most MaxClientUIDLength characters. Ignored on updates.
	ClientUID string
}

// People is who an event is for (#4833): nobody in particular, some
// accounts, or the whole household. Naming someone is a label and a filter,
// not a permission: every account still sees and edits every non-private event
// (privacy is per event via Private, #4840).
type People struct {
	// Household is the whole household, accounts made later included. It
	// takes the place of Usernames, which it drops.
	Household bool
	// Usernames are the accounts the event names. Each must be an account
	// that is not still pending.
	Usernames []string
}

// Person is an account an event names.
type Person struct {
	ID       int64
	Username string
}

// Event is a stored event, or the first occurrence of a repeating one.
type Event struct {
	ID              int64
	CalendarID      int64
	Title           string
	Notes           string
	Location        string
	Start           time.Time
	End             time.Time
	AllDay          bool
	TimeZone        string
	Repeat          Repeat
	RepeatInterval  int
	RepeatWeekdays  []time.Weekday
	RepeatMonthlyBy MonthlyBy
	// RepeatUntil is the series' last date, or nil when it repeats forever.
	RepeatUntil     *time.Time
	ReminderMinutes *int
	// ColorIndex is the color someone gave the event, or nil for Automatic
	// (#4838); DisplayColor says which color that is.
	ColorIndex *int
	// OwnerID is the account that created the event, or 0 for an event made
	// before owners were recorded or whose account was deleted.
	OwnerID int64
	// OwnerName is that account's username, or empty with no owner.
	OwnerName string
	CreatedAt time.Time
	UpdatedAt time.Time
	// ExcludedStarts are the occurrence starts this series skips (#3215).
	ExcludedStarts []time.Time
	// ReadOnly is true for an event of a followed calendar (#4882).
	ReadOnly bool
	// ICalUID is the UID the event was imported under, empty for one made
	// in Quark (#4878).
	ICalUID string
	// ICalRecurrenceID is the occurrence of the ICalUID series an imported
	// changed occurrence replaces, or nil.
	ICalRecurrenceID *time.Time
	// Household says the event is for the whole household (#4833).
	Household bool
	// People are the accounts the event names, by username; none with
	// Household.
	People []Person
	// Kind marks a birthday or anniversary (#4820); empty is an ordinary event.
	Kind EventKind
	// Private restricts the event so it exists only for OwnerID (#4840).
	Private bool
	// SyncVersion is a monotonic server revision bumped on every change (#4890).
	SyncVersion int64
}

// VisibleTo reports whether account may see the event (#4840): public events
// are visible to everyone; private events exist only for their owner, with no
// exception for admins. An unowned private event (owner deleted) is visible to
// nobody.
func (e Event) VisibleTo(account int64) bool {
	return !e.Private || (e.OwnerID != 0 && e.OwnerID == account)
}

// OccurrenceTitle is the display title for an occurrence of e starting at
// occurrenceStart (#4820). Birthdays and anniversaries with a known starting
// year (any year other than NoBirthYear) and a positive age or year count
// read "[Name] turns [age]" or "[Name], [count] year(s)". Otherwise e.Title
// is returned unchanged.
func (e Event) OccurrenceTitle(occurrenceStart time.Time) string {
	if e.Kind == KindEvent {
		return e.Title
	}
	startYear := e.Start.UTC().Year()
	if startYear == NoBirthYear {
		return e.Title
	}
	count := occurrenceStart.Year() - startYear
	if count <= 0 {
		return e.Title
	}
	name := occasionName(e.Kind, e.Title)
	if name == "" {
		return e.Title
	}
	switch e.Kind {
	case KindBirthday:
		return fmt.Sprintf("%s turns %d", name, count)
	case KindAnniversary:
		if count == 1 {
			return fmt.Sprintf("%s, 1 year", name)
		}
		return fmt.Sprintf("%s, %d years", name, count)
	default:
		return e.Title
	}
}

// occasionName extracts the person or couple name from a birthday or
// anniversary event title ("[Name]'s birthday" / "[Name]'s anniversary").
func occasionName(kind EventKind, title string) string {
	trimmed := strings.TrimSpace(title)
	var noun string
	switch kind {
	case KindBirthday:
		noun = "birthday"
	case KindAnniversary:
		noun = "anniversary"
	default:
		return trimmed
	}
	for _, suffix := range []string{"'s " + noun, "\u2019s " + noun, "' " + noun, "\u2019 " + noun} {
		if len(trimmed) >= len(suffix) && strings.EqualFold(trimmed[len(trimmed)-len(suffix):], suffix) {
			return strings.TrimSpace(trimmed[:len(trimmed)-len(suffix)])
		}
	}
	return trimmed
}

// DeletedEvent is a soft-deleted calendar event in Recently deleted (#4828),
// carrying the event itself plus who deleted it and when.
type DeletedEvent struct {
	Event
	// DeletedAt is when the event was soft-deleted, in UTC.
	DeletedAt time.Time
	// DeletedByID is the account that deleted the event, or 0 if unknown or
	// the account was deleted.
	DeletedByID int64
	// DeletedByName is that account's username, or empty.
	DeletedByName string
}

// IsFor reports whether the event is for account: the whole household's, one
// that names it, or, naming nobody, one it created (#4833). A private event is
// never for anyone besides its owner.
func (e Event) IsFor(account int64) bool {
	if account == 0 || !e.VisibleTo(account) {
		return false
	}
	if e.Household {
		return true
	}
	if len(e.People) == 0 {
		return e.OwnerID == account
	}
	for _, person := range e.People {
		if person.ID == account {
			return true
		}
	}
	return false
}

// CreateEventParams adds an event to the default calendar.
type CreateEventParams struct {
	Queries db.Querier
	Input   EventInput
	// CreatedBy is the account creating the event, which owns it; 0 for none.
	CreatedBy int64
}

// CreateEventResult carries the created event and whether it matched an
// existing event by ClientUID (#4890).
type CreateEventResult struct {
	Event        Event
	Deduplicated bool
}

// CreateEvent validates Input and stores it on the default calendar.
func CreateEvent(ctx context.Context, params CreateEventParams) (CreateEventResult, error) {
	input, err := validate(params.Input)
	if err != nil {
		return CreateEventResult{}, err
	}
	private := input.Private != nil && *input.Private
	household, people, err := resolvePeople(ctx, params.Queries, input.People)
	if err != nil {
		return CreateEventResult{}, err
	}
	if err := checkPrivate(private, params.CreatedBy, household, people); err != nil {
		return CreateEventResult{}, err
	}
	calendar, err := params.Queries.GetDefaultCalendar(ctx)
	if err != nil {
		return CreateEventResult{}, err
	}
	if input.ClientUID != "" {
		existing, found, err := findEventByClientUID(ctx, params.Queries, calendar.ID, params.CreatedBy, input.ClientUID)
		if err != nil {
			return CreateEventResult{}, err
		}
		if found {
			return CreateEventResult{Event: existing, Deduplicated: true}, nil
		}
	}
	insert := createParams(calendar.ID, input)
	insert.ForHousehold = household
	insert.Private = private
	if input.ClientUID != "" {
		insert.ExternalUid = clientExternalUID(params.CreatedBy, input.ClientUID)
	}
	if params.CreatedBy != 0 {
		insert.CreatedBy = sql.NullInt64{Int64: params.CreatedBy, Valid: true}
	}
	row, err := params.Queries.CreateCalendarEvent(ctx, insert)
	if err != nil {
		return CreateEventResult{}, err
	}
	if err := setPeople(ctx, params.Queries, row.ID, people); err != nil {
		return CreateEventResult{}, err
	}
	// Read it back for the owner's and people's names, which the insert
	// cannot return.
	got, err := GetEvent(ctx, GetEventParams{Queries: params.Queries, ID: row.ID, ViewerID: params.CreatedBy})
	return CreateEventResult{Event: got.Event}, err
}

// GetEventParams reads one event visible to ViewerID (0 sees only public events).
type GetEventParams struct {
	Queries  db.Querier
	ID       int64
	ViewerID int64
}

// GetEventResult carries the event.
type GetEventResult struct {
	Event Event
}

// GetEvent reads one event. A missing event, or a private event owned by
// another account, is sql.ErrNoRows.
func GetEvent(ctx context.Context, params GetEventParams) (GetEventResult, error) {
	row, err := params.Queries.GetCalendarEvent(ctx, db.GetCalendarEventParams{
		ID:       params.ID,
		ViewerID: params.ViewerID,
	})
	if err != nil {
		return GetEventResult{}, err
	}
	event, err := fromRow(row.CalendarEvent, row.OwnerName, row.People)
	event.ReadOnly = row.Followed
	return GetEventResult{Event: event}, err
}

// requireWritable is sql.ErrNoRows for a missing event (or a private event not
// owned by callerID) and ErrReadOnlyEvent for one of a followed calendar.
func requireWritable(ctx context.Context, q db.Querier, id, callerID int64) error {
	got, err := GetEvent(ctx, GetEventParams{Queries: q, ID: id, ViewerID: callerID})
	if err == nil && got.Event.ReadOnly {
		return ErrReadOnlyEvent
	}
	return err
}

// ListEventsParams lists the events visible to ViewerID (0 sees only public
// events) that may have an occurrence in [From, To).
type ListEventsParams struct {
	Queries  db.Querier
	From     time.Time
	To       time.Time
	ViewerID int64
}

// ListEventsResult carries the events, by start.
type ListEventsResult struct {
	Events []Event
}

// ListEvents lists, across the household's calendar and every followed one,
// the one-off events overlapping [From, To) and every
// repeating event with an occurrence there, however long ago its series began
// (#2535); a series that ended before the range is left out. Private events
// are returned only to their owner (#4840). The range is widened by a day each
// way so an all-day event, whose date means midnight wherever it is read, is
// not missed at the edges, and so a series the app expands in local time is
// not missed either; the app narrows it again.
func ListEvents(ctx context.Context, params ListEventsParams) (ListEventsResult, error) {
	if err := checkRange(params.From, params.To); err != nil {
		return ListEventsResult{}, err
	}
	events, err := listEvents(ctx, params.Queries, params.From, params.To, params.ViewerID)
	return ListEventsResult{Events: events}, err
}

// UpdateEventParams replaces an event's fields. For a repeating event that is
// the whole series, exclusions included. One occurrence moves through
// MoveEvent, which keeps this row and stores the new time beside it. The
// owner stays the account that created it, whoever edits it. Input.People nil
// keeps the event's people, and Input.Private nil keeps its privacy, so an app
// that does not send them loses none.
type UpdateEventParams struct {
	Queries             db.Querier
	ID                  int64
	CallerID            int64
	Input               EventInput
	ExpectedSyncVersion *int64
}

// UpdateEventResult carries the updated event and whether it was private before
// the update.
type UpdateEventResult struct {
	Event      Event
	WasPrivate bool
}

// UpdateEvent validates Input and replaces the event's fields with it. A
// missing event, or a private event owned by another account, is sql.ErrNoRows,
// one of a followed calendar ErrReadOnlyEvent, and a stale ExpectedSyncVersion
// returns *SyncConflictError with the live event (#4890).
func UpdateEvent(ctx context.Context, params UpdateEventParams) (UpdateEventResult, error) {
	if params.ExpectedSyncVersion != nil && *params.ExpectedSyncVersion < 0 {
		return UpdateEventResult{}, invalid("expectedSyncVersion must not be negative")
	}
	input, err := validate(params.Input)
	if err != nil {
		return UpdateEventResult{}, err
	}
	current, err := GetEvent(ctx, GetEventParams{Queries: params.Queries, ID: params.ID, ViewerID: params.CallerID})
	if err != nil {
		return UpdateEventResult{}, err
	}
	if current.Event.ReadOnly {
		return UpdateEventResult{}, ErrReadOnlyEvent
	}
	if params.ExpectedSyncVersion != nil && current.Event.SyncVersion != *params.ExpectedSyncVersion {
		return UpdateEventResult{}, &SyncConflictError{Current: current.Event}
	}
	private := current.Event.Private
	if input.Private != nil {
		private = *input.Private
	}
	if private != current.Event.Private {
		if current.Event.OwnerID == 0 {
			return UpdateEventResult{}, invalid("an event with no owner cannot be private")
		}
		if current.Event.OwnerID != params.CallerID {
			return UpdateEventResult{}, ErrPrivateNotOwner
		}
	}
	if input.People == nil {
		input.People = peopleOf(current.Event)
	}
	household, people, err := resolvePeople(ctx, params.Queries, input.People)
	if err != nil {
		return UpdateEventResult{}, err
	}
	if err := checkPrivate(private, current.Event.OwnerID, household, people); err != nil {
		return UpdateEventResult{}, err
	}
	update := updateParams(params.ID, input)
	update.ForHousehold = household
	update.Private = private
	update.ViewerID = params.CallerID
	if params.ExpectedSyncVersion != nil {
		update.CheckSyncVersion = true
		update.ExpectedSyncVersion = *params.ExpectedSyncVersion
	}
	updatedRow, err := params.Queries.UpdateCalendarEvent(ctx, update)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) && params.ExpectedSyncVersion != nil {
			latest, getErr := GetEvent(ctx, GetEventParams{Queries: params.Queries, ID: params.ID, ViewerID: params.CallerID})
			if getErr == nil {
				return UpdateEventResult{}, &SyncConflictError{Current: latest.Event}
			}
			return UpdateEventResult{}, getErr
		}
		return UpdateEventResult{}, err
	}
	if !current.Event.Private && private {
		// Record a tombstone so other accounts syncing incrementally remove
		// this event from their phones without learning any private details (#4890).
		if err := params.Queries.RecordCalendarSyncTombstone(ctx, db.RecordCalendarSyncTombstoneParams{
			EventID:            updatedRow.ID,
			SyncVersion:        updatedRow.SyncVersion,
			HiddenFromNonOwner: true,
			OwnerID:            sql.NullInt64{Int64: current.Event.OwnerID, Valid: current.Event.OwnerID != 0},
		}); err != nil {
			return UpdateEventResult{}, err
		}
	}
	if err := setPeople(ctx, params.Queries, params.ID, people); err != nil {
		return UpdateEventResult{}, err
	}
	got, err := GetEvent(ctx, GetEventParams{Queries: params.Queries, ID: params.ID, ViewerID: params.CallerID})
	return UpdateEventResult{Event: got.Event, WasPrivate: current.Event.Private}, err
}

// DeleteEventParams soft-deletes an event, every occurrence of it included.
type DeleteEventParams struct {
	Queries  db.Querier
	ID       int64
	CallerID int64
	// DeletedBy is the account deleting the event; falls back to CallerID when 0.
	DeletedBy int64
}

// DeleteEventResult is empty: a delete either happened or returned an error.

// DeleteEvent marks the event deleted so it can be undone or restored for
// DeletedRetentionDays (30) days (#4828). A missing or already-deleted event,
// or a private event owned by another account (#4840), is sql.ErrNoRows, and
// one of a followed calendar ErrReadOnlyEvent.
func DeleteEvent(ctx context.Context, params DeleteEventParams) error {
	if err := requireWritable(ctx, params.Queries, params.ID, params.CallerID); err != nil {
		return err
	}
	deletedByID := params.DeletedBy
	if deletedByID == 0 {
		deletedByID = params.CallerID
	}
	var deletedBy sql.NullInt64
	if deletedByID != 0 {
		deletedBy = sql.NullInt64{Int64: deletedByID, Valid: true}
	}
	n, err := params.Queries.SoftDeleteCalendarEvent(ctx, db.SoftDeleteCalendarEventParams{
		ID:        params.ID,
		DeletedBy: deletedBy,
		ViewerID:  params.CallerID,
	})
	if err != nil {
		return err
	}
	if n == 0 {
		return sql.ErrNoRows
	}
	return nil
}

// ListDeletedEventsParams lists soft-deleted calendar events visible to
// ViewerID (0 sees only public deleted events).
type ListDeletedEventsParams struct {
	Queries  db.Querier
	ViewerID int64
}

// ListDeletedEventsResult carries the soft-deleted events, newest deleted first.
type ListDeletedEventsResult struct {
	Events []DeletedEvent
}

// ListDeletedEvents returns every soft-deleted calendar event visible to
// ViewerID, newest deleted first, with who deleted each (#4828, #4840).
func ListDeletedEvents(ctx context.Context, params ListDeletedEventsParams) (ListDeletedEventsResult, error) {
	rows, err := params.Queries.ListDeletedCalendarEvents(ctx, params.ViewerID)
	if err != nil {
		return ListDeletedEventsResult{}, err
	}
	events := make([]DeletedEvent, 0, len(rows))
	for _, row := range rows {
		event, err := fromRow(row.CalendarEvent, row.OwnerName, row.People)
		if err != nil {
			return ListDeletedEventsResult{}, err
		}
		event.ReadOnly = row.Followed
		events = append(events, DeletedEvent{
			Event:         event,
			DeletedAt:     row.CalendarEvent.DeletedAt.Time,
			DeletedByID:   row.CalendarEvent.DeletedBy.Int64,
			DeletedByName: row.DeletedByName,
		})
	}
	return ListDeletedEventsResult{Events: events}, nil
}

// RestoreEventParams brings a soft-deleted calendar event back.
type RestoreEventParams struct {
	Queries  db.Querier
	ID       int64
	ViewerID int64
}

// RestoreEventResult carries the restored event.
type RestoreEventResult struct {
	Event Event
}

// RestoreEvent brings a soft-deleted calendar event back as it was (#4828).
// A missing, not-deleted, or another account's private event (#4840) is
// sql.ErrNoRows.
func RestoreEvent(ctx context.Context, params RestoreEventParams) (RestoreEventResult, error) {
	n, err := params.Queries.RestoreCalendarEvent(ctx, db.RestoreCalendarEventParams{
		ID:       params.ID,
		ViewerID: params.ViewerID,
	})
	if err != nil {
		return RestoreEventResult{}, err
	}
	if n == 0 {
		return RestoreEventResult{}, sql.ErrNoRows
	}
	got, err := GetEvent(ctx, GetEventParams(params))
	return RestoreEventResult(got), err
}

// PurgeDeletedEventsParams permanently removes soft-deleted events older than
// DeletedRetention.
type PurgeDeletedEventsParams struct {
	Queries db.Querier
	// Now overrides time.Now for tests; nil uses time.Now.
	Now func() time.Time
}

// PurgeDeletedEventsResult counts how many expired deleted events were removed.
type PurgeDeletedEventsResult struct {
	Purged int64
}

// PurgeDeletedEvents permanently removes calendar events deleted more than
// DeletedRetentionDays (30) days ago (#4828).
func PurgeDeletedEvents(ctx context.Context, params PurgeDeletedEventsParams) (PurgeDeletedEventsResult, error) {
	now := params.Now
	if now == nil {
		now = time.Now
	}
	cutoff := now().UTC().Add(-DeletedRetention)
	n, err := params.Queries.PurgeDeletedCalendarEvents(ctx, cutoff)
	if err != nil {
		return PurgeDeletedEventsResult{}, err
	}
	if _, err := params.Queries.PurgeCalendarSyncTombstones(ctx, cutoff); err != nil {
		return PurgeDeletedEventsResult{}, err
	}
	return PurgeDeletedEventsResult{Purged: n}, nil
}

// How much of a repeating event a drag, edit or delete affects (#3215, #4816).
const (
	// ScopeOne applies to one occurrence: skips it on the series (and stores
	// a one-off on a move or update).
	ScopeOne = "one"
	// ScopeFollowing applies to that occurrence and every one after it: ends
	// the series the day before (and starts a new series on a move or update).
	// On the first occurrence it applies to the whole series.
	ScopeFollowing = "following"
	// ScopeAll applies to the whole series.
	ScopeAll = "all"

	// MoveThisEvent skips that occurrence and stores the new time as a one-off.
	MoveThisEvent = ScopeOne
	// MoveFollowing ends the series the day before that occurrence and starts
	// a new series at the new time. The first occurrence moves the whole series.
	MoveFollowing = ScopeFollowing
	// MoveAllEvents moves every occurrence, the series' own start included.
	MoveAllEvents = ScopeAll
)

// OccurrenceChangeResult carries the original series after a scoped update or
// delete, plus the one-off or new series when the change created one. Series
// is nil when the operation deleted the series itself (#4816).
type OccurrenceChangeResult struct {
	Series     *Event
	Created    *Event
	WasPrivate bool
}

// UpdateEventOccurrenceParams changes one occurrence of event ID, that
// occurrence and every one after it, or the whole series (#4816). Scope is
// ScopeOne, ScopeFollowing, ScopeAll, or empty (treated as ScopeAll).
type UpdateEventOccurrenceParams struct {
	Database            *db.DatabaseSqlc
	ID                  int64
	CallerID            int64
	Scope               string
	OccurrenceStart     time.Time
	Input               EventInput
	ExpectedSyncVersion *int64
}

// UpdateEventOccurrence applies Scope to update an event. The series and
// anything it creates commit together. A missing event is sql.ErrNoRows, one
// of a followed calendar is ErrReadOnlyEvent, and a bad scope or an
// OccurrenceStart that is not an occurrence of the series is ErrInvalidEvent.
// A one-off event ignores Scope.
func UpdateEventOccurrence(ctx context.Context, params UpdateEventOccurrenceParams) (OccurrenceChangeResult, error) {
	if params.Database == nil || params.Database.Db == nil {
		return OccurrenceChangeResult{}, errors.New("calendar update needs a database")
	}
	var result OccurrenceChangeResult
	err := db.InTx(ctx, params.Database.Db, func(q db.Querier) error {
		var err error
		result, err = updateEventOccurrence(ctx, q, params)
		return err
	})
	return result, err
}

// DeleteEventOccurrenceParams deletes one occurrence of event ID, that
// occurrence and every one after it, or the whole series (#4816). Scope is
// ScopeOne, ScopeFollowing, ScopeAll, or empty (treated as ScopeAll).
type DeleteEventOccurrenceParams struct {
	Database        *db.DatabaseSqlc
	ID              int64
	CallerID        int64
	Scope           string
	OccurrenceStart time.Time
	// DeletedBy is the user ID that deleted the series; 0 leaves deleted_by unset.
	DeletedBy int64
}

// DeleteEventOccurrence applies Scope to delete an event or part of a series
// in one transaction. A missing event is sql.ErrNoRows, one of a followed
// calendar is ErrReadOnlyEvent, and a bad scope or an OccurrenceStart that is
// not an occurrence of the series is ErrInvalidEvent. A one-off event ignores
// Scope.
func DeleteEventOccurrence(ctx context.Context, params DeleteEventOccurrenceParams) (OccurrenceChangeResult, error) {
	if params.Database == nil || params.Database.Db == nil {
		return OccurrenceChangeResult{}, errors.New("calendar delete needs a database")
	}
	var result OccurrenceChangeResult
	err := db.InTx(ctx, params.Database.Db, func(q db.Querier) error {
		var err error
		result, err = deleteEventOccurrence(ctx, q, params)
		return err
	})
	return result, err
}

// MoveEventParams moves the occurrence of ID that starts at OccurrenceStart
// so that it runs from Start to End. Scope is MoveThisEvent, MoveFollowing
// or MoveAllEvents.
type MoveEventParams struct {
	Database        *db.DatabaseSqlc
	ID              int64
	CallerID        int64
	Scope           string
	OccurrenceStart time.Time
	Start           time.Time
	End             time.Time
}

// MoveEventResult carries the original series after the move. Created is the
// one-off or the new series, and nil when the move only changed the original.
type MoveEventResult struct {
	Series  Event
	Created *Event
}

// MoveEvent applies Scope to one repeating event. The series and anything it
// creates commit together. A missing event is sql.ErrNoRows.
func MoveEvent(ctx context.Context, params MoveEventParams) (MoveEventResult, error) {
	if params.Database == nil || params.Database.Db == nil {
		return MoveEventResult{}, errors.New("calendar move needs a database")
	}
	var result MoveEventResult
	err := db.InTx(ctx, params.Database.Db, func(q db.Querier) error {
		var err error
		result, err = moveEvent(ctx, q, params)
		return err
	})
	return result, err
}

// ErrInvalidICal reports an import body that is not an iCalendar file: it has
// no BEGIN:VCALENDAR.
var ErrInvalidICal = errors.New("not an iCalendar file")

// ExportICalParams writes the events of the default calendar visible to
// ViewerID (0 exports only public events) to Writer.
type ExportICalParams struct {
	Queries  db.Querier
	Writer   io.Writer
	ViewerID int64
}

// ExportICalResult counts the events written.
type ExportICalResult struct {
	Events int
}

// ExportICal writes the default calendar's events visible to ViewerID to Writer
// as an RFC 5545 VCALENDAR, one VEVENT per stored event, streamed event by
// event. Private events are included only for their owner (#4840). Each event's
// UID is stable, so a subscribing app updates an event rather than adding it
// again. A series' preset becomes its RRULE and its skipped starts EXDATEs.
// An event's reminder becomes a display VALARM at the same lead time; colors
// are not exported.
func ExportICal(ctx context.Context, params ExportICalParams) (ExportICalResult, error) {
	calendar, err := params.Queries.GetDefaultCalendar(ctx)
	if err != nil {
		return ExportICalResult{}, err
	}
	rows, err := params.Queries.ListCalendarEvents(ctx, db.ListCalendarEventsParams{
		CalendarID: calendar.ID,
		ViewerID:   params.ViewerID,
	})
	if err != nil {
		return ExportICalResult{}, err
	}
	return ExportICalResult{Events: len(rows)}, writeICal(params.Writer, calendar.Name, rows)
}

// ImportICalParams stores the events of the iCalendar on Reader, owned by
// CreatedBy (0 for none). The caller bounds the reader's size.
type ImportICalParams struct {
	Database  *db.DatabaseSqlc
	Reader    io.Reader
	CreatedBy int64
}

// ImportICalResult counts what an import did with each event in the file.
type ImportICalResult struct {
	// Imported counts the events added.
	Imported int
	// Updated counts the events already on the calendar that the file's
	// copy changed.
	Updated int
	// Unchanged counts the events already on the calendar as the file has
	// them.
	Unchanged int
	// Removed counts the events the file marks cancelled, deleted.
	Removed int
	// Skipped counts the events left out, by why (#4880).
	Skipped ICalSkipped
	// LeftOut names up to MaxLeftOut events of each reason worth a person's
	// look, SkipRepeat and SkipUnreadable, in file order, so the important
	// ones can be added by hand. Nothing else of a skipped event is kept.
	LeftOut []LeftOutEvent
}

// SkipReason is why an import left an event out (#4880).
type SkipReason string

// The reasons an import leaves an event out. A client words them; the
// Quark sends the code.
const (
	// SkipRepeat is a rule the repeat presets cannot express: hourly, an
	// interval over 99, multiple BYMONTHDAY values, or a yearly BYDAY rule.
	SkipRepeat SkipReason = "repeat"
	// SkipCancelled is an event the file marks cancelled that is not on the
	// calendar to remove.
	SkipCancelled SkipReason = "cancelled"
	// SkipUnreadable is an event that cannot be read as one: no start, no
	// title, an end before its start, a repeat end that is not a date.
	SkipUnreadable SkipReason = "unreadable"
)

// MaxLeftOut is how many events of one reason ImportICalResult.LeftOut
// names: a report, not an editor.
const MaxLeftOut = 20

// ICalSkipped counts an import's skipped events by reason.
type ICalSkipped struct {
	Repeat     int
	Cancelled  int
	Unreadable int
}

// Total is every skipped event.
func (s ICalSkipped) Total() int {
	return s.Repeat + s.Cancelled + s.Unreadable
}

// LeftOutEvent is a skipped event as the import reports it: why, its title,
// and its start when one was read.
type LeftOutEvent struct {
	Reason SkipReason
	Title  string
	// Start is nil when the file gives none that can be read. An all-day
	// start is midnight UTC on its date.
	Start  *time.Time
	AllDay bool
}

// skip counts event as left out for reason, naming it while its reason has
// fewer than MaxLeftOut named.
func (r *ImportICalResult) skip(reason SkipReason, event EventInput) {
	count := &r.Skipped.Unreadable
	switch reason {
	case SkipRepeat:
		count = &r.Skipped.Repeat
	case SkipCancelled:
		count = &r.Skipped.Cancelled
	}
	if *count++; reason == SkipCancelled || *count > MaxLeftOut {
		return
	}
	left := LeftOutEvent{Reason: reason, Title: strings.TrimSpace(event.Title), AllDay: event.AllDay}
	if !event.Start.IsZero() {
		start := event.Start.UTC()
		left.Start = &start
	}
	r.LeftOut = append(r.LeftOut, left)
}

// Changed is whether the import changed the calendar.
func (r ImportICalResult) Changed() bool {
	return r.Imported+r.Updated+r.Removed > 0
}

// ImportICal stores every VEVENT on Reader on the default calendar, in one
// transaction. An event keeps its UID (#4878): one whose UID, and
// RECURRENCE-ID for a changed occurrence, is already on the calendar is
// updated to the file's copy, the file winning, and a cancelled one is
// deleted. An event with no such match that has the title, start, end and
// all-day flag of an event without a UID is that event, so a file
// imported before UIDs were kept does not duplicate; it takes the UID. A rule
// the presets cannot express (hourly, intervals over 99, multi-date
// BYMONTHDAY, or yearly BYDAY), a cancelled event with no match and one that
// cannot be read are skipped and counted by SkipReason (#4880). An added
// event's first display alarm timed from its start, within what a reminder
// allows, is its reminder. A modified occurrence (RECURRENCE-ID) is
// stored as a one-off and skipped by its series. A body with no VCALENDAR is
// ErrInvalidICal.
func ImportICal(ctx context.Context, params ImportICalParams) (ImportICalResult, error) {
	if params.Database == nil || params.Database.Db == nil {
		return ImportICalResult{}, errors.New("calendar import needs a database")
	}
	events, err := parseICal(params.Reader)
	if err != nil {
		return ImportICalResult{}, err
	}
	var result ImportICalResult
	err = db.InTx(ctx, params.Database.Db, func(q db.Querier) error {
		var err error
		result, err = storeICalEvents(ctx, q, events, params.CreatedBy)
		return err
	})
	return result, err
}

// storedTimeLayout is how a time is written to calendar_events: UTC, to the
// second, so text comparison in SQL orders it the same as time does.
const storedTimeLayout = "2006-01-02T15:04:05Z"

// untilSlack is how long after midnight UTC on its RepeatUntil date a timed
// series' last occurrence can start: that date ends a day later, half a day
// later still in the westernmost zone, and an occurrence stepped in UTC can
// sit an hour from the app's local one across a daylight saving change.
const untilSlack = 2 * 24 * time.Hour

// longestOccurrence is the most one occurrence of a repeating event can last:
// a year (365 days), which keeps ListCalendarEventsInRange's cutoff and
// DueReminders' look-back bounded inside MaxListRange.
const longestOccurrence = 365 * 24 * time.Hour

// invalid wraps ErrInvalidEvent with the rule that failed.
func invalid(rule string) error {
	return fmt.Errorf("%w: %s", ErrInvalidEvent, rule)
}

// validate checks input against the event rules and returns it normalized: the
// title trimmed, the times in UTC, and an empty repeat made RepeatNone.
func validate(input EventInput) (EventInput, error) {
	input.Title = strings.TrimSpace(input.Title)
	clientUID, err := validateClientUID(input.ClientUID)
	if err != nil {
		return input, err
	}
	input.ClientUID = clientUID
	input.Start = input.Start.UTC()
	input.End = input.End.UTC()
	if input.Repeat == "" {
		input.Repeat = RepeatNone
	}
	if !isKnownKind(input.Kind) {
		return input, invalid("kind must be empty, birthday or anniversary")
	}
	if !isKnownRepeat(input.Repeat) {
		return input, invalid("repeat must be none, daily, weekly, monthly or yearly")
	}
	if input.Repeat == RepeatNone {
		input.RepeatUntil = nil
		input.RepeatMonthlyBy = MonthlyByDate
	}
	if input.RepeatInterval < 0 || input.RepeatInterval > MaxRepeatInterval {
		return input, invalid(fmt.Sprintf("repeatInterval must be between 1 and %d", MaxRepeatInterval))
	}
	if input.Repeat == RepeatNone || input.RepeatInterval == 0 {
		input.RepeatInterval = 1
	}
	weekdays, err := normalizeWeekdays(input.Repeat, input.RepeatWeekdays)
	if err != nil {
		return input, err
	}
	input.RepeatWeekdays = weekdays
	if input.RepeatMonthlyBy == "date" {
		input.RepeatMonthlyBy = MonthlyByDate
	}
	switch input.RepeatMonthlyBy {
	case MonthlyByDate:
	case MonthlyByWeekday, MonthlyByLastWeekday:
		if input.Repeat != RepeatMonthly {
			return input, invalid("repeatMonthlyBy is only allowed for monthly repeats")
		}
	default:
		return input, invalid("repeatMonthlyBy must be date, weekday or last_weekday")
	}
	excluded, err := normalizeExclusions(input.Repeat, input.AllDay, input.ExcludedStarts)
	if err != nil {
		return input, err
	}
	input.ExcludedStarts = excluded

	switch {
	case input.Title == "":
		return input, invalid("a title is required")
	case utf8.RuneCountInString(input.Title) > MaxTitleLength:
		return input, invalid(fmt.Sprintf("the title can be at most %d characters", MaxTitleLength))
	case utf8.RuneCountInString(input.Location) > MaxLocationLength:
		return input, invalid(fmt.Sprintf("the location can be at most %d characters", MaxLocationLength))
	case utf8.RuneCountInString(input.Notes) > MaxNotesLength:
		return input, invalid(fmt.Sprintf("the notes can be at most %d characters", MaxNotesLength))
	case len(input.TimeZone) > MaxTimeZoneLength:
		return input, invalid("the time zone name is too long")
	case input.TimeZone != "" && !isIANAZone(input.TimeZone):
		return input, invalid("the time zone must be an IANA name, like America/New_York")
	case input.Start.IsZero() || input.End.IsZero():
		return input, invalid("a start and an end are required")
	case !input.End.After(input.Start):
		return input, invalid("the event must end after it starts")
	case input.ColorIndex != nil && (*input.ColorIndex < 0 || *input.ColorIndex >= ColorCount):
		return input, invalid(fmt.Sprintf("the color must be between 0 and %d", ColorCount-1))
	}

	if input.AllDay && (!isMidnight(input.Start) || !isMidnight(input.End)) {
		return input, invalid("an all-day event starts and ends at midnight")
	}

	if input.Kind != KindEvent {
		if !input.AllDay {
			return input, invalid("a birthday or anniversary must be an all-day event")
		}
		if input.Repeat != RepeatYearly || input.RepeatInterval != 1 {
			return input, invalid("a birthday or anniversary must repeat every year")
		}
	}

	if gap := shortestRepeatGap(input.Repeat, input.RepeatInterval, input.RepeatWeekdays); gap > 0 {
		duration := input.End.Sub(input.Start)
		if duration > gap {
			return input, invalid("a repeating event must end before it repeats")
		}
		if duration > longestOccurrence {
			return input, invalid("a repeating event can last at most 365 days")
		}
	}

	if until := input.RepeatUntil; until != nil {
		utc := until.UTC()
		input.RepeatUntil = &utc
		// A timed start's date is its viewer's, which can be the UTC date
		// before; the westernmost zone is 12 hours behind.
		first := input.Start
		if !input.AllDay {
			first = first.Add(-12 * time.Hour)
		}
		switch {
		case !isMidnight(utc):
			return input, invalid("the repeat's end must be a date, at midnight UTC")
		case utc.Before(first.Truncate(24 * time.Hour)):
			return input, invalid("the repeat must end on or after the event's first day")
		}
	}

	if m := input.ReminderMinutes; m != nil {
		lowest := 0
		if input.AllDay {
			lowest = MinAllDayReminderMinutes
		}
		if *m < lowest || *m > MaxReminderMinutes {
			return input, invalid("the reminder is out of range")
		}
	}
	return input, nil
}

// checkRange holds [from, to) to the rules every listing shares.
func checkRange(from, to time.Time) error {
	if !to.After(from) {
		return invalid("the range must end after it starts")
	}
	if to.Sub(from) > MaxListRange {
		return invalid("the range can span at most 400 days")
	}
	return nil
}

// listEvents is ListEvents without the range rules, which ListReminders has
// already applied to a narrower range than the one it reads.
func listEvents(ctx context.Context, queries db.Querier, from, to time.Time, viewerID int64) ([]Event, error) {
	from, to = from.Add(-24*time.Hour), to.Add(24*time.Hour)
	rows, err := queries.ListCalendarEventsInRange(ctx, db.ListCalendarEventsInRangeParams{
		RangeStart: formatTime(from),
		RangeEnd:   formatTime(to),
		// Only a series that occursIn would refuse is left out here: an
		// occurrence may start a day or two past its end date and last up to
		// a month.
		EndedBefore: formatTime(from.Add(-untilSlack - longestOccurrence)),
		ViewerID:    viewerID,
	})
	if err != nil {
		return nil, err
	}
	events := make([]Event, 0, len(rows))
	for _, row := range rows {
		event, err := fromRow(row.CalendarEvent, row.OwnerName, row.People)
		if err != nil {
			return nil, err
		}
		event.ReadOnly = row.Followed
		if occursIn(event, from, to) {
			events = append(events, event)
		}
	}
	return events, nil
}

// isIANAZone reports whether name is a zone in the IANA database. "Local" is
// rejected: time.LoadLocation reads it as the server's own zone, which says
// nothing about where the event was made.
func isIANAZone(name string) bool {
	if name == "Local" {
		return false
	}
	_, err := time.LoadLocation(name)
	return err == nil
}

// isMidnight reports whether t, in UTC, falls exactly on a date boundary.
func isMidnight(t time.Time) bool {
	return t.Equal(t.Truncate(24 * time.Hour))
}

// isKnownKind reports whether kind is empty (ordinary), birthday or anniversary.
func isKnownKind(kind EventKind) bool {
	switch kind {
	case KindEvent, KindBirthday, KindAnniversary:
		return true
	default:
		return false
	}
}

// isKnownRepeat reports whether repeat is one of the valid presets.
func isKnownRepeat(repeat Repeat) bool {
	switch repeat {
	case RepeatNone, RepeatDaily, RepeatWeekly, RepeatMonthly, RepeatYearly:
		return true
	default:
		return false
	}
}

// shortestRepeatGap is the shortest gap between two occurrences of a series,
// which an occurrence may not outlast, or zero for RepeatNone. A month is
// taken at its shortest (28 days) and a year at 365 days.
func shortestRepeatGap(repeat Repeat, interval int, weekdays []time.Weekday) time.Duration {
	const day = 24 * time.Hour
	n := time.Duration(max(interval, 1))
	switch repeat {
	case RepeatDaily:
		return n * day
	case RepeatWeekly:
		if len(weekdays) <= 1 {
			return n * 7 * day
		}
		minDays := 7*max(interval, 1) - isoWeekdayOffset(weekdays[len(weekdays)-1]) + isoWeekdayOffset(weekdays[0])
		for i := 0; i+1 < len(weekdays); i++ {
			minDays = min(minDays, isoWeekdayOffset(weekdays[i+1])-isoWeekdayOffset(weekdays[i]))
		}
		return time.Duration(minDays) * day
	case RepeatMonthly:
		return n * 28 * day
	case RepeatYearly:
		return n * 365 * day
	default:
		return 0
	}
}

// occursIn reports whether an occurrence of e overlaps [from, to). The
// occurrences are stepped in the event's zone (or UTC when it has none), and
// the caller's day of padding absorbs a viewer's local-zone shift. A one-off
// event is its own only occurrence.
func occursIn(e Event, from, to time.Time) bool {
	length := e.End.Sub(e.Start)
	if last, ok := lastStart(e); ok && last.Before(to) {
		to = last
	}
	overlaps := func(start time.Time) bool {
		return start.Before(to) && start.Add(length).After(from)
	}
	if e.Repeat == RepeatNone {
		return overlaps(e.Start)
	}
	zone := eventZone(e.TimeZone)
	first := eventFirstInZone(e, zone)
	earliest := from.Add(-length).In(zone)
	interval := max(e.RepeatInterval, 1)
	fy, fm, fd := first.Date()
	hour, minute, second := first.Clock()

	switch e.Repeat {
	case RepeatDaily:
		for k := firstDailyStep(first, earliest, interval); ; k++ {
			start := time.Date(fy, fm, fd+k*interval, hour, minute, second, 0, zone)
			if !start.Before(to) {
				return false
			}
			if overlaps(start) {
				return true
			}
		}
	case RepeatWeekly:
		weekdays := effectiveWeekdays(e.RepeatWeekdays, first.Weekday())
		firstOffset := isoWeekdayOffset(first.Weekday())
		for w := firstWeeklyStep(first, earliest, interval); ; w++ {
			for _, wd := range weekdays {
				delta := w*interval*7 + (isoWeekdayOffset(wd) - firstOffset)
				if delta < 0 {
					continue
				}
				start := time.Date(fy, fm, fd+delta, hour, minute, second, 0, zone)
				if !start.Before(to) {
					return false
				}
				if overlaps(start) {
					return true
				}
			}
		}
	case RepeatMonthly:
		for k := firstMonthlyStep(first, earliest, interval); ; k++ {
			if e.RepeatMonthlyBy == MonthlyByDate {
				start := clampedMonthlyOccurrence(first, k*interval)
				if !start.Before(to) {
					return false
				}
				if overlaps(start) {
					return true
				}
				continue
			}
			ty, tm, td, exists := monthlyOccurrenceDate(first, k*interval, e.RepeatMonthlyBy)
			if !exists {
				if !time.Date(ty, tm, 1, 0, 0, 0, 0, zone).Before(to) {
					return false
				}
				continue
			}
			start := time.Date(ty, tm, td, hour, minute, second, 0, zone)
			if !start.Before(to) {
				return false
			}
			if overlaps(start) {
				return true
			}
		}
	case RepeatYearly:
		for k := firstYearlyStep(first, earliest, interval); ; k++ {
			ty, tm, td := yearlyOccurrenceDate(first, k*interval)
			start := time.Date(ty, tm, td, hour, minute, second, 0, zone)
			if !start.Before(to) {
				return false
			}
			if overlaps(start) {
				return true
			}
		}
	default:
		return overlaps(e.Start)
	}
}

// lastStart is the instant no occurrence of a series with an end date starts
// at or after, and false for a series that repeats forever. An all-day
// series' dates are the same everywhere, so it ends with its date; a timed
// one is given untilSlack, and the app narrows it to the viewer's day.
func lastStart(e Event) (time.Time, bool) {
	if e.RepeatUntil == nil {
		return time.Time{}, false
	}
	if e.AllDay {
		return e.RepeatUntil.Add(24 * time.Hour), true
	}
	return e.RepeatUntil.Add(untilSlack), true
}

// monthsBetween counts the calendar months from a's to b's.
func monthsBetween(a, b time.Time) int {
	return (b.Year()-a.Year())*12 + int(b.Month()) - int(a.Month())
}

// clampedMonthlyOccurrence is the start of the occurrence m months after first.
// A month without first's day takes its last day instead of being skipped as
// expansion skips it: when an event has no zone, the app counts days in local
// time, where the UTC 31st may be the 1st, so the month's end stands in for an
// occurrence that may exist there.
func clampedMonthlyOccurrence(first time.Time, m int) time.Time {
	loc := first.Location()
	month := time.Date(first.Year(), first.Month()+time.Month(m), 1,
		first.Hour(), first.Minute(), first.Second(), 0, loc)
	day := min(first.Day(), daysInMonth(month.Year(), month.Month()))
	return time.Date(month.Year(), month.Month(), day, first.Hour(), first.Minute(), first.Second(), 0, loc)
}

// formatTime writes t as calendar_events stores it.
func formatTime(t time.Time) string {
	return t.UTC().Format(storedTimeLayout)
}

// boolInt is SQLite's 0 or 1 for b.
func boolInt(b bool) int64 {
	if b {
		return 1
	}
	return 0
}

// nullTime is the column value for an optional date.
func nullTime(t *time.Time) sql.NullString {
	if t == nil {
		return sql.NullString{}
	}
	return sql.NullString{String: formatTime(*t), Valid: true}
}

// nullColor is the column value for an event's color: NULL is Automatic.
func nullColor(c *int) sql.NullInt64 {
	if c == nil {
		return sql.NullInt64{}
	}
	return sql.NullInt64{Int64: int64(*c), Valid: true}
}

// colorOf reads an event's color column back: nil is Automatic.
func colorOf(c sql.NullInt64) *int {
	if !c.Valid {
		return nil
	}
	n := int(c.Int64)
	return &n
}

// nullMinutes is the column value for an optional reminder.
func nullMinutes(m *int) sql.NullInt64 {
	if m == nil {
		return sql.NullInt64{}
	}
	return sql.NullInt64{Int64: int64(*m), Valid: true}
}

// createParams maps a validated input onto the insert for calendarID.
func createParams(calendarID int64, input EventInput) db.CreateCalendarEventParams {
	return db.CreateCalendarEventParams{
		CalendarID:      calendarID,
		Title:           input.Title,
		Notes:           input.Notes,
		Location:        input.Location,
		StartsAt:        formatTime(input.Start),
		EndsAt:          formatTime(input.End),
		AllDay:          boolInt(input.AllDay),
		TimeZone:        input.TimeZone,
		Repeat:          string(input.Repeat),
		RepeatInterval:  int64(input.RepeatInterval),
		RepeatWeekdays:  nullWeekdays(input.RepeatWeekdays),
		RepeatMonthlyBy: string(input.RepeatMonthlyBy),
		RepeatUntil:     nullTime(input.RepeatUntil),
		ReminderMinutes: nullMinutes(input.ReminderMinutes),
		ColorIndex:      nullColor(input.ColorIndex),
		ExcludedStarts:  nullExclusions(input.ExcludedStarts),
		Kind:            string(input.Kind),
	}
}

// updateParams maps a validated input onto the update of event id.
func updateParams(id int64, input EventInput) db.UpdateCalendarEventParams {
	return db.UpdateCalendarEventParams{
		ID:              id,
		Title:           input.Title,
		Notes:           input.Notes,
		Location:        input.Location,
		StartsAt:        formatTime(input.Start),
		EndsAt:          formatTime(input.End),
		AllDay:          boolInt(input.AllDay),
		TimeZone:        input.TimeZone,
		Repeat:          string(input.Repeat),
		RepeatInterval:  int64(input.RepeatInterval),
		RepeatWeekdays:  nullWeekdays(input.RepeatWeekdays),
		RepeatMonthlyBy: string(input.RepeatMonthlyBy),
		RepeatUntil:     nullTime(input.RepeatUntil),
		ReminderMinutes: nullMinutes(input.ReminderMinutes),
		ColorIndex:      nullColor(input.ColorIndex),
		ExcludedStarts:  nullExclusions(input.ExcludedStarts),
		Kind:            string(input.Kind),
	}
}

// fromRow reads a stored row back as an Event owned by ownerName, for the
// accounts in people, the JSON array of {id, username} the reads carry.
func fromRow(row db.CalendarEvent, ownerName, people string) (Event, error) {
	start, err := time.Parse(storedTimeLayout, row.StartsAt)
	if err != nil {
		return Event{}, fmt.Errorf("event %d start: %w", row.ID, err)
	}
	end, err := time.Parse(storedTimeLayout, row.EndsAt)
	if err != nil {
		return Event{}, fmt.Errorf("event %d end: %w", row.ID, err)
	}
	var until *time.Time
	if row.RepeatUntil.Valid {
		t, err := time.Parse(storedTimeLayout, row.RepeatUntil.String)
		if err != nil {
			return Event{}, fmt.Errorf("event %d repeat until: %w", row.ID, err)
		}
		until = &t
	}
	uid, recurrenceID := splitExternalUID(row.ExternalUid)
	var reminder *int
	if row.ReminderMinutes.Valid {
		m := int(row.ReminderMinutes.Int64)
		reminder = &m
	}
	excluded, err := parseExclusions(row.ExcludedStarts)
	if err != nil {
		return Event{}, fmt.Errorf("event %d: %w", row.ID, err)
	}
	weekdays, err := parseWeekdays(row.RepeatWeekdays)
	if err != nil {
		return Event{}, fmt.Errorf("event %d: %w", row.ID, err)
	}
	var named []Person
	if err := json.Unmarshal([]byte(people), &named); err != nil {
		return Event{}, fmt.Errorf("event %d people: %w", row.ID, err)
	}
	return Event{
		ID:               row.ID,
		CalendarID:       row.CalendarID,
		Title:            row.Title,
		Notes:            row.Notes,
		Location:         row.Location,
		Start:            start,
		End:              end,
		AllDay:           row.AllDay == 1,
		TimeZone:         row.TimeZone,
		Repeat:           Repeat(row.Repeat),
		RepeatInterval:   max(int(row.RepeatInterval), 1),
		RepeatWeekdays:   weekdays,
		RepeatMonthlyBy:  MonthlyBy(row.RepeatMonthlyBy),
		RepeatUntil:      until,
		ReminderMinutes:  reminder,
		ColorIndex:       colorOf(row.ColorIndex),
		OwnerID:          row.CreatedBy.Int64,
		OwnerName:        ownerName,
		CreatedAt:        row.CreatedAt,
		UpdatedAt:        row.UpdatedAt,
		ExcludedStarts:   excluded,
		ICalUID:          uid,
		ICalRecurrenceID: recurrenceID,
		Household:        row.ForHousehold,
		People:           named,
		Kind:             EventKind(row.Kind),
		Private:          row.Private,
		SyncVersion:      row.SyncVersion,
	}, nil
}

// checkPrivate enforces the private-event invariants (#4840): a private event
// must have an owner and cannot be for the whole household or any other
// account (naming nobody or only its own owner is allowed).
func checkPrivate(private bool, ownerID int64, household bool, peopleIDs []int64) error {
	if !private {
		return nil
	}
	if ownerID == 0 {
		return invalid("an event with no owner cannot be private")
	}
	if household {
		return invalid("a private event cannot be for other people")
	}
	for _, id := range peopleIDs {
		if id != ownerID {
			return invalid("a private event cannot be for other people")
		}
	}
	return nil
}

// peopleOf is the People input that keeps who event is for.
func peopleOf(event Event) *People {
	people := &People{Household: event.Household}
	for _, person := range event.People {
		people.Usernames = append(people.Usernames, person.Username)
	}
	return people
}

// resolvePeople checks who an event is for and returns the household flag and
// the ids of the accounts it names, each once. A name that is no account, or
// only a pending one, is ErrInvalidEvent. The whole household names nobody.
func resolvePeople(ctx context.Context, q db.Querier, people *People) (bool, []int64, error) {
	if people == nil {
		return false, nil, nil
	}
	if people.Household {
		return true, nil, nil
	}
	names := make([]string, 0, len(people.Usernames))
	seen := make(map[string]bool, len(people.Usernames))
	for _, name := range people.Usernames {
		if !seen[name] {
			seen[name] = true
			names = append(names, name)
		}
	}
	if len(names) == 0 {
		return false, nil, nil
	}
	if len(names) > MaxPeople {
		return false, nil, invalid(fmt.Sprintf("an event can name at most %d people", MaxPeople))
	}
	rows, err := q.ResolveCalendarPeople(ctx, db.MarshalStringList(names))
	if err != nil {
		return false, nil, err
	}
	found := make(map[string]bool, len(rows))
	ids := make([]int64, 0, len(rows))
	for _, row := range rows {
		found[row.Username] = true
		ids = append(ids, row.ID)
	}
	for _, name := range names {
		if !found[name] {
			return false, nil, invalid(fmt.Sprintf("%q is not an account", name))
		}
	}
	return false, ids, nil
}

// setPeople replaces the accounts event id names with ids.
func setPeople(ctx context.Context, q db.Querier, id int64, ids []int64) error {
	if err := q.ClearCalendarEventPeople(ctx, id); err != nil {
		return err
	}
	if len(ids) == 0 {
		return nil
	}
	encoded, err := json.Marshal(ids)
	if err != nil {
		return err
	}
	return q.AddCalendarEventPeople(ctx, db.AddCalendarEventPeopleParams{EventID: id, UserIds: string(encoded)})
}

// WeekdayName returns the canonical lowercase wire name for wd ("mon".."sun").
func WeekdayName(wd time.Weekday) string {
	switch wd {
	case time.Monday:
		return "mon"
	case time.Tuesday:
		return "tue"
	case time.Wednesday:
		return "wed"
	case time.Thursday:
		return "thu"
	case time.Friday:
		return "fri"
	case time.Saturday:
		return "sat"
	case time.Sunday:
		return "sun"
	default:
		return ""
	}
}

// ParseWeekday reads a canonical weekday name ("mon".."sun").
func ParseWeekday(name string) (time.Weekday, bool) {
	switch name {
	case "mon":
		return time.Monday, true
	case "tue":
		return time.Tuesday, true
	case "wed":
		return time.Wednesday, true
	case "thu":
		return time.Thursday, true
	case "fri":
		return time.Friday, true
	case "sat":
		return time.Saturday, true
	case "sun":
		return time.Sunday, true
	default:
		return 0, false
	}
}

// isoWeekdayOffset maps Monday..Sunday to 0..6, matching RFC 5545's default
// week start (WKST=MO).
func isoWeekdayOffset(wd time.Weekday) int {
	return (int(wd) + 6) % 7
}

// normalizeWeekdays checks weekdays against repeat and returns them
// deduplicated in canonical Monday..Sunday order.
func normalizeWeekdays(repeat Repeat, weekdays []time.Weekday) ([]time.Weekday, error) {
	if repeat == RepeatNone || len(weekdays) == 0 {
		return nil, nil
	}
	if repeat != RepeatWeekly {
		return nil, invalid("repeatWeekdays is only allowed for weekly repeats")
	}
	var seen [7]bool
	for _, wd := range weekdays {
		if wd < time.Sunday || wd > time.Saturday {
			return nil, invalid("repeatWeekdays must contain valid weekdays")
		}
		seen[isoWeekdayOffset(wd)] = true
	}
	out := make([]time.Weekday, 0, len(weekdays))
	for i, present := range seen {
		if present {
			out = append(out, time.Weekday((i+1)%7))
		}
	}
	return out, nil
}

// nullWeekdays is the column value for a weekly series' chosen weekdays.
func nullWeekdays(weekdays []time.Weekday) sql.NullString {
	if len(weekdays) == 0 {
		return sql.NullString{}
	}
	names := make([]string, len(weekdays))
	for i, wd := range weekdays {
		names[i] = WeekdayName(wd)
	}
	raw, err := json.Marshal(names)
	if err != nil {
		return sql.NullString{}
	}
	return sql.NullString{String: string(raw), Valid: true}
}

// parseWeekdays reads the repeat_weekdays column back. NULL is no explicit set.
func parseWeekdays(raw sql.NullString) ([]time.Weekday, error) {
	if !raw.Valid || raw.String == "" {
		return nil, nil
	}
	var names []string
	if err := json.Unmarshal([]byte(raw.String), &names); err != nil {
		return nil, fmt.Errorf("repeat weekdays: %w", err)
	}
	out := make([]time.Weekday, 0, len(names))
	for _, name := range names {
		wd, ok := ParseWeekday(name)
		if !ok {
			return nil, fmt.Errorf("repeat weekday %q: unknown", name)
		}
		out = append(out, wd)
	}
	return out, nil
}

// normalizeExclusions returns starts canonicalized to UTC seconds, sorted and
// without duplicates. A one-off event and an empty list store none.
func normalizeExclusions(repeat Repeat, allDay bool, starts []time.Time) ([]time.Time, error) {
	if repeat == RepeatNone || len(starts) == 0 {
		return nil, nil
	}
	if len(starts) > MaxExcludedStarts {
		return nil, invalid(fmt.Sprintf("a series can skip at most %d occurrences", MaxExcludedStarts))
	}
	out := make([]time.Time, 0, len(starts))
	for _, start := range starts {
		utc := start.UTC()
		if utc.Nanosecond() != 0 {
			return nil, invalid("an excluded start must be a UTC time to the second")
		}
		utc = utc.Truncate(time.Second)
		if allDay && !isMidnight(utc) {
			return nil, invalid("an all-day event's excluded start must be midnight UTC")
		}
		out = append(out, utc)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Before(out[j]) })
	deduped := out[:0]
	for _, start := range out {
		if len(deduped) > 0 && deduped[len(deduped)-1].Equal(start) {
			continue
		}
		deduped = append(deduped, start)
	}
	return deduped, nil
}

// nullExclusions is the column value for a series' skipped starts.
func nullExclusions(starts []time.Time) sql.NullString {
	if len(starts) == 0 {
		return sql.NullString{}
	}
	texts := make([]string, len(starts))
	for i, start := range starts {
		texts[i] = formatTime(start)
	}
	raw, err := json.Marshal(texts)
	if err != nil {
		return sql.NullString{}
	}
	return sql.NullString{String: string(raw), Valid: true}
}

// parseExclusions reads the column back. NULL is no skipped starts.
func parseExclusions(raw sql.NullString) ([]time.Time, error) {
	if !raw.Valid || raw.String == "" {
		return nil, nil
	}
	var texts []string
	if err := json.Unmarshal([]byte(raw.String), &texts); err != nil {
		return nil, fmt.Errorf("excluded starts: %w", err)
	}
	out := make([]time.Time, 0, len(texts))
	for _, text := range texts {
		start, err := time.Parse(storedTimeLayout, text)
		if err != nil {
			return nil, fmt.Errorf("excluded start %q: %w", text, err)
		}
		out = append(out, start)
	}
	return out, nil
}

// moveEvent is MoveEvent without the transaction.
func moveEvent(ctx context.Context, q db.Querier, params MoveEventParams) (MoveEventResult, error) {
	if err := checkMove(params); err != nil {
		return MoveEventResult{}, err
	}
	got, err := GetEvent(ctx, GetEventParams{Queries: q, ID: params.ID, ViewerID: params.CallerID})
	if err != nil {
		return MoveEventResult{}, err
	}
	event := got.Event
	if event.ReadOnly {
		return MoveEventResult{}, ErrReadOnlyEvent
	}
	if event.Repeat == RepeatNone && params.Scope != MoveAllEvents {
		return MoveEventResult{}, invalid("only a repeating event can move one occurrence")
	}
	loc := eventZone(event.TimeZone)
	// The first occurrence has no earlier part to leave behind, so moving it
	// and everything after it is the whole series.
	if params.Scope == MoveFollowing && !sameInstant(params.OccurrenceStart, event.Start) {
		return moveFollowing(ctx, q, event, params, loc)
	}
	if params.Scope == MoveThisEvent {
		return moveOne(ctx, q, event, params)
	}
	return moveAll(ctx, q, event, params, loc)
}

func checkMove(params MoveEventParams) error {
	switch params.Scope {
	case MoveThisEvent, MoveFollowing, MoveAllEvents:
	default:
		return invalid("scope must be one, following or all")
	}
	if params.OccurrenceStart.IsZero() || params.Start.IsZero() || params.End.IsZero() {
		return invalid("a start and an end are required")
	}
	if !params.End.After(params.Start) {
		return invalid("the event must end after it starts")
	}
	return nil
}

// moveOne skips the occurrence and stores its new time as a one-off event
// owned by the series' owner.
func moveOne(ctx context.Context, q db.Querier, event Event, params MoveEventParams) (MoveEventResult, error) {
	input := inputFrom(event)
	input.ExcludedStarts = append(append([]time.Time{}, event.ExcludedStarts...), params.OccurrenceStart)
	updated, err := UpdateEvent(ctx, UpdateEventParams{Queries: q, ID: event.ID, CallerID: params.CallerID, Input: input})
	if err != nil {
		return MoveEventResult{}, err
	}
	oneOff := inputFrom(event)
	oneOff.Start = params.Start
	oneOff.End = params.End
	oneOff.Repeat = RepeatNone
	oneOff.RepeatInterval = 1
	oneOff.RepeatWeekdays = nil
	oneOff.RepeatMonthlyBy = MonthlyByDate
	oneOff.RepeatUntil = nil
	oneOff.ExcludedStarts = nil
	oneOff.Kind = KindEvent
	created, err := CreateEvent(ctx, CreateEventParams{Queries: q, Input: oneOff, CreatedBy: event.OwnerID})
	if err != nil {
		return MoveEventResult{}, err
	}
	return MoveEventResult{Series: updated.Event, Created: &created.Event}, nil
}

// moveFollowing ends the series the day before the occurrence and starts a
// new series at the dropped time. Exclusions on or after the occurrence move
// with it, shifted by the same amount, and chosen weekdays shift when moved
// across whole days.
func moveFollowing(ctx context.Context, q db.Querier, event Event, params MoveEventParams, loc *time.Location) (MoveEventResult, error) {
	before, after := splitExclusions(event.ExcludedStarts, params.OccurrenceStart)
	until := dayBefore(params.OccurrenceStart, loc)
	input := inputFrom(event)
	input.RepeatUntil = &until
	input.ExcludedStarts = before
	updated, err := UpdateEvent(ctx, UpdateEventParams{Queries: q, ID: event.ID, CallerID: params.CallerID, Input: input})
	if err != nil {
		return MoveEventResult{}, err
	}

	next := inputFrom(event)
	next.Start = params.Start
	next.End = params.End
	next.ExcludedStarts = shiftStarts(after, params.OccurrenceStart, params.Start, loc)
	next.RepeatWeekdays = shiftWeekdays(event.RepeatWeekdays, dayDelta(params.OccurrenceStart, params.Start, event.AllDay, loc))
	next.RepeatMonthlyBy = movedMonthlyBy(event.RepeatMonthlyBy, next.Start, event.AllDay, loc)
	if event.RepeatUntil != nil {
		kept := *event.RepeatUntil
		if startDate := calendarDate(params.Start, loc); startDate.After(kept) {
			kept = startDate
		}
		next.RepeatUntil = &kept
	}
	created, err := CreateEvent(ctx, CreateEventParams{Queries: q, Input: next, CreatedBy: event.OwnerID})
	if err != nil {
		return MoveEventResult{}, err
	}
	return MoveEventResult{Series: updated.Event, Created: &created.Event}, nil
}

// moveAll carries the series' own start and end as far as the occurrence
// moved, shifts every exclusion with them, and shifts chosen weekdays by the
// same whole-day offset.
func moveAll(ctx context.Context, q db.Querier, event Event, params MoveEventParams, loc *time.Location) (MoveEventResult, error) {
	input := inputFrom(event)
	input.Start = carried(event.Start, params.OccurrenceStart, params.Start, loc)
	input.End = carried(event.End, occurrenceEnd(event, params.OccurrenceStart), params.End, loc)
	input.ExcludedStarts = shiftStarts(event.ExcludedStarts, params.OccurrenceStart, params.Start, loc)
	input.RepeatWeekdays = shiftWeekdays(event.RepeatWeekdays, dayDelta(params.OccurrenceStart, params.Start, event.AllDay, loc))
	input.RepeatMonthlyBy = movedMonthlyBy(event.RepeatMonthlyBy, input.Start, event.AllDay, loc)
	updated, err := UpdateEvent(ctx, UpdateEventParams{Queries: q, ID: event.ID, CallerID: params.CallerID, Input: input})
	if err != nil {
		return MoveEventResult{}, err
	}
	return MoveEventResult{Series: updated.Event}, nil
}

// inputFrom copies the fields a move keeps, who the event is for and whether
// it is private included, so a one-off or a new series keeps them (#4833,
// #4840). The caller replaces the ones that change.
func inputFrom(event Event) EventInput {
	private := event.Private
	return EventInput{
		Title:           event.Title,
		Notes:           event.Notes,
		Location:        event.Location,
		Start:           event.Start,
		End:             event.End,
		AllDay:          event.AllDay,
		TimeZone:        event.TimeZone,
		Repeat:          event.Repeat,
		RepeatInterval:  event.RepeatInterval,
		RepeatWeekdays:  slices.Clone(event.RepeatWeekdays),
		RepeatMonthlyBy: event.RepeatMonthlyBy,
		RepeatUntil:     event.RepeatUntil,
		ReminderMinutes: event.ReminderMinutes,
		ColorIndex:      event.ColorIndex,
		ExcludedStarts:  event.ExcludedStarts,
		People:          peopleOf(event),
		Kind:            event.Kind,
		Private:         &private,
	}
}

// eventCalendarDate is t's calendar date at midnight UTC: its stored UTC date
// for an all-day event, or its local date in loc for a timed event.
func eventCalendarDate(t time.Time, allDay bool, loc *time.Location) time.Time {
	if allDay {
		t = t.UTC()
		return time.Date(t.Year(), t.Month(), t.Day(), 0, 0, 0, 0, time.UTC)
	}
	y, m, d := t.In(loc).Date()
	return time.Date(y, m, d, 0, 0, 0, 0, time.UTC)
}

// dayDelta counts whole calendar days from from's date to to's date.
func dayDelta(from, to time.Time, allDay bool, loc *time.Location) int {
	a := eventCalendarDate(from, allDay, loc)
	b := eventCalendarDate(to, allDay, loc)
	return int((b.Unix() - a.Unix()) / 86400)
}

// shiftWeekdays rotates weekdays forward by days (which may be negative).
func shiftWeekdays(weekdays []time.Weekday, days int) []time.Weekday {
	if len(weekdays) == 0 || days%7 == 0 {
		return slices.Clone(weekdays)
	}
	shift := ((days % 7) + 7) % 7
	out := make([]time.Weekday, len(weekdays))
	for i, wd := range weekdays {
		out[i] = time.Weekday((int(wd) + shift) % 7)
	}
	return out
}

// isLastWeekdayOfMonth reports whether date is the last occurrence of its
// weekday in its month.
func isLastWeekdayOfMonth(date time.Time) bool {
	return date.AddDate(0, 0, 7).Month() != date.Month()
}

// movedMonthlyBy keeps MonthlyByLastWeekday only while the moved start is
// still the last occurrence of its weekday in its month; otherwise it becomes
// MonthlyByWeekday so the moved start stays part of the series.
func movedMonthlyBy(by MonthlyBy, newStart time.Time, allDay bool, loc *time.Location) MonthlyBy {
	if by == MonthlyByLastWeekday && !isLastWeekdayOfMonth(eventCalendarDate(newStart, allDay, loc)) {
		return MonthlyByWeekday
	}
	return by
}

// carried is subject moved as far as from went to to: the same number of
// calendar dates, at to's time of day. Dates are counted in UTC numbers so a
// daylight saving day still counts as one.
func carried(subject, from, to time.Time, loc *time.Location) time.Time {
	origin := from.In(loc)
	landed := to.In(loc)
	base := subject.In(loc)
	originDate := time.Date(origin.Year(), origin.Month(), origin.Day(), 0, 0, 0, 0, time.UTC)
	landedDate := time.Date(landed.Year(), landed.Month(), landed.Day(), 0, 0, 0, 0, time.UTC)
	days := int(landedDate.Sub(originDate) / (24 * time.Hour))
	return time.Date(base.Year(), base.Month(), base.Day()+days, landed.Hour(), landed.Minute(), landed.Second(), 0, loc).UTC()
}

// occurrenceEnd is when the occurrence starting at start ends: the series'
// length later.
func occurrenceEnd(event Event, start time.Time) time.Time {
	if event.AllDay {
		return start.AddDate(0, 0, int(event.End.Sub(event.Start)/(24*time.Hour)))
	}
	return start.Add(event.End.Sub(event.Start))
}

// dayBefore is the calendar date before occurrence in loc, midnight UTC
// standing for that date, which is how a series' last date is stored.
func dayBefore(occurrence time.Time, loc *time.Location) time.Time {
	prev := occurrence.In(loc).AddDate(0, 0, -1)
	return time.Date(prev.Year(), prev.Month(), prev.Day(), 0, 0, 0, 0, time.UTC)
}

// calendarDate is t's year, month and day in loc, stored at midnight UTC.
func calendarDate(t time.Time, loc *time.Location) time.Time {
	year, month, day := t.In(loc).Date()
	return time.Date(year, month, day, 0, 0, 0, 0, time.UTC)
}

// splitExclusions divides starts into those before occurrence and those after
// it. The occurrence itself is the one being moved, so it is in neither.
func splitExclusions(starts []time.Time, occurrence time.Time) (before, after []time.Time) {
	at := occurrence.UTC().Truncate(time.Second)
	for _, start := range starts {
		utc := start.UTC().Truncate(time.Second)
		switch {
		case utc.Before(at):
			before = append(before, utc)
		case utc.After(at):
			after = append(after, utc)
		}
	}
	return before, after
}

// shiftStarts moves each start as far as from went to to.
func shiftStarts(starts []time.Time, from, to time.Time, loc *time.Location) []time.Time {
	if len(starts) == 0 {
		return nil
	}
	out := make([]time.Time, len(starts))
	for i, start := range starts {
		out[i] = carried(start, from, to, loc)
	}
	return out
}

func sameInstant(a, b time.Time) bool {
	return a.UTC().Truncate(time.Second).Equal(b.UTC().Truncate(time.Second))
}

// isExcluded reports whether start is one of the series' skipped starts.
func isExcluded(starts []time.Time, start time.Time) bool {
	at := start.UTC().Truncate(time.Second)
	for _, skipped := range starts {
		if skipped.UTC().Truncate(time.Second).Equal(at) {
			return true
		}
	}
	return false
}

// occurrenceZone is the location in which event's occurrence starts and dates
// are evaluated: UTC for all-day events (whose stored dates are midnight UTC),
// and the event's own time zone for timed events.
func occurrenceZone(event Event) *time.Location {
	if event.AllDay {
		return time.UTC
	}
	return eventZone(event.TimeZone)
}

// isOccurrence reports whether target is an active occurrence start of a
// repeating event: matching its recurrence rule in occurrenceZone(event), not
// past RepeatUntil, and not in ExcludedStarts.
func isOccurrence(event Event, target time.Time) bool {
	targetUTC := target.UTC()
	if targetUTC.Nanosecond() != 0 {
		return false
	}
	if event.AllDay && !isMidnight(targetUTC) {
		return false
	}
	firstUTC := event.Start.UTC()
	if targetUTC.Before(firstUTC) {
		return false
	}
	loc := occurrenceZone(event)
	first := firstUTC.In(loc)
	targetInLoc := targetUTC.In(loc)
	if event.RepeatUntil != nil && calendarDate(targetInLoc, loc).After(*event.RepeatUntil) {
		return false
	}
	if isExcluded(event.ExcludedStarts, targetUTC) {
		return false
	}

	year, month, day := first.Date()
	hour, minute, second := first.Clock()
	switch event.Repeat {
	case RepeatDaily, RepeatWeekly:
		days := int((calendarDate(targetInLoc, loc).Unix() - calendarDate(first, loc).Unix()) / (24 * 3600))
		if days < 0 || (event.Repeat == RepeatWeekly && days%7 != 0) {
			return false
		}
		candidate := time.Date(year, month, day+days, hour, minute, second, 0, loc)
		return candidate.UTC().Equal(targetUTC)
	case RepeatMonthly:
		months := (targetInLoc.Year()-year)*12 + int(targetInLoc.Month()) - int(month)
		if months < 0 {
			return false
		}
		candidate := time.Date(year, month+time.Month(months), day, hour, minute, second, 0, loc)
		return candidate.Day() == day && candidate.UTC().Equal(targetUTC)
	default:
		return targetUTC.Equal(firstUTC)
	}
}

// normalizeScope checks scope and defaults an empty scope to ScopeAll.
func normalizeScope(scope string) (string, error) {
	switch scope {
	case "":
		return ScopeAll, nil
	case ScopeOne, ScopeFollowing, ScopeAll:
		return scope, nil
	default:
		return "", invalid("scope must be one, following or all")
	}
}

// loadScopedTarget loads a writable event for a scoped update or delete,
// validates scope and occurrenceStart, and returns the effective scope (always
// ScopeAll for a one-off event).
func loadScopedTarget(ctx context.Context, q db.Querier, id, callerID int64, rawScope string, occurrenceStart time.Time) (Event, string, error) {
	scope, err := normalizeScope(rawScope)
	if err != nil {
		return Event{}, "", err
	}
	got, err := GetEvent(ctx, GetEventParams{Queries: q, ID: id, ViewerID: callerID})
	if err != nil {
		return Event{}, "", err
	}
	event := got.Event
	if event.ReadOnly {
		return Event{}, "", ErrReadOnlyEvent
	}
	if event.Repeat == RepeatNone {
		return event, ScopeAll, nil
	}
	if scope != ScopeAll {
		if occurrenceStart.IsZero() {
			return Event{}, "", invalid("occurrenceStart is required")
		}
		if !isOccurrence(event, occurrenceStart) {
			return Event{}, "", invalid("occurrenceStart is not an occurrence of this event")
		}
	} else if !occurrenceStart.IsZero() && !isOccurrence(event, occurrenceStart) {
		return Event{}, "", invalid("occurrenceStart is not an occurrence of this event")
	}
	return event, scope, nil
}

// updateEventOccurrence is UpdateEventOccurrence without the transaction.
func updateEventOccurrence(ctx context.Context, q db.Querier, params UpdateEventOccurrenceParams) (OccurrenceChangeResult, error) {
	if params.ExpectedSyncVersion != nil && *params.ExpectedSyncVersion < 0 {
		return OccurrenceChangeResult{}, invalid("expectedSyncVersion must not be negative")
	}
	event, scope, err := loadScopedTarget(ctx, q, params.ID, params.CallerID, params.Scope, params.OccurrenceStart)
	if err != nil {
		return OccurrenceChangeResult{}, err
	}
	if params.ExpectedSyncVersion != nil && event.SyncVersion != *params.ExpectedSyncVersion {
		return OccurrenceChangeResult{}, &SyncConflictError{Current: event}
	}
	switch scope {
	case ScopeOne:
		return updateOneOccurrence(ctx, q, event, params.CallerID, params.OccurrenceStart, params.Input, params.ExpectedSyncVersion)
	case ScopeFollowing:
		if !sameInstant(params.OccurrenceStart, event.Start) {
			return updateFollowingOccurrences(ctx, q, event, params.CallerID, params.OccurrenceStart, params.Input, params.ExpectedSyncVersion)
		}
		fallthrough
	default:
		updated, err := UpdateEvent(ctx, UpdateEventParams{
			Queries:             q,
			ID:                  event.ID,
			CallerID:            params.CallerID,
			Input:               params.Input,
			ExpectedSyncVersion: params.ExpectedSyncVersion,
		})
		if err != nil {
			return OccurrenceChangeResult{}, err
		}
		return OccurrenceChangeResult{Series: &updated.Event, WasPrivate: updated.WasPrivate}, nil
	}
}

// updateOneOccurrence skips occurrenceStart on the series and stores the
// changed fields as a one-off owned by the series' owner.
func updateOneOccurrence(ctx context.Context, q db.Querier, event Event, callerID int64, occurrenceStart time.Time, input EventInput, expectedSyncVersion *int64) (OccurrenceChangeResult, error) {
	seriesInput := inputFrom(event)
	seriesInput.ExcludedStarts = append(append([]time.Time{}, event.ExcludedStarts...), occurrenceStart)
	updated, err := UpdateEvent(ctx, UpdateEventParams{
		Queries:             q,
		ID:                  event.ID,
		CallerID:            callerID,
		Input:               seriesInput,
		ExpectedSyncVersion: expectedSyncVersion,
	})
	if err != nil {
		return OccurrenceChangeResult{}, err
	}
	oneOff := input
	oneOff.Repeat = RepeatNone
	oneOff.RepeatInterval = 0
	oneOff.RepeatWeekdays = nil
	oneOff.RepeatMonthlyBy = ""
	oneOff.RepeatUntil = nil
	oneOff.ExcludedStarts = nil
	oneOff.Kind = KindEvent
	if oneOff.People == nil {
		oneOff.People = peopleOf(event)
	}
	if oneOff.Private == nil {
		private := event.Private
		oneOff.Private = &private
	}
	created, err := CreateEvent(ctx, CreateEventParams{Queries: q, Input: oneOff, CreatedBy: event.OwnerID})
	if err != nil {
		return OccurrenceChangeResult{}, err
	}
	return OccurrenceChangeResult{Series: &updated.Event, Created: &created.Event, WasPrivate: event.Private}, nil
}

// updateFollowingOccurrences ends the series the day before occurrenceStart
// and creates a new series owned by the series' owner with the changed fields.
func updateFollowingOccurrences(ctx context.Context, q db.Querier, event Event, callerID int64, occurrenceStart time.Time, input EventInput, expectedSyncVersion *int64) (OccurrenceChangeResult, error) {
	loc := occurrenceZone(event)
	before, after := splitExclusions(event.ExcludedStarts, occurrenceStart)
	until := dayBefore(occurrenceStart, loc)
	seriesInput := inputFrom(event)
	seriesInput.RepeatUntil = &until
	seriesInput.ExcludedStarts = before
	updated, err := UpdateEvent(ctx, UpdateEventParams{
		Queries:             q,
		ID:                  event.ID,
		CallerID:            callerID,
		Input:               seriesInput,
		ExpectedSyncVersion: expectedSyncVersion,
	})
	if err != nil {
		return OccurrenceChangeResult{}, err
	}

	next := input
	if next.People == nil {
		next.People = peopleOf(event)
	}
	if next.Private == nil {
		private := event.Private
		next.Private = &private
	}
	if next.Repeat == "" {
		next.Repeat = RepeatNone
	}
	if next.Repeat == RepeatNone {
		next.RepeatInterval = 0
		next.RepeatWeekdays = nil
		next.RepeatMonthlyBy = ""
		next.RepeatUntil = nil
		next.ExcludedStarts = nil
		next.Kind = KindEvent
	} else if len(next.ExcludedStarts) == 0 &&
		next.Repeat == event.Repeat &&
		next.AllDay == event.AllDay &&
		max(next.RepeatInterval, 1) == max(event.RepeatInterval, 1) &&
		slices.Equal(next.RepeatWeekdays, event.RepeatWeekdays) &&
		next.RepeatMonthlyBy == event.RepeatMonthlyBy {
		shifted := shiftStarts(after, occurrenceStart, next.Start, loc)
		if next.RepeatUntil != nil {
			nextLoc := time.UTC
			if !next.AllDay {
				nextLoc = eventZone(next.TimeZone)
			}
			untilDate := next.RepeatUntil.UTC()
			kept := shifted[:0]
			for _, start := range shifted {
				if !calendarDate(start, nextLoc).After(untilDate) {
					kept = append(kept, start)
				}
			}
			shifted = kept
		}
		next.ExcludedStarts = shifted
	}
	created, err := CreateEvent(ctx, CreateEventParams{Queries: q, Input: next, CreatedBy: event.OwnerID})
	if err != nil {
		return OccurrenceChangeResult{}, err
	}
	return OccurrenceChangeResult{Series: &updated.Event, Created: &created.Event, WasPrivate: event.Private}, nil
}

// deleteEventOccurrence is DeleteEventOccurrence without the transaction.
func deleteEventOccurrence(ctx context.Context, q db.Querier, params DeleteEventOccurrenceParams) (OccurrenceChangeResult, error) {
	event, scope, err := loadScopedTarget(ctx, q, params.ID, params.CallerID, params.Scope, params.OccurrenceStart)
	if err != nil {
		return OccurrenceChangeResult{}, err
	}
	switch scope {
	case ScopeOne:
		seriesInput := inputFrom(event)
		seriesInput.ExcludedStarts = append(append([]time.Time{}, event.ExcludedStarts...), params.OccurrenceStart)
		updated, err := UpdateEvent(ctx, UpdateEventParams{Queries: q, ID: event.ID, CallerID: params.CallerID, Input: seriesInput})
		if err != nil {
			return OccurrenceChangeResult{}, err
		}
		return OccurrenceChangeResult{Series: &updated.Event, WasPrivate: event.Private}, nil
	case ScopeFollowing:
		if !sameInstant(params.OccurrenceStart, event.Start) {
			loc := occurrenceZone(event)
			before, _ := splitExclusions(event.ExcludedStarts, params.OccurrenceStart)
			until := dayBefore(params.OccurrenceStart, loc)
			seriesInput := inputFrom(event)
			seriesInput.RepeatUntil = &until
			seriesInput.ExcludedStarts = before
			updated, err := UpdateEvent(ctx, UpdateEventParams{Queries: q, ID: event.ID, CallerID: params.CallerID, Input: seriesInput})
			if err != nil {
				return OccurrenceChangeResult{}, err
			}
			return OccurrenceChangeResult{Series: &updated.Event, WasPrivate: event.Private}, nil
		}
		fallthrough
	default:
		if err := DeleteEvent(ctx, DeleteEventParams{Queries: q, ID: event.ID, CallerID: params.CallerID, DeletedBy: params.DeletedBy}); err != nil {
			return OccurrenceChangeResult{}, err
		}
		return OccurrenceChangeResult{WasPrivate: event.Private}, nil
	}
}
