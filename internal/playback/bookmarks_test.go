package playback_test

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/playback"
)

const bookmarksShared = "/api/v1/playback/bookmarks?relPath=shared/clip.mp4"

// bookmarks lists the caller's bookmarks in shared/clip.mp4.
func (h playbackHarness) bookmarks(t *testing.T) []playback.Bookmark {
	t.Helper()
	w := h.do(http.MethodGet, bookmarksShared, "")
	var got []playback.Bookmark
	if err := json.Unmarshal(w.Body.Bytes(), &got); w.Code != http.StatusOK || err != nil {
		t.Fatalf("GET bookmarks = %d %s: %v", w.Code, w.Body.String(), err)
	}
	return got
}

// addBookmark marks positionMs in shared/clip.mp4 with note, and has to
// succeed.
func (h playbackHarness) addBookmark(t *testing.T, positionMs int64, note string) playback.Bookmark {
	t.Helper()
	body := fmt.Sprintf(`{"relPath":"shared/clip.mp4","positionMs":%d,"note":%q}`, positionMs, note)
	w := h.do(http.MethodPost, "/api/v1/playback/bookmarks", body)
	var got playback.Bookmark
	if err := json.Unmarshal(w.Body.Bytes(), &got); w.Code != http.StatusCreated || err != nil {
		t.Fatalf("POST bookmark = %d %s: %v", w.Code, w.Body.String(), err)
	}
	return got
}

func TestBookmarks_RoundTrip(t *testing.T) {
	h := newPlaybackHarness(t)
	w := h.do(http.MethodGet, bookmarksShared, "")
	if w.Code != http.StatusOK || strings.TrimSpace(w.Body.String()) != "[]" {
		t.Fatalf("GET with none = %d %s, want []", w.Code, w.Body.String())
	}

	later := h.addBookmark(t, 90_000, "  the twist  ")
	if later.Note != "the twist" || later.PositionMs != 90_000 || later.ID == 0 || later.CreatedAt == "" {
		t.Errorf("POST = %+v, want a trimmed note at 90000 with an id and createdAt", later)
	}
	earlier := h.addBookmark(t, 30_000, "")

	got := h.bookmarks(t)
	if len(got) != 2 || got[0] != earlier || got[1] != later {
		t.Fatalf("GET = %+v, want [%+v %+v] in file order", got, earlier, later)
	}

	if w := h.do(http.MethodDelete, fmt.Sprintf("/api/v1/playback/bookmarks/%d", earlier.ID), ""); w.Code != http.StatusNoContent {
		t.Fatalf("DELETE = %d %s, want 204", w.Code, w.Body.String())
	}
	if got := h.bookmarks(t); len(got) != 1 || got[0] != later {
		t.Errorf("GET after DELETE = %+v, want only %+v", got, later)
	}
	if w := h.do(http.MethodDelete, fmt.Sprintf("/api/v1/playback/bookmarks/%d", earlier.ID), ""); w.Code != http.StatusNotFound {
		t.Errorf("DELETE again = %d, want 404", w.Code)
	}
}

func TestBookmarks_ArePerUser(t *testing.T) {
	h := newPlaybackHarness(t)
	mine := h.addBookmark(t, 30_000, "mine")

	*h.principal = h.user
	if got := h.bookmarks(t); len(got) != 0 {
		t.Errorf("another user sees %+v, want none", got)
	}
	if w := h.do(http.MethodDelete, fmt.Sprintf("/api/v1/playback/bookmarks/%d", mine.ID), ""); w.Code != http.StatusNotFound {
		t.Errorf("another user's DELETE = %d, want 404", w.Code)
	}

	*h.principal = h.founder
	if got := h.bookmarks(t); len(got) != 1 || got[0] != mine {
		t.Errorf("after another user's DELETE = %+v, want [%+v]", got, mine)
	}
}

func TestBookmarks_Refusals(t *testing.T) {
	h := newPlaybackHarness(t)
	long := strings.Repeat("é", playback.MaxBookmarkNoteRunes+1)
	for name, tc := range map[string]struct {
		method, path, body string
		want               int
	}{
		"list without relPath":     {http.MethodGet, "/api/v1/playback/bookmarks", "", http.StatusBadRequest},
		"add without relPath":      {http.MethodPost, "/api/v1/playback/bookmarks", `{"positionMs":1}`, http.StatusBadRequest},
		"negative position":        {http.MethodPost, "/api/v1/playback/bookmarks", `{"relPath":"shared/clip.mp4","positionMs":-1}`, http.StatusBadRequest},
		"note too long":            {http.MethodPost, "/api/v1/playback/bookmarks", `{"relPath":"shared/clip.mp4","positionMs":1,"note":"` + long + `"}`, http.StatusBadRequest},
		"bad id":                   {http.MethodDelete, "/api/v1/playback/bookmarks/nope", "", http.StatusBadRequest},
		"missing file":             {http.MethodGet, "/api/v1/playback/bookmarks?relPath=shared/gone.mp3", "", http.StatusNotFound},
		"unreadable file for list": {http.MethodGet, "/api/v1/playback/bookmarks?relPath=private/clip.mp4", "", http.StatusNotFound},
		"unreadable file for add":  {http.MethodPost, "/api/v1/playback/bookmarks", `{"relPath":"private/clip.mp4","positionMs":1}`, http.StatusNotFound},
	} {
		t.Run(name, func(t *testing.T) {
			*h.principal = h.user
			if w := h.do(tc.method, tc.path, tc.body); w.Code != tc.want {
				t.Errorf("%s %s = %d %s, want %d", tc.method, tc.path, w.Code, w.Body.String(), tc.want)
			}
		})
	}
}

func TestAddBookmark_CapsAFile(t *testing.T) {
	h := newPlaybackHarness(t)
	ctx := context.Background()
	params := playback.AddBookmarkParams{Queries: h.queries, UserID: h.founder.UserID, RelPath: "shared/clip.mp4"}
	for i := range playback.MaxBookmarks {
		params.PositionMs = int64(i)
		if _, err := playback.AddBookmark(ctx, params); err != nil {
			t.Fatalf("bookmark %d: %v", i, err)
		}
	}
	if _, err := playback.AddBookmark(ctx, params); !errors.Is(err, playback.ErrInvalid) {
		t.Errorf("bookmark past the cap: err = %v, want ErrInvalid", err)
	}
	// Another file has room of its own.
	params.RelPath = "shared/other.mp4"
	if _, err := playback.AddBookmark(ctx, params); err != nil {
		t.Errorf("bookmark in another file: %v", err)
	}
}
