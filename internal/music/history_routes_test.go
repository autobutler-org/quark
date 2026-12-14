package music_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/music"
)

func (h musicHarness) postPlay(t *testing.T, body string) int {
	t.Helper()
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/api/v0/music/plays", strings.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	h.engine.ServeHTTP(w, req)
	return w.Code
}

func (h musicHarness) history(t *testing.T, query string) music.HistoryResponse {
	t.Helper()
	var got music.HistoryResponse
	if code := h.get(t, "/api/v0/music/history"+query, &got); code != http.StatusOK {
		t.Fatalf("GET /api/v0/music/history%s = %d, want 200", query, code)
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
		if code := h.get(t, "/api/v0/music/history"+query, nil); code != http.StatusBadRequest {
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
	h.engine.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/api/v0/music/history", nil))
	var afterRevoke music.HistoryResponse
	if err := json.Unmarshal(w.Body.Bytes(), &afterRevoke); w.Code != http.StatusOK || err != nil {
		t.Fatalf("GET after revoke = %d %s: %v", w.Code, w.Body.String(), err)
	}
	if len(afterRevoke.Tracks) != 0 {
		t.Errorf("member history after revoke = %+v, want empty", afterRevoke.Tracks)
	}
}
