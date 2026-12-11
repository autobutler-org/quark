package v0_calendar

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

var routeOps = map[string]serverutil.OperationSpec{
	"GET /calendar/events": {
		Summary:     "List calendar events in a range",
		Description: "Lists the household calendar's one-off events that overlap [from, to) and every repeating event with an occurrence there, by start. A series whose repeatUntil date ends before the range is left out; one without repeatUntil repeats forever. A repeating event is listed once, as its first occurrence and preset; the client expands the occurrences. The range is widened by a day each way so all-day events are not missed at its edges, and can span at most 400 days.",
		Tags:        []string{"calendar"},
		Params: []serverutil.ParamSpec{
			{Name: "from", In: "query", Required: true, Description: "Range start, RFC 3339"},
			{Name: "to", In: "query", Required: true, Description: "Range end (exclusive), RFC 3339"},
		},
		Response: EventListJSON{},
		Errors:   []int{400, 500},
	},
	"POST /calendar/events": {
		Summary:         "Create a calendar event",
		Description:     "Adds an event to the household calendar, owned by the caller, and tells every open client it changed. Times are RFC 3339; an all-day event starts and ends at midnight UTC, the end exclusive. repeat is none, daily, weekly or monthly, and a repeating event must end before it repeats. repeatUntil is a repeating event's last date, inclusive, sent as midnight UTC; it may not fall before the first occurrence's date, null or absent repeats forever, and a one-off event ignores it. reminderMinutes counts back from the start, 0 to a week; an all-day event's may be negative down to -1439 so it falls on its own day (-540 is 9 AM). colorIndex is 0 to 5. timeZone is the IANA zone the event was made in, like America/New_York, or empty when the client does not know it; any other name is a 400.",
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
		Description: "Deletes an event, every occurrence of a repeating one included, and tells every open client it changed.",
		Tags:        []string{"calendar"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Event ID"},
		},
		ResponseStatus: 204,
		Errors:         []int{400, 404, 500},
	},
	"GET /calendar/events/{id}": {
		Summary:     "Get a calendar event",
		Description: "Returns one event of the household calendar. A repeating event is returned as its series.",
		Tags:        []string{"calendar"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Event ID"},
		},
		Response: EventJSON{},
		Errors:   []int{400, 404, 500},
	},
	"PUT /calendar/events/{id}": {
		Summary:     "Update a calendar event",
		Description: "Replaces every field of an event, under the same rules as a create, and tells every open client it changed. For a repeating event the change applies to the whole series. The event keeps its owner.",
		Tags:        []string{"calendar"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Event ID"},
		},
		Request:         eventRequest{},
		RequestRequired: true,
		RequestDesc:     "The event's new fields",
		Response:        EventJSON{},
		Errors:          []int{400, 404, 500},
	},
	"POST /calendar/events/{id}/move": {
		Summary:     "Move a calendar event's occurrence",
		Description: "Moves one occurrence of a repeating event, that occurrence and every one after it, or the whole series. scope is one, following or all. occurrenceStart is the start of the occurrence that was moved, and start and end are where it was dropped, all RFC 3339. one records that start on the series and creates a one-off at the new time, owned by the series' owner. following ends the series the day before that occurrence and creates a new series at the new time, carrying later skipped starts shifted by the same amount; the first occurrence moves the whole series. all moves the series' own start and end as far as that occurrence moved. The series, and the created event when there is one, come back together.",
		Tags:        []string{"calendar"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Event ID"},
		},
		Request:         moveRequest{},
		RequestRequired: true,
		RequestDesc:     "Which occurrence moved, and where",
		Response:        MoveJSON{},
		Errors:          []int{400, 404, 500},
	},
	"GET /calendar/ical": {
		Summary:     "Export the calendar as iCalendar",
		Description: "Streams the household calendar as an RFC 5545 iCalendar file (#1151), one VEVENT per event with a stable UID. A repeating event carries its RRULE and the occurrences it skips as EXDATEs; reminders and colors are left out. The URL is also a subscription feed that Apple Calendar, Google Calendar and Thunderbird can poll, and it accepts ?token= in place of the Authorization header because those apps cannot send one; GET /calendar/ical/url hands out such a link.",
		Tags:        []string{"calendar"},
		Params: []serverutil.ParamSpec{
			{Name: "token", In: "query", Description: "Session token, for a calendar app that cannot send an Authorization header"},
		},
		ResponseType: "text/calendar",
		Errors:       []int{500},
	},
	"POST /calendar/ical": {
		Summary:         "Import an iCalendar file",
		Description:     "Adds the events of an .ics file, sent as the raw body in any content type, to the household calendar, owned by the caller (#1151), and tells every open client the calendar changed. Daily, weekly and monthly rules become the matching repeat, with COUNT or UNTIL as the last date and EXDATEs as skipped occurrences; a modified occurrence becomes a one-off its series skips. Yearly rules, intervals, extra BYDAY or BYMONTHDAY values, cancelled events, events that break a calendar rule, and events whose title, start, end and all-day flag match an existing one are skipped and counted, so importing a file twice adds nothing. Reminders are not imported. The body may be at most 8 MiB.",
		Tags:            []string{"calendar"},
		Request:         "",
		RequestRequired: true,
		RequestDesc:     "The iCalendar file",
		RequestType:     "text/calendar",
		Response:        ImportICalJSON{},
		Errors:          []int{400, 413, 500},
	},
	"GET /calendar/ical/url": {
		Summary:     "Get the calendar's subscription link",
		Description: "Returns a link to GET /calendar/ical that a calendar app (Apple Calendar, Google Calendar, Thunderbird) can subscribe to (#1151). The link carries the caller's own session token as ?token=, which the subscribing app presents on every fetch and which stays alive as long as it is used; signing that session out ends the subscription. A request signed in some other way than a session (Basic, a download token) has no token to hand out and is a 404.",
		Tags:        []string{"calendar"},
		Response:    ICalURLJSON{},
		Errors:      []int{404},
	},
}
