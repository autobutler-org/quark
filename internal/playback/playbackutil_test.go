package playback_test

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/playback"
)

const (
	alice int64 = 1
	bob   int64 = 2
	clip        = "videos/clip.mp4"
)

func newQueries(t *testing.T) db.Querier {
	t.Helper()
	return dbtest.NewDB(t).Queries
}

func get(t *testing.T, queries db.Querier, userID int64, relPath string) playback.State {
	t.Helper()
	result, err := playback.Get(context.Background(), playback.GetParams{Queries: queries, UserID: userID, RelPath: relPath})
	if err != nil {
		t.Fatalf("Get: %v", err)
	}
	return result.State
}

func save(t *testing.T, queries db.Querier, userID int64, positionMs, durationMs int64) playback.State {
	t.Helper()
	result, err := playback.Save(context.Background(), playback.SaveParams{
		Queries: queries, UserID: userID, RelPath: clip, PositionMs: positionMs, DurationMs: durationMs,
	})
	if err != nil {
		t.Fatalf("Save: %v", err)
	}
	return result.State
}

func setWatched(t *testing.T, queries db.Querier, userID int64, watched bool) playback.State {
	t.Helper()
	result, err := playback.SetWatched(context.Background(), playback.SetWatchedParams{
		Queries: queries, UserID: userID, RelPath: clip, Watched: watched,
	})
	if err != nil {
		t.Fatalf("SetWatched: %v", err)
	}
	return result.State
}

func TestGet_NothingStoredIsZero(t *testing.T) {
	if got := get(t, newQueries(t), alice, clip); got != (playback.State{}) {
		t.Errorf("Get with nothing stored = %+v, want the zero state", got)
	}
}

func TestSaveThenGet_RestoresPosition(t *testing.T) {
	store := newQueries(t)
	saved := save(t, store, alice, 30_000, 100_000)
	if saved.PositionMs != 30_000 || saved.DurationMs != 100_000 || saved.Watched {
		t.Errorf("Save = %+v, want position 30000 of 100000, unwatched", saved)
	}
	if _, err := time.Parse(time.RFC3339, saved.UpdatedAt); err != nil {
		t.Errorf("UpdatedAt = %q, want RFC 3339: %v", saved.UpdatedAt, err)
	}
	// The same file however the path is spelled.
	for _, spelling := range []string{clip, "/" + clip, "videos/../videos/clip.mp4"} {
		if got := get(t, store, alice, spelling); got != saved {
			t.Errorf("Get(%q) = %+v, want %+v", spelling, got, saved)
		}
	}
}

func TestSave_NearEndCountsAsWatched(t *testing.T) {
	store := newQueries(t)
	if got := save(t, store, alice, 94_999, 100_000); got.Watched || got.PositionMs != 94_999 {
		t.Errorf("just under the threshold = %+v, want unwatched at 94999", got)
	}
	got := save(t, store, alice, 95_000, 100_000)
	if !got.Watched || got.PositionMs != 0 || got.DurationMs != 100_000 {
		t.Errorf("at the threshold = %+v, want watched at position 0 of 100000", got)
	}
	if stored := get(t, store, alice, clip); stored != got {
		t.Errorf("Get = %+v, want %+v", stored, got)
	}
}

func TestSave_UnknownDurationNeverCountsAsWatched(t *testing.T) {
	if got := save(t, newQueries(t), alice, 5_000, 0); got.Watched || got.PositionMs != 5_000 {
		t.Errorf("Save with no duration = %+v, want unwatched at 5000", got)
	}
}

func TestSave_WatchedIsSticky(t *testing.T) {
	store := newQueries(t)
	save(t, store, alice, 99_000, 100_000)
	got := save(t, store, alice, 40_000, 100_000)
	if !got.Watched || got.PositionMs != 40_000 {
		t.Errorf("mid-video save after watching = %+v, want watched at 40000", got)
	}
}

func TestSave_NegativeIsInvalid(t *testing.T) {
	store := newQueries(t)
	for _, params := range []playback.SaveParams{
		{Queries: store, UserID: alice, RelPath: clip, PositionMs: -1, DurationMs: 100},
		{Queries: store, UserID: alice, RelPath: clip, PositionMs: 1, DurationMs: -100},
	} {
		if _, err := playback.Save(context.Background(), params); !errors.Is(err, playback.ErrInvalid) {
			t.Errorf("Save(%d of %d) = %v, want ErrInvalid", params.PositionMs, params.DurationMs, err)
		}
	}
	if got := get(t, store, alice, clip); got != (playback.State{}) {
		t.Errorf("state after rejected saves = %+v, want none", got)
	}
}

func TestSetWatched_TrueResetsPositionAndKeepsDuration(t *testing.T) {
	store := newQueries(t)
	save(t, store, alice, 30_000, 100_000)
	got := setWatched(t, store, alice, true)
	if !got.Watched || got.PositionMs != 0 || got.DurationMs != 100_000 {
		t.Errorf("SetWatched(true) = %+v, want watched at 0 of 100000", got)
	}
}

func TestSetWatched_FalseClearsEverything(t *testing.T) {
	store := newQueries(t)
	save(t, store, alice, 99_000, 100_000)
	save(t, store, alice, 40_000, 100_000)
	if got := setWatched(t, store, alice, false); got != (playback.State{}) {
		t.Errorf("SetWatched(false) = %+v, want the zero state", got)
	}
	if got := get(t, store, alice, clip); got != (playback.State{}) {
		t.Errorf("Get after marking unwatched = %+v, want the zero state", got)
	}
}

func TestState_IsPerUser(t *testing.T) {
	store := newQueries(t)
	aliceState := save(t, store, alice, 30_000, 100_000)
	if got := get(t, store, bob, clip); got != (playback.State{}) {
		t.Errorf("bob sees %+v of alice's state, want none", got)
	}
	save(t, store, bob, 99_000, 100_000)
	setWatched(t, store, bob, false)
	if got := get(t, store, alice, clip); got != aliceState {
		t.Errorf("alice's state after bob's changes = %+v, want %+v", got, aliceState)
	}
}

func TestState_IsPerDevice(t *testing.T) {
	store := newQueries(t)
	save(t, store, alice, 30_000, 100_000)
	result, err := playback.Get(context.Background(), playback.GetParams{
		Queries: store, UserID: alice, DeviceSerial: "USB1", RelPath: clip,
	})
	if err != nil || result.State != (playback.State{}) {
		t.Errorf("same path on another device = %+v, %v, want the zero state", result.State, err)
	}
}

// store writes a row as it stands, at a chosen time, so a test can order rows
// by recency without sleeping.
func store(t *testing.T, queries db.Querier, userID int64, relPath string, positionMs int64, watched bool, at time.Time) {
	t.Helper()
	err := queries.UpsertPlaybackState(context.Background(), db.UpsertPlaybackStateParams{
		UserID: userID, RelPath: relPath, PositionMs: positionMs, DurationMs: 100_000, Watched: watched, UpdatedAt: at,
	})
	if err != nil {
		t.Fatalf("UpsertPlaybackState: %v", err)
	}
}

func keepAll(string, string) (bool, error) { return true, nil }

func listInProgress(t *testing.T, queries db.Querier, limit int, keep func(string, string) (bool, error)) []string {
	t.Helper()
	entries, err := playback.ListInProgress(context.Background(), queries, alice, limit, keep)
	if err != nil {
		t.Fatalf("ListInProgress: %v", err)
	}
	paths := []string{}
	for _, e := range entries {
		paths = append(paths, e.RelPath)
	}
	return paths
}

func TestListInProgress_NewestFirstAndOnlyStartedUnwatched(t *testing.T) {
	queries := newQueries(t)
	t0 := time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)
	store(t, queries, alice, "older.mp4", 10_000, false, t0)
	store(t, queries, alice, "shows/newer.mkv", 20_000, false, t0.Add(time.Hour))
	store(t, queries, alice, "watched.mp4", 0, true, t0.Add(2*time.Hour))
	store(t, queries, alice, "not-started.mp4", 0, false, t0.Add(3*time.Hour))
	store(t, queries, bob, "bobs.mp4", 10_000, false, t0.Add(4*time.Hour))

	entries, err := playback.ListInProgress(context.Background(), queries, alice, 0, keepAll)
	if err != nil {
		t.Fatal(err)
	}
	want := []playback.InProgress{
		{RelPath: "shows/newer.mkv", Name: "newer.mkv", PositionMs: 20_000, DurationMs: 100_000, UpdatedAt: "2026-12-01T13:00:00Z"},
		{RelPath: "older.mp4", Name: "older.mp4", PositionMs: 10_000, DurationMs: 100_000, UpdatedAt: "2026-12-01T12:00:00Z"},
	}
	if len(entries) != len(want) {
		t.Fatalf("ListInProgress = %+v, want %+v", entries, want)
	}
	for i := range want {
		if entries[i] != want[i] {
			t.Errorf("entry %d = %+v, want %+v", i, entries[i], want[i])
		}
	}
}

func TestListInProgress_NothingStoredIsEmptyNotNil(t *testing.T) {
	entries, err := playback.ListInProgress(context.Background(), newQueries(t), alice, 10, keepAll)
	if err != nil || entries == nil || len(entries) != 0 {
		t.Errorf("ListInProgress = %#v, %v, want an empty, non-nil list", entries, err)
	}
}

func TestListInProgress_KeepFiltersBeforeTheLimit(t *testing.T) {
	queries := newQueries(t)
	t0 := time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)
	for i, p := range []string{"a.mp4", "b.mp4", "c.mp4"} {
		store(t, queries, alice, p, 1_000, false, t0.Add(-time.Duration(i)*time.Minute))
	}
	dropA := func(_, relPath string) (bool, error) { return relPath != "a.mp4", nil }
	if got := listInProgress(t, queries, 1, dropA); len(got) != 1 || got[0] != "b.mp4" {
		t.Errorf("limit 1 without a.mp4 = %v, want [b.mp4]", got)
	}
	if got := listInProgress(t, queries, 2, keepAll); len(got) != 2 || got[0] != "a.mp4" || got[1] != "b.mp4" {
		t.Errorf("limit 2 = %v, want [a.mp4 b.mp4]", got)
	}

	boom := errors.New("boom")
	_, err := playback.ListInProgress(context.Background(), queries, alice, 10,
		func(string, string) (bool, error) { return false, boom })
	if !errors.Is(err, boom) {
		t.Errorf("ListInProgress with a failing keep = %v, want %v", err, boom)
	}
}
