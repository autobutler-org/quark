package calendar

import (
	"context"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/gin-gonic/gin"
)

// household is three accounts on one calendar: a parent, a child and a
// sibling, each with an engine signed in as them.
type household struct {
	database                     *db.DatabaseSqlc
	parent, child, sibling       db.User
	asParent, asChild, asSibling *gin.Engine
}

func newHousehold(t *testing.T) household {
	t.Helper()
	database := dbtest.NewDB(t)
	h := household{
		database: database,
		parent:   testkit.CreateUser(t, database, "parent"),
		child:    testkit.CreateUser(t, database, "child"),
		sibling:  testkit.CreateUser(t, database, "sibling"),
	}
	as := func(user db.User) *gin.Engine {
		return testkit.NewTestEngine(
			testkit.WithPrincipal(accessutil.Principal{UserID: user.ID}),
			testkit.WithSession("", "tok"),
			testkit.WithRouter(NewRouter(Deps{Database: database})),
		)
	}
	h.asParent, h.asChild, h.asSibling = as(h.parent), as(h.child), as(h.sibling)
	return h
}

func event(title, extra string) string {
	return `{"title":"` + title + `","start":"2026-09-29T16:00:00Z","end":"2026-09-29T17:00:00Z"` + extra + `}`
}

func create(t *testing.T, engine *gin.Engine, body string) EventJSON {
	t.Helper()
	w := do(engine, http.MethodPost, "/api/v0/calendar/events", body)
	if w.Code != http.StatusCreated {
		t.Fatalf("create = %d %s, want 201", w.Code, w.Body.String())
	}
	return decode[EventJSON](t, w)
}

func fetch(t *testing.T, engine *gin.Engine, id int64) EventJSON {
	t.Helper()
	w := do(engine, http.MethodGet, "/api/v0/calendar/events/"+strconv.FormatInt(id, 10), "")
	if w.Code != http.StatusOK {
		t.Fatalf("get = %d %s, want 200", w.Code, w.Body.String())
	}
	return decode[EventJSON](t, w)
}

// A parent who enters a child's practice still owns it, and the event is the
// child's: forMe for the child, not for the parent or a sibling (#4833).
func TestEventNamesWhoItIsFor(t *testing.T) {
	h := newHousehold(t)
	practice := create(t, h.asParent, event("Practice", `,"people":["child"]`))
	if practice.Owner != "parent" || !practice.Mine || practice.ForMe {
		t.Errorf("parent sees owner %q mine %v forMe %v, want their own event that is not for them",
			practice.Owner, practice.Mine, practice.ForMe)
	}
	if !slices.Equal(practice.People, []string{"child"}) || practice.Household {
		t.Errorf("people = %v household %v, want [child]", practice.People, practice.Household)
	}
	if got := fetch(t, h.asChild, practice.ID); !got.ForMe || got.Mine {
		t.Errorf("child sees forMe %v mine %v, want an event for them that they did not add", got.ForMe, got.Mine)
	}
	if got := fetch(t, h.asSibling, practice.ID); got.ForMe {
		t.Error("the sibling sees the child's practice as theirs")
	}

	// Naming nobody keeps today's meaning: the event is its creator's.
	dentist := create(t, h.asParent, event("Dentist", ""))
	if !dentist.ForMe || len(dentist.People) != 0 || dentist.People == nil {
		t.Errorf("an event naming nobody = forMe %v people %#v, want the creator's with an empty list",
			dentist.ForMe, dentist.People)
	}
	if fetch(t, h.asChild, dentist.ID).ForMe {
		t.Error("an event naming nobody is for someone besides its creator")
	}

	// The whole household is everyone's, and drops any names sent with it.
	dinner := create(t, h.asSibling, event("Dinner", `,"household":true,"people":["child"]`))
	if !dinner.Household || len(dinner.People) != 0 {
		t.Errorf("household event = household %v people %v, want the flag and no names", dinner.Household, dinner.People)
	}
	for name, engine := range map[string]*gin.Engine{"parent": h.asParent, "child": h.asChild, "sibling": h.asSibling} {
		if !fetch(t, engine, dinner.ID).ForMe {
			t.Errorf("the household's dinner is not for %s", name)
		}
	}
	// So is an account that joins later.
	later := testkit.CreateUser(t, h.database, "later")
	got, err := GetEvent(context.Background(), GetEventParams{Queries: h.database.Queries, ID: dinner.ID})
	if err != nil || !got.Event.IsFor(later.ID) {
		t.Errorf("an account made after the household's event: IsFor = %v (%v), want true", got.Event.IsFor(later.ID), err)
	}
}

func TestUpdateKeepsOrReplacesPeople(t *testing.T) {
	h := newHousehold(t)
	practice := create(t, h.asParent, event("Practice", `,"people":["child","sibling","child"]`))
	if !slices.Equal(practice.People, []string{"child", "sibling"}) {
		t.Fatalf("people = %v, want each name once, by name", practice.People)
	}
	path := "/api/v0/calendar/events/" + strconv.FormatInt(practice.ID, 10)

	// An app that does not know about people keeps them.
	if w := do(h.asChild, http.MethodPut, path, event("Practice moved", "")); w.Code != http.StatusOK {
		t.Fatalf("update = %d %s", w.Code, w.Body.String())
	} else if got := decode[EventJSON](t, w); !slices.Equal(got.People, []string{"child", "sibling"}) || got.Owner != "parent" {
		t.Errorf("update without people = people %v owner %q, want both kept", got.People, got.Owner)
	}

	w := do(h.asChild, http.MethodPut, path, event("Practice", `,"people":["parent"]`))
	if got := decode[EventJSON](t, w); w.Code != http.StatusOK || !slices.Equal(got.People, []string{"parent"}) {
		t.Errorf("update with people = %d %v, want [parent]", w.Code, got.People)
	}
	w = do(h.asChild, http.MethodPut, path, event("Practice", `,"people":[]`))
	if got := decode[EventJSON](t, w); w.Code != http.StatusOK || len(got.People) != 0 || !fetch(t, h.asParent, practice.ID).ForMe {
		t.Errorf("update naming nobody = %d %v, want the event back to its creator's", w.Code, got.People)
	}

	// A name that is no account is refused, and changes nothing.
	w = do(h.asChild, http.MethodPut, path, event("Renamed", `,"people":["child","nobody"]`))
	if w.Code != http.StatusBadRequest || !strings.Contains(w.Body.String(), `\"nobody\" is not an account`) {
		t.Errorf("unknown name = %d %s, want 400 naming it", w.Code, w.Body.String())
	}
	if got := fetch(t, h.asChild, practice.ID); got.Title != "Practice" || len(got.People) != 0 {
		t.Errorf("after a refused update = %q %v, want it unchanged", got.Title, got.People)
	}
	if w := do(h.asChild, http.MethodPost, "/api/v0/calendar/events", event("X", `,"people":["nobody"]`)); w.Code != http.StatusBadRequest {
		t.Errorf("create naming nobody real = %d, want 400", w.Code)
	}
	if w := do(h.asChild, http.MethodPost, "/api/v0/calendar/events", event("X", `,"people":"child"`)); w.Code != http.StatusBadRequest {
		t.Errorf("people as a string = %d, want 400", w.Code)
	}
}

// Deleting an account takes it off every event and leaves the events.
func TestDeletedAccountLeavesItsEvents(t *testing.T) {
	h := newHousehold(t)
	practice := create(t, h.asParent, event("Practice", `,"people":["child","sibling"]`))
	if err := h.database.Queries.DeleteUser(context.Background(), h.child.ID); err != nil {
		t.Fatal(err)
	}
	if got := fetch(t, h.asParent, practice.ID); !slices.Equal(got.People, []string{"sibling"}) {
		t.Errorf("people after deleting child = %v, want [sibling]", got.People)
	}
}

// Moving one occurrence, or the following ones, makes an event for the same
// people as the series.
func TestMoveCopiesPeople(t *testing.T) {
	h := newHousehold(t)
	series := create(t, h.asParent, event("Practice", `,"repeat":"weekly","people":["child"]`))
	ctx := context.Background()
	for _, move := range []struct {
		scope            string
		occurrence, from time.Time
	}{
		{MoveThisEvent, utc(2026, 10, 6), utc(2026, 10, 7)},
		{MoveFollowing, utc(2026, 10, 13), utc(2026, 10, 14)},
	} {
		result, err := MoveEvent(ctx, MoveEventParams{
			Database: h.database, ID: series.ID, Scope: move.scope,
			OccurrenceStart: move.occurrence, Start: move.from, End: move.from.Add(time.Hour),
		})
		if err != nil {
			t.Fatalf("move %s: %v", move.scope, err)
		}
		if !result.Created.IsFor(h.child.ID) || result.Created.IsFor(h.parent.ID) || len(result.Created.People) != 1 {
			t.Errorf("move %s created %+v, want it for the child", move.scope, result.Created.People)
		}
		if !result.Series.IsFor(h.child.ID) {
			t.Errorf("move %s left the series for %+v, want the child", move.scope, result.Series.People)
		}
	}
}

// utc is 4 PM UTC on a date, the time the test practice starts.
func utc(year int, month time.Month, day int) time.Time {
	return time.Date(year, month, day, 16, 0, 0, 0, time.UTC)
}

// An imported event names nobody, so it is the importer's.
func TestImportNamesNobody(t *testing.T) {
	h := newHousehold(t)
	ics := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:a\r\nSUMMARY:Imported\r\n" +
		"DTSTART:20261001T100000Z\r\nDTEND:20261001T110000Z\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
	if _, err := ImportICal(context.Background(), ImportICalParams{
		Database: h.database, Reader: strings.NewReader(ics), CreatedBy: h.child.ID,
	}); err != nil {
		t.Fatal(err)
	}
	w := do(h.asChild, http.MethodGet, "/api/v0/calendar/events?from=2026-10-01T00:00:00Z&to=2026-10-02T00:00:00Z", "")
	events := decode[EventListJSON](t, w).Events
	if len(events) != 1 || len(events[0].People) != 0 || events[0].Household || !events[0].ForMe {
		t.Errorf("imported = %+v, want one event naming nobody, the importer's", events)
	}
}

// Any signed-in account can list the active accounts, by username, and learns
// nothing else about them.
func TestListPeople(t *testing.T) {
	h := newHousehold(t)
	if _, err := h.database.Queries.CreatePendingUser(context.Background(), db.CreatePendingUserParams{Username: "waiting"}); err != nil {
		t.Fatal(err)
	}
	w := do(h.asChild, http.MethodGet, "/api/v0/calendar/people", "")
	if w.Code != http.StatusOK {
		t.Fatalf("people = %d %s, want 200", w.Code, w.Body.String())
	}
	var names []string
	for _, person := range decode[PeopleJSON](t, w).People {
		names = append(names, person.Username)
	}
	if !slices.Equal(names, []string{"child", "parent", "sibling"}) {
		t.Errorf("people = %v, want the active accounts by name", names)
	}
	if strings.Contains(w.Body.String(), "isAdmin") || strings.Contains(w.Body.String(), "status") {
		t.Errorf("people says more than names: %s", w.Body.String())
	}
}

// A photo frame lists the events its account is for as well as the ones it
// created, and still nobody else's (#4719), even when the account asked to be
// reminded of everyone's events (#4857): a frame is a shared screen.
func TestDisplaySessionListsEventsForItsAccount(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	ann, _ := testkit.CreateAdmin(t, database, "ann", "ann-password", nil)
	bob := testkit.CreateUser(t, database, "bob")
	day := time.Date(2026, 12, 14, 9, 0, 0, 0, time.UTC)
	for _, e := range []struct {
		title  string
		people *People
	}{
		{"Bob's errand", nil},
		{"Ann's lesson", &People{Usernames: []string{"ann"}}},
		{"Family dinner", &People{Household: true}},
		{"Bob's checkup", &People{Usernames: []string{"bob"}}},
	} {
		if _, err := CreateEvent(ctx, CreateEventParams{
			Queries:   database.Queries,
			Input:     EventInput{Title: e.title, Start: day, End: day.Add(time.Hour), People: e.people},
			CreatedBy: bob.ID,
		}); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := usersettingsutil.Save(ctx, usersettingsutil.SaveParams{
		Queries: database.Queries, UserID: ann.ID,
		Settings: usersettingsutil.Settings{CalendarRemindEveryone: true},
	}); err != nil {
		t.Fatal(err)
	}
	display, err := authutil.NewDisplaySession(ctx, database.Queries, ann.ID)
	if err != nil {
		t.Fatal(err)
	}
	engine := testkit.NewAuthEngine(t, middleware.Config{Database: database}, NewRouter(Deps{Database: database}))
	w := testkit.DoBearer(engine, http.MethodGet, "/api/v0/calendar/events?from=2026-12-14T00:00:00Z&to=2026-12-15T00:00:00Z", display, nil)
	var titles []string
	for _, e := range decode[EventListJSON](t, w).Events {
		titles = append(titles, e.Title)
	}
	slices.Sort(titles)
	if !slices.Equal(titles, []string{"Ann's lesson", "Family dinner"}) {
		t.Errorf("display lists %v, want ann's lesson and the household's dinner", titles)
	}
	if w := testkit.DoBearer(engine, http.MethodGet, "/api/v0/calendar/people", display, nil); w.Code != http.StatusForbidden {
		t.Errorf("display lists people = %d, want 403", w.Code)
	}
}
