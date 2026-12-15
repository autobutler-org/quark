package music_test

// cspell:ignore REPLAYGAIN

import (
	"net/http"
	"testing"

	"github.com/autobutler-org/quark/internal/music"
)

func TestGainRoute(t *testing.T) {
	h := newMusicHarness(t)
	write(t, h.files, "shared/song.flac", flacFile(10, nil, "TITLE=Song",
		"REPLAYGAIN_TRACK_GAIN=-6.5 dB", "REPLAYGAIN_ALBUM_GAIN=-8 dB", "REPLAYGAIN_ALBUM_PEAK=0.9"))
	write(t, h.files, "shared/plain.flac", flacFile(10, nil, "TITLE=Plain"))
	write(t, h.files, "private/song.flac", flacFile(10, nil, "REPLAYGAIN_TRACK_GAIN=-1 dB"))
	h.as(h.member)

	var got music.GainResponse
	if code := h.get(t, "/api/v0/music/gain?relPath=shared/song.flac", &got); code != http.StatusOK {
		t.Fatalf("status = %d, want 200", code)
	}
	g := got.Gain
	if g == nil || g.TrackGainDB == nil || *g.TrackGainDB != -6.5 || g.TrackPeak != nil ||
		g.AlbumGainDB == nil || *g.AlbumGainDB != -8 || g.AlbumPeak == nil || *g.AlbumPeak != 0.9 {
		t.Errorf("gain = %+v, want track -6.5 dB, no track peak, album -8 dB peak 0.9", g)
	}

	got = music.GainResponse{Gain: &music.Gain{}}
	if code := h.get(t, "/api/v0/music/gain?relPath=shared/plain.flac", &got); code != http.StatusOK || got.Gain != nil {
		t.Errorf("untagged: status %d, gain %+v; want 200 and null", code, got.Gain)
	}

	for query, want := range map[string]int{
		"relPath=private/song.flac": http.StatusNotFound,
		"relPath=shared/gone.flac":  http.StatusNotFound,
		"relPath=shared/notes.txt":  http.StatusBadRequest,
		"":                          http.StatusBadRequest,
	} {
		if code := h.get(t, "/api/v0/music/gain?"+query, nil); code != want {
			t.Errorf("%q: status = %d, want %d", query, code, want)
		}
	}
}
