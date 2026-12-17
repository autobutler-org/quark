package playback

// cspell:ignore trak traks trak's chpl tref tkhd mdia mdhd hdlr minf stbl stts stsz stsc stco sbtl udta mvhd

import (
	"encoding/binary"
	"fmt"
	"math"
	"unicode/utf16"
)

// mp4Box is one box of an MP4 file: its type, where its body starts, and
// where the box ends.
type mp4Box struct {
	name       string
	start, end int64
}

// maxChplBytes bounds the Nero chapter list. At most 255 chapters with
// 255-byte titles fit in 70 KiB.
const maxChplBytes = 1 << 17

// eachBox calls fn for each box between start and end until fn returns
// false, refusing a box that claims to run past end.
func (r *containerReader) eachBox(start, end int64, fn func(mp4Box) bool) error {
	for off := start; off+8 <= end; {
		if err := r.visit(); err != nil {
			return err
		}
		hdr, err := r.read(off, 8)
		if err != nil {
			return err
		}
		n, headerBytes := int64(binary.BigEndian.Uint32(hdr[:4])), int64(8)
		switch n {
		case 0: // runs to the end of its parent
			n = end - off
		case 1: // a 64-bit size follows the type
			large, err := r.read(off+8, 8)
			if err != nil {
				return err
			}
			size := binary.BigEndian.Uint64(large)
			if size > math.MaxInt64 {
				return r.invalid("box too large")
			}
			n, headerBytes = int64(size), 16
		}
		if n < headerBytes || n > end-off {
			return r.invalid("box runs past its parent")
		}
		if !fn(mp4Box{name: string(hdr[4:8]), start: off + headerBytes, end: off + n}) {
			return nil
		}
		off += n
	}
	return nil
}

// child is the first box called name directly inside parent; ok is false
// when there is none.
func (r *containerReader) child(parent mp4Box, name string) (found mp4Box, ok bool, err error) {
	err = r.eachBox(parent.start, parent.end, func(b mp4Box) bool {
		found, ok = b, b.name == name
		return !ok
	})
	return found, ok && err == nil, err
}

// path is the box reached from parent through each name in turn.
func (r *containerReader) path(parent mp4Box, names ...string) (mp4Box, bool, error) {
	for _, name := range names {
		var ok bool
		var err error
		parent, ok, err = r.child(parent, name)
		if !ok || err != nil {
			return mp4Box{}, false, err
		}
	}
	return parent, true, nil
}

// head reads the first n bytes of b's body, failing when it is shorter.
func (r *containerReader) head(b mp4Box, n int64) ([]byte, error) {
	if b.end-b.start < n {
		return nil, r.invalid(b.name + " too short")
	}
	return r.read(b.start, n)
}

// moovChildren locates moov and gathers its trak boxes, first udta, and first
// mvhd. ok is false when there is no moov box.
func (r *containerReader) moovChildren() (traks []mp4Box, udta, mvhd *mp4Box, ok bool, err error) {
	file := mp4Box{start: 0, end: r.size}
	moov, found, err := r.child(file, "moov")
	if !found || err != nil {
		return nil, nil, nil, false, err
	}
	err = r.eachBox(moov.start, moov.end, func(b mp4Box) bool {
		switch {
		case b.name == "trak":
			if len(traks) < maxMP4Traks {
				traks = append(traks, b)
			}
		case b.name == "udta" && udta == nil:
			bCopy := b
			udta = &bCopy
		case b.name == "mvhd" && mvhd == nil:
			bCopy := b
			mvhd = &bCopy
		}
		return true
	})
	return traks, udta, mvhd, true, err
}

// maxMP4Traks bounds how many trak boxes one moov may hold.
const maxMP4Traks = 512

// mp4Chapters finds moov and reads its QuickTime chapter track, falling back
// to the Nero chapter list in moov/udta when there is no chapter track or it
// cannot be read.
func (r *containerReader) mp4Chapters() ([]Chapter, error) {
	traks, udta, _, ok, err := r.moovChildren()
	if !ok || err != nil {
		return []Chapter{}, err
	}
	chapters, trackErr := r.chapterTrack(traks)
	if trackErr == nil && len(chapters) > 0 {
		return chapters, nil
	}
	if trackErr != nil && !r.isInvalid(trackErr) {
		return nil, trackErr
	}
	if udta != nil {
		chpl, ok, err := r.child(*udta, "chpl")
		if err != nil {
			return nil, err
		}
		if ok {
			return r.neroChapters(chpl)
		}
	}
	return chapters, trackErr
}

// trackID is the track_ID in a trak's tkhd, after version and flags and the
// creation and modification times, 32- or 64-bit by version.
func (r *containerReader) trackID(trak mp4Box) (uint32, bool, error) {
	tkhd, ok, err := r.child(trak, "tkhd")
	if !ok || err != nil {
		return 0, false, err
	}
	b, err := r.head(tkhd, 24)
	if err != nil {
		return 0, false, err
	}
	if b[0] == 1 {
		return binary.BigEndian.Uint32(b[20:24]), true, nil
	}
	return binary.BigEndian.Uint32(b[12:16]), true, nil
}

// chapterTrack reads the text track the first trak's tref/chap names, an
// empty list when no trak names one.
func (r *containerReader) chapterTrack(traks []mp4Box) ([]Chapter, error) {
	var chapterID uint32
	for _, trak := range traks {
		chap, ok, err := r.path(trak, "tref", "chap")
		if err != nil {
			return nil, err
		}
		if ok && chap.end-chap.start >= 4 {
			b, err := r.read(chap.start, 4)
			if err != nil {
				return nil, err
			}
			chapterID = binary.BigEndian.Uint32(b)
			break
		}
	}
	if chapterID == 0 {
		return []Chapter{}, nil
	}
	for _, trak := range traks {
		id, ok, err := r.trackID(trak)
		if err != nil {
			return nil, err
		}
		if ok && id == chapterID {
			return r.textTrack(trak)
		}
	}
	return nil, r.invalid("chapter track missing")
}

// textTrack reads each sample of a text track as one chapter: where it
// starts from the time-to-sample table, where it sits from the sample size,
// sample-to-chunk and chunk offset tables, and its text as the title.
func (r *containerReader) textTrack(trak mp4Box) ([]Chapter, error) {
	mdia, ok, err := r.child(trak, "mdia")
	if !ok || err != nil {
		return nil, r.orInvalid(err, "chapter track has no mdia")
	}
	scale, err := r.timescale(mdia)
	if err != nil {
		return nil, err
	}
	hdlr, ok, err := r.child(mdia, "hdlr")
	if !ok || err != nil {
		return nil, r.orInvalid(err, "chapter track has no hdlr")
	}
	handler, err := r.head(hdlr, 12)
	if err != nil {
		return nil, err
	}
	if kind := string(handler[8:12]); kind != "text" && kind != "sbtl" {
		return nil, r.invalid("chapter track is not text")
	}
	stbl, ok, err := r.path(mdia, "minf", "stbl")
	if !ok || err != nil {
		return nil, r.orInvalid(err, "chapter track has no stbl")
	}
	tables, err := r.sampleTables(stbl, maxChapters)
	if err != nil {
		return nil, err
	}
	starts := tables.starts()
	offsets, err := tables.offsets(r.errKind)
	if err != nil {
		return nil, err
	}
	n := min(len(starts), len(offsets))
	chapters := make([]Chapter, 0, n)
	for i := range n {
		ms, ok := unitsToMs(starts[i], scale)
		if !ok {
			return nil, r.invalid("chapter starts too late")
		}
		title, err := r.textSample(offsets[i], int64(tables.size(i)), maxTextSampleBytes)
		if err != nil {
			return nil, err
		}
		chapters = append(chapters, Chapter{StartMs: ms, Title: title})
	}
	return chapters, nil
}

// timescale is the units a second of an mdia's mdhd, after version, flags
// and the creation and modification times.
func (r *containerReader) timescale(mdia mp4Box) (uint64, error) {
	mdhd, ok, err := r.child(mdia, "mdhd")
	if !ok || err != nil {
		return 0, r.orInvalid(err, "track has no mdhd")
	}
	b, err := r.head(mdhd, 24)
	if err != nil {
		return 0, err
	}
	scale := binary.BigEndian.Uint32(b[12:16])
	if b[0] == 1 {
		scale = binary.BigEndian.Uint32(b[20:24])
	}
	if scale == 0 {
		return 0, r.invalid("zero timescale")
	}
	return uint64(scale), nil
}

// mp4SampleTables are a track's sample tables, each held to the caller's
// maxEntries cap.
type mp4SampleTables struct {
	durations   [][2]uint32 // stts: sample count, duration
	fixedSize   uint32      // stsz: every sample's size, 0 when sizes lists them
	sizes       []uint32    // stsz: each sample's size
	sampleCount int
	chunkRuns   [][2]uint32 // stsc: first chunk, samples per chunk
	chunks      []uint64    // stco or co64: each chunk's offset
}

// sampleTables reads stts, stsz, stsc and stco or co64 out of stbl, refusing
// more than maxEntries samples or table rows.
func (r *containerReader) sampleTables(stbl mp4Box, maxEntries uint32) (mp4SampleTables, error) {
	var t mp4SampleTables
	boxes := map[string]mp4Box{}
	err := r.eachBox(stbl.start, stbl.end, func(b mp4Box) bool {
		if _, seen := boxes[b.name]; !seen {
			boxes[b.name] = b
		}
		return true
	})
	if err != nil {
		return t, err
	}
	stsz, ok := boxes["stsz"]
	if !ok {
		return t, r.invalid("track has no stsz")
	}
	head, err := r.head(stsz, 12)
	if err != nil {
		return t, err
	}
	t.fixedSize = binary.BigEndian.Uint32(head[4:8])
	count := binary.BigEndian.Uint32(head[8:12])
	if count > maxEntries {
		return t, r.invalid("too many samples")
	}
	t.sampleCount = int(count)
	if t.fixedSize == 0 {
		entries, err := r.entries(stsz, 12, 4, count)
		if err != nil {
			return t, err
		}
		t.sizes = make([]uint32, 0, len(entries))
		for _, e := range entries {
			t.sizes = append(t.sizes, binary.BigEndian.Uint32(e))
		}
	}
	// stts entries are a sample count and a duration; stsc entries a first
	// chunk, samples per chunk and a sample description, the last not needed.
	pairs := func(name string, entrySize int64) ([][2]uint32, error) {
		b, ok := boxes[name]
		if !ok {
			return nil, r.invalid("track has no " + name)
		}
		entries, err := r.table(b, entrySize, maxEntries)
		out := make([][2]uint32, 0, len(entries))
		for _, e := range entries {
			out = append(out, [2]uint32{binary.BigEndian.Uint32(e), binary.BigEndian.Uint32(e[4:])})
		}
		return out, err
	}
	if t.durations, err = pairs("stts", 8); err != nil {
		return t, err
	}
	if t.chunkRuns, err = pairs("stsc", 12); err != nil {
		return t, err
	}
	if stco, ok := boxes["stco"]; ok {
		entries, err := r.table(stco, 4, maxEntries)
		if err != nil {
			return t, err
		}
		t.chunks = make([]uint64, 0, len(entries))
		for _, e := range entries {
			t.chunks = append(t.chunks, uint64(binary.BigEndian.Uint32(e)))
		}
	} else if co64, ok := boxes["co64"]; ok {
		entries, err := r.table(co64, 8, maxEntries)
		if err != nil {
			return t, err
		}
		t.chunks = make([]uint64, 0, len(entries))
		for _, e := range entries {
			t.chunks = append(t.chunks, binary.BigEndian.Uint64(e))
		}
	} else {
		return t, r.invalid("track has no chunk offsets")
	}
	return t, nil
}

// table reads a full box holding an entry count after its version and flags,
// then that many entries of entrySize bytes, at most maxEntries of them.
func (r *containerReader) table(b mp4Box, entrySize int64, maxEntries uint32) ([][]byte, error) {
	head, err := r.head(b, 8)
	if err != nil {
		return nil, err
	}
	count := binary.BigEndian.Uint32(head[4:8])
	if count > maxEntries {
		return nil, r.invalid("too many " + b.name + " entries")
	}
	return r.entries(b, 8, entrySize, count)
}

// entries reads count entries of entrySize bytes from b's body at skip.
func (r *containerReader) entries(b mp4Box, skip, entrySize int64, count uint32) ([][]byte, error) {
	total := entrySize * int64(count)
	if b.end-b.start-skip < total {
		return nil, r.invalid(b.name + " too short")
	}
	body, err := r.read(b.start+skip, total)
	if err != nil {
		return nil, err
	}
	out := make([][]byte, count)
	for i := range out {
		out[i] = body[int64(i)*entrySize : int64(i+1)*entrySize]
	}
	return out, nil
}

// size is sample i's size in bytes.
func (t mp4SampleTables) size(i int) uint32 {
	if t.fixedSize != 0 || i >= len(t.sizes) {
		return t.fixedSize
	}
	return t.sizes[i]
}

// starts is each sample's decode time in timescale units, at most
// sampleCount of them.
func (t mp4SampleTables) starts() []uint64 {
	starts := make([]uint64, 0, t.sampleCount)
	var at uint64
	for _, run := range t.durations {
		for range min(int(run[0]), t.sampleCount-len(starts)) {
			starts = append(starts, at)
			at += uint64(run[1])
		}
	}
	return starts
}

// offsets is each sample's offset in the file, walking the chunks with the
// samples per chunk stsc gives, at most sampleCount of them.
func (t mp4SampleTables) offsets(errKind error) ([]int64, error) {
	offsets := make([]int64, 0, t.sampleCount)
	run := 0
	for i, chunk := range t.chunks {
		if len(offsets) == t.sampleCount {
			break
		}
		for run+1 < len(t.chunkRuns) && int64(t.chunkRuns[run+1][0]) <= int64(i+1) {
			run++
		}
		if run >= len(t.chunkRuns) || int64(t.chunkRuns[run][0]) > int64(i+1) {
			return nil, fmt.Errorf("%w: chunk has no samples-per-chunk entry", errKind)
		}
		if chunk > math.MaxInt64/2 {
			return nil, fmt.Errorf("%w: chunk offset too large", errKind)
		}
		at := int64(chunk)
		for range min(int(t.chunkRuns[run][1]), t.sampleCount-len(offsets)) {
			offsets = append(offsets, at)
			at += int64(t.size(len(offsets) - 1))
		}
	}
	return offsets, nil
}

// textSample reads a QuickTime text sample: a 16-bit length, then the text in
// UTF-8, or UTF-16 when it opens with a byte-order mark. Anything after the
// text (style boxes) is left unread.
func (r *containerReader) textSample(off, size, maxBytes int64) (string, error) {
	if size < 2 {
		return "", nil
	}
	b, err := r.read(off, min(size, 2+maxBytes))
	if err != nil {
		return "", err
	}
	text := b[2:min(len(b), 2+int(binary.BigEndian.Uint16(b)))]
	if len(text) >= 2 && ((text[0] == 0xFE && text[1] == 0xFF) || (text[0] == 0xFF && text[1] == 0xFE)) {
		order := binary.ByteOrder(binary.BigEndian)
		if text[0] == 0xFF {
			order = binary.LittleEndian
		}
		u := make([]uint16, (len(text)-2)/2)
		for i := range u {
			u[i] = order.Uint16(text[2+2*i:])
		}
		return string(utf16.Decode(u)), nil
	}
	return string(text), nil
}

// neroChapters reads the Nero chapter list: a version byte and three flag
// bytes, four reserved bytes in version 1, a one-byte count, then each
// chapter's start in 100-nanosecond units and a length-prefixed UTF-8 title.
func (r *containerReader) neroChapters(chpl mp4Box) ([]Chapter, error) {
	if chpl.end-chpl.start > maxChplBytes {
		return nil, r.invalid("chpl too large")
	}
	body, err := r.read(chpl.start, chpl.end-chpl.start)
	if err != nil {
		return nil, err
	}
	pos := 4
	if len(body) > 0 && body[0] == 1 {
		pos += 4
	}
	if len(body) < pos+1 {
		return nil, r.invalid("chpl too short")
	}
	count := int(body[pos])
	pos++
	chapters := make([]Chapter, 0, count)
	for range count {
		if len(body) < pos+9 {
			return nil, r.invalid("chpl too short")
		}
		ms, ok := unitsToMs(binary.BigEndian.Uint64(body[pos:]), 10_000_000)
		n := int(body[pos+8])
		pos += 9
		if !ok || len(body) < pos+n {
			return nil, r.invalid("bad chpl chapter")
		}
		chapters = append(chapters, Chapter{StartMs: ms, Title: string(body[pos : pos+n])})
		pos += n
	}
	return chapters, nil
}
