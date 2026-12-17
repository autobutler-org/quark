package music

// cspell:ignore REPLAYGAIN TXXX USLT TDRC ALBUMARTIST MUSICBRAINZ TRACKID stco trak mdia minf stbl Björk

import (
	"bytes"
	"encoding/binary"
	"errors"
	"io"
	"runtime"
	"testing"
)

func strPtr(s string) *string { return &s }
func intPtr(n int) *int       { return &n }

func rewriteToBytes(t *testing.T, src []byte, patch TagPatch) []byte {
	t.Helper()
	res, err := RewriteTags(RewriteTagsParams{
		File:  bytes.NewReader(src),
		Size:  int64(len(src)),
		Patch: patch,
	})
	if err != nil {
		t.Fatalf("RewriteTags: %v", err)
	}
	var out bytes.Buffer
	if _, err := io.Copy(&out, res.Reader); err != nil {
		t.Fatalf("copy rewritten stream: %v", err)
	}
	return out.Bytes()
}

func TestRewriteTagsRoundTripAllFormats(t *testing.T) {
	cover := fakeJPEG(42)
	replayGainComment := "REPLAYGAIN_TRACK_GAIN=-5.25 dB"
	lyricsComment := "LYRICS=Hello world"
	mp3Audio := mp3Frames(4, 120)
	flacAudio := bytes.Repeat([]byte{0xAA, 0x55, 0x11, 0x22}, 64)
	oggAudioPayload := bytes.Repeat([]byte{0x13, 0x37, 0xC0, 0xDE}, 50)
	mp4AudioPayload := bytes.Repeat([]byte{0xDE, 0xAD, 0xBE, 0xEF}, 40)

	// MP3 ID3v2.3 with APIC, TXXX ReplayGain, USLT lyrics, TRCK "2/10", TPOS "1/2".
	txxx := id3Frame{"TXXX", cat([]byte{0}, []byte("replaygain_track_gain"), []byte{0}, []byte("-5.25 dB"))}
	uslt := id3Frame{"USLT", cat([]byte{0}, []byte("eng"), []byte{0}, []byte("Hello world"))}
	priv := id3Frame{"PRIV", []byte("com.example.custom\x00raw-payload")}
	mp3v23 := cat(
		id3v23(
			id3Text("TIT2", "Old Title"),
			id3Text("TPE1", "Old Artist"),
			id3Text("TPE2", "Old Album Artist"),
			id3Text("TALB", "Old Album"),
			id3Text("TCON", "Rock"),
			id3Text("TRCK", "2/10"),
			id3Text("TPOS", "1/2"),
			id3Text("TYER", "1999"),
			id3APIC(3, "image/jpeg", cover),
			txxx,
			uslt,
			priv,
		),
		mp3Audio,
	)

	// MP3 ID3v2.4
	id3v24Frame := func(id string, data []byte) []byte {
		return cat([]byte(id), syncsafe(len(data)), []byte{0, 0}, data)
	}
	v24Body := cat(
		id3v24Frame("TIT2", cat([]byte{3}, []byte("Old Title"))),
		id3v24Frame("TDRC", cat([]byte{3}, []byte("2001"))),
		id3v24Frame("APIC", id3APIC(3, "image/jpeg", cover).data),
		id3v24Frame("TXXX", txxx.data),
	)
	mp3v24 := cat([]byte("ID3\x04\x00\x00"), syncsafe(len(v24Body)), v24Body, mp3Audio)

	// MP3 with ID3v1 only (no ID3v2 header)
	mp3v1Only := cat(mp3Audio, id3v1("Old V1 Title"))

	// FLAC with STREAMINFO, VORBIS_COMMENT (including ReplayGain & Lyrics), PICTURE, and audio.
	flacSrc := cat(
		[]byte("fLaC"),
		flacBlock(0, false, streamInfo(44100*10, 44100)),
		flacBlock(4, false, vorbisComment(
			"TITLE=Old Title",
			"ARTIST=Old Artist",
			"ALBUMARTIST=Old Album Artist",
			"ALBUM=Old Album",
			"GENRE=Rock",
			"TRACKNUMBER=2/10",
			"DISCNUMBER=1/2",
			"DATE=1999",
			replayGainComment,
			lyricsComment,
			"MUSICBRAINZ_TRACKID=abc-123",
		)),
		flacBlock(6, true, picture3("image/jpeg", cover)),
		flacAudio,
	)

	// Ogg Vorbis with comment + picture + ReplayGain + audio page.
	oggSrc := cat(
		oggPage(7, 0, 2, 0, vorbisID(44100)),
		oggPage(7, 1, 0, 0, cat(
			[]byte("\x03vorbis"),
			vorbisComment(
				"TITLE=Old Title",
				"ARTIST=Old Artist",
				"ALBUM=Old Album",
				"GENRE=Rock",
				"DATE=1999",
				replayGainComment,
				pictureComment(picture3("image/jpeg", cover)),
			),
			[]byte{1},
		)),
		oggPage(7, 2, 4, 441000, oggAudioPayload),
	)

	// Ogg Opus with comments + audio page.
	opusHead := cat([]byte("OpusHead"), []byte{1, 2}, le16(312), le32(48000), le16(0), []byte{0})
	opusSrc := cat(
		oggPage(9, 0, 2, 0, opusHead),
		oggPage(9, 1, 0, 0, cat(
			[]byte("OpusTags"),
			vorbisComment(
				"TITLE=Old Title",
				"ARTIST=Old Artist",
				"GENRE=Rock",
				"DATE=2015",
				"R128_TRACK_GAIN=-256",
				pictureComment(picture3("image/jpeg", cover)),
			),
		)),
		oggPage(9, 2, 4, 48000+312, oggAudioPayload),
	)

	// M4A with moov BEFORE mdat and an stco chunk offset pointing into mdat.
	trknData := []byte{0, 0, 0, 2, 0, 10, 0, 0}
	diskData := []byte{0, 0, 0, 1, 0, 2}
	freeformRG := atom("----",
		atom("mean", be32(0), []byte("com.apple.iTunes")),
		atom("name", be32(0), []byte("replaygain_track_gain")),
		dataAtom(1, []byte("-5.25 dB")),
	)
	m4aFtyp := atom("ftyp", []byte("M4A "), be32(0), []byte("M4A isom"))
	m4aMeta := atom("meta",
		be32(0),
		atom("hdlr", make([]byte, 25)),
		atom("ilst",
			textItem("\xa9nam", "Old Title"),
			textItem("\xa9ART", "Old Artist"),
			textItem("aART", "Old Album Artist"),
			textItem("\xa9alb", "Old Album"),
			textItem("\xa9gen", "Rock"),
			textItem("\xa9day", "1999"),
			atom("trkn", dataAtom(0, trknData)),
			atom("disk", dataAtom(0, diskData)),
			textItem("\xa9lyr", "Hello world"),
			freeformRG,
			atom("covr", dataAtom(13, cover)),
		),
	)
	// Build a trak/mdia/minf/stbl/stco pointing at mdat payload.
	makeStco := func(offset uint32) []byte {
		return atom("trak", atom("mdia", atom("minf", atom("stbl", atom("stco", be32(0), be32(1), be32(offset))))))
	}
	draftMoov := atom("moov", mvhd(1000, 5000), makeStco(0), atom("udta", m4aMeta))
	mdatPayloadOff := uint32(len(m4aFtyp) + len(draftMoov) + 8)
	m4aSrc := cat(
		m4aFtyp,
		atom("moov", mvhd(1000, 5000), makeStco(mdatPayloadOff), atom("udta", m4aMeta)),
		atom("mdat", mp4AudioPayload),
	)

	cases := []struct {
		name        string
		src         []byte
		wantCover   bool
		wantGain    bool
		wantAudio   []byte
		checkStco   bool
		keepOldV1   bool
		wantNonDrop []byte // raw marker that must stay byte-for-byte intact
	}{
		{name: "mp3_id3v23", src: mp3v23, wantCover: true, wantGain: true, wantAudio: mp3Audio, wantNonDrop: []byte("com.example.custom\x00raw-payload")},
		{name: "mp3_id3v24", src: mp3v24, wantCover: true, wantGain: true, wantAudio: mp3Audio},
		{name: "mp3_id3v1_only", src: mp3v1Only, wantAudio: mp3Audio, keepOldV1: true},
		{name: "flac", src: flacSrc, wantCover: true, wantGain: true, wantAudio: flacAudio, wantNonDrop: []byte("MUSICBRAINZ_TRACKID=abc-123")},
		{name: "ogg_vorbis", src: oggSrc, wantCover: true, wantGain: true, wantAudio: oggAudioPayload},
		{name: "ogg_opus", src: opusSrc, wantCover: true, wantGain: true, wantAudio: oggAudioPayload},
		{name: "m4a", src: m4aSrc, wantCover: true, wantGain: true, wantAudio: mp4AudioPayload, checkStco: true},
	}

	fullPatch := TagPatch{
		Title:       strPtr("Björk — New Title"),
		Artist:      strPtr("New Artist"),
		AlbumArtist: strPtr("New Album Artist"),
		Album:       strPtr("New Album"),
		Genre:       strPtr("Electronic"),
		TrackNo:     intPtr(7),
		DiscNo:      intPtr(2),
		Year:        intPtr(2024),
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			out := rewriteToBytes(t, tc.src, fullPatch)
			got, err := Read(ReadParams{File: bytes.NewReader(out), Size: int64(len(out))})
			if err != nil {
				t.Fatalf("Read after rewrite: %v", err)
			}
			if got.Tags.Title != "Björk — New Title" {
				t.Errorf("Title = %q", got.Tags.Title)
			}
			if got.Tags.Artist != "New Artist" {
				t.Errorf("Artist = %q", got.Tags.Artist)
			}
			if got.Tags.AlbumArtist != "New Album Artist" {
				t.Errorf("AlbumArtist = %q", got.Tags.AlbumArtist)
			}
			if got.Tags.Album != "New Album" {
				t.Errorf("Album = %q", got.Tags.Album)
			}
			if got.Tags.Genre != "Electronic" {
				t.Errorf("Genre = %q", got.Tags.Genre)
			}
			if got.Tags.TrackNo != 7 {
				t.Errorf("TrackNo = %d, want 7", got.Tags.TrackNo)
			}
			if got.Tags.DiscNo != 2 {
				t.Errorf("DiscNo = %d, want 2", got.Tags.DiscNo)
			}
			if got.Tags.Year != 2024 {
				t.Errorf("Year = %d, want 2024", got.Tags.Year)
			}
			if tc.wantCover {
				pic, err := ReadPicture(ReadPictureParams{File: bytes.NewReader(out), Size: int64(len(out))})
				if err != nil {
					t.Fatalf("ReadPicture after rewrite: %v", err)
				}
				if !bytes.Equal(pic.Data, cover) {
					t.Errorf("cover art bytes changed after rewrite")
				}
			}
			if tc.wantGain {
				parsedOut, err := read(bytes.NewReader(out), int64(len(out)))
				if err != nil {
					t.Fatalf("internal read: %v", err)
				}
				if parsedOut.gain.TrackGainDB == nil {
					t.Errorf("ReplayGain was dropped during rewrite")
				}
			}
			if tc.wantNonDrop != nil && !bytes.Contains(out, tc.wantNonDrop) {
				t.Errorf("unknown/custom tag bytes were dropped")
			}
			if !bytes.Contains(out, tc.wantAudio) {
				t.Errorf("audio payload was modified or dropped")
			}
			if tc.checkStco {
				// Verify stco chunk offset still points directly to mp4AudioPayload!
				idx := bytes.Index(out, []byte("stco"))
				if idx < 0 || idx+16 > len(out) {
					t.Fatalf("stco missing")
				}
				newOff := int(binary.BigEndian.Uint32(out[idx+12 : idx+16]))
				if newOff+len(mp4AudioPayload) > len(out) || !bytes.Equal(out[newOff:newOff+len(mp4AudioPayload)], mp4AudioPayload) {
					t.Errorf("stco offset %d does not point to mdat audio payload", newOff)
				}
			}
		})
	}
}

func TestRewritePartialPatchPreservesUneditedFields(t *testing.T) {
	// Partial patch (only Genre) must leave Title, Artist, Album, TrackNo, DiscNo, Year untouched.
	files := map[string][]byte{
		"mp3": cat(id3v23(
			id3Text("TIT2", "Keep Title"),
			id3Text("TPE1", "Keep Artist"),
			id3Text("TALB", "Keep Album"),
			id3Text("TCON", "Old Genre"),
			id3Text("TRCK", "4/12"),
			id3Text("TYER", "2008"),
		), mp3Frames(3, 50)),
		"flac": flacFile(44100, 44100, flacBlock(4, false, vorbisComment(
			"TITLE=Keep Title",
			"ARTIST=Keep Artist",
			"ALBUM=Keep Album",
			"GENRE=Old Genre",
			"TRACKNUMBER=4",
			"DATE=2008",
		))),
		"ogg": oggVorbisFile(44100, 441000,
			"TITLE=Keep Title",
			"ARTIST=Keep Artist",
			"ALBUM=Keep Album",
			"GENRE=Old Genre",
			"TRACKNUMBER=4",
			"DATE=2008",
		),
		"opus": opusFile(312, 48000,
			"TITLE=Keep Title",
			"ARTIST=Keep Artist",
			"ALBUM=Keep Album",
			"GENRE=Old Genre",
			"TRACKNUMBER=4",
			"DATE=2008",
		),
		"m4a": m4aFile(1000, 5000,
			textItem("\xa9nam", "Keep Title"),
			textItem("\xa9ART", "Keep Artist"),
			textItem("\xa9alb", "Keep Album"),
			textItem("\xa9gen", "Old Genre"),
			textItem("\xa9day", "2008"),
			atom("trkn", dataAtom(0, []byte{0, 0, 0, 4, 0, 12, 0, 0})),
		),
	}

	for name, src := range files {
		t.Run(name, func(t *testing.T) {
			out := rewriteToBytes(t, src, TagPatch{Genre: strPtr("Jazz")})
			got, err := Read(ReadParams{File: bytes.NewReader(out), Size: int64(len(out))})
			if err != nil {
				t.Fatalf("Read: %v", err)
			}
			if got.Tags.Genre != "Jazz" {
				t.Errorf("Genre = %q, want Jazz", got.Tags.Genre)
			}
			if got.Tags.Title != "Keep Title" || got.Tags.Artist != "Keep Artist" || got.Tags.Album != "Keep Album" || got.Tags.TrackNo != 4 || got.Tags.Year != 2008 {
				t.Errorf("unedited fields changed: %+v", got.Tags)
			}
		})
	}
}

func TestRewriteOggPageCountChangeRewritesSequenceNumbers(t *testing.T) {
	// Grow an Ogg Vorbis comment header from 1 page to 2 pages (crossing the 65025-byte boundary)
	// by preserving a large existing custom comment and adding more text, then shrink it back.
	largeCustom := "CUSTOM=" + string(bytes.Repeat([]byte("a"), 64900))
	audio1 := bytes.Repeat([]byte{0x42}, 150)
	audio2 := bytes.Repeat([]byte{0x99}, 180)
	src := cat(
		oggPage(77, 0, 2, 0, vorbisID(44100)),
		oggPage(77, 1, 0, 0, cat([]byte("\x03vorbis"), vorbisComment("TITLE=Short", largeCustom), []byte{1})),
		oggPage(77, 2, 0, 22050, audio1),
		oggPage(77, 3, 4, 44100, audio2),
	)

	// Grow past 65025 bytes so comment packet spans 2 pages (deltaSeq = +1).
	longTitle := string(bytes.Repeat([]byte("X"), 500))
	grown := rewriteToBytes(t, src, TagPatch{Title: &longTitle})
	got, err := Read(ReadParams{File: bytes.NewReader(grown), Size: int64(len(grown))})
	if err != nil {
		t.Fatalf("Read grown ogg: %v", err)
	}
	if got.Tags.Title != longTitle {
		t.Errorf("Title len = %d, want %d", len(got.Tags.Title), len(longTitle))
	}
	if !bytes.Contains(grown, audio1) || !bytes.Contains(grown, audio2) {
		t.Errorf("audio payloads lost after Ogg page split")
	}

	// Verify sequential page numbers and valid CRCs on EVERY page of grown file.
	verifyOggPages(t, grown, 77)

	// Shrink back down (deltaSeq = -1).
	shrunk := rewriteToBytes(t, grown, TagPatch{Title: strPtr("Tiny")})
	got2, err := Read(ReadParams{File: bytes.NewReader(shrunk), Size: int64(len(shrunk))})
	if err != nil {
		t.Fatalf("Read shrunk ogg: %v", err)
	}
	if got2.Tags.Title != "Tiny" {
		t.Errorf("shrunk Title = %q, want Tiny", got2.Tags.Title)
	}
	verifyOggPages(t, shrunk, 77)
}

func verifyOggPages(t *testing.T, data []byte, wantSerial uint32) {
	t.Helper()
	off := 0
	var wantSeq uint32
	for off < len(data) {
		if off+27 > len(data) || string(data[off:off+4]) != "OggS" {
			t.Fatalf("bad OggS header at %d", off)
		}
		serial := binary.LittleEndian.Uint32(data[off+14 : off+18])
		seq := binary.LittleEndian.Uint32(data[off+18 : off+22])
		gotCRC := binary.LittleEndian.Uint32(data[off+22 : off+26])
		nSeg := int(data[off+26])
		bodyLen := 0
		for _, s := range data[off+27 : off+27+nSeg] {
			bodyLen += int(s)
		}
		pageLen := 27 + nSeg + bodyLen
		pageCopy := append([]byte(nil), data[off:off+pageLen]...)
		binary.LittleEndian.PutUint32(pageCopy[22:26], 0)
		wantCRC := oggCRC(pageCopy)
		if serial != wantSerial {
			t.Errorf("page %d serial = %d, want %d", wantSeq, serial, wantSerial)
		}
		if seq != wantSeq {
			t.Errorf("page seq = %d, want %d", seq, wantSeq)
		}
		if gotCRC != wantCRC {
			t.Errorf("page %d CRC = %x, want %x", seq, gotCRC, wantCRC)
		}
		wantSeq++
		off += pageLen
	}
}

func TestRewriteUnsupportedFormatsRefused(t *testing.T) {
	c := corpus()
	for _, name := range []string{"wav", "wma", "aac"} {
		t.Run(name, func(t *testing.T) {
			_, err := RewriteTags(RewriteTagsParams{
				File:  bytes.NewReader(c[name]),
				Size:  int64(len(c[name])),
				Patch: TagPatch{Title: strPtr("Nope")},
			})
			if !errors.Is(err, ErrWriteUnsupported) {
				t.Errorf("%s: RewriteTags = %v, want ErrWriteUnsupported", name, err)
			}
		})
	}
}

func TestRewriteValidation(t *testing.T) {
	c := corpus()["mp3"]
	cases := []struct {
		name  string
		patch TagPatch
		want  error
	}{
		{name: "empty", patch: TagPatch{}, want: ErrEmptyPatch},
		{name: "nul in title", patch: TagPatch{Title: strPtr("a\x00b")}, want: ErrInvalidTagValue},
		{name: "invalid utf8", patch: TagPatch{Artist: strPtr("\xff\xfe")}, want: ErrInvalidTagValue},
		{name: "too long", patch: TagPatch{Album: strPtr(string(bytes.Repeat([]byte("a"), maxTextBytes+1)))}, want: ErrInvalidTagValue},
		{name: "negative track", patch: TagPatch{TrackNo: intPtr(-1)}, want: ErrInvalidTagValue},
		{name: "huge year", patch: TagPatch{Year: intPtr(10000)}, want: ErrInvalidTagValue},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			_, err := RewriteTags(RewriteTagsParams{File: bytes.NewReader(c), Size: int64(len(c)), Patch: tc.patch})
			if !errors.Is(err, tc.want) {
				t.Errorf("got %v, want %v", err, tc.want)
			}
		})
	}
}

func TestRewriteHostileFilesNeverAllocateOrPanic(t *testing.T) {
	hugePicture := pictureBlock(3, "image/jpeg", gib, fakeJPEG(1))
	hugeComment := cat(le32(4), []byte("test"), le32(1), le32(gib), []byte("TITLE=x"))
	cases := map[string][]byte{
		"flac picture data length":     flacFile(1, 1, flacBlock(6, false, hugePicture)),
		"flac block longer than file":  cat([]byte("fLaC"), []byte{0x84, 0xFF, 0xFF, 0xFF}, vorbisComment("TITLE=x")),
		"flac vorbis comment length":   flacFile(1, 1, flacBlock(4, false, hugeComment)),
		"ogg vorbis comment length":    cat(oggPage(1, 0, 2, 0, vorbisID(44100)), oggPage(1, 1, 0, 0, cat([]byte("\x03vorbis"), hugeComment))),
		"id3v2 tag size":               cat([]byte("ID3\x03\x00\x00"), syncsafe(1<<28-1), id3Text("TIT2", "x").data, mp3Frames(2, 0)),
		"id3v2 frame size":             cat([]byte("ID3\x03\x00\x00"), syncsafe(20), []byte("TIT2"), be32(gib), []byte{0, 0, 0, 'x'}, mp3Frames(2, 0)),
		"m4a moov longer than file":    cat(atom("ftyp", []byte("M4A "), be32(0)), be32(gib), []byte("moov"), mvhd(1000, 1000)),
		"m4a ilst longer than meta":    m4aWithIlstHeader(be32(gib)),
		"m4a ilst item longer than it": m4aFile(1000, 1000, cat(be32(gib), []byte("covr"), dataAtom(13, fakeJPEG(2)))),
	}
	for name, data := range cases {
		t.Run(name, func(t *testing.T) {
			var before, after runtime.MemStats
			runtime.GC()
			runtime.ReadMemStats(&before)
			_, err := RewriteTags(RewriteTagsParams{
				File:  bytes.NewReader(data),
				Size:  int64(len(data)),
				Patch: TagPatch{Title: strPtr("Safe")},
			})
			runtime.ReadMemStats(&after)
			if err == nil {
				t.Fatalf("expected error on hostile %s", name)
			}
			if !errors.Is(err, ErrTagTooLarge) && !errors.Is(err, ErrMalformed) && !errors.Is(err, ErrWriteUnsupported) {
				t.Errorf("unclassified error: %v", err)
			}
			if allocated := after.TotalAlloc - before.TotalAlloc; allocated > 4<<20 {
				t.Errorf("allocated %d bytes for %d-byte hostile file", allocated, len(data))
			}
		})
	}
}

func TestRewriteStreamsHugeFileWithoutBufferingAudio(t *testing.T) {
	// Construct a 128 MiB sparse FLAC and MP3 file and verify RewriteTags only
	// reads the small header during planning (before streaming) and streams
	// with O(1) memory through io.Discard.
	const bigSize = 128 << 20
	cases := map[string]*sparseFile{
		"mp3":  {prefix: cat(id3v23(id3Text("TIT2", "Huge")), mp3Frames(3, 0)), size: bigSize},
		"flac": {prefix: flacFile(44100*3600, 44100, flacBlock(4, false, vorbisComment("TITLE=Huge"))), size: bigSize},
	}
	for name, sf := range cases {
		t.Run(name, func(t *testing.T) {
			res, err := RewriteTags(RewriteTagsParams{
				File:  sf,
				Size:  sf.size,
				Patch: TagPatch{Title: strPtr("Updated Huge")},
			})
			if err != nil {
				t.Fatalf("RewriteTags: %v", err)
			}
			if sf.read > 64<<10 {
				t.Errorf("planning read %d bytes of %d-byte file; expected header-only read", sf.read, sf.size)
			}
			n, err := io.Copy(io.Discard, res.Reader)
			if err != nil {
				t.Fatalf("stream copy: %v", err)
			}
			if n < bigSize-1024 {
				t.Errorf("streamed %d bytes, expected ~%d", n, bigSize)
			}
		})
	}
}

func FuzzRewriteTags(f *testing.F) {
	for _, b := range corpus() {
		f.Add(b)
	}
	f.Fuzz(func(t *testing.T, b []byte) {
		res, err := RewriteTags(RewriteTagsParams{
			File:  bytes.NewReader(b),
			Size:  int64(len(b)),
			Patch: TagPatch{Title: strPtr("Fuzz Title"), Genre: strPtr("Jazz"), Year: intPtr(2025)},
		})
		if err != nil {
			if !errors.Is(err, ErrWriteUnsupported) && !errors.Is(err, ErrTagTooLarge) && !errors.Is(err, ErrMalformed) {
				t.Fatalf("unclassified error: %v", err)
			}
			return
		}
		var out bytes.Buffer
		if _, err := io.Copy(&out, io.LimitReader(res.Reader, MaxTagBytes+int64(len(b))+65536)); err != nil {
			if !errors.Is(err, ErrWriteUnsupported) && !errors.Is(err, ErrTagTooLarge) && !errors.Is(err, ErrMalformed) {
				t.Fatalf("unclassified stream error: %v", err)
			}
		}
	})
}
