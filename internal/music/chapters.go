package music

// cspell:ignore CHAP chpl tref trak tkhd mdia mdhd minf stbl stts stsc stsz stco

import (
	"cmp"
	"encoding/binary"
	"io"
	"math"
	"slices"
	"strconv"
	"strings"

	"github.com/dhowden/tag"
)

// Chapter is one chapter marker an audio file's tags carry.
type Chapter struct {
	// StartMs is where the chapter starts, in milliseconds from the start of
	// the file.
	StartMs int64
	// Title is the chapter's name, empty when the tag gives none.
	Title string
}

// MaxChapters caps how many chapters one file gives. A file carrying more is
// read as having none, rather than as a cut-short list.
const MaxChapters = 1000

// chapterSource is where one read of a file's tags found its chapter
// markers, left unparsed: the ID3v2 CHAP frame bodies, the MP4 chpl box, or
// the MP4 moov box to inspect for a QuickTime tref/chap text track.
type chapterSource struct {
	chap     [][]byte
	syncsafe bool
	chpl     *mp4Box
	moov     *mp4Box
}

// ReadChapters returns the chapters an audio file's tags carry, in start
// order: ID3v2 CHAP frames in an MP3, the Nero chapter list (moov/udta/chpl)
// in an M4A or M4B, or a QuickTime chapter text track (tref/chap) when there
// is no Nero list. A file with none, with more than MaxChapters, or in a
// format that carries none gives an empty list. Like Read, it reads the file
// at offsets and only within the bounds Read checks.
func ReadChapters(params ReadParams) ([]Chapter, error) {
	found, err := read(params.File, params.Size)
	if err != nil {
		return nil, err
	}
	source := found.chapters
	chapters := []Chapter{}
	if source.chpl != nil {
		chapters = mp4Chapters(params.File, params.Size, *source.chpl)
	}
	if len(chapters) == 0 && source.moov != nil {
		chapters = qtChapters(params.File, params.Size, *source.moov)
	}
	for _, body := range source.chap {
		if chapter, ok := parseCHAP(body, source.syncsafe); ok {
			chapters = append(chapters, chapter)
		}
	}
	if len(chapters) > MaxChapters {
		return []Chapter{}, nil
	}
	if chapters == nil {
		chapters = []Chapter{}
	}
	slices.SortStableFunc(chapters, func(a, b Chapter) int { return cmp.Compare(a.StartMs, b.StartMs) })
	return chapters, nil
}

// id3Chapters keeps the CHAP frame bodies the tag library hands back
// unparsed, as CHAP, CHAP_0, CHAP_1 and so on, at most one past MaxChapters.
// Only ID3v2.3 and 2.4 have CHAP; their sub-frame sizes differ, 2.4 writing
// them syncsafe.
func id3Chapters(m tag.Metadata) chapterSource {
	format := m.Format()
	if format != tag.ID3v2_3 && format != tag.ID3v2_4 {
		return chapterSource{}
	}
	raw := m.Raw()
	source := chapterSource{syncsafe: format == tag.ID3v2_4}
	for i := -1; len(source.chap) <= MaxChapters; i++ {
		key := "CHAP"
		if i >= 0 {
			key += "_" + strconv.Itoa(i)
		}
		v, ok := raw[key]
		if !ok {
			break
		}
		if b, ok := v.([]byte); ok {
			source.chap = append(source.chap, b)
		}
	}
	return source
}

// parseCHAP reads one CHAP frame body: a NUL-terminated element id, the
// start and end times in milliseconds, the start and end byte offsets, then
// sub-frames, of which the TIT2 is the chapter's title. A body too short to
// hold the times is not a chapter.
func parseCHAP(b []byte, syncsafeSizes bool) (Chapter, bool) {
	end := strings.IndexByte(string(b), 0)
	if end < 0 || len(b) < end+1+16 {
		return Chapter{}, false
	}
	start := binary.BigEndian.Uint32(b[end+1:])
	if start == math.MaxUint32 {
		return Chapter{}, false
	}
	chapter := Chapter{StartMs: int64(start)}
	for sub := b[end+1+16:]; len(sub) >= 10; {
		id := string(sub[:4])
		n := int(binary.BigEndian.Uint32(sub[4:8]))
		if syncsafeSizes {
			n = int(sub[4]&0x7F)<<21 | int(sub[5]&0x7F)<<14 | int(sub[6]&0x7F)<<7 | int(sub[7]&0x7F)
		}
		if n < 0 || n > len(sub)-10 {
			break
		}
		if id == "TIT2" {
			chapter.Title = decodeID3Text(sub[10 : 10+n])
			break
		}
		sub = sub[10+n:]
	}
	return chapter, true
}

// decodeID3Text decodes an ID3v2 text frame body: an encoding byte, then the text
// in Latin-1, UTF-16 with a byte-order mark, UTF-16 big-endian or UTF-8.
func decodeID3Text(b []byte) string {
	if len(b) == 0 {
		return ""
	}
	text := b[1:]
	switch b[0] {
	case 1, 2:
		order := binary.ByteOrder(binary.BigEndian)
		if b[0] == 1 && len(text) >= 2 {
			if text[0] == 0xFF && text[1] == 0xFE {
				order = binary.LittleEndian
			}
			if (text[0] == 0xFF && text[1] == 0xFE) || (text[0] == 0xFE && text[1] == 0xFF) {
				text = text[2:]
			}
		}
		return decodeChapterUTF16(text, order)
	case 3:
		return cleanText(string(text))
	}
	return cleanText(decodeLatin1(text))
}

// decodeChapterUTF16 decodes UTF-16 bytes in order, bounded to 8*maxTextBytes
// before decoding so an oversized tag cannot allocate unboundedly.
func decodeChapterUTF16(text []byte, order binary.ByteOrder) string {
	if len(text) > 8*maxTextBytes {
		text = text[:8*maxTextBytes]
	}
	return cleanText(decodeUTF16(text, order))
}

// findMP4Box is the first box called name directly inside parent, nil when
// there is none or parent cannot be walked.
func findMP4Box(src io.ReaderAt, parent mp4Box, name string) *mp4Box {
	var found *mp4Box
	_ = walkMP4(src, parent.off+parent.hdr, parent.off+parent.n, func(b mp4Box) error {
		if b.name == name && found == nil {
			found = &b
		}
		return nil
	})
	return found
}

// mp4Chapters reads the Nero chapter list, nil when it cannot be read. chpl
// is a full box: a version byte and three flag bytes, four reserved bytes in
// version 1, a one-byte count, then each chapter's start in 100-nanosecond
// units and a length-prefixed UTF-8 title.
func mp4Chapters(src io.ReaderAt, size int64, chpl mp4Box) []Chapter {
	body, err := readRegion(src, size, chpl.off+chpl.hdr, chpl.n-chpl.hdr)
	if err != nil || len(body) < 5 {
		return nil
	}
	pos := 4
	if body[0] == 1 {
		pos += 4
	}
	if len(body) < pos+1 {
		return nil
	}
	count := int(body[pos])
	pos++
	chapters := make([]Chapter, 0, count)
	for range count {
		if len(body) < pos+9 {
			return nil
		}
		units := binary.BigEndian.Uint64(body[pos:])
		n := int(body[pos+8])
		pos += 9
		if len(body) < pos+n || units > math.MaxInt64 {
			return nil
		}
		chapters = append(chapters, Chapter{StartMs: int64(units / 10000), Title: cleanText(string(body[pos : pos+n]))})
		pos += n
	}
	return chapters
}

// qtChapters reads a QuickTime chapter text track referenced by another
// track's tref/chap box inside moov, nil when none is present or any table or
// sample is malformed or exceeds bounds.
func qtChapters(src io.ReaderAt, size int64, moov mp4Box) []Chapter {
	chapTrack, ok := findQTChapterTrack(src, size, moov)
	if !ok {
		return nil
	}
	mdia := findMP4Box(src, chapTrack, "mdia")
	if mdia == nil {
		return nil
	}
	mdhd := findMP4Box(src, *mdia, "mdhd")
	minf := findMP4Box(src, *mdia, "minf")
	if mdhd == nil || minf == nil {
		return nil
	}
	timescale := mdhdTimescale(src, size, *mdhd)
	if timescale == 0 {
		return nil
	}
	stbl := findMP4Box(src, *minf, "stbl")
	if stbl == nil {
		return nil
	}

	var stts, stsc, stsz, stco, co64 *mp4Box
	if walkMP4(src, stbl.off+stbl.hdr, stbl.off+stbl.n, func(b mp4Box) error {
		switch b.name {
		case "stts":
			if stts == nil {
				stts = &b
			}
		case "stsc":
			if stsc == nil {
				stsc = &b
			}
		case "stsz":
			if stsz == nil {
				stsz = &b
			}
		case "stco":
			if stco == nil {
				stco = &b
			}
		case "co64":
			if co64 == nil {
				co64 = &b
			}
		}
		return nil
	}) != nil {
		return nil
	}
	if stts == nil || stsc == nil || stsz == nil || (stco == nil && co64 == nil) {
		return nil
	}

	sampleSizes, ok := parseSTSZ(src, size, *stsz)
	if !ok {
		return nil
	}
	starts, ok := parseSTTS(src, size, *stts, len(sampleSizes), timescale)
	if !ok {
		return nil
	}
	offsets, ok := resolveSampleOffsets(src, size, *stsc, stco, co64, sampleSizes)
	if !ok {
		return nil
	}

	budget := int64(MaxTagBytes)
	chapters := make([]Chapter, 0, len(sampleSizes))
	for i, n := range sampleSizes {
		if n < 2 {
			return nil
		}
		budget -= int64(n)
		if budget < 0 {
			return nil
		}
		sample, err := readRegion(src, size, offsets[i], int64(n))
		if err != nil {
			return nil
		}
		textLen := int(binary.BigEndian.Uint16(sample[:2]))
		if textLen > len(sample)-2 {
			return nil
		}
		chapters = append(chapters, Chapter{
			StartMs: starts[i],
			Title:   decodeQTText(sample[2 : 2+textLen]),
		})
	}
	return chapters
}

// findQTChapterTrack finds the first chapter trak referenced by any track's
// tref/chap box inside moov.
func findQTChapterTrack(src io.ReaderAt, size int64, moov mp4Box) (mp4Box, bool) {
	type chapRef struct {
		owner uint32
		ref   uint32
	}
	tracks := map[uint32]mp4Box{}
	var refs []chapRef
	if walkMP4(src, moov.off+moov.hdr, moov.off+moov.n, func(trak mp4Box) error {
		if trak.name != "trak" {
			return nil
		}
		var trackID uint32
		var chap *mp4Box
		_ = walkMP4(src, trak.off+trak.hdr, trak.off+trak.n, func(b mp4Box) error {
			switch b.name {
			case "tkhd":
				if trackID == 0 {
					trackID = tkhdTrackID(src, size, b)
				}
			case "tref":
				if chap == nil {
					chap = findMP4Box(src, b, "chap")
				}
			}
			return nil
		})
		if trackID != 0 {
			if _, exists := tracks[trackID]; !exists {
				tracks[trackID] = trak
			}
		}
		if chap != nil {
			body, err := readRegion(src, size, chap.off+chap.hdr, chap.n-chap.hdr)
			if err == nil {
				for pos := 0; pos+4 <= len(body); pos += 4 {
					if ref := binary.BigEndian.Uint32(body[pos:]); ref != 0 {
						refs = append(refs, chapRef{owner: trackID, ref: ref})
					}
				}
			}
		}
		return nil
	}) != nil {
		return mp4Box{}, false
	}
	for _, r := range refs {
		if r.ref == r.owner {
			continue
		}
		if trak, ok := tracks[r.ref]; ok {
			return trak, true
		}
	}
	return mp4Box{}, false
}

// tkhdTrackID reads track_ID from a tkhd full box, 0 when unreadable.
func tkhdTrackID(src io.ReaderAt, size int64, b mp4Box) uint32 {
	n := min(b.n-b.hdr, 24)
	body, err := readRegion(src, size, b.off+b.hdr, n)
	if err != nil || len(body) < 16 {
		return 0
	}
	if body[0] == 1 {
		if len(body) < 24 {
			return 0
		}
		return binary.BigEndian.Uint32(body[20:24])
	}
	return binary.BigEndian.Uint32(body[12:16])
}

// mdhdTimescale reads timescale from an mdhd full box, 0 when unreadable.
func mdhdTimescale(src io.ReaderAt, size int64, b mp4Box) uint64 {
	n := min(b.n-b.hdr, 24)
	body, err := readRegion(src, size, b.off+b.hdr, n)
	if err != nil || len(body) < 16 {
		return 0
	}
	if body[0] == 1 {
		if len(body) < 24 {
			return 0
		}
		return uint64(binary.BigEndian.Uint32(body[20:24]))
	}
	return uint64(binary.BigEndian.Uint32(body[12:16]))
}

// parseSTSZ reads per-sample byte lengths from stsz, rejecting 0 or more than
// MaxChapters samples and any truncated table.
func parseSTSZ(src io.ReaderAt, size int64, b mp4Box) ([]uint32, bool) {
	body, err := readRegion(src, size, b.off+b.hdr, b.n-b.hdr)
	if err != nil || len(body) < 12 {
		return nil, false
	}
	uniform := binary.BigEndian.Uint32(body[4:8])
	count := binary.BigEndian.Uint32(body[8:12])
	if count == 0 || count > MaxChapters {
		return nil, false
	}
	sizes := make([]uint32, count)
	if uniform != 0 {
		for i := range sizes {
			sizes[i] = uniform
		}
		return sizes, true
	}
	if len(body)-12 < int(count)*4 {
		return nil, false
	}
	for i := range sizes {
		sizes[i] = binary.BigEndian.Uint32(body[12+i*4:])
	}
	return sizes, true
}

// parseSTTS computes each chapter sample's start time in milliseconds from
// stts deltas and the track's timescale.
func parseSTTS(src io.ReaderAt, size int64, b mp4Box, sampleCount int, timescale uint64) ([]int64, bool) {
	body, err := readRegion(src, size, b.off+b.hdr, b.n-b.hdr)
	if err != nil || len(body) < 8 {
		return nil, false
	}
	entries := binary.BigEndian.Uint32(body[4:8])
	if uint64(entries) > uint64(len(body)-8)/8 {
		return nil, false
	}
	starts := make([]int64, 0, sampleCount)
	var ticks uint64
	for i := uint32(0); i < entries && len(starts) < sampleCount; i++ {
		off := 8 + int(i)*8
		count := binary.BigEndian.Uint32(body[off:])
		delta := binary.BigEndian.Uint32(body[off+4:])
		for j := uint32(0); j < count && len(starts) < sampleCount; j++ {
			whole := ticks / timescale
			if whole > math.MaxInt64/1000-1 {
				return nil, false
			}
			ms := whole*1000 + (ticks%timescale)*1000/timescale
			starts = append(starts, int64(ms))
			if ticks > math.MaxUint64-uint64(delta) {
				return nil, false
			}
			ticks += uint64(delta)
		}
	}
	if len(starts) != sampleCount {
		return nil, false
	}
	return starts, true
}

// resolveSampleOffsets combines stsc and stco/co64 to compute the file offset
// of every chapter sample, verifying every sample lies within [0, size].
func resolveSampleOffsets(src io.ReaderAt, size int64, stsc mp4Box, stco, co64 *mp4Box, sampleSizes []uint32) ([]int64, bool) {
	stscBody, err := readRegion(src, size, stsc.off+stsc.hdr, stsc.n-stsc.hdr)
	if err != nil || len(stscBody) < 8 {
		return nil, false
	}
	stscEntries := binary.BigEndian.Uint32(stscBody[4:8])
	if stscEntries == 0 || uint64(stscEntries) > uint64(len(stscBody)-8)/12 {
		return nil, false
	}

	var coBody []byte
	var coWidth int
	if co64 != nil {
		coBody, err = readRegion(src, size, co64.off+co64.hdr, co64.n-co64.hdr)
		coWidth = 8
	} else {
		coBody, err = readRegion(src, size, stco.off+stco.hdr, stco.n-stco.hdr)
		coWidth = 4
	}
	if err != nil || len(coBody) < 8 {
		return nil, false
	}
	chunkCount := binary.BigEndian.Uint32(coBody[4:8])
	if chunkCount == 0 || uint64(chunkCount) > uint64(len(coBody)-8)/uint64(coWidth) {
		return nil, false
	}
	chunkOffset := func(chunk uint32) (int64, bool) {
		idx := int(chunk - 1)
		if idx < 0 || uint32(idx) >= chunkCount {
			return 0, false
		}
		pos := 8 + idx*coWidth
		if coWidth == 8 {
			v := binary.BigEndian.Uint64(coBody[pos:])
			if v > math.MaxInt64 {
				return 0, false
			}
			return int64(v), true
		}
		return int64(binary.BigEndian.Uint32(coBody[pos:])), true
	}

	offsets := make([]int64, 0, len(sampleSizes))
	var prevFirst uint32
	for i := uint32(0); i < stscEntries && len(offsets) < len(sampleSizes); i++ {
		off := 8 + int(i)*12
		firstChunk := binary.BigEndian.Uint32(stscBody[off:])
		perChunk := binary.BigEndian.Uint32(stscBody[off+4:])
		if firstChunk == 0 || perChunk == 0 || firstChunk > chunkCount {
			return nil, false
		}
		if i == 0 && firstChunk != 1 {
			return nil, false
		}
		if i > 0 && firstChunk <= prevFirst {
			return nil, false
		}
		prevFirst = firstChunk

		endChunk := chunkCount + 1
		if i+1 < stscEntries {
			nextFirst := binary.BigEndian.Uint32(stscBody[off+12:])
			if nextFirst <= firstChunk || nextFirst > chunkCount+1 {
				return nil, false
			}
			endChunk = nextFirst
		}
		for chunk := firstChunk; chunk < endChunk && len(offsets) < len(sampleSizes); chunk++ {
			pos, ok := chunkOffset(chunk)
			if !ok || pos < 0 || pos > size {
				return nil, false
			}
			for s := uint32(0); s < perChunk && len(offsets) < len(sampleSizes); s++ {
				n := int64(sampleSizes[len(offsets)])
				if n > MaxTagBytes || n > size-pos {
					return nil, false
				}
				offsets = append(offsets, pos)
				pos += n
			}
		}
	}
	if len(offsets) != len(sampleSizes) {
		return nil, false
	}
	return offsets, true
}

// decodeQTText decodes a QuickTime chapter text payload: UTF-16BE or UTF-16LE
// when a byte-order mark is present, otherwise UTF-8 (stripping an optional
// UTF-8 BOM).
func decodeQTText(b []byte) string {
	switch {
	case len(b) >= 2 && b[0] == 0xFE && b[1] == 0xFF:
		return decodeChapterUTF16(b[2:], binary.BigEndian)
	case len(b) >= 2 && b[0] == 0xFF && b[1] == 0xFE:
		return decodeChapterUTF16(b[2:], binary.LittleEndian)
	case len(b) >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF:
		return cleanText(string(b[3:]))
	default:
		return cleanText(string(b))
	}
}
