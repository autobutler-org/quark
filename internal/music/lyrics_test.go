package music

// cspell:ignore SYLT USLT FEFF héllo UNSYNCEDLYRICS LRCID Synchronised

import (
	"bytes"
	"context"
	"errors"
	"path"
	"reflect"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// lyricsFS is an in-memory files namespace holding files.
func lyricsFS(t *testing.T, files map[string][]byte) vfs.VFS {
	t.Helper()
	ctx := context.Background()
	fsys := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	for p, data := range files {
		if dir := path.Dir(p); dir != "." {
			if err := fsys.MkdirAll(ctx, dir); err != nil {
				t.Fatal(err)
			}
		}
		if err := fsys.Write(ctx, p, bytes.NewReader(data), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	return fsys
}

func findLyrics(t *testing.T, fsys vfs.VFS, relPath string, readable func(string) bool) *Lyrics {
	t.Helper()
	found, err := FindLyrics(FindLyricsParams{Ctx: context.Background(), FS: fsys, RelPath: relPath, Readable: readable})
	if err != nil {
		t.Fatalf("FindLyrics: %v", err)
	}
	return found
}

func line(ms int64, text string) LyricLine { return LyricLine{TimeMs: ms, Text: text} }

func TestParseLyricsLRC(t *testing.T) {
	lrc := "\uFEFF[ar:Someone]\r\n[ti:Song]\r\n[offset:+500]\r\n" +
		"[00:12.00]First line\r\n" +
		"[00:05.5][01:02.345]Chorus\r\n" +
		"[00:20]<00:20.10>Word <00:20.50>by word\r\n" +
		"[00:25.00]\r\n" +
		"not timed, dropped\r\n"
	lines, synced := parseLyrics(lrc)
	if !synced {
		t.Fatal("synced = false, want true")
	}
	want := []LyricLine{
		line(5000, "Chorus"),
		line(11500, "First line"),
		line(19500, "Word by word"),
		line(24500, ""),
		line(61845, "Chorus"),
	}
	if !reflect.DeepEqual(lines, want) {
		t.Errorf("lines = %#v\nwant %#v", lines, want)
	}
}

func TestParseLyricsPlain(t *testing.T) {
	lines, synced := parseLyrics("\n\n[Verse 1]\nHello there\n\nSecond verse\n\n")
	if synced {
		t.Fatal("synced = true, want false")
	}
	want := []LyricLine{line(0, "[Verse 1]"), line(0, "Hello there"), line(0, ""), line(0, "Second verse")}
	if !reflect.DeepEqual(lines, want) {
		t.Errorf("lines = %#v\nwant %#v", lines, want)
	}
}

func TestParseLyricsCapsLines(t *testing.T) {
	lines, _ := parseLyrics(strings.Repeat("[00:01.00]la\n", 3*maxLyricLines))
	if len(lines) != maxLyricLines {
		t.Errorf("len = %d, want %d", len(lines), maxLyricLines)
	}
}

func TestParseLRCTime(t *testing.T) {
	for in, want := range map[string]int64{
		"00:00": 0, "01:02": 62000, "1:02.5": 62500, "01:02.34": 62340, "01:02.345": 62345, "01:02:34": 62340, "100:00": 6000000,
	} {
		if got, ok := parseLRCTime(in); !ok || got != want {
			t.Errorf("parseLRCTime(%q) = %d, %v; want %d", in, got, ok, want)
		}
	}
	for _, in := range []string{"", "ar:x", "00:60", "0a:00", "00:00.1234", "00:00x", "1234:00"} {
		if _, ok := parseLRCTime(in); ok {
			t.Errorf("parseLRCTime(%q) ok, want refused", in)
		}
	}
}

// syltFrameWithFormat is an ID3 SYLT frame in Latin-1 using the given
// timestamp format (1 = MPEG frames, 2 = milliseconds).
func syltFrameWithFormat(format byte, entries ...any) id3Frame {
	body := cat([]byte{0}, []byte("eng"), []byte{format, 1}, []byte("desc\x00"))
	for i := 0; i < len(entries); i += 2 {
		body = cat(body, []byte(entries[i].(string)), []byte{0}, be32(uint32(entries[i+1].(int))))
	}
	return id3Frame{"SYLT", body}
}

// syltFrame is an ID3 SYLT frame in Latin-1 timed in milliseconds.
func syltFrame(entries ...any) id3Frame {
	return syltFrameWithFormat(2, entries...)
}

// usltFrame is an ID3 USLT frame in Latin-1.
func usltFrame(text string) id3Frame {
	return id3Frame{"USLT", cat([]byte{0}, []byte("eng"), []byte{0}, []byte(text))}
}

// id3v22 builds an ID3v2.2 tag with 3-byte frame IDs and 3-byte big-endian sizes.
func id3v22(frames ...id3Frame) []byte {
	var body []byte
	for _, f := range frames {
		n := len(f.data)
		body = cat(body, []byte(f.id), []byte{byte(n >> 16), byte(n >> 8), byte(n)}, f.data)
	}
	return cat([]byte("ID3\x02\x00\x00"), syncsafe(len(body)), body)
}

// asfSyncedLyricsValue builds a WM/Lyrics_Synchronised binary value.
func asfSyncedLyricsValue(format byte, desc string, entries ...any) []byte {
	var payload []byte
	for i := 0; i < len(entries); i += 2 {
		payload = cat(payload, utf16z(entries[i].(string)), le32(uint32(entries[i+1].(int))))
	}
	return cat([]byte{format, 1}, le32(uint32(len(payload))), utf16z(desc), payload)
}

func mp3With(frames ...id3Frame) []byte { return cat(id3v23(frames...), mp3Frames(4, 0)) }

func TestFindLyricsEmbedded(t *testing.T) {
	cases := map[string]struct {
		file []byte
		want *Lyrics
	}{
		"ID3 USLT plain": {
			file: mp3With(id3Text("TIT2", "Song"), usltFrame("One\nTwo")),
			want: &Lyrics{Source: LyricsSourceEmbedded, Lines: []LyricLine{line(0, "One"), line(0, "Two")}},
		},
		"ID3 USLT holding LRC": {
			file: mp3With(usltFrame("[00:01.00]One\n[00:02.00]Two")),
			want: &Lyrics{Source: LyricsSourceEmbedded, Synced: true, Lines: []LyricLine{line(1000, "One"), line(2000, "Two")}},
		},
		"ID3 SYLT lines beat USLT": {
			file: mp3With(usltFrame("plain"), syltFrame("One", 1000, "Two", 2500)),
			want: &Lyrics{Source: LyricsSourceEmbedded, Synced: true, Lines: []LyricLine{line(1000, "One"), line(2500, "Two")}},
		},
		"ID3 SYLT syllables joined at newlines": {
			file: mp3With(syltFrame("Hel", 1000, "lo", 1200, "\nWor", 3000, "ld", 3300)),
			want: &Lyrics{Source: LyricsSourceEmbedded, Synced: true, Lines: []LyricLine{line(1000, "Hello"), line(3000, "World")}},
		},
		"ID3 second SYLT wins when first uses MPEG frames": {
			file: mp3With(
				syltFrameWithFormat(1, "FrameBased", 50),
				syltFrame("Valid", 1500, "Second", 3500),
			),
			want: &Lyrics{Source: LyricsSourceEmbedded, Synced: true, Lines: []LyricLine{line(1500, "Valid"), line(3500, "Second")}},
		},
		"ID3 third SYLT wins after frame-based and empty frames": {
			file: mp3With(
				syltFrameWithFormat(1, "FrameBased", 50),
				id3Frame{"SYLT", []byte{0, 'e', 'n', 'g', 2, 1, 0}},
				syltFrame("Third", 4000),
			),
			want: &Lyrics{Source: LyricsSourceEmbedded, Synced: true, Lines: []LyricLine{line(4000, "Third")}},
		},
		"ID3 second USLT wins when first is blank": {
			file: mp3With(usltFrame("   \n  "), usltFrame("Found in second")),
			want: &Lyrics{Source: LyricsSourceEmbedded, Lines: []LyricLine{line(0, "Found in second")}},
		},
		"ID3v2.2 ULT frame": {
			file: cat(id3v22(id3Frame{"ULT", cat([]byte{0}, []byte("eng"), []byte{0}, []byte("Old tag"))}), mp3Frames(4, 0)),
			want: &Lyrics{Source: LyricsSourceEmbedded, Lines: []LyricLine{line(0, "Old tag")}},
		},
		"ID3v2.2 SLT frame": {
			file: cat(id3v22(id3Frame{"SLT", cat([]byte{0}, []byte("eng"), []byte{2, 1}, []byte{0}, []byte("Timed"), []byte{0}, be32(2000))}), mp3Frames(4, 0)),
			want: &Lyrics{Source: LyricsSourceEmbedded, Synced: true, Lines: []LyricLine{line(2000, "Timed")}},
		},
		"Vorbis LYRICS": {
			file: flacFile(44100, 44100, flacBlock(4, true, vorbisComment("TITLE=x", "LYRICS=[00:03.00]Hi"))),
			want: &Lyrics{Source: LyricsSourceEmbedded, Synced: true, Lines: []LyricLine{line(3000, "Hi")}},
		},
		"Vorbis UNSYNCEDLYRICS": {
			file: flacFile(44100, 44100, flacBlock(4, true, vorbisComment("UNSYNCEDLYRICS=Hey"))),
			want: &Lyrics{Source: LyricsSourceEmbedded, Lines: []LyricLine{line(0, "Hey")}},
		},
		"Vorbis blank LYRICS falls back to UNSYNCEDLYRICS": {
			file: flacFile(44100, 44100, flacBlock(4, true, vorbisComment("LYRICS=   ", "UNSYNCEDLYRICS=Fallback"))),
			want: &Lyrics{Source: LyricsSourceEmbedded, Lines: []LyricLine{line(0, "Fallback")}},
		},
		"MP4 lyrics atom": {
			file: m4aFile(1000, 1000, textItem("\xa9lyr", "Line")),
			want: &Lyrics{Source: LyricsSourceEmbedded, Lines: []LyricLine{line(0, "Line")}},
		},
		"WAV embedded ID3 multi-frame SYLT": {
			file: wavFile(wavFmt(1000), riffChunk("id3 ", id3v23(
				syltFrameWithFormat(1, "Skip", 10),
				syltFrame("Wave line", 2200),
			))),
			want: &Lyrics{Source: LyricsSourceEmbedded, Synced: true, Lines: []LyricLine{line(2200, "Wave line")}},
		},
		"WMA WM/Lyrics plain": {
			file: asfFile(asfExtended(asfDescriptor{"WM/Lyrics", asfString, utf16z("Verse one\r\nVerse two")})),
			want: &Lyrics{Source: LyricsSourceEmbedded, Lines: []LyricLine{line(0, "Verse one"), line(0, "Verse two")}},
		},
		"WMA WM/Lyrics holding LRC": {
			file: asfFile(asfExtended(asfDescriptor{"WM/Lyrics", asfString, utf16z("[00:01.25]First\n[00:02.50]Second")})),
			want: &Lyrics{Source: LyricsSourceEmbedded, Synced: true, Lines: []LyricLine{line(1250, "First"), line(2500, "Second")}},
		},
		"WMA WM/Lyrics_Synchronised beats WM/Lyrics": {
			file: asfFile(asfExtended(
				asfDescriptor{"WM/Lyrics", asfString, utf16z("Plain fallback")},
				asfDescriptor{"WM/Lyrics_Synchronised", asfBytes, asfSyncedLyricsValue(2, "desc", "Line A", 1000, "Line B", 3200)},
			)),
			want: &Lyrics{Source: LyricsSourceEmbedded, Synced: true, Lines: []LyricLine{line(1000, "Line A"), line(3200, "Line B")}},
		},
		"WMA WM/Lyrics_Synchronised syllables joined and frame-based skipped": {
			file: asfFile(asfExtended(
				asfDescriptor{"WM/Lyrics_Synchronised", asfBytes, asfSyncedLyricsValue(1, "", "MPEG", 12)},
				asfDescriptor{"WM/Lyrics_Synchronised", asfBytes, asfSyncedLyricsValue(2, "", "Hel", 500, "lo", 700, "\nWorld", 2000)},
			)),
			want: &Lyrics{Source: LyricsSourceEmbedded, Synced: true, Lines: []LyricLine{line(500, "Hello"), line(2000, "World")}},
		},
		"WMA hostile WM/Lyrics_Synchronised falls back to WM/Lyrics": {
			file: asfFile(asfExtended(
				asfDescriptor{"WM/Lyrics_Synchronised", asfBytes, cat([]byte{2, 1}, le32(1<<30), utf16z("desc"))},
				asfDescriptor{"WM/Lyrics", asfString, utf16z("Safe fallback")},
			)),
			want: &Lyrics{Source: LyricsSourceEmbedded, Lines: []LyricLine{line(0, "Safe fallback")}},
		},
		"no lyrics": {
			file: mp3With(id3Text("TIT2", "Song")),
		},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			ext := ".mp3"
			switch {
			case bytes.HasPrefix(tc.file, []byte("fLaC")):
				ext = ".flac"
			case len(tc.file) >= 8 && bytes.Equal(tc.file[4:8], []byte("ftyp")):
				ext = ".m4a"
			case bytes.HasPrefix(tc.file, []byte("RIFF")):
				ext = ".wav"
			case bytes.HasPrefix(tc.file, asfHeaderGUID):
				ext = ".wma"
			}
			fsys := lyricsFS(t, map[string][]byte{"music/a" + ext: tc.file})
			if got := findLyrics(t, fsys, "music/a"+ext, nil); !reflect.DeepEqual(got, tc.want) {
				t.Errorf("got %#v\nwant %#v", got, tc.want)
			}
		})
	}
}

func TestFindLyricsSidecars(t *testing.T) {
	audio := mp3With(usltFrame("embedded"))
	cases := map[string]struct {
		files    map[string][]byte
		readable func(string) bool
		want     *Lyrics
	}{
		".lrc beats embedded": {
			files: map[string][]byte{"m/a.lrc": []byte("[00:01.00]sidecar")},
			want:  &Lyrics{Source: LyricsSourceLRC, Synced: true, Lines: []LyricLine{line(1000, "sidecar")}},
		},
		".LRC in capitals": {
			files: map[string][]byte{"m/a.LRC": []byte("[00:01.00]caps")},
			want:  &Lyrics{Source: LyricsSourceLRC, Synced: true, Lines: []LyricLine{line(1000, "caps")}},
		},
		"embedded beats .txt": {
			files: map[string][]byte{"m/a.txt": []byte("text")},
			want:  &Lyrics{Source: LyricsSourceEmbedded, Lines: []LyricLine{line(0, "embedded")}},
		},
		"unreadable .lrc skipped": {
			files:    map[string][]byte{"m/a.lrc": []byte("[00:01.00]secret")},
			readable: func(p string) bool { return !strings.HasSuffix(p, ".lrc") },
			want:     &Lyrics{Source: LyricsSourceEmbedded, Lines: []LyricLine{line(0, "embedded")}},
		},
		"oversized .lrc skipped": {
			files: map[string][]byte{"m/a.lrc": []byte(strings.Repeat("[00:01.00]x\n", MaxLyricsBytes/12+1))},
			want:  &Lyrics{Source: LyricsSourceEmbedded, Lines: []LyricLine{line(0, "embedded")}},
		},
		"UTF-16 .lrc": {
			files: map[string][]byte{"m/a.lrc": cat([]byte{0xFF, 0xFE}, bytes.TrimSuffix(utf16z("[00:01.00]héllo"), []byte{0, 0}))},
			want:  &Lyrics{Source: LyricsSourceLRC, Synced: true, Lines: []LyricLine{line(1000, "héllo")}},
		},
		"Latin-1 .lrc": {
			files: map[string][]byte{"m/a.lrc": []byte("[00:01.00]caf\xe9")},
			want:  &Lyrics{Source: LyricsSourceLRC, Synced: true, Lines: []LyricLine{line(1000, "café")}},
		},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			tc.files["m/a.mp3"] = audio
			fsys := lyricsFS(t, tc.files)
			if got := findLyrics(t, fsys, "m/a.mp3", tc.readable); !reflect.DeepEqual(got, tc.want) {
				t.Errorf("got %#v\nwant %#v", got, tc.want)
			}
		})
	}
}

func TestFindLyricsTextSidecarForUntaggedFile(t *testing.T) {
	fsys := lyricsFS(t, map[string][]byte{"a.wav": wavFile(wavFmt(176400)), "a.txt": []byte("words")})
	want := &Lyrics{Source: LyricsSourceText, Lines: []LyricLine{line(0, "words")}}
	if got := findLyrics(t, fsys, "a.wav", nil); !reflect.DeepEqual(got, want) {
		t.Errorf("got %#v, want %#v", got, want)
	}
}

func TestFindLyricsWMALongTextNotTruncatedAtMaxTextBytes(t *testing.T) {
	// A WM/Lyrics value longer than maxTextBytes (1024) must not be truncated
	// by short-tag cleaning; it stays bounded by MaxLyricsBytes instead.
	var lines []string
	for i := range 60 {
		lines = append(lines, strings.Repeat("a", 40)+"-"+strings.Repeat("b", i%5))
	}
	full := strings.Join(lines, "\n")
	if len(full) <= maxTextBytes {
		t.Fatalf("test fixture too short: %d bytes", len(full))
	}
	wma := asfFile(asfExtended(asfDescriptor{"WM/Lyrics", asfString, utf16z(full)}))
	fsys := lyricsFS(t, map[string][]byte{"long.wma": wma})
	got := findLyrics(t, fsys, "long.wma", nil)
	if got == nil || got.Source != LyricsSourceEmbedded || got.Synced || len(got.Lines) != len(lines) {
		t.Fatalf("got %#v, want %d plain embedded lines", got, len(lines))
	}
}

func TestFindLyricsRefusals(t *testing.T) {
	fsys := lyricsFS(t, map[string][]byte{"notes.txt": []byte("x")})
	for p, want := range map[string]error{"notes.txt": ErrNotAudio, "gone.mp3": vfs.ErrNotFound} {
		if _, err := FindLyrics(FindLyricsParams{Ctx: context.Background(), FS: fsys, RelPath: p}); !errors.Is(err, want) {
			t.Errorf("FindLyrics(%q) = %v, want %v", p, err, want)
		}
	}
}
