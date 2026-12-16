package music

// cspell:ignore CHAP chpl CTOC

import (
	"bytes"
	"reflect"
	"testing"
)

// chapFrame is an ID3v2.3 CHAP frame starting at startMs, with a TIT2
// sub-frame when title is not empty.
func chapFrame(id string, startMs uint32, title string) id3Frame {
	body := cat([]byte(id), []byte{0}, be32(startMs), be32(startMs+1000), be32(0xFFFFFFFF), be32(0xFFFFFFFF))
	if title != "" {
		text := cat([]byte{3}, []byte(title))
		body = cat(body, []byte("TIT2"), be32(uint32(len(text))), []byte{0, 0}, text)
	}
	return id3Frame{"CHAP", body}
}

// padding is ten bytes of ID3v2 padding. The tag library stops reading frames
// ten bytes before the tag's end, so a tag without padding loses its last
// frame; real taggers always pad.
var padding = id3Frame{"\x00\x00\x00\x00", nil}

// chpl is a version 1 Nero chapter list.
func chpl(chapters ...Chapter) []byte {
	body := cat([]byte{1, 0, 0, 0}, be32(0), []byte{byte(len(chapters))})
	for _, c := range chapters {
		start := make([]byte, 8)
		for i := range 8 {
			start[7-i] = byte(uint64(c.StartMs*10000) >> (8 * i))
		}
		body = cat(body, start, []byte{byte(len(c.Title))}, []byte(c.Title))
	}
	return atom("chpl", body)
}

// m4bFile is an M4B audiobook whose udta holds extra before its meta box.
func m4bFile(extra ...[]byte) []byte {
	meta := atom("meta", be32(0), atom("hdlr", make([]byte, 25)), atom("ilst", textItem("\xa9nam", "Book")))
	return cat(
		atom("ftyp", []byte("M4B "), be32(0), []byte("M4B isom")),
		atom("moov", mvhd(1000, 3_600_000), atom("udta", cat(cat(extra...), meta))),
		atom("mdat", make([]byte, 128)),
	)
}

func readChapterBytes(t *testing.T, b []byte) []Chapter {
	t.Helper()
	chapters, err := ReadChapters(ReadParams{File: bytes.NewReader(b), Size: int64(len(b))})
	if err != nil {
		t.Fatalf("ReadChapters: %v", err)
	}
	return chapters
}

func TestReadChaptersID3(t *testing.T) {
	tag := id3v23(
		id3Text("TIT2", "Book"),
		// Out of order on purpose: CTOC order is not trusted, start time is.
		chapFrame("ch1", 60_000, "Chapter Two"),
		chapFrame("ch0", 0, "Opening"),
		chapFrame("ch2", 120_000, ""),
		padding,
	)
	got := readChapterBytes(t, cat(tag, mp3Frames(4, 100)))
	want := []Chapter{{StartMs: 0, Title: "Opening"}, {StartMs: 60_000, Title: "Chapter Two"}, {StartMs: 120_000}}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("chapters = %+v, want %+v", got, want)
	}
}

func TestReadChaptersMP4(t *testing.T) {
	want := []Chapter{{StartMs: 0, Title: "Prologue"}, {StartMs: 754_321, Title: "Part One"}}
	got := readChapterBytes(t, m4bFile(chpl(want...)))
	if !reflect.DeepEqual(got, want) {
		t.Errorf("chapters = %+v, want %+v", got, want)
	}
	// Tags still read beside the chapter list.
	tags := readBytes(t, m4bFile(chpl(want...)))
	if tags.Title != "Book" {
		t.Errorf("title = %q, want Book", tags.Title)
	}
}

func TestReadChaptersNone(t *testing.T) {
	for name, b := range map[string][]byte{
		"mp3":  cat(id3v23(id3Text("TIT2", "Song")), mp3Frames(4, 100)),
		"m4a":  m4aFile(1000, 1000, textItem("\xa9nam", "Song")),
		"flac": flacFile(44100, 44100, flacBlock(flacVorbisComment, true, vorbisComment("TITLE=Song"))),
	} {
		got := readChapterBytes(t, b)
		if got == nil || len(got) != 0 {
			t.Errorf("%s: chapters = %#v, want an empty list", name, got)
		}
	}
}

func TestReadChaptersMalformed(t *testing.T) {
	// A chpl that declares more chapters than it holds gives none.
	short := atom("chpl", cat([]byte{1, 0, 0, 0}, be32(0), []byte{3}, make([]byte, 9)))
	if got := readChapterBytes(t, m4bFile(short)); len(got) != 0 {
		t.Errorf("truncated chpl: chapters = %+v, want none", got)
	}
	// A CHAP frame too short to hold its times is skipped; a sub-frame
	// claiming more than the frame holds leaves the title empty.
	truncated := id3Frame{"CHAP", cat([]byte("ch0"), []byte{0}, be32(5))}
	overlong := id3Frame{"CHAP", cat([]byte("ch1"), []byte{0}, be32(7000), make([]byte, 12), []byte("TIT2"), be32(1<<20), []byte{0, 0}, []byte{3, 'x'})}
	got := readChapterBytes(t, cat(id3v23(truncated, overlong, padding), mp3Frames(4, 100)))
	want := []Chapter{{StartMs: 7000}}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("chapters = %+v, want %+v", got, want)
	}
}

func TestParseCHAPSyncsafeTitle(t *testing.T) {
	text := cat([]byte{1, 0xFF, 0xFE}, []byte{'H', 0, 'i', 0})
	// 200 written syncsafe is 0x01 0x48; read plainly it would be 328.
	padded := cat(text, make([]byte, 200-len(text)))
	body := cat([]byte("c"), []byte{0}, be32(42), make([]byte, 12), []byte("TIT2"), syncsafe(len(padded)), []byte{0, 0}, padded)
	chapter, ok := parseCHAP(body, true)
	if !ok || chapter.StartMs != 42 || chapter.Title != "Hi" {
		t.Errorf("parseCHAP = %+v, %v; want 42, Hi", chapter, ok)
	}
}

func TestReadChaptersCapped(t *testing.T) {
	frames := make([]id3Frame, 0, MaxChapters+1)
	for i := range MaxChapters + 1 {
		frames = append(frames, chapFrame("c", uint32(i), ""))
	}
	if got := readChapterBytes(t, cat(id3v23(append(frames, padding)...), mp3Frames(4, 100))); len(got) != 0 {
		t.Errorf("%d chapters read from an over-long list, want none", len(got))
	}
}
