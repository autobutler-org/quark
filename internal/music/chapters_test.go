package music

// cspell:ignore CHAP chpl CTOC tref trak tkhd mdia mdhd minf stbl stts stsc stsz stco encd

import (
	"bytes"
	"encoding/binary"
	"reflect"
	"testing"
	"unicode/utf16"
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

type qtSample struct {
	delta uint32
	raw   []byte
}

func qtTextSample(text []byte, trailing ...byte) []byte {
	hdr := []byte{byte(len(text) >> 8), byte(len(text))}
	return cat(hdr, text, trailing)
}

func qtUTF16(s string, order binary.ByteOrder) []byte {
	encoded := utf16.Encode([]rune(s))
	var bom []byte
	if order == binary.BigEndian {
		bom = []byte{0xFE, 0xFF}
	} else {
		bom = []byte{0xFF, 0xFE}
	}
	out := make([]byte, 2+len(encoded)*2)
	copy(out, bom)
	for i, u := range encoded {
		order.PutUint16(out[2+2*i:], u)
	}
	return out
}

// buildQTChapterM4B constructs a synthetic M4B with an audio track (id 1)
// referencing a chapter text track (id 2) via tref/chap, optionally carrying a
// Nero chpl box in udta and using co64 when use64 is true.
func buildQTChapterM4B(timescale uint32, samples []qtSample, use64 bool, udtaExtra ...[]byte) []byte {
	ftyp := atom("ftyp", []byte("M4B "), be32(0), []byte("M4B isom"))
	var mdatBody []byte
	sampleRelOffsets := make([]int, len(samples))
	for i, s := range samples {
		sampleRelOffsets[i] = len(mdatBody)
		mdatBody = append(mdatBody, s.raw...)
	}
	mdat := atom("mdat", mdatBody)

	tkhd := func(trackID uint32) []byte {
		body := make([]byte, 24)
		binary.BigEndian.PutUint32(body[12:16], trackID)
		return atom("tkhd", body)
	}
	mdhd := func(scale uint32) []byte {
		body := make([]byte, 24)
		binary.BigEndian.PutUint32(body[12:16], scale)
		return atom("mdhd", body)
	}

	sttsBody := cat(be32(0), be32(uint32(len(samples))))
	stszBody := cat(be32(0), be32(0), be32(uint32(len(samples))))
	for _, s := range samples {
		sttsBody = cat(sttsBody, be32(1), be32(s.delta))
		stszBody = cat(stszBody, be32(uint32(len(s.raw))))
	}
	// Put all samples in chunk 1 when <= 1 sample, or split into 2 chunks to
	// exercise multi-chunk stsc mapping.
	var stscBody []byte
	chunkOffsetsRel := []int{}
	if len(samples) >= 3 {
		stscBody = cat(
			be32(0), be32(2),
			be32(1), be32(2), be32(1),
			be32(2), be32(uint32(len(samples)-2)), be32(1),
		)
		chunkOffsetsRel = []int{sampleRelOffsets[0], sampleRelOffsets[2]}
	} else if len(samples) > 0 {
		stscBody = cat(be32(0), be32(1), be32(1), be32(uint32(len(samples))), be32(1))
		chunkOffsetsRel = []int{sampleRelOffsets[0]}
	} else {
		stscBody = cat(be32(0), be32(0))
	}

	buildMoov := func(mdatDataStart uint64) []byte {
		var coAtom []byte
		if use64 {
			coBody := cat(be32(0), be32(uint32(len(chunkOffsetsRel))))
			for _, rel := range chunkOffsetsRel {
				var buf [8]byte
				binary.BigEndian.PutUint64(buf[:], mdatDataStart+uint64(rel))
				coBody = append(coBody, buf[:]...)
			}
			coAtom = atom("co64", coBody)
		} else {
			coBody := cat(be32(0), be32(uint32(len(chunkOffsetsRel))))
			for _, rel := range chunkOffsetsRel {
				coBody = cat(coBody, be32(uint32(mdatDataStart+uint64(rel))))
			}
			coAtom = atom("stco", coBody)
		}
		audioTrak := atom("trak", tkhd(1), atom("tref", atom("chap", be32(2))))
		chapTrak := atom("trak",
			tkhd(2),
			atom("mdia",
				mdhd(timescale),
				atom("minf",
					atom("stbl",
						atom("stts", sttsBody),
						atom("stsc", stscBody),
						atom("stsz", stszBody),
						coAtom,
					),
				),
			),
		)
		meta := atom("meta", be32(0), atom("hdlr", make([]byte, 25)), atom("ilst", textItem("\xa9nam", "Book")))
		udta := atom("udta", cat(cat(udtaExtra...), meta))
		return atom("moov", mvhd(1000, 3_600_000), audioTrak, chapTrak, udta)
	}

	// Two-pass layout so mdat's data offset is exact.
	moovSize := len(buildMoov(0))
	mdatDataStart := uint64(len(ftyp) + moovSize + 8)
	return cat(ftyp, buildMoov(mdatDataStart), mdat)
}

func TestReadChaptersQuickTimeUTF8AndCO64(t *testing.T) {
	samples := []qtSample{
		{delta: 10_000, raw: qtTextSample([]byte("Opening"), 0, 0, 0, 12, 'e', 'n', 'c', 'd', 0, 0, 1, 0)},
		{delta: 60_500, raw: qtTextSample([]byte("\xEF\xBB\xBFChapter Two"))},
		{delta: 30_000, raw: qtTextSample([]byte("Epilogue"))},
	}
	want := []Chapter{
		{StartMs: 0, Title: "Opening"},
		{StartMs: 10_000, Title: "Chapter Two"},
		{StartMs: 70_500, Title: "Epilogue"},
	}
	for _, use64 := range []bool{false, true} {
		got := readChapterBytes(t, buildQTChapterM4B(1000, samples, use64))
		if !reflect.DeepEqual(got, want) {
			t.Errorf("use64=%v: chapters = %+v, want %+v", use64, got, want)
		}
	}
}

func TestReadChaptersQuickTimeUTF16(t *testing.T) {
	samples := []qtSample{
		{delta: 44100 * 30, raw: qtTextSample(qtUTF16("Prologue — BE", binary.BigEndian))},
		{delta: 44100 * 45, raw: qtTextSample(qtUTF16("Chapter 1 — LE", binary.LittleEndian))},
	}
	want := []Chapter{
		{StartMs: 0, Title: "Prologue — BE"},
		{StartMs: 30_000, Title: "Chapter 1 — LE"},
	}
	got := readChapterBytes(t, buildQTChapterM4B(44100, samples, false))
	if !reflect.DeepEqual(got, want) {
		t.Errorf("UTF-16 chapters = %+v, want %+v", got, want)
	}
}

func TestReadChaptersChplPreferredOverQuickTime(t *testing.T) {
	qt := []qtSample{
		{delta: 1000, raw: qtTextSample([]byte("From QT"))},
	}
	nero := []Chapter{
		{StartMs: 0, Title: "From Nero"},
		{StartMs: 5000, Title: "Nero Two"},
	}
	got := readChapterBytes(t, buildQTChapterM4B(1000, qt, false, chpl(nero...)))
	if !reflect.DeepEqual(got, nero) {
		t.Errorf("chapters = %+v, want Nero chpl %+v", got, nero)
	}
}

func TestReadChaptersQuickTimeBoundsAndMalformed(t *testing.T) {
	// Zero timescale gives no chapters.
	valid := []qtSample{{delta: 1000, raw: qtTextSample([]byte("One"))}}
	if got := readChapterBytes(t, buildQTChapterM4B(0, valid, false)); len(got) != 0 {
		t.Errorf("zero timescale = %+v, want empty", got)
	}

	// Sample claiming text length longer than sample bytes gives no chapters.
	badTextLen := []qtSample{{delta: 1000, raw: []byte{0x01, 0x00, 'a', 'b'}}}
	if got := readChapterBytes(t, buildQTChapterM4B(1000, badTextLen, false)); len(got) != 0 {
		t.Errorf("overlong text length = %+v, want empty", got)
	}

	// Sample count above MaxChapters gives no chapters.
	ftyp := atom("ftyp", []byte("M4B "), be32(0), []byte("M4B isom"))
	tkhd := func(id uint32) []byte {
		b := make([]byte, 24)
		binary.BigEndian.PutUint32(b[12:16], id)
		return atom("tkhd", b)
	}
	mdhd := func(scale uint32) []byte {
		b := make([]byte, 24)
		binary.BigEndian.PutUint32(b[12:16], scale)
		return atom("mdhd", b)
	}
	overCapped := cat(
		ftyp,
		atom("moov",
			mvhd(1000, 3_600_000),
			atom("trak", tkhd(1), atom("tref", atom("chap", be32(2)))),
			atom("trak", tkhd(2), atom("mdia", mdhd(1000), atom("minf", atom("stbl",
				atom("stts", cat(be32(0), be32(1), be32(MaxChapters+1), be32(1000))),
				atom("stsc", cat(be32(0), be32(1), be32(1), be32(MaxChapters+1), be32(1))),
				atom("stsz", cat(be32(0), be32(4), be32(MaxChapters+1))),
				atom("stco", cat(be32(0), be32(1), be32(0))),
			)))),
		),
		atom("mdat", make([]byte, 64)),
	)
	if got := readChapterBytes(t, overCapped); len(got) != 0 {
		t.Errorf("over-capped stsz = %d chapters, want 0", len(got))
	}

	// Out-of-bounds stco offset past EOF gives no chapters.
	oobOffset := cat(
		ftyp,
		atom("moov",
			mvhd(1000, 3_600_000),
			atom("trak", tkhd(1), atom("tref", atom("chap", be32(2)))),
			atom("trak", tkhd(2), atom("mdia", mdhd(1000), atom("minf", atom("stbl",
				atom("stts", cat(be32(0), be32(1), be32(1), be32(1000))),
				atom("stsc", cat(be32(0), be32(1), be32(1), be32(1), be32(1))),
				atom("stsz", cat(be32(0), be32(4), be32(1))),
				atom("stco", cat(be32(0), be32(1), be32(0x7FFFFFFF))),
			)))),
		),
		atom("mdat", make([]byte, 64)),
	)
	if got := readChapterBytes(t, oobOffset); len(got) != 0 {
		t.Errorf("out-of-bounds stco = %+v, want empty", got)
	}
}
