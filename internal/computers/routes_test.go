package computers_test

import (
	"context"
	"encoding/json"
	"fmt"
	"maps"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/computers"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/gin-gonic/gin"
)

const (
	backupsURL = "/api/v1/computer-backups"
	laptop     = "laptop-5579"
)

// harness serves the routes over a migrated database on a clock the test
// moves, acting as whoever principal names. The founder is an admin.
type harness struct {
	engine    *gin.Engine
	database  *db.DatabaseSqlc
	principal accessutil.Principal
	founder   accessutil.Principal
	bob       accessutil.Principal
	now       time.Time
}

func newHarness(t *testing.T) *harness {
	t.Helper()
	database := dbtest.NewDB(t)
	registry, _ := testkit.NewMemRegistry(t)
	h := &harness{
		database: database,
		founder:  accessutil.Principal{UserID: testkit.CreateUser(t, database, "founder").ID, IsAdmin: true},
		bob:      accessutil.Principal{UserID: testkit.CreateUser(t, database, "bob").ID},
		now:      time.Date(2026, 12, 26, 12, 0, 0, 0, time.UTC),
	}
	h.principal = h.bob
	h.engine = testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return h.principal }),
		testkit.WithRouter(computers.NewRouter(computers.Deps{
			Database:    database,
			VFSRegistry: registry,
			Now:         func() time.Time { return h.now },
		})),
	)
	return h
}

// report is a computer with everything backed up a minute ago, with changes
// laid over it. A nil change leaves that field out.
func (h *harness) report(changes map[string]any) map[string]any {
	body := map[string]any{
		"name":                "Study desktop",
		"backupEnabled":       true,
		"targetSerial":        "",
		"filesBackedUp":       1200,
		"filesLeft":           0,
		"filesFailed":         0,
		"filesDeletedOnQuark": 0,
		"skipped":             map[string]int{},
		"folders":             2,
		"foldersMissing":      0,
		"foldersUnreadable":   0,
		"lastFinishedAt":      h.now.Add(-time.Minute),
	}
	maps.Copy(body, changes)
	maps.DeleteFunc(body, func(_ string, v any) bool { return v == nil })
	return body
}

func (h *harness) put(id string, changes map[string]any) int {
	return testkit.DoJSON(h.engine, http.MethodPut, backupsURL+"/"+id, h.report(changes)).Code
}

func (h *harness) mustPut(t *testing.T, id string, changes map[string]any) {
	t.Helper()
	w := testkit.DoJSON(h.engine, http.MethodPut, backupsURL+"/"+id, h.report(changes))
	if w.Code != http.StatusNoContent {
		t.Fatalf("report %s = %d: %s", id, w.Code, w.Body.String())
	}
}

func (h *harness) list(t *testing.T) []computers.Computer {
	t.Helper()
	w := testkit.DoGet(h.engine, backupsURL)
	if w.Code != http.StatusOK {
		t.Fatalf("list = %d: %s", w.Code, w.Body.String())
	}
	decoded := testkit.DecodeJSON[struct {
		Computers []computers.Computer `json:"computers"`
	}](t, w)
	if decoded.Computers == nil {
		t.Fatalf("computers is null, want a list: %s", w.Body.String())
	}
	return decoded.Computers
}

// Another device of the account sees the computer's name, its counts and when
// it last reported, by the Quark's clock.
func TestReport_IsListedForTheAccount(t *testing.T) {
	h := newHarness(t)
	if got := h.list(t); len(got) != 0 {
		t.Fatalf("computers before any report = %+v, want none", got)
	}
	finished := h.now.Add(-time.Hour)
	h.mustPut(t, laptop, map[string]any{
		"name": "  Study desktop ", "filesLeft": 12, "filesFailed": 3, "filesDeletedOnQuark": 5,
		"skipped": map[string]int{"tooLarge": 2, "links": 7, "emptyFiles": 0}, "lastFinishedAt": finished,
	})
	got := h.list(t)
	if len(got) != 1 {
		t.Fatalf("computers = %+v, want one", got)
	}
	c := got[0]
	if c.ID != laptop || c.Name != "Study desktop" || !c.BackupEnabled || c.TargetSerial != "" || !c.TargetDriveOnline ||
		c.FilesTotal != 1220 || c.FilesBackedUp != 1200 || c.FilesLeft != 12 || c.FilesFailed != 3 || c.FilesDeletedOnQuark != 5 ||
		c.Folders != 2 || c.FoldersMissing != 0 || c.FoldersUnreadable != 0 {
		t.Errorf("computer = %+v", c)
	}
	if want := map[string]int64{"tooLarge": 2, "links": 7}; !maps.Equal(c.Skipped, want) {
		t.Errorf("skipped = %v, want %v", c.Skipped, want)
	}
	if c.LastFinishedAt == nil || !c.LastFinishedAt.Equal(finished) || !c.ReportedAt.Equal(h.now) {
		t.Errorf("finished %v reported %v, want %v and %v", c.LastFinishedAt, c.ReportedAt, finished, h.now)
	}

	// The next report replaces the whole of it.
	h.now = h.now.Add(time.Hour)
	h.mustPut(t, laptop, map[string]any{"name": "Attic desktop", "lastFinishedAt": nil})
	got = h.list(t)
	if len(got) != 1 || got[0].Name != "Attic desktop" || got[0].FilesLeft != 0 || len(got[0].Skipped) != 0 ||
		got[0].LastFinishedAt != nil || !got[0].ReportedAt.Equal(h.now) {
		t.Errorf("computers after a second report = %+v, want only what it said", got)
	}
}

// The state says "up to date" only when nothing speaks against it.
func TestList_State(t *testing.T) {
	const day = 24 * time.Hour
	h := newHarness(t)
	start := h.now
	for i, tc := range []struct {
		name    string
		changes map[string]any
		later   time.Duration
		want    computers.State
	}{
		{"everything sent", nil, 0, computers.StateUpToDate},
		{"skips and deletions are counted beside it", map[string]any{
			"skipped": map[string]int{"tooLarge": 2}, "filesDeletedOnQuark": 4}, 0, computers.StateUpToDate},
		{"files left", map[string]any{"filesLeft": 3}, 0, computers.StateFilesLeft},
		{"no run has finished", map[string]any{"lastFinishedAt": nil}, 0, computers.StateFilesLeft},
		{"failed", map[string]any{"filesFailed": 1, "filesLeft": 3}, 0, computers.StateFailed},
		{"folder missing", map[string]any{"foldersMissing": 1, "filesFailed": 1}, 0, computers.StateFolderMissing},
		{"folder unreadable", map[string]any{"foldersUnreadable": 1}, 0, computers.StateFolderMissing},
		{"drive unplugged", map[string]any{"targetSerial": "USB-GONE", "filesFailed": 1}, 0, computers.StateDriveOffline},
		{"quiet for a day", nil, day, computers.StateUpToDate},
		{"offline", map[string]any{"filesLeft": 3}, day + time.Second, computers.StateOffline},
		{"reports, but finished nothing for 7 days", map[string]any{
			"lastFinishedAt": start.Add(-7*day - time.Second)}, 0, computers.StateStalled},
		{"not heard from for 7 days", nil, 7 * day, computers.StateStalled},
		{"never finished in 7 days", map[string]any{"lastFinishedAt": nil}, 7*day + time.Second, computers.StateStalled},
		{"turned off", map[string]any{"backupEnabled": false, "filesFailed": 1}, 30 * day, computers.StateOff},
		{"no folders", map[string]any{"folders": 0}, 0, computers.StateOff},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h.now = start
			h.mustPut(t, fmt.Sprintf("computer-%d", i), tc.changes)
			h.now = start.Add(tc.later)
			if got := h.list(t)[i]; got.State != tc.want {
				t.Errorf("state = %q, want %q (%+v)", got.State, tc.want, got)
			}
		})
	}
}

// A computer whose clock runs ahead cannot look freshly backed up for longer
// than one whose clock is right.
func TestReport_AFinishInTheFutureIsNow(t *testing.T) {
	h := newHarness(t)
	h.mustPut(t, laptop, map[string]any{"lastFinishedAt": h.now.AddDate(1, 0, 0)})
	if got := h.list(t)[0]; got.LastFinishedAt == nil || !got.LastFinishedAt.Equal(h.now) {
		t.Errorf("lastFinishedAt = %v, want the Quark's %v", got.LastFinishedAt, h.now)
	}
}

// Each account sees and removes only its own computers, an admin included,
// and two accounts on one computer do not share a row.
func TestComputers_BelongToTheirAccount(t *testing.T) {
	h := newHarness(t)
	h.mustPut(t, laptop, map[string]any{"name": "Bob's"})

	h.principal = h.founder
	if got := h.list(t); len(got) != 0 {
		t.Errorf("an admin sees %+v, want none", got)
	}
	if code := testkit.DoJSON(h.engine, http.MethodDelete, backupsURL+"/"+laptop, nil).Code; code != http.StatusNotFound {
		t.Errorf("an admin removing Bob's computer = %d, want 404", code)
	}
	h.mustPut(t, laptop, map[string]any{"name": "Founder's"})

	h.principal = h.bob
	if got := h.list(t); len(got) != 1 || got[0].Name != "Bob's" {
		t.Errorf("Bob's computers = %+v, want his own", got)
	}
	if code := testkit.DoJSON(h.engine, http.MethodDelete, backupsURL+"/"+laptop, nil).Code; code != http.StatusNoContent {
		t.Errorf("remove = %d, want 204", code)
	}
	if got := h.list(t); len(got) != 0 {
		t.Errorf("computers after removing it = %+v, want none", got)
	}
	h.principal = h.founder
	if got := h.list(t); len(got) != 1 {
		t.Errorf("the founder's computers = %+v, want theirs kept", got)
	}

	h.principal = accessutil.Principal{}
	if code := testkit.DoGet(h.engine, backupsURL).Code; code != http.StatusUnauthorized {
		t.Errorf("list with no account = %d, want 401", code)
	}
}

func TestComputers_GoWithTheirAccount(t *testing.T) {
	h := newHarness(t)
	h.mustPut(t, laptop, nil)
	if _, err := h.database.Db.ExecContext(context.Background(), `DELETE FROM users WHERE id = $1`, h.bob.UserID); err != nil {
		t.Fatal(err)
	}
	rows, err := h.database.Queries.ListComputerBackups(context.Background(), h.bob.UserID)
	if err != nil || len(rows) != 0 {
		t.Errorf("rows after the account is deleted = %+v, %v, want none", rows, err)
	}
}

func TestReport_RefusesWhatItCannotStore(t *testing.T) {
	h := newHarness(t)
	many := map[string]int{}
	for i := range computers.MaxSkipReasons + 1 {
		many["reason"+strings.Repeat("x", i)] = 1
	}
	for name, changes := range map[string]map[string]any{
		"no name":              {"name": nil},
		"blank name":           {"name": "  "},
		"long name":            {"name": strings.Repeat("é", computers.MaxNameLen+1)},
		"control character":    {"name": "a\x00b"},
		"long serial":          {"targetSerial": strings.Repeat("x", computers.MaxTargetSerialLen+1)},
		"serial control":       {"targetSerial": "a\x00b"},
		"no enabled":           {"backupEnabled": nil},
		"no files left":        {"filesLeft": nil},
		"no folders missing":   {"foldersMissing": nil},
		"negative count":       {"filesFailed": -1},
		"huge count":           {"filesBackedUp": computers.MaxCount + 1},
		"more missing than is": {"folders": 1, "foldersMissing": 1, "foldersUnreadable": 1},
		"path as a reason":     {"skipped": map[string]int{"Documents/taxes.pdf": 1}},
		"negative skip":        {"skipped": map[string]int{"links": -1}},
		"too many reasons":     {"skipped": many},
	} {
		if code := h.put(laptop, changes); code != http.StatusBadRequest {
			t.Errorf("%s = %d, want 400", name, code)
		}
	}
	for _, id := range []string{"short", strings.Repeat("x", 65), "not.an.id"} {
		if code := h.put(id, nil); code != http.StatusBadRequest {
			t.Errorf("id %q = %d, want 400", id, code)
		}
	}
	if code := h.put(laptop, map[string]any{"padding": strings.Repeat("x", int(computers.MaxReportBytes))}); code != http.StatusRequestEntityTooLarge {
		t.Errorf("oversized report = %d, want 413", code)
	}
	if got := h.list(t); len(got) != 0 {
		t.Errorf("computers after refused reports = %+v, want none", got)
	}
	h.mustPut(t, laptop, map[string]any{"name": strings.Repeat("é", computers.MaxNameLen)})
}

// An account at the limit can still update the computers it has.
func TestReport_LimitsComputersPerAccount(t *testing.T) {
	h := newHarness(t)
	id := func(i int) string { return fmt.Sprintf("computer-%d", i) }
	for i := range computers.MaxComputers {
		h.mustPut(t, id(i), nil)
	}
	if code := h.put(id(computers.MaxComputers), nil); code != http.StatusConflict {
		t.Errorf("one computer too many = %d, want 409", code)
	}
	h.mustPut(t, id(0), map[string]any{"name": "Renamed"})
	h.principal = h.founder
	h.mustPut(t, laptop, nil)
}

// The answer spells every count out, so a client never has to guess that a
// missing one is zero.
func TestList_AnswersEveryCount(t *testing.T) {
	h := newHarness(t)
	h.mustPut(t, laptop, map[string]any{"filesBackedUp": 0, "lastFinishedAt": nil})
	var decoded struct {
		Computers []map[string]any `json:"computers"`
	}
	if err := json.Unmarshal(testkit.DoGet(h.engine, backupsURL).Body.Bytes(), &decoded); err != nil {
		t.Fatal(err)
	}
	for _, key := range []string{
		"id", "name", "state", "backupEnabled", "targetSerial", "targetDriveOnline", "filesTotal", "filesBackedUp",
		"filesLeft", "filesFailed", "filesDeletedOnQuark", "skipped", "folders", "foldersMissing", "foldersUnreadable", "reportedAt",
	} {
		if _, ok := decoded.Computers[0][key]; !ok {
			t.Errorf("%s is missing from %v", key, decoded.Computers[0])
		}
	}
}
