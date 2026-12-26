package calendar

import (
	"bytes"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/gin-gonic/gin"
)

// newCalendarEngine serves the calendar router to a signed-in member, "member",
// who is not an admin, and returns the bus the handlers publish to.
func newCalendarEngine(t *testing.T) (*gin.Engine, <-chan eventbus.Event) {
	t.Helper()
	bus, events := testkit.NewEventBus(t)
	database := dbtest.NewDB(t)
	member := testkit.CreateUser(t, database, "member")
	engine := testkit.NewTestEngine(
		testkit.WithPrincipal(accessutil.Principal{UserID: member.ID}),
		testkit.WithSession("", "tok"),
		testkit.WithRouter(NewRouter(Deps{Database: database, EventBus: bus})),
	)
	return engine, events
}

func do(engine *gin.Engine, method, path, body string) *httptest.ResponseRecorder {
	return testkit.DoJSON(engine, method, path, body)
}

func decode[T any](t *testing.T, w *httptest.ResponseRecorder) T {
	t.Helper()
	return testkit.DecodeJSON[T](t, w)
}

// heard reports whether the bus carried a calendar change for id.
func heard(events <-chan eventbus.Event, id int64) bool {
	select {
	case e := <-events:
		return e.Kind == eventbus.EventCalendarChanged && e.Data == id
	default:
		return false
	}
}

const vet = `{"title":"Vet","location":"Riverside","start":"2026-09-29T16:00:00-07:00","end":"2026-09-29T16:45:00-07:00",
"timeZone":"America/Los_Angeles","repeat":"weekly","reminderMinutes":30,"colorIndex":2}`

func TestEventRoundTrip(t *testing.T) {
	engine, events := newCalendarEngine(t)

	w := do(engine, http.MethodPost, "/api/v1/calendar/events", vet)
	if w.Code != http.StatusCreated {
		t.Fatalf("create = %d %s, want 201", w.Code, w.Body.String())
	}
	created := decode[EventJSON](t, w)
	if created.Start != "2026-09-29T23:00:00Z" || created.End != "2026-09-29T23:45:00Z" {
		t.Errorf("times = %s..%s, want them in UTC", created.Start, created.End)
	}
	if !created.Mine || created.Owner != "member" {
		t.Errorf("owner = %q mine = %v, want the caller's own event", created.Owner, created.Mine)
	}
	if created.Repeat != "weekly" || created.ReminderMinutes == nil || *created.ReminderMinutes != 30 || !colorIs(created.ColorIndex, 2) {
		t.Errorf("created = %+v, want the request's fields", created)
	}
	if !heard(events, created.ID) {
		t.Error("create published no calendar change")
	}

	w = do(engine, http.MethodGet, "/api/v1/calendar/events?from=2026-10-05T00:00:00Z&to=2026-10-12T00:00:00Z", "")
	if w.Code != http.StatusOK {
		t.Fatalf("list = %d %s, want 200", w.Code, w.Body.String())
	}
	if list := decode[EventListJSON](t, w); len(list.Events) != 1 || list.Events[0].ID != created.ID {
		t.Errorf("a later week lists %+v, want the weekly series", list.Events)
	}

	path := fmt.Sprintf("/api/v1/calendar/events/%d", created.ID)
	w = do(engine, http.MethodPut, path, `{"title":"Vet visit","start":"2026-09-30T16:00:00Z","end":"2026-09-30T17:00:00Z"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("update = %d %s, want 200", w.Code, w.Body.String())
	}
	updated := decode[EventJSON](t, w)
	if updated.Title != "Vet visit" || updated.Repeat != "none" || updated.ReminderMinutes != nil {
		t.Errorf("updated = %+v, want every field replaced", updated)
	}
	if !heard(events, created.ID) {
		t.Error("update published no calendar change")
	}

	if w = do(engine, http.MethodGet, path, ""); w.Code != http.StatusOK || decode[EventJSON](t, w).Title != "Vet visit" {
		t.Errorf("get = %d %s, want the updated event", w.Code, w.Body.String())
	}

	if w = do(engine, http.MethodDelete, path, ""); w.Code != http.StatusNoContent {
		t.Fatalf("delete = %d %s, want 204", w.Code, w.Body.String())
	}
	if !heard(events, created.ID) {
		t.Error("delete published no calendar change")
	}
	for _, method := range []string{http.MethodGet, http.MethodDelete} {
		if w = do(engine, method, path, ""); w.Code != http.StatusNotFound {
			t.Errorf("%s after delete = %d, want 404", method, w.Code)
		}
	}
}

func TestEventRequestErrors(t *testing.T) {
	engine, events := newCalendarEngine(t)
	const timed = `"title":"x","start":"2026-09-29T12:00:00Z","end":"2026-09-29T13:00:00Z"`
	const allDay = `"title":"x","start":"2026-09-29T00:00:00Z","end":"2026-09-30T00:00:00Z","allDay":true`
	tests := []struct {
		name, method, path, body string
		want                     int
	}{
		{"list without a range", http.MethodGet, "/api/v1/calendar/events", "", http.StatusBadRequest},
		{"list with a bad from", http.MethodGet, "/api/v1/calendar/events?from=monday&to=2026-10-01T00:00:00Z", "", http.StatusBadRequest},
		{"list reversed", http.MethodGet, "/api/v1/calendar/events?from=2026-10-01T00:00:00Z&to=2026-09-01T00:00:00Z", "", http.StatusBadRequest},
		{"create without times", http.MethodPost, "/api/v1/calendar/events", `{"title":"x"}`, http.StatusBadRequest},
		{"create with a bad time", http.MethodPost, "/api/v1/calendar/events", `{"title":"x","start":"noon","end":"2026-09-29T13:00:00Z"}`, http.StatusBadRequest},
		{"create without a title", http.MethodPost, "/api/v1/calendar/events", `{"start":"2026-09-29T12:00:00Z","end":"2026-09-29T13:00:00Z"}`, http.StatusBadRequest},
		{"create backwards", http.MethodPost, "/api/v1/calendar/events", `{"title":"x","start":"2026-09-29T13:00:00Z","end":"2026-09-29T12:00:00Z"}`, http.StatusBadRequest},
		{"get a non-number", http.MethodGet, "/api/v1/calendar/events/abc", "", http.StatusBadRequest},
		{"get a missing event", http.MethodGet, "/api/v1/calendar/events/99", "", http.StatusNotFound},
		{"update a missing event", http.MethodPut, "/api/v1/calendar/events/99", `{"title":"x","start":"2026-09-29T12:00:00Z","end":"2026-09-29T13:00:00Z"}`, http.StatusNotFound},
		{"delete a non-number", http.MethodDelete, "/api/v1/calendar/events/abc", "", http.StatusBadRequest},
		// Out-of-range colors and reminders are a 400 from the app's rules,
		// never a 500 from the schema's CHECKs (#2536).
		{"create a negative color", http.MethodPost, "/api/v1/calendar/events", `{` + timed + `,"colorIndex":-1}`, http.StatusBadRequest},
		{"create a color past the last", http.MethodPost, "/api/v1/calendar/events", `{` + timed + `,"colorIndex":6}`, http.StatusBadRequest},
		{"create a timed reminder after the start", http.MethodPost, "/api/v1/calendar/events", `{` + timed + `,"reminderMinutes":-1}`, http.StatusBadRequest},
		{"create a reminder past a week", http.MethodPost, "/api/v1/calendar/events", `{` + timed + `,"reminderMinutes":10081}`, http.StatusBadRequest},
		{"create an all-day reminder past its day", http.MethodPost, "/api/v1/calendar/events", `{` + allDay + `,"reminderMinutes":-1440}`, http.StatusBadRequest},
		{"create in an unknown time zone", http.MethodPost, "/api/v1/calendar/events", `{` + timed + `,"timeZone":"Not/AZone"}`, http.StatusBadRequest},
		{"update to an unknown time zone", http.MethodPut, "/api/v1/calendar/events/99", `{` + timed + `,"timeZone":"Not/AZone"}`, http.StatusBadRequest},
		{"update to a color past the last", http.MethodPut, "/api/v1/calendar/events/99", `{` + timed + `,"colorIndex":99}`, http.StatusBadRequest},
		{"update to a reminder past a week", http.MethodPut, "/api/v1/calendar/events/99", `{` + timed + `,"reminderMinutes":999999}`, http.StatusBadRequest},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if w := do(engine, tt.method, tt.path, tt.body); w.Code != tt.want {
				t.Errorf("%s %s = %d %s, want %d", tt.method, tt.path, w.Code, w.Body.String(), tt.want)
			}
		})
	}
	select {
	case e := <-events:
		t.Errorf("a failed request published %+v", e)
	default:
	}
}

// TestEventBindErrors checks a body that cannot be read says why, rather than
// always blaming missing times (#2537).
func TestEventBindErrors(t *testing.T) {
	engine, _ := newCalendarEngine(t)
	const times = `"title":"x","start":"2026-09-29T12:00:00Z","end":"2026-09-29T13:00:00Z"`
	tests := []struct{ name, body, want string }{
		{"a string color", `{` + times + `,"colorIndex":"2"}`, "colorIndex must be a whole number"},
		{"a fractional color", `{` + times + `,"colorIndex":2.5}`, "colorIndex must be a whole number"},
		{"a boolean color", `{` + times + `,"colorIndex":true}`, "colorIndex must be a whole number"},
		{"a fractional reminder", `{` + times + `,"reminderMinutes":30.7}`, "reminderMinutes must be a whole number"},
		{"a string all-day flag", `{` + times + `,"allDay":"true"}`, "allDay must be true or false"},
		{"a numeric title", `{"title":7,"start":"2026-09-29T12:00:00Z","end":"2026-09-29T13:00:00Z"}`, "title must be a string"},
		{"not JSON", `{"title":`, "the body must be a JSON event"},
		{"no end", `{"title":"x","start":"2026-09-29T12:00:00Z"}`, "start and end are required"},
	}
	for _, tt := range tests {
		for _, method := range []string{http.MethodPost, http.MethodPut} {
			t.Run(method+" "+tt.name, func(t *testing.T) {
				path := "/api/v1/calendar/events"
				if method == http.MethodPut {
					path += "/1"
				}
				w := do(engine, method, path, tt.body)
				if w.Code != http.StatusBadRequest {
					t.Fatalf("%s = %d %s, want 400", method, w.Code, w.Body.String())
				}
				if got := decode[map[string]any](t, w)["error"]; got != tt.want {
					t.Errorf("error = %q, want %q", got, tt.want)
				}
			})
		}
	}
}

func TestEventOwnerFields(t *testing.T) {
	database := dbtest.NewDB(t)
	maya := testkit.CreateUser(t, database, "maya")
	sam := testkit.CreateUser(t, database, "sam")
	engineAs := func(id int64) *gin.Engine {
		return testkit.NewTestEngine(
			testkit.WithPrincipal(accessutil.Principal{UserID: id}),
			testkit.WithRouter(NewRouter(Deps{Database: database})),
		)
	}

	if w := do(engineAs(maya.ID), http.MethodPost, "/api/v1/calendar/events", vet); w.Code != http.StatusCreated {
		t.Fatalf("create = %d %s", w.Code, w.Body.String())
	}
	list := "/api/v1/calendar/events?from=2026-09-29T00:00:00Z&to=2026-09-30T12:00:00Z"
	for _, tt := range []struct {
		as   int64
		mine bool
	}{{maya.ID, true}, {sam.ID, false}} {
		events := decode[EventListJSON](t, do(engineAs(tt.as), http.MethodGet, list, "")).Events
		if len(events) != 1 || events[0].Owner != "maya" || events[0].Mine != tt.mine {
			t.Errorf("as %d: events = %+v, want maya's event with mine=%v", tt.as, events, tt.mine)
		}
	}
}

// TestEventRepeatUntil checks a series can end on a date, is not listed after
// it, and a client that never sends the field still gets one that repeats
// forever (#2524, #2535).
func TestEventRepeatUntil(t *testing.T) {
	engine, _ := newCalendarEngine(t)
	const walk = `"title":"Walk","start":"2026-10-01T02:00:00Z","end":"2026-10-01T02:30:00Z","repeat":"daily"`

	w := do(engine, http.MethodPost, "/api/v1/calendar/events", `{`+walk+`,"repeatUntil":"2026-10-31T00:00:00Z"}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("create = %d %s, want 201", w.Code, w.Body.String())
	}
	ending := decode[EventJSON](t, w)
	if ending.RepeatUntil == nil || *ending.RepeatUntil != "2026-10-31T00:00:00Z" {
		t.Errorf("repeatUntil = %v, want 2026-10-31T00:00:00Z", ending.RepeatUntil)
	}

	w = do(engine, http.MethodPost, "/api/v1/calendar/events", `{`+walk+`}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("create without an end = %d %s, want 201", w.Code, w.Body.String())
	}
	forever := decode[EventJSON](t, w)
	if forever.RepeatUntil != nil {
		t.Errorf("repeatUntil = %v, want null when the client sends none", *forever.RepeatUntil)
	}
	if !bytes.Contains(w.Body.Bytes(), []byte(`"repeatUntil":null`)) {
		t.Errorf("body %s, want repeatUntil sent as null", w.Body.String())
	}

	ids := func(from, to string) map[int64]bool {
		t.Helper()
		w := do(engine, http.MethodGet, "/api/v1/calendar/events?from="+from+"&to="+to, "")
		if w.Code != http.StatusOK {
			t.Fatalf("list = %d %s, want 200", w.Code, w.Body.String())
		}
		got := map[int64]bool{}
		for _, e := range decode[EventListJSON](t, w).Events {
			got[e.ID] = true
		}
		return got
	}
	if got := ids("2026-10-12T00:00:00Z", "2026-10-19T00:00:00Z"); !got[ending.ID] || !got[forever.ID] {
		t.Errorf("a week before the end lists %v, want both series", got)
	}
	if got := ids("2099-01-05T00:00:00Z", "2099-01-12T00:00:00Z"); got[ending.ID] || !got[forever.ID] {
		t.Errorf("a week in 2099 lists %v, want only the series with no end", got)
	}

	for name, body := range map[string]string{
		"a malformed end":     `{` + walk + `,"repeatUntil":"halloween"}`,
		"an end with a time":  `{` + walk + `,"repeatUntil":"2026-10-31T09:00:00Z"}`,
		"an end before start": `{` + walk + `,"repeatUntil":"2026-09-01T00:00:00Z"}`,
	} {
		w := do(engine, http.MethodPost, "/api/v1/calendar/events", body)
		if w.Code != http.StatusBadRequest {
			t.Errorf("%s = %d %s, want 400", name, w.Code, w.Body.String())
			continue
		}
		if msg, _ := decode[map[string]any](t, w)["error"].(string); !strings.Contains(msg, "repeat") {
			t.Errorf("%s: error = %q, want it to name the repeat's end", name, msg)
		}
	}

	path := fmt.Sprintf("/api/v1/calendar/events/%d", ending.ID)
	if w = do(engine, http.MethodPut, path, `{`+walk+`,"repeatUntil":null}`); w.Code != http.StatusOK || decode[EventJSON](t, w).RepeatUntil != nil {
		t.Errorf("update to no end = %d %s, want 200 and no end", w.Code, w.Body.String())
	}
}

// TestMoveOccurrence checks the three move scopes and that a skipped start
// round-trips on the series (#3215).
func TestMoveOccurrence(t *testing.T) {
	engine, events := newCalendarEngine(t)
	const practice = `{"title":"Practice","notes":"bring a ball","location":"Park","start":"2026-09-01T15:00:00Z","end":"2026-09-01T16:00:00Z","timeZone":"UTC","repeat":"weekly","repeatUntil":"2026-10-31T00:00:00Z","excludedStarts":["2026-09-15T15:00:00Z"],"reminderMinutes":15,"colorIndex":3}`

	w := do(engine, http.MethodPost, "/api/v1/calendar/events", practice)
	if w.Code != http.StatusCreated {
		t.Fatalf("create = %d %s, want 201", w.Code, w.Body.String())
	}
	series := decode[EventJSON](t, w)
	if len(series.ExcludedStarts) != 1 || series.ExcludedStarts[0] != "2026-09-15T15:00:00Z" {
		t.Fatalf("excludedStarts = %v, want the skipped September start", series.ExcludedStarts)
	}
	if !heard(events, series.ID) {
		t.Fatal("create published no calendar change")
	}

	move := fmt.Sprintf("/api/v1/calendar/events/%d/move", series.ID)
	w = do(engine, http.MethodPost, move, `{"scope":"one","occurrenceStart":"2026-10-13T15:00:00Z","start":"2026-10-14T16:00:00Z","end":"2026-10-14T17:30:00Z"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("move one = %d %s, want 200", w.Code, w.Body.String())
	}
	one := decode[MoveJSON](t, w)
	if one.Series.Start != series.Start || one.Series.RepeatUntil == nil || *one.Series.RepeatUntil != "2026-10-31T00:00:00Z" {
		t.Errorf("series after one = %+v, want the original times and end date", one.Series)
	}
	if got := one.Series.ExcludedStarts; len(got) != 2 || got[0] != "2026-09-15T15:00:00Z" || got[1] != "2026-10-13T15:00:00Z" {
		t.Errorf("excludedStarts = %v, want September 15 and October 13", got)
	}
	if one.Created == nil || one.Created.Repeat != "none" || one.Created.Start != "2026-10-14T16:00:00Z" || one.Created.End != "2026-10-14T17:30:00Z" {
		t.Fatalf("created = %+v, want a one-off on October 14", one.Created)
	}
	if one.Created.Title != "Practice" || one.Created.Notes != "bring a ball" || one.Created.Location != "Park" || one.Created.Owner != "member" || !one.Created.Mine || !colorIs(one.Created.ColorIndex, 3) {
		t.Errorf("one-off = %+v, want the series' fields and its owner", one.Created)
	}
	if one.Created.ReminderMinutes == nil || *one.Created.ReminderMinutes != 15 {
		t.Errorf("one-off reminder = %v, want 15", one.Created.ReminderMinutes)
	}
	if !heard(events, series.ID) {
		t.Error("move one published no calendar change")
	}

	w = do(engine, http.MethodPost, "/api/v1/calendar/events", practice)
	if w.Code != http.StatusCreated {
		t.Fatalf("second create = %d %s, want 201", w.Code, w.Body.String())
	}
	again := decode[EventJSON](t, w)
	heard(events, again.ID)
	follow := fmt.Sprintf("/api/v1/calendar/events/%d/move", again.ID)
	w = do(engine, http.MethodPost, follow, `{"scope":"following","occurrenceStart":"2026-10-13T15:00:00Z","start":"2026-10-14T16:00:00Z","end":"2026-10-14T17:00:00Z"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("move following = %d %s, want 200", w.Code, w.Body.String())
	}
	split := decode[MoveJSON](t, w)
	if split.Series.RepeatUntil == nil || *split.Series.RepeatUntil != "2026-10-12T00:00:00Z" {
		t.Errorf("original until = %v, want the day before October 13", split.Series.RepeatUntil)
	}
	if len(split.Series.ExcludedStarts) != 1 || split.Series.ExcludedStarts[0] != "2026-09-15T15:00:00Z" {
		t.Errorf("original exclusions = %v, want only September 15", split.Series.ExcludedStarts)
	}
	if split.Created == nil || split.Created.Repeat != "weekly" || split.Created.Start != "2026-10-14T16:00:00Z" || split.Created.Owner != "member" {
		t.Fatalf("new series = %+v, want a weekly series owned by the original owner", split.Created)
	}
	if split.Created.RepeatUntil == nil || *split.Created.RepeatUntil != "2026-10-31T00:00:00Z" {
		t.Errorf("new until = %v, want the original end date", split.Created.RepeatUntil)
	}
	if !heard(events, again.ID) {
		t.Error("move following published no calendar change")
	}

	w = do(engine, http.MethodPost, follow, `{"scope":"all","occurrenceStart":"2026-09-01T15:00:00Z","start":"2026-09-02T16:00:00Z","end":"2026-09-02T17:00:00Z"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("move all = %d %s, want 200", w.Code, w.Body.String())
	}
	all := decode[MoveJSON](t, w)
	if all.Created != nil || all.Series.Start != "2026-09-02T16:00:00Z" || all.Series.End != "2026-09-02T17:00:00Z" {
		t.Errorf("move all = %+v, want the series shifted and nothing created", all)
	}

	solo := do(engine, http.MethodPost, "/api/v1/calendar/events", `{"title":"Dentist","start":"2026-10-02T15:00:00Z","end":"2026-10-02T16:00:00Z"}`)
	if solo.Code != http.StatusCreated {
		t.Fatalf("one-off create = %d %s, want 201", solo.Code, solo.Body.String())
	}
	dentist := decode[EventJSON](t, solo)
	heard(events, dentist.ID)
	w = do(engine, http.MethodPost, fmt.Sprintf("/api/v1/calendar/events/%d/move", dentist.ID), `{"scope":"one","occurrenceStart":"2026-10-02T15:00:00Z","start":"2026-10-03T15:00:00Z","end":"2026-10-03T16:00:00Z"}`)
	if w.Code != http.StatusBadRequest {
		t.Errorf("move one of a one-off = %d %s, want 400", w.Code, w.Body.String())
	}
	w = do(engine, http.MethodPost, "/api/v1/calendar/events/99999/move", `{"scope":"all","occurrenceStart":"2026-10-02T15:00:00Z","start":"2026-10-03T15:00:00Z","end":"2026-10-03T16:00:00Z"}`)
	if w.Code != http.StatusNotFound {
		t.Errorf("missing event = %d %s, want 404", w.Code, w.Body.String())
	}
}

// TestScopedUpdateAndDeleteRoutes checks PUT and DELETE
// /api/v1/calendar/events/{id}/occurrence across scopes, one-offs, owners,
// validation errors and event bus notifications (#4816).
func TestScopedUpdateAndDeleteRoutes(t *testing.T) {
	database := dbtest.NewDB(t)
	bus, events := testkit.NewEventBus(t)
	maya := testkit.CreateUser(t, database, "maya")
	sam := testkit.CreateUser(t, database, "sam")
	engineAs := func(id int64) *gin.Engine {
		return testkit.NewTestEngine(
			testkit.WithPrincipal(accessutil.Principal{UserID: id}),
			testkit.WithSession("", "tok"),
			testkit.WithRouter(NewRouter(Deps{Database: database, EventBus: bus})),
		)
	}
	mayaEngine := engineAs(maya.ID)
	samEngine := engineAs(sam.ID)

	const practice = `{"title":"Practice","notes":"bring water","location":"Field","start":"2026-09-01T15:00:00Z","end":"2026-09-01T16:00:00Z","timeZone":"UTC","repeat":"weekly","repeatUntil":"2026-09-22T00:00:00Z","reminderMinutes":15,"colorIndex":3,"people":["sam"]}`

	createSeries := func() EventJSON {
		t.Helper()
		w := do(mayaEngine, http.MethodPost, "/api/v1/calendar/events", practice)
		if w.Code != http.StatusCreated {
			t.Fatalf("create = %d %s, want 201", w.Code, w.Body.String())
		}
		s := decode[EventJSON](t, w)
		if !heard(events, s.ID) {
			t.Fatal("create published no calendar change")
		}
		return s
	}

	// Update scope=one by another user keeps maya as owner and inherits people.
	s1 := createSeries()
	w := do(samEngine, http.MethodPut,
		fmt.Sprintf("/api/v1/calendar/events/%d/occurrence?scope=one&occurrenceStart=2026-09-08T15:00:00Z", s1.ID),
		`{"title":"Rain Practice","location":"Gym","start":"2026-09-08T16:00:00Z","end":"2026-09-08T17:00:00Z","timeZone":"UTC","repeat":"weekly"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("update one = %d %s, want 200", w.Code, w.Body.String())
	}
	updOne := decode[OccurrenceChangeJSON](t, w)
	if updOne.Series == nil || updOne.Created == nil {
		t.Fatalf("update one = %+v, want series and created", updOne)
	}
	if len(updOne.Series.ExcludedStarts) != 1 || updOne.Series.ExcludedStarts[0] != "2026-09-08T15:00:00Z" {
		t.Errorf("excludedStarts = %v", updOne.Series.ExcludedStarts)
	}
	if updOne.Created.Repeat != "none" || updOne.Created.Title != "Rain Practice" || updOne.Created.Owner != "maya" || updOne.Created.Mine || len(updOne.Created.People) != 1 || updOne.Created.People[0] != "sam" {
		t.Errorf("created one-off = %+v", updOne.Created)
	}
	if !heard(events, s1.ID) {
		t.Error("update one published no calendar change")
	}

	// Update scope=following on middle occurrence splits series.
	s2 := createSeries()
	w = do(samEngine, http.MethodPut,
		fmt.Sprintf("/api/v1/calendar/events/%d/occurrence?scope=following&occurrenceStart=2026-09-15T15:00:00Z", s2.ID),
		`{"title":"Late Practice","start":"2026-09-15T17:00:00Z","end":"2026-09-15T18:00:00Z","timeZone":"UTC","repeat":"weekly","repeatUntil":"2026-09-22T00:00:00Z"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("update following = %d %s, want 200", w.Code, w.Body.String())
	}
	updFol := decode[OccurrenceChangeJSON](t, w)
	if updFol.Series == nil || updFol.Created == nil {
		t.Fatalf("update following = %+v, want series and created", updFol)
	}
	if updFol.Series.RepeatUntil == nil || *updFol.Series.RepeatUntil != "2026-09-14T00:00:00Z" {
		t.Errorf("series until = %v, want 2026-09-14", updFol.Series.RepeatUntil)
	}
	if updFol.Created.Owner != "maya" || updFol.Created.Title != "Late Practice" || updFol.Created.Repeat != "weekly" {
		t.Errorf("created series = %+v", updFol.Created)
	}
	if !heard(events, s2.ID) {
		t.Error("update following published no calendar change")
	}

	// Update with omitted scope updates the whole series.
	w = do(mayaEngine, http.MethodPut,
		fmt.Sprintf("/api/v1/calendar/events/%d/occurrence", s2.ID),
		`{"title":"Updated All","start":"2026-09-01T15:00:00Z","end":"2026-09-01T16:00:00Z","timeZone":"UTC","repeat":"weekly"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("update omitted scope = %d %s, want 200", w.Code, w.Body.String())
	}
	updAll := decode[OccurrenceChangeJSON](t, w)
	if updAll.Series == nil || updAll.Created != nil || updAll.Series.Title != "Updated All" {
		t.Errorf("update all = %+v", updAll)
	}
	if !heard(events, s2.ID) {
		t.Error("update all published no calendar change")
	}

	// Delete scope=one excludes that start.
	s3 := createSeries()
	w = do(mayaEngine, http.MethodDelete,
		fmt.Sprintf("/api/v1/calendar/events/%d/occurrence?scope=one&occurrenceStart=2026-09-15T15:00:00Z", s3.ID), "")
	if w.Code != http.StatusOK {
		t.Fatalf("delete one = %d %s, want 200", w.Code, w.Body.String())
	}
	delOne := decode[OccurrenceChangeJSON](t, w)
	if delOne.Series == nil || delOne.Created != nil || len(delOne.Series.ExcludedStarts) != 1 || delOne.Series.ExcludedStarts[0] != "2026-09-15T15:00:00Z" {
		t.Errorf("delete one = %+v", delOne)
	}
	if !heard(events, s3.ID) {
		t.Error("delete one published no calendar change")
	}

	// Delete scope=following on last occurrence truncates series.
	w = do(mayaEngine, http.MethodDelete,
		fmt.Sprintf("/api/v1/calendar/events/%d/occurrence?scope=following&occurrenceStart=2026-09-22T15:00:00Z", s3.ID), "")
	if w.Code != http.StatusOK {
		t.Fatalf("delete following last = %d %s, want 200", w.Code, w.Body.String())
	}
	delLast := decode[OccurrenceChangeJSON](t, w)
	if delLast.Series == nil || delLast.Series.RepeatUntil == nil || *delLast.Series.RepeatUntil != "2026-09-21T00:00:00Z" {
		t.Errorf("delete following last = %+v", delLast)
	}
	if !heard(events, s3.ID) {
		t.Error("delete following last published no calendar change")
	}

	// Delete scope=following on first occurrence removes the series completely.
	w = do(mayaEngine, http.MethodDelete,
		fmt.Sprintf("/api/v1/calendar/events/%d/occurrence?scope=following&occurrenceStart=2026-09-01T15:00:00Z", s3.ID), "")
	if w.Code != http.StatusOK {
		t.Fatalf("delete following first = %d %s, want 200", w.Code, w.Body.String())
	}
	delFirst := decode[OccurrenceChangeJSON](t, w)
	if delFirst.Series != nil || delFirst.Created != nil {
		t.Errorf("delete following first = %+v, want empty", delFirst)
	}
	if !heard(events, s3.ID) {
		t.Error("delete following first published no calendar change")
	}
	if w = do(mayaEngine, http.MethodGet, fmt.Sprintf("/api/v1/calendar/events/%d", s3.ID), ""); w.Code != http.StatusNotFound {
		t.Errorf("get after delete following first = %d, want 404", w.Code)
	}

	// Delete with scope=all removes the series completely.
	s4 := createSeries()
	w = do(mayaEngine, http.MethodDelete, fmt.Sprintf("/api/v1/calendar/events/%d/occurrence?scope=all", s4.ID), "")
	if w.Code != http.StatusOK {
		t.Fatalf("delete all = %d %s, want 200", w.Code, w.Body.String())
	}
	if !heard(events, s4.ID) {
		t.Error("delete all published no calendar change")
	}
	if w = do(mayaEngine, http.MethodGet, fmt.Sprintf("/api/v1/calendar/events/%d", s4.ID), ""); w.Code != http.StatusNotFound {
		t.Errorf("get after delete all = %d, want 404", w.Code)
	}

	// One-off event ignores scope on both update and delete.
	w = do(mayaEngine, http.MethodPost, "/api/v1/calendar/events", `{"title":"Dentist","start":"2026-10-02T15:00:00Z","end":"2026-10-02T16:00:00Z"}`)
	dentist := decode[EventJSON](t, w)
	heard(events, dentist.ID)
	w = do(mayaEngine, http.MethodPut,
		fmt.Sprintf("/api/v1/calendar/events/%d/occurrence?scope=one", dentist.ID),
		`{"title":"Dentist Visit","start":"2026-10-02T15:00:00Z","end":"2026-10-02T16:30:00Z"}`)
	if w.Code != http.StatusOK || decode[OccurrenceChangeJSON](t, w).Series.Title != "Dentist Visit" {
		t.Errorf("update one-off with scope=one = %d %s", w.Code, w.Body.String())
	}
	heard(events, dentist.ID)
	w = do(mayaEngine, http.MethodDelete, fmt.Sprintf("/api/v1/calendar/events/%d/occurrence?scope=following", dentist.ID), "")
	if w.Code != http.StatusOK {
		t.Errorf("delete one-off with scope=following = %d %s", w.Code, w.Body.String())
	}
	heard(events, dentist.ID)

	// Error cases publish no calendar change.
	s5 := createSeries()
	const validBody = `{"title":"x","start":"2026-09-08T15:00:00Z","end":"2026-09-08T16:00:00Z"}`
	for _, tc := range []struct {
		name, method, path, body string
		want                     int
	}{
		{"bad id update", http.MethodPut, "/api/v1/calendar/events/abc/occurrence?scope=all", validBody, http.StatusBadRequest},
		{"bad id delete", http.MethodDelete, "/api/v1/calendar/events/abc/occurrence?scope=all", "", http.StatusBadRequest},
		{"bad scope", http.MethodDelete, fmt.Sprintf("/api/v1/calendar/events/%d/occurrence?scope=monthly", s5.ID), "", http.StatusBadRequest},
		{"bad occurrenceStart format", http.MethodDelete, fmt.Sprintf("/api/v1/calendar/events/%d/occurrence?scope=one&occurrenceStart=tuesday", s5.ID), "", http.StatusBadRequest},
		{"missing occurrenceStart", http.MethodDelete, fmt.Sprintf("/api/v1/calendar/events/%d/occurrence?scope=one", s5.ID), "", http.StatusBadRequest},
		{"non-occurrence start", http.MethodPut, fmt.Sprintf("/api/v1/calendar/events/%d/occurrence?scope=one&occurrenceStart=2026-09-09T15:00:00Z", s5.ID), validBody, http.StatusBadRequest},
		{"missing event update", http.MethodPut, "/api/v1/calendar/events/99999/occurrence?scope=all", validBody, http.StatusNotFound},
		{"missing event delete", http.MethodDelete, "/api/v1/calendar/events/99999/occurrence?scope=all", "", http.StatusNotFound},
	} {
		if w := do(mayaEngine, tc.method, tc.path, tc.body); w.Code != tc.want {
			t.Errorf("%s = %d %s, want %d", tc.name, w.Code, w.Body.String(), tc.want)
		}
	}
	select {
	case e := <-events:
		t.Errorf("failed scoped request published %+v", e)
	default:
	}
}

func TestEventExtendedRepeatRulesAPI(t *testing.T) {
	engine, _ := newCalendarEngine(t)

	// Omitting the new fields keeps existing behavior (repeatInterval defaults to 1, optional fields omitted).
	w := do(engine, http.MethodPost, "/api/v1/calendar/events",
		`{"title":"Walk","start":"2026-10-01T08:00:00Z","end":"2026-10-01T08:30:00Z","repeat":"daily"}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("legacy create = %d %s, want 201", w.Code, w.Body.String())
	}
	legacy := decode[EventJSON](t, w)
	if legacy.RepeatInterval != 1 || len(legacy.RepeatWeekdays) != 0 || legacy.RepeatMonthlyBy != "" {
		t.Errorf("legacy = %+v, want interval 1 and no weekdays/monthlyBy", legacy)
	}

	// Weekly with interval and unsorted/duplicate weekdays normalizes to canonical Mon..Sun order.
	w = do(engine, http.MethodPost, "/api/v1/calendar/events",
		`{"title":"Gym","start":"2026-10-06T09:00:00Z","end":"2026-10-06T10:00:00Z","repeat":"weekly","repeatInterval":2,"repeatWeekdays":["thu","tue","thu"]}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("weekly create = %d %s, want 201", w.Code, w.Body.String())
	}
	gym := decode[EventJSON](t, w)
	if gym.Repeat != "weekly" || gym.RepeatInterval != 2 || len(gym.RepeatWeekdays) != 2 ||
		gym.RepeatWeekdays[0] != "tue" || gym.RepeatWeekdays[1] != "thu" {
		t.Errorf("gym = %+v, want weekly interval 2 [tue thu]", gym)
	}

	// Yearly and monthly by position round-trip.
	w = do(engine, http.MethodPost, "/api/v1/calendar/events",
		`{"title":"Retro","start":"2026-11-27T16:00:00Z","end":"2026-11-27T17:00:00Z","repeat":"monthly","repeatInterval":3,"repeatMonthlyBy":"last_weekday"}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("monthly create = %d %s, want 201", w.Code, w.Body.String())
	}
	retro := decode[EventJSON](t, w)
	if retro.Repeat != "monthly" || retro.RepeatInterval != 3 || retro.RepeatMonthlyBy != "last_weekday" {
		t.Errorf("retro = %+v, want monthly interval 3 last_weekday", retro)
	}

	w = do(engine, http.MethodPost, "/api/v1/calendar/events",
		`{"title":"Birthday","start":"2024-02-29T00:00:00Z","end":"2024-03-01T00:00:00Z","allDay":true,"repeat":"yearly"}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("yearly create = %d %s, want 201", w.Code, w.Body.String())
	}
	birthday := decode[EventJSON](t, w)
	if birthday.Repeat != "yearly" || birthday.RepeatInterval != 1 {
		t.Errorf("birthday = %+v, want yearly interval 1", birthday)
	}

	const base = `"title":"x","start":"2026-10-01T09:00:00Z","end":"2026-10-01T10:00:00Z"`
	for name, body := range map[string]string{
		"zero interval":       `{` + base + `,"repeat":"daily","repeatInterval":0}`,
		"interval past 99":    `{` + base + `,"repeat":"daily","repeatInterval":100}`,
		"string interval":     `{` + base + `,"repeat":"daily","repeatInterval":"2"}`,
		"unknown weekday":     `{` + base + `,"repeat":"weekly","repeatWeekdays":["invalid"]}`,
		"weekdays on daily":   `{` + base + `,"repeat":"daily","repeatWeekdays":["mon"]}`,
		"monthlyBy on weekly": `{` + base + `,"repeat":"weekly","repeatMonthlyBy":"weekday"}`,
		"unknown monthlyBy":   `{` + base + `,"repeat":"monthly","repeatMonthlyBy":"second"}`,
	} {
		t.Run(name, func(t *testing.T) {
			if w := do(engine, http.MethodPost, "/api/v1/calendar/events", body); w.Code != http.StatusBadRequest {
				t.Errorf("%s = %d %s, want 400", name, w.Code, w.Body.String())
			}
		})
	}
}

func TestEventKindAPI(t *testing.T) {
	engine, _ := newCalendarEngine(t)

	// Ordinary event omits kind.
	w := do(engine, http.MethodPost, "/api/v1/calendar/events",
		`{"title":"Dentist","start":"2026-10-01T09:00:00Z","end":"2026-10-01T10:00:00Z"}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("ordinary create = %d %s, want 201", w.Code, w.Body.String())
	}
	if strings.Contains(w.Body.String(), `"kind"`) {
		t.Errorf("ordinary response included kind: %s", w.Body.String())
	}

	// Birthday with birth year round-trips through POST, GET, LIST and PUT.
	w = do(engine, http.MethodPost, "/api/v1/calendar/events",
		`{"title":"Ada's birthday","start":"2018-05-10T00:00:00Z","end":"2018-05-11T00:00:00Z","allDay":true,"repeat":"yearly","reminderMinutes":-540,"kind":"birthday"}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("birthday create = %d %s, want 201", w.Code, w.Body.String())
	}
	created := decode[EventJSON](t, w)
	if created.Kind != "birthday" || created.ReminderMinutes == nil || *created.ReminderMinutes != -540 {
		t.Fatalf("created = %+v, want kind=birthday reminderMinutes=-540", created)
	}

	w = do(engine, http.MethodGet, fmt.Sprintf("/api/v1/calendar/events/%d", created.ID), "")
	if w.Code != http.StatusOK || decode[EventJSON](t, w).Kind != "birthday" {
		t.Errorf("get birthday = %d %s", w.Code, w.Body.String())
	}

	w = do(engine, http.MethodGet, "/api/v1/calendar/events?from=2026-05-01T00:00:00Z&to=2026-06-01T00:00:00Z", "")
	if w.Code != http.StatusOK {
		t.Fatalf("list = %d %s", w.Code, w.Body.String())
	}
	list := decode[EventListJSON](t, w)
	if len(list.Events) != 1 || list.Events[0].Kind != "birthday" {
		t.Errorf("list = %+v, want birthday", list.Events)
	}

	w = do(engine, http.MethodPut, fmt.Sprintf("/api/v1/calendar/events/%d", created.ID),
		`{"title":"Sam and Lee's anniversary","start":"1604-02-29T00:00:00Z","end":"1604-03-01T00:00:00Z","allDay":true,"repeat":"yearly","reminderMinutes":-540,"kind":"anniversary"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("update = %d %s, want 200", w.Code, w.Body.String())
	}
	if updated := decode[EventJSON](t, w); updated.Kind != "anniversary" || updated.Start != "1604-02-29T00:00:00Z" {
		t.Errorf("updated = %+v, want anniversary on 1604-02-29", updated)
	}

	for name, body := range map[string]string{
		"unknown kind":        `{"title":"X","start":"2026-05-10T00:00:00Z","end":"2026-05-11T00:00:00Z","allDay":true,"repeat":"yearly","kind":"holiday"}`,
		"timed birthday":      `{"title":"Ada's birthday","start":"2018-05-10T09:00:00Z","end":"2018-05-10T10:00:00Z","allDay":false,"repeat":"yearly","kind":"birthday"}`,
		"non-yearly birthday": `{"title":"Ada's birthday","start":"2018-05-10T00:00:00Z","end":"2018-05-11T00:00:00Z","allDay":true,"repeat":"none","kind":"birthday"}`,
	} {
		t.Run(name, func(t *testing.T) {
			if w := do(engine, http.MethodPost, "/api/v1/calendar/events", body); w.Code != http.StatusBadRequest {
				t.Errorf("%s = %d %s, want 400", name, w.Code, w.Body.String())
			}
		})
	}
}
