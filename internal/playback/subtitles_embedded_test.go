// cspell:ignore WEBVTT trak traks tref tkhd mdia mdhd hdlr minf stbl stsd stts stsz stsc stco sbtl subt subp udta mvhd elng edts elst wvtt vttc vtte payl ebml isom vobsub dvbsub vint HDMV mundo Deutsch Ligne xffmoov

package playback_test

import (
	"bytes"
	"compress/zlib"
	"context"
	"encoding/binary"
	"errors"
	"io"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/playback"
)

// packMP4Lang packs a 3-letter lowercase ASCII ISO 639-2 code into mdhd's
// 15-bit format.
func packMP4Lang(code string) string {
	if len(code) != 3 {
		return "\x00\x00"
	}
	v := uint16(code[0]-0x60)<<10 | uint16(code[1]-0x60)<<5 | uint16(code[2]-0x60)
	return string(binary.BigEndian.AppendUint16(nil, v))
}

// ebmlVintBytes encodes a small unsigned integer as an EBML VINT.
func ebmlVintBytes(v uint64) []byte {
	switch {
	case v < 0x7F:
		return []byte{byte(v) | 0x80}
	case v < 0x3FFF:
		return []byte{byte(v>>8) | 0x40, byte(v)}
	default:
		b := binary.BigEndian.AppendUint32(nil, uint32(v))
		b[0] |= 0x10
		return b
	}
}

// mkvBlockPayload builds the binary body of an MKV Block or SimpleBlock.
func mkvBlockPayload(trackNum uint64, relTime int16, flags byte, payload []byte) string {
	var b bytes.Buffer
	b.Write(ebmlVintBytes(trackNum))
	b.Write(binary.BigEndian.AppendUint16(nil, uint16(relTime)))
	b.WriteByte(flags)
	b.Write(payload)
	return b.String()
}

// mkvBlockGroup builds a BlockGroup carrying one Block and an optional
// BlockDuration (omitted when dur == 0).
func mkvBlockGroup(trackNum uint64, relTime int16, dur uint64, payload []byte) string {
	parts := []string{ebml(0xA1, mkvBlockPayload(trackNum, relTime, 0, payload))}
	if dur > 0 {
		parts = append(parts, ebmlUint(0x9B, dur))
	}
	return ebml(0xA0, parts...)
}

// mkvSimpleBlock builds a SimpleBlock element.
func mkvSimpleBlock(trackNum uint64, relTime int16, payload []byte) string {
	return ebml(0xA3, mkvBlockPayload(trackNum, relTime, 0, payload))
}

// mkvCluster builds a Cluster with timestamp ts and blocks.
func mkvCluster(ts uint64, blocks ...string) string {
	parts := append([]string{ebmlUint(0xE7, ts)}, blocks...)
	return ebml(0x1F43B675, parts...)
}

// mkvTrackEntry builds one TrackEntry element.
func mkvTrackEntry(trackNum, trackType uint64, codecID string, extra ...string) string {
	parts := append([]string{
		ebmlUint(0xD7, trackNum),
		ebmlUint(0x83, trackType),
		ebml(0x86, codecID),
	}, extra...)
	return ebml(0xAE, parts...)
}

// zlibCompress compresses raw with zlib.
func zlibCompress(t *testing.T, raw []byte) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zlib.NewWriter(&buf)
	if _, err := zw.Write(raw); err != nil {
		t.Fatal(err)
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// mkvMultiTrackFixture builds a Matroska file with a video track plus
// multiple subtitle tracks (SRT, ASS, WebVTT, PGS, VobSub) and timed blocks.
func mkvMultiTrackFixture() string {
	tracks := ebml(0x1654AE6B,
		// Track 1: video (skipped)
		mkvTrackEntry(1, 0x01, "V_MPEG4/ISO/AVC"),
		// Track 2: English SRT (omits Language to exercise spec default "eng",
		// omits FlagDefault to exercise spec default true)
		mkvTrackEntry(2, 0x11, "S_TEXT/UTF8"),
		// Track 3: French ASS, forced, titled "Commentary", non-default
		mkvTrackEntry(3, 0x11, "S_TEXT/ASS",
			ebml(0x22B59C, "fre"),
			ebml(0x536E, "Commentary"),
			ebmlUint(0x88, 0),
			ebmlUint(0x55AA, 1),
			ebml(0x63A2, "[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n"),
		),
		// Track 4: Latin American Spanish WebVTT, hearing impaired, BCP-47
		mkvTrackEntry(4, 0x11, "S_TEXT/WEBVTT",
			ebml(0x22B59C, "spa"),
			ebml(0x22B59D, "es-419"),
			ebmlUint(0x88, 0),
			ebmlUint(0x55AB, 1),
		),
		// Track 5: Japanese PGS (image-based -> unavailable)
		mkvTrackEntry(5, 0x11, "S_HDMV/PGS",
			ebml(0x22B59C, "jpn"),
			ebmlUint(0x88, 0),
		),
		// Track 6: Undetermined VobSub (image-based -> unavailable)
		mkvTrackEntry(6, 0x11, "S_VOBSUB",
			ebml(0x22B59C, "und"),
			ebmlUint(0x88, 0),
		),
	)
	info := ebml(0x1549A966, ebmlUint(0x2AD7B1, 1_000_000))
	clusters := mkvCluster(1000,
		mkvSimpleBlock(1, 0, []byte("fake video frame bytes")),
		mkvBlockGroup(2, 500, 2500, []byte("Hello there.\r\nSecond line.")),
		mkvBlockGroup(3, 1000, 3000, []byte(`0,0,Default,,0,0,0,,{\an8}Bonjour,\Nmon\hami!`)),
		mkvBlockGroup(3, 4000, 1000, []byte(`1,0,Sign,,0,0,0,,{\p1}m 0 0 l 100 0 100 100{\p0}`)),
		mkvBlockGroup(4, 2000, 1500, []byte("Hola --> mundo")),
	) + mkvCluster(10_000,
		mkvSimpleBlock(2, 250, []byte("Simple block line")),
	)
	return mkvHeader + ebml(0x18538067, info, tracks, clusters)
}

// mkvTracksAfterClusters places Info and Tracks after clusters, pointed to by
// SeekHead.
func mkvTracksAfterClusters() string {
	info := ebml(0x1549A966, ebmlUint(0x2AD7B1, 1_000_000))
	tracks := ebml(0x1654AE6B,
		mkvTrackEntry(2, 0x11, "S_TEXT/UTF8", ebml(0x22B59C, "deu"), ebml(0x536E, "Deutsch")),
	)
	clusters := mkvCluster(0, mkvBlockGroup(2, 2000, 3000, []byte("Hallo Welt")))
	seekHead := func(infoPos, tracksPos uint64) string {
		return ebml(0x114D9B74,
			ebml(0x4DBB, ebml(0x53AB, "\x15\x49\xA9\x66"), ebmlUint(0x53AC, infoPos)),
			ebml(0x4DBB, ebml(0x53AB, "\x16\x54\xAE\x6B"), ebmlUint(0x53AC, tracksPos)),
		)
	}
	shLen := uint64(len(seekHead(0, 0)))
	infoPos := shLen + uint64(len(clusters))
	tracksPos := infoPos + uint64(len(info))
	return mkvHeader + ebml(0x18538067, seekHead(infoPos, tracksPos), clusters, info, tracks)
}

// mp4SubSpec describes one subtitle track to put into an MP4 fixture.
type mp4SubSpec struct {
	id           uint32
	handler      string // "sbtl", "subt", "text", "subp"
	handlerName  string
	udtaName     string
	entryCodec   string // "tx3g", "text", "wvtt", "mp4s"
	forced       bool
	lang3        string
	elng         string
	timescale    uint32
	editOffsetMs uint32
	samples      []mp4SubSample
}

type mp4SubSample struct {
	dur  uint32
	data string
}

// mp4WithSubtitles builds an MP4 containing a video track, an optional
// QuickTime chapter track (which must be excluded from subtitles), and any
// number of subtitle tracks.
func mp4WithSubtitles(includeChapterTrack bool, subs ...mp4SubSpec) string {
	ftyp := box("ftyp", "isom\x00\x00\x00\x00isom")
	var mdatBody strings.Builder
	baseOff := len(ftyp) + 8

	tkhd := func(id uint32) string { return fullBox("tkhd", u32(0)+u32(0)+u32(id)+strings.Repeat("\x00", 68)) }

	var traks []string
	videoChildren := []string{tkhd(1)}
	if includeChapterTrack {
		videoChildren = append(videoChildren, box("tref", box("chap", u32(99))))
	}
	traks = append(traks, box("trak", videoChildren...))

	if includeChapterTrack {
		chapOff := uint32(baseOff + mdatBody.Len())
		chapSample := textSample("Chapter 1")
		mdatBody.WriteString(chapSample)
		chapStbl := box("stbl",
			fullBox("stsd", u32(1)+box("text", strings.Repeat("\x00", 8))),
			fullBox("stts", u32(1)+u32(1)+u32(60_000)),
			fullBox("stsz", u32(0)+u32(1)+u32(uint32(len(chapSample)))),
			fullBox("stsc", u32(1)+u32(1)+u32(1)+u32(1)),
			fullBox("stco", u32(1)+u32(chapOff)),
		)
		traks = append(traks, box("trak", tkhd(99), box("mdia",
			fullBox("mdhd", u32(0)+u32(0)+u32(1000)+u32(0)+packMP4Lang("eng")+"\x00\x00"),
			fullBox("hdlr", u32(0)+"text"+strings.Repeat("\x00", 12)),
			box("minf", chapStbl),
		)))
	}

	for _, s := range subs {
		chunkOff := uint32(baseOff + mdatBody.Len())
		var sttsEntries, stszSizes strings.Builder
		for _, sample := range s.samples {
			mdatBody.WriteString(sample.data)
			sttsEntries.WriteString(u32(1) + u32(sample.dur))
			stszSizes.WriteString(u32(uint32(len(sample.data))))
		}
		var entryBody string
		if s.entryCodec == "tx3g" {
			flags := uint32(0)
			if s.forced {
				flags = 0x40000000
			}
			entryBody = strings.Repeat("\x00", 8) + u32(flags)
		} else {
			entryBody = strings.Repeat("\x00", 8)
		}
		stscBody := u32(0)
		stcoBody := u32(0)
		if len(s.samples) > 0 {
			stscBody = u32(1) + u32(1) + u32(uint32(len(s.samples))) + u32(1)
			stcoBody = u32(1) + u32(chunkOff)
		}
		stbl := box("stbl",
			fullBox("stsd", u32(1)+box(s.entryCodec, entryBody)),
			fullBox("stts", u32(uint32(len(s.samples)))+sttsEntries.String()),
			fullBox("stsz", u32(0)+u32(uint32(len(s.samples)))+stszSizes.String()),
			fullBox("stsc", stscBody),
			fullBox("stco", stcoBody),
		)
		scale := s.timescale
		if scale == 0 {
			scale = 1000
		}
		mdiaChildren := []string{
			fullBox("mdhd", u32(0)+u32(0)+u32(scale)+u32(0)+packMP4Lang(s.lang3)+"\x00\x00"),
			fullBox("hdlr", u32(0)+s.handler+strings.Repeat("\x00", 12)+s.handlerName+"\x00"),
			box("minf", stbl),
		}
		if s.elng != "" {
			mdiaChildren = append(mdiaChildren, fullBox("elng", s.elng+"\x00"))
		}
		trakChildren := []string{tkhd(s.id), box("mdia", mdiaChildren...)}
		if s.udtaName != "" {
			trakChildren = append(trakChildren, box("udta", box("name", s.udtaName)))
		}
		if s.editOffsetMs > 0 {
			// Empty edit: segment_duration = editOffsetMs (movie timescale 1000), media_time = -1, rate = 1.0
			elstEntry := u32(s.editOffsetMs) + "\xff\xff\xff\xff" + u32(0x00010000)
			trakChildren = append(trakChildren, box("edts", fullBox("elst", u32(1)+elstEntry)))
		}
		traks = append(traks, box("trak", trakChildren...))
	}

	mvhd := fullBox("mvhd", u32(0)+u32(0)+u32(1000)+u32(60_000)+strings.Repeat("\x00", 80))
	moovChildren := append([]string{mvhd}, traks...)
	return ftyp + box("mdat", mdatBody.String()) + box("moov", moovChildren...)
}

func TestListEmbeddedSubtitles_MKV(t *testing.T) {
	body := mkvMultiTrackFixture()
	tracks, err := playback.ContainerSubtitles{}.ListEmbeddedSubtitles(strings.NewReader(body), int64(len(body)))
	if err != nil {
		t.Fatalf("ListEmbeddedSubtitles = %v", err)
	}
	want := []playback.EmbeddedSubtitle{
		{Track: 1, Language: "en", Codec: "srt", Default: true},
		{Track: 2, Language: "fr", Label: "Commentary", Codec: "ass", Forced: true},
		{Track: 3, Language: "es-419", Codec: "webvtt", HearingImpaired: true},
		{Track: 4, Language: "ja", Codec: "pgs", Unavailable: true},
		{Track: 5, Language: "", Codec: "vobsub", Unavailable: true},
	}
	if len(tracks) != len(want) {
		t.Fatalf("got %d tracks %+v, want %d", len(tracks), tracks, len(want))
	}
	for i := range want {
		if tracks[i] != want[i] {
			t.Errorf("track[%d] = %+v, want %+v", i, tracks[i], want[i])
		}
	}

	// Tracks placed after clusters are found through SeekHead.
	atEnd := mkvTracksAfterClusters()
	tracks, err = playback.ContainerSubtitles{}.ListEmbeddedSubtitles(strings.NewReader(atEnd), int64(len(atEnd)))
	if err != nil || len(tracks) != 1 || tracks[0].Language != "de" || tracks[0].Label != "Deutsch" {
		t.Fatalf("tracks after clusters = %+v, %v", tracks, err)
	}
}

func TestListEmbeddedSubtitles_MP4(t *testing.T) {
	body := mp4WithSubtitles(true,
		mp4SubSpec{
			id:          2,
			handler:     "sbtl",
			handlerName: "SubtitleHandler",
			udtaName:    "Director Notes",
			entryCodec:  "tx3g",
			forced:      true,
			lang3:       "eng",
		},
		mp4SubSpec{
			id:          3,
			handler:     "text",
			handlerName: "SubtitleHandler",
			entryCodec:  "wvtt",
			lang3:       "por",
			elng:        "pt-BR",
		},
		mp4SubSpec{
			id:         4,
			handler:    "subp",
			entryCodec: "mp4s",
			lang3:      "jpn",
		},
	)
	tracks, err := playback.ContainerSubtitles{}.ListEmbeddedSubtitles(strings.NewReader(body), int64(len(body)))
	if err != nil {
		t.Fatalf("ListEmbeddedSubtitles = %v", err)
	}
	want := []playback.EmbeddedSubtitle{
		{Track: 1, Language: "en", Label: "Director Notes", Codec: "mov_text", Forced: true},
		{Track: 2, Language: "pt-br", Codec: "webvtt"},
		{Track: 3, Language: "ja", Codec: "vobsub", Unavailable: true},
	}
	if len(tracks) != len(want) {
		t.Fatalf("got %d tracks %+v, want %d (chapter track must be excluded)", len(tracks), tracks, len(want))
	}
	for i := range want {
		if tracks[i] != want[i] {
			t.Errorf("track[%d] = %+v, want %+v", i, tracks[i], want[i])
		}
	}
}

func TestListEmbeddedSubtitles_NonContainerAndEmpty(t *testing.T) {
	for name, body := range map[string]string{
		"empty":         "",
		"not container": "not really a video",
		"mkv no tracks": mkvWithChapters(""),
		"mp4 no subs":   mp4WithSubtitles(true),
	} {
		tracks, err := playback.ContainerSubtitles{}.ListEmbeddedSubtitles(strings.NewReader(body), int64(len(body)))
		if err != nil || len(tracks) != 0 {
			t.Errorf("%s: got %+v, %v; want empty list", name, tracks, err)
		}
	}
}

func TestWriteEmbeddedSubtitle_MKV(t *testing.T) {
	ctx := context.Background()
	body := mkvMultiTrackFixture()
	extract := func(track int) (string, error) {
		var buf bytes.Buffer
		err := playback.ContainerSubtitles{}.WriteEmbeddedSubtitle(ctx, &buf, strings.NewReader(body), int64(len(body)), track)
		return buf.String(), err
	}

	// Track 1: SRT (BlockGroup + SimpleBlock fallback duration)
	got, err := extract(1)
	if err != nil {
		t.Fatalf("extract track 1: %v", err)
	}
	want1 := "WEBVTT\n\n" +
		"00:00:01.500 --> 00:00:04.000\nHello there.\nSecond line.\n\n" +
		"00:00:10.250 --> 00:00:13.250\nSimple block line\n\n"
	if got != want1 {
		t.Errorf("track 1 WebVTT =\n%q\nwant:\n%q", got, want1)
	}

	// Track 2: ASS (override tags stripped, \N -> newline, \h -> space, drawing cue skipped)
	got, err = extract(2)
	if err != nil {
		t.Fatalf("extract track 2: %v", err)
	}
	want2 := "WEBVTT\n\n" +
		"00:00:02.000 --> 00:00:05.000\nBonjour,\nmon ami!\n\n"
	if got != want2 {
		t.Errorf("track 2 WebVTT =\n%q\nwant:\n%q", got, want2)
	}

	// Track 3: WebVTT (inline --> escaped)
	got, err = extract(3)
	if err != nil {
		t.Fatalf("extract track 3: %v", err)
	}
	want3 := "WEBVTT\n\n" +
		"00:00:03.000 --> 00:00:04.500\nHola --&gt; mundo\n\n"
	if got != want3 {
		t.Errorf("track 3 WebVTT =\n%q\nwant:\n%q", got, want3)
	}

	// Track 4 (PGS) and Track 5 (VobSub) are unavailable.
	for _, track := range []int{4, 5} {
		if _, err := extract(track); !errors.Is(err, playback.ErrTrackUnavailable) {
			t.Errorf("extract unavailable track %d = %v, want ErrTrackUnavailable", track, err)
		}
	}

	// Out-of-range tracks are ErrTrackNotFound.
	for _, track := range []int{0, 6, 99} {
		if _, err := extract(track); !errors.Is(err, playback.ErrTrackNotFound) {
			t.Errorf("extract missing track %d = %v, want ErrTrackNotFound", track, err)
		}
	}

	// Tracks at end (via SeekHead).
	atEnd := mkvTracksAfterClusters()
	var buf bytes.Buffer
	var reader playback.ContainerSubtitles
	if err := reader.WriteEmbeddedSubtitle(ctx, &buf, strings.NewReader(atEnd), int64(len(atEnd)), 1); err != nil {
		t.Fatalf("extract tracks-at-end: %v", err)
	}
	if !strings.Contains(buf.String(), "00:00:02.000 --> 00:00:05.000\nHallo Welt") {
		t.Errorf("tracks-at-end output = %q", buf.String())
	}
}

func TestWriteEmbeddedSubtitle_MKVCompression(t *testing.T) {
	ctx := context.Background()
	zlibEnc := ebml(0x6D80, ebml(0x6240, ebml(0x5034, ebmlUint(0x4254, 0))))
	stripEnc := ebml(0x6D80, ebml(0x6240, ebml(0x5034, ebmlUint(0x4254, 3), ebml(0x4255, "Hello "))))
	tracks := ebml(0x1654AE6B,
		mkvTrackEntry(1, 0x11, "S_TEXT/UTF8", ebml(0x22B59C, "eng"), zlibEnc),
		mkvTrackEntry(2, 0x11, "S_TEXT/UTF8", ebml(0x22B59C, "eng"), stripEnc),
	)
	clusters := mkvCluster(0,
		mkvBlockGroup(1, 1000, 2000, zlibCompress(t, []byte("Compressed line"))),
		mkvBlockGroup(2, 3000, 2000, []byte("world")),
	)
	body := mkvHeader + ebml(0x18538067, tracks, clusters)

	var reader playback.ContainerSubtitles
	var zBuf bytes.Buffer
	if err := reader.WriteEmbeddedSubtitle(ctx, &zBuf, strings.NewReader(body), int64(len(body)), 1); err != nil {
		t.Fatalf("zlib track: %v", err)
	}
	if !strings.Contains(zBuf.String(), "00:00:01.000 --> 00:00:03.000\nCompressed line") {
		t.Errorf("zlib WebVTT = %q", zBuf.String())
	}

	var sBuf bytes.Buffer
	if err := reader.WriteEmbeddedSubtitle(ctx, &sBuf, strings.NewReader(body), int64(len(body)), 2); err != nil {
		t.Fatalf("header-stripped track: %v", err)
	}
	if !strings.Contains(sBuf.String(), "00:00:03.000 --> 00:00:05.000\nHello world") {
		t.Errorf("header-stripped WebVTT = %q", sBuf.String())
	}
}

func TestWriteEmbeddedSubtitle_MP4(t *testing.T) {
	ctx := context.Background()
	body := mp4WithSubtitles(true,
		mp4SubSpec{
			id:           2,
			handler:      "sbtl",
			entryCodec:   "tx3g",
			lang3:        "eng",
			timescale:    1000,
			editOffsetMs: 500,
			samples: []mp4SubSample{
				{dur: 1000, data: "\x00\x00"}, // empty clearing sample
				{dur: 2000, data: textSample("First line")},
				{dur: 500, data: "\x00\x00"},
				{dur: 1500, data: textSample("\xfe\xff\x00H\x00i")}, // UTF-16BE
			},
		},
		mp4SubSpec{
			id:         3,
			handler:    "text",
			entryCodec: "wvtt",
			lang3:      "fra",
			timescale:  1000,
			samples: []mp4SubSample{
				{dur: 2000, data: box("vtte")},
				{dur: 3000, data: box("vttc", box("payl", "Ligne WebVTT"))},
			},
		},
		mp4SubSpec{
			id:         4,
			handler:    "subp",
			entryCodec: "mp4s",
			lang3:      "jpn",
		},
	)

	var reader playback.ContainerSubtitles
	var buf1 bytes.Buffer
	if err := reader.WriteEmbeddedSubtitle(ctx, &buf1, strings.NewReader(body), int64(len(body)), 1); err != nil {
		t.Fatalf("mp4 tx3g: %v", err)
	}
	want1 := "WEBVTT\n\n" +
		"00:00:01.500 --> 00:00:03.500\nFirst line\n\n" +
		"00:00:04.000 --> 00:00:05.500\nHi\n\n"
	if buf1.String() != want1 {
		t.Errorf("mp4 tx3g WebVTT =\n%q\nwant:\n%q", buf1.String(), want1)
	}

	var buf2 bytes.Buffer
	if err := reader.WriteEmbeddedSubtitle(ctx, &buf2, strings.NewReader(body), int64(len(body)), 2); err != nil {
		t.Fatalf("mp4 wvtt: %v", err)
	}
	want2 := "WEBVTT\n\n" +
		"00:00:02.000 --> 00:00:05.000\nLigne WebVTT\n\n"
	if buf2.String() != want2 {
		t.Errorf("mp4 wvtt WebVTT =\n%q\nwant:\n%q", buf2.String(), want2)
	}

	if err := reader.WriteEmbeddedSubtitle(ctx, io.Discard, strings.NewReader(body), int64(len(body)), 3); !errors.Is(err, playback.ErrTrackUnavailable) {
		t.Errorf("mp4 vobsub = %v, want ErrTrackUnavailable", err)
	}
	if err := reader.WriteEmbeddedSubtitle(ctx, io.Discard, strings.NewReader(body), int64(len(body)), 4); !errors.Is(err, playback.ErrTrackNotFound) {
		t.Errorf("mp4 out of range = %v, want ErrTrackNotFound", err)
	}
}

func TestEmbeddedSubtitles_HugeFileCostsLittle(t *testing.T) {
	// 4 GiB stand-in MP4: listing subtitles reads only headers + moov.
	tkhd := fullBox("tkhd", u32(0)+u32(0)+u32(2)+strings.Repeat("\x00", 68))
	stbl := box("stbl", fullBox("stsd", u32(1)+box("tx3g", strings.Repeat("\x00", 12))))
	trak := box("trak", tkhd, box("mdia",
		fullBox("mdhd", u32(0)+u32(0)+u32(1000)+u32(0)+packMP4Lang("eng")+"\x00\x00"),
		fullBox("hdlr", u32(0)+"sbtl"+strings.Repeat("\x00", 12)),
		box("minf", stbl),
	))
	f := newHugeFile(box("moov", trak))
	tracks, err := playback.ContainerSubtitles{}.ListEmbeddedSubtitles(f, f.size)
	if err != nil || len(tracks) != 1 || tracks[0].Language != "en" {
		t.Fatalf("4 GiB MP4 ListEmbeddedSubtitles = %+v, %v", tracks, err)
	}
	if f.read > 2<<10 {
		t.Errorf("read %d bytes of a 4 GiB MP4, want under 2 KiB", f.read)
	}

	// MKV with a 2 MiB video frame: extracting track 1 skips the video frame payload.
	bigVideo := make([]byte, 2<<20)
	tracksEl := ebml(0x1654AE6B,
		mkvTrackEntry(1, 0x01, "V_MPEG4/ISO/AVC"),
		mkvTrackEntry(2, 0x11, "S_TEXT/UTF8", ebml(0x22B59C, "eng")),
	)
	cluster := mkvCluster(0,
		mkvSimpleBlock(1, 0, bigVideo),
		mkvBlockGroup(2, 1000, 2000, []byte("After big frame")),
	)
	mkv := mkvHeader + ebml(0x18538067, tracksEl, cluster)
	cr := &countingReader{src: strings.NewReader(mkv)}
	var reader playback.ContainerSubtitles
	var out bytes.Buffer
	if err := reader.WriteEmbeddedSubtitle(context.Background(), &out, cr, int64(len(mkv)), 1); err != nil {
		t.Fatalf("MKV extract with big video frame: %v", err)
	}
	if !strings.Contains(out.String(), "After big frame") {
		t.Fatalf("missing cue in output: %q", out.String())
	}
	if cr.read > 4<<10 {
		t.Errorf("read %d bytes skipping 2 MiB video frame, want under 4 KiB", cr.read)
	}
}

// TestEmbeddedSubtitles_Truncated cuts MP4 and MKV fixtures at every length:
// neither listing nor extraction may panic, and every failure is bounded.
func TestEmbeddedSubtitles_Truncated(t *testing.T) {
	ctx := context.Background()
	mp4Body := mp4WithSubtitles(false, mp4SubSpec{
		id: 2, handler: "sbtl", entryCodec: "tx3g", lang3: "eng",
		samples: []mp4SubSample{{dur: 1000, data: textSample("Hi")}},
	})
	mkvBody := mkvTracksAfterClusters()
	for _, body := range []string{mp4Body, mkvBody} {
		for n := range len(body) {
			cut := body[:n]
			for _, size := range []int64{int64(len(cut)), int64(len(body))} {
				_, err := playback.ContainerSubtitles{}.ListEmbeddedSubtitles(strings.NewReader(cut), size)
				if err != nil && !errors.Is(err, playback.ErrInvalidSubtitles) {
					t.Fatalf("list cut at %d (size %d): %v, want ErrInvalidSubtitles", n, size, err)
				}
				err = playback.ContainerSubtitles{}.WriteEmbeddedSubtitle(ctx, io.Discard, strings.NewReader(cut), size, 1)
				if err != nil && !errors.Is(err, playback.ErrInvalidSubtitles) && !errors.Is(err, playback.ErrTrackNotFound) {
					t.Fatalf("extract cut at %d (size %d): %v", n, size, err)
				}
			}
		}
	}
}

func TestEmbeddedSubtitles_RefusesHostileFiles(t *testing.T) {
	// Zlib bomb: 256 KiB of zeros compressed into one small subtitle block.
	zlibBomb := zlibCompress(t, make([]byte, 256<<10))
	zlibEnc := ebml(0x6D80, ebml(0x6240, ebml(0x5034, ebmlUint(0x4254, 0))))
	bombMKV := mkvHeader + ebml(0x18538067,
		ebml(0x1654AE6B, mkvTrackEntry(1, 0x11, "S_TEXT/UTF8", zlibEnc)),
		mkvCluster(0, mkvBlockGroup(1, 0, 1000, zlibBomb)),
	)
	var reader playback.ContainerSubtitles
	if err := reader.WriteEmbeddedSubtitle(context.Background(), io.Discard, strings.NewReader(bombMKV), int64(len(bombMKV)), 1); !errors.Is(err, playback.ErrInvalidSubtitles) {
		t.Errorf("zlib bomb = %v, want ErrInvalidSubtitles", err)
	}

	// Hostile listing fixtures.
	var manyEntries []string
	for i := range 513 {
		manyEntries = append(manyEntries, mkvTrackEntry(uint64(i+1), 0x01, "V_MPEG4/ISO/AVC"))
	}
	for name, body := range map[string]string{
		"mp4 box past parent":   box("ftyp", "isom") + "\x7f\xff\xff\xffmoov",
		"mkv tracks over 2 MiB": mkvHeader + ebml(0x18538067, ebml(0x1654AE6B, ebml(0xEC, strings.Repeat("\x00", 2<<20)))),
		"mkv too many tracks":   mkvHeader + ebml(0x18538067, ebml(0x1654AE6B, manyEntries...)),
		"mkv seek past segment": mkvHeader + ebml(0x18538067, ebml(0x114D9B74, ebml(0x4DBB, ebml(0x53AB, "\x16\x54\xAE\x6B"), ebmlUint(0x53AC, 1<<40)))),
		"mkv bad element id":    mkvHeader + ebml(0x18538067, "\x00\x00\x00"),
		"mp4 zero timescale":    mp4WithSubtitles(false, mp4SubSpec{id: 2, handler: "sbtl", entryCodec: "tx3g", lang3: "eng"}),
	} {
		if name == "mp4 zero timescale" {
			// Corrupt mdhd timescale 1000 -> 0.
			body = strings.Replace(body, "mdhd\x00\x00\x00\x00"+u32(0)+u32(0)+u32(1000), "mdhd\x00\x00\x00\x00"+u32(0)+u32(0)+u32(0), 1)
		}
		tracks, err := playback.ContainerSubtitles{}.ListEmbeddedSubtitles(strings.NewReader(body), int64(len(body)))
		if !errors.Is(err, playback.ErrInvalidSubtitles) {
			t.Errorf("%s: ListEmbeddedSubtitles = %+v, %v, want ErrInvalidSubtitles", name, tracks, err)
		}
	}
}

// FuzzEmbeddedSubtitles feeds arbitrary bytes to both ListEmbeddedSubtitles
// and WriteEmbeddedSubtitle: neither may panic, reads and output stay within
// hard bounds, and failures return only sentinel errors.
func FuzzEmbeddedSubtitles(f *testing.F) {
	for _, seed := range []string{
		mkvMultiTrackFixture(),
		mkvTracksAfterClusters(),
		mp4WithSubtitles(true,
			mp4SubSpec{id: 2, handler: "sbtl", entryCodec: "tx3g", lang3: "eng", samples: []mp4SubSample{{dur: 1000, data: textSample("Hi")}}},
			mp4SubSpec{id: 3, handler: "text", entryCodec: "wvtt", lang3: "fra", samples: []mp4SubSample{{dur: 1000, data: box("vttc", box("payl", "Yo"))}}},
		),
		"", "\x1a\x45\xdf\xa3", "\x00\x00\x00\x08ftyp",
	} {
		f.Add([]byte(seed))
	}
	f.Fuzz(func(t *testing.T, body []byte) {
		r1 := &countingReader{src: strings.NewReader(string(body))}
		tracks, err := playback.ContainerSubtitles{}.ListEmbeddedSubtitles(r1, int64(len(body)))
		if r1.read > 4<<20 {
			t.Fatalf("ListEmbeddedSubtitles read %d bytes", r1.read)
		}
		if err != nil {
			if !errors.Is(err, playback.ErrInvalidSubtitles) {
				t.Fatalf("ListEmbeddedSubtitles = %v, want ErrInvalidSubtitles", err)
			}
			return
		}
		if len(tracks) > 128 {
			t.Fatalf("ListEmbeddedSubtitles gave %d tracks", len(tracks))
		}
		r2 := &countingReader{src: strings.NewReader(string(body))}
		var out bytes.Buffer
		err = playback.ContainerSubtitles{}.WriteEmbeddedSubtitle(context.Background(), &out, r2, int64(len(body)), 1)
		if out.Len() > 8<<20 {
			t.Fatalf("WriteEmbeddedSubtitle wrote %d bytes", out.Len())
		}
		if err != nil &&
			!errors.Is(err, playback.ErrInvalidSubtitles) &&
			!errors.Is(err, playback.ErrTrackNotFound) &&
			!errors.Is(err, playback.ErrTrackUnavailable) {
			t.Fatalf("WriteEmbeddedSubtitle = %v, unexpected error", err)
		}
	})
}
