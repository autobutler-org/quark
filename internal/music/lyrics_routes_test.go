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
	write(t, h.files, "shared/quiet.wav", []byte("not audio"))
	write(t, h.files, "private/song.mp3", []byte("not audio"))
	write(t, h.files, "private/song.lrc", []byte("[00:01.00]Secret"))
	h.as(h.member)

	var got music.LyricsResponse
	if code := h.get(t, "/api/v1/music/lyrics?relPath=shared/song.mp3", &got); code != http.StatusOK {
		t.Fatalf("status = %d, want 200", code)
	}
	want := &music.Lyrics{Source: music.LyricsSourceLRC, Synced: true, Lines: []music.LyricLine{
		{TimeMs: 1500, Text: "Hello"}, {TimeMs: 3000, Text: "World"},
	}}
	if !reflect.DeepEqual(got.Lyrics, want) {
		t.Errorf("lyrics = %#v, want %#v", got.Lyrics, want)
	}
	if got.Editable || got.CanEmbed {
		t.Errorf("read-only member got editable=%v canEmbed=%v, want false/false", got.Editable, got.CanEmbed)
	}

	got = music.LyricsResponse{Lyrics: &music.Lyrics{}}
	if code := h.get(t, "/api/v1/music/lyrics?relPath=shared/quiet.mp3", &got); code != http.StatusOK || got.Lyrics != nil {
		t.Errorf("no lyrics: status %d, lyrics %#v; want 200 and null", code, got.Lyrics)
	}
	if got.Editable || got.CanEmbed {
		t.Errorf("read-only member on quiet.mp3 got editable=%v canEmbed=%v, want false/false", got.Editable, got.CanEmbed)
	}

	// Admin has write access: MP3 supports embedding tags while WAV does not.
	h.as(h.admin)
	got = music.LyricsResponse{}
	if code := h.get(t, "/api/v1/music/lyrics?relPath=shared/quiet.mp3", &got); code != http.StatusOK {
		t.Fatalf("admin mp3 status = %d, want 200", code)
	}
	if !got.Editable || !got.CanEmbed {
		t.Errorf("admin mp3 got editable=%v canEmbed=%v, want true/true", got.Editable, got.CanEmbed)
	}

	got = music.LyricsResponse{}
	if code := h.get(t, "/api/v1/music/lyrics?relPath=shared/quiet.wav", &got); code != http.StatusOK {
		t.Fatalf("admin wav status = %d, want 200", code)
	}
	if !got.Editable || got.CanEmbed {
		t.Errorf("admin wav got editable=%v canEmbed=%v, want true/false", got.Editable, got.CanEmbed)
	}

	h.as(h.member)
	for query, want := range map[string]int{
		"relPath=private/song.mp3": http.StatusNotFound,
		"relPath=shared/gone.mp3":  http.StatusNotFound,
		"relPath=shared/song.lrc":  http.StatusBadRequest,
		"":                         http.StatusBadRequest,
	} {
		if code := h.get(t, "/api/v1/music/lyrics?"+query, nil); code != want {
			t.Errorf("%q: status = %d, want %d", query, code, want)
		}
	}
}
