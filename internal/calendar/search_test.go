package calendar

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/authutil"
)

func TestSearchEventsMatchesFieldsCaseInsensitive(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	ann := testkit.CreateUser(t, database, "ann")
	base := time.Date(2026, 12, 16, 10, 0, 0, 0, time.UTC)

	inputs := []EventInput{
		{Title: "Eye Appointment", Location: "Downtown Clinic", Notes: "Bring glasses", Start: base, End: base.Add(time.Hour)},
		{Title: "Boiler Service", Location: "Basement", Notes: "Check pressure valve", Start: base.Add(24 * time.Hour), End: base.Add(25 * time.Hour)},
		{Title: "50% Off Book Sale", Location: "Library", Notes: "Paper_backs & hardcovers", Start: base.Add(48 * time.Hour), End: base.Add(49 * time.Hour)},
		{Title: "500 Miles Road Trip", Location: "Highway", Notes: "Pack snacks", Start: base.Add(72 * time.Hour), End: base.Add(73 * time.Hour)},
	}
	for _, in := range inputs {
		if _, err := CreateEvent(ctx, CreateEventParams{Queries: database.Queries, Input: in, CreatedBy: ann.ID}); err != nil {
			t.Fatal(err)
		}
	}

	cases := []struct {
		name  string
		query string
		want  []string
	}{
		{"title ignoring case", "EYE", []string{"Eye Appointment"}},
		{"location ignoring case", "downtown", []string{"Eye Appointment"}},
		{"notes ignoring case", "PRESSURE VALVE", []string{"Boiler Service"}},
		{"trimmed whitespace", "  boiler  ", []string{"Boiler Service"}},
		{"literal percent wildcard", "50%", []string{"50% Off Book Sale"}},
		{"literal underscore wildcard", "paper_backs", []string{"50% Off Book Sale"}},
		{"no match", "dentist", nil},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			res, err := SearchEvents(ctx, SearchEventsParams{
				Queries: database.Queries,
				Query:   tc.query,
				Now:     base,
			})
			if err != nil {
				t.Fatalf("SearchEvents(%q) error = %v", tc.query, err)
			}
			if len(res.Results) != len(tc.want) {
				t.Fatalf("SearchEvents(%q) got %d results, want %d", tc.query, len(res.Results), len(tc.want))
			}
			for i, wantTitle := range tc.want {
				if res.Results[i].Event.Title != wantTitle {
					t.Errorf("result[%d].Title = %q, want %q", i, res.Results[i].Event.Title, wantTitle)
				}
			}
		})
	}
}

func TestSearchEventsValidation(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)

	for _, bad := range []string{"", "   ", "a", " a ", "日"} {
		_, err := SearchEvents(ctx, SearchEventsParams{
			Queries: database.Queries,
			Query:   bad,
		})
		if !errors.Is(err, ErrInvalidSearchQuery) {
			t.Errorf("SearchEvents(%q) error = %v, want ErrInvalidSearchQuery", bad, err)
		}
	}

	for _, ok := range []string{"ab", " ab ", "日本"} {
		if _, err := SearchEvents(ctx, SearchEventsParams{
			Queries: database.Queries,
			Query:   ok,
		}); err != nil {
			t.Errorf("SearchEvents(%q) error = %v, want nil", ok, err)
		}
	}
}

func TestSearchEventsCap(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	ann := testkit.CreateUser(t, database, "ann")
	now := time.Date(2026, 12, 16, 10, 0, 0, 0, time.UTC)

	// Add an active repeating event from years ago and 60 one-off events.
	oldSeriesStart := time.Date(2020, 1, 1, 9, 0, 0, 0, time.UTC)
	if _, err := CreateEvent(ctx, CreateEventParams{
		Queries: database.Queries,
		Input: EventInput{
			Title:  "Weekly Checkup",
			Start:  oldSeriesStart,
			End:    oldSeriesStart.Add(time.Hour),
			Repeat: RepeatWeekly,
		},
		CreatedBy: ann.ID,
	}); err != nil {
		t.Fatal(err)
	}
	for i := range 60 {
		start := now.AddDate(0, 0, i-30)
		if _, err := CreateEvent(ctx, CreateEventParams{
			Queries: database.Queries,
			Input: EventInput{
				Title: fmt.Sprintf("Checkup #%02d", i),
				Start: start,
				End:   start.Add(time.Hour),
			},
			CreatedBy: ann.ID,
		}); err != nil {
			t.Fatal(err)
		}
	}

	res, err := SearchEvents(ctx, SearchEventsParams{
		Queries: database.Queries,
		Query:   "checkup",
		Now:     now,
	})
	if err != nil {
		t.Fatalf("SearchEvents error = %v", err)
	}
	if len(res.Results) != MaxSearchResults {
		t.Fatalf("got %d results, want cap %d", len(res.Results), MaxSearchResults)
	}
	foundSeries := false
	for _, r := range res.Results {
		if r.Event.Title == "Weekly Checkup" {
			foundSeries = true
			if r.NextOccurrence == nil || r.PreviousOccurrence == nil {
				t.Errorf("active series missing bounds: next=%v prev=%v", r.NextOccurrence, r.PreviousOccurrence)
			}
		}
	}
	if !foundSeries {
		t.Error("active repeating series was dropped by the 50-result cap")
	}
}

func TestSearchEventsRepeatingOccurrences(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	ann := testkit.CreateUser(t, database, "ann")
	now := time.Date(2026, 3, 15, 12, 0, 0, 0, time.UTC)

	mustTime := func(s string) time.Time {
		t.Helper()
		parsed, err := time.Parse(time.RFC3339, s)
		if err != nil {
			t.Fatal(err)
		}
		return parsed
	}
	ptrTime := func(s string) *time.Time {
		v := mustTime(s)
		return &v
	}

	// 1. One-off event -> both occurrences nil.
	oneOff, err := CreateEvent(ctx, CreateEventParams{
		Queries: database.Queries,
		Input: EventInput{
			Title: "Needle one-off",
			Start: mustTime("2026-03-20T10:00:00Z"),
			End:   mustTime("2026-03-20T11:00:00Z"),
		},
		CreatedBy: ann.ID,
	})
	if err != nil {
		t.Fatal(err)
	}

	// 2. Daily series started in 2020 in America/New_York across DST (March 8, 2026 is spring-forward).
	// 9 AM New York on Jan 1 2020 (EST, UTC-5) = 14:00Z. On Mar 15 2026 (EDT, UTC-4) = 13:00Z.
	// At now = 2026-03-15T12:00:00Z, next = 2026-03-15T13:00:00Z, prev = 2026-03-14T13:00:00Z.
	dailyNY, err := CreateEvent(ctx, CreateEventParams{
		Queries: database.Queries,
		Input: EventInput{
			Title:    "Needle daily-ny",
			Start:    mustTime("2020-01-01T14:00:00Z"),
			End:      mustTime("2020-01-01T15:00:00Z"),
			TimeZone: "America/New_York",
			Repeat:   RepeatDaily,
		},
		CreatedBy: ann.ID,
	})
	if err != nil {
		t.Fatal(err)
	}

	// 3. Weekly series with excluded occurrences right around now.
	// Sundays at 10:00Z starting 2026-03-01: Mar 1, Mar 8 (excluded), Mar 15 (excluded), Mar 22.
	// At now = 2026-03-15T12:00:00Z, prev = Mar 1 (since Mar 8 and Mar 15 are excluded), next = Mar 22.
	weeklyExcluded, err := CreateEvent(ctx, CreateEventParams{
		Queries: database.Queries,
		Input: EventInput{
			Title:  "Needle weekly-excluded",
			Start:  mustTime("2026-03-01T10:00:00Z"),
			End:    mustTime("2026-03-01T11:00:00Z"),
			Repeat: RepeatWeekly,
			ExcludedStarts: []time.Time{
				mustTime("2026-03-08T10:00:00Z"),
				mustTime("2026-03-15T10:00:00Z"),
			},
		},
		CreatedBy: ann.ID,
	})
	if err != nil {
		t.Fatal(err)
	}

	// 4. Old finished series (2020-01-01 through 2020-01-15, daily).
	finishedSeries, err := CreateEvent(ctx, CreateEventParams{
		Queries: database.Queries,
		Input: EventInput{
			Title:       "Needle finished",
			Start:       mustTime("2020-01-01T09:00:00Z"),
			End:         mustTime("2020-01-01T10:00:00Z"),
			Repeat:      RepeatDaily,
			RepeatUntil: ptrTime("2020-01-15T00:00:00Z"),
		},
		CreatedBy: ann.ID,
	})
	if err != nil {
		t.Fatal(err)
	}

	// 5. Future series (starts 2026-04-01).
	futureSeries, err := CreateEvent(ctx, CreateEventParams{
		Queries: database.Queries,
		Input: EventInput{
			Title:  "Needle future",
			Start:  mustTime("2026-04-01T09:00:00Z"),
			End:    mustTime("2026-04-01T10:00:00Z"),
			Repeat: RepeatWeekly,
		},
		CreatedBy: ann.ID,
	})
	if err != nil {
		t.Fatal(err)
	}

	// 6. Monthly on the 31st: Jan 31, (skip Feb), Mar 31.
	monthly31, err := CreateEvent(ctx, CreateEventParams{
		Queries: database.Queries,
		Input: EventInput{
			Title:  "Needle monthly-31",
			Start:  mustTime("2026-01-31T08:00:00Z"),
			End:    mustTime("2026-01-31T09:00:00Z"),
			Repeat: RepeatMonthly,
		},
		CreatedBy: ann.ID,
	})
	if err != nil {
		t.Fatal(err)
	}

	// 7. All-day daily series in UTC: at now = 2026-03-15T12:00:00Z, today (Mar 15) is next, Mar 14 is previous.
	allDayDaily, err := CreateEvent(ctx, CreateEventParams{
		Queries: database.Queries,
		Input: EventInput{
			Title:  "Needle all-day daily",
			Start:  mustTime("2026-03-10T00:00:00Z"),
			End:    mustTime("2026-03-11T00:00:00Z"),
			AllDay: true,
			Repeat: RepeatDaily,
		},
		CreatedBy: ann.ID,
	})
	if err != nil {
		t.Fatal(err)
	}

	// 8. Series whose only occurrences are all excluded -> both nil.
	allExcluded, err := CreateEvent(ctx, CreateEventParams{
		Queries: database.Queries,
		Input: EventInput{
			Title:       "Needle all-excluded",
			Start:       mustTime("2026-03-14T10:00:00Z"),
			End:         mustTime("2026-03-14T11:00:00Z"),
			Repeat:      RepeatDaily,
			RepeatUntil: ptrTime("2026-03-15T00:00:00Z"),
			ExcludedStarts: []time.Time{
				mustTime("2026-03-14T10:00:00Z"),
				mustTime("2026-03-15T10:00:00Z"),
			},
		},
		CreatedBy: ann.ID,
	})
	if err != nil {
		t.Fatal(err)
	}

	res, err := SearchEvents(ctx, SearchEventsParams{
		Queries: database.Queries,
		Query:   "needle",
		Now:     now,
	})
	if err != nil {
		t.Fatalf("SearchEvents error = %v", err)
	}

	byID := make(map[int64]SearchResult, len(res.Results))
	for _, r := range res.Results {
		byID[r.Event.ID] = r
	}

	check := func(name string, id int64, wantNext, wantPrev string) {
		t.Helper()
		got, ok := byID[id]
		if !ok {
			t.Fatalf("%s (id=%d) missing from search results", name, id)
		}
		gotNext := ""
		if got.NextOccurrence != nil {
			gotNext = got.NextOccurrence.UTC().Format(time.RFC3339)
		}
		gotPrev := ""
		if got.PreviousOccurrence != nil {
			gotPrev = got.PreviousOccurrence.UTC().Format(time.RFC3339)
		}
		if gotNext != wantNext || gotPrev != wantPrev {
			t.Errorf("%s: got next=%q prev=%q, want next=%q prev=%q", name, gotNext, gotPrev, wantNext, wantPrev)
		}
	}

	check("one-off", oneOff.Event.ID, "", "")
	check("daily-ny DST", dailyNY.Event.ID, "2026-03-15T13:00:00Z", "2026-03-14T13:00:00Z")
	check("weekly excluded", weeklyExcluded.Event.ID, "2026-03-22T10:00:00Z", "2026-03-01T10:00:00Z")
	check("finished series", finishedSeries.Event.ID, "", "2020-01-15T09:00:00Z")
	check("future series", futureSeries.Event.ID, "2026-04-01T09:00:00Z", "")
	check("monthly 31st", monthly31.Event.ID, "2026-03-31T08:00:00Z", "2026-01-31T08:00:00Z")
	check("all-day daily", allDayDaily.Event.ID, "2026-03-15T00:00:00Z", "2026-03-14T00:00:00Z")
	check("all excluded", allExcluded.Event.ID, "", "")
}

func TestSearchEventsHTTP(t *testing.T) {
	engine, _ := newCalendarEngine(t)

	// Create a repeating event that started 14 days ago so both next and previous exist relative to time.Now().
	start := time.Now().UTC().AddDate(0, 0, -14).Truncate(time.Hour)
	body := fmt.Sprintf(
		`{"title":"Piano Lesson","location":"Studio B","notes":"Practice scales","start":%q,"end":%q,"repeat":"weekly"}`,
		start.Format(time.RFC3339),
		start.Add(time.Hour).Format(time.RFC3339),
	)
	if w := do(engine, http.MethodPost, "/api/v0/calendar/events", body); w.Code != http.StatusCreated {
		t.Fatalf("create = %d %s, want 201", w.Code, w.Body.String())
	}

	// Blank and 1-character queries are 400.
	for _, path := range []string{
		"/api/v0/calendar/events/search",
		"/api/v0/calendar/events/search?q=",
		"/api/v0/calendar/events/search?q=+++",
		"/api/v0/calendar/events/search?q=p",
	} {
		if w := do(engine, http.MethodGet, path, ""); w.Code != http.StatusBadRequest {
			t.Errorf("GET %s = %d %s, want 400", path, w.Code, w.Body.String())
		}
	}

	// Search by notes returns the event with both nextOccurrence and previousOccurrence.
	w := do(engine, http.MethodGet, "/api/v0/calendar/events/search?q=scales", "")
	if w.Code != http.StatusOK {
		t.Fatalf("search = %d %s, want 200", w.Code, w.Body.String())
	}
	got := decode[SearchResultsJSON](t, w)
	if len(got.Results) != 1 {
		t.Fatalf("got %d results, want 1", len(got.Results))
	}
	if got.Results[0].Event.Title != "Piano Lesson" {
		t.Errorf("title = %q, want Piano Lesson", got.Results[0].Event.Title)
	}
	if got.Results[0].NextOccurrence == nil || got.Results[0].PreviousOccurrence == nil {
		t.Errorf("want both nextOccurrence and previousOccurrence, got %+v", got.Results[0])
	}

	// No match returns [] (never JSON null).
	w = do(engine, http.MethodGet, "/api/v0/calendar/events/search?q=nonexistent", "")
	if w.Code != http.StatusOK {
		t.Fatalf("empty search = %d %s, want 200", w.Code, w.Body.String())
	}
	var raw map[string]json.RawMessage
	if err := json.Unmarshal(w.Body.Bytes(), &raw); err != nil {
		t.Fatal(err)
	}
	if strings.TrimSpace(string(raw["results"])) != "[]" {
		t.Errorf("empty results JSON = %s, want []", string(raw["results"]))
	}
}

func TestSearchEventsRejectsDisplaySession(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	ann, _ := testkit.CreateAdmin(t, database, "ann", "ann-password", nil)
	display, err := authutil.NewDisplaySession(ctx, database.Queries, ann.ID)
	if err != nil {
		t.Fatal(err)
	}
	engine := testkit.NewAuthEngine(t, middleware.Config{Database: database}, NewRouter(Deps{Database: database}))
	if w := testkit.DoBearer(engine, http.MethodGet, "/api/v0/calendar/events/search?q=dentist", display, nil); w.Code != http.StatusForbidden {
		t.Fatalf("display search = %d %s, want 403", w.Code, w.Body.String())
	}
}
