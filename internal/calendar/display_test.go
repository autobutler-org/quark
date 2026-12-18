package calendar

import (
	"context"
	"net/http"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/authutil"
)

// A photo frame's display session (#3435) may list calendar events for its dashboard (#4719), but only the events its
// own account created, never a housemate's on the shared household calendar (#3438), and without their notes. It still
// cannot change the calendar or read anything else in it.
func TestDisplaySessionListsOnlyItsOwnEvents(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	ann, setup := testkit.CreateAdmin(t, database, "ann", "ann-password", nil)
	bob := testkit.CreateUser(t, database, "bob")
	day := time.Date(2026, 12, 14, 9, 0, 0, 0, time.UTC)
	for _, e := range []struct {
		owner int64
		title string
	}{{ann.ID, "Dentist"}, {bob.ID, "Bob's surprise party"}} {
		if _, err := CreateEvent(ctx, CreateEventParams{
			Queries:   database.Queries,
			Input:     EventInput{Title: e.title, Notes: "bring the card", Start: day, End: day.Add(time.Hour), Repeat: "none"},
			CreatedBy: e.owner,
		}); err != nil {
			t.Fatal(err)
		}
	}
	display, err := authutil.NewDisplaySession(ctx, database.Queries, ann.ID)
	if err != nil {
		t.Fatal(err)
	}
	engine := testkit.NewAuthEngine(t, middleware.Config{Database: database}, NewRouter(Deps{Database: database}))
	const list = "/api/v0/calendar/events?from=2026-12-14T00:00:00Z&to=2026-12-16T00:00:00Z"

	w := testkit.DoBearer(engine, http.MethodGet, list, display, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("display lists events = %d %s, want 200", w.Code, w.Body.String())
	}
	got := decode[EventListJSON](t, w).Events
	if len(got) != 1 || got[0].Title != "Dentist" || !got[0].Mine {
		t.Fatalf("display got %+v, want only ann's own event", got)
	}
	if got[0].Notes != "" {
		t.Errorf("display got notes %q, want none", got[0].Notes)
	}

	// Ann's own app still sees the whole household calendar, notes included.
	w = testkit.DoBearer(engine, http.MethodGet, list, setup.SessionToken, nil)
	if all := decode[EventListJSON](t, w).Events; w.Code != http.StatusOK || len(all) != 2 || all[0].Notes == "" {
		t.Errorf("ann's own session got %d %+v, want both events with notes", w.Code, all)
	}

	for _, r := range []struct{ method, path string }{
		{http.MethodGet, "/api/v0/calendar/events/search?q=dentist"},
		{http.MethodGet, "/api/v0/calendar/events/deleted"},
		{http.MethodGet, "/api/v0/calendar/events/1"},
		{http.MethodPost, "/api/v0/calendar/events"},
		{http.MethodPost, "/api/v0/calendar/events/1/restore"},
		{http.MethodDelete, "/api/v0/calendar/events/1"},
		{http.MethodGet, "/api/v0/calendar/ical"},
		{http.MethodGet, "/api/v0/calendar/ical/link"},
		{http.MethodPost, "/api/v0/calendar/ical/link"},
		{http.MethodDelete, "/api/v0/calendar/ical/link"},
	} {
		if w := testkit.DoBearer(engine, r.method, r.path, display, nil); w.Code != http.StatusForbidden {
			t.Errorf("display %s %s = %d, want 403", r.method, r.path, w.Code)
		}
	}

	// Soft-deleting Ann's event removes it from the photo frame's list too (#4828).
	if err := DeleteEvent(ctx, DeleteEventParams{Queries: database.Queries, ID: got[0].ID, DeletedBy: ann.ID}); err != nil {
		t.Fatal(err)
	}
	w = testkit.DoBearer(engine, http.MethodGet, list, display, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("display lists events after delete = %d %s, want 200", w.Code, w.Body.String())
	}
	if after := decode[EventListJSON](t, w).Events; len(after) != 0 {
		t.Errorf("display after soft delete got %+v, want none", after)
	}
}
