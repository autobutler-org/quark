package calendar_test

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/calendar"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
)

func weeklySeries(t *testing.T, q db.Querier, owner int64) calendar.Event {
	t.Helper()
	until := at("2026-10-31T00:00:00Z")
	created, err := calendar.CreateEvent(context.Background(), calendar.CreateEventParams{
		Queries: q,
		Input: calendar.EventInput{
			Title: "Practice", Notes: "Bring water.", Location: "Field",
			Start: at("2026-09-01T15:00:00Z"), End: at("2026-09-01T16:00:00Z"),
			TimeZone: "UTC", Repeat: calendar.RepeatWeekly, RepeatUntil: &until,
			ReminderMinutes: minutes(15), ColorIndex: color(3),
			ExcludedStarts: []time.Time{at("2026-09-15T15:00:00Z"), at("2026-10-20T15:00:00Z")},
		},
		CreatedBy: owner,
	})
	if err != nil {
		t.Fatalf("CreateEvent: %v", err)
	}
	return created.Event
}

func moveSeries(t *testing.T, database *db.DatabaseSqlc, id int64, scope, occurrence, start, end string) calendar.MoveEventResult {
	t.Helper()
	result, err := calendar.MoveEvent(context.Background(), calendar.MoveEventParams{
		Database: database, ID: id, Scope: scope,
		OccurrenceStart: at(occurrence), Start: at(start), End: at(end),
	})
	if err != nil {
		t.Fatalf("MoveEvent(%s): %v", scope, err)
	}
	return result
}

func TestMoveThisEventSkipsTheOccurrence(t *testing.T) {
	database := dbtest.NewDB(t)
	owner := makeUser(t, database.Queries)
	series := weeklySeries(t, database.Queries, owner)

	moved := moveSeries(t, database, series.ID, calendar.MoveThisEvent,
		"2026-10-13T15:00:00Z", "2026-10-14T16:00:00Z", "2026-10-14T17:30:00Z")

	if moved.Created == nil {
		t.Fatal("moving one occurrence created no event")
	}
	one := moved.Created
	if one.Repeat != calendar.RepeatNone || one.OwnerID != owner || one.Title != "Practice" ||
		one.Notes != "Bring water." || one.Location != "Field" || one.ColorIndex == nil || *one.ColorIndex != 3 ||
		one.ReminderMinutes == nil || *one.ReminderMinutes != 15 || one.TimeZone != "UTC" {
		t.Errorf("one-off = %+v, want the series' fields under its owner", one)
	}
	if !one.Start.Equal(at("2026-10-14T16:00:00Z")) || !one.End.Equal(at("2026-10-14T17:30:00Z")) {
		t.Errorf("one-off times = %s..%s", one.Start, one.End)
	}
	if !moved.Series.Start.Equal(series.Start) || moved.Series.RepeatUntil == nil ||
		!moved.Series.RepeatUntil.Equal(at("2026-10-31T00:00:00Z")) {
		t.Errorf("series = %+v, want it unchanged apart from the skipped start", moved.Series)
	}
	if !sameTimes(moved.Series.ExcludedStarts, []string{
		"2026-09-15T15:00:00Z", "2026-10-13T15:00:00Z", "2026-10-20T15:00:00Z",
	}) {
		t.Errorf("excluded = %v", moved.Series.ExcludedStarts)
	}

	starts, reminders := expand(t, moved.Series, "2026-10-01T00:00:00Z", "2026-11-01T00:00:00Z")
	equal(t, "series in October", starts, []string{
		"2026-10-06T15:00:00Z", "2026-10-27T15:00:00Z",
	})
	if reminders[0] != "2026-10-06T14:45:00Z" {
		t.Errorf("reminder = %s, want 15 minutes before the occurrence that remains", reminders[0])
	}
}

func TestMoveFollowingSplitsTheSeries(t *testing.T) {
	database := dbtest.NewDB(t)
	owner := makeUser(t, database.Queries)
	series := weeklySeries(t, database.Queries, owner)

	moved := moveSeries(t, database, series.ID, calendar.MoveFollowing,
		"2026-10-13T15:00:00Z", "2026-10-14T16:00:00Z", "2026-10-14T17:30:00Z")

	if moved.Series.RepeatUntil == nil || !moved.Series.RepeatUntil.Equal(at("2026-10-12T00:00:00Z")) {
		t.Errorf("original ends %v, want the day before the moved occurrence", moved.Series.RepeatUntil)
	}
	if !moved.Series.Start.Equal(series.Start) {
		t.Errorf("original start = %s, want it kept", moved.Series.Start)
	}
	if !sameTimes(moved.Series.ExcludedStarts, []string{"2026-09-15T15:00:00Z"}) {
		t.Errorf("original exclusions = %v, want only the one before the split", moved.Series.ExcludedStarts)
	}
	starts, _ := expand(t, moved.Series, "2026-09-01T00:00:00Z", "2026-11-01T00:00:00Z")
	equal(t, "original occurrences", starts, []string{
		"2026-09-01T15:00:00Z", "2026-09-08T15:00:00Z", "2026-09-22T15:00:00Z",
		"2026-09-29T15:00:00Z", "2026-10-06T15:00:00Z",
	})

	if moved.Created == nil {
		t.Fatal("the split created no series")
	}
	next := moved.Created
	if next.OwnerID != owner || next.Repeat != calendar.RepeatWeekly || next.ID == series.ID {
		t.Errorf("new series = %+v, want a weekly series under the same owner", next)
	}
	if !next.Start.Equal(at("2026-10-14T16:00:00Z")) || !next.End.Equal(at("2026-10-14T17:30:00Z")) {
		t.Errorf("new series times = %s..%s", next.Start, next.End)
	}
	if next.RepeatUntil == nil || !next.RepeatUntil.Equal(at("2026-10-31T00:00:00Z")) {
		t.Errorf("new series ends %v, want the original end date", next.RepeatUntil)
	}
	// Oct 20's exclusion moved a day and an hour with the occurrence.
	if !sameTimes(next.ExcludedStarts, []string{"2026-10-21T16:00:00Z"}) {
		t.Errorf("new exclusions = %v, want Oct 20 shifted to Oct 21 at 16:00", next.ExcludedStarts)
	}
	nextStarts, _ := expand(t, *next, "2026-10-01T00:00:00Z", "2026-11-08T00:00:00Z")
	equal(t, "new occurrences", nextStarts, []string{"2026-10-14T16:00:00Z", "2026-10-28T16:00:00Z"})
}

func TestMoveFollowingPastTheEndDateExtendsIt(t *testing.T) {
	database := dbtest.NewDB(t)
	series := weeklySeries(t, database.Queries, 0)

	moved := moveSeries(t, database, series.ID, calendar.MoveFollowing,
		"2026-10-27T15:00:00Z", "2026-11-03T15:00:00Z", "2026-11-03T16:00:00Z")
	if moved.Created == nil || moved.Created.RepeatUntil == nil ||
		!moved.Created.RepeatUntil.Equal(at("2026-11-03T00:00:00Z")) {
		t.Fatalf("new end = %v, want the day the series now starts", moved.Created)
	}
}

func TestMoveFollowingOnTheFirstOccurrenceMovesTheSeries(t *testing.T) {
	database := dbtest.NewDB(t)
	series := weeklySeries(t, database.Queries, 0)

	moved := moveSeries(t, database, series.ID, calendar.MoveFollowing,
		"2026-09-01T15:00:00Z", "2026-09-02T16:00:00Z", "2026-09-02T17:00:00Z")
	if moved.Created != nil {
		t.Fatal("the first occurrence started a second series")
	}
	if !moved.Series.Start.Equal(at("2026-09-02T16:00:00Z")) || !moved.Series.End.Equal(at("2026-09-02T17:00:00Z")) {
		t.Errorf("series times = %s..%s", moved.Series.Start, moved.Series.End)
	}
	if !sameTimes(moved.Series.ExcludedStarts, []string{"2026-09-16T16:00:00Z", "2026-10-21T16:00:00Z"}) {
		t.Errorf("exclusions = %v, want both shifted with the series", moved.Series.ExcludedStarts)
	}
}

func TestMoveAllShiftsExclusions(t *testing.T) {
	database := dbtest.NewDB(t)
	series := weeklySeries(t, database.Queries, 0)

	moved := moveSeries(t, database, series.ID, calendar.MoveAllEvents,
		"2026-10-13T15:00:00Z", "2026-10-14T16:00:00Z", "2026-10-14T17:00:00Z")
	if moved.Created != nil {
		t.Fatal("moving the series created another event")
	}
	if !moved.Series.Start.Equal(at("2026-09-02T16:00:00Z")) || !moved.Series.End.Equal(at("2026-09-02T17:00:00Z")) {
		t.Errorf("series times = %s..%s, want a day and an hour on", moved.Series.Start, moved.Series.End)
	}
	if moved.Series.RepeatUntil == nil || !moved.Series.RepeatUntil.Equal(at("2026-10-31T00:00:00Z")) {
		t.Errorf("end date = %v, want it kept", moved.Series.RepeatUntil)
	}
	if !sameTimes(moved.Series.ExcludedStarts, []string{"2026-09-16T16:00:00Z", "2026-10-21T16:00:00Z"}) {
		t.Errorf("exclusions = %v", moved.Series.ExcludedStarts)
	}
}

func TestMoveRejectsOneOccurrenceOfAOneOff(t *testing.T) {
	database := dbtest.NewDB(t)
	event := create(t, database.Queries, timed("Call", "2026-09-29T12:00:00Z", "2026-09-29T12:30:00Z"))
	_, err := calendar.MoveEvent(context.Background(), calendar.MoveEventParams{
		Database: database, ID: event.ID, Scope: calendar.MoveThisEvent,
		OccurrenceStart: event.Start, Start: event.Start, End: event.End.Add(time.Hour),
	})
	if !errors.Is(err, calendar.ErrInvalidEvent) {
		t.Fatalf("MoveEvent = %v, want an invalid event", err)
	}
}

func makeUser(t *testing.T, q db.Querier) int64 {
	t.Helper()
	user, err := q.CreateUser(context.Background(), db.CreateUserParams{
		Username: "maya", PasswordHash: "h", RecoveryPhraseHash: "r",
	})
	if err != nil {
		t.Fatalf("CreateUser: %v", err)
	}
	return user.ID
}

func sameTimes(got []time.Time, want []string) bool {
	if len(got) != len(want) {
		return false
	}
	for i := range want {
		if !got[i].Equal(at(want[i])) {
			return false
		}
	}
	return true
}

// #3732: a phone saved its events with no zone, so the Quark stepped them in
// UTC. A weekly 6 PM Tuesday in Los Angeles falls on Wednesday in UTC, and
// "this and following" ended the old series on the Tuesday it was moved from
// instead of the Monday before. The app now sends the phone's zone; an event
// stored without one keeps the UTC fallback.
func TestMoveFollowingSplitsOnTheEventsOwnDay(t *testing.T) {
	for _, tc := range []struct {
		zone string
		want string
	}{
		{zone: "America/Los_Angeles", want: "2026-09-14T00:00:00Z"}, // Monday
		{zone: "", want: "2026-09-15T00:00:00Z"},                    // Tuesday, the UTC day before
	} {
		zone := tc.zone
		t.Run("zone="+zone, func(t *testing.T) {
			database := dbtest.NewDB(t)
			owner := makeUser(t, database.Queries)
			created, err := calendar.CreateEvent(context.Background(), calendar.CreateEventParams{
				Queries: database.Queries,
				Input: calendar.EventInput{
					Title: "Practice",
					// Tuesday, September 1, 6 PM PDT.
					Start: at("2026-09-02T01:00:00Z"), End: at("2026-09-02T02:00:00Z"),
					TimeZone: zone, Repeat: calendar.RepeatWeekly,
				},
				CreatedBy: owner,
			})
			if err != nil {
				t.Fatalf("CreateEvent: %v", err)
			}

			// The third occurrence, Tuesday, September 15, moved an hour later.
			moved := moveSeries(t, database, created.Event.ID, calendar.MoveFollowing,
				"2026-09-16T01:00:00Z", "2026-09-16T02:00:00Z", "2026-09-16T03:00:00Z")

			want := at(tc.want)
			if got := moved.Series.RepeatUntil; got == nil || !got.Equal(want) {
				t.Errorf("original ends %v, want %s", got, want)
			}
		})
	}
}

func TestMoveExtendedRepeatRules(t *testing.T) {
	database := dbtest.NewDB(t)
	owner := makeUser(t, database.Queries)

	// Every 2 weeks on Tuesday & Thursday.
	biweekly := create(t, database.Queries, calendar.EventInput{
		Title: "Gym", Start: at("2026-09-01T09:00:00Z"), End: at("2026-09-01T10:00:00Z"),
		TimeZone: "UTC", Repeat: calendar.RepeatWeekly, RepeatInterval: 2,
		RepeatWeekdays: []time.Weekday{time.Tuesday, time.Thursday},
	})

	// Move "all" forward by 1 day (Tue -> Wed): weekdays shift Tue/Thu -> Wed/Fri.
	all := moveSeries(t, database, biweekly.ID, calendar.MoveAllEvents,
		"2026-09-15T09:00:00Z", "2026-09-16T10:00:00Z", "2026-09-16T11:00:00Z")
	if all.Series.RepeatInterval != 2 || len(all.Series.RepeatWeekdays) != 2 ||
		all.Series.RepeatWeekdays[0] != time.Wednesday || all.Series.RepeatWeekdays[1] != time.Friday {
		t.Errorf("move all weekdays = %v interval=%d, want [Wed Fri] interval=2", all.Series.RepeatWeekdays, all.Series.RepeatInterval)
	}

	// Move "following" from Sep 16 -> Sep 17 (+1 day): new series keeps interval 2 and shifts Wed/Fri -> Thu/Sat.
	follow := moveSeries(t, database, biweekly.ID, calendar.MoveFollowing,
		"2026-09-16T10:00:00Z", "2026-09-17T11:00:00Z", "2026-09-17T12:00:00Z")
	if follow.Created == nil || follow.Created.Repeat != calendar.RepeatWeekly || follow.Created.RepeatInterval != 2 ||
		len(follow.Created.RepeatWeekdays) != 2 || follow.Created.RepeatWeekdays[0] != time.Thursday || follow.Created.RepeatWeekdays[1] != time.Saturday {
		t.Fatalf("move following created = %+v, want interval=2 weekdays=[Thu Sat]", follow.Created)
	}

	// Move "one" produces a clean one-off with default repeat fields.
	one := moveSeries(t, database, follow.Created.ID, calendar.MoveThisEvent,
		"2026-10-01T11:00:00Z", "2026-10-02T12:00:00Z", "2026-10-02T13:00:00Z")
	if one.Created == nil || one.Created.Repeat != calendar.RepeatNone || one.Created.RepeatInterval != 1 ||
		len(one.Created.RepeatWeekdays) != 0 || one.Created.RepeatMonthlyBy != calendar.MonthlyByDate {
		t.Errorf("move one created = %+v, want clean one-off", one.Created)
	}

	// Monthly last Friday: moving to another last weekday keeps last_weekday; moving to a non-last switches to weekday.
	lastFri, err := calendar.CreateEvent(context.Background(), calendar.CreateEventParams{
		Queries: database.Queries,
		Input: calendar.EventInput{
			Title: "Retro", Start: at("2026-01-30T16:00:00Z"), End: at("2026-01-30T17:00:00Z"),
			TimeZone: "UTC", Repeat: calendar.RepeatMonthly, RepeatInterval: 1,
			RepeatMonthlyBy: calendar.MonthlyByLastWeekday,
		},
		CreatedBy: owner,
	})
	if err != nil {
		t.Fatalf("CreateEvent: %v", err)
	}
	stillLast := moveSeries(t, database, lastFri.Event.ID, calendar.MoveFollowing,
		"2026-02-27T16:00:00Z", "2026-02-26T16:00:00Z", "2026-02-26T17:00:00Z")
	if stillLast.Created == nil || stillLast.Created.RepeatMonthlyBy != calendar.MonthlyByLastWeekday {
		t.Errorf("moved to last Thursday = %+v, want last_weekday kept", stillLast.Created)
	}
	notLast := moveSeries(t, database, stillLast.Created.ID, calendar.MoveFollowing,
		"2026-03-26T16:00:00Z", "2026-03-12T16:00:00Z", "2026-03-12T17:00:00Z")
	if notLast.Created == nil || notLast.Created.RepeatMonthlyBy != calendar.MonthlyByWeekday {
		t.Errorf("moved to 2nd Thursday = %+v, want switched to weekday", notLast.Created)
	}
}

func TestMoveBirthdayKind(t *testing.T) {
	database := dbtest.NewDB(t)
	birthday := create(t, database.Queries, calendar.EventInput{
		Title: "Ada's birthday", Start: at("2018-05-10T00:00:00Z"), End: at("2018-05-11T00:00:00Z"),
		AllDay: true, Repeat: calendar.RepeatYearly, Kind: calendar.KindBirthday,
	})

	// Moving one occurrence creates an ordinary one-off; the series stays a birthday.
	one := moveSeries(t, database, birthday.ID, calendar.MoveThisEvent,
		"2026-05-10T00:00:00Z", "2026-05-11T00:00:00Z", "2026-05-12T00:00:00Z")
	if one.Series.Kind != calendar.KindBirthday {
		t.Errorf("series kind = %q, want birthday", one.Series.Kind)
	}
	if one.Created == nil || one.Created.Kind != calendar.KindEvent {
		t.Errorf("one-off kind = %+v, want ordinary", one.Created)
	}

	// Moving all occurrences keeps KindBirthday.
	all := moveSeries(t, database, birthday.ID, calendar.MoveAllEvents,
		"2027-05-10T00:00:00Z", "2027-05-12T00:00:00Z", "2027-05-13T00:00:00Z")
	if all.Series.Kind != calendar.KindBirthday {
		t.Errorf("move all kind = %q, want birthday", all.Series.Kind)
	}
}
