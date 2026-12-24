// cspell:ignore epubcfi

package reading_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/reading"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// harness serves the reading routes over a real files directory and a
// migrated database, acting as whoever principal names. The founder is an
// admin; bob may read shared/; carol may read shared/ and holds only the
// Books grant.
type harness struct {
	engine    *gin.Engine
	database  *db.DatabaseSqlc
	store     testkit.Storage
	principal *accessutil.Principal
	founder   accessutil.Principal
	bob       accessutil.Principal
	carol     accessutil.Principal
}

func newHarness(t *testing.T) harness {
	t.Helper()
	store := testkit.NewSystemStorage(t)
	ctx := context.Background()
	database := dbtest.NewDB(t)
	founder := testkit.CreateUser(t, database, "founder")
	bob := testkit.CreateUser(t, database, "bob")
	carol := testkit.CreateUser(t, database, "carol")
	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{
		Database: database, Username: "carol", Apps: []string{authutil.AppBooks},
	}); err != nil {
		t.Fatal(err)
	}
	testkit.GrantPathAccess(t, database, bob.ID, "shared", accessutil.Read)
	testkit.GrantPathAccess(t, database, carol.ID, "shared", accessutil.Read)
	for _, rel := range []string{"shared/novel.epub", "shared/manual.pdf", "shared/notes.txt", "private/diary.epub"} {
		if err := store.Files.Write(ctx, rel, strings.NewReader("not really a book"), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	h := harness{
		database:  database,
		store:     store,
		principal: &accessutil.Principal{},
		founder:   accessutil.Principal{UserID: founder.ID, IsAdmin: true},
		bob:       accessutil.Principal{UserID: bob.ID},
		carol:     accessutil.Principal{UserID: carol.ID},
	}
	*h.principal = h.founder
	h.engine = testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return *h.principal }),
		testkit.WithRouter(reading.NewRouter(reading.Deps{
			Database:    database,
			Storage:     store.Service,
			VFSRegistry: store.Registry,
		})),
	)
	return h
}

func (h harness) do(method, path, body string) *httptest.ResponseRecorder {
	return testkit.DoJSON(h.engine, method, path, body)
}

// state sends a request that has to succeed and decodes the state it answers
// with.
func (h harness) state(t *testing.T, method, path, body string) reading.State {
	t.Helper()
	w := h.do(method, path, body)
	var state reading.State
	if err := json.Unmarshal(w.Body.Bytes(), &state); w.Code != http.StatusOK || err != nil {
		t.Fatalf("%s %s = %d %s: %v", method, path, w.Code, w.Body.String(), err)
	}
	return state
}

// recent lists the caller's books in progress by relPath.
func (h harness) recent(t *testing.T) []string {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v0/reading/recent", "")
	var books []reading.Recent
	if err := json.Unmarshal(w.Body.Bytes(), &books); w.Code != http.StatusOK || err != nil {
		t.Fatalf("GET recent = %d %s: %v", w.Code, w.Body.String(), err)
	}
	paths := []string{}
	for _, b := range books {
		paths = append(paths, b.RelPath)
	}
	return paths
}

const (
	getNovel  = "/api/v0/reading?relPath=shared/novel.epub"
	saveNovel = `{"relPath":"shared/novel.epub","locator":"epubcfi(/6/4!/4/2)","progress":0.25,"deviceName":"Kitchen tablet"}`
)

func TestReading_RoundTrip(t *testing.T) {
	h := newHarness(t)

	w := h.do(http.MethodGet, getNovel, "")
	if w.Code != http.StatusOK || strings.TrimSpace(w.Body.String()) != `{"locator":"","progress":0,"finished":false,"deviceName":""}` {
		t.Fatalf("GET with nothing stored = %d %s, want the zero state without times", w.Code, w.Body.String())
	}

	saved := h.state(t, http.MethodPut, "/api/v0/reading", saveNovel)
	if saved.Locator != "epubcfi(/6/4!/4/2)" || saved.Progress != 0.25 || saved.Finished ||
		saved.DeviceName != "Kitchen tablet" || saved.FinishedAt != "" {
		t.Errorf("PUT = %+v, want the place at 0.25, unfinished, from the kitchen tablet", saved)
	}
	for _, stamp := range []string{saved.StartedAt, saved.UpdatedAt} {
		if _, err := time.Parse(time.RFC3339, stamp); err != nil {
			t.Errorf("time %q, want RFC 3339: %v", stamp, err)
		}
	}
	// The same book however the path is spelled.
	for _, spelling := range []string{"shared/novel.epub", "/shared/novel.epub", "shared/../shared/novel.epub"} {
		if got := h.state(t, http.MethodGet, "/api/v0/reading?relPath="+spelling, ""); got != saved {
			t.Errorf("GET %q = %+v, want %+v", spelling, got, saved)
		}
	}

	done := h.state(t, http.MethodPut, "/api/v0/reading", `{"relPath":"shared/novel.epub","locator":"end","progress":1}`)
	if !done.Finished || done.FinishedAt == "" || done.StartedAt != saved.StartedAt {
		t.Errorf("PUT at progress 1 = %+v, want finished, started when first saved", done)
	}
	// Leafing back through a finished book keeps it finished.
	if got := h.state(t, http.MethodPut, "/api/v0/reading", saveNovel); !got.Finished || got.FinishedAt != done.FinishedAt || got.Progress != 0.25 {
		t.Errorf("PUT after finishing = %+v, want finished at %s with the new place", got, done.FinishedAt)
	}

	if got := h.state(t, http.MethodPut, "/api/v0/reading/finished", `{"relPath":"shared/novel.epub","finished":false}`); got != (reading.State{}) {
		t.Errorf("PUT finished=false = %+v, want the zero state", got)
	}
	if got := h.state(t, http.MethodGet, getNovel, ""); got != (reading.State{}) {
		t.Errorf("GET after marking unread = %+v, want the zero state", got)
	}

	h.state(t, http.MethodPut, "/api/v0/reading", saveNovel)
	marked := h.state(t, http.MethodPut, "/api/v0/reading/finished", `{"relPath":"shared/novel.epub","finished":true}`)
	if !marked.Finished || marked.Progress != 1 || marked.Locator != "epubcfi(/6/4!/4/2)" || marked.FinishedAt == "" {
		t.Errorf("PUT finished=true = %+v, want finished at progress 1, place kept", marked)
	}
}

func TestReading_StateIsPerUser(t *testing.T) {
	h := newHarness(t)
	saved := h.state(t, http.MethodPut, "/api/v0/reading", saveNovel)

	*h.principal = h.bob
	if got := h.state(t, http.MethodGet, getNovel, ""); got != (reading.State{}) {
		t.Errorf("another user sees %+v, want the zero state", got)
	}
	if got := h.recent(t); len(got) != 0 {
		t.Errorf("another user's recent = %v, want none", got)
	}
	h.state(t, http.MethodPut, "/api/v0/reading", `{"relPath":"shared/novel.epub","locator":"elsewhere","progress":0.9}`)
	h.state(t, http.MethodPut, "/api/v0/reading/finished", `{"relPath":"shared/novel.epub","finished":false}`)

	*h.principal = h.founder
	if got := h.state(t, http.MethodGet, getNovel, ""); got != saved {
		t.Errorf("state after another user's changes = %+v, want %+v", got, saved)
	}
}

func TestReading_BadRequest(t *testing.T) {
	h := newHarness(t)
	long := strings.Repeat("x", reading.MaxLocatorBytes+1)
	for name, req := range map[string][3]string{
		"get without relPath":      {http.MethodGet, "/api/v0/reading", ""},
		"save without relPath":     {http.MethodPut, "/api/v0/reading", `{"progress":0.5}`},
		"save with a bad body":     {http.MethodPut, "/api/v0/reading", `{"relPath":`},
		"progress below 0":         {http.MethodPut, "/api/v0/reading", `{"relPath":"shared/novel.epub","progress":-0.1}`},
		"progress above 1":         {http.MethodPut, "/api/v0/reading", `{"relPath":"shared/novel.epub","progress":1.5}`},
		"locator too long":         {http.MethodPut, "/api/v0/reading", `{"relPath":"shared/novel.epub","locator":"` + long + `"}`},
		"device name too long":     {http.MethodPut, "/api/v0/reading", `{"relPath":"shared/novel.epub","deviceName":"` + long + `"}`},
		"finished without relPath": {http.MethodPut, "/api/v0/reading/finished", `{"finished":true}`},
		"finished with a bad body": {http.MethodPut, "/api/v0/reading/finished", `nope`},
	} {
		if w := h.do(req[0], req[1], req[2]); w.Code != http.StatusBadRequest {
			t.Errorf("%s = %d %s, want 400", name, w.Code, w.Body.String())
		}
	}
	// A locator of exactly the limit is stored.
	exact := strings.Repeat("x", reading.MaxLocatorBytes)
	if got := h.state(t, http.MethodPut, "/api/v0/reading", `{"relPath":"shared/novel.epub","locator":"`+exact+`"}`); got.Locator != exact {
		t.Errorf("a %d-byte locator was not stored", reading.MaxLocatorBytes)
	}
}

func TestReading_NotFound(t *testing.T) {
	h := newHarness(t)
	notFound := func(who, relPath string) {
		t.Helper()
		for name, req := range map[string][3]string{
			"get":      {http.MethodGet, "/api/v0/reading?relPath=" + relPath, ""},
			"save":     {http.MethodPut, "/api/v0/reading", `{"relPath":"` + relPath + `","progress":0.5}`},
			"finished": {http.MethodPut, "/api/v0/reading/finished", `{"relPath":"` + relPath + `","finished":true}`},
		} {
			if w := h.do(req[0], req[1], req[2]); w.Code != http.StatusNotFound {
				t.Errorf("%s %s as %s = %d %s, want 404", name, relPath, who, w.Code, w.Body.String())
			}
		}
	}
	// A file that is not there, a folder, a path that climbs out of the files
	// directory, and a device that is not attached.
	notFound("the founder", "shared/missing.epub")
	notFound("the founder", "shared")
	notFound("the founder", "../../etc/passwd")
	if w := h.do(http.MethodGet, getNovel+"&deviceSerial=GONE", ""); w.Code != http.StatusNotFound {
		t.Errorf("get on an unknown device = %d %s, want 404", w.Code, w.Body.String())
	}

	// A book the caller may not read answers exactly as a missing one does,
	// and nothing is stored for it.
	*h.principal = h.bob
	notFound("a user without access", "private/diary.epub")
	*h.principal = h.founder
	if got := h.state(t, http.MethodGet, "/api/v0/reading?relPath=private/diary.epub", ""); got != (reading.State{}) {
		t.Errorf("refused writes left %+v behind, want none", got)
	}
}

// An account granted Books but not Files keeps its place in the books it can
// read, and reaches nothing else through these routes (#4121).
func TestReading_BooksGrantOnly(t *testing.T) {
	h := newHarness(t)
	*h.principal = h.carol
	for _, book := range []string{"shared/novel.epub", "shared/manual.pdf"} {
		got := h.state(t, http.MethodPut, "/api/v0/reading", `{"relPath":"`+book+`","progress":0.5}`)
		if got.Progress != 0.5 {
			t.Errorf("PUT %s as a Books-only account = %+v, want progress 0.5", book, got)
		}
	}
	if w := h.do(http.MethodPut, "/api/v0/reading", `{"relPath":"shared/notes.txt","progress":0.5}`); w.Code != http.StatusNotFound {
		t.Errorf("PUT a text file as a Books-only account = %d %s, want 404", w.Code, w.Body.String())
	}
	if w := h.do(http.MethodGet, "/api/v0/reading?relPath=private/diary.epub", ""); w.Code != http.StatusNotFound {
		t.Errorf("GET an unreadable book as a Books-only account = %d %s, want 404", w.Code, w.Body.String())
	}
	if got := h.recent(t); !slices.Equal(got, []string{"shared/manual.pdf", "shared/novel.epub"}) &&
		!slices.Equal(got, []string{"shared/novel.epub", "shared/manual.pdf"}) {
		t.Errorf("recent as a Books-only account = %v, want both books", got)
	}
}

func TestReading_Recent(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	q := h.database.Queries
	// Stored directly so each row has its own time, newest last.
	base := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	for i, rel := range []string{"shared/manual.pdf", "private/diary.epub", "shared/novel.epub", "shared/gone.epub"} {
		if _, err := q.SaveReadingPlace(ctx, db.SaveReadingPlaceParams{
			UserID: h.bob.UserID, RelPath: rel, Progress: 0.5, Now: base.Add(time.Duration(i) * time.Hour),
		}); err != nil {
			t.Fatal(err)
		}
	}
	*h.principal = h.bob
	// Newest first; the book bob cannot read and the one that is gone are
	// left out.
	if got := h.recent(t); !slices.Equal(got, []string{"shared/novel.epub", "shared/manual.pdf"}) {
		t.Errorf("recent = %v, want [shared/novel.epub shared/manual.pdf]", got)
	}
	h.state(t, http.MethodPut, "/api/v0/reading/finished", `{"relPath":"shared/novel.epub","finished":true}`)
	if got := h.recent(t); !slices.Equal(got, []string{"shared/manual.pdf"}) {
		t.Errorf("recent after finishing the novel = %v, want [shared/manual.pdf]", got)
	}
	if w := h.do(http.MethodGet, "/api/v0/reading/recent?limit=0", ""); w.Code != http.StatusOK {
		t.Errorf("recent with limit 0 = %d, want 200", w.Code)
	}
}

func TestReading_FollowsAMovedBook(t *testing.T) {
	h := newHarness(t)
	saved := h.state(t, http.MethodPut, "/api/v0/reading", saveNovel)
	*h.principal = h.bob
	bobs := h.state(t, http.MethodPut, "/api/v0/reading", `{"relPath":"shared/novel.epub","progress":0.75}`)

	// Renaming the folder the book is in carries every account's place.
	if err := files.MoveFile(files.MoveFileParams{
		Ctx: context.Background(), Registry: h.store.Registry, EventBus: newBus(t), Database: h.database,
		OldFilePath: "shared", NewFilePath: "library",
	}); err != nil {
		t.Fatal(err)
	}
	testkit.GrantPathAccess(t, h.database, h.bob.UserID, "library", accessutil.Read)
	if got := h.state(t, http.MethodGet, "/api/v0/reading?relPath=library/novel.epub", ""); got != bobs {
		t.Errorf("bob's place after the move = %+v, want %+v", got, bobs)
	}
	*h.principal = h.founder
	if got := h.state(t, http.MethodGet, "/api/v0/reading?relPath=library/novel.epub", ""); got != saved {
		t.Errorf("the founder's place after the move = %+v, want %+v", got, saved)
	}
	row, err := h.database.Queries.GetReadingState(context.Background(), db.GetReadingStateParams{
		UserID: h.founder.UserID, RelPath: "shared/novel.epub",
	})
	if err == nil {
		t.Errorf("a row is still at the old path: %+v", row)
	}
}

func TestReading_DeletedBookLosesItsPlace(t *testing.T) {
	h := newHarness(t)
	h.state(t, http.MethodPut, "/api/v0/reading", saveNovel)
	h.state(t, http.MethodPut, "/api/v0/reading", `{"relPath":"shared/manual.pdf","progress":0.5}`)

	if err := files.DeleteFiles(files.DeleteFilesParams{
		Registry: h.store.Registry, EventBus: newBus(t), Database: h.database,
		FilePaths: []string{"shared/novel.epub"}, TrashedBy: h.founder.UserID,
	}); err != nil {
		t.Fatal(err)
	}
	// The cleanup runs after the delete returns.
	gone := func() bool {
		_, err := h.database.Queries.GetReadingState(context.Background(), db.GetReadingStateParams{
			UserID: h.founder.UserID, RelPath: "shared/novel.epub",
		})
		return err != nil
	}
	for deadline := time.Now().Add(5 * time.Second); !gone() && time.Now().Before(deadline); {
		time.Sleep(10 * time.Millisecond)
	}
	if !gone() {
		t.Error("the deleted book still has a place")
	}
	if got := h.recent(t); !slices.Equal(got, []string{"shared/manual.pdf"}) {
		t.Errorf("recent after the delete = %v, want [shared/manual.pdf]", got)
	}
}

func TestReading_ClientUpdatedAtLastWriteWins(t *testing.T) {
	h := newHarness(t)
	now := time.Now().UTC().Truncate(time.Second)
	earlier := now.Add(-10 * time.Minute).Format(time.RFC3339)
	middle := now.Add(-5 * time.Minute).Format(time.RFC3339)
	future := now.Add(24 * time.Hour).Format(time.RFC3339)

	// Initial online save at middle timestamp.
	first := h.state(t, http.MethodPut, "/api/v0/reading",
		`{"relPath":"shared/novel.epub","locator":"ch-5","progress":0.5,"deviceName":"Tablet","clientUpdatedAt":"`+middle+`"}`)
	if first.Locator != "ch-5" || first.UpdatedAt != middle {
		t.Fatalf("first save = %+v, want locator ch-5 at %s", first, middle)
	}

	// A stale offline push from an earlier timestamp must NOT overwrite the newer
	// server state, and must return the winning newer state.
	stale := h.state(t, http.MethodPut, "/api/v0/reading",
		`{"relPath":"shared/novel.epub","locator":"ch-2","progress":0.2,"deviceName":"Phone","clientUpdatedAt":"`+earlier+`"}`)
	if stale.Locator != "ch-5" || stale.Progress != 0.5 || stale.DeviceName != "Tablet" || stale.UpdatedAt != middle {
		t.Errorf("stale push returned %+v, want winning state %+v", stale, first)
	}

	// A newer offline push (with a fast client clock in the future) wins and is
	// clamped to <= server now so future clocks cannot lock out subsequent reads.
	beforeFutureSave := time.Now().UTC().Truncate(time.Second)
	newer := h.state(t, http.MethodPut, "/api/v0/reading",
		`{"relPath":"shared/novel.epub","locator":"ch-8","progress":0.8,"deviceName":"Phone","clientUpdatedAt":"`+future+`"}`)
	afterFutureSave := time.Now().UTC().Truncate(time.Second).Add(time.Second)
	if newer.Locator != "ch-8" || newer.Progress != 0.8 || newer.DeviceName != "Phone" {
		t.Fatalf("newer push = %+v, want locator ch-8 progress 0.8", newer)
	}
	parsedUpdated, err := time.Parse(time.RFC3339, newer.UpdatedAt)
	if err != nil {
		t.Fatalf("parse updatedAt %q: %v", newer.UpdatedAt, err)
	}
	if parsedUpdated.Before(beforeFutureSave) || parsedUpdated.After(afterFutureSave) {
		t.Errorf("future clientUpdatedAt was not clamped to server now: got %s (server window %s..%s)",
			parsedUpdated, beforeFutureSave, afterFutureSave)
	}

	// Malformed clientUpdatedAt is refused with 400.
	w := h.do(http.MethodPut, "/api/v0/reading",
		`{"relPath":"shared/novel.epub","locator":"ch-9","progress":0.9,"clientUpdatedAt":"not-a-date"}`)
	if w.Code != http.StatusBadRequest {
		t.Errorf("malformed clientUpdatedAt status = %d, want 400", w.Code)
	}
}

func newBus(t *testing.T) *eventbus.Bus {
	bus, _ := testkit.NewEventBus(t)
	return bus
}
