package reading_test

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/reading"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

func (h harness) recordTime(t *testing.T, body string) reading.RecordedTime {
	t.Helper()
	w := h.do(http.MethodPost, "/api/v0/reading/time", body)
	var got reading.RecordedTime
	if err := json.Unmarshal(w.Body.Bytes(), &got); w.Code != http.StatusOK || err != nil {
		t.Fatalf("POST /reading/time %s = %d %s: %v", body, w.Code, w.Body.String(), err)
	}
	return got
}

func (h harness) stats(t *testing.T, from, to string) reading.Stats {
	t.Helper()
	w := h.do(http.MethodGet, fmt.Sprintf("/api/v0/reading/stats?from=%s&to=%s", from, to), "")
	var got reading.Stats
	if err := json.Unmarshal(w.Body.Bytes(), &got); w.Code != http.StatusOK || err != nil {
		t.Fatalf("GET /reading/stats?from=%s&to=%s = %d %s: %v", from, to, w.Code, w.Body.String(), err)
	}
	return got
}

func indexBookTitle(t *testing.T, q db.Querier, serial, relPath, title string) {
	t.Helper()
	if err := q.UpsertBook(context.Background(), db.UpsertBookParams{
		DeviceSerial: serial,
		RelPath:      relPath,
		Format:       "epub",
		Title:        title,
		SortTitle:    strings.ToLower(title),
		Authors:      "[]",
		Identifiers:  "[]",
		Size:         1024,
		Mtime:        1,
	}); err != nil {
		t.Fatal(err)
	}
}

func TestReadingTime_AddAccumulateAndTitles(t *testing.T) {
	h := newHarness(t)

	// Zero seconds is a clean no-op and does not create a reading day.
	zero := h.recordTime(t, `{"relPath":"shared/novel.epub","day":"2026-03-01","seconds":0}`)
	if !zero.Recorded || zero.AddedSeconds != 0 || zero.BookSeconds != 0 || zero.DaySeconds != 0 {
		t.Fatalf("zero seconds = %+v, want recorded=true with 0 seconds", zero)
	}
	empty := h.stats(t, "2026-03-01", "2026-03-01")
	if len(empty.Days) != 0 || len(empty.Books) != 0 || empty.CurrentStreakDays != 0 || empty.LongestStreakDays != 0 {
		t.Fatalf("stats after zero seconds = %+v, want empty", empty)
	}

	// Explicit title is stored and preserved on a subsequent call without title.
	first := h.recordTime(t, `{"relPath":"shared/novel.epub","day":"2026-03-01","seconds":180,"title":"Dune"}`)
	if !first.Recorded || first.AddedSeconds != 180 || first.BookSeconds != 180 || first.DaySeconds != 180 || first.Title != "Dune" {
		t.Fatalf("first POST = %+v", first)
	}
	second := h.recordTime(t, `{"relPath":"/shared/../shared/novel.epub","day":"2026-03-01","seconds":120}`)
	if second.AddedSeconds != 120 || second.BookSeconds != 300 || second.DaySeconds != 300 || second.Title != "Dune" {
		t.Fatalf("second POST (canonical path) = %+v, want bookSeconds=300, title=Dune", second)
	}

	// A book not yet indexed without an explicit title falls back to its file name stem.
	third := h.recordTime(t, `{"relPath":"shared/manual.pdf","day":"2026-03-01","seconds":200}`)
	if third.Title != "manual" || third.BookSeconds != 200 || third.DaySeconds != 500 {
		t.Fatalf("third POST = %+v, want title=manual, bookSeconds=200, daySeconds=500", third)
	}

	// Indexing book_library updates the live title reported in stats.
	indexBookTitle(t, h.database.Queries, "", "shared/manual.pdf", "User Manual")
	st := h.stats(t, "2026-03-01", "2026-03-01")
	wantDays := []reading.DayTotal{{Day: "2026-03-01", Seconds: 500}}
	if !slices.Equal(st.Days, wantDays) {
		t.Fatalf("days = %+v, want %+v", st.Days, wantDays)
	}
	wantBooks := []reading.BookTotal{
		{RelPath: "shared/novel.epub", Title: "Dune", Seconds: 300},
		{RelPath: "shared/manual.pdf", Title: "User Manual", Seconds: 200},
	}
	if !slices.Equal(st.Books, wantBooks) {
		t.Fatalf("books = %+v, want %+v", st.Books, wantBooks)
	}
}

func TestReadingTime_Clamps(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()

	// Single-call clamp: > 600s is clamped to 600s.
	clamped := h.recordTime(t, `{"relPath":"shared/novel.epub","day":"2026-03-10","seconds":3600}`)
	if clamped.AddedSeconds != reading.MaxReadingTimeCallSeconds || clamped.BookSeconds != 600 || clamped.DaySeconds != 600 {
		t.Fatalf("per-call clamp = %+v, want added=600, book=600, day=600", clamped)
	}

	// Per-day clamp across multiple books (including deleted books).
	if _, err := h.database.Queries.AddReadingDaySeconds(ctx, db.AddReadingDaySecondsParams{
		UserID:        h.founder.UserID,
		Day:           "2026-03-11",
		DeviceSerial:  "",
		RelPath:       "shared/novel.epub",
		Title:         "Dune",
		FallbackTitle: "novel",
		Seconds:       reading.MaxReadingTimeDaySeconds - 250,
	}); err != nil {
		t.Fatal(err)
	}
	// Archive that book so its seconds stay as a deleted row on 2026-03-11.
	if err := h.database.Queries.ArchiveReadingDaysUnder(ctx, db.ArchiveReadingDaysUnderParams{
		DeviceSerial: "", RelPath: "shared/novel.epub",
	}); err != nil {
		t.Fatal(err)
	}

	// Adding 500s to another book only fits 250s before hitting 86,400s.
	capped := h.recordTime(t, `{"relPath":"shared/manual.pdf","day":"2026-03-11","seconds":500}`)
	if capped.AddedSeconds != 250 || capped.BookSeconds != 250 || capped.DaySeconds != reading.MaxReadingTimeDaySeconds {
		t.Fatalf("per-day clamp = %+v, want added=250, book=250, day=86400", capped)
	}

	// Once the day is full, further increments add 0.
	full := h.recordTime(t, `{"relPath":"shared/manual.pdf","day":"2026-03-11","seconds":300}`)
	if full.AddedSeconds != 0 || full.BookSeconds != 250 || full.DaySeconds != reading.MaxReadingTimeDaySeconds || !full.Recorded {
		t.Fatalf("full day = %+v, want added=0, book=250, day=86400, recorded=true", full)
	}
}

func TestReadingTime_ValidationAndAccess(t *testing.T) {
	h := newHarness(t)
	longTitle := strings.Repeat("a", reading.MaxTitleBytes+1)

	for name, req := range map[string][3]string{
		"bad json":           {http.MethodPost, "/api/v0/reading/time", `{"relPath":`},
		"missing relPath":    {http.MethodPost, "/api/v0/reading/time", `{"day":"2026-03-01","seconds":60}`},
		"missing day":        {http.MethodPost, "/api/v0/reading/time", `{"relPath":"shared/novel.epub","seconds":60}`},
		"short day":          {http.MethodPost, "/api/v0/reading/time", `{"relPath":"shared/novel.epub","day":"2026-3-1","seconds":60}`},
		"nonexistent day":    {http.MethodPost, "/api/v0/reading/time", `{"relPath":"shared/novel.epub","day":"2026-02-30","seconds":60}`},
		"invalid month":      {http.MethodPost, "/api/v0/reading/time", `{"relPath":"shared/novel.epub","day":"2026-13-01","seconds":60}`},
		"negative seconds":   {http.MethodPost, "/api/v0/reading/time", `{"relPath":"shared/novel.epub","day":"2026-03-01","seconds":-1}`},
		"title too long":     {http.MethodPost, "/api/v0/reading/time", `{"relPath":"shared/novel.epub","day":"2026-03-01","seconds":60,"title":"` + longTitle + `"}`},
		"stats missing from": {http.MethodGet, "/api/v0/reading/stats?to=2026-03-01", ""},
		"stats missing to":   {http.MethodGet, "/api/v0/reading/stats?from=2026-03-01", ""},
		"stats bad from":     {http.MethodGet, "/api/v0/reading/stats?from=2026-02-30&to=2026-03-01", ""},
		"stats bad to":       {http.MethodGet, "/api/v0/reading/stats?from=2026-03-01&to=nope", ""},
		"stats inverted":     {http.MethodGet, "/api/v0/reading/stats?from=2026-03-10&to=2026-03-01", ""},
	} {
		if w := h.do(req[0], req[1], req[2]); w.Code != http.StatusBadRequest {
			t.Errorf("%s = %d %s, want 400", name, w.Code, w.Body.String())
		}
	}

	// Missing file, folder, traversal, and unknown device return 404.
	for name, body := range map[string]string{
		"missing":   `{"relPath":"shared/missing.epub","day":"2026-03-01","seconds":60}`,
		"folder":    `{"relPath":"shared","day":"2026-03-01","seconds":60}`,
		"traversal": `{"relPath":"../../etc/passwd","day":"2026-03-01","seconds":60}`,
		"device":    `{"relPath":"shared/novel.epub","deviceSerial":"GONE","day":"2026-03-01","seconds":60}`,
	} {
		if w := h.do(http.MethodPost, "/api/v0/reading/time", body); w.Code != http.StatusNotFound {
			t.Errorf("%s = %d %s, want 404", name, w.Code, w.Body.String())
		}
	}

	// Books-only account (carol) can record time on books she can read, not
	// non-book files or private books.
	*h.principal = h.carol
	got := h.recordTime(t, `{"relPath":"shared/novel.epub","day":"2026-03-01","seconds":90}`)
	if got.AddedSeconds != 90 {
		t.Fatalf("carol book POST = %+v, want added=90", got)
	}
	if w := h.do(http.MethodPost, "/api/v0/reading/time", `{"relPath":"shared/notes.txt","day":"2026-03-01","seconds":60}`); w.Code != http.StatusNotFound {
		t.Errorf("carol non-book POST = %d %s, want 404", w.Code, w.Body.String())
	}
	if w := h.do(http.MethodPost, "/api/v0/reading/time", `{"relPath":"private/diary.epub","day":"2026-03-01","seconds":60}`); w.Code != http.StatusNotFound {
		t.Errorf("carol private book POST = %d %s, want 404", w.Code, w.Body.String())
	}
	if st := h.stats(t, "2026-03-01", "2026-03-01"); len(st.Days) != 1 || st.Days[0].Seconds != 90 {
		t.Errorf("carol stats = %+v, want 90s on 2026-03-01", st)
	}
}

func TestReadingStats_StreaksAcrossBoundariesAndGaps(t *testing.T) {
	h := newHarness(t)
	recordDays := func(days ...string) {
		t.Helper()
		for _, d := range days {
			h.recordTime(t, fmt.Sprintf(`{"relPath":"shared/novel.epub","day":%q,"seconds":60}`, d))
		}
	}

	// Month boundary (Jan 30 -> Feb 1) + year boundary (Dec 30 -> Jan 1) + leap day.
	recordDays(
		"2024-02-28", "2024-02-29", "2024-03-01", // 3-day leap-year streak
		"2025-12-30", "2025-12-31", "2026-01-01", // 3-day year-boundary streak
		"2026-01-29", "2026-01-30", "2026-01-31", "2026-02-01", "2026-02-02", // 5-day month-boundary streak
		// Gap on 2026-02-03
		"2026-02-04", "2026-02-05", // 2-day current streak
	)

	// At 2026-02-05: current=2, longest=5 (even when querying a narrow range).
	st := h.stats(t, "2026-02-04", "2026-02-05")
	if st.CurrentStreakDays != 2 || st.LongestStreakDays != 5 {
		t.Errorf("at 2026-02-05: current=%d longest=%d, want 2 and 5", st.CurrentStreakDays, st.LongestStreakDays)
	}
	if len(st.Days) != 2 {
		t.Errorf("narrow range days = %+v, want 2 days", st.Days)
	}

	// Grace day (read yesterday, not yet today): current is still 2.
	grace := h.stats(t, "2026-02-01", "2026-02-06")
	if grace.CurrentStreakDays != 2 || grace.LongestStreakDays != 5 {
		t.Errorf("grace day 2026-02-06: current=%d longest=%d, want 2 and 5", grace.CurrentStreakDays, grace.LongestStreakDays)
	}

	// Missed a full day: current drops to 0, longest stays 5.
	broken := h.stats(t, "2026-02-01", "2026-02-07")
	if broken.CurrentStreakDays != 0 || broken.LongestStreakDays != 5 {
		t.Errorf("broken 2026-02-07: current=%d longest=%d, want 0 and 5", broken.CurrentStreakDays, broken.LongestStreakDays)
	}

	// Anchored at the month boundary end (Feb 2) with from=Feb 1: streak crosses back into January.
	monthBound := h.stats(t, "2026-02-01", "2026-02-02")
	if monthBound.CurrentStreakDays != 5 || monthBound.LongestStreakDays != 5 {
		t.Errorf("month boundary 2026-02-02: current=%d longest=%d, want 5 and 5", monthBound.CurrentStreakDays, monthBound.LongestStreakDays)
	}

	// Anchored at leap-year boundary (2024-03-01): 3 days across Feb 28, Feb 29, Mar 1.
	leap := h.stats(t, "2024-02-28", "2024-03-01")
	if leap.CurrentStreakDays != 3 || leap.LongestStreakDays != 5 {
		t.Errorf("leap boundary 2024-03-01: current=%d longest=%d, want 3 and 5", leap.CurrentStreakDays, leap.LongestStreakDays)
	}

	// Anchored at year boundary (2026-01-01): 3 days across Dec 30, Dec 31, Jan 1.
	yearBound := h.stats(t, "2025-12-30", "2026-01-01")
	if yearBound.CurrentStreakDays != 3 || yearBound.LongestStreakDays != 5 {
		t.Errorf("year boundary 2026-01-01: current=%d longest=%d, want 3 and 5", yearBound.CurrentStreakDays, yearBound.LongestStreakDays)
	}
}

func TestReadingStats_TwoUsersIsolatedAndFinishedBooks(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	q := h.database.Queries

	indexBookTitle(t, q, "", "shared/novel.epub", "Shared Novel")
	indexBookTitle(t, q, "", "private/diary.epub", "Private Diary")

	// Founder reads and finishes both shared/novel.epub and private/diary.epub.
	h.recordTime(t, `{"relPath":"shared/novel.epub","day":"2026-03-05","seconds":300}`)
	h.recordTime(t, `{"relPath":"private/diary.epub","day":"2026-03-06","seconds":400}`)
	if _, err := q.MarkReadingFinished(ctx, db.MarkReadingFinishedParams{
		UserID: h.founder.UserID, RelPath: "shared/novel.epub",
		Now: time.Date(2026, 3, 5, 12, 0, 0, 0, time.UTC),
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := q.MarkReadingFinished(ctx, db.MarkReadingFinishedParams{
		UserID: h.founder.UserID, RelPath: "private/diary.epub",
		Now: time.Date(2026, 3, 6, 18, 0, 0, 0, time.UTC),
	}); err != nil {
		t.Fatal(err)
	}
	// Finished outside range should not appear.
	if _, err := q.MarkReadingFinished(ctx, db.MarkReadingFinishedParams{
		UserID: h.founder.UserID, RelPath: "shared/manual.pdf",
		Now: time.Date(2026, 3, 1, 10, 0, 0, 0, time.UTC),
	}); err != nil {
		t.Fatal(err)
	}

	// Bob records his own reading and also has a reading_state row on a private
	// book he cannot read (simulating revoked access) + a missing file.
	*h.principal = h.bob
	h.recordTime(t, `{"relPath":"shared/novel.epub","day":"2026-03-05","seconds":120}`)
	if _, err := q.MarkReadingFinished(ctx, db.MarkReadingFinishedParams{
		UserID: h.bob.UserID, RelPath: "shared/novel.epub",
		Now: time.Date(2026, 3, 5, 15, 0, 0, 0, time.UTC),
	}); err != nil {
		t.Fatal(err)
	}
	for _, hidden := range []string{"private/diary.epub", "shared/gone.epub"} {
		if _, err := q.MarkReadingFinished(ctx, db.MarkReadingFinishedParams{
			UserID: h.bob.UserID, RelPath: hidden,
			Now: time.Date(2026, 3, 6, 15, 0, 0, 0, time.UTC),
		}); err != nil {
			t.Fatal(err)
		}
	}
	// Also seed a reading_days row for bob on private/diary.epub (revoked path).
	if _, err := q.AddReadingDaySeconds(ctx, db.AddReadingDaySecondsParams{
		UserID: h.bob.UserID, Day: "2026-03-06", RelPath: "private/diary.epub",
		Title: "Revoked Book", FallbackTitle: "diary", Seconds: 90,
	}); err != nil {
		t.Fatal(err)
	}

	bobStats := h.stats(t, "2026-03-05", "2026-03-06")
	if len(bobStats.Days) != 2 || bobStats.Days[0].Seconds != 120 || bobStats.Days[1].Seconds != 90 {
		t.Fatalf("bob days = %+v, want [120, 90]", bobStats.Days)
	}
	if len(bobStats.FinishedBooks) != 1 || bobStats.FinishedBooks[0].RelPath != "shared/novel.epub" || bobStats.FinishedBooks[0].Title != "Shared Novel" {
		t.Fatalf("bob finishedBooks = %+v, want only shared/novel.epub", bobStats.FinishedBooks)
	}
	// Bob's unreadable path in reading_days keeps its seconds without leaking the path.
	if len(bobStats.Books) != 2 || !bobStats.Books[1].Deleted || bobStats.Books[1].RelPath != "" || bobStats.Books[1].Seconds != 90 {
		t.Fatalf("bob books = %+v, want revoked book anonymized as deleted with 90s", bobStats.Books)
	}

	// Founder sees only founder's data (not bob's).
	*h.principal = h.founder
	founderStats := h.stats(t, "2026-03-05", "2026-03-06")
	if len(founderStats.Days) != 2 || founderStats.Days[0].Seconds != 300 || founderStats.Days[1].Seconds != 400 {
		t.Fatalf("founder days = %+v, want [300, 400]", founderStats.Days)
	}
	if len(founderStats.FinishedBooks) != 2 ||
		founderStats.FinishedBooks[0].RelPath != "private/diary.epub" ||
		founderStats.FinishedBooks[1].RelPath != "shared/novel.epub" {
		t.Fatalf("founder finishedBooks = %+v, want private/diary.epub then shared/novel.epub", founderStats.FinishedBooks)
	}
}

func TestReadingTime_HistoryOffAndClear(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()

	// Both founder and bob record reading time and reading state.
	h.recordTime(t, `{"relPath":"shared/novel.epub","day":"2026-03-01","seconds":240}`)
	h.state(t, http.MethodPut, "/api/v0/reading", saveNovel)

	*h.principal = h.bob
	h.recordTime(t, `{"relPath":"shared/novel.epub","day":"2026-03-01","seconds":150}`)

	// Turn reading history off for founder.
	*h.principal = h.founder
	off := false
	if _, err := usersettingsutil.Save(ctx, usersettingsutil.SaveParams{
		Queries:  h.database.Queries,
		UserID:   h.founder.UserID,
		Settings: usersettingsutil.Settings{ReadingHistoryEnabled: &off},
	}); err != nil {
		t.Fatal(err)
	}

	// Recording stores nothing and returns recorded=false.
	ignored := h.recordTime(t, `{"relPath":"shared/novel.epub","day":"2026-03-02","seconds":300}`)
	if ignored.Recorded || ignored.AddedSeconds != 0 || ignored.BookSeconds != 0 || ignored.DaySeconds != 0 {
		t.Fatalf("POST with history off = %+v, want recorded=false and 0s", ignored)
	}
	// Existing history from before turning off is still untouched.
	st := h.stats(t, "2026-03-01", "2026-03-02")
	if len(st.Days) != 1 || st.Days[0].Day != "2026-03-01" || st.Days[0].Seconds != 240 {
		t.Fatalf("stats with history off = %+v, want only 2026-03-01 (240s)", st)
	}

	// Clear founder's history via DELETE /reading/history.
	if w := h.do(http.MethodDelete, "/api/v0/reading/history", ""); w.Code != http.StatusNoContent {
		t.Fatalf("DELETE /reading/history = %d %s, want 204", w.Code, w.Body.String())
	}
	cleared := h.stats(t, "2026-03-01", "2026-03-02")
	if len(cleared.Days) != 0 || len(cleared.Books) != 0 || cleared.CurrentStreakDays != 0 || cleared.LongestStreakDays != 0 {
		t.Fatalf("stats after clear = %+v, want empty", cleared)
	}
	// Founder's reading_state is preserved.
	if state := h.state(t, http.MethodGet, getNovel, ""); state.Progress != 0.25 {
		t.Fatalf("reading_state after clear = %+v, want progress 0.25 preserved", state)
	}

	// Bob's history is completely untouched.
	*h.principal = h.bob
	bobStats := h.stats(t, "2026-03-01", "2026-03-02")
	if len(bobStats.Days) != 1 || bobStats.Days[0].Seconds != 150 {
		t.Fatalf("bob stats after founder cleared = %+v, want 150s untouched", bobStats)
	}
}

func TestReadingDays_MoveRenameCrossDeviceAndOverwrite(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()

	// Record time for two books: one with filename-derived title, one with explicit title.
	h.recordTime(t, `{"relPath":"shared/novel.epub","day":"2026-03-01","seconds":200}`)
	h.recordTime(t, `{"relPath":"shared/manual.pdf","day":"2026-03-01","seconds":100,"title":"Field Manual"}`)
	*h.principal = h.bob
	h.recordTime(t, `{"relPath":"shared/novel.epub","day":"2026-03-01","seconds":150}`)

	// 1. Single-file rename: filename-derived title updates ("novel" -> "epic").
	if err := files.MoveFile(files.MoveFileParams{
		Ctx: ctx, Registry: h.store.Registry, EventBus: newBus(t), Database: h.database,
		OldFilePath: "shared/novel.epub", NewFilePath: "shared/epic.epub",
	}); err != nil {
		t.Fatal(err)
	}
	// 2. Single-file rename with explicit title: explicit title "Field Manual" stays.
	if err := files.MoveFile(files.MoveFileParams{
		Ctx: ctx, Registry: h.store.Registry, EventBus: newBus(t), Database: h.database,
		OldFilePath: "shared/manual.pdf", NewFilePath: "shared/handbook.pdf",
	}); err != nil {
		t.Fatal(err)
	}
	// 3. Folder rename carries every account's rows.
	if err := files.MoveFile(files.MoveFileParams{
		Ctx: ctx, Registry: h.store.Registry, EventBus: newBus(t), Database: h.database,
		OldFilePath: "shared", NewFilePath: "library",
	}); err != nil {
		t.Fatal(err)
	}
	testkit.GrantPathAccess(t, h.database, h.bob.UserID, "library", accessutil.Read)

	bobStats := h.stats(t, "2026-03-01", "2026-03-01")
	if len(bobStats.Books) != 1 || bobStats.Books[0].RelPath != "library/epic.epub" || bobStats.Books[0].Title != "epic" || bobStats.Books[0].Seconds != 150 {
		t.Fatalf("bob books after rename+folder move = %+v, want library/epic.epub (title=epic, 150s)", bobStats.Books)
	}

	*h.principal = h.founder
	founderStats := h.stats(t, "2026-03-01", "2026-03-01")
	wantBooks := []reading.BookTotal{
		{RelPath: "library/epic.epub", Title: "epic", Seconds: 200},
		{RelPath: "library/handbook.pdf", Title: "Field Manual", Seconds: 100},
	}
	if !slices.Equal(founderStats.Books, wantBooks) {
		t.Fatalf("founder books after moves = %+v, want %+v", founderStats.Books, wantBooks)
	}

	// 4. Cross-device move updates device_serial and rel_path cleanly.
	if err := reading.MovePath(ctx, h.database.Queries, "", "library/epic.epub", "USB-1", "books/epic.epub"); err != nil {
		t.Fatal(err)
	}
	afterUSB := h.stats(t, "2026-03-01", "2026-03-01")
	if afterUSB.Books[0].DeviceSerial != "USB-1" || afterUSB.Books[0].RelPath != "books/epic.epub" || afterUSB.Books[0].Seconds != 200 {
		t.Fatalf("after cross-device move = %+v, want USB-1 books/epic.epub", afterUSB.Books)
	}

	// 5. Overwriting a destination book archives the overwritten book's seconds
	// under its title rather than losing them or colliding.
	if err := reading.MovePath(ctx, h.database.Queries, "USB-1", "books/epic.epub", "", "library/handbook.pdf"); err != nil {
		t.Fatal(err)
	}
	afterOverwrite := h.stats(t, "2026-03-01", "2026-03-01")
	if len(afterOverwrite.Days) != 1 || afterOverwrite.Days[0].Seconds != 300 {
		t.Fatalf("day total after overwrite = %+v, want 300s preserved", afterOverwrite.Days)
	}
	wantAfterOverwrite := []reading.BookTotal{
		{RelPath: "library/handbook.pdf", Title: "handbook", Seconds: 200, Deleted: false},
		{RelPath: "", Title: "Field Manual", Seconds: 100, Deleted: true},
	}
	if !slices.Equal(afterOverwrite.Books, wantAfterOverwrite) {
		t.Fatalf("books after overwrite = %+v, want %+v", afterOverwrite.Books, wantAfterOverwrite)
	}
}

func TestReadingDays_DeletePreservesTitleAndNewFileStartsFresh(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()

	indexBookTitle(t, h.database.Queries, "", "shared/novel.epub", "Dune")
	h.recordTime(t, `{"relPath":"shared/novel.epub","day":"2026-03-01","seconds":300}`)
	h.recordTime(t, `{"relPath":"shared/novel.epub","day":"2026-03-02","seconds":400}`)

	if err := files.DeleteFiles(files.DeleteFilesParams{
		Registry: h.store.Registry, EventBus: newBus(t), Database: h.database,
		FilePaths: []string{"shared/novel.epub"}, TrashedBy: h.founder.UserID,
	}); err != nil {
		t.Fatal(err)
	}

	// Wait for async delete cleanup to archive the rows.
	archived := func() bool {
		st := h.stats(t, "2026-03-01", "2026-03-02")
		return len(st.Books) == 1 && st.Books[0].Deleted
	}
	for deadline := time.Now().Add(5 * time.Second); !archived() && time.Now().Before(deadline); {
		time.Sleep(10 * time.Millisecond)
	}
	if !archived() {
		t.Fatalf("deleted book was not archived in reading_days: %+v", h.stats(t, "2026-03-01", "2026-03-02"))
	}

	st := h.stats(t, "2026-03-01", "2026-03-02")
	wantDays := []reading.DayTotal{
		{Day: "2026-03-01", Seconds: 300},
		{Day: "2026-03-02", Seconds: 400},
	}
	if !slices.Equal(st.Days, wantDays) {
		t.Fatalf("days after delete = %+v, want %+v (totals must not shrink)", st.Days, wantDays)
	}
	wantBooks := []reading.BookTotal{
		{DeviceSerial: "", RelPath: "", Title: "Dune", Seconds: 700, Deleted: true},
	}
	if !slices.Equal(st.Books, wantBooks) {
		t.Fatalf("books after delete = %+v, want %+v", st.Books, wantBooks)
	}
	if st.CurrentStreakDays != 2 || st.LongestStreakDays != 2 {
		t.Fatalf("streaks after delete = (%d, %d), want (2, 2)", st.CurrentStreakDays, st.LongestStreakDays)
	}

	// Placing a new file at the same path starts fresh and never inherits old deleted stats.
	if err := h.store.Files.Write(ctx, "shared/novel.epub", strings.NewReader("new edition"), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	if err := h.database.Queries.DeleteBook(ctx, db.DeleteBookParams{DeviceSerial: "", RelPath: "shared/novel.epub"}); err != nil {
		t.Fatal(err)
	}
	newRec := h.recordTime(t, `{"relPath":"shared/novel.epub","day":"2026-03-01","seconds":120,"title":"Foundation"}`)
	if newRec.BookSeconds != 120 || newRec.DaySeconds != 420 || newRec.Title != "Foundation" {
		t.Fatalf("new file at old path = %+v, want bookSeconds=120, daySeconds=420, title=Foundation", newRec)
	}

	afterNew := h.stats(t, "2026-03-01", "2026-03-02")
	wantBooksAfterNew := []reading.BookTotal{
		{DeviceSerial: "", RelPath: "", Title: "Dune", Seconds: 700, Deleted: true},
		{DeviceSerial: "", RelPath: "shared/novel.epub", Title: "Foundation", Seconds: 120, Deleted: false},
	}
	if !slices.Equal(afterNew.Books, wantBooksAfterNew) {
		t.Fatalf("books after new file at same path = %+v, want %+v", afterNew.Books, wantBooksAfterNew)
	}

	// Folder delete also archives every book under the folder.
	if err := h.store.Files.Write(ctx, "shared/sub/guide.pdf", strings.NewReader("pdf"), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	h.recordTime(t, `{"relPath":"shared/sub/guide.pdf","day":"2026-03-03","seconds":250,"title":"Field Guide"}`)
	if err := reading.DeleteUnder(ctx, h.database.Queries, "", "shared/sub"); err != nil {
		t.Fatal(err)
	}
	folderStats := h.stats(t, "2026-03-03", "2026-03-03")
	wantFolderBooks := []reading.BookTotal{
		{DeviceSerial: "", RelPath: "", Title: "Field Guide", Seconds: 250, Deleted: true},
	}
	if !slices.Equal(folderStats.Books, wantFolderBooks) {
		t.Fatalf("books after folder delete = %+v, want %+v", folderStats.Books, wantFolderBooks)
	}
}

func TestReadingTime_ConcurrentDayClamp(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()

	const remaining int64 = 2400
	if _, err := h.database.Queries.AddReadingDaySeconds(ctx, db.AddReadingDaySecondsParams{
		UserID:        h.founder.UserID,
		Day:           "2026-03-20",
		DeviceSerial:  "",
		RelPath:       "shared/novel.epub",
		Title:         "Dune",
		FallbackTitle: "novel",
		Seconds:       reading.MaxReadingTimeDaySeconds - remaining,
	}); err != nil {
		t.Fatal(err)
	}

	const workers = 10
	results := make([]reading.RecordedTime, workers)
	errs := make([]error, workers)
	var wg sync.WaitGroup
	wg.Add(workers)
	for i := range workers {
		go func(idx int) {
			defer wg.Done()
			res, err := reading.RecordTime(ctx, reading.RecordTimeParams{
				DB:      h.database.Db,
				UserID:  h.founder.UserID,
				RelPath: "shared/novel.epub",
				Day:     "2026-03-20",
				Seconds: reading.MaxReadingTimeCallSeconds,
			})
			results[idx] = res.Recorded
			errs[idx] = err
		}(i)
	}
	wg.Wait()

	var totalAdded int64
	for i := range workers {
		if errs[i] != nil {
			t.Fatalf("worker %d err = %v", i, errs[i])
		}
		totalAdded += results[i].AddedSeconds
	}
	if totalAdded != remaining {
		t.Errorf("sum of AddedSeconds across %d concurrent calls = %d, want %d", workers, totalAdded, remaining)
	}
	total, err := h.database.Queries.GetReadingDayTotal(ctx, db.GetReadingDayTotalParams{
		UserID: h.founder.UserID,
		Day:    "2026-03-20",
	})
	if err != nil {
		t.Fatal(err)
	}
	if total != reading.MaxReadingTimeDaySeconds {
		t.Errorf("stored day total = %d, want %d", total, reading.MaxReadingTimeDaySeconds)
	}
}
