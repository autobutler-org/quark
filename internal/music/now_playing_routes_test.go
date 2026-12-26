package music_test

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

// putNowPlaying reports body as the current caller's track and returns the
// status.
func (h musicHarness) putNowPlaying(t *testing.T, body string) int {
	t.Helper()
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPut, "/api/v1/music/now-playing", strings.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	h.engine.ServeHTTP(w, req)
	return w.Code
}

// nowPlaying is what the current caller is playing, nil when nothing.
func (h musicHarness) nowPlaying(t *testing.T) *music.NowPlaying {
	t.Helper()
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/api/v1/music/now-playing", nil))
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

	if code := h.send(t, http.MethodDelete, "/api/v1/music/now-playing", nil); code != http.StatusNoContent {
		t.Fatalf("DELETE = %d, want 204", code)
	}
	if got := h.nowPlaying(t); got != nil {
		t.Errorf("after a stop: %+v", got)
	}
}

// command posts a now-playing command as the current caller and returns the
// status.
func (h musicHarness) command(t *testing.T, body string) int {
	t.Helper()
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/api/v1/music/now-playing/command", strings.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	h.engine.ServeHTTP(w, req)
	return w.Code
}

// TestNowPlayingCommand: a command for the track the caller is playing goes
// out on the bus for the caller's own player; one for another track, for
// nothing playing, or of an unknown kind goes nowhere (#4730).
func TestNowPlayingCommand(t *testing.T) {
	h := newMusicHarness(t)
	events, unsubscribe := h.bus.Subscribe("test")
	defer unsubscribe()
	published := func() []eventbus.Event {
		var got []eventbus.Event
		for {
			select {
			case e := <-events:
				got = append(got, e)
			default:
				return got
			}
		}
	}

	h.as(h.member)
	const alpha = `"relPath":"shared/mixed/1.flac"`
	if code := h.command(t, `{"action":"toggle",`+alpha+`}`); code != http.StatusConflict {
		t.Errorf("command with nothing playing = %d, want 409", code)
	}
	if code := h.putNowPlaying(t, `{`+alpha+`,"positionMs":2000}`); code != http.StatusOK {
		t.Fatalf("PUT = %d, want 200", code)
	}
	for body, code := range map[string]int{
		`{"action":"toggle",` + alpha + `}`:                  http.StatusAccepted,
		`{"action":"next","relPath":"/shared/mixed/1.flac"}`: http.StatusAccepted,
		`{"action":"next","relPath":"shared/mixed/2.flac"}`:  http.StatusConflict,
		`{"action":"next","serial":"usb1",` + alpha + `}`:    http.StatusConflict,
		`{"action":"stop",` + alpha + `}`:                    http.StatusBadRequest,
		`not json`:                                           http.StatusBadRequest,
	} {
		if got := h.command(t, body); got != code {
			t.Errorf("POST %s = %d, want %d", body, got, code)
		}
	}
	got := published()
	if len(got) != 2 {
		t.Fatalf("published %d events, want 2: %+v", len(got), got)
	}
	actions := map[string]bool{}
	for _, e := range got {
		command, ok := e.Data.(eventbus.MusicCommand)
		if e.Kind != eventbus.EventMusicCommand || !ok || command.UserID != h.member.UserID || command.RelPath != "shared/mixed/1.flac" {
			t.Errorf("published %+v, want a music_command for the member's track", e)
		}
		actions[command.Action] = true
	}
	if !actions["toggle"] || !actions["next"] {
		t.Errorf("actions = %v, want toggle and next", actions)
	}

	// Another account sees nothing playing, so it can control nothing, an
	// admin included.
	h.as(h.admin)
	if code := h.command(t, `{"action":"toggle",`+alpha+`}`); code != http.StatusConflict {
		t.Errorf("another account's command = %d, want 409", code)
	}
	if got := published(); len(got) != 0 {
		t.Errorf("another account's command published %+v", got)
	}
}
