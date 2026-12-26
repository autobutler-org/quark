package calendar

// cspell:ignore webcal

import (
	"database/sql"
	"encoding/json"
	"errors"
	"github.com/autobutler-org/quark/internal/calendar/holidaysdata"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/gin-gonic/gin"
	"github.com/go-playground/validator/v10"
	"reflect"
	"strconv"
	"time"
)

// Deps holds the dependencies required by the /api/v1/calendar router.
type Deps struct {
	Database *db.DatabaseSqlc
	EventBus *eventbus.Bus
	Settings *settingsutil.Store
	// Holidays serves read-only embedded public holidays. Nil uses
	// DefaultHolidayStore().
	Holidays *HolidayStore
	// Follower reads followed calendars. Nil builds one on Database and
	// EventBus; tests pass one with a fake fetcher.
	Follower *Follower
}

// NewRouter returns the router for /api/v1/calendar.
func NewRouter(deps Deps) serverutil.Router {
	if deps.Follower == nil {
		deps.Follower = NewFollower(FollowerConfig{Database: deps.Database, EventBus: deps.EventBus})
	}
	if deps.Holidays == nil {
		deps.Holidays = DefaultHolidayStore()
	}
	return &router{deps: deps}
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /calendar/sync": {
		Summary:     "Sync household calendar events incrementally",
		Description: "Returns household calendar events for two-way phone calendar sync (#4890), never followed calendars. Omit cursor for an initial full sync of current in-scope events and a cursor token. Pass cursor on later syncs to receive only events created or changed since cursor and removedIds for events soft-deleted, purged, flipped to private by another owner, or moved out of scope. Private events are returned only to their owner when includePrivate is true (admins included). includeEveryone defaults to false (syncing only events that are for the caller); includePrivate defaults to false. When cursor is older than the 30-day tombstone window, belongs to a different scope or account, or is ahead of the server watermark, reset is true and events carries the full current in-scope set.",
		Tags:        []string{"calendar"},
		Params: []serverutil.ParamSpec{
			{Name: "cursor", In: "query", Description: "Opaque sync cursor from the previous response; omit for an initial full sync"},
			{Name: "includeEveryone", In: "query", Type: "boolean", Description: "Include household events for other people (default false)"},
			{Name: "includePrivate", In: "query", Type: "boolean", Description: "Include the caller's own private events (default false)"},
		},
		Response: SyncEventsJSON{},
		Errors:   []int{400, 401, 500},
	},
	"GET /calendar/events": {
		Summary:     "List calendar events in a range",
		Description: "Lists the one-off events of the household calendar and of every followed calendar (#4882) that overlap [from, to) and every repeating event with an occurrence there, by start. Private events are returned only to their owner, with no exception for admins (#4840). A series whose repeatUntil date ends before the range is left out; one without repeatUntil repeats forever. A repeating event is listed once, as its first occurrence and preset; the client expands the occurrences. The range is widened by a day each way so all-day events are not missed at its edges, and can span at most 400 days. A photo frame's view-only display session may call it too (#4719): it gets only the events its own account created or is for (#4833), with notes left empty.",
		Tags:        []string{"calendar"},
		Params: []serverutil.ParamSpec{
			{Name: "from", In: "query", Required: true, Description: "Range start, RFC 3339"},
			{Name: "to", In: "query", Required: true, Description: "Range end (exclusive), RFC 3339"},
		},
		Response: EventListJSON{},
		Errors:   []int{400, 500},
	},
	"GET /calendar/events/search": {
		Summary:     "Search calendar events",
		Description: "Finds events of the household calendar and every followed calendar whose title, location or notes contain q, ignoring case (#4825). Returns at most 50 events. For a repeating event, nextOccurrence is its earliest occurrence at or after now and previousOccurrence is its latest one before now, RFC 3339 in UTC (midnight UTC standing for the calendar date for an all-day event). When the household has public holidays enabled and the caller has not hidden holidays, holidays holds up to 10 matching deduplicated public holidays across [today - 1 year, today + 2 years] (#4887). q must be at least 2 characters after trimming whitespace.",
		Tags:        []string{"calendar"},
		Params: []serverutil.ParamSpec{
			{Name: "q", In: "query", Required: true, Description: "Substring to match against title, location and notes (at least 2 characters)"},
		},
		Response: SearchResultsJSON{},
		Errors:   []int{400, 500},
	},
	"GET /calendar/holidays/catalog": {
		Summary:     "List supported public holiday countries and regions",
		Description: "Returns the offline catalog of supported countries, optional states/provinces/regions with regional holidays, standalone calendars, and the bundled firstYear through lastYear horizon (#4887).",
		Tags:        []string{"calendar"},
		Response:    HolidayCatalogJSON{},
		Errors:      []int{500},
	},
	"GET /calendar/holidays": {
		Summary:     "List public holidays in a range",
		Description: "Returns read-only public holidays for the household's enabled countries and regions in [from, to) (#4887). Each item carries a YYYY-MM-DD date, title, source (country or region display name), category (public or observance), and optional lunarNote. Holidays never appear in calendar events, reminders, Recently deleted, or iCalendar exports. The range can span at most 400 days. Dates outside the bundled year horizon return an empty list.",
		Tags:        []string{"calendar"},
		Params: []serverutil.ParamSpec{
			{Name: "from", In: "query", Required: true, Description: "Range start, RFC 3339 or YYYY-MM-DD"},
			{Name: "to", In: "query", Required: true, Description: "Range end (exclusive), RFC 3339 or YYYY-MM-DD"},
		},
		Response: HolidayListJSON{},
		Errors:   []int{400, 500},
	},
	"GET /calendar/followed": {
		Summary:     "List followed calendars",
		Description: "Lists every calendar the household follows from an outside address (#4882), by name, with when each was last read and why the last read failed, if it did. The address is returned only to the account that added it: it may carry a secret.",
		Tags:        []string{"calendar"},
		Response:    FollowedListJSON{},
		Errors:      []int{500},
	},
	"POST /calendar/followed": {
		Summary:         "Follow a calendar from its address",
		Description:     "Reads the iCalendar at url once and, when it is one, stores it as a read-only calendar with its events, and tells every open client the calendar changed (#4882). url is http or https, and a calendar subscription link is read as https; an address that is private, loopback or link-local, or redirects to one, is refused, as feeds are. The file may be at most 8 MiB. An empty name takes the calendar's own name, or the address's host. colorIndex is 0 to 5. The Quark reads it again on a schedule: the interval the calendar asks for, held between an hour and a day, or every six hours. An account can follow at most 20 calendars; a second follow of the same address is a 409. No error repeats the address.",
		Tags:            []string{"calendar"},
		Request:         followRequest{},
		RequestRequired: true,
		RequestDesc:     "The calendar's name and address",
		ResponseStatus:  201,
		Response:        FollowedCalendarJSON{},
		Errors:          []int{400, 409, 500},
	},
	"PATCH /calendar/followed/{id}": {
		Summary:         "Rename or recolor a followed calendar",
		Description:     "Changes a followed calendar's name or color, or both; an absent field keeps its value. A recolor repaints the calendar's events. Tells every open client the calendar changed.",
		Tags:            []string{"calendar"},
		Params:          []serverutil.ParamSpec{{Name: "id", In: "path", Type: "integer", Required: true, Description: "Followed calendar ID"}},
		Request:         followUpdateRequest{},
		RequestRequired: true,
		RequestDesc:     "The fields to change",
		Response:        FollowedCalendarJSON{},
		Errors:          []int{400, 404, 500},
	},
	"DELETE /calendar/followed/{id}": {
		Summary:        "Stop following a calendar",
		Description:    "Removes a followed calendar and every one of its events, and tells every open client the calendar changed.",
		Tags:           []string{"calendar"},
		Params:         []serverutil.ParamSpec{{Name: "id", In: "path", Type: "integer", Required: true, Description: "Followed calendar ID"}},
		ResponseStatus: 204,
		Errors:         []int{400, 404, 500},
	},
	"POST /calendar/events": {
		Summary:         "Create a calendar event",
		Description:     "Adds an event to the household calendar, owned by the caller, and tells every open client it changed. Times are RFC 3339; an all-day event starts and ends at midnight UTC, the end exclusive. kind is optional: birthday or anniversary for those all-day yearly events (using year 1604 when the birth or starting year is omitted), or empty for an ordinary event (#4820). repeat is none, daily, weekly, monthly or yearly, and a repeating event must end before it repeats and can last at most 365 days (#4814). repeatInterval repeats every N days, weeks, months or years (1 to 99; absent or null defaults to 1). repeatWeekdays is an optional list of mon..sun for weekly repeats (absent repeats on the start's weekday; weeks group Monday through Sunday). repeatMonthlyBy is optional for monthly repeats: date (or absent) keeps the day of the month and skips months without it, weekday keeps the start's ordinal weekday (1st to 5th), and last_weekday repeats on the last such weekday of each month. Yearly repeats on February 29 fall on February 28 in non-leap years. repeatUntil is a repeating event's last date, inclusive, sent as midnight UTC; it may not fall before the first occurrence's date, null or absent repeats forever, and a one-off event ignores it. reminderMinutes counts back from the start, 0 to a week; an all-day event's may be negative down to -1439 so it falls on its own day (-540 is 9 AM). colorIndex is 0 to 5, or null or absent for Automatic (#4838): the event then takes the calendar color of the one person it is for, its creator's when it names nobody, and comes back with autoColor true and colorIndex that color, or null, the household's neutral color, when it is for several people or everyone. timeZone is the IANA zone the event was made in, like America/New_York, or empty when the client does not know it; any other name is a 400. people names the accounts the event is for by username, at most 100, each an account that is not pending, and household true makes it the whole household's, people joining later included, in place of any names (#4833). Naming someone is a label and a filter, not a permission. An event that names nobody counts as its creator's. private true restricts the event so it exists only for its owner (#4840); it is refused with 400 when the event has no owner or is for the household or anyone else. clientUid is an optional client-generated idempotency key (at most 255 characters, namespaced per account) for offline mobile retries (#4890): retrying with an existing live clientUid returns 200 OK with the existing event instead of creating a duplicate.",
		Tags:            []string{"calendar"},
		Request:         eventRequest{},
		RequestRequired: true,
		RequestDesc:     "The event",
		ResponseStatus:  201,
		Response:        EventJSON{},
		Errors:          []int{400, 500},
	},
	"DELETE /calendar/events/{id}": {
		Summary:     "Delete a calendar event",
		Description: "Soft-deletes an event, every occurrence of a repeating one included, recording when and by whom so it can be undone or restored for 30 days (#4828), and tells every open client it changed. An event of a followed calendar is read-only and is a 403. Another account's private event answers 404, admins included (#4840).",
		Tags:        []string{"calendar"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Event ID"},
		},
		ResponseStatus: 204,
		Errors:         []int{400, 403, 404, 500},
	},
	"DELETE /calendar/events/{id}/occurrence": {
		Summary:     "Delete a calendar event with a recurrence scope",
		Description: "Deletes one occurrence of a repeating event, that occurrence and every one after it, or the whole series, in one transaction, and tells every open client the calendar changed (#4816). scope is one, following or all (absent is all). occurrenceStart is the RFC 3339 start of the occurrence being deleted, required for one and following on a repeating event and refused with 400 when it is not an occurrence of the series. one records occurrenceStart in the series' excludedStarts. following ends the series the day before occurrenceStart and drops skipped starts on or after it; on the first occurrence it deletes the series. all deletes the series. A one-off event ignores scope. Returns the remaining series when it was not deleted. An event of a followed calendar is read-only and is a 403.",
		Tags:        []string{"calendar"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Event ID"},
			{Name: "scope", In: "query", Description: "Which occurrences to delete: one, following, or all (default all)"},
			{Name: "occurrenceStart", In: "query", Description: "Start of the targeted occurrence, RFC 3339 (required for one and following on a repeating event)"},
		},
		Response: OccurrenceChangeJSON{},
		Errors:   []int{400, 403, 404, 500},
	},
	"GET /calendar/events/deleted": {
		Summary:     "List recently deleted calendar events",
		Description: "Lists soft-deleted household calendar events visible to the caller kept for the 30-day recovery window (#4828, #4840), newest deleted first, with who deleted each and when. Private deleted events are listed only to their owner, admins included.",
		Tags:        []string{"calendar"},
		Response:    DeletedEventListJSON{},
		Errors:      []int{500},
	},
	"POST /calendar/events/{id}/restore": {
		Summary:     "Restore a deleted calendar event",
		Description: "Restores a soft-deleted household calendar event as it was (#4828) and tells every open client the calendar changed. Returns 404 when the event does not exist, is not deleted, or is another account's private event, admins included (#4840).",
		Tags:        []string{"calendar"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Event ID"},
		},
		Response: EventJSON{},
		Errors:   []int{400, 404, 500},
	},
	"GET /calendar/events/{id}": {
		Summary:     "Get a calendar event",
		Description: "Returns one event of the household calendar. A repeating event is returned as its series. Another account's private event answers 404, admins included (#4840).",
		Tags:        []string{"calendar"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Event ID"},
		},
		Response: EventJSON{},
		Errors:   []int{400, 404, 500},
	},
	"PUT /calendar/events/{id}": {
		Summary:     "Update a calendar event",
		Description: "Replaces every field of an event, under the same rules as a create, and tells every open client it changed. For a repeating event the change applies to the whole series. The event keeps its owner. A body with neither people nor household keeps who the event is for, so an app that does not know them loses none; a body with either replaces both (#4833). An absent private keeps its value; only the event's owner may turn private on or off (403 otherwise), and another account's private event answers 404, admins included (#4840). When expectedSyncVersion is set and does not match the event's current syncVersion, returns 409 Conflict with {error, event} carrying the current EventJSON for three-way merge (#4890). An event of a followed calendar is read-only and is a 403.",
		Tags:        []string{"calendar"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Event ID"},
		},
		Request:         eventRequest{},
		RequestRequired: true,
		RequestDesc:     "The event's new fields",
		Response:        EventJSON{},
		Errors:          []int{400, 403, 404, 409, 500},
	},
	"PUT /calendar/events/{id}/occurrence": {
		Summary:     "Update a calendar event with a recurrence scope",
		Description: "Changes one occurrence of a repeating event, that occurrence and every one after it, or the whole series, in one transaction, and tells every open client the calendar changed (#4816). scope is one, following or all (absent is all). occurrenceStart is the RFC 3339 start of the occurrence being edited, required for one and following on a repeating event and refused with 400 when it is not an occurrence of the series. one records occurrenceStart in the series' excludedStarts and stores the changed fields as a one-off owned by the series' owner. following ends the series the day before occurrenceStart and creates a new series owned by the series' owner with the changed fields, carrying later skipped starts when the repeat kind and all-day flag stay the same; on the first occurrence it updates the series in place. all updates the whole series. A one-off event ignores scope. A body with neither people nor household keeps who the event is for. When expectedSyncVersion is set and does not match the series' current syncVersion, returns 409 Conflict with {error, event} carrying the current EventJSON without modifying the series (#4890). Returns the series and any created event. An event of a followed calendar is read-only and is a 403.",
		Tags:        []string{"calendar"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Event ID"},
			{Name: "scope", In: "query", Description: "Which occurrences to change: one, following, or all (default all)"},
			{Name: "occurrenceStart", In: "query", Description: "Start of the targeted occurrence, RFC 3339 (required for one and following on a repeating event)"},
		},
		Request:         eventRequest{},
		RequestRequired: true,
		RequestDesc:     "The event's new fields",
		Response:        OccurrenceChangeJSON{},
		Errors:          []int{400, 403, 404, 409, 500},
	},
	"POST /calendar/events/{id}/move": {
		Summary:     "Move a calendar event's occurrence",
		Description: "Moves one occurrence of a repeating event, that occurrence and every one after it, or the whole series. scope is one, following or all. occurrenceStart is the start of the occurrence that was moved, and start and end are where it was dropped, all RFC 3339. one records that start on the series and creates a one-off at the new time, owned by the series' owner and for the series' people. following ends the series the day before that occurrence and creates a new series at the new time with the same repeat rule, for the same people, carrying later skipped starts and shifting chosen weekdays by the same whole-day offset; the first occurrence moves the whole series. all moves the series' own start and end as far as that occurrence moved, shifting skipped starts and chosen weekdays with it. A moved private event stays private, and another account's private event answers 404, admins included (#4840). The series, and the created event when there is one, come back together. An event of a followed calendar is read-only and is a 403.",
		Tags:        []string{"calendar"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Event ID"},
		},
		Request:         moveRequest{},
		RequestRequired: true,
		RequestDesc:     "Which occurrence moved, and where",
		Response:        MoveJSON{},
		Errors:          []int{400, 403, 404, 500},
	},
	"GET /calendar/people": {
		Summary:     "List the people an event can be for",
		Description: "Lists the household's active accounts by username, for choosing who an event is for and for narrowing the calendar to one person (#4833). Any signed-in account may call it. Each carries its id, avatarUpdatedAt (Unix milliseconds) when it has a profile picture, the path and v parameter for /users/{id}/avatar, and its calendar color (#4838): colorIndex, 0 to 5, and colorChosen, false while the account has the color its place in the order accounts were made gives it. Nothing else: every event already shows its owner's username, so this reveals only that an account exists.",
		Tags:        []string{"calendar"},
		Response:    PeopleJSON{},
		Errors:      []int{500},
	},
	"PUT /calendar/people/{username}/color": {
		Summary:         "Set a person's calendar color",
		Description:     "Sets the color, 0 to 5, the calendar draws an account's Automatic events in (#4838), stored as calendarColor in that account's settings (GET /settings/me). An account may set its own; an admin may set anyone's, and anyone else gets 403. An unknown or pending account is a 404. Tells every open client the calendar changed, since events change color with it.",
		Tags:            []string{"calendar"},
		Params:          []serverutil.ParamSpec{{Name: "username", In: "path", Required: true, Description: "The account's username"}},
		Request:         personColorRequest{},
		RequestRequired: true,
		RequestDesc:     "The color",
		Response:        PersonJSON{},
		Errors:          []int{400, 401, 403, 404, 500},
	},
	"GET /calendar/ical": {
		Summary:     "Export the calendar as iCalendar",
		Description: "Streams the household calendar as an RFC 5545 iCalendar file (#1151), one VEVENT per event with a stable UID: the one it was imported under, or one Quark makes. Private events are exported only to their owner, with no exception for admins (#4840). Followed calendars are left out: they are not Quark's to republish. A repeating event carries its RRULE and the occurrences it skips as EXDATEs. An event with a reminder carries one display VALARM whose TRIGGER is the reminder's lead time before the start, or after the start for an all-day event reminded on its own day; colors are left out. The URL is also a subscription feed that Apple Calendar, Google Calendar and Thunderbird can poll. Those apps cannot send an Authorization header, so it accepts the account's calendar link key as ?calendarKey= (#4872), which POST /calendar/ical/link makes and which opens no other route. Requests with a key are rate limited per address, and a wrong, replaced or turned-off key is answered 401 like no key at all. A session token in ?token= is not accepted here.",
		Tags:        []string{"calendar"},
		Params: []serverutil.ParamSpec{
			{Name: "calendarKey", In: "query", Description: "The account's calendar link key, for a calendar app that cannot send an Authorization header"},
		},
		ResponseType: "text/calendar",
		Errors:       []int{401, 429, 500},
	},
	"POST /calendar/ical": {
		Summary:         "Import an iCalendar file",
		Description:     "Adds the events of an .ics file, sent as the raw body in any content type, to the household calendar, owned by the caller (#1151), and tells every open client the calendar changed. Daily, weekly, monthly and yearly rules (including INTERVAL up to 99, weekly BYDAY sets, and monthly positional BYDAY or BYSETPOS) become the matching repeat (#4814), with COUNT or UNTIL as the last date and EXDATEs as skipped occurrences; a modified occurrence becomes a one-off its series skips. Each event keeps its UID (#4878): an event whose UID, and RECURRENCE-ID for a changed occurrence, is already on the calendar is updated to the file's copy and counted as updated, or as unchanged when it already matches, and one the file marks cancelled is deleted and counted as removed. With no UID match, an event whose title, start, end and all-day flag match an event without a UID is that event, so importing a file twice adds nothing. Skipped events are counted by reason in skippedBy (#4880): repeat for rules the presets cannot express (such as hourly, intervals over 99, or multi-date BYMONTHDAY/yearly BYDAY); cancelled for an event the file cancels that is not on the calendar; unreadable for one with no start or title, an end before its start, or anything else a calendar rule refuses. leftOut names up to 20 repeat and 20 unreadable events, with their titles and starts, and nothing else of a skipped event is kept. An added event's first DISPLAY alarm whose TRIGGER is a duration from the start becomes its reminder when a reminder can be that far out (a week before, or for an all-day event up to the end of its day); other alarms are ignored. An imported event names nobody, so it counts as the caller's (#4833), and a second import keeps an event's reminder and color. The body may be at most 8 MiB.",
		Tags:            []string{"calendar"},
		Request:         "",
		RequestRequired: true,
		RequestDesc:     "The iCalendar file",
		RequestType:     "text/calendar",
		Response:        ImportICalJSON{},
		Errors:          []int{400, 413, 500},
	},
	"GET /calendar/ical/link": {
		Summary:     "Get the state of the caller's calendar link",
		Description: "Says whether the caller has a calendar link key (#4872), when it was made and when a calendar app last read the calendar with it. The key itself is never shown again after POST /calendar/ical/link made it: the Quark keeps only its hash. changed is true for an account that existed before calendar link keys and has not made one since: its old link, which carried a session, no longer works.",
		Tags:        []string{"calendar"},
		Response:    CalendarLinkJSON{},
		Errors:      []int{500},
	},
	"POST /calendar/ical/link": {
		Summary:     "Make a new calendar link",
		Description: "Makes the caller's calendar link key (#4872), replacing any it had, which stops working at once, and returns the link to GET /calendar/ical that carries it. The link is shown this once. It opens nothing but the calendar feed, outlives every session, and stops when it is replaced or turned off, or when the account is disabled or deleted.",
		Tags:        []string{"calendar"},
		Response:    CalendarLinkJSON{},
		Errors:      []int{500},
	},
	"DELETE /calendar/ical/link": {
		Summary:     "Turn off the calendar link",
		Description: "Removes the caller's calendar link key (#4872); a calendar app using it gets 401 from then on. Turning off a link that is already off succeeds.",
		Tags:        []string{"calendar"},
		Errors:      []int{500},
	},
}

// EventJSON is the JSON representation of a calendar event. For a repeating
// event, start and end are its first occurrence.
type EventJSON struct {
	ID         int64  `json:"id"`
	CalendarID int64  `json:"calendarId"`
	Title      string `json:"title"`
	Notes      string `json:"notes"`
	Location   string `json:"location"`
	// Start and End are RFC 3339 in UTC. For an all-day event they are
	// midnight UTC standing for the calendar date, and End is exclusive.
	Start    string `json:"start"`
	End      string `json:"end"`
	AllDay   bool   `json:"allDay"`
	TimeZone string `json:"timeZone"`
	// Repeat is none, daily, weekly, monthly or yearly.
	Repeat string `json:"repeat"`
	// RepeatInterval is how many periods pass between occurrences, 1 to 99 (#4814).
	RepeatInterval int `json:"repeatInterval"`
	// RepeatWeekdays are the chosen weekdays (mon..sun) for a weekly series,
	// omitted when none were chosen (#4814).
	RepeatWeekdays []string `json:"repeatWeekdays,omitempty"`
	// RepeatMonthlyBy is weekday or last_weekday for a positional monthly
	// series, omitted when monthly repeats by day of month or for other kinds (#4814).
	RepeatMonthlyBy string `json:"repeatMonthlyBy,omitempty"`
	// RepeatUntil is a repeating event's last date, inclusive, as midnight
	// UTC standing for that calendar date; null repeats forever (#2524).
	RepeatUntil *string `json:"repeatUntil"`
	// ExcludedStarts are occurrence starts a series skips, RFC 3339 UTC.
	// Empty when it skips nothing (#3215).
	ExcludedStarts []string `json:"excludedStarts,omitempty"`
	// ReminderMinutes counts back from Start; null is no reminder.
	ReminderMinutes *int `json:"reminderMinutes"`
	// ColorIndex is the color the event is drawn in, 0 to 5: the one someone
	// gave it, or with AutoColor the color of the one person it is for
	// (#4838). Null is the household's neutral color, which an Automatic event
	// for several people or for everyone takes.
	ColorIndex *int `json:"colorIndex"`
	// AutoColor is true when nobody gave the event a color, so it follows
	// the people it is for.
	AutoColor bool `json:"autoColor"`
	// Owner is the username of the account that created the event, or empty
	// for an event with no owner (#2544).
	Owner string `json:"owner"`
	// Mine is true when the caller created the event.
	Mine bool `json:"mine"`
	// ReadOnly is true for an event of a followed calendar, which update,
	// delete and move refuse with a 403 (#4882).
	ReadOnly bool `json:"readOnly"`
	// People are the usernames of the accounts the event is for, by name;
	// empty when it names nobody or is the whole household's (#4833).
	People []string `json:"people"`
	// Household is true when the event is for the whole household, people
	// who join later included.
	Household bool `json:"household"`
	// ForMe is true when the event is for the caller: the household's, one
	// naming the caller, or, naming nobody, one the caller created.
	ForMe bool `json:"forMe"`
	// Kind is birthday or anniversary for those all-day yearly events, omitted
	// for an ordinary event (#4820).
	Kind string `json:"kind,omitempty"`
	// Private is true when only the event's owner can see or change it (#4840).
	Private bool `json:"private"`
	// SyncVersion is a monotonic server revision bumped on every change (#4890).
	SyncVersion int64  `json:"syncVersion"`
	CreatedAt   string `json:"createdAt"`
	UpdatedAt   string `json:"updatedAt"`
}

// EventListJSON is the response to a list of events.
type EventListJSON struct {
	Events []EventJSON `json:"events"`
}

// SearchResultJSON is one event returned by GET /calendar/events/search (#4825).
// For a repeating event, NextOccurrence is its earliest occurrence at or after
// now and PreviousOccurrence is its latest one before now, RFC 3339 in UTC
// (midnight UTC standing for the calendar date for an all-day event). Both are
// null for a one-off event, or when no such occurrence exists.
type SearchResultJSON struct {
	Event              EventJSON `json:"event"`
	NextOccurrence     *string   `json:"nextOccurrence"`
	PreviousOccurrence *string   `json:"previousOccurrence"`
}

// HolidayJSON is one read-only public holiday returned by GET /calendar/holidays (#4887).
type HolidayJSON struct {
	// Date is the holiday's calendar date as YYYY-MM-DD.
	Date string `json:"date"`
	// Title is the English display name of the holiday.
	Title string `json:"title"`
	// Source names the country, region, or calendar this holiday belongs to.
	Source string `json:"source"`
	// Category is "public" or "observance".
	Category string `json:"category"`
	// LunarNote carries an optional moon-sighting note for lunar calendars.
	LunarNote string `json:"lunarNote,omitempty"`
}

// HolidayListJSON is the response to GET /calendar/holidays.
type HolidayListJSON struct {
	Holidays []HolidayJSON `json:"holidays"`
}

// HolidayCatalogJSON is the response to GET /calendar/holidays/catalog.
type HolidayCatalogJSON struct {
	FirstYear int                           `json:"firstYear"`
	LastYear  int                           `json:"lastYear"`
	Countries []holidaysdata.Country        `json:"countries"`
	Calendars []holidaysdata.CalendarOption `json:"calendars"`
}

// HolidaySearchResultJSON is one deduplicated holiday match returned by
// GET /calendar/events/search alongside matching household events (#4887).
type HolidaySearchResultJSON struct {
	Title              string  `json:"title"`
	Source             string  `json:"source"`
	Category           string  `json:"category"`
	LunarNote          string  `json:"lunarNote,omitempty"`
	NextOccurrence     *string `json:"nextOccurrence"`
	PreviousOccurrence *string `json:"previousOccurrence"`
}

// SearchResultsJSON is the response to a calendar event search.
type SearchResultsJSON struct {
	Results  []SearchResultJSON        `json:"results"`
	Holidays []HolidaySearchResultJSON `json:"holidays,omitempty"`
}

// DeletedEventJSON is a soft-deleted calendar event in Recently deleted
// (#4828): the event itself plus when and by whom it was deleted.
type DeletedEventJSON struct {
	EventJSON
	// DeletedAt is when the event was deleted, RFC 3339 in UTC.
	DeletedAt string `json:"deletedAt"`
	// DeletedBy is the username of the account that deleted the event, or
	// empty when unknown or the account was removed.
	DeletedBy string `json:"deletedBy"`
}

// DeletedEventListJSON is the response to GET /calendar/events/deleted.
type DeletedEventListJSON struct {
	Events []DeletedEventJSON `json:"events"`
}

// eventRequest is the body of a create or an update.
type eventRequest struct {
	Title    string `json:"title"`
	Notes    string `json:"notes"`
	Location string `json:"location"`
	// Start and End are RFC 3339. An all-day event sends midnight UTC.
	Start    string `json:"start" binding:"required"`
	End      string `json:"end" binding:"required"`
	AllDay   bool   `json:"allDay"`
	TimeZone string `json:"timeZone"`
	// Repeat is none, daily, weekly, monthly or yearly; empty is none.
	Repeat string `json:"repeat"`
	// RepeatInterval is how many periods pass between occurrences, 1 to 99 (#4814).
	// Null or absent defaults to 1.
	RepeatInterval *int `json:"repeatInterval,omitempty"`
	// RepeatWeekdays are the chosen weekdays (mon..sun) for a weekly series (#4814).
	// Absent repeats on the start's weekday.
	RepeatWeekdays []string `json:"repeatWeekdays,omitempty"`
	// RepeatMonthlyBy is date (or empty), weekday or last_weekday for a monthly
	// series (#4814).
	RepeatMonthlyBy string `json:"repeatMonthlyBy,omitempty"`
	// RepeatUntil is the last date a repeating event occurs on, inclusive,
	// as midnight UTC. Null or absent repeats forever; a one-off event
	// ignores it.
	RepeatUntil *string `json:"repeatUntil"`
	// ExcludedStarts are occurrence starts a series skips, RFC 3339 UTC.
	// Absent skips nothing. A one-off event ignores them (#3215).
	ExcludedStarts  []string `json:"excludedStarts,omitempty"`
	ReminderMinutes *int     `json:"reminderMinutes"`
	// ColorIndex is 0 to 5, or null or absent for Automatic: the color of the
	// people the event is for (#4838).
	ColorIndex *int `json:"colorIndex"`
	// People are the usernames of the accounts the event is for (#4833).
	// Household true is the whole household, and replaces them. A create
	// with neither names nobody; an update with neither keeps the event's.
	People    *[]string `json:"people,omitempty"`
	Household *bool     `json:"household,omitempty"`
	// Kind is birthday, anniversary, or empty for an ordinary event (#4820).
	Kind string `json:"kind,omitempty"`
	// Private restricts the event so only its owner can see or change it
	// (#4840). Absent defaults to false on create and keeps the value on update.
	Private *bool `json:"private,omitempty"`
	// ClientUID is an optional client-generated idempotency key on create
	// (at most 255 characters, namespaced per account) (#4890).
	ClientUID string `json:"clientUid,omitempty"`
	// ExpectedSyncVersion, when set on an update, requires the event's current
	// syncVersion to match or fails with 409 Conflict (#4890).
	ExpectedSyncVersion *int64 `json:"expectedSyncVersion,omitempty"`
}

// moveRequest is the body of a move of one occurrence, or of the series.
type moveRequest struct {
	// Scope is one, following or all.
	Scope           string `json:"scope"`
	OccurrenceStart string `json:"occurrenceStart"`
	Start           string `json:"start"`
	End             string `json:"end"`
}

// MoveJSON is the series after a move, plus the one-off or new series when
// the move created one.
type MoveJSON struct {
	Series  EventJSON  `json:"series"`
	Created *EventJSON `json:"created,omitempty"`
}

// OccurrenceChangeJSON is the series after a scoped update or delete, plus the
// one-off or new series when the change created one. Series is omitted when the
// operation deleted the series itself (#4816).
type OccurrenceChangeJSON struct {
	Series  *EventJSON `json:"series,omitempty"`
	Created *EventJSON `json:"created,omitempty"`
}

// CalendarLinkJSON is the state of an account's calendar link (#4872).
type CalendarLinkJSON struct {
	// Enabled says the account has a link that works.
	Enabled bool `json:"enabled"`
	// URL is the link itself, only in the answer to the request that made it.
	URL string `json:"url,omitempty"`
	// CreatedAt is when the link was made, RFC 3339, when there is one.
	CreatedAt string `json:"createdAt,omitempty"`
	// LastUsedAt is when a calendar app last read the calendar with the link,
	// RFC 3339; empty when it never has.
	LastUsedAt string `json:"lastUsedAt,omitempty"`
	// Changed says the account's old link, which carried a session, stopped
	// working when calendar link keys arrived and no new one has been made.
	Changed bool `json:"changed"`
}

// FollowedCalendarJSON is a followed calendar (#4882).
type FollowedCalendarJSON struct {
	ID   int64  `json:"id"`
	Name string `json:"name"`
	// URL is the calendar's address, sent only to the account that added it:
	// it may carry a secret.
	URL        string `json:"url,omitempty"`
	ColorIndex int    `json:"colorIndex"`
	// AddedBy is the username of the account that followed it, or empty.
	AddedBy string `json:"addedBy"`
	// Mine is true when the caller followed it.
	Mine bool `json:"mine"`
	// LastFetchedAt is the last good read, RFC 3339, or null before one.
	LastFetchedAt *string `json:"lastFetchedAt"`
	// LastError is why the last read failed, empty after a good one.
	LastError string `json:"lastError"`
}

// FollowedListJSON is the response to a list of followed calendars.
type FollowedListJSON struct {
	Calendars []FollowedCalendarJSON `json:"calendars"`
}

// followRequest is the body of a follow.
type followRequest struct {
	Name string `json:"name"`
	// URL is http, https or webcal.
	URL        string `json:"url" binding:"required"`
	ColorIndex int    `json:"colorIndex"`
}

// followUpdateRequest is the body of a rename or recolor; an absent field
// keeps its value.
type followUpdateRequest struct {
	Name       *string `json:"name"`
	ColorIndex *int    `json:"colorIndex"`
}

// PersonJSON is an account an event can be for (#4833).
type PersonJSON struct {
	// ID is the account's id, for /users/{id}/avatar.
	ID       int64  `json:"id"`
	Username string `json:"username"`
	// AvatarUpdatedAt is the profile picture's version in Unix milliseconds,
	// absent when the account has none.
	AvatarUpdatedAt int64 `json:"avatarUpdatedAt,omitempty"`
	// ColorIndex is the account's calendar color, 0 to 5 (#4838).
	ColorIndex int `json:"colorIndex"`
	// ColorChosen is true when the account picked ColorIndex itself, false
	// while it has the one the order accounts were made gave it.
	ColorChosen bool `json:"colorChosen"`
}

// personColorRequest is the body of a calendar color change.
type personColorRequest struct {
	// ColorIndex is 0 to 5.
	ColorIndex *int `json:"colorIndex" binding:"required"`
}

// PeopleJSON lists the accounts an event can be for, by username.
type PeopleJSON struct {
	People []PersonJSON `json:"people"`
}

// ImportICalJSON counts what an iCalendar import did: events added, updated
// to the file's copy, already there as the file has them, deleted as the file
// cancels them, and skipped because the calendar cannot hold them. skipped is
// the total; skippedBy splits it by reason, and leftOut names up to 20 of
// each reason worth a person's look (#4880).
type ImportICalJSON struct {
	Imported  int             `json:"imported"`
	Updated   int             `json:"updated"`
	Unchanged int             `json:"unchanged"`
	Removed   int             `json:"removed"`
	Skipped   int             `json:"skipped"`
	SkippedBy ICalSkippedJSON `json:"skippedBy"`
	LeftOut   []LeftOutJSON   `json:"leftOut"`
}

// ICalSkippedJSON counts an import's skipped events by reason: a repeat the
// calendar cannot express, cancelled in the file with nothing to remove, or
// not readable as an event.
type ICalSkippedJSON struct {
	Repeat     int `json:"repeat"`
	Cancelled  int `json:"cancelled"`
	Unreadable int `json:"unreadable"`
}

// LeftOutJSON is one skipped event an import names. reason is repeat or
// unreadable; start is RFC 3339, midnight UTC on the date for an all-day
// event, and absent when the file has none that can be read.
type LeftOutJSON struct {
	Reason string  `json:"reason"`
	Title  string  `json:"title"`
	Start  *string `json:"start,omitempty"`
	AllDay bool    `json:"allDay"`
}

// importICalJSON is result as the API answers it.
func importICalJSON(result ImportICalResult) ImportICalJSON {
	leftOut := make([]LeftOutJSON, len(result.LeftOut))
	for i, e := range result.LeftOut {
		leftOut[i] = LeftOutJSON{Reason: string(e.Reason), Title: e.Title, AllDay: e.AllDay}
		if e.Start != nil {
			start := e.Start.Format(time.RFC3339)
			leftOut[i].Start = &start
		}
	}
	return ImportICalJSON{
		Imported: result.Imported, Updated: result.Updated, Unchanged: result.Unchanged, Removed: result.Removed,
		Skipped: result.Skipped.Total(), SkippedBy: ICalSkippedJSON(result.Skipped), LeftOut: leftOut,
	}
}

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/calendar/sync", r.syncEvents),
		serverutil.ApiRoute("GET", "/calendar/events", r.listEvents, serverutil.WithDisplayAccess()),
		serverutil.ApiRoute("GET", "/calendar/events/search", r.searchEvents),
		serverutil.ApiRoute("GET", "/calendar/events/deleted", r.listDeletedEvents),
		serverutil.ApiRoute("GET", "/calendar/events/:id", r.getEvent),
		serverutil.ApiRoute("POST", "/calendar/events", r.createEvent),
		serverutil.ApiRoute("PUT", "/calendar/events/:id", r.updateEvent),
		serverutil.ApiRoute("PUT", "/calendar/events/:id/occurrence", r.updateEventOccurrence),
		serverutil.ApiRoute("POST", "/calendar/events/:id/move", r.moveEvent),
		serverutil.ApiRoute("POST", "/calendar/events/:id/restore", r.restoreEvent),
		serverutil.ApiRoute("DELETE", "/calendar/events/:id", r.deleteEvent),
		serverutil.ApiRoute("DELETE", "/calendar/events/:id/occurrence", r.deleteEventOccurrence),
		serverutil.ApiRoute("GET", "/calendar/holidays/catalog", r.holidayCatalog),
		serverutil.ApiRoute("GET", "/calendar/holidays", r.listHolidays),
		serverutil.ApiRoute("GET", "/calendar/people", r.listPeople),
		serverutil.ApiRoute("PUT", "/calendar/people/:username/color", r.setPersonColor),
		serverutil.ApiRoute("GET", "/calendar/ical", r.exportICal, serverutil.WithCalendarKey()),
		serverutil.ApiRoute("GET", "/calendar/ical/link", r.getCalendarLink),
		serverutil.ApiRoute("POST", "/calendar/ical/link", r.makeCalendarLink),
		serverutil.ApiRoute("DELETE", "/calendar/ical/link", r.turnOffCalendarLink),
		serverutil.ApiRoute("POST", "/calendar/ical", r.importICal),
		serverutil.ApiRoute("GET", "/calendar/followed", r.listFollowed),
		serverutil.ApiRoute("POST", "/calendar/followed", r.follow),
		serverutil.ApiRoute("PATCH", "/calendar/followed/:id", r.updateFollowed),
		serverutil.ApiRoute("DELETE", "/calendar/followed/:id", r.unfollow),
	}, routeOps)
}

// errEventNotFound is what a caller hears about an event that does not exist.
var errEventNotFound = errors.New("event not found")

// errBadID answers an id that is not a number.
var errBadID = errors.New("event id must be a number")

// eventID reads the :id path parameter.
func eventID(c *gin.Context) (int64, bool) {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	return id, err == nil
}

// parseInstant reads an RFC 3339 time from a request, naming the field when it
// cannot.
func parseInstant(field, value string) (time.Time, error) {
	t, err := time.Parse(time.RFC3339, value)
	if err != nil {
		return time.Time{}, errors.New(field + " must be an RFC 3339 time")
	}
	return t, nil
}

// bindError says why an event body could not be read (#2537): a field of the
// wrong JSON type is named with the type it needs, a missing start or end is
// reported as such, and anything else is a malformed body.
func bindError(err error) error {
	var typeErr *json.UnmarshalTypeError
	var missing validator.ValidationErrors
	switch {
	case errors.As(err, &typeErr) && typeErr.Field != "":
		return errors.New(typeErr.Field + " must be " + jsonKind(typeErr.Type))
	case errors.As(err, &missing):
		return errors.New("start and end are required")
	default:
		return errors.New("the body must be a JSON event")
	}
}

// jsonKind names, for a client, the JSON value a Go field of type t takes.
func jsonKind(t reflect.Type) string {
	switch t.Kind() {
	case reflect.Int, reflect.Int8, reflect.Int16, reflect.Int32, reflect.Int64:
		return "a whole number"
	case reflect.Bool:
		return "true or false"
	case reflect.String:
		return "a string"
	default:
		return "a " + t.Kind().String()
	}
}

// toInput converts a request body into the service's input.
func toInput(req eventRequest) (EventInput, error) {
	start, err := parseInstant("start", req.Start)
	if err != nil {
		return EventInput{}, err
	}
	end, err := parseInstant("end", req.End)
	if err != nil {
		return EventInput{}, err
	}
	var until *time.Time
	if req.RepeatUntil != nil {
		t, err := parseInstant("repeatUntil", *req.RepeatUntil)
		if err != nil {
			return EventInput{}, err
		}
		until = &t
	}
	excluded := make([]time.Time, 0, len(req.ExcludedStarts))
	for _, raw := range req.ExcludedStarts {
		start, err := parseInstant("excludedStarts", raw)
		if err != nil {
			return EventInput{}, err
		}
		excluded = append(excluded, start)
	}
	var repeatInterval int
	if req.RepeatInterval != nil {
		if *req.RepeatInterval < 1 || *req.RepeatInterval > MaxRepeatInterval {
			return EventInput{}, invalid("repeatInterval must be between 1 and " + strconv.Itoa(MaxRepeatInterval))
		}
		repeatInterval = *req.RepeatInterval
	}
	var repeatWeekdays []time.Weekday
	if len(req.RepeatWeekdays) > 0 {
		repeatWeekdays = make([]time.Weekday, 0, len(req.RepeatWeekdays))
		for _, raw := range req.RepeatWeekdays {
			wd, ok := ParseWeekday(raw)
			if !ok {
				return EventInput{}, invalid("repeatWeekdays must use mon, tue, wed, thu, fri, sat or sun")
			}
			repeatWeekdays = append(repeatWeekdays, wd)
		}
	}
	var people *People
	if req.People != nil || req.Household != nil {
		people = &People{}
		if req.People != nil {
			people.Usernames = *req.People
		}
		if req.Household != nil {
			people.Household = *req.Household
		}
	}
	return EventInput{
		People:          people,
		Title:           req.Title,
		Notes:           req.Notes,
		Location:        req.Location,
		Start:           start,
		End:             end,
		AllDay:          req.AllDay,
		TimeZone:        req.TimeZone,
		Repeat:          Repeat(req.Repeat),
		RepeatInterval:  repeatInterval,
		RepeatWeekdays:  repeatWeekdays,
		RepeatMonthlyBy: MonthlyBy(req.RepeatMonthlyBy),
		RepeatUntil:     until,
		ReminderMinutes: req.ReminderMinutes,
		ColorIndex:      req.ColorIndex,
		ExcludedStarts:  excluded,
		Kind:            EventKind(req.Kind),
		Private:         req.Private,
		ClientUID:       req.ClientUID,
	}, nil
}

// toEventJSON converts a stored event for a response to account caller,
// drawn in the colors each account chose (ListPersonColorsResult.ByID).
func toEventJSON(e Event, caller int64, colors map[int64]int) EventJSON {
	var until *string
	if e.RepeatUntil != nil {
		s := e.RepeatUntil.UTC().Format(time.RFC3339)
		until = &s
	}
	var excluded []string
	for _, start := range e.ExcludedStarts {
		excluded = append(excluded, start.UTC().Format(time.RFC3339))
	}
	var weekdays []string
	for _, wd := range e.RepeatWeekdays {
		weekdays = append(weekdays, WeekdayName(wd))
	}
	people := make([]string, 0, len(e.People))
	for _, person := range e.People {
		people = append(people, person.Username)
	}
	return EventJSON{
		People:          people,
		Household:       e.Household,
		ForMe:           e.IsFor(caller),
		Private:         e.Private,
		ID:              e.ID,
		CalendarID:      e.CalendarID,
		Title:           e.Title,
		Notes:           e.Notes,
		Location:        e.Location,
		Start:           e.Start.UTC().Format(time.RFC3339),
		End:             e.End.UTC().Format(time.RFC3339),
		AllDay:          e.AllDay,
		TimeZone:        e.TimeZone,
		Repeat:          string(e.Repeat),
		RepeatInterval:  max(e.RepeatInterval, 1),
		RepeatWeekdays:  weekdays,
		RepeatMonthlyBy: string(e.RepeatMonthlyBy),
		RepeatUntil:     until,
		ReminderMinutes: e.ReminderMinutes,
		ColorIndex:      e.DisplayColor(colors),
		AutoColor:       e.ColorIndex == nil,
		ExcludedStarts:  excluded,
		Owner:           e.OwnerName,
		Mine:            e.OwnerID != 0 && e.OwnerID == caller,
		ReadOnly:        e.ReadOnly,
		Kind:            string(e.Kind),
		SyncVersion:     e.SyncVersion,
		CreatedAt:       e.CreatedAt.UTC().Format(time.RFC3339),
		UpdatedAt:       e.UpdatedAt.UTC().Format(time.RFC3339),
	}
}

// toDeletedEventJSON converts a soft-deleted event for Recently deleted.
func toDeletedEventJSON(e DeletedEvent, caller int64, colors map[int64]int) DeletedEventJSON {
	return DeletedEventJSON{
		EventJSON: toEventJSON(e.Event, caller, colors),
		DeletedAt: e.DeletedAt.UTC().Format(time.RFC3339),
		DeletedBy: e.DeletedByName,
	}
}

// eventError maps sql.ErrNoRows to 404 and delegates domain HTTP errors to
// serverutil.ErrorResponse.
func eventError(err error) *serverutil.Response {
	if errors.Is(err, sql.ErrNoRows) {
		return serverutil.NotFound(errEventNotFound)
	}
	return serverutil.ErrorResponse(err)
}

// toFollowedJSON converts a followed calendar for a response to account
// caller, who sees the address only when they added it.
func toFollowedJSON(c FollowedCalendar, caller int64) FollowedCalendarJSON {
	mine := c.AddedBy != 0 && c.AddedBy == caller
	out := FollowedCalendarJSON{
		ID:         c.ID,
		Name:       c.Name,
		ColorIndex: c.ColorIndex,
		AddedBy:    c.AddedByName,
		Mine:       mine,
		LastError:  c.LastError,
	}
	if mine {
		out.URL = c.URL
	}
	if c.LastFetchedAt != nil {
		s := c.LastFetchedAt.UTC().Format(time.RFC3339)
		out.LastFetchedAt = &s
	}
	return out
}

// publishEventChanged notifies every open client that the calendar changed.
// Private events carry 0 so no private event detail, not even an id, leaks on
// the shared bus (#4840).
func (r *router) publishEventChanged(id int64, private bool) {
	if private {
		id = 0
	}
	r.publishChanged(id)
}

// publishChanged tells every open client that event id changed, so each
// fetches the range it shows again.
func (r *router) publishChanged(id int64) {
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventCalendarChanged, Data: id})
	}
}
