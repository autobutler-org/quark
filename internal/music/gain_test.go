package music

// cspell:ignore REPLAYGAIN TXXX LUFS

import (
	"context"
	"errors"
	"fmt"
	"reflect"
	"testing"
)

func ptr(v float64) *float64 { return &v }

// txxx is an ID3v2.3 user text frame named desc.
func txxx(desc, value string) id3Frame {
	return id3Frame{"TXXX", cat([]byte{0}, []byte(desc), []byte{0}, []byte(value))}
}

// freeform is an MP4 iTunes freeform atom named name.
func freeform(name, value string) []byte {
	return atom("----",
		atom("mean", be32(0), []byte("com.apple.iTunes")),
		atom("name", be32(0), []byte(name)),
		dataAtom(1, []byte(value)))
}

// flacWith is a FLAC file carrying the given Vorbis comments.
func flacWith(comments ...string) []byte {
	return flacFile(44100, 44100, flacBlock(4, false, vorbisComment(comments...)))
}

func findGain(t *testing.T, file []byte) *Gain {
	t.Helper()
	got, err := FindGain(FindGainParams{
		Ctx:     context.Background(),
		FS:      lyricsFS(t, map[string][]byte{"song.mp3": file}),
		RelPath: "song.mp3",
	})
	if err != nil {
		t.Fatalf("FindGain: %v", err)
	}
	return got
}

func TestFindGain(t *testing.T) {
	full := &Gain{TrackGainDB: ptr(-6.48), TrackPeak: ptr(0.988831), AlbumGainDB: ptr(-7.5), AlbumPeak: ptr(1.02)}
	cases := map[string]struct {
		file []byte
		want *Gain
	}{
		"FLAC Vorbis comments": {
			file: flacWith("REPLAYGAIN_TRACK_GAIN=-6.48 dB", "REPLAYGAIN_TRACK_PEAK=0.988831",
				"REPLAYGAIN_ALBUM_GAIN=-7.50 dB", "REPLAYGAIN_ALBUM_PEAK=1.020000"),
			want: full,
		},
		"Vorbis names in lower case": {
			file: oggVorbisFile(44100, 44100, "replaygain_track_gain=+2.5 dB"),
			want: &Gain{TrackGainDB: ptr(2.5)},
		},
		"ID3 TXXX frames": {
			file: mp3With(txxx("REPLAYGAIN_TRACK_GAIN", "-6.48 dB"), txxx("REPLAYGAIN_TRACK_PEAK", "0.988831"),
				txxx("replaygain_album_gain", "-7.50 dB"), txxx("replaygain_album_peak", "1.02")),
			want: full,
		},
		"MP4 freeform atoms": {
			file: m4aFile(1000, 10000, textItem("\xa9nam", "Song"),
				freeform("replaygain_track_gain", "-6.48 dB"), freeform("replaygain_track_peak", "0.988831"),
				freeform("REPLAYGAIN_ALBUM_GAIN", "-7.50 dB"), freeform("REPLAYGAIN_ALBUM_PEAK", "1.02")),
			want: full,
		},
		"Opus R128 gains at the ReplayGain reference": {
			// -2560/256 = -10 dB against -23 LUFS is -5 dB against -18 LUFS.
			file: opusFile(312, 48000, "R128_TRACK_GAIN=-2560", "R128_ALBUM_GAIN=256"),
			want: &Gain{TrackGainDB: ptr(-5), AlbumGainDB: ptr(6)},
		},
		"ReplayGain beats R128": {
			file: opusFile(312, 48000, "R128_TRACK_GAIN=-2560", "REPLAYGAIN_TRACK_GAIN=-1 dB"),
			want: &Gain{TrackGainDB: ptr(-1)},
		},
		"implausible values are dropped": {
			file: flacWith("REPLAYGAIN_TRACK_GAIN=-600 dB", "REPLAYGAIN_TRACK_PEAK=-1",
				"REPLAYGAIN_ALBUM_GAIN=loud", "REPLAYGAIN_ALBUM_PEAK=0.5"),
			want: &Gain{AlbumPeak: ptr(0.5)},
		},
		"no gain tags": {
			file: flacWith("TITLE=Song", "ARTIST=Artist"),
			want: nil,
		},
		"unreadable tags": {
			file: []byte("not audio at all"),
			want: nil,
		},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			if got := findGain(t, tc.file); !reflect.DeepEqual(got, tc.want) {
				t.Errorf("gain = %s, want %s", show(got), show(tc.want))
			}
		})
	}
}

func TestFindGainRefusals(t *testing.T) {
	fsys := lyricsFS(t, map[string][]byte{"dir/song.flac": flacWith("TITLE=Song"), "notes.txt": []byte("x")})
	for relPath, want := range map[string]error{"notes.txt": ErrNotAudio, "dir": ErrNotAudio, "gone.flac": nil} {
		_, err := FindGain(FindGainParams{Ctx: context.Background(), FS: fsys, RelPath: relPath})
		if want != nil && !errors.Is(err, want) || want == nil && err == nil {
			t.Errorf("%s: err = %v, want %v", relPath, err, want)
		}
	}
}

// show prints a Gain's values rather than its pointers.
func show(g *Gain) string {
	if g == nil {
		return "nil"
	}
	f := func(p *float64) any {
		if p == nil {
			return nil
		}
		return *p
	}
	return fmt.Sprintf("{track %v peak %v, album %v peak %v}", f(g.TrackGainDB), f(g.TrackPeak), f(g.AlbumGainDB), f(g.AlbumPeak))
}
