package calendar_test

import (
	"context"
	"database/sql"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/calendar"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
)

func at(s string) time.Time {
	t, err := time.Parse(time.RFC3339, s)
	if err != nil {
		panic(err)
	}
	return t
}

func minutes(m int) *int { return &m }

// color is an event color for an EventInput.
func color(c int) *int { return &c }

func timed(title, start, end string) calendar.EventInput {
	return calendar.EventInput{Title: title, Start: at(start), End: at(end)}
}

func create(t *testing.T, q db.Querier, input calendar.EventInput) calendar.Event {
	t.Helper()
	result, err := calendar.CreateEvent(context.Background(), calendar.CreateEventParams{Queries: q, Input: input})
	if err != nil {
		t.Fatalf("CreateEvent(%q): %v", input.Title, err)
	}
	return result.Event
}

func TestCreateAndGetEvent(t *testing.T) {
	q := dbtest.NewDB(t).Queries
	ctx := context.Background()
	input := calendar.EventInput{
		Title:           "  Vet  ",
		Notes:           "Bring the card.",
		Location:        "Riverside",
		Start:           at("2026-09-29T16:00:00-07:00"),
		End:             at("2026-09-29T16:45:00-07:00"),
		TimeZone:        "America/Los_Angeles",
		Repeat:          calendar.RepeatWeekly,
		ReminderMinutes: minutes(30),
		ColorIndex:      color(2),
	}
	created := create(t, q, input)

	got, err := calendar.GetEvent(ctx, calendar.GetEventParams{Queries: q, ID: created.ID})
	if err != nil {
		t.Fatalf("GetEvent: %v", err)
	}
	e := got.Event
	if e.Title != "Vet" {
		t.Errorf("title = %q, want it trimmed", e.Title)
	}
	if !e.Start.Equal(input.Start) || e.Start.Location() != time.UTC {
		t.Errorf("start = %v, want %v in UTC", e.Start, input.Start)
	}
	if !e.End.Equal(input.End) {
		t.Errorf("end = %v, want %v", e.End, input.End)
	}
	if e.Repeat != calendar.RepeatWeekly || e.ReminderMinutes == nil || *e.ReminderMinutes != 30 ||
		e.ColorIndex == nil || *e.ColorIndex != 2 || e.TimeZone != "America/Los_Angeles" || e.Notes != input.Notes || e.Location != input.Location {
		t.Errorf("stored event = %+v, want the input's fields", e)
	}
	if e.CalendarID == 0 {
		t.Error("event has no calendar, want the default one")
	}
}

func TestCreateEventDefaults(t *testing.T) {
	q := dbtest.NewDB(t).Queries
	e := create(t, q, timed("Call", "2026-09-29T12:00:00Z", "2026-09-29T12:30:00Z"))
	if e.Repeat != calendar.RepeatNone {
		t.Errorf("repeat = %q, want none", e.Repeat)
	}
	if e.ReminderMinutes != nil {
		t.Errorf("reminder = %d, want none", *e.ReminderMinutes)
	}
}

func TestCreateEventRules(t *testing.T) {
	q := dbtest.NewDB(t).Queries
	ok := timed("Call", "2026-09-29T12:00:00Z", "2026-09-29T13:00:00Z")
	allDay := calendar.EventInput{Title: "Trip", Start: at("2026-09-26T00:00:00Z"), End: at("2026-09-28T00:00:00Z"), AllDay: true}

	with := func(base calendar.EventInput, change func(*calendar.EventInput)) calendar.EventInput {
		change(&base)
		return base
	}
	tests := []struct {
		name  string
		input calendar.EventInput
		valid bool
	}{
		{"timed", ok, true},
		{"all day across two dates", allDay, true},
		{"blank title", with(ok, func(e *calendar.EventInput) { e.Title = "   " }), false},
		{"long title", with(ok, func(e *calendar.EventInput) { e.Title = strings.Repeat("a", calendar.MaxTitleLength+1) }), false},
		{"long location", with(ok, func(e *calendar.EventInput) { e.Location = strings.Repeat("a", calendar.MaxLocationLength+1) }), false},
		{"long notes", with(ok, func(e *calendar.EventInput) { e.Notes = strings.Repeat("a", calendar.MaxNotesLength+1) }), false},
		{"long time zone", with(ok, func(e *calendar.EventInput) { e.TimeZone = strings.Repeat("a", calendar.MaxTimeZoneLength+1) }), false},
		{"IANA time zone", with(ok, func(e *calendar.EventInput) { e.TimeZone = "Europe/Berlin" }), true},
		{"UTC time zone", with(ok, func(e *calendar.EventInput) { e.TimeZone = "UTC" }), true},
		{"unknown time zone", with(ok, func(e *calendar.EventInput) { e.TimeZone = "Not/AZone" }), false},
		{"server-local time zone", with(ok, func(e *calendar.EventInput) { e.TimeZone = "Local" }), false},
		{"offset for a time zone", with(ok, func(e *calendar.EventInput) { e.TimeZone = "+02:00" }), false},
		{"no start", with(ok, func(e *calendar.EventInput) { e.Start = time.Time{} }), false},
		{"ends when it starts", with(ok, func(e *calendar.EventInput) { e.End = e.Start }), false},
		{"ends before it starts", with(ok, func(e *calendar.EventInput) { e.End = e.Start.Add(-time.Minute) }), false},
		{"unknown repeat", with(ok, func(e *calendar.EventInput) { e.Repeat = "hourly" }), false},
		{"yearly", with(ok, func(e *calendar.EventInput) { e.Repeat = calendar.RepeatYearly }), true},
		{"yearly lasting 60 days", with(allDay, func(e *calendar.EventInput) {
			e.Repeat = calendar.RepeatYearly
			e.End = e.Start.AddDate(0, 0, 60)
		}), true},
		{"every 2 years lasting over 365 days", with(allDay, func(e *calendar.EventInput) {
			e.Repeat = calendar.RepeatYearly
			e.RepeatInterval = 2
			e.End = e.Start.AddDate(0, 0, 366)
		}), false},
		{"interval at cap", with(ok, func(e *calendar.EventInput) {
			e.Repeat = calendar.RepeatDaily
			e.RepeatInterval = calendar.MaxRepeatInterval
		}), true},
		{"interval past cap", with(ok, func(e *calendar.EventInput) {
			e.Repeat = calendar.RepeatDaily
			e.RepeatInterval = calendar.MaxRepeatInterval + 1
		}), false},
		{"negative interval", with(ok, func(e *calendar.EventInput) {
			e.Repeat = calendar.RepeatDaily
			e.RepeatInterval = -1
		}), false},
		{"weekly chosen weekdays", with(ok, func(e *calendar.EventInput) {
			e.Repeat = calendar.RepeatWeekly
			e.RepeatWeekdays = []time.Weekday{time.Thursday, time.Tuesday}
		}), true},
		{"weekly chosen weekdays longer than shortest gap", with(allDay, func(e *calendar.EventInput) {
			e.Repeat = calendar.RepeatWeekly
			e.RepeatWeekdays = []time.Weekday{time.Monday, time.Tuesday}
			e.End = e.Start.AddDate(0, 0, 2)
		}), false},
		{"weekly chosen weekdays on daily", with(ok, func(e *calendar.EventInput) {
			e.Repeat = calendar.RepeatDaily
			e.RepeatWeekdays = []time.Weekday{time.Monday}
		}), false},
		{"monthly by weekday", with(ok, func(e *calendar.EventInput) {
			e.Repeat = calendar.RepeatMonthly
			e.RepeatMonthlyBy = calendar.MonthlyByWeekday
		}), true},
		{"monthly by last weekday", with(ok, func(e *calendar.EventInput) {
			e.Repeat = calendar.RepeatMonthly
			e.RepeatMonthlyBy = calendar.MonthlyByLastWeekday
		}), true},
		{"monthly by position on weekly", with(ok, func(e *calendar.EventInput) {
			e.Repeat = calendar.RepeatWeekly
			e.RepeatMonthlyBy = calendar.MonthlyByWeekday
		}), false},
		{"unknown monthly by", with(ok, func(e *calendar.EventInput) {
			e.Repeat = calendar.RepeatMonthly
			e.RepeatMonthlyBy = "first"
		}), false},
		{"color out of range", with(ok, func(e *calendar.EventInput) { e.ColorIndex = color(calendar.ColorCount) }), false},
		{"negative color", with(ok, func(e *calendar.EventInput) { e.ColorIndex = color(-1) }), false},
		{"all day off midnight", with(allDay, func(e *calendar.EventInput) { e.Start = e.Start.Add(time.Hour) }), false},
		{"daily longer than a day", with(ok, func(e *calendar.EventInput) {
			e.Repeat = calendar.RepeatDaily
			e.End = e.Start.Add(25 * time.Hour)
		}), false},
		{"weekly all day weekend", with(allDay, func(e *calendar.EventInput) { e.Repeat = calendar.RepeatWeekly }), true},
		{"reminder a week before", with(ok, func(e *calendar.EventInput) { e.ReminderMinutes = minutes(calendar.MaxReminderMinutes) }), true},
		{"reminder past a week", with(ok, func(e *calendar.EventInput) { e.ReminderMinutes = minutes(calendar.MaxReminderMinutes + 1) }), false},
		{"timed reminder after the start", with(ok, func(e *calendar.EventInput) { e.ReminderMinutes = minutes(-1) }), false},
		{"all day 9 AM on the day", with(allDay, func(e *calendar.EventInput) { e.ReminderMinutes = minutes(-540) }), true},
		{"all day 9 AM the day before", with(allDay, func(e *calendar.EventInput) { e.ReminderMinutes = minutes(900) }), true},
		{"all day reminder past its day", with(allDay, func(e *calendar.EventInput) { e.ReminderMinutes = minutes(-24 * 60) }), false},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			_, err := calendar.CreateEvent(context.Background(), calendar.CreateEventParams{Queries: q, Input: tt.input})
			if tt.valid && err != nil {
				t.Fatalf("CreateEvent = %v, want it stored", err)
			}
			if !tt.valid && !errors.Is(err, calendar.ErrInvalidEvent) {
				t.Fatalf("CreateEvent = %v, want ErrInvalidEvent", err)
			}
		})
	}
}

func TestListEvents(t *testing.T) {
	q := dbtest.NewDB(t).Queries
	before := create(t, q, timed("Before", "2026-09-01T10:00:00Z", "2026-09-01T11:00:00Z"))
	overlapsStart := create(t, q, timed("Overlaps start", "2026-09-27T23:00:00Z", "2026-09-28T01:00:00Z"))
	inside := create(t, q, timed("Inside", "2026-09-29T09:00:00Z", "2026-09-29T10:00:00Z"))
	weekly := create(t, q, calendar.EventInput{Title: "Trash night", Start: at("2026-08-03T19:00:00Z"), End: at("2026-08-03T19:15:00Z"), Repeat: calendar.RepeatWeekly})
	allDayEdge := create(t, q, calendar.EventInput{Title: "Rent", Start: at("2026-10-05T00:00:00Z"), End: at("2026-10-06T00:00:00Z"), AllDay: true})
	after := create(t, q, timed("After", "2026-10-20T10:00:00Z", "2026-10-20T11:00:00Z"))
	laterSeries := create(t, q, calendar.EventInput{Title: "Later series", Start: at("2026-11-02T10:00:00Z"), End: at("2026-11-02T11:00:00Z"), Repeat: calendar.RepeatDaily})

	// The week of Sep 28, as seen from UTC-7: the Oct 5 all-day event starts at
	// its midnight UTC, inside the padded range, and the app decides.
	result, err := calendar.ListEvents(context.Background(), calendar.ListEventsParams{
		Queries: q, From: at("2026-09-28T07:00:00Z"), To: at("2026-10-05T07:00:00Z"),
	})
	if err != nil {
		t.Fatalf("ListEvents: %v", err)
	}
	got := map[int64]bool{}
	for _, e := range result.Events {
		got[e.ID] = true
	}
	for _, want := range []calendar.Event{overlapsStart, inside, weekly, allDayEdge} {
		if !got[want.ID] {
			t.Errorf("%q missing from the week", want.Title)
		}
	}
	for _, unwanted := range []calendar.Event{before, after, laterSeries} {
		if got[unwanted.ID] {
			t.Errorf("%q listed, want it left out", unwanted.Title)
		}
	}
	for i := 1; i < len(result.Events); i++ {
		if result.Events[i].Start.Before(result.Events[i-1].Start) {
			t.Fatalf("events not in start order: %v", result.Events)
		}
	}
}

// TestListEventsSkipsSeriesOutsideRange checks a repeating series is listed
// only when one of its occurrences can fall in the range, however long ago it
// began (#2535).
func TestListEventsSkipsSeriesOutsideRange(t *testing.T) {
	q := dbtest.NewDB(t).Queries
	series := func(title, start, end string, repeat calendar.Repeat) calendar.Event {
		return create(t, q, calendar.EventInput{Title: title, Start: at(start), End: at(end), Repeat: repeat})
	}
	daily := series("Daily walk", "2020-01-01T07:00:00Z", "2020-01-01T07:30:00Z", calendar.RepeatDaily)
	wednesdays := series("Wednesday choir", "2025-01-01T18:00:00Z", "2025-01-01T19:00:00Z", calendar.RepeatWeekly)
	mondays := series("Monday trash", "2026-08-03T19:00:00Z", "2026-08-03T19:15:00Z", calendar.RepeatWeekly)
	twentieth := series("Rent on the 20th", "2024-01-20T10:00:00Z", "2024-01-20T11:00:00Z", calendar.RepeatMonthly)
	// The 1st at 5 AM in UTC+10 is the 31st in UTC: September has no 31st,
	// but its viewer's October 1st still has the occurrence.
	firstLocal := series("Bills on the 1st", "2026-01-31T19:00:00Z", "2026-01-31T20:00:00Z", calendar.RepeatMonthly)
	sunday := series("Sunday brunch", "2026-01-04T11:00:00Z", "2026-01-04T12:00:00Z", calendar.RepeatWeekly)

	list := func(from, to string) map[int64]bool {
		t.Helper()
		result, err := calendar.ListEvents(context.Background(), calendar.ListEventsParams{Queries: q, From: at(from), To: at(to)})
		if err != nil {
			t.Fatalf("ListEvents: %v", err)
		}
		got := map[int64]bool{}
		for _, e := range result.Events {
			got[e.ID] = true
		}
		return got
	}
	check := func(view string, got map[int64]bool, want, unwanted []calendar.Event) {
		t.Helper()
		for _, e := range want {
			if !got[e.ID] {
				t.Errorf("%s: %q missing", view, e.Title)
			}
		}
		for _, e := range unwanted {
			if got[e.ID] {
				t.Errorf("%s: %q listed, but no occurrence falls in it", view, e.Title)
			}
		}
	}

	// Wednesday Oct 7 2026, as seen from UTC-7.
	check("a Wednesday", list("2026-10-07T07:00:00Z", "2026-10-08T07:00:00Z"),
		[]calendar.Event{daily, wednesdays}, []calendar.Event{mondays, twentieth, firstLocal, sunday})
	// Thursday Oct 1 2026, as seen from UTC+10.
	check("the 1st", list("2026-09-30T14:00:00Z", "2026-10-01T14:00:00Z"),
		[]calendar.Event{daily, firstLocal}, []calendar.Event{mondays, twentieth, sunday})
	// A week far in the future still holds every weekly series.
	check("a week in 2099", list("2099-01-05T00:00:00Z", "2099-01-12T00:00:00Z"),
		[]calendar.Event{daily, wednesdays, mondays, sunday}, []calendar.Event{twentieth, firstLocal})
}

func TestListEventsExtendedRepeatRules(t *testing.T) {
	q := dbtest.NewDB(t).Queries

	yearlyOct := create(t, q, calendar.EventInput{
		Title: "Anniversary", Start: at("2020-10-15T12:00:00Z"), End: at("2020-10-15T13:00:00Z"),
		Repeat: calendar.RepeatYearly,
	})
	leapDay := create(t, q, calendar.EventInput{
		Title: "Leap birthday", Start: at("2024-02-29T00:00:00Z"), End: at("2024-03-01T00:00:00Z"),
		AllDay: true, Repeat: calendar.RepeatYearly,
	})
	biweekly := create(t, q, calendar.EventInput{
		Title: "Biweekly sync", Start: at("2026-09-07T10:00:00Z"), End: at("2026-09-07T11:00:00Z"),
		Repeat: calendar.RepeatWeekly, RepeatInterval: 2,
	})
	tueThu := create(t, q, calendar.EventInput{
		Title: "Gym", Start: at("2026-09-01T07:00:00Z"), End: at("2026-09-01T08:00:00Z"),
		Repeat: calendar.RepeatWeekly, RepeatWeekdays: []time.Weekday{time.Tuesday, time.Thursday},
	})
	firstMon := create(t, q, calendar.EventInput{
		Title: "Board", Start: at("2026-01-05T09:00:00Z"), End: at("2026-01-05T10:00:00Z"),
		Repeat: calendar.RepeatMonthly, RepeatMonthlyBy: calendar.MonthlyByWeekday,
	})
	lastFri := create(t, q, calendar.EventInput{
		Title: "Retro", Start: at("2026-01-30T16:00:00Z"), End: at("2026-01-30T17:00:00Z"),
		Repeat: calendar.RepeatMonthly, RepeatMonthlyBy: calendar.MonthlyByLastWeekday,
	})

	list := func(from, to string) map[int64]bool {
		t.Helper()
		result, err := calendar.ListEvents(context.Background(), calendar.ListEventsParams{Queries: q, From: at(from), To: at(to)})
		if err != nil {
			t.Fatalf("ListEvents: %v", err)
		}
		got := map[int64]bool{}
		for _, e := range result.Events {
			got[e.ID] = true
		}
		return got
	}

	// Non-leap Feb 28 2026 lists the Feb 29 yearly birthday, and skips October's anniversary.
	feb28 := list("2026-02-28T00:00:00Z", "2026-03-01T00:00:00Z")
	if !feb28[leapDay.ID] || feb28[yearlyOct.ID] {
		t.Errorf("Feb 28 2026: leap=%v oct=%v, want leap only", feb28[leapDay.ID], feb28[yearlyOct.ID])
	}

	// Off-week Monday Sep 14 2026 skips biweekly (runs Sep 7 & Sep 21), Tue/Thu, first Monday (Sep 7) and last Friday (Sep 25).
	offWeek := list("2026-09-14T00:00:00Z", "2026-09-14T12:00:00Z")
	if offWeek[biweekly.ID] || offWeek[firstMon.ID] || offWeek[lastFri.ID] {
		t.Errorf("Sep 14 morning: biweekly=%v firstMon=%v lastFri=%v, want all absent", offWeek[biweekly.ID], offWeek[firstMon.ID], offWeek[lastFri.ID])
	}

	// On-week Monday Sep 21 2026 lists biweekly.
	if onWeek := list("2026-09-21T00:00:00Z", "2026-09-22T00:00:00Z"); !onWeek[biweekly.ID] {
		t.Errorf("Sep 21: biweekly missing")
	}

	// First Monday Oct 5 2026 lists firstMon, skips lastFri.
	oct5 := list("2026-10-05T00:00:00Z", "2026-10-06T00:00:00Z")
	if !oct5[firstMon.ID] || oct5[lastFri.ID] {
		t.Errorf("Oct 5: firstMon=%v lastFri=%v, want firstMon only", oct5[firstMon.ID], oct5[lastFri.ID])
	}

	// Thursday Oct 15 2026 lists anniversary and Tue/Thu gym.
	oct15 := list("2026-10-15T00:00:00Z", "2026-10-16T00:00:00Z")
	if !oct15[yearlyOct.ID] || !oct15[tueThu.ID] {
		t.Errorf("Oct 15: yearly=%v tueThu=%v, want both", oct15[yearlyOct.ID], oct15[tueThu.ID])
	}

	// Last Friday Oct 30 2026 lists lastFri.
	if oct30 := list("2026-10-30T00:00:00Z", "2026-10-31T00:00:00Z"); !oct30[lastFri.ID] {
		t.Errorf("Oct 30: lastFri missing")
	}
}

func TestListEventsRange(t *testing.T) {
	q := dbtest.NewDB(t).Queries
	from := at("2026-09-01T00:00:00Z")
	for name, to := range map[string]time.Time{
		"empty":    from,
		"reversed": from.Add(-time.Hour),
		"too long": from.Add(calendar.MaxListRange + time.Hour),
	} {
		_, err := calendar.ListEvents(context.Background(), calendar.ListEventsParams{Queries: q, From: from, To: to})
		if !errors.Is(err, calendar.ErrInvalidEvent) {
			t.Errorf("%s range: ListEvents = %v, want ErrInvalidEvent", name, err)
		}
	}
}

func TestUpdateEvent(t *testing.T) {
	q := dbtest.NewDB(t).Queries
	ctx := context.Background()
	e := create(t, q, timed("Call", "2026-09-29T12:00:00Z", "2026-09-29T12:30:00Z"))

	change := timed("Longer call", "2026-09-29T12:00:00Z", "2026-09-29T13:00:00Z")
	change.Repeat = calendar.RepeatMonthly
	updated, err := calendar.UpdateEvent(ctx, calendar.UpdateEventParams{Queries: q, ID: e.ID, Input: change})
	if err != nil {
		t.Fatalf("UpdateEvent: %v", err)
	}
	if updated.Event.Title != "Longer call" || !updated.Event.End.Equal(change.End) || updated.Event.Repeat != calendar.RepeatMonthly {
		t.Errorf("updated = %+v, want the new fields", updated.Event)
	}

	change.Title = ""
	if _, err := calendar.UpdateEvent(ctx, calendar.UpdateEventParams{Queries: q, ID: e.ID, Input: change}); !errors.Is(err, calendar.ErrInvalidEvent) {
		t.Errorf("UpdateEvent without a title = %v, want ErrInvalidEvent", err)
	}

	change.Title = "Gone"
	if _, err := calendar.UpdateEvent(ctx, calendar.UpdateEventParams{Queries: q, ID: e.ID + 100, Input: change}); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("UpdateEvent of a missing event = %v, want sql.ErrNoRows", err)
	}
}

func TestDeleteEvent(t *testing.T) {
	q := dbtest.NewDB(t).Queries
	ctx := context.Background()
	e := create(t, q, timed("Call", "2026-09-29T12:00:00Z", "2026-09-29T12:30:00Z"))

	if err := calendar.DeleteEvent(ctx, calendar.DeleteEventParams{Queries: q, ID: e.ID}); err != nil {
		t.Fatalf("DeleteEvent: %v", err)
	}
	if _, err := calendar.GetEvent(ctx, calendar.GetEventParams{Queries: q, ID: e.ID}); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("GetEvent after delete = %v, want sql.ErrNoRows", err)
	}
	if err := calendar.DeleteEvent(ctx, calendar.DeleteEventParams{Queries: q, ID: e.ID}); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("second DeleteEvent = %v, want sql.ErrNoRows", err)
	}
}

func TestEventOwner(t *testing.T) {
	q := dbtest.NewDB(t).Queries
	ctx := context.Background()
	user, err := q.CreateUser(ctx, db.CreateUserParams{Username: "maya", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatalf("CreateUser: %v", err)
	}

	created, err := calendar.CreateEvent(ctx, calendar.CreateEventParams{
		Queries:   q,
		Input:     timed("Piano", "2026-09-17T16:00:00Z", "2026-09-17T17:00:00Z"),
		CreatedBy: user.ID,
	})
	if err != nil {
		t.Fatalf("CreateEvent: %v", err)
	}
	if created.Event.OwnerID != user.ID || created.Event.OwnerName != "maya" {
		t.Errorf("owner = %d %q, want maya", created.Event.OwnerID, created.Event.OwnerName)
	}

	// Someone else's edit leaves the owner alone.
	updated, err := calendar.UpdateEvent(ctx, calendar.UpdateEventParams{
		Queries: q, ID: created.Event.ID, Input: timed("Piano lesson", "2026-09-17T16:00:00Z", "2026-09-17T17:00:00Z"),
	})
	if err != nil {
		t.Fatalf("UpdateEvent: %v", err)
	}
	if updated.Event.OwnerName != "maya" || updated.Event.Title != "Piano lesson" {
		t.Errorf("updated = %+v, want the title changed and maya still the owner", updated.Event)
	}

	listed, err := calendar.ListEvents(ctx, calendar.ListEventsParams{
		Queries: q, From: at("2026-09-17T00:00:00Z"), To: at("2026-09-18T00:00:00Z"),
	})
	if err != nil || len(listed.Events) != 1 || listed.Events[0].OwnerName != "maya" {
		t.Fatalf("ListEvents = %+v, %v; want maya's event", listed.Events, err)
	}

	// Deleting the account keeps the event and forgets its owner.
	if err := q.DeleteUser(ctx, user.ID); err != nil {
		t.Fatalf("DeleteUser: %v", err)
	}
	orphan, err := calendar.GetEvent(ctx, calendar.GetEventParams{Queries: q, ID: created.Event.ID})
	if err != nil {
		t.Fatalf("GetEvent after the owner was deleted: %v", err)
	}
	if orphan.Event.OwnerID != 0 || orphan.Event.OwnerName != "" {
		t.Errorf("owner after delete = %d %q, want none", orphan.Event.OwnerID, orphan.Event.OwnerName)
	}
}

func dayPtr(s string) *time.Time {
	t := at(s)
	return &t
}

func TestRepeatUntil(t *testing.T) {
	q := dbtest.NewDB(t).Queries
	ctx := context.Background()

	// A daily 7 PM walk in UTC-7, through Saturday Oct 31 2026.
	walk := timed("Walk", "2026-10-01T02:00:00Z", "2026-10-01T02:30:00Z")
	walk.Repeat = calendar.RepeatDaily
	walk.RepeatUntil = dayPtr("2026-10-31T00:00:00Z")
	e := create(t, q, walk)
	if e.RepeatUntil == nil || !e.RepeatUntil.Equal(*walk.RepeatUntil) {
		t.Fatalf("repeat until = %v, want %v", e.RepeatUntil, walk.RepeatUntil)
	}

	// Its first walk is Sep 30 at home, though Oct 1 in UTC: a series that
	// ends that same day is one walk, not an error.
	once := walk
	once.RepeatUntil = dayPtr("2026-09-30T00:00:00Z")
	create(t, q, once)

	forever := timed("Forever", "2026-10-01T02:00:00Z", "2026-10-01T02:30:00Z")
	forever.Repeat = calendar.RepeatDaily
	endless := create(t, q, forever)
	if endless.RepeatUntil != nil {
		t.Errorf("repeat until = %v, want nil when none is given", endless.RepeatUntil)
	}

	// A one-off event has nothing to end: the date is dropped, not refused.
	oneOff := timed("Dentist", "2026-10-01T16:00:00Z", "2026-10-01T17:00:00Z")
	oneOff.RepeatUntil = dayPtr("2026-12-31T00:00:00Z")
	if got := create(t, q, oneOff); got.RepeatUntil != nil {
		t.Errorf("one-off repeat until = %v, want nil", got.RepeatUntil)
	}

	list := func(from, to string) map[int64]bool {
		t.Helper()
		result, err := calendar.ListEvents(ctx, calendar.ListEventsParams{Queries: q, From: at(from), To: at(to)})
		if err != nil {
			t.Fatalf("ListEvents: %v", err)
		}
		got := map[int64]bool{}
		for _, e := range result.Events {
			got[e.ID] = true
		}
		return got
	}
	for view, w := range map[string]struct {
		from, to string
		want     bool
	}{
		"its last day, Oct 31":  {"2026-10-31T07:00:00Z", "2026-11-01T07:00:00Z", true},
		"the week after it":     {"2026-11-09T07:00:00Z", "2026-11-16T07:00:00Z", false},
		"a week in 2099":        {"2099-01-05T00:00:00Z", "2099-01-12T00:00:00Z", false},
		"a month it repeats in": {"2026-10-01T07:00:00Z", "2026-11-01T07:00:00Z", true},
	} {
		got := list(w.from, w.to)
		if got[e.ID] != w.want {
			t.Errorf("%s: walk listed = %v, want %v", view, got[e.ID], w.want)
		}
		if !got[endless.ID] {
			t.Errorf("%s: a series with no end is missing", view)
		}
	}

	// Taking the end away makes it repeat forever again.
	walk.RepeatUntil = nil
	updated, err := calendar.UpdateEvent(ctx, calendar.UpdateEventParams{Queries: q, ID: e.ID, Input: walk})
	if err != nil || updated.Event.RepeatUntil != nil {
		t.Fatalf("UpdateEvent without an end = %+v, %v; want no end", updated.Event, err)
	}
	if !list("2099-01-05T00:00:00Z", "2099-01-12T00:00:00Z")[e.ID] {
		t.Error("a series whose end was removed is missing from 2099")
	}
}

func TestRepeatUntilRules(t *testing.T) {
	q := dbtest.NewDB(t).Queries
	for name, w := range map[string]struct {
		allDay      bool
		start, end  string
		until, rule string
	}{
		"a time of day":           {false, "2026-10-01T16:00:00Z", "2026-10-01T17:00:00Z", "2026-10-31T09:00:00Z", "a date"},
		"before a timed start":    {false, "2026-10-01T16:00:00Z", "2026-10-01T17:00:00Z", "2026-09-29T00:00:00Z", "on or after"},
		"before an all-day start": {true, "2026-10-01T00:00:00Z", "2026-10-02T00:00:00Z", "2026-09-30T00:00:00Z", "on or after"},
	} {
		input := timed("Series", w.start, w.end)
		input.AllDay = w.allDay
		input.Repeat = calendar.RepeatWeekly
		input.RepeatUntil = dayPtr(w.until)
		_, err := calendar.CreateEvent(context.Background(), calendar.CreateEventParams{Queries: q, Input: input})
		if !errors.Is(err, calendar.ErrInvalidEvent) || !strings.Contains(err.Error(), w.rule) {
			t.Errorf("%s: CreateEvent = %v, want ErrInvalidEvent naming %q", name, err, w.rule)
		}
	}
	// An all-day series may end on its first day.
	input := calendar.EventInput{Title: "Once", Start: at("2026-10-01T00:00:00Z"), End: at("2026-10-02T00:00:00Z"),
		AllDay: true, Repeat: calendar.RepeatWeekly, RepeatUntil: dayPtr("2026-10-01T00:00:00Z")}
	create(t, q, input)
}

func TestBirthdayAndAnniversaryKind(t *testing.T) {
	q := dbtest.NewDB(t).Queries
	ctx := context.Background()

	nineAM := -540
	// Known birth year birthday.
	birthday := create(t, q, calendar.EventInput{
		Title:           "Ada's birthday",
		Start:           at("2018-05-10T00:00:00Z"),
		End:             at("2018-05-11T00:00:00Z"),
		AllDay:          true,
		Repeat:          calendar.RepeatYearly,
		ReminderMinutes: &nineAM,
		Kind:            calendar.KindBirthday,
	})
	if birthday.Kind != calendar.KindBirthday {
		t.Fatalf("birthday kind = %q, want %q", birthday.Kind, calendar.KindBirthday)
	}

	// Omitted year on Feb 29 uses NoBirthYear (1604) and still lists in a non-leap year on Feb 28.
	leap := create(t, q, calendar.EventInput{
		Title:           "Sam and Lee's anniversary",
		Start:           at("1604-02-29T00:00:00Z"),
		End:             at("1604-03-01T00:00:00Z"),
		AllDay:          true,
		Repeat:          calendar.RepeatYearly,
		ReminderMinutes: &nineAM,
		Kind:            calendar.KindAnniversary,
	})
	if leap.Kind != calendar.KindAnniversary || leap.Start.Year() != calendar.NoBirthYear {
		t.Fatalf("leap anniversary = %+v, want anniversary in %d", leap, calendar.NoBirthYear)
	}
	listed, err := calendar.ListEvents(ctx, calendar.ListEventsParams{
		Queries: q, From: at("2026-02-28T00:00:00Z"), To: at("2026-03-01T00:00:00Z"),
	})
	if err != nil {
		t.Fatalf("ListEvents: %v", err)
	}
	if len(listed.Events) != 1 || listed.Events[0].ID != leap.ID {
		t.Errorf("Feb 28 2026 list = %+v, want leap anniversary %d", listed.Events, leap.ID)
	}

	// Updating kind keeps it stored.
	updated, err := calendar.UpdateEvent(ctx, calendar.UpdateEventParams{
		Queries: q, ID: birthday.ID,
		Input: calendar.EventInput{
			Title:           "Ada Lovelace's birthday",
			Start:           at("1604-05-10T00:00:00Z"),
			End:             at("1604-05-11T00:00:00Z"),
			AllDay:          true,
			Repeat:          calendar.RepeatYearly,
			ReminderMinutes: &nineAM,
			Kind:            calendar.KindBirthday,
		},
	})
	if err != nil || updated.Event.Kind != calendar.KindBirthday || updated.Event.Start.Year() != calendar.NoBirthYear {
		t.Fatalf("UpdateEvent = %+v, %v; want birthday with NoBirthYear", updated.Event, err)
	}

	// Invalid kind rules are rejected.
	for name, bad := range map[string]calendar.EventInput{
		"unknown kind": {
			Title: "X", Start: at("2026-05-10T00:00:00Z"), End: at("2026-05-11T00:00:00Z"),
			AllDay: true, Repeat: calendar.RepeatYearly, Kind: calendar.EventKind("holiday"),
		},
		"timed birthday": {
			Title: "Ada's birthday", Start: at("2018-05-10T09:00:00Z"), End: at("2018-05-10T10:00:00Z"),
			AllDay: false, Repeat: calendar.RepeatYearly, Kind: calendar.KindBirthday,
		},
		"non-yearly birthday": {
			Title: "Ada's birthday", Start: at("2018-05-10T00:00:00Z"), End: at("2018-05-11T00:00:00Z"),
			AllDay: true, Repeat: calendar.RepeatNone, Kind: calendar.KindBirthday,
		},
		"interval 2 anniversary": {
			Title: "Sam and Lee's anniversary", Start: at("1986-05-10T00:00:00Z"), End: at("1986-05-11T00:00:00Z"),
			AllDay: true, Repeat: calendar.RepeatYearly, RepeatInterval: 2, Kind: calendar.KindAnniversary,
		},
	} {
		if _, err := calendar.CreateEvent(ctx, calendar.CreateEventParams{Queries: q, Input: bad}); !errors.Is(err, calendar.ErrInvalidEvent) {
			t.Errorf("%s: CreateEvent = %v, want ErrInvalidEvent", name, err)
		}
	}
}

func TestEventOccurrenceTitle(t *testing.T) {
	for _, tc := range []struct {
		name  string
		event calendar.Event
		at    time.Time
		want  string
	}{
		{
			name:  "ordinary event unchanged",
			event: calendar.Event{Title: "Ada's birthday", Start: at("2018-05-10T00:00:00Z"), Kind: calendar.KindEvent},
			at:    at("2026-05-10T00:00:00Z"),
			want:  "Ada's birthday",
		},
		{
			name:  "birthday with birth year",
			event: calendar.Event{Title: "Ada's birthday", Start: at("2018-05-10T00:00:00Z"), Kind: calendar.KindBirthday},
			at:    at("2026-05-10T00:00:00Z"),
			want:  "Ada turns 8",
		},
		{
			name:  "birthday first year",
			event: calendar.Event{Title: "Ada's birthday", Start: at("2018-05-10T00:00:00Z"), Kind: calendar.KindBirthday},
			at:    at("2019-05-10T00:00:00Z"),
			want:  "Ada turns 1",
		},
		{
			name:  "birthday on birth year itself shows title",
			event: calendar.Event{Title: "Ada's birthday", Start: at("2018-05-10T00:00:00Z"), Kind: calendar.KindBirthday},
			at:    at("2018-05-10T00:00:00Z"),
			want:  "Ada's birthday",
		},
		{
			name:  "birthday with omitted year shows title",
			event: calendar.Event{Title: "Ada's birthday", Start: at("1604-05-10T00:00:00Z"), Kind: calendar.KindBirthday},
			at:    at("2026-05-10T00:00:00Z"),
			want:  "Ada's birthday",
		},
		{
			name:  "anniversary plural years",
			event: calendar.Event{Title: "Sam and Lee's anniversary", Start: at("1986-06-15T00:00:00Z"), Kind: calendar.KindAnniversary},
			at:    at("2026-06-15T00:00:00Z"),
			want:  "Sam and Lee, 40 years",
		},
		{
			name:  "anniversary singular year",
			event: calendar.Event{Title: "Sam and Lee's anniversary", Start: at("2025-06-15T00:00:00Z"), Kind: calendar.KindAnniversary},
			at:    at("2026-06-15T00:00:00Z"),
			want:  "Sam and Lee, 1 year",
		},
		{
			name:  "anniversary with omitted year shows title",
			event: calendar.Event{Title: "Sam and Lee's anniversary", Start: at("1604-06-15T00:00:00Z"), Kind: calendar.KindAnniversary},
			at:    at("2026-06-15T00:00:00Z"),
			want:  "Sam and Lee's anniversary",
		},
		{
			name:  "feb 29 birthday shown on feb 28 in non-leap year",
			event: calendar.Event{Title: "Ada's birthday", Start: at("2020-02-29T00:00:00Z"), Kind: calendar.KindBirthday},
			at:    at("2026-02-28T00:00:00Z"),
			want:  "Ada turns 6",
		},
		{
			name:  "title without suffix falls back to full title as name",
			event: calendar.Event{Title: "Ada", Start: at("2018-05-10T00:00:00Z"), Kind: calendar.KindBirthday},
			at:    at("2026-05-10T00:00:00Z"),
			want:  "Ada turns 8",
		},
		{
			name:  "empty name before suffix keeps title",
			event: calendar.Event{Title: "'s birthday", Start: at("2018-05-10T00:00:00Z"), Kind: calendar.KindBirthday},
			at:    at("2026-05-10T00:00:00Z"),
			want:  "'s birthday",
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := tc.event.OccurrenceTitle(tc.at); got != tc.want {
				t.Errorf("OccurrenceTitle = %q, want %q", got, tc.want)
			}
		})
	}
}
