// cspell:ignore chpl ebml hdlr ilst mdhd mdia minf mvhd sbtl stbl stco stsc stsd stsz stts tkhd tmcd trak udta vint

package videos_test

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"testing"

	"github.com/autobutler-org/quark/internal/playback"
	"github.com/autobutler-org/quark/internal/videos"
	"github.com/autobutler-org/quark/pkg/util/transcodeutil"
)

func testInspectDeps() videos.InspectDeps {
	return videos.InspectDeps{
		ListSubtitles: func(src io.ReaderAt, size int64) ([]transcodeutil.SubtitleTrack, error) {
			subs, err := (playback.ContainerSubtitles{}).ListEmbeddedSubtitles(src, size)
			if err != nil {
				return nil, err
			}
			out := make([]transcodeutil.SubtitleTrack, len(subs))
			for i, s := range subs {
				out[i] = transcodeutil.SubtitleTrack{Language: s.Language, Label: s.Label, Codec: s.Codec}
			}
			return out, nil
		},
		CountChapters: func(src io.ReaderAt, size int64) (int, error) {
			chapters, err := (playback.ContainerChapters{}).ReadEmbeddedChapters(src, size)
			return len(chapters), err
		},
	}
}

func openTestSource(t *testing.T, name string, data []byte) videos.Source {
	t.Helper()
	p := filepath.Join(t.TempDir(), name)
	if err := os.WriteFile(p, data, 0o644); err != nil {
		t.Fatal(err)
	}
	f, err := os.Open(p)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = f.Close() })
	return videos.Source{File: f, Size: int64(len(data)), Name: name}
}

func TestTargetsAndInventory_PlainAndRotatedFixtures(t *testing.T) {
	deps := testInspectDeps()
	for _, fixture := range []string{"h264-aac.mp4", "h264-aac.mkv", "av1-opus.webm", "h264-aac.ts"} {
		data, err := os.ReadFile(filepath.Join("testdata", fixture))
		if err != nil {
			t.Fatal(err)
		}
		targets, inv, err := videos.TargetsAndInventory(openTestSource(t, fixture, data), deps)
		if err != nil {
			t.Fatalf("%s: TargetsAndInventory: %v", fixture, err)
		}
		if len(targets) == 0 {
			t.Fatalf("%s: expected targets", fixture)
		}
		if fixture == "h264-aac.ts" && inv.DetectionAvailable {
			t.Errorf("%s: DetectionAvailable = true, want false for MPEG-TS", fixture)
		}
		for _, target := range targets {
			eval := transcodeutil.Evaluate(transcodeutil.EvaluateParams{Source: inv, Target: string(target)})
			if len(eval.Drops) != 0 || eval.Warning != "" {
				t.Errorf("%s -> %s: unexpected drops %+v", fixture, target, eval)
			}
		}
	}

	rotData, err := os.ReadFile("testdata/rotate-90.mp4")
	if err != nil {
		t.Fatal(err)
	}
	_, rotInv, err := videos.TargetsAndInventory(openTestSource(t, "portrait.mp4", rotData), deps)
	if err != nil {
		t.Fatalf("rotate-90.mp4: %v", err)
	}
	if got := transcodeutil.Evaluate(transcodeutil.EvaluateParams{Source: rotInv, Target: "mov"}); len(got.Drops) != 0 {
		t.Errorf("rotate-90.mp4 -> mov: got drops %+v, want none", got)
	}
	for _, target := range []string{"mkv", "ts"} {
		got := transcodeutil.Evaluate(transcodeutil.EvaluateParams{Source: rotInv, Target: target})
		if got.Warning != "This version won't keep the video rotation." {
			t.Errorf("rotate-90.mp4 -> %s: Warning = %q", target, got.Warning)
		}
	}
}

func TestTargetsAndInventory_SyntheticMP4AndMKVContainers(t *testing.T) {
	deps := testInspectDeps()

	// Synthetic MP4 carrying embedded subtitle, chapter list, timecode track, and user title.
	baseMP4, err := os.ReadFile("testdata/h264-aac.mp4")
	if err != nil {
		t.Fatal(err)
	}
	richMP4 := injectMP4MoovChildren(t, baseMP4,
		buildMP4SubtitleTrak(3, "eng", "English"),
		buildMP4TimecodeTrak(4),
		buildMP4UdtaWithChaptersAndTitle(),
	)
	targets, inv, err := videos.TargetsAndInventory(openTestSource(t, "rich.mp4", richMP4), deps)
	if err != nil {
		t.Fatalf("rich.mp4: %v", err)
	}
	if len(targets) == 0 {
		t.Fatal("rich.mp4: expected writable targets")
	}
	mp4Eval := transcodeutil.Evaluate(transcodeutil.EvaluateParams{Source: inv, Target: "mkv"})
	wantMP4 := "This version won't keep the subtitles, chapters, timecode, and file details."
	if mp4Eval.Warning != wantMP4 {
		t.Errorf("rich.mp4 -> mkv: Warning = %q, want %q", mp4Eval.Warning, wantMP4)
	}
	if mp4Eval.KeptSummary != "It keeps the picture and sound as they are." {
		t.Errorf("rich.mp4 -> mkv: KeptSummary = %q", mp4Eval.KeptSummary)
	}

	// Synthetic MKV carrying embedded subtitle, chapters, and Info/Title.
	baseMKV, err := os.ReadFile("testdata/h264-aac.mkv")
	if err != nil {
		t.Fatal(err)
	}
	richMKV := injectMKVSubtitlesChaptersAndTitle(t, baseMKV)
	mkvTargets, mkvInv, err := videos.TargetsAndInventory(openTestSource(t, "rich.mkv", richMKV), deps)
	if err != nil {
		t.Fatalf("rich.mkv: %v", err)
	}
	if len(mkvTargets) == 0 {
		t.Fatal("rich.mkv: expected writable targets")
	}
	mkvEval := transcodeutil.Evaluate(transcodeutil.EvaluateParams{Source: mkvInv, Target: "mp4"})
	wantMKV := "This version won't keep the subtitles, chapters, and file details."
	if mkvEval.Warning != wantMKV {
		t.Errorf("rich.mkv -> mp4: Warning = %q, want %q", mkvEval.Warning, wantMKV)
	}
}

type formatListPayload struct {
	Formats []struct {
		Format      string                      `json:"format"`
		Label       string                      `json:"label"`
		Drops       []transcodeutil.DroppedItem `json:"drops"`
		Keeps       []string                    `json:"keeps"`
		DropWarning string                      `json:"dropWarning"`
		KeptSummary string                      `json:"keptSummary"`
	} `json:"formats"`
}

func fetchFormats(t *testing.T, h harness, query string) formatListPayload {
	t.Helper()
	w := h.get("/api/v1/videos/transcode/formats" + query)
	if w.Code != http.StatusOK {
		t.Fatalf("GET /videos/transcode/formats%s = %d: %s", query, w.Code, w.Body.String())
	}
	var payload formatListPayload
	if err := json.Unmarshal(w.Body.Bytes(), &payload); err != nil {
		t.Fatalf("decode formats response: %v", err)
	}
	return payload
}

func TestListTranscodeFormats_PlainFixturesHaveNoDrops(t *testing.T) {
	h := newHarness(t)
	for _, fixture := range []string{"h264-aac.mp4", "h264-aac.mkv", "av1-opus.webm", "h264-aac.ts"} {
		copyFixture(t, filepath.Join("testdata", fixture), filepath.Join(h.filesDir, fixture))
		payload := fetchFormats(t, h, "?relPath="+fixture+"&serial="+testSerial)
		if len(payload.Formats) == 0 {
			t.Fatalf("%s: expected writable formats, got none", fixture)
		}
		for _, f := range payload.Formats {
			if len(f.Drops) != 0 || f.DropWarning != "" || f.KeptSummary != "" {
				t.Errorf("%s -> %s: unexpected drop warning %+v", fixture, f.Format, f)
			}
		}
	}
}

func TestListTranscodeFormats_RotatedMP4WarnsOnlyWhereRotationDrops(t *testing.T) {
	h := newHarness(t)
	copyFixture(t, "testdata/rotate-90.mp4", filepath.Join(h.filesDir, "portrait.mp4"))

	payload := fetchFormats(t, h, "?relPath=portrait.mp4&serial="+testSerial)
	byFormat := make(map[string]struct {
		drops       []transcodeutil.DroppedItem
		dropWarning string
		keptSummary string
	}, len(payload.Formats))
	for _, f := range payload.Formats {
		byFormat[f.Format] = struct {
			drops       []transcodeutil.DroppedItem
			dropWarning string
			keptSummary string
		}{f.Drops, f.DropWarning, f.KeptSummary}
	}

	// MOV keeps display-matrix rotation.
	if mov, ok := byFormat["mov"]; !ok {
		t.Fatal("expected mov in formats for rotate-90.mp4")
	} else if len(mov.drops) != 0 || mov.dropWarning != "" {
		t.Errorf("rotate-90.mp4 -> mov: got drops=%+v warning=%q, want none", mov.drops, mov.dropWarning)
	}

	// MKV and TS drop display-matrix rotation.
	for _, target := range []string{"mkv", "ts"} {
		entry, ok := byFormat[target]
		if !ok {
			t.Fatalf("expected %s in formats for rotate-90.mp4", target)
		}
		if entry.dropWarning != "This version won't keep the video rotation." {
			t.Errorf("rotate-90.mp4 -> %s: dropWarning = %q", target, entry.dropWarning)
		}
		if entry.keptSummary != "It keeps the picture and sound as they are." {
			t.Errorf("rotate-90.mp4 -> %s: keptSummary = %q", target, entry.keptSummary)
		}
		if len(entry.drops) != 1 || entry.drops[0].Kind != transcodeutil.DropRotation {
			t.Errorf("rotate-90.mp4 -> %s: drops = %+v", target, entry.drops)
		}
	}
}

func TestListTranscodeFormats_MP4WithSubtitlesChaptersTimecodeAndMetadata(t *testing.T) {
	h := newHarness(t)
	base, err := os.ReadFile("testdata/h264-aac.mp4")
	if err != nil {
		t.Fatal(err)
	}
	patched := injectMP4MoovChildren(t, base,
		buildMP4SubtitleTrak(3, "eng", "English"),
		buildMP4TimecodeTrak(4),
		buildMP4UdtaWithChaptersAndTitle(),
	)
	dst := filepath.Join(h.filesDir, "rich.mp4")
	if err := os.WriteFile(dst, patched, 0o644); err != nil {
		t.Fatal(err)
	}

	payload := fetchFormats(t, h, "?relPath=rich.mp4&serial="+testSerial)
	if len(payload.Formats) == 0 {
		t.Fatal("expected writable formats for rich.mp4")
	}
	for _, f := range payload.Formats {
		want := "This version won't keep the subtitles, chapters, timecode, and file details."
		if f.DropWarning != want {
			t.Errorf("rich.mp4 -> %s: dropWarning = %q, want %q", f.Format, f.DropWarning, want)
		}
		if f.KeptSummary != "It keeps the picture and sound as they are." {
			t.Errorf("rich.mp4 -> %s: keptSummary = %q", f.Format, f.KeptSummary)
		}
		if len(f.Drops) != 4 {
			t.Fatalf("rich.mp4 -> %s: got %d drops (%+v), want 4", f.Format, len(f.Drops), f.Drops)
		}
		if f.Drops[0].Kind != transcodeutil.DropSubtitles || f.Drops[0].Count != 1 {
			t.Errorf("rich.mp4 -> %s: drop[0] = %+v", f.Format, f.Drops[0])
		}
		if f.Drops[1].Kind != transcodeutil.DropChapters || f.Drops[1].Count != 2 {
			t.Errorf("rich.mp4 -> %s: drop[1] = %+v", f.Format, f.Drops[1])
		}
		if f.Drops[2].Kind != transcodeutil.DropTimecode || f.Drops[2].Count != 1 {
			t.Errorf("rich.mp4 -> %s: drop[2] = %+v", f.Format, f.Drops[2])
		}
		if f.Drops[3].Kind != transcodeutil.DropMetadata {
			t.Errorf("rich.mp4 -> %s: drop[3] = %+v", f.Format, f.Drops[3])
		}
	}
}

func TestListTranscodeFormats_WithoutRelPathOmitsDrops(t *testing.T) {
	h := newHarness(t)
	payload := fetchFormats(t, h, "")
	if len(payload.Formats) == 0 {
		t.Fatal("expected formats without relPath")
	}
	for _, f := range payload.Formats {
		if len(f.Drops) != 0 || f.DropWarning != "" || f.KeptSummary != "" {
			t.Errorf("without relPath, format %s unexpectedly has drops: %+v", f.Format, f)
		}
	}
}

func TestListTranscodeFormats_MKVWithSubtitleChaptersAndTitle(t *testing.T) {
	h := newHarness(t)
	base, err := os.ReadFile("testdata/h264-aac.mkv")
	if err != nil {
		t.Fatal(err)
	}
	patched := injectMKVSubtitlesChaptersAndTitle(t, base)
	dst := filepath.Join(h.filesDir, "rich.mkv")
	if err := os.WriteFile(dst, patched, 0o644); err != nil {
		t.Fatal(err)
	}

	payload := fetchFormats(t, h, "?relPath=rich.mkv&serial="+testSerial)
	if len(payload.Formats) == 0 {
		t.Fatal("expected writable formats for rich.mkv")
	}
	for _, f := range payload.Formats {
		want := "This version won't keep the subtitles, chapters, and file details."
		if f.DropWarning != want {
			t.Errorf("rich.mkv -> %s: dropWarning = %q, want %q", f.Format, f.DropWarning, want)
		}
		if f.KeptSummary != "It keeps the picture and sound as they are." {
			t.Errorf("rich.mkv -> %s: keptSummary = %q", f.Format, f.KeptSummary)
		}
	}
}

// --- Synthetic container fixture helpers ---

func mp4BoxBytes(typ string, body []byte) []byte {
	out := make([]byte, 8+len(body))
	binary.BigEndian.PutUint32(out[0:4], uint32(len(out)))
	copy(out[4:8], typ)
	copy(out[8:], body)
	return out
}

func injectMP4MoovChildren(t *testing.T, data []byte, extra ...[]byte) []byte {
	t.Helper()
	// Locate top-level moov box (which sits after mdat in h264-aac.mp4, so
	// appending inside moov never shifts mdat chunk offsets).
	off := 0
	for off+8 <= len(data) {
		sz := int(binary.BigEndian.Uint32(data[off : off+4]))
		typ := string(data[off+4 : off+8])
		if typ == "moov" {
			var body bytes.Buffer
			// Copy existing moov children except udta (replaced by caller's udta).
			inner := data[off+8 : off+sz]
			for innerOff := 0; innerOff+8 <= len(inner); {
				innerSize := int(binary.BigEndian.Uint32(inner[innerOff : innerOff+4]))
				innerType := string(inner[innerOff+4 : innerOff+8])
				if innerType != "udta" {
					body.Write(inner[innerOff : innerOff+innerSize])
				}
				innerOff += innerSize
			}
			for _, e := range extra {
				body.Write(e)
			}
			var out bytes.Buffer
			out.Write(data[:off])
			out.Write(mp4BoxBytes("moov", body.Bytes()))
			out.Write(data[off+sz:])
			return out.Bytes()
		}
		off += sz
	}
	t.Fatal("moov box not found in fixture")
	return nil
}

func buildMP4SubtitleTrak(trackID uint32, lang, name string) []byte {
	tkhdBody := make([]byte, 84)
	binary.BigEndian.PutUint32(tkhdBody[12:16], trackID)

	mdhdBody := make([]byte, 24)
	binary.BigEndian.PutUint32(mdhdBody[12:16], 1000) // timescale
	if len(lang) == 3 {
		packed := uint16(lang[0]-0x60)<<10 | uint16(lang[1]-0x60)<<5 | uint16(lang[2]-0x60)
		binary.BigEndian.PutUint16(mdhdBody[20:22], packed)
	}

	hdlrBody := make([]byte, 24+len(name)+1)
	copy(hdlrBody[8:12], "sbtl")
	copy(hdlrBody[24:], name)

	// Minimal stsd with one tx3g entry.
	tx3g := mp4BoxBytes("tx3g", make([]byte, 12))
	stsdBody := make([]byte, 8+len(tx3g))
	binary.BigEndian.PutUint32(stsdBody[4:8], 1)
	copy(stsdBody[8:], tx3g)

	stbl := mp4BoxBytes("stbl", mp4BoxBytes("stsd", stsdBody))
	minf := mp4BoxBytes("minf", stbl)
	var mdiaBody bytes.Buffer
	mdiaBody.Write(mp4BoxBytes("mdhd", mdhdBody))
	mdiaBody.Write(mp4BoxBytes("hdlr", hdlrBody))
	mdiaBody.Write(minf)

	var trakBody bytes.Buffer
	trakBody.Write(mp4BoxBytes("tkhd", tkhdBody))
	trakBody.Write(mp4BoxBytes("mdia", mdiaBody.Bytes()))
	return mp4BoxBytes("trak", trakBody.Bytes())
}

func buildMP4TimecodeTrak(trackID uint32) []byte {
	tkhdBody := make([]byte, 84)
	binary.BigEndian.PutUint32(tkhdBody[12:16], trackID)
	mdhdBody := make([]byte, 24)
	binary.BigEndian.PutUint32(mdhdBody[12:16], 1000) // timescale
	hdlrBody := make([]byte, 24)
	copy(hdlrBody[8:12], "tmcd")
	var mdiaBody bytes.Buffer
	mdiaBody.Write(mp4BoxBytes("mdhd", mdhdBody))
	mdiaBody.Write(mp4BoxBytes("hdlr", hdlrBody))
	var trakBody bytes.Buffer
	trakBody.Write(mp4BoxBytes("tkhd", tkhdBody))
	trakBody.Write(mp4BoxBytes("mdia", mdiaBody.Bytes()))
	return mp4BoxBytes("trak", trakBody.Bytes())
}

func buildMP4UdtaWithChaptersAndTitle() []byte {
	// Nero chpl box (version=1, flags=0, 4 reserved bytes, 1-byte count=2).
	var chpl bytes.Buffer
	chpl.Write([]byte{1, 0, 0, 0, 0, 0, 0, 0, 2})
	writeChplEntry := func(ts100ns uint64, title string) {
		var ts [8]byte
		binary.BigEndian.PutUint64(ts[:], ts100ns)
		chpl.Write(ts[:])
		chpl.WriteByte(byte(len(title)))
		chpl.WriteString(title)
	}
	writeChplEntry(0, "Opening")
	writeChplEntry(10_000_000, "Part Two")

	// User metadata inside udta/meta/ilst (©nam title).
	titleData := mp4BoxBytes("data", append([]byte{0, 0, 0, 1, 0, 0, 0, 0}, []byte("Family Trip")...))
	ilst := mp4BoxBytes("ilst", mp4BoxBytes("\xa9nam", titleData))
	metaBody := append([]byte{0, 0, 0, 0}, ilst...)

	var udta bytes.Buffer
	udta.Write(mp4BoxBytes("chpl", chpl.Bytes()))
	udta.Write(mp4BoxBytes("meta", metaBody))
	return mp4BoxBytes("udta", udta.Bytes())
}

func ebmlVintSize(n int) []byte {
	if n < 0x7F {
		return []byte{byte(0x80 | n)}
	}
	if n < 0x3FFF {
		return []byte{byte(0x40 | (n >> 8)), byte(n & 0xFF)}
	}
	return []byte{byte(0x20 | (n >> 16)), byte((n >> 8) & 0xFF), byte(n & 0xFF)}
}

func ebmlEl(id []byte, payload []byte) []byte {
	var b bytes.Buffer
	b.Write(id)
	b.Write(ebmlVintSize(len(payload)))
	b.Write(payload)
	return b.Bytes()
}

func ebmlUint(id []byte, v uint64) []byte {
	if v <= 0xFF {
		return ebmlEl(id, []byte{byte(v)})
	}
	var buf [8]byte
	binary.BigEndian.PutUint64(buf[:], v)
	i := 0
	for i < 7 && buf[i] == 0 {
		i++
	}
	return ebmlEl(id, buf[i:])
}

func readVintTest(b []byte, off int, keepMarker bool) (uint64, int) {
	first := b[off]
	mask := byte(0x80)
	length := 1
	for length <= 8 && (first&mask) == 0 {
		mask >>= 1
		length++
	}
	val := uint64(first)
	if !keepMarker {
		val = uint64(first &^ mask)
	}
	for i := 1; i < length; i++ {
		val = (val << 8) | uint64(b[off+i])
	}
	return val, off + length
}

// injectMKVSubtitlesChaptersAndTitle appends a subtitle TrackEntry inside
// Tracks, adds an Info/Title, and inserts a Chapters element before the first
// Cluster in an existing MKV fixture, updating the Segment size.
func injectMKVSubtitlesChaptersAndTitle(t *testing.T, data []byte) []byte {
	t.Helper()
	// Find Segment (0x18538067).
	off := 0
	for off < len(data) {
		id, p1 := readVintTest(data, off, true)
		sz, p2 := readVintTest(data, p1, false)
		if id == 0x18538067 {
			segData := data[p2 : p2+int(sz)]
			var rebuilt bytes.Buffer
			insertedChapters := false
			for p := 0; p < len(segData); {
				cid, c1 := readVintTest(segData, p, true)
				csz, c2 := readVintTest(segData, c1, false)
				end := c2 + int(csz)
				switch cid {
				case 0x114D9B74:
					// Drop stale SeekHead offsets so readers walk from Segment start.
				case 0x1549A966: // Info: append Title element (0x7BA9)
					var infoPayload bytes.Buffer
					infoPayload.Write(segData[c2:end])
					infoPayload.Write(ebmlEl([]byte{0x7B, 0xA9}, []byte("Summer Movie")))
					rebuilt.Write(ebmlEl([]byte{0x15, 0x49, 0xA9, 0x66}, infoPayload.Bytes()))
				case 0x1654AE6B: // Tracks: append a subtitle TrackEntry
					var subTrack bytes.Buffer
					subTrack.Write(ebmlUint([]byte{0xD7}, 3))                   // TrackNumber
					subTrack.Write(ebmlUint([]byte{0x83}, 0x11))                // TrackType = subtitle
					subTrack.Write(ebmlEl([]byte{0x86}, []byte("S_TEXT/UTF8"))) // CodecID
					subTrack.Write(ebmlEl([]byte{0x22, 0xB5, 0x9C}, []byte("eng")))
					subTrack.Write(ebmlEl([]byte{0x53, 0x6E}, []byte("English")))
					var tracksPayload bytes.Buffer
					tracksPayload.Write(segData[c2:end])
					tracksPayload.Write(ebmlEl([]byte{0xAE}, subTrack.Bytes()))
					rebuilt.Write(ebmlEl([]byte{0x16, 0x54, 0xAE, 0x6B}, tracksPayload.Bytes()))
				case 0x1F43B675: // Cluster: place Chapters right before first Cluster
					if !insertedChapters {
						insertedChapters = true
						chapDisplay := ebmlEl([]byte{0x80}, ebmlEl([]byte{0x85}, []byte("Intro")))
						var atom bytes.Buffer
						atom.Write(ebmlUint([]byte{0x91}, 0))
						atom.Write(chapDisplay)
						edition := ebmlEl([]byte{0xB6}, atom.Bytes())
						chapters := ebmlEl([]byte{0x10, 0x43, 0xA7, 0x70}, ebmlEl([]byte{0x45, 0xB9}, edition))
						rebuilt.Write(chapters)
					}
					rebuilt.Write(segData[p:end])
				case 0x1C53BB6B:
					// Drop stale Cues offsets.
				default:
					rebuilt.Write(segData[p:end])
				}
				p = end
			}
			var out bytes.Buffer
			out.Write(data[:off])
			out.Write(ebmlEl([]byte{0x18, 0x53, 0x80, 0x67}, rebuilt.Bytes()))
			return out.Bytes()
		}
		off = p2 + int(sz)
	}
	t.Fatal("Segment not found in MKV fixture")
	return nil
}
