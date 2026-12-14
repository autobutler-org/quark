package music_test

import (
	"net/http"
	"reflect"
	"testing"

	"github.com/autobutler-org/quark/internal/music"
)

func TestLyricsRoute(t *testing.T) {
	h := newMusicHarness(t)
	// The tracks are not real audio, so their tags are unreadable and the
	// sidecars are all there is.
	write(t, h.files, "shared/song.mp3", []byte("not audio"))
	write(t, h.files, "shared/song.lrc", []byte("[ti:Song]\n[00:01.50]Hello\n[00:03.00]World"))
	write(t, h.files, "shared/quiet.mp3", []byte("not audio"))
	write(t, h.files, "private/song.mp3", []byte("not audio"))
	write(t, h.files, "private/song.lrc", []byte("[00:01.00]Secret"))
	h.as(h.member)

	var got music.LyricsResponse
	if code := h.get(t, "/api/v0/music/lyrics?relPath=shared/song.mp3", &got); code != http.StatusOK {
		t.Fatalf("status = %d, want 200", code)
	}
	want := &music.Lyrics{Source: music.LyricsSourceLRC, Synced: true, Lines: []music.LyricLine{
		{TimeMs: 1500, Text: "Hello"}, {TimeMs: 3000, Text: "World"},
	}}
	if !reflect.DeepEqual(got.Lyrics, want) {
		t.Errorf("lyrics = %#v, want %#v", got.Lyrics, want)
	}

	got = music.LyricsResponse{Lyrics: &music.Lyrics{}}
	if code := h.get(t, "/api/v0/music/lyrics?relPath=shared/quiet.mp3", &got); code != http.StatusOK || got.Lyrics != nil {
		t.Errorf("no lyrics: status %d, lyrics %#v; want 200 and null", code, got.Lyrics)
	}

	for query, want := range map[string]int{
		"relPath=private/song.mp3": http.StatusNotFound,
		"relPath=shared/gone.mp3":  http.StatusNotFound,
		"relPath=shared/song.lrc":  http.StatusBadRequest,
		"":                         http.StatusBadRequest,
	} {
		if code := h.get(t, "/api/v0/music/lyrics?"+query, nil); code != want {
			t.Errorf("%q: status = %d, want %d", query, code, want)
		}
	}
}
