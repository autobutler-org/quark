package calendar_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"os"
	"slices"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/calendar"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
)

const newYork = "America/New_York"

// expand returns the starts and reminder times of e's occurrences starting in
// [from, to), as RFC 3339 in UTC; a missing reminder is "".
func expand(t *testing.T, e calendar.Event, from, to string) (starts, reminders []string) {
	t.Helper()
	result, err := calendar.ExpandEvent(calendar.ExpandEventParams{Event: e, From: at(from), To: at(to)})
	if err != nil {
		t.Fatalf("ExpandEvent: %v", err)
	}
	for _, o := range result {
		starts = append(starts, o.Start.UTC().Format(time.RFC3339))
		reminder := ""
		if o.ReminderAt != nil {
			reminder = o.ReminderAt.UTC().Format(time.RFC3339)
		}
		reminders = append(reminders, reminder)
		if want := o.Start.Add(e.End.Sub(e.Start)); !e.AllDay && !o.End.Equal(want) {
			t.Errorf("occurrence at %v ends %v, want %v", o.Start, o.End, want)
		}
	}
	return starts, reminders
}

func equal(t *testing.T, what string, got, want []string) {
	t.Helper()
	if len(got) != len(want) {
		t.Fatalf("%s = %v, want %v", what, got, want)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("%s = %v, want %v", what, got, want)
		}
	}
}

func TestExpandEventKeepsLocalTimeAcrossSpringForward(t *testing.T) {
	// 9 AM every Sunday in New York, whose clocks go forward on Mar 8 2026.
	e := calendar.Event{
		Start: at("2026-03-01T14:00:00Z"), End: at("2026-03-01T15:00:00Z"),
		TimeZone: newYork, Repeat: calendar.RepeatWeekly, ReminderMinutes: minutes(30),
	}
	starts, reminders := expand(t, e, "2026-03-01T00:00:00Z", "2026-03-16T00:00:00Z")
	equal(t, "starts", starts, []string{"2026-03-01T14:00:00Z", "2026-03-08T13:00:00Z", "2026-03-15T13:00:00Z"})
	equal(t, "reminders", reminders, []string{"2026-03-01T13:30:00Z", "2026-03-08T12:30:00Z", "2026-03-15T12:30:00Z"})
}

func TestExpandEventKeepsLocalTimeAcrossFallBack(t *testing.T) {
	// 9 AM every day in New York, whose clocks go back on Nov 1 2026. The
	// series began in the summer: the range is reached without walking it.
	e := calendar.Event{
		Start: at("2026-06-01T13:00:00Z"), End: at("2026-06-01T13:30:00Z"),
		TimeZone: newYork, Repeat: calendar.RepeatDaily,
	}
	starts, reminders := expand(t, e, "2026-10-31T00:00:00Z", "2026-11-02T23:00:00Z")
	equal(t, "starts", starts, []string{"2026-10-31T13:00:00Z", "2026-11-01T14:00:00Z", "2026-11-02T14:00:00Z"})
	equal(t, "reminders", reminders, []string{"", "", ""})
}

func TestExpandEventMonthlySkipsShortMonths(t *testing.T) {
	// The 31st at 9 AM in New York: no February, and March is on summer time.
	e := calendar.Event{
		Start: at("2026-01-31T14:00:00Z"), End: at("2026-01-31T15:00:00Z"),
		TimeZone: newYork, Repeat: calendar.RepeatMonthly,
	}
	starts, _ := expand(t, e, "2026-01-01T00:00:00Z", "2026-06-01T00:00:00Z")
	equal(t, "starts", starts, []string{"2026-01-31T14:00:00Z", "2026-03-31T13:00:00Z", "2026-05-31T13:00:00Z"})
}

func TestExpandEventAllDayReminderKeepsItsTimeOfDay(t *testing.T) {
	// An all-day event every day, reminded at 9 AM on the day, in New York:
	// midnight there, and 9 AM even on the 23-hour day.
	e := calendar.Event{
		Start: at("2026-03-07T00:00:00Z"), End: at("2026-03-08T00:00:00Z"), AllDay: true,
		TimeZone: newYork, Repeat: calendar.RepeatDaily, ReminderMinutes: minutes(-540),
	}
	starts, reminders := expand(t, e, "2026-03-07T00:00:00Z", "2026-03-10T00:00:00Z")
	equal(t, "starts", starts, []string{"2026-03-07T05:00:00Z", "2026-03-08T05:00:00Z", "2026-03-09T04:00:00Z"})
	equal(t, "reminders", reminders, []string{"2026-03-07T14:00:00Z", "2026-03-08T13:00:00Z", "2026-03-09T13:00:00Z"})

	// The day before at 9 AM is 900 minutes back from midnight.
	e.ReminderMinutes = minutes(900)
	_, reminders = expand(t, e, "2026-03-09T00:00:00Z", "2026-03-10T00:00:00Z")
	equal(t, "reminders", reminders, []string{"2026-03-08T13:00:00Z"})
}

func TestExpandEventRepeatUntilIsALocalDate(t *testing.T) {
	// 7 PM daily in Los Angeles from Sep 30, which is Oct 1 in UTC, through
	// Oct 2 there.
	e := calendar.Event{
		Start: at("2026-10-01T02:00:00Z"), End: at("2026-10-01T02:30:00Z"),
		TimeZone: "America/Los_Angeles", Repeat: calendar.RepeatDaily,
		RepeatUntil: dayPtr("2026-10-02T00:00:00Z"),
	}
	starts, _ := expand(t, e, "2026-09-01T00:00:00Z", "2026-11-01T00:00:00Z")
	equal(t, "starts", starts, []string{"2026-10-01T02:00:00Z", "2026-10-02T02:00:00Z", "2026-10-03T02:00:00Z"})
}

func TestExpandEventWithoutAZone(t *testing.T) {
	// No zone, or one the database no longer knows, is expanded in UTC.
	for _, zone := range []string{"", "Mars/Olympus_Mons"} {
		e := calendar.Event{
			Start: at("2026-03-07T14:00:00Z"), End: at("2026-03-07T15:00:00Z"),
			TimeZone: zone, Repeat: calendar.RepeatDaily,
		}
		starts, _ := expand(t, e, "2026-03-08T00:00:00Z", "2026-03-10T00:00:00Z")
		equal(t, "starts in "+zone, starts, []string{"2026-03-08T14:00:00Z", "2026-03-09T14:00:00Z"})
	}

	// A one-off event is its own only occurrence, inside the range or not.
	once := calendar.Event{Start: at("2026-03-07T14:00:00Z"), End: at("2026-03-07T15:00:00Z"), Repeat: calendar.RepeatNone}
	starts, _ := expand(t, once, "2026-03-07T00:00:00Z", "2026-03-08T00:00:00Z")
	equal(t, "one-off", starts, []string{"2026-03-07T14:00:00Z"})
	starts, _ = expand(t, once, "2026-03-08T00:00:00Z", "2026-03-09T00:00:00Z")
	equal(t, "one-off out of range", starts, nil)
}

func TestExpandEventRange(t *testing.T) {
	e := calendar.Event{Start: at("2026-03-07T14:00:00Z"), End: at("2026-03-07T15:00:00Z")}
	for name, to := range map[string]string{"empty": "2026-03-07T00:00:00Z", "too wide": "2028-03-07T00:00:00Z"} {
		_, err := calendar.ExpandEvent(calendar.ExpandEventParams{Event: e, From: at("2026-03-07T00:00:00Z"), To: at(to)})
		if !errors.Is(err, calendar.ErrInvalidEvent) {
			t.Errorf("%s range: err = %v, want ErrInvalidEvent", name, err)
		}
	}
}

func TestListReminders(t *testing.T) {
	q := dbtest.NewDB(t).Queries

	// 9 AM every Sunday in New York, reminded half an hour before.
	weekly := timed("Brunch", "2026-03-01T14:00:00Z", "2026-03-01T15:00:00Z")
	weekly.TimeZone, weekly.Repeat, weekly.ReminderMinutes = newYork, calendar.RepeatWeekly, minutes(30)
	brunch := create(t, q, weekly)

	// An all-day event on Mar 8, reminded at 9 AM the day before.
	allDay := calendar.EventInput{
		Title: "Birthday", Start: at("2026-03-08T00:00:00Z"), End: at("2026-03-09T00:00:00Z"),
		AllDay: true, TimeZone: newYork, ReminderMinutes: minutes(900),
	}
	birthday := create(t, q, allDay)

	// An event with a week's notice, the furthest a reminder reaches.
	early := timed("Trip", "2026-03-15T12:00:00Z", "2026-03-15T13:00:00Z")
	early.ReminderMinutes = minutes(calendar.MaxReminderMinutes)
	trip := create(t, q, early)

	// No reminder, so never listed.
	create(t, q, timed("Quiet", "2026-03-08T12:15:00Z", "2026-03-08T13:00:00Z"))

	list := func(from, to string) []calendar.Reminder {
		t.Helper()
		result, err := calendar.ListReminders(context.Background(), calendar.ListRemindersParams{
			Queries: q, From: at(from), To: at(to),
		})
		if err != nil {
			t.Fatalf("ListReminders: %v", err)
		}
		return result
	}

	// Mar 7 and 8 in UTC: the birthday's, then the trip's and the brunch's
	// second, which summer time moved an hour earlier.
	got := list("2026-03-07T00:00:00Z", "2026-03-09T00:00:00Z")
	want := []struct {
		id int64
		at string
	}{
		{birthday.ID, "2026-03-07T14:00:00Z"},
		{trip.ID, "2026-03-08T12:00:00Z"},
		{brunch.ID, "2026-03-08T12:30:00Z"},
	}
	if len(got) != len(want) {
		t.Fatalf("reminders = %+v, want %d", got, len(want))
	}
	for i, w := range want {
		if got[i].Event.ID != w.id || !got[i].Occurrence.ReminderAt.Equal(at(w.at)) {
			t.Errorf("reminder %d = event %d at %v, want event %d at %s",
				i, got[i].Event.ID, got[i].Occurrence.ReminderAt, w.id, w.at)
		}
	}

	// The range ends before its end: a reminder at 12:30 is not in [12:00, 12:30).
	if got := list("2026-03-08T12:00:00Z", "2026-03-08T12:30:00Z"); len(got) != 1 || got[0].Event.ID != trip.ID {
		t.Errorf("reminders = %+v, want only the trip's", got)
	}

	if _, err := calendar.ListReminders(context.Background(), calendar.ListRemindersParams{
		Queries: q, From: at("2026-03-08T00:00:00Z"), To: at("2026-03-08T00:00:00Z"),
	}); !errors.Is(err, calendar.ErrInvalidEvent) {
		t.Errorf("empty range: err = %v, want ErrInvalidEvent", err)
	}
}

func TestDueReminders(t *testing.T) {
	database := dbtest.NewDB(t)
	q := database.Queries
	ada := testkit.CreateUser(t, database, "ada").ID
	sam := testkit.CreateUser(t, database, "sam").ID
	now := at("2026-03-08T12:00:00Z")
	add := func(owner int64, input calendar.EventInput) calendar.Event {
		t.Helper()
		result, err := calendar.CreateEvent(context.Background(), calendar.CreateEventParams{Queries: q, Input: input, CreatedBy: owner})
		if err != nil {
			t.Fatalf("CreateEvent(%q): %v", input.Title, err)
		}
		return result.Event
	}
	remind := func(input calendar.EventInput, m int) calendar.EventInput {
		input.ReminderMinutes = minutes(m)
		return input
	}

	// Due since 11:55, until it starts at 12:10.
	dentist := add(ada, remind(timed("Dentist", "2026-03-08T12:10:00Z", "2026-03-08T13:00:00Z"), 15))
	// Started at 11:50: no longer due, though it has not ended.
	add(ada, remind(timed("Standup", "2026-03-08T11:50:00Z", "2026-03-08T12:30:00Z"), 30))
	// Falls due at 12:30.
	add(ada, remind(timed("Lunch", "2026-03-08T13:00:00Z", "2026-03-08T14:00:00Z"), 30))
	// All day on Mar 8 in New York, reminded at 9 AM the day before: due
	// until midnight ends the day there, though it began hours ago.
	recital := add(ada, calendar.EventInput{
		Title: "Recital", Start: at("2026-03-08T00:00:00Z"), End: at("2026-03-09T00:00:00Z"),
		AllDay: true, TimeZone: newYork, ReminderMinutes: minutes(900),
	})
	// No owner: everyone's.
	bins := add(0, remind(timed("Bins", "2026-03-08T12:30:00Z", "2026-03-08T12:45:00Z"), 60))
	// Sam's: not Ada's.
	gym := add(sam, remind(timed("Gym", "2026-03-08T12:20:00Z", "2026-03-08T13:00:00Z"), 30))
	// No reminder at all.
	add(ada, timed("Quiet", "2026-03-08T12:05:00Z", "2026-03-08T13:00:00Z"))

	due := func(user int64) calendar.DueRemindersResult {
		t.Helper()
		result, err := calendar.DueReminders(context.Background(), calendar.DueRemindersParams{Queries: q, UserID: user, Now: now})
		if err != nil {
			t.Fatalf("DueReminders: %v", err)
		}
		return result
	}
	ids := func(r calendar.DueRemindersResult) []int64 {
		var got []int64
		for _, reminder := range r.Reminders {
			got = append(got, reminder.Event.ID)
		}
		return got
	}
	check := func(who string, got calendar.DueRemindersResult, want []int64, changesAt string) {
		t.Helper()
		if g := ids(got); len(g) != len(want) || !slices.Equal(g, want) {
			t.Errorf("%s's due reminders = %v, want %v", who, g, want)
		}
		if !got.ChangesAt.Equal(at(changesAt)) {
			t.Errorf("%s's ChangesAt = %v, want %s", who, got.ChangesAt, changesAt)
		}
	}
	// By when they fell due; the list next changes when the dentist starts.
	check("Ada", due(ada), []int64{recital.ID, bins.ID, dentist.ID}, "2026-03-08T12:10:00Z")
	check("Sam", due(sam), []int64{bins.ID, gym.ID}, "2026-03-08T12:20:00Z")

	// The recital's occurrence runs to midnight in New York.
	for _, r := range due(ada).Reminders {
		if r.Event.ID == recital.ID && !r.Occurrence.End.Equal(at("2026-03-09T04:00:00Z")) {
			t.Errorf("recital ends %v, want midnight in New York", r.Occurrence.End)
		}
	}

	// A followed calendar's reminder is everyone's, until an account hides
	// that calendar, as the Calendar page then hides its events (#4885).
	followed, err := q.CreateFollowedCalendar(context.Background(), db.CreateFollowedCalendarParams{
		Name: "School", Url: "https://school.example/cal.ics",
	})
	if err != nil {
		t.Fatal(err)
	}
	assembly, err := q.CreateCalendarEvent(context.Background(), db.CreateCalendarEventParams{
		CalendarID: followed.ID, Title: "Assembly", Repeat: string(calendar.RepeatNone), RepeatInterval: 1,
		StartsAt: "2026-03-08T12:40:00Z", EndsAt: "2026-03-08T13:00:00Z",
		ReminderMinutes: sql.NullInt64{Int64: 60, Valid: true},
	})
	if err != nil {
		t.Fatal(err)
	}
	if got := ids(due(sam)); !slices.Contains(got, assembly.ID) {
		t.Errorf("Sam's due reminders = %v, want the followed calendar's", got)
	}
	hidden, err := calendar.DueReminders(context.Background(), calendar.DueRemindersParams{
		Queries: q, UserID: sam, HiddenCalendars: []int64{followed.ID}, Now: now,
	})
	if err != nil {
		t.Fatal(err)
	}
	if got := ids(hidden); slices.Contains(got, assembly.ID) {
		t.Errorf("with School hidden = %v, want no assembly", got)
	}

	if got := due(0); len(got.Reminders) != 2 {
		t.Errorf("no account: %+v, want only the unowned reminders", got.Reminders)
	}

	// With nothing due or coming within a day, look again in a day.
	quiet, err := calendar.DueReminders(context.Background(), calendar.DueRemindersParams{
		Queries: q, UserID: ada, Now: at("2026-06-01T12:00:00Z"),
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(quiet.Reminders) != 0 || !quiet.ChangesAt.Equal(at("2026-06-02T12:00:00Z")) {
		t.Errorf("in June = %+v, want none and a look a day later", quiet)
	}
}

// TestEventReminds checks who an event's reminder goes to (#4857): the people
// it is for, the whole household, the account that added one naming nobody,
// and every account for an event nobody added that names nobody. The account
// that added an event for someone else is reminded only with everyone.
func TestEventReminds(t *testing.T) {
	const parent, child, sibling = 1, 2, 3
	forChild := calendar.Event{OwnerID: parent, People: []calendar.Person{{ID: child, Username: "child"}}}
	for _, tc := range []struct {
		name     string
		event    calendar.Event
		account  int64
		everyone bool
		want     bool
	}{
		{"named", forChild, child, false, true},
		{"added it for someone else", forChild, parent, false, false},
		{"added it for someone else, reminded of everyone's", forChild, parent, true, true},
		{"not named", forChild, sibling, false, false},
		{"not named, reminded of everyone's", forChild, sibling, true, true},
		{"household's", calendar.Event{OwnerID: parent, Household: true}, sibling, false, true},
		{"names nobody, added it", calendar.Event{OwnerID: parent}, parent, false, true},
		{"names nobody, someone else added it", calendar.Event{OwnerID: parent}, child, false, false},
		{"names nobody, nobody added it", calendar.Event{}, child, false, true},
		{"nobody added it, names someone else", calendar.Event{People: []calendar.Person{{ID: child}}}, sibling, false, false},
		{"added it and named itself too", calendar.Event{OwnerID: parent, People: []calendar.Person{{ID: child}, {ID: parent}}}, parent, false, true},
	} {
		if got := tc.event.Reminds(tc.account, tc.everyone); got != tc.want {
			t.Errorf("%s: Reminds(%d, %v) = %v, want %v", tc.name, tc.account, tc.everyone, got, tc.want)
		}
	}
}

// TestDueRemindersGoToThePeopleAnEventIsFor checks the bell's reminders follow
// Event.Reminds (#4857): a parent who enters a child's appointment is not
// reminded of it and the child is, until the parent asks for everyone's.
func TestDueRemindersGoToThePeopleAnEventIsFor(t *testing.T) {
	database := dbtest.NewDB(t)
	q := database.Queries
	parent := testkit.CreateUser(t, database, "parent").ID
	child := testkit.CreateUser(t, database, "child").ID
	sibling := testkit.CreateUser(t, database, "sibling").ID
	now := at("2026-03-08T12:00:00Z")
	add := func(title string, people *calendar.People) int64 {
		t.Helper()
		input := timed(title, "2026-03-08T12:10:00Z", "2026-03-08T13:00:00Z")
		input.ReminderMinutes = minutes(15)
		input.People = people
		result, err := calendar.CreateEvent(context.Background(), calendar.CreateEventParams{Queries: q, Input: input, CreatedBy: parent})
		if err != nil {
			t.Fatalf("CreateEvent(%q): %v", title, err)
		}
		return result.Event.ID
	}
	dentist := add("Dentist", &calendar.People{Usernames: []string{"child"}})
	dinner := add("Dinner", &calendar.People{Household: true})
	errand := add("Errand", nil)

	due := func(user int64, everyone bool) []int64 {
		t.Helper()
		result, err := calendar.DueReminders(context.Background(), calendar.DueRemindersParams{
			Queries: q, UserID: user, Everyone: everyone, Now: now,
		})
		if err != nil {
			t.Fatalf("DueReminders: %v", err)
		}
		var ids []int64
		for _, r := range result.Reminders {
			ids = append(ids, r.Event.ID)
		}
		slices.Sort(ids)
		return ids
	}
	for _, tc := range []struct {
		who      string
		user     int64
		everyone bool
		want     []int64
	}{
		{"child", child, false, []int64{dentist, dinner}},
		{"parent", parent, false, []int64{dinner, errand}},
		{"parent reminded of everyone's", parent, true, []int64{dentist, dinner, errand}},
		{"sibling", sibling, false, []int64{dinner}},
	} {
		if got := due(tc.user, tc.everyone); !slices.Equal(got, tc.want) {
			t.Errorf("%s: due = %v, want %v", tc.who, got, tc.want)
		}
	}
}

func TestBirthdayFeb29AndNoYearReminders(t *testing.T) {
	database := dbtest.NewDB(t)
	q := database.Queries
	nineAM := -540

	// Feb 29 birthday with omitted year (1604) fires at 9 AM on Feb 28 in non-leap 2026
	// and on Feb 29 in leap 2028.
	noYear := create(t, q, calendar.EventInput{
		Title: "Robin's birthday", Start: at("1604-02-29T00:00:00Z"), End: at("1604-03-01T00:00:00Z"),
		AllDay: true, Repeat: calendar.RepeatYearly, ReminderMinutes: &nineAM, Kind: calendar.KindBirthday,
	})
	// Feb 29 birthday with known birth year 2020 turns 6 on Feb 28 2026.
	knownYear := create(t, q, calendar.EventInput{
		Title: "Ada's birthday", Start: at("2020-02-29T00:00:00Z"), End: at("2020-03-01T00:00:00Z"),
		AllDay: true, Repeat: calendar.RepeatYearly, ReminderMinutes: &nineAM, Kind: calendar.KindBirthday,
	})

	reminders2026, err := calendar.ListReminders(context.Background(), calendar.ListRemindersParams{
		Queries: q, From: at("2026-02-28T08:00:00Z"), To: at("2026-02-28T10:00:00Z"),
	})
	if err != nil {
		t.Fatalf("ListReminders 2026: %v", err)
	}
	if len(reminders2026) != 2 {
		t.Fatalf("2026 reminders = %d, want 2", len(reminders2026))
	}
	titles := map[int64]string{}
	for _, r := range reminders2026 {
		if !r.Occurrence.ReminderAt.Equal(at("2026-02-28T09:00:00Z")) {
			t.Errorf("event %d reminderAt = %v, want 2026-02-28T09:00:00Z", r.Event.ID, r.Occurrence.ReminderAt)
		}
		titles[r.Event.ID] = r.Event.OccurrenceTitle(r.Occurrence.Start)
	}
	if titles[noYear.ID] != "Robin's birthday" {
		t.Errorf("noYear title = %q, want Robin's birthday", titles[noYear.ID])
	}
	if titles[knownYear.ID] != "Ada turns 6" {
		t.Errorf("knownYear title = %q, want Ada turns 6", titles[knownYear.ID])
	}

	// Leap year 2028: fires on Feb 29, not Feb 28.
	reminders2028, err := calendar.ListReminders(context.Background(), calendar.ListRemindersParams{
		Queries: q, From: at("2028-02-28T00:00:00Z"), To: at("2028-03-01T00:00:00Z"),
	})
	if err != nil {
		t.Fatalf("ListReminders 2028: %v", err)
	}
	if len(reminders2028) != 2 {
		t.Fatalf("2028 reminders = %d, want 2", len(reminders2028))
	}
	for _, r := range reminders2028 {
		if !r.Occurrence.ReminderAt.Equal(at("2028-02-29T09:00:00Z")) {
			t.Errorf("2028 event %d reminderAt = %v, want 2028-02-29T09:00:00Z", r.Event.ID, r.Occurrence.ReminderAt)
		}
	}
}

type recurrenceFixture struct {
	Cases []recurrenceCase `json:"cases"`
}

type recurrenceCase struct {
	Name           string          `json:"name"`
	Suites         []string        `json:"suites"`
	Event          recurrenceEvent `json:"event"`
	Range          recurrenceRange `json:"range"`
	ExpectedStarts []string        `json:"expectedStarts"`
}

type recurrenceEvent struct {
	Start           string   `json:"start"`
	End             string   `json:"end"`
	AllDay          bool     `json:"allDay"`
	Repeat          string   `json:"repeat"`
	RepeatInterval  int      `json:"repeatInterval"`
	RepeatWeekdays  []string `json:"repeatWeekdays"`
	RepeatMonthlyBy string   `json:"repeatMonthlyBy"`
	RepeatUntil     *string  `json:"repeatUntil"`
	ExcludedStarts  []string `json:"excludedStarts"`
	TimeZone        string   `json:"timeZone"`
}

type recurrenceRange struct {
	From string `json:"from"`
	To   string `json:"to"`
}

func TestExpandEventSharedRecurrenceCases(t *testing.T) {
	raw, err := os.ReadFile("testdata/recurrence_cases.json")
	if err != nil {
		t.Fatalf("read recurrence fixture: %v", err)
	}
	var fixture recurrenceFixture
	if err := json.Unmarshal(raw, &fixture); err != nil {
		t.Fatalf("parse recurrence fixture: %v", err)
	}
	seen := map[string]bool{}
	ran := 0
	for _, tc := range fixture.Cases {
		if tc.Name == "" || seen[tc.Name] {
			t.Fatalf("duplicate or empty case name %q", tc.Name)
		}
		seen[tc.Name] = true
		for _, suite := range tc.Suites {
			if suite != "go" && suite != "dart" && suite != "frame" {
				t.Fatalf("case %q names unknown suite %q", tc.Name, suite)
			}
		}
		if !slices.Contains(tc.Suites, "go") {
			continue
		}
		ran++
		t.Run(tc.Name, func(t *testing.T) {
			e := calendar.Event{
				Title:           tc.Name,
				Start:           at(tc.Event.Start),
				End:             at(tc.Event.End),
				AllDay:          tc.Event.AllDay,
				Repeat:          calendar.Repeat(tc.Event.Repeat),
				RepeatInterval:  tc.Event.RepeatInterval,
				RepeatMonthlyBy: calendar.MonthlyBy(tc.Event.RepeatMonthlyBy),
				TimeZone:        tc.Event.TimeZone,
			}
			for _, name := range tc.Event.RepeatWeekdays {
				wd, ok := calendar.ParseWeekday(name)
				if !ok {
					t.Fatalf("unknown weekday %q in fixture", name)
				}
				e.RepeatWeekdays = append(e.RepeatWeekdays, wd)
			}
			if tc.Event.RepeatUntil != nil {
				e.RepeatUntil = dayPtr(*tc.Event.RepeatUntil)
			}
			for _, s := range tc.Event.ExcludedStarts {
				e.ExcludedStarts = append(e.ExcludedStarts, at(s))
			}
			starts, _ := expand(t, e, tc.Range.From, tc.Range.To)
			equal(t, "starts", starts, tc.ExpectedStarts)
		})
	}
	if ran == 0 {
		t.Fatal("no shared recurrence cases ran for go")
	}
}
