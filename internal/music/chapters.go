package music

// cspell:ignore CHAP chpl

import (
	"cmp"
	"encoding/binary"
	"io"
	"math"
	"slices"
	"strconv"
	"strings"
	"unicode/utf16"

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
// markers, left unparsed: the ID3v2 CHAP frame bodies, or the MP4 chpl box.
type chapterSource struct {
	chap     [][]byte
	syncsafe bool
	chpl     *mp4Box
}

// ReadChapters returns the chapters an audio file's tags carry, in start
// order: ID3v2 CHAP frames in an MP3, or the Nero chapter list (moov/udta/chpl)
// in an M4A or M4B audiobook. A file with none, with more than MaxChapters, or
// in a format that carries none gives an empty list. Like Read, it reads the
// file at offsets and only within the bounds Read checks.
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
	for _, body := range source.chap {
		if chapter, ok := parseCHAP(body, source.syncsafe); ok {
			chapters = append(chapters, chapter)
		}
	}
	if len(chapters) > MaxChapters {
		return []Chapter{}, nil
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
		if len(text) > 8*maxTextBytes {
			text = text[:8*maxTextBytes]
		}
		u := make([]uint16, len(text)/2)
		for i := range u {
			u[i] = order.Uint16(text[2*i:])
		}
		return cleanText(string(utf16.Decode(u)))
	case 3:
		return cleanText(string(text))
	}
	return cleanText(decodeLatin1(text))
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
