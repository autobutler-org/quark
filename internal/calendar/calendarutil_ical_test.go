package calendar_test

import (
	"bytes"
	"context"
	_ "embed"
	"errors"
	"fmt"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/calendar"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
)

// importCounts is an import's counts, without the events it names, so a
// test can compare them whole.
type importCounts struct {
	Imported, Updated, Unchanged, Removed int
	Skipped                               calendar.ICalSkipped
}

func importICalResult(t *testing.T, database *db.DatabaseSqlc, text string) calendar.ImportICalResult {
	t.Helper()
	result, err := calendar.ImportICal(context.Background(), calendar.ImportICalParams{Database: database, Reader: strings.NewReader(text)})
	if err != nil {
		t.Fatalf("ImportICal: %v", err)
	}
	return result
}

func importICal(t *testing.T, database *db.DatabaseSqlc, text string) importCounts {
	t.Helper()
	r := importICalResult(t, database, text)
	return importCounts{r.Imported, r.Updated, r.Unchanged, r.Removed, r.Skipped}
}

// googleSkips is what googleExport leaves out: the yearly-by-weekday rule
// (still inexpressible) and the cancelled event.
var googleSkips = calendar.ICalSkipped{Repeat: 1, Cancelled: 1}

// byTitle lists every event in October and November 2026 by title.
func byTitle(t *testing.T, q db.Querier) map[string]calendar.Event {
	t.Helper()
	list, err := calendar.ListEvents(context.Background(), calendar.ListEventsParams{
		Queries: q, From: at("2026-10-01T00:00:00Z"), To: at("2026-12-01T00:00:00Z"),
	})
	if err != nil {
		t.Fatalf("ListEvents: %v", err)
	}
	events := map[string]calendar.Event{}
	for _, e := range list.Events {
		events[e.Title] = e
	}
	return events
}

func TestICalRoundTrip(t *testing.T) {
	source := dbtest.NewDB(t)
	until := at("2026-12-29T00:00:00Z")
	notes := "Bring wine, cheese\nand bread; " + strings.Repeat("é", 60)
	originals := []calendar.Event{
		create(t, source.Queries, calendar.EventInput{
			Title: "Standup", Start: at("2026-10-06T09:00:00-07:00"), End: at("2026-10-06T10:00:00-07:00"),
			TimeZone: "America/Los_Angeles", Repeat: calendar.RepeatWeekly, RepeatUntil: &until,
			ExcludedStarts: []time.Time{at("2026-10-13T16:00:00Z")},
		}),
		create(t, source.Queries, calendar.EventInput{
			Title: "Trip", Start: at("2026-10-10T00:00:00Z"), End: at("2026-10-12T00:00:00Z"), AllDay: true,
		}),
		create(t, source.Queries, calendar.EventInput{
			Title: "Dinner", Notes: notes, Location: "Home", Start: at("2026-10-20T18:00:00Z"), End: at("2026-10-20T19:00:00Z"),
		}),
	}

	var out bytes.Buffer
	exported, err := calendar.ExportICal(context.Background(), calendar.ExportICalParams{Queries: source.Queries, Writer: &out})
	if err != nil || exported.Events != 3 {
		t.Fatalf("ExportICal = %+v, %v; want 3 events", exported, err)
	}
	text := out.String()
	for _, want := range []string{
		"BEGIN:VCALENDAR\r\n",
		"DTSTART;TZID=America/Los_Angeles:20261006T090000\r\n",
		"RRULE:FREQ=WEEKLY;UNTIL=20261230T075959Z\r\n",
		"EXDATE;TZID=America/Los_Angeles:20261013T090000\r\n",
		"DTSTART;VALUE=DATE:20261010\r\n",
		"DTEND;VALUE=DATE:20261012\r\n",
		"DTSTART:20261020T180000Z\r\n",
		"DESCRIPTION:Bring wine\\, cheese\\nand bread\\; ",
		"\r\n ",
	} {
		if !strings.Contains(text, want) {
			t.Errorf("export lacks %q:\n%s", want, text)
		}
	}
	for _, line := range strings.Split(strings.TrimSuffix(text, "\r\n"), "\r\n") {
		if len(line) > 75 || strings.Contains(line, "\n") {
			t.Errorf("line %q is longer than 75 octets or not CRLF-ended", line)
		}
	}

	target := dbtest.NewDB(t)
	if got := importICal(t, target, text); got != (importCounts{Imported: 3}) {
		t.Fatalf("import = %+v, want 3 imported", got)
	}
	imported := byTitle(t, target.Queries)
	for _, want := range originals {
		got, ok := imported[want.Title]
		if !ok {
			t.Errorf("%s was not imported", want.Title)
			continue
		}
		if !got.Start.Equal(want.Start) || !got.End.Equal(want.End) || got.AllDay != want.AllDay ||
			got.TimeZone != want.TimeZone || got.Repeat != want.Repeat || got.Notes != want.Notes ||
			got.Location != want.Location || !reflect.DeepEqual(got.RepeatUntil, want.RepeatUntil) ||
			!reflect.DeepEqual(got.ExcludedStarts, want.ExcludedStarts) {
			t.Errorf("imported %+v\nwant     %+v", got, want)
		}
	}

	expand := func(e calendar.Event) []calendar.Occurrence {
		result, err := calendar.ExpandEvent(calendar.ExpandEventParams{Event: e, From: at("2026-10-15T00:00:00Z"), To: at("2026-11-15T00:00:00Z")})
		if err != nil {
			t.Fatalf("ExpandEvent: %v", err)
		}
		return result
	}
	if got, want := expand(imported["Standup"]), expand(originals[0]); !reflect.DeepEqual(got, want) || len(want) != 4 {
		t.Errorf("imported occurrences = %v, want %v", got, want)
	}

	if got := importICal(t, target, text); got != (importCounts{Unchanged: 3}) {
		t.Errorf("second import = %+v, want every event already there", got)
	}
}

// googleExport is shaped like Google Calendar's export: a calendar zone, a
// VTIMEZONE, folded text, an alarm, and a moved occurrence.
const googleExport = `BEGIN:VCALENDAR
PRODID:-//Google Inc//Google Calendar 70.9054//EN
VERSION:2.0
CALSCALE:GREGORIAN
METHOD:PUBLISH
X-WR-CALNAME:Family
X-WR-TIMEZONE:America/New_York
BEGIN:VTIMEZONE
TZID:America/New_York
BEGIN:DAYLIGHT
TZOFFSETFROM:-0500
TZOFFSETTO:-0400
DTSTART:19700308T020000
RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=2SU
END:DAYLIGHT
END:VTIMEZONE
BEGIN:VEVENT
DTSTART;TZID=America/New_York:20261006T183000
DTEND;TZID=America/New_York:20261006T193000
RRULE:FREQ=WEEKLY;WKST=SU;BYDAY=TU;COUNT=4
DTSTAMP:20261001T120000Z
UID:piano@google.com
DESCRIPTION:Bring the music book\, and the metronome. This line is long eno
 ugh to be folded.
LOCATION:Music school
STATUS:CONFIRMED
SUMMARY:Piano
BEGIN:VALARM
ACTION:DISPLAY
DESCRIPTION:This is an event reminder
TRIGGER:-P0DT0H30M0S
END:VALARM
END:VEVENT
BEGIN:VEVENT
DTSTART;TZID=America/New_York:20261014T190000
DTEND;TZID=America/New_York:20261014T200000
DTSTAMP:20261001T120000Z
UID:piano@google.com
RECURRENCE-ID;TZID=America/New_York:20261013T183000
SUMMARY:Piano (moved)
END:VEVENT
BEGIN:VEVENT
DTSTART;VALUE=DATE:20261015
DTEND;VALUE=DATE:20261016
RRULE:FREQ=YEARLY
UID:birthday@google.com
SUMMARY:Birthday
END:VEVENT
BEGIN:VEVENT
DTSTART:20261016T150000Z
DTEND:20261016T160000Z
RRULE:FREQ=WEEKLY;INTERVAL=2
UID:fortnightly@google.com
SUMMARY:Fortnightly
END:VEVENT
BEGIN:VEVENT
DTSTART;VALUE=DATE:20261126
DTEND;VALUE=DATE:20261127
RRULE:FREQ=YEARLY;BYMONTH=11;BYDAY=4TH
UID:holiday@google.com
SUMMARY:Holiday
END:VEVENT
BEGIN:VEVENT
DTSTART:20261017T150000Z
DTEND:20261017T160000Z
UID:cancelled@google.com
STATUS:CANCELLED
SUMMARY:Cancelled
END:VEVENT
BEGIN:VEVENT
DTSTART:20261008T120000
DTEND:20261008T130000
UID:floating@google.com
SUMMARY:Lunch
END:VEVENT
BEGIN:VEVENT
DTSTART:20261009T140000Z
DURATION:PT1H30M
UID:duration@google.com
SUMMARY:Workshop
END:VEVENT
END:VCALENDAR
`

func TestImportGoogleExport(t *testing.T) {
	database := dbtest.NewDB(t)
	if got := importICal(t, database, googleExport); got != (importCounts{Imported: 6, Skipped: googleSkips}) {
		t.Fatalf("import = %+v, want 6 imported and the yearly-by-weekday and cancelled ones skipped", got)
	}
	events := byTitle(t, database.Queries)

	piano := events["Piano"]
	if piano.Repeat != calendar.RepeatWeekly || piano.TimeZone != "America/New_York" ||
		!piano.Start.Equal(at("2026-10-06T22:30:00Z")) || !piano.End.Equal(at("2026-10-06T23:30:00Z")) {
		t.Errorf("piano = %+v, want a weekly series at 6:30 PM New York time", piano)
	}
	if piano.RepeatUntil == nil || !piano.RepeatUntil.Equal(at("2026-10-27T00:00:00Z")) {
		t.Errorf("piano repeats until %v, want the fourth Tuesday, October 27", piano.RepeatUntil)
	}
	if !reflect.DeepEqual(piano.ExcludedStarts, []time.Time{at("2026-10-13T22:30:00Z")}) {
		t.Errorf("piano skips %v, want the moved occurrence", piano.ExcludedStarts)
	}
	if want := "Bring the music book, and the metronome. This line is long enough to be folded."; piano.Notes != want {
		t.Errorf("piano notes = %q, want %q", piano.Notes, want)
	}

	moved := events["Piano (moved)"]
	if moved.Repeat != calendar.RepeatNone || !moved.Start.Equal(at("2026-10-14T23:00:00Z")) {
		t.Errorf("moved = %+v, want a one-off on Wednesday at 7 PM New York time", moved)
	}
	if lunch := events["Lunch"]; !lunch.Start.Equal(at("2026-10-08T16:00:00Z")) || lunch.TimeZone != "America/New_York" {
		t.Errorf("lunch = %+v, want the floating noon read in New York", lunch)
	}
	if workshop := events["Workshop"]; !workshop.End.Equal(at("2026-10-09T15:30:00Z")) {
		t.Errorf("workshop ends %v, want 90 minutes after it starts", workshop.End)
	}
	if birthday := events["Birthday"]; birthday.Repeat != calendar.RepeatYearly || birthday.RepeatInterval != 1 || !birthday.AllDay {
		t.Errorf("birthday = %+v, want an all-day yearly series", birthday)
	}
	if fortnightly := events["Fortnightly"]; fortnightly.Repeat != calendar.RepeatWeekly || fortnightly.RepeatInterval != 2 {
		t.Errorf("fortnightly = %+v, want a weekly series every 2 weeks", fortnightly)
	}
}

func TestImportICalRejectsOtherText(t *testing.T) {
	_, err := calendar.ImportICal(context.Background(), calendar.ImportICalParams{
		Database: dbtest.NewDB(t), Reader: strings.NewReader("BEGIN:VCARD\nFN:Ada\nEND:VCARD\n"),
	})
	if !errors.Is(err, calendar.ErrInvalidICal) {
		t.Errorf("err = %v, want ErrInvalidICal", err)
	}
}

// storedEvents is every row of the default calendar.
func storedEvents(t *testing.T, q db.Querier) []db.CalendarEvent {
	t.Helper()
	ctx := context.Background()
	cal, err := q.GetDefaultCalendar(ctx)
	if err != nil {
		t.Fatalf("GetDefaultCalendar: %v", err)
	}
	rows, err := q.ListCalendarEvents(ctx, db.ListCalendarEventsParams{CalendarID: cal.ID})
	if err != nil {
		t.Fatalf("ListCalendarEvents: %v", err)
	}
	events := make([]db.CalendarEvent, len(rows))
	for i, row := range rows {
		events[i] = row.CalendarEvent
	}
	return events
}

func exportICal(t *testing.T, q db.Querier) string {
	t.Helper()
	var out bytes.Buffer
	if _, err := calendar.ExportICal(context.Background(), calendar.ExportICalParams{Queries: q, Writer: &out}); err != nil {
		t.Fatalf("ExportICal: %v", err)
	}
	return out.String()
}

func TestImportTwiceUnchangedAddsNothing(t *testing.T) {
	database := dbtest.NewDB(t)
	importICal(t, database, googleExport)
	before := storedEvents(t, database.Queries)
	if got := importICal(t, database, googleExport); got != (importCounts{Unchanged: 6, Skipped: googleSkips}) {
		t.Errorf("second import = %+v, want the six events already there and the same two skipped", got)
	}
	if after := storedEvents(t, database.Queries); !reflect.DeepEqual(after, before) {
		t.Errorf("second import changed the calendar:\n%+v\nwant\n%+v", after, before)
	}
}

func TestImportUpdatesByUID(t *testing.T) {
	database := dbtest.NewDB(t)
	importICal(t, database, googleExport)
	// Quark's own settings on an imported event survive the file's update.
	piano := byTitle(t, database.Queries)["Piano"]
	reminder := 15
	if _, err := calendar.UpdateEvent(context.Background(), calendar.UpdateEventParams{
		Queries: database.Queries, ID: piano.ID,
		Input: calendar.EventInput{
			Title: "Piano lesson", Notes: piano.Notes, Location: piano.Location, Start: piano.Start, End: piano.End,
			TimeZone: piano.TimeZone, Repeat: piano.Repeat, RepeatUntil: piano.RepeatUntil,
			ExcludedStarts: piano.ExcludedStarts, ReminderMinutes: &reminder, ColorIndex: color(3),
		},
	}); err != nil {
		t.Fatalf("UpdateEvent: %v", err)
	}

	// The lesson runs half an hour longer and the moved occurrence moves
	// a day further.
	changed := strings.NewReplacer(
		"DTEND;TZID=America/New_York:20261006T193000", "DTEND;TZID=America/New_York:20261006T200000",
		"DTSTART;TZID=America/New_York:20261014T190000", "DTSTART;TZID=America/New_York:20261015T190000",
		"DTEND;TZID=America/New_York:20261014T200000", "DTEND;TZID=America/New_York:20261015T200000",
	).Replace(googleExport)
	if got := importICal(t, database, changed); got != (importCounts{Updated: 2, Unchanged: 4, Skipped: googleSkips}) {
		t.Fatalf("import of the changed file = %+v, want the series and its moved occurrence updated", got)
	}
	if n := len(storedEvents(t, database.Queries)); n != 6 {
		t.Errorf("%d events stored, want the same 6", n)
	}
	events := byTitle(t, database.Queries)
	got, ok := events["Piano"]
	if !ok || got.ID != piano.ID || !got.End.Equal(at("2026-10-07T00:00:00Z")) {
		t.Errorf("piano = %+v, want event %d renamed back and ending at 8 PM", got, piano.ID)
	}
	if got.ReminderMinutes == nil || *got.ReminderMinutes != 15 || got.ColorIndex == nil || *got.ColorIndex != 3 {
		t.Errorf("piano reminder %v color %v, want the 15 minutes and color 3 set in Quark", got.ReminderMinutes, got.ColorIndex)
	}
	if moved := events["Piano (moved)"]; !moved.Start.Equal(at("2026-10-15T23:00:00Z")) {
		t.Errorf("moved = %+v, want it on Thursday", moved)
	}
	if again := importICal(t, database, changed); again != (importCounts{Unchanged: 6, Skipped: googleSkips}) {
		t.Errorf("third import = %+v, want everything already there", again)
	}

	// The whole series moves half an hour later, its moved occurrence's
	// RECURRENCE-ID with it: the old occurrence goes, the new one comes.
	shifted := strings.NewReplacer(
		"DTSTART;TZID=America/New_York:20261006T183000", "DTSTART;TZID=America/New_York:20261006T190000",
		"RECURRENCE-ID;TZID=America/New_York:20261013T183000", "RECURRENCE-ID;TZID=America/New_York:20261013T190000",
	).Replace(changed)
	if got := importICal(t, database, shifted); got != (importCounts{Imported: 1, Updated: 1, Removed: 1, Unchanged: 4, Skipped: googleSkips}) {
		t.Fatalf("import of the shifted series = %+v, want the series updated and its occurrence replaced", got)
	}
	if n := len(storedEvents(t, database.Queries)); n != 6 {
		t.Errorf("%d events stored, want the same 6", n)
	}
	if got := byTitle(t, database.Queries)["Piano"]; !reflect.DeepEqual(got.ExcludedStarts, []time.Time{at("2026-10-13T23:00:00Z")}) {
		t.Errorf("piano skips %v, want the moved occurrence's new start", got.ExcludedStarts)
	}

	cancelled := strings.Replace(shifted, "STATUS:CONFIRMED", "STATUS:CANCELLED", 1)
	if got := importICal(t, database, cancelled); got != (importCounts{Removed: 1, Unchanged: 5, Skipped: googleSkips}) {
		t.Fatalf("import with the series cancelled = %+v, want it removed and its moved occurrence kept", got)
	}
	if _, ok := byTitle(t, database.Queries)["Piano"]; ok {
		t.Error("the cancelled series is still on the calendar")
	}
}

func TestImportAdoptsAnEventImportedBeforeUIDs(t *testing.T) {
	database := dbtest.NewDB(t)
	// How an import before #4878 left the event: no UID.
	old := create(t, database.Queries, calendar.EventInput{
		Title: "Dentist", Start: at("2026-10-12T15:00:00Z"), End: at("2026-10-12T16:00:00Z"),
	})
	file := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:a@example.com\r\n" +
		"DTSTART:20261012T150000Z\r\nDTEND:20261012T160000Z\r\nSUMMARY:Dentist\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
	if got := importICal(t, database, file); got != (importCounts{Unchanged: 1}) {
		t.Fatalf("first import after the change = %+v, want the event already there", got)
	}
	if text := exportICal(t, database.Queries); !strings.Contains(text, "\r\nUID:a@example.com\r\n") {
		t.Errorf("export does not carry the UID the event took:\n%s", text)
	}

	moved := strings.ReplaceAll(strings.ReplaceAll(file, "T150000Z", "T170000Z"), "T160000Z", "T180000Z")
	if got := importICal(t, database, moved); got != (importCounts{Updated: 1}) {
		t.Fatalf("import with the time changed = %+v, want one updated", got)
	}
	events := storedEvents(t, database.Queries)
	if len(events) != 1 || events[0].ID != old.ID || events[0].StartsAt != "2026-10-12T17:00:00Z" {
		t.Errorf("stored %+v, want event %d alone, moved to 17:00", events, old.ID)
	}
}

func TestImportExportKeepsUIDsAndOccurrences(t *testing.T) {
	database := dbtest.NewDB(t)
	importICal(t, database, googleExport)
	text := exportICal(t, database.Queries)
	for _, want := range []string{
		"\r\nUID:piano@google.com\r\nRECURRENCE-ID;TZID=America/New_York:20261013T183000\r\n",
		"\r\nUID:floating@google.com\r\n",
	} {
		if !strings.Contains(text, want) {
			t.Errorf("export lacks %q:\n%s", want, text)
		}
	}
	// The moved occurrence replaces its start rather than the series
	// skipping it.
	if strings.Contains(text, "EXDATE") {
		t.Errorf("export skips the moved occurrence's start:\n%s", text)
	}
	if got := importICal(t, database, text); got != (importCounts{Unchanged: 6}) {
		t.Errorf("import of the export = %+v, want every event already there", got)
	}
	if got := importICal(t, dbtest.NewDB(t), text); got != (importCounts{Imported: 6}) {
		t.Errorf("import of the export elsewhere = %+v, want 6 imported", got)
	}
}

func TestImportKeepsTheHighestSequence(t *testing.T) {
	database := dbtest.NewDB(t)
	event := func(sequence, title string) string {
		return "BEGIN:VEVENT\r\nUID:a@example.com\r\nSEQUENCE:" + sequence +
			"\r\nDTSTART:20261012T150000Z\r\nDTEND:20261012T160000Z\r\nSUMMARY:" + title + "\r\nEND:VEVENT\r\n"
	}
	file := "BEGIN:VCALENDAR\r\n" + event("2", "Newest") + event("1", "Older") + "END:VCALENDAR\r\n"
	if got := importICal(t, database, file); got != (importCounts{Imported: 1}) {
		t.Fatalf("import = %+v, want the event once", got)
	}
	if events := storedEvents(t, database.Queries); len(events) != 1 || events[0].Title != "Newest" {
		t.Errorf("stored %+v, want the SEQUENCE 2 copy", events)
	}
}

// exportedAlarms exports the default calendar and parses it back: each
// VEVENT's SUMMARY maps to its VALARMs, each a map of property to value.
func exportedAlarms(t *testing.T, q db.Querier) map[string][]map[string]string {
	t.Helper()
	unfolded := strings.ReplaceAll(exportICal(t, q), "\r\n ", "")
	events := map[string][]map[string]string{}
	var summary string
	var alarms []map[string]string
	var alarm map[string]string
	for _, line := range strings.Split(strings.TrimSuffix(unfolded, "\r\n"), "\r\n") {
		name, value, _ := strings.Cut(line, ":")
		switch {
		case line == "BEGIN:VEVENT":
			summary, alarms = "", []map[string]string{}
		case line == "END:VEVENT":
			events[summary] = alarms
		case line == "BEGIN:VALARM":
			alarm = map[string]string{}
		case line == "END:VALARM":
			alarms, alarm = append(alarms, alarm), nil
		case alarm != nil:
			alarm[name] = value
		case name == "SUMMARY":
			summary = value
		}
	}
	return events
}

func TestICalExportReminders(t *testing.T) {
	database := dbtest.NewDB(t)
	q := database.Queries
	for _, input := range []calendar.EventInput{
		{Title: "Dentist", Start: at("2026-10-06T15:00:00Z"), End: at("2026-10-06T16:00:00Z"), ReminderMinutes: minutes(30)},
		{Title: "Fair, day one", Start: at("2026-10-10T00:00:00Z"), End: at("2026-10-11T00:00:00Z"), AllDay: true, ReminderMinutes: minutes(-540)},
		{Title: "Trip", Start: at("2026-10-12T00:00:00Z"), End: at("2026-10-14T00:00:00Z"), AllDay: true, ReminderMinutes: minutes(15 * 60)},
		{
			Title: "Standup", Start: at("2026-10-06T09:00:00-07:00"), End: at("2026-10-06T09:15:00-07:00"),
			TimeZone: "America/Los_Angeles", Repeat: calendar.RepeatWeekly, ReminderMinutes: minutes(0),
		},
		{Title: "Lunch", Start: at("2026-10-07T12:00:00Z"), End: at("2026-10-07T13:00:00Z")},
	} {
		create(t, q, input)
	}

	got := exportedAlarms(t, q)
	want := map[string][]map[string]string{
		// A timed reminder is that many minutes before the start.
		"Dentist": {{"ACTION": "DISPLAY", "TRIGGER": "-PT30M", "DESCRIPTION": "Dentist"}},
		// An all-day event starts at midnight on its date: 9 AM that day is
		// 540 minutes after it, and 9 AM the day before 900 minutes before.
		`Fair\, day one`: {{"ACTION": "DISPLAY", "TRIGGER": "PT540M", "DESCRIPTION": `Fair\, day one`}},
		"Trip":           {{"ACTION": "DISPLAY", "TRIGGER": "-PT900M", "DESCRIPTION": "Trip"}},
		// A repeating event's one alarm applies to every occurrence.
		"Standup": {{"ACTION": "DISPLAY", "TRIGGER": "-PT0M", "DESCRIPTION": "Standup"}},
		"Lunch":   {},
	}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("exported alarms = %v\nwant %v", got, want)
	}

	// The alarms do not stop the feed from importing.
	if result := importICal(t, dbtest.NewDB(t), exportICal(t, q)); result != (importCounts{Imported: 5}) {
		t.Errorf("import = %+v, want 5 imported", result)
	}
}

// importReport has one event for each reason an import leaves one out, and
// alarms of each kind (#4880).
//
//go:embed testdata/import_report.ics
var importReport string

func TestImportSaysWhatItLeftOutAndKeepsReminders(t *testing.T) {
	database := dbtest.NewDB(t)
	before := len(storedEvents(t, database.Queries))
	result := importICalResult(t, database, importReport)
	if want := (calendar.ICalSkipped{Repeat: 1, Cancelled: 1, Unreadable: 4}); result.Imported != 6 || result.Skipped != want {
		t.Fatalf("import = %+v, want 6 imported and skipped %+v", result, want)
	}
	start := func(s string) *time.Time {
		t := at(s)
		return &t
	}
	wantLeftOut := []calendar.LeftOutEvent{
		{Reason: calendar.SkipRepeat, Title: "Autumn dinner", Start: start("2026-10-15T00:00:00Z"), AllDay: true},
		{Reason: calendar.SkipUnreadable, Title: "No start"},
		{Reason: calendar.SkipUnreadable, Title: "Ends first", Start: start("2026-10-18T16:00:00Z")},
		{Reason: calendar.SkipUnreadable, Title: "Bad until", Start: start("2026-10-19T15:00:00Z")},
		{Reason: calendar.SkipUnreadable, Title: "Endless", Start: start("2026-10-20T15:00:00Z")},
	}
	if !reflect.DeepEqual(result.LeftOut, wantLeftOut) {
		t.Errorf("left out %+v\nwant        %+v", result.LeftOut, wantLeftOut)
	}

	// Nothing about a skipped event is stored.
	if n := len(storedEvents(t, database.Queries)) - before; n != 6 {
		t.Errorf("%d events stored, want the 6 imported", n)
	}
	events := byTitle(t, database.Queries)
	for title, want := range map[string]*int{
		"Quarter hour":        minutes(15),
		"First display alarm": minutes(45),
		"Two weeks ahead":     nil,
		"After it starts":     nil,
		"Morning of":          minutes(-540),
		"Day before":          minutes(24 * 60),
	} {
		e, ok := events[title]
		if !ok {
			t.Errorf("%s was not imported", title)
			continue
		}
		if !reflect.DeepEqual(e.ReminderMinutes, want) {
			t.Errorf("%s reminder = %v, want %v", title, deref(e.ReminderMinutes), deref(want))
		}
	}

	// A second import finds the same events already here and leaves out the
	// same ones.
	if got := importICal(t, database, importReport); got != (importCounts{Unchanged: 6, Skipped: result.Skipped}) {
		t.Errorf("second import = %+v, want the six already here", got)
	}
}

func deref(m *int) any {
	if m == nil {
		return nil
	}
	return *m
}

func TestImportNamesAtMostTwentyOfAReason(t *testing.T) {
	var file strings.Builder
	file.WriteString("BEGIN:VCALENDAR\r\n")
	for i := range calendar.MaxLeftOut + 5 {
		fmt.Fprintf(&file, "BEGIN:VEVENT\r\nUID:h%d@example.com\r\nDTSTART:202610%02dT090000Z\r\nDTEND:202610%02dT100000Z\r\nRRULE:FREQ=HOURLY\r\nSUMMARY:Hourly %d\r\nEND:VEVENT\r\n", i, i+1, i+1, i)
	}
	file.WriteString("BEGIN:VEVENT\r\nUID:n@example.com\r\nSUMMARY:No start\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n")
	result := importICalResult(t, dbtest.NewDB(t), file.String())
	if result.Skipped.Repeat != calendar.MaxLeftOut+5 || result.Skipped.Unreadable != 1 {
		t.Fatalf("skipped %+v, want %d repeats and one unreadable", result.Skipped, calendar.MaxLeftOut+5)
	}
	if n := len(result.LeftOut); n != calendar.MaxLeftOut+1 {
		t.Fatalf("named %d, want %d repeats and the unreadable one", n, calendar.MaxLeftOut)
	}
	if last := result.LeftOut[calendar.MaxLeftOut-1]; last.Title != "Hourly 19" {
		t.Errorf("twentieth named is %q, want the file's twentieth", last.Title)
	}
	if last := result.LeftOut[calendar.MaxLeftOut]; last.Reason != calendar.SkipUnreadable {
		t.Errorf("last named %+v, want the unreadable event past the repeats' cap", last)
	}
}

func TestICalExtendedRepeatRoundTripAndImport(t *testing.T) {
	source := dbtest.NewDB(t)
	originals := []calendar.Event{
		create(t, source.Queries, calendar.EventInput{
			Title: "Anniversary", Start: at("2024-02-29T00:00:00Z"), End: at("2024-03-01T00:00:00Z"),
			AllDay: true, Repeat: calendar.RepeatYearly, RepeatInterval: 2,
		}),
		create(t, source.Queries, calendar.EventInput{
			Title: "Water plants", Start: at("2026-10-01T08:00:00Z"), End: at("2026-10-01T08:15:00Z"),
			Repeat: calendar.RepeatDaily, RepeatInterval: 3,
		}),
		create(t, source.Queries, calendar.EventInput{
			Title: "Gym", Start: at("2026-10-06T09:00:00Z"), End: at("2026-10-06T10:00:00Z"),
			TimeZone: "UTC", Repeat: calendar.RepeatWeekly, RepeatInterval: 2,
			RepeatWeekdays: []time.Weekday{time.Tuesday, time.Thursday},
		}),
		create(t, source.Queries, calendar.EventInput{
			Title: "Board", Start: at("2026-10-05T14:00:00Z"), End: at("2026-10-05T15:00:00Z"),
			TimeZone: "UTC", Repeat: calendar.RepeatMonthly, RepeatInterval: 2,
			RepeatMonthlyBy: calendar.MonthlyByWeekday,
		}),
		create(t, source.Queries, calendar.EventInput{
			Title: "Retro", Start: at("2026-11-27T16:00:00Z"), End: at("2026-11-27T17:00:00Z"),
			TimeZone: "UTC", Repeat: calendar.RepeatMonthly,
			RepeatMonthlyBy: calendar.MonthlyByLastWeekday,
		}),
	}

	text := exportICal(t, source.Queries)
	for _, want := range []string{
		"RRULE:FREQ=YEARLY;INTERVAL=2\r\n",
		"RRULE:FREQ=DAILY;INTERVAL=3\r\n",
		"RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,TH\r\n",
		"RRULE:FREQ=MONTHLY;INTERVAL=2;BYDAY=1MO\r\n",
		"RRULE:FREQ=MONTHLY;BYDAY=-1FR\r\n",
	} {
		if !strings.Contains(text, want) {
			t.Errorf("export lacks %q:\n%s", want, text)
		}
	}

	target := dbtest.NewDB(t)
	if got := importICal(t, target, text); got != (importCounts{Imported: len(originals)}) {
		t.Fatalf("import = %+v, want %d imported", got, len(originals))
	}
	if got := importICal(t, target, text); got != (importCounts{Unchanged: len(originals)}) {
		t.Errorf("second import = %+v, want all unchanged", got)
	}
	// Changing an interval in the file updates the stored event.
	updated := strings.Replace(text, "RRULE:FREQ=DAILY;INTERVAL=3", "RRULE:FREQ=DAILY;INTERVAL=4", 1)
	if got := importICal(t, target, updated); got != (importCounts{Updated: 1, Unchanged: len(originals) - 1}) {
		t.Errorf("import with interval change = %+v, want 1 updated", got)
	}

	// Verify BYSETPOS, COUNT on extended rules, and skipped inexpressible rules.
	extra := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\n" +
		// Monthly 4th Thursday via BYSETPOS on a 4-Thursday month stays weekday (not last_weekday).
		"BEGIN:VEVENT\r\nUID:pos-4th@ex\r\nDTSTART:20261126T090000Z\r\nDTEND:20261126T100000Z\r\nRRULE:FREQ=MONTHLY;BYDAY=TH;BYSETPOS=4\r\nSUMMARY:Fourth Thu\r\nEND:VEVENT\r\n" +
		// Monthly last Friday via BYSETPOS=-1.
		"BEGIN:VEVENT\r\nUID:pos-last@ex\r\nDTSTART:20261127T170000Z\r\nDTEND:20261127T180000Z\r\nRRULE:FREQ=MONTHLY;BYDAY=FR;BYSETPOS=-1\r\nSUMMARY:Last Fri\r\nEND:VEVENT\r\n" +
		// Weekly interval + BYDAY + COUNT=3 -> Tue Oct 6, Thu Oct 8, Tue Oct 20.
		"BEGIN:VEVENT\r\nUID:count-wk@ex\r\nDTSTART:20261006T090000Z\r\nDTEND:20261006T100000Z\r\nRRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,TH;COUNT=3\r\nSUMMARY:Counted Gym\r\nEND:VEVENT\r\n" +
		// Yearly with matching BYMONTH and BYMONTHDAY.
		"BEGIN:VEVENT\r\nUID:yearly-bm@ex\r\nDTSTART;VALUE=DATE:20261015\r\nDTEND;VALUE=DATE:20261016\r\nRRULE:FREQ=YEARLY;BYMONTH=10;BYMONTHDAY=15\r\nSUMMARY:Annual\r\nEND:VEVENT\r\n" +
		// Skipped: interval over 99.
		"BEGIN:VEVENT\r\nUID:skip-int@ex\r\nDTSTART:20261001T090000Z\r\nDTEND:20261001T100000Z\r\nRRULE:FREQ=DAILY;INTERVAL=100\r\nSUMMARY:Too wide\r\nEND:VEVENT\r\n" +
		// Skipped: multi-weekday BYSETPOS.
		"BEGIN:VEVENT\r\nUID:skip-pos@ex\r\nDTSTART:20261030T090000Z\r\nDTEND:20261030T100000Z\r\nRRULE:FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1\r\nSUMMARY:Last workday\r\nEND:VEVENT\r\n" +
		// Skipped: BYDAY=-1FR on a start date that is NOT the last Friday.
		"BEGIN:VEVENT\r\nUID:skip-mismatch@ex\r\nDTSTART:20261009T090000Z\r\nDTEND:20261009T100000Z\r\nRRULE:FREQ=MONTHLY;BYDAY=-1FR\r\nSUMMARY:Mismatched\r\nEND:VEVENT\r\n" +
		"END:VCALENDAR\r\n"
	db2 := dbtest.NewDB(t)
	if got := importICal(t, db2, extra); got != (importCounts{Imported: 4, Skipped: calendar.ICalSkipped{Repeat: 3}}) {
		t.Fatalf("extra import = %+v, want 4 imported and 3 repeat-skipped", got)
	}
	got := byTitle(t, db2.Queries)
	if e := got["Fourth Thu"]; e.Repeat != calendar.RepeatMonthly || e.RepeatMonthlyBy != calendar.MonthlyByWeekday {
		t.Errorf("Fourth Thu = %+v, want MonthlyByWeekday", e)
	}
	if e := got["Last Fri"]; e.Repeat != calendar.RepeatMonthly || e.RepeatMonthlyBy != calendar.MonthlyByLastWeekday {
		t.Errorf("Last Fri = %+v, want MonthlyByLastWeekday", e)
	}
	if e := got["Counted Gym"]; e.RepeatUntil == nil || !e.RepeatUntil.Equal(at("2026-10-20T00:00:00Z")) {
		t.Errorf("Counted Gym until = %v, want 2026-10-20", e.RepeatUntil)
	}
	if e := got["Annual"]; e.Repeat != calendar.RepeatYearly {
		t.Errorf("Annual = %+v, want RepeatYearly", e)
	}
}

// TestImportYearlyBirthdayStaysOrdinary checks that importing yearly all-day
// events titled like birthdays or anniversaries always stores them as ordinary
// events (kind = ""), never guessing birthdays from titles (#4820).
func TestImportYearlyBirthdayStaysOrdinary(t *testing.T) {
	database := dbtest.NewDB(t)
	ics := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\n" +
		"BEGIN:VEVENT\r\nUID:birthday@ex\r\nDTSTART;VALUE=DATE:20180510\r\nDTEND;VALUE=DATE:20180511\r\nRRULE:FREQ=YEARLY\r\nSUMMARY:Ada's birthday\r\nEND:VEVENT\r\n" +
		"BEGIN:VEVENT\r\nUID:anniversary@ex\r\nDTSTART;VALUE=DATE:19860615\r\nDTEND;VALUE=DATE:19860616\r\nRRULE:FREQ=YEARLY\r\nSUMMARY:Sam and Lee's anniversary\r\nEND:VEVENT\r\n" +
		"END:VCALENDAR\r\n"
	if got := importICal(t, database, ics); got != (importCounts{Imported: 2}) {
		t.Fatalf("import = %+v, want 2 imported", got)
	}
	listed, err := calendar.ListEvents(context.Background(), calendar.ListEventsParams{
		Queries: database.Queries, From: at("2026-01-01T00:00:00Z"), To: at("2027-01-01T00:00:00Z"),
	})
	if err != nil {
		t.Fatalf("ListEvents: %v", err)
	}
	got := map[string]calendar.Event{}
	for _, e := range listed.Events {
		got[e.Title] = e
	}
	for _, title := range []string{"Ada's birthday", "Sam and Lee's anniversary"} {
		e, ok := got[title]
		if !ok {
			t.Fatalf("missing imported event %q", title)
		}
		if e.Kind != calendar.KindEvent {
			t.Errorf("%q imported with kind = %q, want ordinary (%q)", title, e.Kind, calendar.KindEvent)
		}
		if !e.AllDay || e.Repeat != calendar.RepeatYearly {
			t.Errorf("%q = allDay:%v repeat:%q, want all-day yearly", title, e.AllDay, e.Repeat)
		}
	}

	// Exporting a Quark birthday with omitted year (1604-02-29) writes a valid
	// yearly VEVENT that imports back as an ordinary event.
	source := dbtest.NewDB(t)
	nineAM := -540
	create(t, source.Queries, calendar.EventInput{
		Title: "Ada's birthday", Start: at("1604-02-29T00:00:00Z"), End: at("1604-03-01T00:00:00Z"),
		AllDay: true, Repeat: calendar.RepeatYearly, ReminderMinutes: &nineAM, Kind: calendar.KindBirthday,
	})
	var buf bytes.Buffer
	if _, err := calendar.ExportICal(context.Background(), calendar.ExportICalParams{Queries: source.Queries, Writer: &buf}); err != nil {
		t.Fatalf("ExportICal: %v", err)
	}
	exported := buf.String()
	for _, want := range []string{"DTSTART;VALUE=DATE:16040229", "RRULE:FREQ=YEARLY", "TRIGGER:PT540M"} {
		if !strings.Contains(exported, want) {
			t.Errorf("exported iCal missing %q:\n%s", want, exported)
		}
	}
	target := dbtest.NewDB(t)
	if got := importICal(t, target, exported); got != (importCounts{Imported: 1}) {
		t.Fatalf("round-trip import = %+v, want 1 imported", got)
	}
	targetList, err := calendar.ListEvents(context.Background(), calendar.ListEventsParams{
		Queries: target.Queries, From: at("2026-02-01T00:00:00Z"), To: at("2026-03-05T00:00:00Z"),
	})
	if err != nil {
		t.Fatalf("ListEvents target: %v", err)
	}
	if len(targetList.Events) != 1 || targetList.Events[0].Kind != calendar.KindEvent {
		t.Errorf("round-trip imported = %+v, want 1 ordinary event", targetList.Events)
	}
}
