package calendar

import (
	"context"
	"net/http"
	"strconv"
	"testing"

	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

// colorIs reports whether an optional color is want.
func colorIs(c *int, want int) bool {
	return c != nil && *c == want
}

func TestDisplayColor(t *testing.T) {
	picked := 4
	colors := map[int64]int{1: 0, 2: 1, 3: 2}
	for _, tc := range []struct {
		name  string
		event Event
		want  *int
	}{
		{"a picked color wins", Event{ColorIndex: &picked, People: []Person{{ID: 2}}}, &picked},
		{"one person takes theirs", Event{OwnerID: 1, People: []Person{{ID: 2}}}, intPtr(1)},
		{"naming nobody is the creator's", Event{OwnerID: 3}, intPtr(2)},
		{"several people are the household's", Event{OwnerID: 1, People: []Person{{ID: 2}, {ID: 3}}}, nil},
		{"everyone is the household's", Event{OwnerID: 1, Household: true}, nil},
		{"a gone creator is the household's", Event{}, nil},
	} {
		got := tc.event.DisplayColor(colors)
		if (got == nil) != (tc.want == nil) || (got != nil && *got != *tc.want) {
			t.Errorf("%s: DisplayColor = %v, want %v", tc.name, deref(got), deref(tc.want))
		}
	}
}

func intPtr(n int) *int { return &n }

func deref(c *int) any {
	if c == nil {
		return nil
	}
	return *c
}

// Accounts that never chose take the colors in the order they were made, and
// the seventh shares the first's (#4838).
func TestPeopleColorsByCreationOrder(t *testing.T) {
	h := newHousehold(t)
	for _, name := range []string{"d", "e", "f", "g"} {
		testkit.CreateUser(t, h.database, name)
	}
	result, err := ListPersonColors(context.Background(), ListPersonColorsParams{Queries: h.database.Queries})
	if err != nil {
		t.Fatal(err)
	}
	if len(result.People) != 7 {
		t.Fatalf("listed %d people, want 7", len(result.People))
	}
	for i, person := range result.People {
		if person.ColorIndex != i%ColorCount || person.Chosen {
			t.Errorf("%s (#%d) = color %d chosen %v, want %d not chosen", person.Username, i, person.ColorIndex, person.Chosen, i%ColorCount)
		}
	}

	people := decode[PeopleJSON](t, do(h.asChild, http.MethodGet, "/api/v0/calendar/people", "")).People
	byName := map[string]PersonJSON{}
	for _, p := range people {
		byName[p.Username] = p
	}
	if byName["parent"].ColorIndex != 0 || byName["child"].ColorIndex != 1 || byName["g"].ColorIndex != 0 {
		t.Errorf("people = %+v, want parent 0, child 1 and the seventh sharing 0", people)
	}
}

// An account sets its own color; only an admin sets someone else's, and the
// color is the one /settings/me holds.
func TestSetPersonColor(t *testing.T) {
	h := newHousehold(t)
	w := do(h.asChild, http.MethodPut, "/api/v0/calendar/people/child/color", `{"colorIndex":4}`)
	if got := decode[PersonJSON](t, w); w.Code != http.StatusOK || got.ColorIndex != 4 || !got.ColorChosen {
		t.Fatalf("own color = %d %+v, want 200 with color 4 chosen", w.Code, got)
	}
	loaded, err := usersettingsutil.Load(context.Background(), usersettingsutil.LoadParams{Queries: h.database.Queries, UserID: h.child.ID})
	if err != nil || loaded.Settings.CalendarColor == nil || *loaded.Settings.CalendarColor != 4 {
		t.Errorf("stored settings = %+v (%v), want calendarColor 4", loaded.Settings, err)
	}

	if w := do(h.asSibling, http.MethodPut, "/api/v0/calendar/people/child/color", `{"colorIndex":2}`); w.Code != http.StatusForbidden {
		t.Errorf("a sibling setting the child's color = %d, want 403", w.Code)
	}
	admin := testkit.NewTestEngine(
		testkit.WithPrincipal(accessutil.Principal{UserID: h.parent.ID, IsAdmin: true}),
		testkit.WithSession("", "tok"),
		testkit.WithRouter(NewRouter(Deps{Database: h.database})),
	)
	if w := do(admin, http.MethodPut, "/api/v0/calendar/people/child/color", `{"colorIndex":2}`); w.Code != http.StatusOK {
		t.Errorf("an admin setting the child's color = %d %s, want 200", w.Code, w.Body.String())
	}
	for body, want := range map[string]int{
		`{"colorIndex":6}`:  http.StatusBadRequest,
		`{"colorIndex":-1}`: http.StatusBadRequest,
		`{}`:                http.StatusBadRequest,
	} {
		if w := do(admin, http.MethodPut, "/api/v0/calendar/people/child/color", body); w.Code != want {
			t.Errorf("color body %s = %d, want %d", body, w.Code, want)
		}
	}
	if w := do(admin, http.MethodPut, "/api/v0/calendar/people/nobody/color", `{"colorIndex":1}`); w.Code != http.StatusNotFound {
		t.Errorf("an unknown account = %d, want 404", w.Code)
	}
}

// An Automatic event wears its one person's color and follows it when the
// person changes theirs; a picked color stays; several people and the
// household are the neutral color.
func TestAutomaticEventColor(t *testing.T) {
	h := newHousehold(t)
	practice := create(t, h.asParent, event("Practice", `,"people":["child"]`))
	if !practice.AutoColor || !colorIs(practice.ColorIndex, 1) {
		t.Errorf("practice = auto %v color %v, want Automatic in the child's color 1", practice.AutoColor, deref(practice.ColorIndex))
	}
	mine := create(t, h.asSibling, event("Dentist", ""))
	if !colorIs(mine.ColorIndex, 2) {
		t.Errorf("an event naming nobody = color %v, want its creator's 2", deref(mine.ColorIndex))
	}
	picked := create(t, h.asParent, event("Recital", `,"people":["child"],"colorIndex":5`))
	if picked.AutoColor || !colorIs(picked.ColorIndex, 5) {
		t.Errorf("picked = auto %v color %v, want its own 5", picked.AutoColor, deref(picked.ColorIndex))
	}
	for _, body := range []string{`,"people":["child","sibling"]`, `,"household":true`} {
		if got := create(t, h.asParent, event("Shared", body)); !got.AutoColor || got.ColorIndex != nil {
			t.Errorf("event %s = auto %v color %v, want Automatic in the household's color", body, got.AutoColor, deref(got.ColorIndex))
		}
	}

	if w := do(h.asChild, http.MethodPut, "/api/v0/calendar/people/child/color", `{"colorIndex":3}`); w.Code != http.StatusOK {
		t.Fatalf("set color = %d", w.Code)
	}
	if got := fetch(t, h.asParent, practice.ID); !colorIs(got.ColorIndex, 3) {
		t.Errorf("after the child chose 3 the practice is color %v", deref(got.ColorIndex))
	}
	if got := fetch(t, h.asParent, picked.ID); !colorIs(got.ColorIndex, 5) {
		t.Errorf("a picked color changed with its person: %v", deref(got.ColorIndex))
	}

	// An update that sends a color picks it; one that sends none is Automatic again.
	w := do(h.asParent, http.MethodPut, "/api/v0/calendar/events/"+strconv.FormatInt(picked.ID, 10), event("Recital", `,"people":["child"]`))
	if got := decode[EventJSON](t, w); !got.AutoColor || !colorIs(got.ColorIndex, 3) {
		t.Errorf("updated without a color = auto %v color %v, want Automatic in the child's 3", got.AutoColor, deref(got.ColorIndex))
	}
}
