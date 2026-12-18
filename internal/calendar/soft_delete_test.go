package calendar

import (
	"bytes"
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/gin-gonic/gin"
)

func TestSoftDeleteExcludesFromAllReadsAndRestores(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	bus, events := testkit.NewEventBus(t)
	alice := testkit.CreateUser(t, database, "alice")
	bob := testkit.CreateUser(t, database, "bob")

	engineFor := func(userID int64) *gin.Engine {
		return testkit.NewTestEngine(
			testkit.WithPrincipal(accessutil.Principal{UserID: userID}),
			testkit.WithSession("", "tok"),
			testkit.WithRouter(NewRouter(Deps{Database: database, EventBus: bus})),
		)
	}
	asAlice := engineFor(alice.ID)
	asBob := engineFor(bob.ID)

	// Alice creates a repeating event with reminder, people, location, notes, and excluded start.
	body := `{
		"title":"Piano lesson",
		"notes":"Bring sheet music",
		"location":"Studio B",
		"start":"2026-10-01T15:00:00Z",
		"end":"2026-10-01T16:00:00Z",
		"timeZone":"UTC",
		"repeat":"weekly",
		"repeatUntil":"2026-12-31T00:00:00Z",
		"excludedStarts":["2026-10-15T15:00:00Z"],
		"reminderMinutes":30,
		"colorIndex":3,
		"people":["alice","bob"]
	}`
	w := do(asAlice, http.MethodPost, "/api/v0/calendar/events", body)
	if w.Code != http.StatusCreated {
		t.Fatalf("create = %d %s, want 201", w.Code, w.Body.String())
	}
	created := decode[EventJSON](t, w)
	if !heard(events, created.ID) {
		t.Fatal("create published no calendar_changed")
	}

	// Bob deletes Alice's event (soft delete).
	path := fmt.Sprintf("/api/v0/calendar/events/%d", created.ID)
	w = do(asBob, http.MethodDelete, path, "")
	if w.Code != http.StatusNoContent {
		t.Fatalf("delete = %d %s, want 204", w.Code, w.Body.String())
	}
	if !heard(events, created.ID) {
		t.Fatal("delete published no calendar_changed")
	}

	// Range list leaves the deleted event out.
	w = do(asAlice, http.MethodGet, "/api/v0/calendar/events?from=2026-10-01T00:00:00Z&to=2026-10-10T00:00:00Z", "")
	if w.Code != http.StatusOK || len(decode[EventListJSON](t, w).Events) != 0 {
		t.Errorf("range list after delete = %d %s, want empty", w.Code, w.Body.String())
	}

	// Single read, update, move, and second delete all return 404.
	if w = do(asAlice, http.MethodGet, path, ""); w.Code != http.StatusNotFound {
		t.Errorf("GET deleted = %d, want 404", w.Code)
	}
	if w = do(asAlice, http.MethodPut, path, body); w.Code != http.StatusNotFound {
		t.Errorf("PUT deleted = %d, want 404", w.Code)
	}
	moveBody := `{"scope":"one","occurrenceStart":"2026-10-01T15:00:00Z","start":"2026-10-01T17:00:00Z","end":"2026-10-01T18:00:00Z"}`
	if w = do(asAlice, http.MethodPost, path+"/move", moveBody); w.Code != http.StatusNotFound {
		t.Errorf("POST move deleted = %d, want 404", w.Code)
	}
	if w = do(asAlice, http.MethodDelete, path, ""); w.Code != http.StatusNotFound {
		t.Errorf("second DELETE = %d, want 404", w.Code)
	}

	// iCalendar export leaves the deleted event out.
	var ics bytes.Buffer
	exported, err := ExportICal(ctx, ExportICalParams{Queries: database.Queries, Writer: &ics})
	if err != nil {
		t.Fatalf("ExportICal: %v", err)
	}
	if exported.Events != 0 || strings.Contains(ics.String(), "Piano lesson") {
		t.Errorf("ExportICal after delete exported %d events: %s", exported.Events, ics.String())
	}

	// Reminders leave the deleted event out.
	remStart := time.Date(2026, 10, 1, 14, 0, 0, 0, time.UTC)
	rems, err := ListReminders(ctx, ListRemindersParams{
		Queries: database.Queries,
		From:    remStart,
		To:      remStart.Add(2 * time.Hour),
	})
	if err != nil {
		t.Fatalf("ListReminders: %v", err)
	}
	if len(rems) != 0 {
		t.Errorf("ListReminders after delete = %+v, want none", rems)
	}

	// Alice sees the deleted event in Recently deleted with Bob as deletedBy.
	w = do(asAlice, http.MethodGet, "/api/v0/calendar/events/deleted", "")
	if w.Code != http.StatusOK {
		t.Fatalf("list deleted = %d %s, want 200", w.Code, w.Body.String())
	}
	deletedList := decode[DeletedEventListJSON](t, w).Events
	if len(deletedList) != 1 {
		t.Fatalf("deleted list = %+v, want 1 event", deletedList)
	}
	gotDel := deletedList[0]
	if gotDel.ID != created.ID || gotDel.Title != "Piano lesson" || gotDel.DeletedBy != "bob" {
		t.Errorf("deleted item = %+v, want id=%d title=Piano lesson deletedBy=bob", gotDel, created.ID)
	}
	if _, err := time.Parse(time.RFC3339, gotDel.DeletedAt); err != nil {
		t.Errorf("deletedAt %q is not RFC 3339: %v", gotDel.DeletedAt, err)
	}

	// Alice restores the event Bob deleted; anyone who could see it can restore it.
	w = do(asAlice, http.MethodPost, path+"/restore", "")
	if w.Code != http.StatusOK {
		t.Fatalf("restore = %d %s, want 200", w.Code, w.Body.String())
	}
	if !heard(events, created.ID) {
		t.Fatal("restore published no calendar_changed")
	}
	restored := decode[EventJSON](t, w)
	if restored.Title != created.Title ||
		restored.Notes != created.Notes ||
		restored.Location != created.Location ||
		restored.Repeat != created.Repeat ||
		restored.Start != created.Start ||
		restored.End != created.End ||
		len(restored.ExcludedStarts) != 1 ||
		len(restored.People) != 2 ||
		restored.Owner != "alice" {
		t.Errorf("restored = %+v, want exact match with %+v", restored, created)
	}

	// Restoring again (now live) returns 404; missing id returns 404; bad id returns 400.
	if w = do(asAlice, http.MethodPost, path+"/restore", ""); w.Code != http.StatusNotFound {
		t.Errorf("restore live event = %d, want 404", w.Code)
	}
	if w = do(asAlice, http.MethodPost, "/api/v0/calendar/events/999999/restore", ""); w.Code != http.StatusNotFound {
		t.Errorf("restore missing event = %d, want 404", w.Code)
	}
	if w = do(asAlice, http.MethodPost, "/api/v0/calendar/events/nope/restore", ""); w.Code != http.StatusBadRequest {
		t.Errorf("restore bad id = %d, want 400", w.Code)
	}

	// Deleted list is now empty, and the event is back in range list, ExportICal, and ListReminders.
	w = do(asAlice, http.MethodGet, "/api/v0/calendar/events/deleted", "")
	if len(decode[DeletedEventListJSON](t, w).Events) != 0 {
		t.Errorf("deleted list after restore should be empty")
	}
	w = do(asAlice, http.MethodGet, "/api/v0/calendar/events?from=2026-10-01T00:00:00Z&to=2026-10-10T00:00:00Z", "")
	if len(decode[EventListJSON](t, w).Events) != 1 {
		t.Errorf("range list after restore should contain the restored event")
	}
	ics.Reset()
	if exported, err := ExportICal(ctx, ExportICalParams{Queries: database.Queries, Writer: &ics}); err != nil || exported.Events != 1 {
		t.Errorf("ExportICal after restore = %d, %v, want 1", exported.Events, err)
	}
	if rems, err := ListReminders(ctx, ListRemindersParams{Queries: database.Queries, From: remStart, To: remStart.Add(2 * time.Hour)}); err != nil || len(rems) != 1 {
		t.Errorf("ListReminders after restore = %d, %v, want 1", len(rems), err)
	}
}

func TestListDeletedEventsNewestFirst(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	alice := testkit.CreateUser(t, database, "alice")
	bob := testkit.CreateUser(t, database, "bob")

	day := time.Date(2026, 11, 1, 10, 0, 0, 0, time.UTC)
	mk := func(title string) int64 {
		res, err := CreateEvent(ctx, CreateEventParams{
			Queries:   database.Queries,
			Input:     EventInput{Title: title, Start: day, End: day.Add(time.Hour)},
			CreatedBy: alice.ID,
		})
		if err != nil {
			t.Fatal(err)
		}
		return res.Event.ID
	}
	first := mk("First deleted")
	second := mk("Second deleted")
	third := mk("Third deleted")

	if err := DeleteEvent(ctx, DeleteEventParams{Queries: database.Queries, ID: first, DeletedBy: alice.ID}); err != nil {
		t.Fatal(err)
	}
	// Space deletes by 2ms so deleted_at strictly increases.
	time.Sleep(2 * time.Millisecond)
	if err := DeleteEvent(ctx, DeleteEventParams{Queries: database.Queries, ID: second, DeletedBy: bob.ID}); err != nil {
		t.Fatal(err)
	}
	time.Sleep(2 * time.Millisecond)
	if err := DeleteEvent(ctx, DeleteEventParams{Queries: database.Queries, ID: third, DeletedBy: alice.ID}); err != nil {
		t.Fatal(err)
	}

	got, err := ListDeletedEvents(ctx, ListDeletedEventsParams{Queries: database.Queries})
	if err != nil {
		t.Fatalf("ListDeletedEvents: %v", err)
	}
	if len(got.Events) != 3 {
		t.Fatalf("got %d deleted events, want 3", len(got.Events))
	}
	wantOrder := []struct {
		id        int64
		deletedBy string
	}{
		{third, "alice"},
		{second, "bob"},
		{first, "alice"},
	}
	for i, want := range wantOrder {
		if got.Events[i].ID != want.id || got.Events[i].DeletedByName != want.deletedBy {
			t.Errorf("deleted[%d] = (id=%d, by=%q), want (id=%d, by=%q)",
				i, got.Events[i].ID, got.Events[i].DeletedByName, want.id, want.deletedBy)
		}
	}
}

func TestICalReimportAfterSoftDeleteCreatesNewEvent(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	alice := testkit.CreateUser(t, database, "alice")

	ics := strings.Join([]string{
		"BEGIN:VCALENDAR",
		"VERSION:2.0",
		"BEGIN:VEVENT",
		"UID:dentist-2026@example.com",
		"SUMMARY:Dentist",
		"DTSTART:20261110T140000Z",
		"DTEND:20261110T150000Z",
		"END:VEVENT",
		"END:VCALENDAR",
		"",
	}, "\r\n")

	firstImport, err := ImportICal(ctx, ImportICalParams{
		Database:  database,
		Reader:    strings.NewReader(ics),
		CreatedBy: alice.ID,
	})
	if err != nil || firstImport.Imported != 1 {
		t.Fatalf("first import = %+v, %v, want Imported=1", firstImport, err)
	}

	cal, err := database.Queries.GetDefaultCalendar(ctx)
	if err != nil {
		t.Fatalf("GetDefaultCalendar: %v", err)
	}
	events, err := database.Queries.ListCalendarEvents(ctx, db.ListCalendarEventsParams{CalendarID: cal.ID, ViewerID: alice.ID})
	if err != nil || len(events) != 1 {
		t.Fatalf("stored = %d, %v, want 1", len(events), err)
	}
	originalID := events[0].CalendarEvent.ID

	// Soft-delete the imported event.
	if err := DeleteEvent(ctx, DeleteEventParams{Queries: database.Queries, ID: originalID, DeletedBy: alice.ID}); err != nil {
		t.Fatalf("DeleteEvent: %v", err)
	}

	// Re-importing the same .ics treats the deleted event as absent and adds it as new.
	secondImport, err := ImportICal(ctx, ImportICalParams{
		Database:  database,
		Reader:    strings.NewReader(ics),
		CreatedBy: alice.ID,
	})
	if err != nil {
		t.Fatalf("second import: %v", err)
	}
	if secondImport.Imported != 1 || secondImport.Updated != 0 || secondImport.Unchanged != 0 {
		t.Errorf("second import = %+v, want Imported=1 Updated=0 Unchanged=0", secondImport)
	}

	live, err := database.Queries.ListCalendarEvents(ctx, db.ListCalendarEventsParams{CalendarID: cal.ID, ViewerID: alice.ID})
	if err != nil || len(live) != 1 || live[0].CalendarEvent.ID == originalID {
		t.Fatalf("live after reimport = %+v, %v, want 1 new event with id != %d", live, err, originalID)
	}

	// Restoring the original deleted event still succeeds without a UID conflict.
	restored, err := RestoreEvent(ctx, RestoreEventParams{Queries: database.Queries, ID: originalID})
	if err != nil {
		t.Fatalf("RestoreEvent after reimport: %v", err)
	}
	if restored.Event.ID != originalID || restored.Event.ICalUID != "" {
		t.Errorf("restored = (id=%d, uid=%q), want id=%d uid cleared", restored.Event.ID, restored.Event.ICalUID, originalID)
	}
}

func TestPurgeDeletedEventsRetentionWindow(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	alice := testkit.CreateUser(t, database, "alice")

	day := time.Date(2026, 12, 1, 9, 0, 0, 0, time.UTC)
	mk := func(title string) int64 {
		res, err := CreateEvent(ctx, CreateEventParams{
			Queries:   database.Queries,
			Input:     EventInput{Title: title, Start: day, End: day.Add(time.Hour)},
			CreatedBy: alice.ID,
		})
		if err != nil {
			t.Fatal(err)
		}
		return res.Event.ID
	}
	liveID := mk("Still live")
	deletedID := mk("Deleted event")

	if err := DeleteEvent(ctx, DeleteEventParams{Queries: database.Queries, ID: deletedID, DeletedBy: alice.ID}); err != nil {
		t.Fatal(err)
	}
	delList, err := ListDeletedEvents(ctx, ListDeletedEventsParams{Queries: database.Queries})
	if err != nil || len(delList.Events) != 1 {
		t.Fatalf("ListDeletedEvents = %+v, %v", delList, err)
	}
	deletedAt := delList.Events[0].DeletedAt

	// At 29 days 23 hours: kept.
	res, err := PurgeDeletedEvents(ctx, PurgeDeletedEventsParams{
		Queries: database.Queries,
		Now:     func() time.Time { return deletedAt.Add(DeletedRetention - time.Hour) },
	})
	if err != nil || res.Purged != 0 {
		t.Fatalf("purge at 29d23h = %+v, %v, want 0", res, err)
	}

	// At exactly 30 days (deleted_at == cutoff): still kept (strictly older than 30 days).
	res, err = PurgeDeletedEvents(ctx, PurgeDeletedEventsParams{
		Queries: database.Queries,
		Now:     func() time.Time { return deletedAt.Add(DeletedRetention) },
	})
	if err != nil || res.Purged != 0 {
		t.Fatalf("purge at exact 30d = %+v, %v, want 0", res, err)
	}

	// Past 30 days: permanently removed.
	res, err = PurgeDeletedEvents(ctx, PurgeDeletedEventsParams{
		Queries: database.Queries,
		Now:     func() time.Time { return deletedAt.Add(DeletedRetention + time.Second) },
	})
	if err != nil || res.Purged != 1 {
		t.Fatalf("purge past 30d = %+v, %v, want 1", res, err)
	}

	// Gone from deleted list and cannot be restored.
	delList, err = ListDeletedEvents(ctx, ListDeletedEventsParams{Queries: database.Queries})
	if err != nil || len(delList.Events) != 0 {
		t.Errorf("ListDeletedEvents after purge = %+v, %v, want empty", delList, err)
	}
	if _, err := RestoreEvent(ctx, RestoreEventParams{Queries: database.Queries, ID: deletedID}); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("RestoreEvent after purge = %v, want sql.ErrNoRows", err)
	}

	// Live event was untouched.
	if _, err := GetEvent(ctx, GetEventParams{Queries: database.Queries, ID: liveID}); err != nil {
		t.Errorf("GetEvent live after purge = %v, want nil", err)
	}
}
