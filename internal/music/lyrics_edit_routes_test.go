package music_test

import (
	"context"
	"errors"
	"io"
	"net/http"
	"reflect"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
)

func readFile(t *testing.T, fsys vfs.VFS, p string) string {
	t.Helper()
	f, err := fsys.Open(context.Background(), p)
	if err != nil {
		t.Fatalf("open %s: %v", p, err)
	}
	defer func() { _ = f.Close() }()
	b, err := io.ReadAll(f)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func TestParseLyricsText(t *testing.T) {
	lines, synced, err := music.ParseLyricsText("[ar:Someone]\n[00:03.00]World\n[00:01.50]Hello\n")
	want := []music.LyricLine{{TimeMs: 1500, Text: "Hello"}, {TimeMs: 3000, Text: "World"}}
	if err != nil || !synced || !reflect.DeepEqual(lines, want) {
		t.Errorf("timed text = %v, synced %v, err %v; want %v synced", lines, synced, err, want)
	}
	lines, synced, err = music.ParseLyricsText("\nHello\n\nWorld\n\n")
	want = []music.LyricLine{{Text: "Hello"}, {Text: ""}, {Text: "World"}}
	if err != nil || synced || !reflect.DeepEqual(lines, want) {
		t.Errorf("plain text = %v, synced %v, err %v; want %v plain", lines, synced, err, want)
	}
	for name, tc := range map[string]struct {
		text string
		want error
	}{
		"empty":          {"", music.ErrLyricsEmpty},
		"blank lines":    {" \n\n\t\n", music.ErrLyricsEmpty},
		"only times":     {"[00:01.00]\n[00:02.00]\n", music.ErrLyricsEmpty},
		"too many bytes": {strings.Repeat("a", music.MaxLyricsBytes+1), music.ErrLyricsTooLong},
		"too many lines": {strings.Repeat("la\n", 2000), music.ErrLyricsTooLong},
		"not UTF-8":      {"caf\xe9", music.ErrLyricsInvalid},
		"NUL byte":       {"la\x00la", music.ErrLyricsInvalid},
	} {
		if _, _, err := music.ParseLyricsText(tc.text); !errors.Is(err, tc.want) {
			t.Errorf("%s: err = %v, want %v", name, err, tc.want)
		}
	}
}

func TestSaveLyricsRoute(t *testing.T) {
	h := newMusicHarness(t)
	audio := []byte("not audio")
	write(t, h.files, "shared/song.mp3", audio)
	write(t, h.files, "shared/song.txt", []byte("Old words"))
	events, cancel := h.bus.Subscribe("test")
	defer cancel()

	body := map[string]any{"relPath": "shared/song.mp3", "text": "Hello\nWorld"}
	var got music.LyricsResponse
	if code := h.sendJSON(t, http.MethodPut, "/api/v0/music/lyrics", body, &got); code != http.StatusOK {
		t.Fatalf("PUT = %d, want 200", code)
	}
	want := &music.Lyrics{Source: music.LyricsSourceLRC, Lines: []music.LyricLine{{Text: "Hello"}, {Text: "World"}}}
	if !reflect.DeepEqual(got.Lyrics, want) || !got.Editable || !got.CanEmbed {
		t.Errorf("PUT answered %#v editable=%v canEmbed=%v, want %#v true true", got.Lyrics, got.Editable, got.CanEmbed, want)
	}
	if text := readFile(t, h.files, "shared/song.lrc"); text != "Hello\nWorld\n" {
		t.Errorf("song.lrc = %q", text)
	}
	if evt := <-events; evt.Kind != eventbus.EventUpload || evt.Path != "shared/song.lrc" {
		t.Errorf("event = %+v, want an upload of shared/song.lrc", evt)
	}

	// Pasted .lrc text replaces the file and comes back synced, and is what
	// a read answers from then on, ahead of the .txt.
	body["text"] = "[00:03.00]World\r\n[00:01.50]Hello\r\n"
	if code := h.sendJSON(t, http.MethodPut, "/api/v0/music/lyrics", body, &got); code != http.StatusOK {
		t.Fatalf("second PUT = %d, want 200", code)
	}
	if text := readFile(t, h.files, "shared/song.lrc"); text != "[00:01.50]Hello\n[00:03.00]World\n" {
		t.Errorf("song.lrc after the second save = %q", text)
	}
	got = music.LyricsResponse{}
	if code := h.get(t, "/api/v0/music/lyrics?relPath=shared/song.mp3", &got); code != http.StatusOK {
		t.Fatalf("GET = %d, want 200", code)
	}
	want = &music.Lyrics{Source: music.LyricsSourceLRC, Synced: true, Lines: []music.LyricLine{
		{TimeMs: 1500, Text: "Hello"}, {TimeMs: 3000, Text: "World"},
	}}
	if !reflect.DeepEqual(got.Lyrics, want) {
		t.Errorf("GET after save = %#v, want %#v", got.Lyrics, want)
	}
	if text := readFile(t, h.files, "shared/song.mp3"); text != string(audio) {
		t.Errorf("the audio file changed: %q", text)
	}

	// An existing file with the extension in capitals is the one replaced.
	write(t, h.files, "shared/loud.mp3", audio)
	write(t, h.files, "shared/loud.LRC", []byte("Old"))
	body = map[string]any{"relPath": "shared/loud.mp3", "text": "New"}
	if code := h.sendJSON(t, http.MethodPut, "/api/v0/music/lyrics", body, nil); code != http.StatusOK {
		t.Fatalf("PUT over .LRC = %d, want 200", code)
	}
	if text := readFile(t, h.files, "shared/loud.LRC"); text != "New\n" {
		t.Errorf("loud.LRC = %q, want the new lyrics", text)
	}

	for name, tc := range map[string]struct {
		body any
		want int
	}{
		"no words":      {map[string]any{"relPath": "shared/song.mp3", "text": " \n"}, http.StatusBadRequest},
		"not audio":     {map[string]any{"relPath": "shared/song.txt", "text": "la"}, http.StatusBadRequest},
		"no path":       {map[string]any{"text": "la"}, http.StatusBadRequest},
		"not JSON":      {"la", http.StatusBadRequest},
		"missing track": {map[string]any{"relPath": "shared/gone.mp3", "text": "la"}, http.StatusNotFound},
		"too long": {
			map[string]any{"relPath": "shared/song.mp3", "text": strings.Repeat("a", music.MaxLyricsBytes+1)},
			http.StatusRequestEntityTooLarge,
		},
		"body past the cap": {
			map[string]any{"relPath": "shared/song.mp3", "text": strings.Repeat("a", 9*music.MaxLyricsBytes)},
			http.StatusRequestEntityTooLarge,
		},
	} {
		if code := h.sendJSON(t, http.MethodPut, "/api/v0/music/lyrics", tc.body, nil); code != tc.want {
			t.Errorf("%s: PUT = %d, want %d", name, code, tc.want)
		}
	}
}

func TestLyricsEditRoutes_NeedWriteAccess(t *testing.T) {
	h := newMusicHarness(t)
	write(t, h.files, "shared/song.mp3", []byte("not audio"))
	write(t, h.files, "shared/song.lrc", []byte("Kept"))
	write(t, h.files, "private/song.mp3", []byte("not audio"))
	write(t, h.files, "private/song.lrc", []byte("Secret"))
	h.as(h.member)

	for relPath, want := range map[string]int{
		"shared/song.mp3":  http.StatusForbidden,
		"private/song.mp3": http.StatusNotFound,
	} {
		body := map[string]any{"relPath": relPath, "text": "Mine"}
		if code := h.sendJSON(t, http.MethodPut, "/api/v0/music/lyrics", body, nil); code != want {
			t.Errorf("member PUT %s = %d, want %d", relPath, code, want)
		}
		if code := h.send(t, http.MethodDelete, "/api/v0/music/lyrics?relPath="+relPath, nil); code != want {
			t.Errorf("member DELETE %s = %d, want %d", relPath, code, want)
		}
	}
	if text := readFile(t, h.files, "shared/song.lrc"); text != "Kept" {
		t.Errorf("shared/song.lrc = %q, want it untouched", text)
	}

	// Write access on the folder is enough.
	testkit.GrantPathAccess(t, h.database, h.member.UserID, "shared", accessutil.Write)
	body := map[string]any{"relPath": "shared/song.mp3", "text": "Mine"}
	if code := h.sendJSON(t, http.MethodPut, "/api/v0/music/lyrics", body, nil); code != http.StatusOK {
		t.Errorf("member with write access PUT = %d, want 200", code)
	}
}

func TestDeleteLyricsRoute(t *testing.T) {
	h := newMusicHarness(t)
	write(t, h.files, "shared/song.mp3", []byte("not audio"))
	write(t, h.files, "shared/song.lrc", []byte("[00:01.00]Timed"))
	write(t, h.files, "shared/song.txt", []byte("Plain"))
	write(t, h.files, "shared/quiet.mp3", []byte("not audio"))
	events, cancel := h.bus.Subscribe("test")
	defer cancel()

	if code := h.send(t, http.MethodDelete, "/api/v0/music/lyrics?relPath=shared/song.mp3", nil); code != http.StatusNoContent {
		t.Fatalf("DELETE = %d, want 204", code)
	}
	ctx := context.Background()
	if _, err := h.files.Stat(ctx, "shared/song.lrc"); !errors.Is(err, vfs.ErrNotFound) {
		t.Errorf("song.lrc after DELETE: err = %v, want not found", err)
	}
	trashed, err := h.files.(vfs.Trasher).ListTrash(ctx)
	if err != nil || len(trashed) != 1 || trashed[0].OriginalPath != "shared/song.lrc" {
		t.Errorf("trash = %+v, err %v; want shared/song.lrc", trashed, err)
	}
	var kinds []eventbus.EventKind
	for range 2 {
		evt := <-events
		kinds = append(kinds, evt.Kind)
		if evt.Kind == eventbus.EventDelete && evt.Path != "shared/song.lrc" {
			t.Errorf("delete event path = %q, want shared/song.lrc", evt.Path)
		}
	}
	if want := []eventbus.EventKind{eventbus.EventTrashChanged, eventbus.EventDelete}; !reflect.DeepEqual(kinds, want) {
		t.Errorf("events = %v, want %v", kinds, want)
	}

	// The .txt beside the track stays, and is what a read answers with next.
	var got music.LyricsResponse
	if code := h.get(t, "/api/v0/music/lyrics?relPath=shared/song.mp3", &got); code != http.StatusOK {
		t.Fatalf("GET = %d, want 200", code)
	}
	if got.Lyrics == nil || got.Lyrics.Source != music.LyricsSourceText {
		t.Errorf("GET after DELETE = %#v, want the .txt lyrics", got.Lyrics)
	}

	for query, want := range map[string]int{
		"relPath=shared/song.mp3":  http.StatusNotFound, // already removed
		"relPath=shared/quiet.mp3": http.StatusNotFound,
		"relPath=shared/gone.mp3":  http.StatusNotFound,
		"relPath=shared/song.txt":  http.StatusBadRequest,
		"":                         http.StatusBadRequest,
	} {
		if code := h.send(t, http.MethodDelete, "/api/v0/music/lyrics?"+query, nil); code != want {
			t.Errorf("DELETE %q = %d, want %d", query, code, want)
		}
	}
}
