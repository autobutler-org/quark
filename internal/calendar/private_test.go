package calendar

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/gin-gonic/gin"
)

// TestEveryCalendarRouteDeclaresPrivatePolicy guards every route registered on
// the calendar router so any route added later fails until it explicitly
// declares how it treats private events (#4840).
func TestEveryCalendarRouteDeclaresPrivatePolicy(t *testing.T) {
	policies := map[string]string{
		"GET /calendar/sync":                     "filters out private events not owned by the caller (admins included), includes caller's own private events only when includePrivate=true, and notifies non-owners via hidden_from_non_owner tombstones on public-to-private flips without revealing private-only event IDs",
		"GET /calendar/events":                   "filters out private events not owned by the caller, admins and display sessions included",
		"GET /calendar/events/search":            "filters out private events not owned by the caller, admins included",
		"GET /calendar/events/deleted":           "filters out soft-deleted private events not owned by the caller, admins included",
		"GET /calendar/events/:id":               "returns 404 for another account's private event, admins included",
		"POST /calendar/events":                  "allows private only with an owner and not for household or other people (400); publishes calendar_changed with 0",
		"PUT /calendar/events/:id":               "returns 404 for another account's private event (admins included); only owner may toggle private (403); refuses private without owner or with household/other people (400)",
		"PUT /calendar/events/:id/occurrence":    "returns 404 for another account's private event (admins included); split/updated events keep private and publish calendar_changed with 0",
		"POST /calendar/events/:id/move":         "returns 404 for another account's private event (admins included); moved/split events stay private",
		"POST /calendar/events/:id/restore":      "returns 404 for another account's soft-deleted private event (admins included); publishes calendar_changed with 0 for private events",
		"DELETE /calendar/events/:id":            "returns 404 for another account's private event, admins included",
		"DELETE /calendar/events/:id/occurrence": "returns 404 for another account's private event (admins included); publishes calendar_changed with 0",
		"GET /calendar/people":                   "lists active household accounts only; touches no calendar events",
		"PUT /calendar/people/:username/color":   "updates account calendar color setting only; touches no calendar events",
		"GET /calendar/ical":                     "exports private events only to their owner (via session or calendarKey), admins included",
		"GET /calendar/ical/link":                "reads caller's own calendar link key state; touches no calendar events",
		"POST /calendar/ical/link":               "mints caller's own calendar link key; touches no calendar events",
		"DELETE /calendar/ical/link":             "deletes caller's own calendar link key; touches no calendar events",
		"POST /calendar/ical":                    "imports only against events visible to caller and ignores other accounts' private events without UID collision",
		"GET /calendar/followed":                 "lists followed calendars only; followed calendars have no private events",
		"POST /calendar/followed":                "follows external calendar; followed calendars have no private events",
		"PATCH /calendar/followed/:id":           "updates followed calendar metadata; followed calendars have no private events",
		"DELETE /calendar/followed/:id":          "removes followed calendar; followed calendars have no private events",
		"GET /calendar/holidays/catalog":         "returns embedded offline public holiday catalog only; touches no calendar events",
		"GET /calendar/holidays":                 "returns read-only public holidays from embedded dataset for household settings only; touches no calendar events",
	}

	seen := map[string]bool{}
	for _, route := range NewRouter(Deps{}).Routes() {
		key := route.Method + " " + route.Path
		seen[key] = true
		policy, ok := policies[key]
		if !ok || strings.TrimSpace(policy) == "" {
			t.Errorf("calendar route %q has no declared private-event policy in TestEveryCalendarRouteDeclaresPrivatePolicy", key)
		}
	}
	for key := range policies {
		if !seen[key] {
			t.Errorf("stale private-event policy for removed route %q", key)
		}
	}
}

type privateHarness struct {
	database          *db.DatabaseSqlc
	bus               *eventbus.Bus
	events            <-chan eventbus.Event
	alice, bob, admin db.User
	asAlice, asBob    *gin.Engine
	asAdmin           *gin.Engine
	authEngine        *gin.Engine
	aliceTok, bobTok  string
	adminTok          string
}

func newPrivateHarness(t *testing.T) privateHarness {
	t.Helper()
	database := dbtest.NewDB(t)
	bus, events := testkit.NewEventBus(t)
	admin, adminSetup := testkit.CreateAdmin(t, database, "admin", "admin-password", nil)
	alice := testkit.CreateUserWithAuthKey(t, database, "alice", "alice-password")
	bob := testkit.CreateUserWithAuthKey(t, database, "bob", "bob-password")

	ctx := context.Background()
	login := func(username, password string) string {
		t.Helper()
		res, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{
			Username: username,
			AuthKey:  dbtest.AuthKey(password),
		})
		if err != nil {
			t.Fatalf("login %s: %v", username, err)
		}
		return res.SessionToken
	}
	aliceTok := login("alice", "alice-password")
	bobTok := login("bob", "bob-password")

	r := NewRouter(Deps{Database: database, EventBus: bus})
	engineAs := func(user db.User, isAdmin bool) *gin.Engine {
		return testkit.NewTestEngine(
			testkit.WithPrincipal(accessutil.Principal{UserID: user.ID, IsAdmin: isAdmin}),
			testkit.WithSession(user.Username, "tok"),
			testkit.WithRouter(r),
		)
	}
	authEngine := testkit.NewAuthEngine(t, middleware.Config{Database: database}, r)
	return privateHarness{
		database:   database,
		bus:        bus,
		events:     events,
		alice:      alice,
		bob:        bob,
		admin:      admin,
		asAlice:    engineAs(alice, false),
		asBob:      engineAs(bob, false),
		asAdmin:    engineAs(admin, true),
		authEngine: authEngine,
		aliceTok:   aliceTok,
		bobTok:     bobTok,
		adminTok:   adminSetup.SessionToken,
	}
}

func drainEvents(ch <-chan eventbus.Event) []eventbus.Event {
	var out []eventbus.Event
	for {
		select {
		case e := <-ch:
			out = append(out, e)
		default:
			return out
		}
	}
}

// TestPrivateEventInvisibleToOtherAccountsAndAdmins proves every read, export,
// link, reminder, move, update, and delete path treats a private event as
// nonexistent for any other account — including an admin — while keeping it
// fully functional for its owner and allowing the owner to turn private off.
func TestPrivateEventInvisibleToOtherAccountsAndAdmins(t *testing.T) {
	h := newPrivateHarness(t)
	ctx := context.Background()

	// Alice creates one public event and one private repeating event with a reminder.
	pub := create(t, h.asAlice, `{"title":"Household dinner","start":"2026-10-01T18:00:00Z","end":"2026-10-01T19:00:00Z","reminderMinutes":30}`)
	drainEvents(h.events)

	priv := create(t, h.asAlice, `{"title":"Surprise party","notes":"secret cake","location":"Bistro","start":"2026-10-01T18:00:00Z","end":"2026-10-01T19:00:00Z","timeZone":"UTC","repeat":"weekly","reminderMinutes":30,"private":true}`)
	if !priv.Private || !priv.Mine || !priv.ForMe || priv.Owner != "alice" {
		t.Fatalf("created private = %+v, want private/mine/forMe owned by alice", priv)
	}
	// calendar_changed still fires for clients, carrying 0 so no private event
	// detail or id leaks on the shared bus.
	if got := drainEvents(h.events); len(got) != 1 || got[0].Kind != eventbus.EventCalendarChanged || got[0].Data != int64(0) {
		t.Errorf("create private bus events = %+v, want one calendar_changed with data 0", got)
	}

	const rangePath = "/api/v1/calendar/events?from=2026-10-01T00:00:00Z&to=2026-10-02T00:00:00Z"
	privPath := fmt.Sprintf("/api/v1/calendar/events/%d", priv.ID)
	movePath := privPath + "/move"
	const updateBody = `{"title":"Changed","start":"2026-10-01T18:00:00Z","end":"2026-10-01T19:00:00Z"}`
	const moveBody = `{"scope":"one","occurrenceStart":"2026-10-08T18:00:00Z","start":"2026-10-09T18:00:00Z","end":"2026-10-09T19:00:00Z"}`

	// Owner sees both events in range list, single read, iCal session export,
	// iCal calendar link, ListReminders, and DueReminders.
	aliceList := decode[EventListJSON](t, do(h.asAlice, http.MethodGet, rangePath, "")).Events
	if len(aliceList) != 2 {
		t.Fatalf("alice range list = %+v, want both public and private events", aliceList)
	}
	if got := fetch(t, h.asAlice, priv.ID); !got.Private || got.Title != "Surprise party" {
		t.Errorf("alice single read = %+v, want her private event", got)
	}

	makeLinkKey := func(tok string) string {
		t.Helper()
		w := testkit.DoBearer(h.authEngine, http.MethodPost, "/api/v1/calendar/ical/link", tok, nil)
		if w.Code != http.StatusCreated {
			t.Fatalf("make link = %d %s", w.Code, w.Body.String())
		}
		parsed, err := url.Parse(decode[CalendarLinkJSON](t, w).URL)
		if err != nil {
			t.Fatal(err)
		}
		return parsed.Query().Get("calendarKey")
	}
	aliceKey := makeLinkKey(h.aliceTok)
	bobKey := makeLinkKey(h.bobTok)
	adminKey := makeLinkKey(h.adminTok)

	for name, w := range map[string]*struct {
		code int
		body string
	}{
		"alice session ical": {
			code: testkit.DoBearer(h.authEngine, http.MethodGet, "/api/v1/calendar/ical", h.aliceTok, nil).Code,
			body: testkit.DoBearer(h.authEngine, http.MethodGet, "/api/v1/calendar/ical", h.aliceTok, nil).Body.String(),
		},
		"alice link ical": {
			code: testkit.DoGet(h.authEngine, "/api/v1/calendar/ical?calendarKey="+url.QueryEscape(aliceKey)).Code,
			body: testkit.DoGet(h.authEngine, "/api/v1/calendar/ical?calendarKey="+url.QueryEscape(aliceKey)).Body.String(),
		},
	} {
		if w.code != http.StatusOK || !strings.Contains(w.body, "Surprise party") || !strings.Contains(w.body, "Household dinner") {
			t.Errorf("%s: code=%d body=%s, want both events", name, w.code, w.body)
		}
	}

	remFrom := time.Date(2026, 10, 1, 17, 0, 0, 0, time.UTC)
	remTo := time.Date(2026, 10, 1, 18, 0, 0, 0, time.UTC)
	remNow := time.Date(2026, 10, 1, 17, 45, 0, 0, time.UTC)
	aliceRem, err := ListReminders(ctx, ListRemindersParams{Queries: h.database.Queries, From: remFrom, To: remTo, ViewerID: h.alice.ID})
	if err != nil || len(aliceRem) != 2 {
		t.Fatalf("alice ListReminders = %d (%v), want 2", len(aliceRem), err)
	}
	aliceDue, err := DueReminders(ctx, DueRemindersParams{Queries: h.database.Queries, UserID: h.alice.ID, Now: remNow})
	if err != nil || len(aliceDue.Reminders) != 2 {
		t.Fatalf("alice DueReminders = %d (%v), want 2", len(aliceDue.Reminders), err)
	}

	// Neither bob nor admin sees or can touch Alice's private event on ANY path.
	for _, other := range []struct {
		name   string
		user   db.User
		engine *gin.Engine
		tok    string
		key    string
	}{
		{"bob", h.bob, h.asBob, h.bobTok, bobKey},
		{"admin", h.admin, h.asAdmin, h.adminTok, adminKey},
	} {
		t.Run(other.name, func(t *testing.T) {
			// Range list omits private event.
			w := do(other.engine, http.MethodGet, rangePath, "")
			if w.Code != http.StatusOK {
				t.Fatalf("list = %d %s", w.Code, w.Body.String())
			}
			got := decode[EventListJSON](t, w).Events
			if len(got) != 1 || got[0].ID != pub.ID {
				t.Errorf("range list = %+v, want only public event", got)
			}

			// Single read, update, move (all scopes), and delete all answer 404 (never 403).
			if w := do(other.engine, http.MethodGet, privPath, ""); w.Code != http.StatusNotFound {
				t.Errorf("GET private = %d %s, want 404", w.Code, w.Body.String())
			}
			if w := do(other.engine, http.MethodPut, privPath, updateBody); w.Code != http.StatusNotFound {
				t.Errorf("PUT private = %d %s, want 404", w.Code, w.Body.String())
			}
			for _, scope := range []string{MoveThisEvent, MoveFollowing, MoveAllEvents} {
				body := strings.Replace(moveBody, `"one"`, `"`+scope+`"`, 1)
				if w := do(other.engine, http.MethodPost, movePath, body); w.Code != http.StatusNotFound {
					t.Errorf("POST move(%s) private = %d %s, want 404", scope, w.Code, w.Body.String())
				}
			}
			if w := do(other.engine, http.MethodDelete, privPath, ""); w.Code != http.StatusNotFound {
				t.Errorf("DELETE private = %d %s, want 404", w.Code, w.Body.String())
			}

			// iCal download (session) and subscription link (?calendarKey=) omit it.
			for label, w := range map[string]string{
				"session": testkit.DoBearer(h.authEngine, http.MethodGet, "/api/v1/calendar/ical", other.tok, nil).Body.String(),
				"link":    testkit.DoGet(h.authEngine, "/api/v1/calendar/ical?calendarKey="+url.QueryEscape(other.key)).Body.String(),
			} {
				if strings.Contains(w, "Surprise party") || strings.Contains(w, "secret cake") {
					t.Errorf("%s ical leaked private event:\n%s", label, w)
				}
				if !strings.Contains(w, "Household dinner") {
					t.Errorf("%s ical missing public event:\n%s", label, w)
				}
			}

			// ListReminders and DueReminders (even with Everyone=true!) omit it.
			rems, err := ListReminders(ctx, ListRemindersParams{Queries: h.database.Queries, From: remFrom, To: remTo, ViewerID: other.user.ID})
			if err != nil {
				t.Fatal(err)
			}
			for _, r := range rems {
				if r.Event.ID == priv.ID {
					t.Errorf("ListReminders leaked private event")
				}
			}
			for _, everyone := range []bool{false, true} {
				due, err := DueReminders(ctx, DueRemindersParams{
					Queries: h.database.Queries, UserID: other.user.ID, Everyone: everyone, Now: remNow,
				})
				if err != nil {
					t.Fatal(err)
				}
				for _, r := range due.Reminders {
					if r.Event.ID == priv.ID {
						t.Errorf("DueReminders(everyone=%v) leaked private event", everyone)
					}
				}
			}
		})
	}

	// ListReminders with ViewerID 0 also omits private events (fail-closed).
	unscoped, err := ListReminders(ctx, ListRemindersParams{Queries: h.database.Queries, From: remFrom, To: remTo})
	if err != nil {
		t.Fatal(err)
	}
	for _, r := range unscoped {
		if r.Event.ID == priv.ID {
			t.Errorf("ListReminders(ViewerID=0) leaked private event")
		}
	}

	// Moving a private repeating event keeps both the series and any split
	// event private and invisible to others.
	drainEvents(h.events)
	w := do(h.asAlice, http.MethodPost, movePath, moveBody)
	if w.Code != http.StatusOK {
		t.Fatalf("alice move one = %d %s", w.Code, w.Body.String())
	}
	movedOne := decode[MoveJSON](t, w)
	if !movedOne.Series.Private || movedOne.Created == nil || !movedOne.Created.Private {
		t.Fatalf("move one = %+v, want series and created one-off both private", movedOne)
	}
	if w := do(h.asAdmin, http.MethodGet, fmt.Sprintf("/api/v1/calendar/events/%d", movedOne.Created.ID), ""); w.Code != http.StatusNotFound {
		t.Errorf("admin GET moved private one-off = %d, want 404", w.Code)
	}
	if got := drainEvents(h.events); len(got) != 1 || got[0].Data != int64(0) {
		t.Errorf("move private bus events = %+v, want calendar_changed with 0", got)
	}

	w = do(h.asAlice, http.MethodPost, movePath, `{"scope":"following","occurrenceStart":"2026-10-15T18:00:00Z","start":"2026-10-16T18:00:00Z","end":"2026-10-16T19:00:00Z"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("alice move following = %d %s", w.Code, w.Body.String())
	}
	movedFollow := decode[MoveJSON](t, w)
	if !movedFollow.Series.Private || movedFollow.Created == nil || !movedFollow.Created.Private {
		t.Fatalf("move following = %+v, want both series private", movedFollow)
	}
	if w := do(h.asAdmin, http.MethodGet, fmt.Sprintf("/api/v1/calendar/events/%d", movedFollow.Created.ID), ""); w.Code != http.StatusNotFound {
		t.Errorf("admin GET moved private following series = %d, want 404", w.Code)
	}

	// Turning private off makes the event visible to the household from then on.
	drainEvents(h.events)
	w = do(h.asAlice, http.MethodPut, privPath, `{"title":"Party is public now","start":"2026-10-01T18:00:00Z","end":"2026-10-01T19:00:00Z","private":false}`)
	if w.Code != http.StatusOK {
		t.Fatalf("alice un-privatize = %d %s", w.Code, w.Body.String())
	}
	if decode[EventJSON](t, w).Private {
		t.Error("private still true after turning it off")
	}
	if got := drainEvents(h.events); len(got) != 1 || got[0].Data != int64(0) {
		t.Errorf("un-privatize bus events = %+v, want calendar_changed with 0", got)
	}
	if got := fetch(t, h.asBob, priv.ID); got.Title != "Party is public now" || got.Private {
		t.Errorf("bob after un-privatize = %+v, want visible public event", got)
	}
	if got := fetch(t, h.asAdmin, priv.ID); got.Title != "Party is public now" {
		t.Errorf("admin after un-privatize = %+v, want visible public event", got)
	}

	// Owner deleting a private event succeeds and publishes 0 on the bus.
	drainEvents(h.events)
	if w := do(h.asAlice, http.MethodDelete, fmt.Sprintf("/api/v1/calendar/events/%d", movedOne.Created.ID), ""); w.Code != http.StatusNoContent {
		t.Fatalf("alice delete private = %d %s, want 204", w.Code, w.Body.String())
	}
	if got := drainEvents(h.events); len(got) != 1 || got[0].Data != int64(0) {
		t.Errorf("delete private bus events = %+v, want calendar_changed with 0", got)
	}
}

// TestPrivateEventValidationAndOwnershipRules checks:
// - private events cannot have no owner (400),
// - private events cannot be for the household or other people (400),
// - private events naming nobody or only their owner are allowed,
// - only the owner can turn private on or off (403 for non-owner/admin on a public event),
// - deleting an owner keeps their private events hidden from everyone rather than failing or exposing them.
func TestPrivateEventValidationAndOwnershipRules(t *testing.T) {
	h := newPrivateHarness(t)
	ctx := context.Background()

	// Naming only the owner is allowed.
	selfNamed := create(t, h.asAlice, event("Medical", `,"private":true,"people":["alice"]`))
	if !selfNamed.Private || !slices.Equal(selfNamed.People, []string{"alice"}) {
		t.Errorf("self-named private = %+v, want private for [alice]", selfNamed)
	}

	// Naming other people or the whole household is refused with 400.
	for name, extra := range map[string]string{
		"another person":      `,"private":true,"people":["bob"]`,
		"owner plus another":  `,"private":true,"people":["alice","bob"]`,
		"the whole household": `,"private":true,"household":true`,
	} {
		w := do(h.asAlice, http.MethodPost, "/api/v1/calendar/events", event("Refused", extra))
		if w.Code != http.StatusBadRequest {
			t.Errorf("create private for %s = %d %s, want 400", name, w.Code, w.Body.String())
		}
	}

	// Creating a private event with no owner is refused.
	truth := true
	if _, err := CreateEvent(ctx, CreateEventParams{
		Queries: h.database.Queries,
		Input: EventInput{
			Title: "Unowned", Start: time.Date(2026, 10, 1, 10, 0, 0, 0, time.UTC),
			End: time.Date(2026, 10, 1, 11, 0, 0, 0, time.UTC), Private: &truth,
		},
	}); !errors.Is(err, ErrInvalidEvent) {
		t.Errorf("create private with no owner: err = %v, want ErrInvalidEvent", err)
	}

	// An existing unowned public event cannot be marked private (400).
	unowned, err := CreateEvent(ctx, CreateEventParams{
		Queries: h.database.Queries,
		Input: EventInput{
			Title: "Legacy", Start: time.Date(2026, 10, 1, 10, 0, 0, 0, time.UTC),
			End: time.Date(2026, 10, 1, 11, 0, 0, 0, time.UTC),
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	unownedPath := fmt.Sprintf("/api/v1/calendar/events/%d", unowned.Event.ID)
	if w := do(h.asAdmin, http.MethodPut, unownedPath, event("Legacy", `,"private":true`)); w.Code != http.StatusBadRequest {
		t.Errorf("make unowned event private = %d %s, want 400", w.Code, w.Body.String())
	}

	// An event whose owner account was deleted also cannot be marked private (400).
	doomed := testkit.CreateUser(t, h.database, "doomed")
	asDoomed := testkit.NewTestEngine(
		testkit.WithPrincipal(accessutil.Principal{UserID: doomed.ID}),
		testkit.WithRouter(NewRouter(Deps{Database: h.database})),
	)
	doomedPublic := create(t, asDoomed, event("Old public", ""))
	doomedPrivate := create(t, asDoomed, event("Old secret", `,"private":true`))
	if err := h.database.Queries.DeleteUser(ctx, doomed.ID); err != nil {
		t.Fatalf("DeleteUser with private event failed: %v", err)
	}
	if w := do(h.asAdmin, http.MethodPut, fmt.Sprintf("/api/v1/calendar/events/%d", doomedPublic.ID), event("Old public", `,"private":true`)); w.Code != http.StatusBadRequest {
		t.Errorf("make deleted-owner event private = %d %s, want 400", w.Code, w.Body.String())
	}
	// The deleted user's private event stays hidden from everyone (even admin).
	if w := do(h.asAdmin, http.MethodGet, fmt.Sprintf("/api/v1/calendar/events/%d", doomedPrivate.ID), ""); w.Code != http.StatusNotFound {
		t.Errorf("admin GET deleted-owner private event = %d, want 404", w.Code)
	}

	// Only the owner can turn private on for a public event (bob and admin both get 403).
	alicePub := create(t, h.asAlice, event("Alice public", ""))
	alicePubPath := fmt.Sprintf("/api/v1/calendar/events/%d", alicePub.ID)
	for name, eng := range map[string]*gin.Engine{"bob": h.asBob, "admin": h.asAdmin} {
		if w := do(eng, http.MethodPut, alicePubPath, event("Alice public", `,"private":true`)); w.Code != http.StatusForbidden {
			t.Errorf("%s turning alice's public event private = %d %s, want 403", name, w.Code, w.Body.String())
		}
	}
	// Non-owner can still edit a public event without changing private.
	if w := do(h.asBob, http.MethodPut, alicePubPath, event("Alice public edited", "")); w.Code != http.StatusOK {
		t.Errorf("bob editing alice's public event = %d %s, want 200", w.Code, w.Body.String())
	}

	// Updating a private event to add another person or household is refused
	// unless private is turned off in the same update.
	selfPath := fmt.Sprintf("/api/v1/calendar/events/%d", selfNamed.ID)
	if w := do(h.asAlice, http.MethodPut, selfPath, event("Medical", `,"people":["bob"]`)); w.Code != http.StatusBadRequest {
		t.Errorf("add bob to private event = %d %s, want 400", w.Code, w.Body.String())
	}
	if w := do(h.asAlice, http.MethodPut, selfPath, event("Medical", `,"household":true`)); w.Code != http.StatusBadRequest {
		t.Errorf("make private event household = %d %s, want 400", w.Code, w.Body.String())
	}
	if w := do(h.asAlice, http.MethodPut, selfPath, event("Medical", `,"private":false,"people":["bob"]`)); w.Code != http.StatusOK {
		t.Errorf("un-privatize and assign bob = %d %s, want 200", w.Code, w.Body.String())
	}
	// Now that it names bob, turning private back on without clearing people is refused.
	if w := do(h.asAlice, http.MethodPut, selfPath, event("Medical", `,"private":true`)); w.Code != http.StatusBadRequest {
		t.Errorf("privatize event naming bob = %d %s, want 400", w.Code, w.Body.String())
	}
	// Clearing people to only alice while turning private back on succeeds.
	if w := do(h.asAlice, http.MethodPut, selfPath, event("Medical", `,"private":true,"people":["alice"]`)); w.Code != http.StatusOK {
		t.Errorf("privatize and narrow to alice = %d %s, want 200", w.Code, w.Body.String())
	}

	// Event.Reminds never reminds another account of a private event even with everyone=true.
	privEv := Event{OwnerID: h.alice.ID, Private: true}
	if !privEv.Reminds(h.alice.ID, false) {
		t.Error("private event does not remind its owner")
	}
	if privEv.Reminds(h.admin.ID, true) || privEv.Reminds(h.bob.ID, true) {
		t.Error("private event reminded another account when everyone=true")
	}
}

// TestPrivateEventDisplaySessionPhotoFrame checks that on a shared photo frame,
// a private event appears only when its owner is the person showing on the
// frame — never on another account's or admin's display session (#4840).
func TestPrivateEventDisplaySessionPhotoFrame(t *testing.T) {
	h := newPrivateHarness(t)
	ctx := context.Background()
	day := time.Date(2026, 12, 14, 9, 0, 0, 0, time.UTC)
	truth := true

	if _, err := CreateEvent(ctx, CreateEventParams{
		Queries: h.database.Queries, CreatedBy: h.alice.ID,
		Input: EventInput{Title: "Alice secret", Notes: "hidden note", Start: day, End: day.Add(time.Hour), Private: &truth},
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := CreateEvent(ctx, CreateEventParams{
		Queries: h.database.Queries, CreatedBy: h.bob.ID,
		Input: EventInput{Title: "Bob secret", Notes: "bob note", Start: day, End: day.Add(time.Hour), Private: &truth},
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := CreateEvent(ctx, CreateEventParams{
		Queries: h.database.Queries, CreatedBy: h.alice.ID,
		Input: EventInput{Title: "Family brunch", Start: day, End: day.Add(time.Hour), People: &People{Household: true}},
	}); err != nil {
		t.Fatal(err)
	}

	const listPath = "/api/v1/calendar/events?from=2026-12-14T00:00:00Z&to=2026-12-15T00:00:00Z"
	titlesFor := func(userID int64) []string {
		t.Helper()
		display, err := authutil.NewDisplaySession(ctx, h.database.Queries, userID)
		if err != nil {
			t.Fatal(err)
		}
		w := testkit.DoBearer(h.authEngine, http.MethodGet, listPath, display, nil)
		if w.Code != http.StatusOK {
			t.Fatalf("display list = %d %s, want 200", w.Code, w.Body.String())
		}
		var titles []string
		for _, e := range decode[EventListJSON](t, w).Events {
			if e.Notes != "" {
				t.Errorf("display session leaked notes %q on %q", e.Notes, e.Title)
			}
			titles = append(titles, e.Title)
		}
		slices.Sort(titles)
		return titles
	}

	if got := titlesFor(h.alice.ID); !slices.Equal(got, []string{"Alice secret", "Family brunch"}) {
		t.Errorf("alice frame sees %v, want Alice secret and Family brunch", got)
	}
	if got := titlesFor(h.bob.ID); !slices.Equal(got, []string{"Bob secret", "Family brunch"}) {
		t.Errorf("bob frame sees %v, want Bob secret and Family brunch", got)
	}
	if got := titlesFor(h.admin.ID); !slices.Equal(got, []string{"Family brunch"}) {
		t.Errorf("admin frame sees %v, want only Family brunch", got)
	}
}

// TestPrivateEventICalImportIsolation checks that importing an .ics file as
// another account cannot update, cancel, collide with, or detect a private
// event belonging to someone else (#4840).
func TestPrivateEventICalImportIsolation(t *testing.T) {
	h := newPrivateHarness(t)
	ctx := context.Background()

	const uidICS = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:shared-uid-1\r\nSUMMARY:Private doctor\r\nDTSTART:20261101T140000Z\r\nDTEND:20261101T150000Z\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
	if _, err := ImportICal(ctx, ImportICalParams{
		Database: h.database, Reader: strings.NewReader(uidICS), CreatedBy: h.alice.ID,
	}); err != nil {
		t.Fatal(err)
	}
	aliceEvents := decode[EventListJSON](t, do(h.asAlice, http.MethodGet, "/api/v1/calendar/events?from=2026-11-01T00:00:00Z&to=2026-11-02T00:00:00Z", "")).Events
	if len(aliceEvents) != 1 {
		t.Fatalf("alice imported events = %+v, want 1", aliceEvents)
	}
	privID := aliceEvents[0].ID
	if w := do(h.asAlice, http.MethodPut, fmt.Sprintf("/api/v1/calendar/events/%d", privID),
		`{"title":"Private doctor","start":"2026-11-01T14:00:00Z","end":"2026-11-01T15:00:00Z","private":true}`); w.Code != http.StatusOK {
		t.Fatalf("make imported event private = %d %s", w.Code, w.Body.String())
	}

	// Admin sending STATUS:CANCELLED with the same UID cannot delete Alice's private event.
	const cancelICS = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:shared-uid-1\r\nSTATUS:CANCELLED\r\nSUMMARY:Private doctor\r\nDTSTART:20261101T140000Z\r\nDTEND:20261101T150000Z\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
	res, err := ImportICal(ctx, ImportICalParams{
		Database: h.database, Reader: strings.NewReader(cancelICS), CreatedBy: h.admin.ID,
	})
	if err != nil {
		t.Fatalf("admin cancel import: %v", err)
	}
	if res.Removed != 0 || res.Skipped.Cancelled != 1 {
		t.Errorf("admin cancel import = %+v, want removed=0 cancelled=1", res)
	}
	if got := fetch(t, h.asAlice, privID); got.Title != "Private doctor" || !got.Private {
		t.Errorf("alice event after admin cancel = %+v, want untouched", got)
	}

	// Bob importing an event with the exact same UID does not overwrite Alice's
	// private event or fail with a unique constraint error.
	const overwriteICS = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:shared-uid-1\r\nSUMMARY:Bob copy\r\nDTSTART:20261101T140000Z\r\nDTEND:20261101T150000Z\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
	res, err = ImportICal(ctx, ImportICalParams{
		Database: h.database, Reader: strings.NewReader(overwriteICS), CreatedBy: h.bob.ID,
	})
	if err != nil {
		t.Fatalf("bob same-uid import: %v", err)
	}
	if res.Imported != 1 || res.Updated != 0 {
		t.Errorf("bob same-uid import = %+v, want imported=1 updated=0", res)
	}
	if got := fetch(t, h.asAlice, privID); got.Title != "Private doctor" || !got.Private {
		t.Errorf("alice event after bob import = %+v, want untouched", got)
	}

	// ExportICal directly with ViewerID 0 omits private events.
	var out bytes.Buffer
	if _, err := ExportICal(ctx, ExportICalParams{Queries: h.database.Queries, Writer: &out}); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(out.String(), "Private doctor") {
		t.Errorf("ExportICal(ViewerID=0) leaked private event:\n%s", out.String())
	}
}

func TestPrivateEventsSearchAndScopedOccurrences(t *testing.T) {
	h := newPrivateHarness(t)

	w := do(h.asAlice, http.MethodPost, "/api/v1/calendar/events",
		`{"title":"Secret therapy","start":"2026-10-05T15:00:00Z","end":"2026-10-05T16:00:00Z","timeZone":"UTC","repeat":"weekly","private":true}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("alice create private series = %d %s", w.Code, w.Body.String())
	}
	series := decode[EventJSON](t, w)

	// Search returns Alice's private series only to Alice, never Bob or Admin.
	if w := do(h.asAlice, http.MethodGet, "/api/v1/calendar/events/search?q=therapy", ""); w.Code != http.StatusOK || len(decode[SearchResultsJSON](t, w).Results) != 1 {
		t.Fatalf("alice search = %d %s, want 1 result", w.Code, w.Body.String())
	}
	for name, eng := range map[string]*gin.Engine{"bob": h.asBob, "admin": h.asAdmin} {
		if w := do(eng, http.MethodGet, "/api/v1/calendar/events/search?q=therapy", ""); w.Code != http.StatusOK || len(decode[SearchResultsJSON](t, w).Results) != 0 {
			t.Errorf("%s search = %d %s, want 0 results", name, w.Code, w.Body.String())
		}
	}

	// Non-owners (including admin) get 404 on scoped update and delete.
	occURL := fmt.Sprintf("/api/v1/calendar/events/%d/occurrence?scope=one&occurrenceStart=2026-10-12T15:00:00Z", series.ID)
	for name, eng := range map[string]*gin.Engine{"bob": h.asBob, "admin": h.asAdmin} {
		if w := do(eng, http.MethodPut, occURL,
			`{"title":"Hacked","start":"2026-10-12T16:00:00Z","end":"2026-10-12T17:00:00Z","timeZone":"UTC"}`); w.Code != http.StatusNotFound {
			t.Errorf("%s scoped update = %d %s, want 404", name, w.Code, w.Body.String())
		}
		if w := do(eng, http.MethodDelete, occURL, ""); w.Code != http.StatusNotFound {
			t.Errorf("%s scoped delete = %d %s, want 404", name, w.Code, w.Body.String())
		}
	}

	// Owner's scoped update keeps the split one-off private.
	w = do(h.asAlice, http.MethodPut, occURL,
		`{"title":"Secret therapy moved","start":"2026-10-12T16:00:00Z","end":"2026-10-12T17:00:00Z","timeZone":"UTC"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("alice scoped update = %d %s", w.Code, w.Body.String())
	}
	upd := decode[OccurrenceChangeJSON](t, w)
	if upd.Created == nil || !upd.Created.Private {
		t.Errorf("scoped update created = %+v, want private one-off", upd.Created)
	}

	// Owner's scoped delete succeeds.
	delURL := fmt.Sprintf("/api/v1/calendar/events/%d/occurrence?scope=one&occurrenceStart=2026-10-19T15:00:00Z", series.ID)
	if w := do(h.asAlice, http.MethodDelete, delURL, ""); w.Code != http.StatusOK {
		t.Fatalf("alice scoped delete = %d %s", w.Code, w.Body.String())
	}
}
