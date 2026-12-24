package calendar

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/gin-gonic/gin"
)

type phoneSyncHarness struct {
	database               *db.DatabaseSqlc
	bus                    *eventbus.Bus
	events                 <-chan eventbus.Event
	alice, bob, carol, adm db.User
	asAlice, asBob         *gin.Engine
	asCarol, asAdmin       *gin.Engine
}

func newPhoneSyncHarness(t *testing.T) phoneSyncHarness {
	t.Helper()
	database := dbtest.NewDB(t)
	bus, events := testkit.NewEventBus(t)
	adm, _ := testkit.CreateAdmin(t, database, "admin", "admin-password", nil)
	alice := testkit.CreateUser(t, database, "alice")
	bob := testkit.CreateUser(t, database, "bob")
	carol := testkit.CreateUser(t, database, "carol")

	r := NewRouter(Deps{Database: database, EventBus: bus})
	engineAs := func(u db.User, isAdmin bool) *gin.Engine {
		return testkit.NewTestEngine(
			testkit.WithPrincipal(accessutil.Principal{UserID: u.ID, IsAdmin: isAdmin}),
			testkit.WithSession(u.Username, "tok"),
			testkit.WithRouter(r),
		)
	}
	return phoneSyncHarness{
		database: database,
		bus:      bus,
		events:   events,
		alice:    alice,
		bob:      bob,
		carol:    carol,
		adm:      adm,
		asAlice:  engineAs(alice, false),
		asBob:    engineAs(bob, false),
		asCarol:  engineAs(carol, false),
		asAdmin:  engineAs(adm, true),
	}
}

func syncReq(t *testing.T, engine *gin.Engine, cursor string, includeEveryone, includePrivate bool) SyncEventsJSON {
	t.Helper()
	q := url.Values{}
	if cursor != "" {
		q.Set("cursor", cursor)
	}
	if includeEveryone {
		q.Set("includeEveryone", "true")
	}
	if includePrivate {
		q.Set("includePrivate", "true")
	}
	path := "/api/v0/calendar/sync"
	if encoded := q.Encode(); encoded != "" {
		path += "?" + encoded
	}
	w := do(engine, http.MethodGet, path, "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET %s = %d %s, want 200", path, w.Code, w.Body.String())
	}
	return decode[SyncEventsJSON](t, w)
}

func eventIDs(events []EventJSON) []int64 {
	out := make([]int64, len(events))
	for i, e := range events {
		out[i] = e.ID
	}
	slices.Sort(out)
	return out
}

func TestPhoneSyncScopeAndPrivacy(t *testing.T) {
	h := newPhoneSyncHarness(t)
	ctx := context.Background()

	// Seed:
	// 1. Alice's own public event (names nobody -> for Alice)
	// 2. Household event created by Bob (for everyone)
	// 3. Bob's own public event (for Bob only)
	// 4. Alice's private event
	// 5. Bob's private event
	// 6. Followed calendar event (must never appear in sync)
	w := do(h.asAlice, http.MethodPost, "/api/v0/calendar/events",
		`{"title":"Alice dentist","start":"2026-10-01T10:00:00Z","end":"2026-10-01T11:00:00Z"}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("create aliceEvent = %d %s", w.Code, w.Body.String())
	}
	aliceEvent := decode[EventJSON](t, w)
	if aliceEvent.SyncVersion <= 0 {
		t.Fatalf("syncVersion = %d, want > 0", aliceEvent.SyncVersion)
	}

	w = do(h.asBob, http.MethodPost, "/api/v0/calendar/events",
		`{"title":"Family dinner","start":"2026-10-02T18:00:00Z","end":"2026-10-02T20:00:00Z","household":true}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("create householdEvent = %d %s", w.Code, w.Body.String())
	}
	householdEvent := decode[EventJSON](t, w)

	w = do(h.asBob, http.MethodPost, "/api/v0/calendar/events",
		`{"title":"Bob haircut","start":"2026-10-03T14:00:00Z","end":"2026-10-03T15:00:00Z","people":["bob"]}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("create bobEvent = %d %s", w.Code, w.Body.String())
	}
	bobEvent := decode[EventJSON](t, w)

	w = do(h.asAlice, http.MethodPost, "/api/v0/calendar/events",
		`{"title":"Alice private","start":"2026-10-04T09:00:00Z","end":"2026-10-04T10:00:00Z","private":true}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("create alicePrivate = %d %s", w.Code, w.Body.String())
	}
	alicePrivate := decode[EventJSON](t, w)

	w = do(h.asBob, http.MethodPost, "/api/v0/calendar/events",
		`{"title":"Bob private","start":"2026-10-05T09:00:00Z","end":"2026-10-05T10:00:00Z","private":true}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("create bobPrivate = %d %s", w.Code, w.Body.String())
	}
	bobPrivate := decode[EventJSON](t, w)

	// Insert a followed calendar and one event on it directly.
	followedCal, err := h.database.Queries.CreateFollowedCalendar(ctx, db.CreateFollowedCalendarParams{
		Name:       "School",
		Url:        "https://example.com/school.ics",
		AddedBy:    sql.NullInt64{Int64: h.alice.ID, Valid: true},
		ColorIndex: 1,
	})
	if err != nil {
		t.Fatalf("CreateFollowedCalendar: %v", err)
	}
	if _, err := h.database.Queries.CreateCalendarEvent(ctx, db.CreateCalendarEventParams{
		CalendarID:     followedCal.ID,
		Title:          "School assembly",
		StartsAt:       "2026-10-06T09:00:00Z",
		EndsAt:         "2026-10-06T10:00:00Z",
		Repeat:         string(RepeatNone),
		RepeatInterval: 1,
		ExternalUid:    "school-1",
	}); err != nil {
		t.Fatalf("CreateCalendarEvent followed: %v", err)
	}

	// Default scope for Alice: only Alice's public event + household event.
	got := syncReq(t, h.asAlice, "", false, false)
	if got.Reset || got.Cursor == "" || len(got.RemovedIDs) != 0 {
		t.Fatalf("alice default initial = %+v, want reset=false, non-empty cursor, empty removedIds", got)
	}
	want := []int64{aliceEvent.ID, householdEvent.ID}
	slices.Sort(want)
	if ids := eventIDs(got.Events); !slices.Equal(ids, want) {
		t.Errorf("alice default ids = %v, want %v", ids, want)
	}

	// Alice with includePrivate=true: adds alicePrivate, still excludes bobEvent, bobPrivate, followed.
	got = syncReq(t, h.asAlice, "", false, true)
	want = []int64{aliceEvent.ID, householdEvent.ID, alicePrivate.ID}
	slices.Sort(want)
	if ids := eventIDs(got.Events); !slices.Equal(ids, want) {
		t.Errorf("alice includePrivate ids = %v, want %v", ids, want)
	}

	// Alice with includeEveryone=true, includePrivate=false: all public household events, no private, no followed.
	got = syncReq(t, h.asAlice, "", true, false)
	want = []int64{aliceEvent.ID, householdEvent.ID, bobEvent.ID}
	slices.Sort(want)
	if ids := eventIDs(got.Events); !slices.Equal(ids, want) {
		t.Errorf("alice includeEveryone ids = %v, want %v", ids, want)
	}

	// Admin with includeEveryone=true, includePrivate=true: still NEVER sees Alice's or Bob's private events or followed events.
	got = syncReq(t, h.asAdmin, "", true, true)
	want = []int64{aliceEvent.ID, householdEvent.ID, bobEvent.ID}
	slices.Sort(want)
	if ids := eventIDs(got.Events); !slices.Equal(ids, want) {
		t.Errorf("admin includeEveryone+includePrivate ids = %v, want %v (must never expose private events)", ids, want)
	}

	// Bob creating a brand-new private event must not show up in Alice's or Admin's incremental delta at all.
	aliceCur := syncReq(t, h.asAlice, "", true, true).Cursor
	adminCur := syncReq(t, h.asAdmin, "", true, true).Cursor
	w = do(h.asBob, http.MethodPost, "/api/v0/calendar/events",
		`{"title":"Bob secret 2","start":"2026-10-07T09:00:00Z","end":"2026-10-07T10:00:00Z","private":true}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("create bob secret 2 = %d %s", w.Code, w.Body.String())
	}
	bobSecret2 := decode[EventJSON](t, w)

	if delta := syncReq(t, h.asAlice, aliceCur, true, true); len(delta.Events) != 0 || len(delta.RemovedIDs) != 0 || delta.Reset {
		t.Errorf("alice saw bob's new private event: %+v", delta)
	}
	if delta := syncReq(t, h.asAdmin, adminCur, true, true); len(delta.Events) != 0 || len(delta.RemovedIDs) != 0 || delta.Reset {
		t.Errorf("admin saw bob's new private event: %+v", delta)
	}
	// Soft-deleting Bob's private event must not appear in Alice's or Admin's removedIds either.
	if w := do(h.asBob, http.MethodDelete, fmt.Sprintf("/api/v0/calendar/events/%d", bobPrivate.ID), ""); w.Code != http.StatusNoContent {
		t.Fatalf("delete bobPrivate = %d", w.Code)
	}
	if delta := syncReq(t, h.asAlice, aliceCur, true, true); len(delta.Events) != 0 || len(delta.RemovedIDs) != 0 {
		t.Errorf("alice saw bob's deleted private event: %+v", delta)
	}
	if delta := syncReq(t, h.asAdmin, adminCur, true, true); len(delta.Events) != 0 || len(delta.RemovedIDs) != 0 {
		t.Errorf("admin saw bob's deleted private event: %+v", delta)
	}
	// Bob himself DOES see bobPrivate in removedIds and bobSecret2 in events.
	bobInit := syncReq(t, h.asBob, "", false, true)
	if !slices.Contains(eventIDs(bobInit.Events), bobSecret2.ID) || slices.Contains(eventIDs(bobInit.Events), bobPrivate.ID) {
		t.Errorf("bob events = %v, want %d present and %d absent", eventIDs(bobInit.Events), bobSecret2.ID, bobPrivate.ID)
	}
}

func TestPhoneSyncPrivateFlipTombstoneAndRevert(t *testing.T) {
	h := newPhoneSyncHarness(t)

	// Alice creates a public event visible to everyone.
	w := do(h.asAlice, http.MethodPost, "/api/v0/calendar/events",
		`{"title":"Doctor","start":"2026-10-10T10:00:00Z","end":"2026-10-10T11:00:00Z"}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("create = %d %s", w.Code, w.Body.String())
	}
	ev := decode[EventJSON](t, w)

	bobInit := syncReq(t, h.asBob, "", true, false)
	adminInit := syncReq(t, h.asAdmin, "", true, true)
	carolInit := syncReq(t, h.asCarol, "", true, false)
	aliceNoPriv := syncReq(t, h.asAlice, "", false, false)
	aliceWithPriv := syncReq(t, h.asAlice, "", false, true)

	if !slices.Contains(eventIDs(bobInit.Events), ev.ID) {
		t.Fatalf("bob initial missing event %d", ev.ID)
	}

	// Alice flips the event from public to private.
	w = do(h.asAlice, http.MethodPut, fmt.Sprintf("/api/v0/calendar/events/%d", ev.ID),
		`{"title":"Doctor (private)","start":"2026-10-10T10:00:00Z","end":"2026-10-10T11:00:00Z","private":true}`)
	if w.Code != http.StatusOK {
		t.Fatalf("flip to private = %d %s", w.Code, w.Body.String())
	}

	// Bob and Admin both get ev.ID in removedIds and nothing in events.
	bobDelta := syncReq(t, h.asBob, bobInit.Cursor, true, false)
	if len(bobDelta.Events) != 0 || !slices.Equal(bobDelta.RemovedIDs, []int64{ev.ID}) {
		t.Errorf("bob delta after private flip = %+v, want removedIds=[%d] and no events", bobDelta, ev.ID)
	}
	adminDelta := syncReq(t, h.asAdmin, adminInit.Cursor, true, true)
	if len(adminDelta.Events) != 0 || !slices.Equal(adminDelta.RemovedIDs, []int64{ev.ID}) {
		t.Errorf("admin delta after private flip = %+v, want removedIds=[%d] and no events", adminDelta, ev.ID)
	}

	// A second sync for Bob has nothing left to report.
	bobDelta2 := syncReq(t, h.asBob, bobDelta.Cursor, true, false)
	if len(bobDelta2.Events) != 0 || len(bobDelta2.RemovedIDs) != 0 {
		t.Errorf("bob second delta = %+v, want empty", bobDelta2)
	}

	// Alice with includePrivate=false gets ev.ID in removedIds.
	aliceNoPrivDelta := syncReq(t, h.asAlice, aliceNoPriv.Cursor, false, false)
	if len(aliceNoPrivDelta.Events) != 0 || !slices.Equal(aliceNoPrivDelta.RemovedIDs, []int64{ev.ID}) {
		t.Errorf("alice (includePrivate=false) delta = %+v, want removedIds=[%d]", aliceNoPrivDelta, ev.ID)
	}

	// Alice with includePrivate=true gets the updated private event in events and empty removedIds.
	aliceWithPrivDelta := syncReq(t, h.asAlice, aliceWithPriv.Cursor, false, true)
	if len(aliceWithPrivDelta.Events) != 1 || !aliceWithPrivDelta.Events[0].Private || len(aliceWithPrivDelta.RemovedIDs) != 0 {
		t.Errorf("alice (includePrivate=true) delta = %+v, want updated private event", aliceWithPrivDelta)
	}

	// Alice flips the event BACK to public before Carol syncs.
	w = do(h.asAlice, http.MethodPut, fmt.Sprintf("/api/v0/calendar/events/%d", ev.ID),
		`{"title":"Doctor (public again)","start":"2026-10-10T10:00:00Z","end":"2026-10-10T11:00:00Z","private":false}`)
	if w.Code != http.StatusOK {
		t.Fatalf("flip back to public = %d %s", w.Code, w.Body.String())
	}

	// Carol (who never synced during the private window) must receive the live event in events and NOT in removedIds.
	carolDelta := syncReq(t, h.asCarol, carolInit.Cursor, true, false)
	if len(carolDelta.Events) != 1 || carolDelta.Events[0].ID != ev.ID || len(carolDelta.RemovedIDs) != 0 {
		t.Errorf("carol delta after public->private->public = %+v, want live event and empty removedIds", carolDelta)
	}
}

func TestPhoneSyncSoftDeleteRestoreAndScopeChange(t *testing.T) {
	h := newPhoneSyncHarness(t)

	// Create a household event.
	w := do(h.asAlice, http.MethodPost, "/api/v0/calendar/events",
		`{"title":"Picnic","start":"2026-10-12T12:00:00Z","end":"2026-10-12T14:00:00Z","household":true}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("create = %d %s", w.Code, w.Body.String())
	}
	ev := decode[EventJSON](t, w)

	bobSync := syncReq(t, h.asBob, "", false, false)
	if !slices.Equal(eventIDs(bobSync.Events), []int64{ev.ID}) {
		t.Fatalf("bob initial = %+v", bobSync)
	}

	// Soft-delete -> Bob's delta reports removedIds=[ev.ID].
	if w := do(h.asAlice, http.MethodDelete, fmt.Sprintf("/api/v0/calendar/events/%d", ev.ID), ""); w.Code != http.StatusNoContent {
		t.Fatalf("delete = %d %s", w.Code, w.Body.String())
	}
	afterDel := syncReq(t, h.asBob, bobSync.Cursor, false, false)
	if len(afterDel.Events) != 0 || !slices.Equal(afterDel.RemovedIDs, []int64{ev.ID}) {
		t.Fatalf("after delete = %+v, want removedIds=[%d]", afterDel, ev.ID)
	}

	// Restore -> Bob's delta brings the event back with a higher syncVersion.
	w = do(h.asAlice, http.MethodPost, fmt.Sprintf("/api/v0/calendar/events/%d/restore", ev.ID), "")
	if w.Code != http.StatusOK {
		t.Fatalf("restore = %d %s", w.Code, w.Body.String())
	}
	restored := decode[EventJSON](t, w)
	if restored.SyncVersion <= ev.SyncVersion {
		t.Errorf("restored syncVersion %d <= original %d", restored.SyncVersion, ev.SyncVersion)
	}
	afterRestore := syncReq(t, h.asBob, afterDel.Cursor, false, false)
	if len(afterRestore.Events) != 1 || afterRestore.Events[0].ID != ev.ID || len(afterRestore.RemovedIDs) != 0 {
		t.Fatalf("after restore = %+v, want event back", afterRestore)
	}

	// Change scope: event is now for Alice only -> Bob (includeEveryone=false) sees ev.ID in removedIds.
	w = do(h.asAlice, http.MethodPut, fmt.Sprintf("/api/v0/calendar/events/%d", ev.ID),
		`{"title":"Picnic","start":"2026-10-12T12:00:00Z","end":"2026-10-12T14:00:00Z","household":false,"people":["alice"]}`)
	if w.Code != http.StatusOK {
		t.Fatalf("narrow people = %d %s", w.Code, w.Body.String())
	}
	afterNarrow := syncReq(t, h.asBob, afterRestore.Cursor, false, false)
	if len(afterNarrow.Events) != 0 || !slices.Equal(afterNarrow.RemovedIDs, []int64{ev.ID}) {
		t.Fatalf("after leaving forMe scope = %+v, want removedIds=[%d]", afterNarrow, ev.ID)
	}

	// Add Bob back -> Bob receives the event again.
	w = do(h.asAlice, http.MethodPut, fmt.Sprintf("/api/v0/calendar/events/%d", ev.ID),
		`{"title":"Picnic","start":"2026-10-12T12:00:00Z","end":"2026-10-12T14:00:00Z","people":["alice","bob"]}`)
	if w.Code != http.StatusOK {
		t.Fatalf("widen people = %d %s", w.Code, w.Body.String())
	}
	afterWiden := syncReq(t, h.asBob, afterNarrow.Cursor, false, false)
	if len(afterWiden.Events) != 1 || afterWiden.Events[0].ID != ev.ID || len(afterWiden.RemovedIDs) != 0 {
		t.Fatalf("after re-entering forMe scope = %+v, want event back", afterWiden)
	}
}

func TestPhoneSyncCursorResetsAndErrors(t *testing.T) {
	h := newPhoneSyncHarness(t)
	ctx := context.Background()

	w := do(h.asAlice, http.MethodPost, "/api/v0/calendar/events",
		`{"title":"Checkup","start":"2026-10-15T10:00:00Z","end":"2026-10-15T11:00:00Z","household":true}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("create = %d %s", w.Code, w.Body.String())
	}
	ev := decode[EventJSON](t, w)

	// 1. Scope change triggers reset=true and full event list.
	initSync := syncReq(t, h.asAlice, "", false, false)
	changedScope := syncReq(t, h.asAlice, initSync.Cursor, true, false)
	if !changedScope.Reset || !slices.Equal(eventIDs(changedScope.Events), []int64{ev.ID}) || len(changedScope.RemovedIDs) != 0 {
		t.Errorf("scope change = %+v, want reset=true and full events", changedScope)
	}

	// 2. Passing another user's cursor triggers reset=true.
	otherUser := syncReq(t, h.asBob, initSync.Cursor, false, false)
	if !otherUser.Reset || !slices.Equal(eventIDs(otherUser.Events), []int64{ev.ID}) {
		t.Errorf("other user cursor = %+v, want reset=true", otherUser)
	}

	// 3. Cursor age boundary: 29d23h stays incremental; 30d triggers reset=true.
	baseNow := time.Date(2026, 11, 1, 12, 0, 0, 0, time.UTC)
	first, err := SyncEvents(ctx, SyncEventsParams{
		Database: h.database,
		CallerID: h.alice.ID,
		Now:      func() time.Time { return baseNow },
	})
	if err != nil || first.Reset {
		t.Fatalf("first SyncEvents = %+v, %v", first, err)
	}
	withinWindow, err := SyncEvents(ctx, SyncEventsParams{
		Database: h.database,
		CallerID: h.alice.ID,
		Cursor:   first.Cursor,
		Now:      func() time.Time { return baseNow.Add(DeletedRetention - time.Hour) },
	})
	if err != nil || withinWindow.Reset || len(withinWindow.Events) != 0 {
		t.Errorf("within 30d window = %+v, %v, want reset=false and empty delta", withinWindow, err)
	}
	expired, err := SyncEvents(ctx, SyncEventsParams{
		Database: h.database,
		CallerID: h.alice.ID,
		Cursor:   first.Cursor,
		Now:      func() time.Time { return baseNow.Add(DeletedRetention) },
	})
	if err != nil || !expired.Reset || len(expired.Events) != 1 || expired.Events[0].ID != ev.ID {
		t.Errorf("expired cursor = %+v, %v, want reset=true with full event set", expired, err)
	}

	// 4. Cursor sequence ahead of server watermark (e.g. after DB reset) triggers reset=true.
	futureCursor := encodeSyncCursor(syncCursor{
		Version: syncCursorVersion,
		Seq:     999999,
		Scope:   syncScopeHash(h.alice.ID, false, false),
		Issued:  baseNow.Unix(),
	})
	afterReset, err := SyncEvents(ctx, SyncEventsParams{
		Database: h.database,
		CallerID: h.alice.ID,
		Cursor:   futureCursor,
		Now:      func() time.Time { return baseNow },
	})
	if err != nil || !afterReset.Reset || len(afterReset.Events) != 1 {
		t.Errorf("future seq cursor = %+v, %v, want reset=true", afterReset, err)
	}

	// 5. Malformed cursor & bad booleans -> 400.
	for _, path := range []string{
		"/api/v0/calendar/sync?cursor=!!!not-valid!!!",
		"/api/v0/calendar/sync?cursor=e30", // valid base64 JSON "{}" with version 0
		"/api/v0/calendar/sync?includeEveryone=maybe",
		"/api/v0/calendar/sync?includePrivate=nope",
	} {
		if w := do(h.asAlice, http.MethodGet, path, ""); w.Code != http.StatusBadRequest {
			t.Errorf("GET %s = %d %s, want 400", path, w.Code, w.Body.String())
		}
	}
}

func TestPhoneSyncICalCancelTombstoneAndPurge(t *testing.T) {
	h := newPhoneSyncHarness(t)
	ctx := context.Background()

	// Import a public event via iCalendar.
	icsAdd := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:sync-cancel-1@example.com\r\nDTSTART:20261020T100000Z\r\nDTEND:20261020T110000Z\r\nSUMMARY:Imported\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
	w := do(h.asAlice, http.MethodPost, "/api/v0/calendar/ical", icsAdd)
	if w.Code != http.StatusOK {
		t.Fatalf("import add = %d %s", w.Code, w.Body.String())
	}
	bobInit := syncReq(t, h.asBob, "", true, false)
	if len(bobInit.Events) != 1 {
		t.Fatalf("bob initial = %+v, want 1 imported event", bobInit)
	}
	importedID := bobInit.Events[0].ID

	// Cancel that event via iCalendar (hard delete) -> Bob receives tombstone in removedIds.
	icsCancel := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:sync-cancel-1@example.com\r\nSTATUS:CANCELLED\r\nDTSTART:20261020T100000Z\r\nDTEND:20261020T110000Z\r\nSUMMARY:Imported\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
	w = do(h.asAlice, http.MethodPost, "/api/v0/calendar/ical", icsCancel)
	if w.Code != http.StatusOK {
		t.Fatalf("import cancel = %d %s", w.Code, w.Body.String())
	}
	bobDelta := syncReq(t, h.asBob, bobInit.Cursor, true, false)
	if len(bobDelta.Events) != 0 || !slices.Equal(bobDelta.RemovedIDs, []int64{importedID}) {
		t.Fatalf("bob delta after iCal cancel = %+v, want removedIds=[%d]", bobDelta, importedID)
	}

	// PurgeDeletedEvents keeps tombstones within 30 days and purges tombstones strictly older than 30 days.
	now := time.Now().UTC()
	if _, err := PurgeDeletedEvents(ctx, PurgeDeletedEventsParams{
		Queries: h.database.Queries,
		Now:     func() time.Time { return now.Add(DeletedRetention - time.Hour) },
	}); err != nil {
		t.Fatal(err)
	}
	kept, err := h.database.Queries.ListCalendarSyncTombstonesSince(ctx, db.ListCalendarSyncTombstonesSinceParams{
		SinceVersion: 0,
		ViewerID:     h.bob.ID,
	})
	if err != nil || len(kept) != 1 {
		t.Fatalf("tombstones before 30d = %+v, %v, want 1", kept, err)
	}

	if _, err := PurgeDeletedEvents(ctx, PurgeDeletedEventsParams{
		Queries: h.database.Queries,
		Now:     func() time.Time { return now.Add(DeletedRetention + time.Minute) },
	}); err != nil {
		t.Fatal(err)
	}
	afterPurge, err := h.database.Queries.ListCalendarSyncTombstonesSince(ctx, db.ListCalendarSyncTombstonesSinceParams{
		SinceVersion: 0,
		ViewerID:     h.bob.ID,
	})
	if err != nil || len(afterPurge) != 0 {
		t.Fatalf("tombstones after 30d purge = %+v, %v, want 0", afterPurge, err)
	}
}

func TestPhoneSyncOptimisticConcurrency(t *testing.T) {
	h := newPhoneSyncHarness(t)

	// Create a weekly repeating event so we can test both PUT /events/:id and PUT /events/:id/occurrence.
	w := do(h.asAlice, http.MethodPost, "/api/v0/calendar/events",
		`{"title":"Soccer","start":"2026-10-05T15:00:00Z","end":"2026-10-05T16:00:00Z","repeat":"weekly","household":true}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("create = %d %s", w.Code, w.Body.String())
	}
	ev := decode[EventJSON](t, w)
	drainEvents(h.events)

	// 1. Update with matching expectedSyncVersion succeeds and bumps syncVersion.
	path := fmt.Sprintf("/api/v0/calendar/events/%d", ev.ID)
	w = do(h.asAlice, http.MethodPut, path, fmt.Sprintf(
		`{"title":"Soccer practice","start":"2026-10-05T15:00:00Z","end":"2026-10-05T16:00:00Z","repeat":"weekly","expectedSyncVersion":%d}`,
		ev.SyncVersion))
	if w.Code != http.StatusOK {
		t.Fatalf("matching update = %d %s, want 200", w.Code, w.Body.String())
	}
	updated := decode[EventJSON](t, w)
	if updated.SyncVersion <= ev.SyncVersion {
		t.Fatalf("syncVersion did not advance: %d -> %d", ev.SyncVersion, updated.SyncVersion)
	}
	drainEvents(h.events)

	// 2. Stale expectedSyncVersion returns 409 Conflict with current EventJSON and does not mutate or publish.
	w = do(h.asBob, http.MethodPut, path, fmt.Sprintf(
		`{"title":"Stale overwrite","start":"2026-10-05T15:00:00Z","end":"2026-10-05T16:00:00Z","repeat":"weekly","expectedSyncVersion":%d}`,
		ev.SyncVersion))
	if w.Code != http.StatusConflict {
		t.Fatalf("stale update = %d %s, want 409", w.Code, w.Body.String())
	}
	conflict := decode[SyncConflictJSON](t, w)
	if conflict.Error == "" || conflict.Event.ID != ev.ID || conflict.Event.Title != "Soccer practice" || conflict.Event.SyncVersion != updated.SyncVersion {
		t.Errorf("409 body = %+v, want current event with title Soccer practice and syncVersion %d", conflict, updated.SyncVersion)
	}
	if heard(h.events, ev.ID) {
		t.Error("409 conflict must not publish calendar_changed")
	}

	// 3. Stale expectedSyncVersion on PUT /occurrence (scope=one) returns 409 Conflict and rolls back cleanly (no one-off created).
	occPath := fmt.Sprintf("/api/v0/calendar/events/%d/occurrence?scope=one&occurrenceStart=2026-10-12T15:00:00Z", ev.ID)
	w = do(h.asBob, http.MethodPut, occPath, fmt.Sprintf(
		`{"title":"Stale one-off","start":"2026-10-12T17:00:00Z","end":"2026-10-12T18:00:00Z","expectedSyncVersion":%d}`,
		ev.SyncVersion))
	if w.Code != http.StatusConflict {
		t.Fatalf("stale occurrence update = %d %s, want 409", w.Code, w.Body.String())
	}
	occConflict := decode[SyncConflictJSON](t, w)
	if occConflict.Event.ID != ev.ID || occConflict.Event.SyncVersion != updated.SyncVersion {
		t.Errorf("occurrence 409 = %+v, want series syncVersion %d", occConflict, updated.SyncVersion)
	}
	// Verify series still has no excluded starts and no extra event was created.
	if after := syncReq(t, h.asAlice, "", true, false); len(after.Events) != 1 || len(after.Events[0].ExcludedStarts) != 0 {
		t.Errorf("events after rolled-back 409 occurrence = %+v, want single untouched series", after.Events)
	}

	// 4. Matching expectedSyncVersion on PUT /occurrence (scope=one) succeeds and bumps series syncVersion.
	w = do(h.asBob, http.MethodPut, occPath, fmt.Sprintf(
		`{"title":"Moved game","start":"2026-10-12T17:00:00Z","end":"2026-10-12T18:00:00Z","expectedSyncVersion":%d}`,
		updated.SyncVersion))
	if w.Code != http.StatusOK {
		t.Fatalf("matching occurrence update = %d %s, want 200", w.Code, w.Body.String())
	}
	occRes := decode[OccurrenceChangeJSON](t, w)
	if occRes.Series == nil || occRes.Created == nil || occRes.Series.SyncVersion <= updated.SyncVersion || occRes.Created.SyncVersion <= 0 {
		t.Errorf("occurrence success = %+v, want bumped series and new created event", occRes)
	}

	// 5. Negative expectedSyncVersion -> 400 on both PUT endpoints.
	if w := do(h.asAlice, http.MethodPut, path, `{"title":"Bad","start":"2026-10-05T15:00:00Z","end":"2026-10-05T16:00:00Z","expectedSyncVersion":-1}`); w.Code != http.StatusBadRequest {
		t.Errorf("negative expectedSyncVersion PUT = %d, want 400", w.Code)
	}
	if w := do(h.asAlice, http.MethodPut, occPath, `{"title":"Bad","start":"2026-10-12T17:00:00Z","end":"2026-10-12T18:00:00Z","expectedSyncVersion":-1}`); w.Code != http.StatusBadRequest {
		t.Errorf("negative expectedSyncVersion PUT occurrence = %d, want 400", w.Code)
	}

	// 6. Another user's private event returns 404 (never 409) even with stale expectedSyncVersion.
	w = do(h.asAlice, http.MethodPost, "/api/v0/calendar/events",
		`{"title":"Private appointment","start":"2026-10-20T09:00:00Z","end":"2026-10-20T10:00:00Z","private":true}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("create private = %d", w.Code)
	}
	priv := decode[EventJSON](t, w)
	if w := do(h.asBob, http.MethodPut, fmt.Sprintf("/api/v0/calendar/events/%d", priv.ID),
		`{"title":"Probe","start":"2026-10-20T09:00:00Z","end":"2026-10-20T10:00:00Z","expectedSyncVersion":0}`); w.Code != http.StatusNotFound {
		t.Errorf("bob stale PUT on alice private = %d %s, want 404", w.Code, w.Body.String())
	}
	if w := do(h.asAdmin, http.MethodPut, fmt.Sprintf("/api/v0/calendar/events/%d", priv.ID),
		`{"title":"Probe","start":"2026-10-20T09:00:00Z","end":"2026-10-20T10:00:00Z","expectedSyncVersion":0}`); w.Code != http.StatusNotFound {
		t.Errorf("admin stale PUT on alice private = %d %s, want 404", w.Code, w.Body.String())
	}
}

func TestPhoneSyncIdempotentClientUID(t *testing.T) {
	h := newPhoneSyncHarness(t)

	body := `{"title":"Dentist","start":"2026-11-01T14:00:00Z","end":"2026-11-01T15:00:00Z","clientUid":"iphone-1:evt-abc","private":true}`
	w1 := do(h.asAlice, http.MethodPost, "/api/v0/calendar/events", body)
	if w1.Code != http.StatusCreated {
		t.Fatalf("first create = %d %s, want 201", w1.Code, w1.Body.String())
	}
	first := decode[EventJSON](t, w1)
	if !heard(h.events, 0) {
		t.Error("first private create should publish calendar_changed with 0")
	}

	// Retry by the same account returns 200 OK with the exact same event and does not publish again.
	w2 := do(h.asAlice, http.MethodPost, "/api/v0/calendar/events", body)
	if w2.Code != http.StatusOK {
		t.Fatalf("retry create = %d %s, want 200", w2.Code, w2.Body.String())
	}
	second := decode[EventJSON](t, w2)
	if second.ID != first.ID || second.SyncVersion != first.SyncVersion {
		t.Errorf("retry returned %+v, want same id %d and syncVersion %d", second, first.ID, first.SyncVersion)
	}
	select {
	case ev := <-h.events:
		t.Errorf("idempotent retry published unexpected event: %+v", ev)
	default:
	}

	// Another user (Bob) sending the EXACT SAME clientUid gets their own 201 event and never collides with or sees Alice's private event.
	wBob := do(h.asBob, http.MethodPost, "/api/v0/calendar/events",
		`{"title":"Bob dentist","start":"2026-11-01T14:00:00Z","end":"2026-11-01T15:00:00Z","clientUid":"iphone-1:evt-abc"}`)
	if wBob.Code != http.StatusCreated {
		t.Fatalf("bob same clientUid = %d %s, want 201", wBob.Code, wBob.Body.String())
	}
	bobEv := decode[EventJSON](t, wBob)
	if bobEv.ID == first.ID || bobEv.Title != "Bob dentist" {
		t.Errorf("bob event = %+v, collided with alice event %d", bobEv, first.ID)
	}

	// Soft-deleting the event frees the clientUid for a fresh create.
	if w := do(h.asAlice, http.MethodDelete, fmt.Sprintf("/api/v0/calendar/events/%d", first.ID), ""); w.Code != http.StatusNoContent {
		t.Fatalf("delete = %d", w.Code)
	}
	w3 := do(h.asAlice, http.MethodPost, "/api/v0/calendar/events", body)
	if w3.Code != http.StatusCreated {
		t.Fatalf("recreate after soft-delete = %d %s, want 201", w3.Code, w3.Body.String())
	}
	recreated := decode[EventJSON](t, w3)
	if recreated.ID == first.ID {
		t.Errorf("recreated id %d == deleted id %d", recreated.ID, first.ID)
	}

	// Validation: > 255 chars or control characters -> 400.
	longUID := strings.Repeat("a", MaxClientUIDLength+1)
	if w := do(h.asAlice, http.MethodPost, "/api/v0/calendar/events",
		fmt.Sprintf(`{"title":"Too long","start":"2026-11-02T10:00:00Z","end":"2026-11-02T11:00:00Z","clientUid":%q}`, longUID)); w.Code != http.StatusBadRequest {
		t.Errorf("long clientUid = %d, want 400", w.Code)
	}
	if w := do(h.asAlice, http.MethodPost, "/api/v0/calendar/events",
		`{"title":"Newline","start":"2026-11-02T10:00:00Z","end":"2026-11-02T11:00:00Z","clientUid":"bad\nuid"}`); w.Code != http.StatusBadRequest {
		t.Errorf("control-char clientUid = %d, want 400", w.Code)
	}

	// Concurrent retries with the same clientUid converge on one single row.
	const workers = 6
	concurrentBody := `{"title":"Concurrent","start":"2026-11-03T10:00:00Z","end":"2026-11-03T11:00:00Z","clientUid":"race-uid-1"}`
	results := make([]*httptest.ResponseRecorder, workers)
	var wg sync.WaitGroup
	start := make(chan struct{})
	for i := range workers {
		wg.Add(1)
		go func(idx int) {
			defer wg.Done()
			<-start
			results[idx] = do(h.asAlice, http.MethodPost, "/api/v0/calendar/events", concurrentBody)
		}(i)
	}
	close(start)
	wg.Wait()

	var createdCount, okCount int
	var sharedID int64
	for i, rec := range results {
		switch rec.Code {
		case http.StatusCreated:
			createdCount++
		case http.StatusOK:
			okCount++
		default:
			t.Fatalf("worker %d status = %d %s, want 201 or 200", i, rec.Code, rec.Body.String())
		}
		var ev EventJSON
		if err := json.Unmarshal(rec.Body.Bytes(), &ev); err != nil {
			t.Fatalf("worker %d decode: %v", i, err)
		}
		if sharedID == 0 {
			sharedID = ev.ID
		} else if ev.ID != sharedID {
			t.Errorf("worker %d got id %d, want shared id %d", i, ev.ID, sharedID)
		}
	}
	if createdCount != 1 || okCount != workers-1 {
		t.Errorf("concurrent creates: 201=%d 200=%d, want 1 created and %d deduplicated", createdCount, okCount, workers-1)
	}
}

func TestSyncConflictErrorHelpers(t *testing.T) {
	err := &SyncConflictError{Current: Event{ID: 42}}
	if !errors.Is(err, ErrSyncConflict) {
		t.Error("SyncConflictError must unwrap to ErrSyncConflict")
	}
	if err.HTTPStatus() != http.StatusConflict {
		t.Errorf("HTTPStatus = %d, want 409", err.HTTPStatus())
	}
}
