package music_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// userOnUSB creates an account granted read on paths on usbSerial and returns
// both its user ID and loaded Access.
func userOnUSB(t *testing.T, database *db.DatabaseSqlc, username string, paths ...string) (int64, accessutil.Access) {
	t.Helper()
	ctx := context.Background()
	mountPoint := t.TempDir()
	if err := os.MkdirAll(filepath.Join(mountPoint, "quark", "data", "files"), 0o755); err != nil {
		t.Fatal(err)
	}
	user := testkit.CreateUser(t, database, username)
	for _, p := range paths {
		if err := database.Queries.SetUserPathAccess(ctx, db.SetUserPathAccessParams{
			DeviceSerial: usbSerial,
			RelPath:      p,
			UserID:       sql.NullInt64{Int64: user.ID, Valid: true},
			Level:        accessutil.Read.String(),
		}); err != nil {
			t.Fatal(err)
		}
	}
	loaded, err := accessutil.Load(accessutil.LoadParams{
		Ctx:       ctx,
		Database:  database,
		Principal: accessutil.Principal{UserID: user.ID},
		Storage:   storageutil.NewStorageService(usbDetector{mountPoint: mountPoint, serial: usbSerial}),
	})
	if err != nil {
		t.Fatal(err)
	}
	return user.ID, loaded.Access
}

func historyTitles(entries []music.HistoryEntry) []string {
	out := make([]string, 0, len(entries))
	for _, e := range entries {
		out = append(out, e.Track.Title)
	}
	return out
}

func TestRecordPlayAndListHistory_SortsAndCounts(t *testing.T) {
	database := library(t)
	ctx := context.Background()
	userID, access := userOnUSB(t, database, "listener", "shared")

	t0 := time.Date(2026, 5, 1, 10, 0, 0, 0, time.UTC)
	record := func(rel string, at time.Time) {
		t.Helper()
		if err := music.RecordPlay(music.RecordPlayParams{
			Ctx:      ctx,
			DB:       database.Db,
			UserID:   userID,
			Serial:   usbSerial,
			RelPath:  rel,
			PlayedAt: at,
		}); err != nil {
			t.Fatalf("RecordPlay(%q): %v", rel, err)
		}
	}

	// Play Alpha twice (earlier), beta three times (oldest last play), Gamma once (most recent).
	record("shared/mixed/1.flac", t0.Add(time.Minute))
	record("shared/mixed/1.flac", t0.Add(3*time.Minute))
	record("shared/mixed/2.flac", t0)
	record("shared/mixed/2.flac", t0.Add(time.Minute))
	record("shared/mixed/2.flac", t0.Add(2*time.Minute))
	// Out-of-order older timestamp must not move lastPlayedAt backwards.
	record("shared/solo/1.flac", t0.Add(5*time.Minute))
	record("shared/solo/1.flac", t0.Add(time.Minute))

	recent, err := music.ListHistory(music.ListHistoryParams{
		Ctx:    ctx,
		DB:     database.Db,
		Access: access,
		UserID: userID,
		Sort:   music.HistorySortRecent,
	})
	if err != nil {
		t.Fatal(err)
	}
	// Gamma (count 2, t0+5m), Alpha (count 2, t0+3m), beta (count 3, t0+2m)
	if got, want := historyTitles(recent.Tracks), []string{"Gamma", "Alpha", "beta"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("recent titles = %v, want %v", got, want)
	}
	if !recent.Tracks[0].LastPlayedAt.Equal(t0.Add(5 * time.Minute)) {
		t.Errorf("Gamma lastPlayedAt = %v, want %v", recent.Tracks[0].LastPlayedAt, t0.Add(5*time.Minute))
	}

	most, err := music.ListHistory(music.ListHistoryParams{
		Ctx:    ctx,
		DB:     database.Db,
		Access: access,
		UserID: userID,
		Sort:   music.HistorySortMost,
	})
	if err != nil {
		t.Fatal(err)
	}
	// beta (3), Gamma (2, t0+5m), Alpha (2, t0+3m) — tie broken by recency.
	if got, want := historyTitles(most.Tracks), []string{"beta", "Gamma", "Alpha"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("most titles = %v, want %v", got, want)
	}
	wantCounts := []int64{3, 2, 2}
	gotCounts := []int64{most.Tracks[0].PlayCount, most.Tracks[1].PlayCount, most.Tracks[2].PlayCount}
	if !reflect.DeepEqual(gotCounts, wantCounts) {
		t.Errorf("most counts = %v, want %v", gotCounts, wantCounts)
	}

	// Empty sort defaults to recent; limit caps result length.
	defaultRecent, err := music.ListHistory(music.ListHistoryParams{
		Ctx:    ctx,
		DB:     database.Db,
		Access: access,
		Limit:  2,
	})
	if err != nil {
		t.Fatal(err)
	}
	if got, want := historyTitles(defaultRecent.Tracks), []string{"Gamma", "Alpha"}; !reflect.DeepEqual(got, want) {
		t.Errorf("limited recent = %v, want %v", got, want)
	}

	if _, err := music.ListHistory(music.ListHistoryParams{
		Ctx:    ctx,
		DB:     database.Db,
		Access: access,
		Sort:   "bogus",
	}); !errors.Is(err, music.ErrInvalidHistorySort) {
		t.Errorf("bogus sort err = %v, want ErrInvalidHistorySort", err)
	}

	if err := music.RecordPlay(music.RecordPlayParams{
		Ctx:     ctx,
		DB:      database.Db,
		UserID:  userID,
		RelPath: "/",
	}); !errors.Is(err, music.ErrInvalidPlay) {
		t.Errorf("empty canonical path err = %v, want ErrInvalidPlay", err)
	}
}

func TestRecordPlayAndListHistory_PerUserAndAccessFiltered(t *testing.T) {
	database := library(t)
	ctx := context.Background()
	aliceID, aliceAccess := userOnUSB(t, database, "alice", "shared", "private")
	bobID, bobAccess := userOnUSB(t, database, "bob", "shared")

	t0 := time.Date(2026, 5, 1, 12, 0, 0, 0, time.UTC)
	if err := music.RecordPlay(music.RecordPlayParams{
		Ctx: ctx, DB: database.Db, UserID: aliceID, Serial: usbSerial, RelPath: "shared/mixed/1.flac", PlayedAt: t0,
	}); err != nil {
		t.Fatal(err)
	}
	if err := music.RecordPlay(music.RecordPlayParams{
		Ctx: ctx, DB: database.Db, UserID: aliceID, Serial: usbSerial, RelPath: "private/secret/1.flac", PlayedAt: t0.Add(time.Minute),
	}); err != nil {
		t.Fatal(err)
	}
	// Bob previously played a private track before his access was revoked.
	if err := music.RecordPlay(music.RecordPlayParams{
		Ctx: ctx, DB: database.Db, UserID: bobID, Serial: usbSerial, RelPath: "private/secret/1.flac", PlayedAt: t0.Add(2 * time.Minute),
	}); err != nil {
		t.Fatal(err)
	}

	bobHistory, err := music.ListHistory(music.ListHistoryParams{
		Ctx: ctx, DB: database.Db, Access: bobAccess, UserID: bobID,
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(bobHistory.Tracks) != 0 {
		t.Errorf("bob sees %+v, want empty (alice's shared play is isolated and private track is unreadable)", bobHistory.Tracks)
	}

	aliceHistory, err := music.ListHistory(music.ListHistoryParams{
		Ctx: ctx, DB: database.Db, Access: aliceAccess, UserID: aliceID,
	})
	if err != nil {
		t.Fatal(err)
	}
	if got, want := historyTitles(aliceHistory.Tracks), []string{"Epsilon", "Alpha"}; !reflect.DeepEqual(got, want) {
		t.Errorf("alice titles = %v, want %v", got, want)
	}

	// Deleting a track from the music_tracks index omits it from history.
	if err := music.DeletePath(music.DeletePathParams{
		Ctx: ctx, DB: database.Db, Serial: usbSerial, RelPath: "private/secret/1.flac",
	}); err != nil {
		t.Fatal(err)
	}
	afterDelete, err := music.ListHistory(music.ListHistoryParams{
		Ctx: ctx, DB: database.Db, Access: aliceAccess, UserID: aliceID,
	})
	if err != nil {
		t.Fatal(err)
	}
	if got, want := historyTitles(afterDelete.Tracks), []string{"Alpha"}; !reflect.DeepEqual(got, want) {
		t.Errorf("alice titles after delete = %v, want %v", got, want)
	}
}

func (h musicHarness) postPlay(t *testing.T, body string) int {
	t.Helper()
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/api/v1/music/plays", strings.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	h.engine.ServeHTTP(w, req)
	return w.Code
}

func (h musicHarness) history(t *testing.T, query string) music.HistoryResponse {
	t.Helper()
	var got music.HistoryResponse
	if code := h.get(t, "/api/v1/music/history"+query, &got); code != http.StatusOK {
		t.Fatalf("GET /api/v1/music/history%s = %d, want 200", query, code)
	}
	return got
}

// TestPlayHistoryRoutes: recording plays checks read access, answers 204,
// separates histories per account, and hides paths the caller can no longer read.
func TestPlayHistoryRoutes(t *testing.T) {
	h := newMusicHarness(t)

	h.as(h.member)
	if got := h.history(t, ""); len(got.Tracks) != 0 {
		t.Fatalf("empty member history = %+v, want []", got.Tracks)
	}

	// Leading slash is canonicalized; Alpha played once, Beta played twice.
	for _, body := range []string{
		`{"serial":"","relPath":"/shared/mixed/1.flac"}`,
		`{"serial":"","relPath":"shared/mixed/2.flac"}`,
		`{"serial":"","relPath":"shared/mixed/2.flac"}`,
	} {
		if code := h.postPlay(t, body); code != http.StatusNoContent {
			t.Fatalf("POST %s = %d, want 204", body, code)
		}
	}
	// Make Alpha most recently played after Beta's two plays.
	time.Sleep(2 * time.Millisecond)
	if code := h.postPlay(t, `{"serial":"","relPath":"shared/mixed/1.flac"}`); code != http.StatusNoContent {
		t.Fatalf("POST second Alpha play = %d, want 204", code)
	}

	recent := h.history(t, "?sort=recent")
	if len(recent.Tracks) != 2 || recent.Tracks[0].Track.Title != "Alpha" || recent.Tracks[1].Track.Title != "Beta" {
		t.Errorf("recent = %+v, want Alpha then Beta", recent.Tracks)
	}
	most := h.history(t, "?sort=most")
	if len(most.Tracks) != 2 || most.Tracks[0].Track.Title != "Alpha" || most.Tracks[1].Track.Title != "Beta" {
		t.Errorf("most with tied counts = %+v, want Alpha (more recent) then Beta", most.Tracks)
	}
	if code := h.postPlay(t, `{"serial":"","relPath":"shared/mixed/2.flac"}`); code != http.StatusNoContent {
		t.Fatalf("POST third Beta play = %d, want 204", code)
	}
	most = h.history(t, "?sort=most")
	if got := []string{most.Tracks[0].Track.Title, most.Tracks[1].Track.Title}; !reflect.DeepEqual(got, []string{"Beta", "Alpha"}) ||
		most.Tracks[0].PlayCount != 3 || most.Tracks[1].PlayCount != 2 {
		t.Errorf("most = %+v, want Beta(3) then Alpha(2)", most.Tracks)
	}

	// Refusals: private path returns 404 and records nothing; invalid inputs return 400.
	if code := h.postPlay(t, `{"relPath":"private/secret/1.flac"}`); code != http.StatusNotFound {
		t.Errorf("member POST private = %d, want 404", code)
	}
	for _, body := range []string{`{"relPath":""}`, `{"relPath":"/"}`, `not json`} {
		if code := h.postPlay(t, body); code != http.StatusBadRequest {
			t.Errorf("POST %s = %d, want 400", body, code)
		}
	}
	for _, query := range []string{"?sort=bogus", "?limit=-1", "?limit=x"} {
		if code := h.get(t, "/api/v1/music/history"+query, nil); code != http.StatusBadRequest {
			t.Errorf("GET history%s = %d, want 400", query, code)
		}
	}

	// Admin has its own empty history; member's plays are invisible to admin.
	h.as(h.admin)
	if got := h.history(t, ""); len(got.Tracks) != 0 {
		t.Errorf("admin history before playing = %+v, want empty", got.Tracks)
	}
	if code := h.postPlay(t, `{"relPath":"private/secret/1.flac"}`); code != http.StatusNoContent {
		t.Fatalf("admin POST private = %d, want 204", code)
	}
	adminMost := h.history(t, "?sort=most")
	if len(adminMost.Tracks) != 1 || adminMost.Tracks[0].Track.Title != "Epsilon" {
		t.Errorf("admin history = %+v, want only Epsilon", adminMost.Tracks)
	}

	// Revoking member's read grant hides their previously played tracks.
	ctx := context.Background()
	if _, err := h.database.Queries.DeleteUserPathAccess(ctx, db.DeleteUserPathAccessParams{
		DeviceSerial: "",
		RelPath:      "shared",
		UserID:       sql.NullInt64{Int64: h.member.UserID, Valid: true},
	}); err != nil {
		t.Fatal(err)
	}
	h.as(h.member)
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/api/v1/music/history", nil))
	var afterRevoke music.HistoryResponse
	if err := json.Unmarshal(w.Body.Bytes(), &afterRevoke); w.Code != http.StatusOK || err != nil {
		t.Fatalf("GET after revoke = %d %s: %v", w.Code, w.Body.String(), err)
	}
	if len(afterRevoke.Tracks) != 0 {
		t.Errorf("member history after revoke = %+v, want empty", afterRevoke.Tracks)
	}
}
