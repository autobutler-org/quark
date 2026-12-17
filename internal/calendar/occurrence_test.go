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

func makeNamedUser(t *testing.T, q db.Querier, username string) int64 {
	t.Helper()
	user, err := q.CreateUser(context.Background(), db.CreateUserParams{
		Username: username, PasswordHash: "h", RecoveryPhraseHash: "r",
	})
	if err != nil {
		t.Fatalf("CreateUser(%q): %v", username, err)
	}
	return user.ID
}

// boundedWeeklySeries creates a 4-occurrence Tuesday weekly series in UTC
// (Sep 1, Sep 8, Sep 15, Sep 22) owned by owner, with optional exclusions and
// people.
func boundedWeeklySeries(t *testing.T, q db.Querier, owner int64, people *calendar.People, excluded ...string) calendar.Event {
	t.Helper()
	until := at("2026-09-22T00:00:00Z")
	var ex []time.Time
	for _, s := range excluded {
		ex = append(ex, at(s))
	}
	created, err := calendar.CreateEvent(context.Background(), calendar.CreateEventParams{
		Queries: q,
		Input: calendar.EventInput{
			Title: "Practice", Notes: "Bring water.", Location: "Field",
			Start: at("2026-09-01T15:00:00Z"), End: at("2026-09-01T16:00:00Z"),
			TimeZone: "UTC", Repeat: calendar.RepeatWeekly, RepeatUntil: &until,
			ReminderMinutes: minutes(15), ColorIndex: color(3),
			ExcludedStarts: ex,
			People:         people,
		},
		CreatedBy: owner,
	})
	if err != nil {
		t.Fatalf("CreateEvent: %v", err)
	}
	return created.Event
}

func TestDeleteEventOccurrenceOneFirstMiddleLast(t *testing.T) {
	tests := []struct {
		name       string
		occurrence string
		wantStarts []string
	}{
		{
			name:       "first occurrence",
			occurrence: "2026-09-01T15:00:00Z",
			wantStarts: []string{"2026-09-08T15:00:00Z", "2026-09-15T15:00:00Z", "2026-09-22T15:00:00Z"},
		},
		{
			name:       "middle occurrence",
			occurrence: "2026-09-08T15:00:00Z",
			wantStarts: []string{"2026-09-01T15:00:00Z", "2026-09-15T15:00:00Z", "2026-09-22T15:00:00Z"},
		},
		{
			name:       "last occurrence",
			occurrence: "2026-09-22T15:00:00Z",
			wantStarts: []string{"2026-09-01T15:00:00Z", "2026-09-08T15:00:00Z", "2026-09-15T15:00:00Z"},
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			database := dbtest.NewDB(t)
			owner := makeUser(t, database.Queries)
			series := boundedWeeklySeries(t, database.Queries, owner, nil)

			res, err := calendar.DeleteEventOccurrence(context.Background(), calendar.DeleteEventOccurrenceParams{
				Database:        database,
				ID:              series.ID,
				Scope:           calendar.ScopeOne,
				OccurrenceStart: at(tt.occurrence),
			})
			if err != nil {
				t.Fatalf("DeleteEventOccurrence: %v", err)
			}
			if res.Series == nil || res.Created != nil {
				t.Fatalf("result = %+v, want Series only", res)
			}
			if !sameTimes(res.Series.ExcludedStarts, []string{tt.occurrence}) {
				t.Errorf("excluded = %v, want [%s]", res.Series.ExcludedStarts, tt.occurrence)
			}
			starts, _ := expand(t, *res.Series, "2026-09-01T00:00:00Z", "2026-10-01T00:00:00Z")
			equal(t, "remaining occurrences", starts, tt.wantStarts)
		})
	}
}

func TestDeleteEventOccurrenceFollowingFirstMiddleLast(t *testing.T) {
	t.Run("first deletes the whole series", func(t *testing.T) {
		database := dbtest.NewDB(t)
		owner := makeUser(t, database.Queries)
		series := boundedWeeklySeries(t, database.Queries, owner, nil)

		res, err := calendar.DeleteEventOccurrence(context.Background(), calendar.DeleteEventOccurrenceParams{
			Database:        database,
			ID:              series.ID,
			Scope:           calendar.ScopeFollowing,
			OccurrenceStart: at("2026-09-01T15:00:00Z"),
		})
		if err != nil {
			t.Fatalf("DeleteEventOccurrence: %v", err)
		}
		if res.Series != nil || res.Created != nil {
			t.Fatalf("result = %+v, want nil Series and Created", res)
		}
		if _, err := calendar.GetEvent(context.Background(), calendar.GetEventParams{Queries: database.Queries, ID: series.ID}); !errors.Is(err, sql.ErrNoRows) {
			t.Errorf("GetEvent after delete = %v, want sql.ErrNoRows", err)
		}
	})

	t.Run("middle truncates and trims later exclusions", func(t *testing.T) {
		database := dbtest.NewDB(t)
		owner := makeUser(t, database.Queries)
		series := weeklySeries(t, database.Queries, owner)

		res, err := calendar.DeleteEventOccurrence(context.Background(), calendar.DeleteEventOccurrenceParams{
			Database:        database,
			ID:              series.ID,
			Scope:           calendar.ScopeFollowing,
			OccurrenceStart: at("2026-10-13T15:00:00Z"),
		})
		if err != nil {
			t.Fatalf("DeleteEventOccurrence: %v", err)
		}
		if res.Series == nil || res.Created != nil {
			t.Fatalf("result = %+v, want Series only", res)
		}
		if res.Series.RepeatUntil == nil || !res.Series.RepeatUntil.Equal(at("2026-10-12T00:00:00Z")) {
			t.Errorf("RepeatUntil = %v, want 2026-10-12", res.Series.RepeatUntil)
		}
		if !sameTimes(res.Series.ExcludedStarts, []string{"2026-09-15T15:00:00Z"}) {
			t.Errorf("ExcludedStarts = %v, want only pre-split exclusion", res.Series.ExcludedStarts)
		}
	})

	t.Run("last ends the day before", func(t *testing.T) {
		database := dbtest.NewDB(t)
		owner := makeUser(t, database.Queries)
		series := boundedWeeklySeries(t, database.Queries, owner, nil)

		res, err := calendar.DeleteEventOccurrence(context.Background(), calendar.DeleteEventOccurrenceParams{
			Database:        database,
			ID:              series.ID,
			Scope:           calendar.ScopeFollowing,
			OccurrenceStart: at("2026-09-22T15:00:00Z"),
		})
		if err != nil {
			t.Fatalf("DeleteEventOccurrence: %v", err)
		}
		if res.Series == nil || res.Created != nil {
			t.Fatalf("result = %+v, want Series only", res)
		}
		if res.Series.RepeatUntil == nil || !res.Series.RepeatUntil.Equal(at("2026-09-21T00:00:00Z")) {
			t.Errorf("RepeatUntil = %v, want 2026-09-21", res.Series.RepeatUntil)
		}
		starts, _ := expand(t, *res.Series, "2026-09-01T00:00:00Z", "2026-10-01T00:00:00Z")
		equal(t, "remaining occurrences", starts, []string{
			"2026-09-01T15:00:00Z", "2026-09-08T15:00:00Z", "2026-09-15T15:00:00Z",
		})
	})
}

func TestDeleteEventOccurrenceAllAndOmitted(t *testing.T) {
	for _, scope := range []string{calendar.ScopeAll, ""} {
		t.Run("scope="+scope, func(t *testing.T) {
			database := dbtest.NewDB(t)
			owner := makeUser(t, database.Queries)
			series := boundedWeeklySeries(t, database.Queries, owner, nil)

			res, err := calendar.DeleteEventOccurrence(context.Background(), calendar.DeleteEventOccurrenceParams{
				Database: database,
				ID:       series.ID,
				Scope:    scope,
			})
			if err != nil {
				t.Fatalf("DeleteEventOccurrence: %v", err)
			}
			if res.Series != nil || res.Created != nil {
				t.Fatalf("result = %+v, want empty", res)
			}
			if _, err := calendar.GetEvent(context.Background(), calendar.GetEventParams{Queries: database.Queries, ID: series.ID}); !errors.Is(err, sql.ErrNoRows) {
				t.Errorf("GetEvent after delete = %v, want sql.ErrNoRows", err)
			}
		})
	}
}

func TestUpdateEventOccurrenceOneFirstMiddleLast(t *testing.T) {
	tests := []struct {
		name       string
		occurrence string
		newStart   string
		newEnd     string
		wantStarts []string
	}{
		{
			name:       "first occurrence",
			occurrence: "2026-09-01T15:00:00Z",
			newStart:   "2026-09-01T17:00:00Z",
			newEnd:     "2026-09-01T18:00:00Z",
			wantStarts: []string{"2026-09-08T15:00:00Z", "2026-09-15T15:00:00Z", "2026-09-22T15:00:00Z"},
		},
		{
			name:       "middle occurrence",
			occurrence: "2026-09-08T15:00:00Z",
			newStart:   "2026-09-09T18:00:00Z",
			newEnd:     "2026-09-09T19:30:00Z",
			wantStarts: []string{"2026-09-01T15:00:00Z", "2026-09-15T15:00:00Z", "2026-09-22T15:00:00Z"},
		},
		{
			name:       "last occurrence moved past original repeatUntil",
			occurrence: "2026-09-22T15:00:00Z",
			newStart:   "2026-09-25T15:00:00Z",
			newEnd:     "2026-09-25T16:30:00Z",
			wantStarts: []string{"2026-09-01T15:00:00Z", "2026-09-08T15:00:00Z", "2026-09-15T15:00:00Z"},
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			database := dbtest.NewDB(t)
			owner := makeNamedUser(t, database.Queries, "maya")
			_ = makeNamedUser(t, database.Queries, "sam")
			series := boundedWeeklySeries(t, database.Queries, owner, &calendar.People{Usernames: []string{"sam"}})
			until := at("2026-09-22T00:00:00Z")

			res, err := calendar.UpdateEventOccurrence(context.Background(), calendar.UpdateEventOccurrenceParams{
				Database:        database,
				ID:              series.ID,
				Scope:           calendar.ScopeOne,
				OccurrenceStart: at(tt.occurrence),
				Input: calendar.EventInput{
					Title:           "Special Practice",
					Notes:           "Bring cleats.",
					Location:        "Gym",
					Start:           at(tt.newStart),
					End:             at(tt.newEnd),
					TimeZone:        "UTC",
					Repeat:          calendar.RepeatWeekly, // ignored for one-off
					RepeatUntil:     &until,                // ignored for one-off even if newStart > until
					ReminderMinutes: minutes(30),
					ColorIndex:      color(1),
					// People omitted: must inherit series' people.
				},
			})
			if err != nil {
				t.Fatalf("UpdateEventOccurrence: %v", err)
			}
			if res.Series == nil || res.Created == nil {
				t.Fatalf("result = %+v, want both Series and Created", res)
			}
			if !sameTimes(res.Series.ExcludedStarts, []string{tt.occurrence}) {
				t.Errorf("series exclusions = %v, want [%s]", res.Series.ExcludedStarts, tt.occurrence)
			}
			starts, _ := expand(t, *res.Series, "2026-09-01T00:00:00Z", "2026-10-01T00:00:00Z")
			equal(t, "remaining series occurrences", starts, tt.wantStarts)

			one := res.Created
			if one.ID == series.ID || one.OwnerID != owner || one.OwnerName != "maya" {
				t.Errorf("one-off id/owner = %d/%d(%q), want new id owned by maya", one.ID, one.OwnerID, one.OwnerName)
			}
			if one.Repeat != calendar.RepeatNone || one.RepeatUntil != nil || len(one.ExcludedStarts) != 0 {
				t.Errorf("one-off recurrence = %s/%v/%v, want one-off", one.Repeat, one.RepeatUntil, one.ExcludedStarts)
			}
			if one.Title != "Special Practice" || one.Notes != "Bring cleats." || one.Location != "Gym" ||
				!one.Start.Equal(at(tt.newStart)) || !one.End.Equal(at(tt.newEnd)) ||
				one.ReminderMinutes == nil || *one.ReminderMinutes != 30 ||
				one.ColorIndex == nil || *one.ColorIndex != 1 {
				t.Errorf("one-off fields = %+v", one)
			}
			if len(one.People) != 1 || one.People[0].Username != "sam" || one.Household {
				t.Errorf("one-off people = %+v (household=%v), want inherited [sam]", one.People, one.Household)
			}
		})
	}
}

func TestUpdateEventOccurrenceFollowingFirstMiddleLast(t *testing.T) {
	t.Run("first updates the series in place", func(t *testing.T) {
		database := dbtest.NewDB(t)
		owner := makeNamedUser(t, database.Queries, "maya")
		_ = makeNamedUser(t, database.Queries, "sam")
		series := boundedWeeklySeries(t, database.Queries, owner, &calendar.People{Household: true})
		until := at("2026-10-15T00:00:00Z")

		res, err := calendar.UpdateEventOccurrence(context.Background(), calendar.UpdateEventOccurrenceParams{
			Database:        database,
			ID:              series.ID,
			Scope:           calendar.ScopeFollowing,
			OccurrenceStart: at("2026-09-01T15:00:00Z"),
			Input: calendar.EventInput{
				Title:       "Renamed Practice",
				Location:    "Main Field",
				Start:       at("2026-09-01T16:00:00Z"),
				End:         at("2026-09-01T17:00:00Z"),
				TimeZone:    "UTC",
				Repeat:      calendar.RepeatWeekly,
				RepeatUntil: &until,
			},
		})
		if err != nil {
			t.Fatalf("UpdateEventOccurrence: %v", err)
		}
		if res.Series == nil || res.Created != nil {
			t.Fatalf("result = %+v, want Series only", res)
		}
		if res.Series.ID != series.ID || res.Series.OwnerID != owner || !res.Series.Household ||
			res.Series.Title != "Renamed Practice" || !res.Series.Start.Equal(at("2026-09-01T16:00:00Z")) {
			t.Errorf("series = %+v, want updated in place under maya for household", res.Series)
		}
	})

	t.Run("middle splits series and shifts later exclusions", func(t *testing.T) {
		database := dbtest.NewDB(t)
		owner := makeNamedUser(t, database.Queries, "maya")
		series := weeklySeries(t, database.Queries, owner)
		until := at("2026-10-31T00:00:00Z")

		res, err := calendar.UpdateEventOccurrence(context.Background(), calendar.UpdateEventOccurrenceParams{
			Database:        database,
			ID:              series.ID,
			Scope:           calendar.ScopeFollowing,
			OccurrenceStart: at("2026-10-13T15:00:00Z"),
			Input: calendar.EventInput{
				Title:       "Evening Practice",
				Location:    "Indoor",
				Start:       at("2026-10-14T16:00:00Z"),
				End:         at("2026-10-14T17:30:00Z"),
				TimeZone:    "UTC",
				Repeat:      calendar.RepeatWeekly,
				RepeatUntil: &until,
				ColorIndex:  color(5),
			},
		})
		if err != nil {
			t.Fatalf("UpdateEventOccurrence: %v", err)
		}
		if res.Series == nil || res.Created == nil {
			t.Fatalf("result = %+v, want both Series and Created", res)
		}
		if res.Series.RepeatUntil == nil || !res.Series.RepeatUntil.Equal(at("2026-10-12T00:00:00Z")) {
			t.Errorf("original RepeatUntil = %v, want 2026-10-12", res.Series.RepeatUntil)
		}
		if !sameTimes(res.Series.ExcludedStarts, []string{"2026-09-15T15:00:00Z"}) {
			t.Errorf("original exclusions = %v, want only Sep 15", res.Series.ExcludedStarts)
		}

		next := res.Created
		if next.ID == series.ID || next.OwnerID != owner || next.Title != "Evening Practice" || next.Location != "Indoor" {
			t.Errorf("created = %+v, want new series owned by maya", next)
		}
		if !sameTimes(next.ExcludedStarts, []string{"2026-10-21T16:00:00Z"}) {
			t.Errorf("created exclusions = %v, want Oct 20 shifted to Oct 21 16:00", next.ExcludedStarts)
		}
	})

	t.Run("middle changing repeat to none creates one-off without exclusions", func(t *testing.T) {
		database := dbtest.NewDB(t)
		owner := makeUser(t, database.Queries)
		series := weeklySeries(t, database.Queries, owner)

		res, err := calendar.UpdateEventOccurrence(context.Background(), calendar.UpdateEventOccurrenceParams{
			Database:        database,
			ID:              series.ID,
			Scope:           calendar.ScopeFollowing,
			OccurrenceStart: at("2026-10-13T15:00:00Z"),
			Input: calendar.EventInput{
				Title:    "Final Session",
				Start:    at("2026-10-13T15:00:00Z"),
				End:      at("2026-10-13T16:00:00Z"),
				TimeZone: "UTC",
				Repeat:   calendar.RepeatNone,
			},
		})
		if err != nil {
			t.Fatalf("UpdateEventOccurrence: %v", err)
		}
		if res.Series == nil || res.Created == nil {
			t.Fatalf("result = %+v, want both Series and Created", res)
		}
		if res.Series.RepeatUntil == nil || !res.Series.RepeatUntil.Equal(at("2026-10-12T00:00:00Z")) {
			t.Errorf("original RepeatUntil = %v, want 2026-10-12", res.Series.RepeatUntil)
		}
		if res.Created.Repeat != calendar.RepeatNone || res.Created.RepeatUntil != nil || len(res.Created.ExcludedStarts) != 0 {
			t.Errorf("created = %+v, want one-off with no exclusions", res.Created)
		}
	})

	t.Run("last occurrence splits cleanly", func(t *testing.T) {
		database := dbtest.NewDB(t)
		owner := makeUser(t, database.Queries)
		series := boundedWeeklySeries(t, database.Queries, owner, nil)
		until := at("2026-10-13T00:00:00Z")

		res, err := calendar.UpdateEventOccurrence(context.Background(), calendar.UpdateEventOccurrenceParams{
			Database:        database,
			ID:              series.ID,
			Scope:           calendar.ScopeFollowing,
			OccurrenceStart: at("2026-09-22T15:00:00Z"),
			Input: calendar.EventInput{
				Title:       "Extended Practice",
				Start:       at("2026-09-22T15:00:00Z"),
				End:         at("2026-09-22T16:30:00Z"),
				TimeZone:    "UTC",
				Repeat:      calendar.RepeatWeekly,
				RepeatUntil: &until,
			},
		})
		if err != nil {
			t.Fatalf("UpdateEventOccurrence: %v", err)
		}
		if res.Series == nil || res.Created == nil {
			t.Fatalf("result = %+v, want both Series and Created", res)
		}
		if res.Series.RepeatUntil == nil || !res.Series.RepeatUntil.Equal(at("2026-09-21T00:00:00Z")) {
			t.Errorf("original RepeatUntil = %v, want 2026-09-21", res.Series.RepeatUntil)
		}
		if res.Created.Title != "Extended Practice" || res.Created.RepeatUntil == nil || !res.Created.RepeatUntil.Equal(until) {
			t.Errorf("created = %+v, want extended weekly series", res.Created)
		}
	})
}

func TestUpdateEventOccurrenceAllAndOmitted(t *testing.T) {
	for _, scope := range []string{calendar.ScopeAll, ""} {
		t.Run("scope="+scope, func(t *testing.T) {
			database := dbtest.NewDB(t)
			owner := makeUser(t, database.Queries)
			series := boundedWeeklySeries(t, database.Queries, owner, nil)

			res, err := calendar.UpdateEventOccurrence(context.Background(), calendar.UpdateEventOccurrenceParams{
				Database: database,
				ID:       series.ID,
				Scope:    scope,
				Input: calendar.EventInput{
					Title:    "Whole Series Renamed",
					Start:    series.Start,
					End:      series.End,
					TimeZone: "UTC",
					Repeat:   calendar.RepeatWeekly,
				},
			})
			if err != nil {
				t.Fatalf("UpdateEventOccurrence: %v", err)
			}
			if res.Series == nil || res.Created != nil {
				t.Fatalf("result = %+v, want Series only", res)
			}
			if res.Series.Title != "Whole Series Renamed" || res.Series.OwnerID != owner {
				t.Errorf("series = %+v", res.Series)
			}
		})
	}
}

func TestScopedOperationsOneOffIgnoresScope(t *testing.T) {
	for _, scope := range []string{calendar.ScopeOne, calendar.ScopeFollowing, calendar.ScopeAll, ""} {
		t.Run("update/"+scope, func(t *testing.T) {
			database := dbtest.NewDB(t)
			oneOff := create(t, database.Queries, timed("Dentist", "2026-10-02T15:00:00Z", "2026-10-02T16:00:00Z"))

			res, err := calendar.UpdateEventOccurrence(context.Background(), calendar.UpdateEventOccurrenceParams{
				Database: database,
				ID:       oneOff.ID,
				Scope:    scope,
				Input:    timed("Dentist Cleaning", "2026-10-02T15:30:00Z", "2026-10-02T16:30:00Z"),
			})
			if err != nil {
				t.Fatalf("UpdateEventOccurrence(one-off, %q): %v", scope, err)
			}
			if res.Series == nil || res.Created != nil || res.Series.Title != "Dentist Cleaning" {
				t.Errorf("result = %+v, want updated one-off", res)
			}
		})

		t.Run("delete/"+scope, func(t *testing.T) {
			database := dbtest.NewDB(t)
			oneOff := create(t, database.Queries, timed("Dentist", "2026-10-02T15:00:00Z", "2026-10-02T16:00:00Z"))

			res, err := calendar.DeleteEventOccurrence(context.Background(), calendar.DeleteEventOccurrenceParams{
				Database: database,
				ID:       oneOff.ID,
				Scope:    scope,
			})
			if err != nil {
				t.Fatalf("DeleteEventOccurrence(one-off, %q): %v", scope, err)
			}
			if res.Series != nil || res.Created != nil {
				t.Errorf("result = %+v, want empty", res)
			}
			if _, err := calendar.GetEvent(context.Background(), calendar.GetEventParams{Queries: database.Queries, ID: oneOff.ID}); !errors.Is(err, sql.ErrNoRows) {
				t.Errorf("GetEvent after delete = %v, want sql.ErrNoRows", err)
			}
		})
	}
}

func TestScopedOperationsAllDayAndTimeZones(t *testing.T) {
	t.Run("all-day in non-UTC zone splits on UTC date", func(t *testing.T) {
		database := dbtest.NewDB(t)
		series := create(t, database.Queries, calendar.EventInput{
			Title:    "Trash Day",
			Start:    at("2026-09-01T00:00:00Z"),
			End:      at("2026-09-02T00:00:00Z"),
			AllDay:   true,
			TimeZone: "America/Los_Angeles",
			Repeat:   calendar.RepeatWeekly,
		})

		// Non-midnight occurrenceStart is rejected.
		_, err := calendar.DeleteEventOccurrence(context.Background(), calendar.DeleteEventOccurrenceParams{
			Database:        database,
			ID:              series.ID,
			Scope:           calendar.ScopeOne,
			OccurrenceStart: at("2026-09-08T07:00:00Z"),
		})
		if !errors.Is(err, calendar.ErrInvalidEvent) {
			t.Fatalf("non-midnight all-day delete = %v, want ErrInvalidEvent", err)
		}

		// Valid midnight UTC occurrence splits on Sep 7 (day before Sep 8), not Sep 6.
		res, err := calendar.DeleteEventOccurrence(context.Background(), calendar.DeleteEventOccurrenceParams{
			Database:        database,
			ID:              series.ID,
			Scope:           calendar.ScopeFollowing,
			OccurrenceStart: at("2026-09-08T00:00:00Z"),
		})
		if err != nil {
			t.Fatalf("DeleteEventOccurrence: %v", err)
		}
		if res.Series == nil || res.Series.RepeatUntil == nil || !res.Series.RepeatUntil.Equal(at("2026-09-07T00:00:00Z")) {
			t.Errorf("RepeatUntil = %v, want 2026-09-07T00:00:00Z", res.Series)
		}
	})

	t.Run("timed series in America/Los_Angeles crossing UTC midnight and DST", func(t *testing.T) {
		database := dbtest.NewDB(t)
		// Daily 9 AM in America/Los_Angeles across spring-forward (2026-03-08).
		series := create(t, database.Queries, calendar.EventInput{
			Title:    "Standup",
			Start:    at("2026-03-07T17:00:00Z"), // 09:00 PST
			End:      at("2026-03-07T17:30:00Z"),
			TimeZone: "America/Los_Angeles",
			Repeat:   calendar.RepeatDaily,
		})

		// 17:00Z on Mar 8 is 10:00 PDT, NOT 09:00 PDT -> 400.
		_, err := calendar.DeleteEventOccurrence(context.Background(), calendar.DeleteEventOccurrenceParams{
			Database:        database,
			ID:              series.ID,
			Scope:           calendar.ScopeOne,
			OccurrenceStart: at("2026-03-08T17:00:00Z"),
		})
		if !errors.Is(err, calendar.ErrInvalidEvent) {
			t.Fatalf("wrong DST hour = %v, want ErrInvalidEvent", err)
		}

		// 16:00Z on Mar 8 is 09:00 PDT -> valid!
		res, err := calendar.DeleteEventOccurrence(context.Background(), calendar.DeleteEventOccurrenceParams{
			Database:        database,
			ID:              series.ID,
			Scope:           calendar.ScopeOne,
			OccurrenceStart: at("2026-03-08T16:00:00Z"),
		})
		if err != nil {
			t.Fatalf("valid DST occurrence = %v", err)
		}
		if !sameTimes(res.Series.ExcludedStarts, []string{"2026-03-08T16:00:00Z"}) {
			t.Errorf("ExcludedStarts = %v", res.Series.ExcludedStarts)
		}

		// Late evening Tue 6 PM PDT (= Wed 01:00Z): following on Tue Sep 15 ends on Mon Sep 14.
		evening := create(t, database.Queries, calendar.EventInput{
			Title:    "Practice",
			Start:    at("2026-09-02T01:00:00Z"),
			End:      at("2026-09-02T02:00:00Z"),
			TimeZone: "America/Los_Angeles",
			Repeat:   calendar.RepeatWeekly,
		})
		split, err := calendar.DeleteEventOccurrence(context.Background(), calendar.DeleteEventOccurrenceParams{
			Database:        database,
			ID:              evening.ID,
			Scope:           calendar.ScopeFollowing,
			OccurrenceStart: at("2026-09-16T01:00:00Z"),
		})
		if err != nil {
			t.Fatalf("evening DeleteEventOccurrence: %v", err)
		}
		if split.Series == nil || split.Series.RepeatUntil == nil || !split.Series.RepeatUntil.Equal(at("2026-09-14T00:00:00Z")) {
			t.Errorf("evening RepeatUntil = %v, want 2026-09-14", split.Series)
		}
	})

	t.Run("monthly on the 31st skips short months", func(t *testing.T) {
		database := dbtest.NewDB(t)
		series := create(t, database.Queries, calendar.EventInput{
			Title:    "Month end",
			Start:    at("2026-01-31T15:00:00Z"),
			End:      at("2026-01-31T16:00:00Z"),
			TimeZone: "UTC",
			Repeat:   calendar.RepeatMonthly,
		})

		for _, bad := range []string{"2026-02-28T15:00:00Z", "2026-03-03T15:00:00Z", "2026-04-30T15:00:00Z"} {
			_, err := calendar.DeleteEventOccurrence(context.Background(), calendar.DeleteEventOccurrenceParams{
				Database:        database,
				ID:              series.ID,
				Scope:           calendar.ScopeOne,
				OccurrenceStart: at(bad),
			})
			if !errors.Is(err, calendar.ErrInvalidEvent) {
				t.Errorf("monthly %s = %v, want ErrInvalidEvent", bad, err)
			}
		}

		res, err := calendar.DeleteEventOccurrence(context.Background(), calendar.DeleteEventOccurrenceParams{
			Database:        database,
			ID:              series.ID,
			Scope:           calendar.ScopeOne,
			OccurrenceStart: at("2026-03-31T15:00:00Z"),
		})
		if err != nil {
			t.Fatalf("monthly Mar 31 = %v", err)
		}
		if !sameTimes(res.Series.ExcludedStarts, []string{"2026-03-31T15:00:00Z"}) {
			t.Errorf("ExcludedStarts = %v", res.Series.ExcludedStarts)
		}
	})
}

func TestScopedOperationsValidationAndErrors(t *testing.T) {
	database := dbtest.NewDB(t)
	owner := makeUser(t, database.Queries)
	series := boundedWeeklySeries(t, database.Queries, owner, nil, "2026-09-08T15:00:00Z")

	badOccurrences := []struct {
		name  string
		scope string
		at    time.Time
	}{
		{"invalid scope", "yearly", at("2026-09-15T15:00:00Z")},
		{"missing occurrenceStart for one", calendar.ScopeOne, time.Time{}},
		{"missing occurrenceStart for following", calendar.ScopeFollowing, time.Time{}},
		{"wrong weekday", calendar.ScopeOne, at("2026-09-16T15:00:00Z")},
		{"wrong time of day", calendar.ScopeOne, at("2026-09-15T16:00:00Z")},
		{"before series start", calendar.ScopeOne, at("2026-08-25T15:00:00Z")},
		{"after repeatUntil", calendar.ScopeOne, at("2026-09-29T15:00:00Z")},
		{"already excluded", calendar.ScopeOne, at("2026-09-08T15:00:00Z")},
		{"sub-second precision", calendar.ScopeOne, at("2026-09-15T15:00:00Z").Add(500 * time.Millisecond)},
		{"non-occurrence with scope all", calendar.ScopeAll, at("2026-09-16T15:00:00Z")},
	}

	validUpdate := timed("Changed", "2026-09-15T15:00:00Z", "2026-09-15T16:00:00Z")
	for _, tt := range badOccurrences {
		t.Run("delete/"+tt.name, func(t *testing.T) {
			_, err := calendar.DeleteEventOccurrence(context.Background(), calendar.DeleteEventOccurrenceParams{
				Database: database, ID: series.ID, Scope: tt.scope, OccurrenceStart: tt.at,
			})
			if !errors.Is(err, calendar.ErrInvalidEvent) {
				t.Errorf("DeleteEventOccurrence = %v, want ErrInvalidEvent", err)
			}
		})
		t.Run("update/"+tt.name, func(t *testing.T) {
			_, err := calendar.UpdateEventOccurrence(context.Background(), calendar.UpdateEventOccurrenceParams{
				Database: database, ID: series.ID, Scope: tt.scope, OccurrenceStart: tt.at, Input: validUpdate,
			})
			if !errors.Is(err, calendar.ErrInvalidEvent) {
				t.Errorf("UpdateEventOccurrence = %v, want ErrInvalidEvent", err)
			}
		})
	}

	t.Run("missing event returns sql.ErrNoRows", func(t *testing.T) {
		if _, err := calendar.DeleteEventOccurrence(context.Background(), calendar.DeleteEventOccurrenceParams{
			Database: database, ID: 999999, Scope: calendar.ScopeAll,
		}); !errors.Is(err, sql.ErrNoRows) {
			t.Errorf("delete missing = %v, want sql.ErrNoRows", err)
		}
		if _, err := calendar.UpdateEventOccurrence(context.Background(), calendar.UpdateEventOccurrenceParams{
			Database: database, ID: 999999, Scope: calendar.ScopeAll, Input: validUpdate,
		}); !errors.Is(err, sql.ErrNoRows) {
			t.Errorf("update missing = %v, want sql.ErrNoRows", err)
		}
	})

	t.Run("transaction rolls back when created event is invalid", func(t *testing.T) {
		_, err := calendar.UpdateEventOccurrence(context.Background(), calendar.UpdateEventOccurrenceParams{
			Database:        database,
			ID:              series.ID,
			Scope:           calendar.ScopeOne,
			OccurrenceStart: at("2026-09-15T15:00:00Z"),
			Input:           timed("   ", "2026-09-15T15:00:00Z", "2026-09-15T16:00:00Z"),
		})
		if !errors.Is(err, calendar.ErrInvalidEvent) {
			t.Fatalf("update with blank title = %v, want ErrInvalidEvent", err)
		}
		after, err := calendar.GetEvent(context.Background(), calendar.GetEventParams{Queries: database.Queries, ID: series.ID})
		if err != nil {
			t.Fatalf("GetEvent: %v", err)
		}
		if !sameTimes(after.Event.ExcludedStarts, []string{"2026-09-08T15:00:00Z"}) {
			t.Errorf("series was modified despite rollback: excluded = %v", after.Event.ExcludedStarts)
		}
	})
}

func TestScopedOperationsMaxExcludedStarts(t *testing.T) {
	database := dbtest.NewDB(t)
	start := at("2026-01-01T10:00:00Z")
	excluded := make([]time.Time, calendar.MaxExcludedStarts)
	for i := range excluded {
		excluded[i] = start.AddDate(0, 0, i+1)
	}
	series := create(t, database.Queries, calendar.EventInput{
		Title:          "Daily",
		Start:          start,
		End:            start.Add(time.Hour),
		TimeZone:       "UTC",
		Repeat:         calendar.RepeatDaily,
		ExcludedStarts: excluded,
	})
	nextOccurrence := start.AddDate(0, 0, calendar.MaxExcludedStarts+1)

	_, err := calendar.DeleteEventOccurrence(context.Background(), calendar.DeleteEventOccurrenceParams{
		Database:        database,
		ID:              series.ID,
		Scope:           calendar.ScopeOne,
		OccurrenceStart: nextOccurrence,
	})
	if !errors.Is(err, calendar.ErrInvalidEvent) || !strings.Contains(err.Error(), "100") {
		t.Errorf("delete past MaxExcludedStarts = %v, want ErrInvalidEvent naming 100", err)
	}

	_, err = calendar.UpdateEventOccurrence(context.Background(), calendar.UpdateEventOccurrenceParams{
		Database:        database,
		ID:              series.ID,
		Scope:           calendar.ScopeOne,
		OccurrenceStart: nextOccurrence,
		Input:           timed("Changed", nextOccurrence.Format(time.RFC3339), nextOccurrence.Add(time.Hour).Format(time.RFC3339)),
	})
	if !errors.Is(err, calendar.ErrInvalidEvent) || !strings.Contains(err.Error(), "100") {
		t.Errorf("update past MaxExcludedStarts = %v, want ErrInvalidEvent naming 100", err)
	}
}
