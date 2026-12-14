package music_test

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/music"
)

// putNowPlaying reports body as the current caller's track and returns the
// status.
func (h musicHarness) putNowPlaying(t *testing.T, body string) int {
	t.Helper()
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPut, "/api/v0/music/now-playing", strings.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	h.engine.ServeHTTP(w, req)
	return w.Code
}

// nowPlaying is what the current caller is playing, nil when nothing.
func (h musicHarness) nowPlaying(t *testing.T) *music.NowPlaying {
	t.Helper()
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/api/v0/music/now-playing", nil))
	if w.Code != http.StatusOK {
		t.Fatalf("GET now-playing = %d: %s", w.Code, w.Body.String())
	}
	var got music.NowPlayingResponse
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	return got.Playing
}

// TestNowPlaying: a player's report is named from the library and seen by the
// same account alone; a file the caller cannot read, or none, is refused; a
// stop clears it (#4720).
func TestNowPlaying(t *testing.T) {
	h := newMusicHarness(t)
	h.as(h.member)
	if got := h.nowPlaying(t); got != nil {
		t.Fatalf("before any report: %+v", got)
	}
	if code := h.putNowPlaying(t, `{"relPath":"/shared/mixed/1.flac","positionMs":2000,"paused":true}`); code != http.StatusOK {
		t.Fatalf("PUT = %d, want 200", code)
	}
	got := h.nowPlaying(t)
	want := music.NowPlaying{RelPath: "shared/mixed/1.flac", Title: "Alpha", Artist: "Ann", Album: "Mixed", PositionMs: 2000, DurationMs: 60_000, Paused: true}
	if got == nil || *got != want {
		t.Errorf("member sees %+v, want %+v", got, want)
	}

	h.as(h.admin)
	if got := h.nowPlaying(t); got != nil {
		t.Errorf("another account sees the member's track: %+v", got)
	}
	if code := h.putNowPlaying(t, `{"relPath":"loose/song.mp3","durationMs":1000,"paused":true}`); code != http.StatusOK {
		t.Fatalf("PUT a file the library lacks = %d, want 200", code)
	}
	if got := h.nowPlaying(t); got == nil || got.Title != "song" || got.Artist != "" {
		t.Errorf("file the library lacks: got %+v, want it titled by its name", got)
	}

	h.as(h.member)
	for body, code := range map[string]int{
		`{"relPath":"private/secret/1.flac"}`:               http.StatusNotFound,
		`{"relPath":""}`:                                    http.StatusBadRequest,
		`{"relPath":"shared/mixed/1.flac","positionMs":-1}`: http.StatusBadRequest,
		`not json`: http.StatusBadRequest,
	} {
		if got := h.putNowPlaying(t, body); got != code {
			t.Errorf("PUT %s = %d, want %d", body, got, code)
		}
	}
	if got := h.nowPlaying(t); got == nil || got.Title != "Alpha" {
		t.Errorf("a refused report replaced the track: %+v", got)
	}

	if code := h.send(t, http.MethodDelete, "/api/v0/music/now-playing", nil); code != http.StatusNoContent {
		t.Fatalf("DELETE = %d, want 204", code)
	}
	if got := h.nowPlaying(t); got != nil {
		t.Errorf("after a stop: %+v", got)
	}
}
