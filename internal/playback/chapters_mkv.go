package playback

// cspell:ignore ebml vint

import (
	"bytes"
	"encoding/binary"
	"math/bits"
)

// The Matroska element IDs read here, marker bits kept, as the specification
// writes them.
const (
	ebmlIDHeader             = 0x1A45DFA3
	ebmlIDSegment            = 0x18538067
	ebmlIDSeekHead           = 0x114D9B74
	ebmlIDSeek               = 0x4DBB
	ebmlIDSeekID             = 0x53AB
	ebmlIDSeekPosition       = 0x53AC
	ebmlIDCluster            = 0x1F43B675
	ebmlIDChapters           = 0x1043A770
	ebmlIDEditionEntry       = 0x45B9
	ebmlIDEditionFlagHidden  = 0x45BD
	ebmlIDEditionFlagDefault = 0x45DB
	ebmlIDChapterAtom        = 0xB6
	ebmlIDChapterTimeStart   = 0x91
	ebmlIDChapterFlagHidden  = 0x98
	ebmlIDChapterFlagEnabled = 0x4598
	ebmlIDChapterDisplay     = 0x80
	ebmlIDChapString         = 0x85
)

// maxSeekHeadBytes bounds a SeekHead, which lists a handful of positions.
const maxSeekHeadBytes = 64 << 10

// ebmlElement is one element of a Matroska file: its ID, where its body
// starts, and its size. unknown is set for an element whose size is left
// open (a live stream's Segment or Cluster), which runs to its parent's end.
type ebmlElement struct {
	id      uint32
	start   int64
	size    int64
	unknown bool
}

// ebmlVint reads a variable-length integer from the front of b, its length
// one more than the leading zeros of its first byte, at most maxLen bytes.
// keepMarker keeps the length marker bit, as element IDs do. allOnes is set
// when every value bit is one, which for a size means unknown.
func ebmlVint(b []byte, maxLen int, keepMarker bool) (v uint64, n int, allOnes, ok bool) {
	if len(b) == 0 || b[0] == 0 {
		return 0, 0, false, false
	}
	n = bits.LeadingZeros8(b[0]) + 1
	if n > maxLen || n > len(b) {
		return 0, 0, false, false
	}
	v = uint64(b[0] & (0xFF >> n))
	for _, c := range b[1:n] {
		v = v<<8 | uint64(c)
	}
	allOnes = v == 1<<(7*n)-1
	if keepMarker {
		v |= 1 << (8*n - n)
	}
	return v, n, allOnes, true
}

// ebmlHeader reads an element header from the front of b: a 1- to 4-byte ID
// and a 1- to 8-byte size. headerBytes is how much of b it took.
func ebmlHeader(b []byte) (id uint32, size uint64, unknown bool, headerBytes int, ok bool) {
	rawID, idLen, _, ok := ebmlVint(b, 4, true)
	if !ok {
		return 0, 0, false, 0, false
	}
	size, sizeLen, unknown, ok := ebmlVint(b[idLen:], 8, false)
	if !ok {
		return 0, 0, false, 0, false
	}
	return uint32(rawID), size, unknown, idLen + sizeLen, true
}

// element reads the header of the element at off, within a parent that ends
// at end.
func (r *containerReader) element(off, end int64) (ebmlElement, error) {
	if err := r.visit(); err != nil {
		return ebmlElement{}, err
	}
	b, err := r.read(off, min(12, end-off))
	if err != nil {
		return ebmlElement{}, err
	}
	id, size, unknown, n, ok := ebmlHeader(b)
	if !ok {
		return ebmlElement{}, r.invalid("bad element header")
	}
	e := ebmlElement{id: id, start: off + int64(n), unknown: unknown}
	if unknown {
		e.size = end - e.start
	} else if size > uint64(end-e.start) {
		return ebmlElement{}, r.invalid("element runs past its parent")
	} else {
		e.size = int64(size)
	}
	return e, nil
}

// body reads an element's whole body, refusing one over limit or of unknown
// size.
func (r *containerReader) body(e ebmlElement, limit int64) ([]byte, error) {
	if e.unknown || e.size > limit {
		return nil, r.invalid("element too large")
	}
	return r.read(e.start, e.size)
}

// children calls fn with the ID and body of each element in b, an element
// body already read.
func (r *containerReader) children(b []byte, fn func(id uint32, body []byte) error) error {
	for len(b) > 0 {
		if err := r.visit(); err != nil {
			return err
		}
		id, size, unknown, n, ok := ebmlHeader(b)
		if !ok || unknown || size > uint64(len(b)-n) {
			return r.invalid("bad element")
		}
		if err := fn(id, b[n:n+int(size)]); err != nil {
			return err
		}
		b = b[n+int(size):]
	}
	return nil
}

// ebmlUint reads an unsigned integer element of up to eight bytes.
func ebmlUint(b []byte) (uint64, bool) {
	if len(b) > 8 {
		return 0, false
	}
	var v uint64
	for _, c := range b {
		v = v<<8 | uint64(c)
	}
	return v, true
}

// matroskaSegment reads the EBML header and locates the first Segment
// element. ok is false when the file ends without a Segment.
func (r *containerReader) matroskaSegment() (ebmlElement, bool, error) {
	header, err := r.element(0, r.size)
	if err != nil || header.id != ebmlIDHeader || header.unknown {
		return ebmlElement{}, false, r.orInvalid(err, "no EBML header")
	}
	for off := header.start + header.size; off < r.size; {
		segment, err := r.element(off, r.size)
		if err != nil {
			return ebmlElement{}, false, err
		}
		if segment.id == ebmlIDSegment {
			return segment, true, nil
		}
		if segment.unknown {
			return ebmlElement{}, false, nil
		}
		off = segment.start + segment.size
	}
	return ebmlElement{}, false, nil
}

// matroskaChapters walks the Segment's top-level elements for Chapters,
// following the SeekHead's pointer to it once the clusters start, as a file
// written with its chapters at the end needs.
func (r *containerReader) matroskaChapters() ([]Chapter, error) {
	segment, ok, err := r.matroskaSegment()
	if !ok || err != nil {
		return []Chapter{}, err
	}
	end := segment.start + segment.size
	seek := int64(-1)
	for off := segment.start; off < end; {
		e, err := r.element(off, end)
		if err != nil {
			return nil, err
		}
		switch e.id {
		case ebmlIDChapters:
			return r.matroskaChapterElement(e)
		case ebmlIDSeekHead:
			if seek < 0 {
				positions, err := r.seekElements(e, segment, ebmlIDChapters)
				if err != nil {
					return nil, err
				}
				if pos, ok := positions[ebmlIDChapters]; ok {
					seek = pos
				}
			}
		case ebmlIDCluster:
			if seek >= 0 {
				off = end
				continue
			}
		}
		if e.unknown {
			break
		}
		off = e.start + e.size
	}
	if seek < 0 {
		return []Chapter{}, nil
	}
	e, err := r.element(seek, end)
	if err != nil {
		return nil, err
	}
	if e.id != ebmlIDChapters {
		return nil, r.invalid("seek head points past the chapters")
	}
	return r.matroskaChapterElement(e)
}

// seekElements returns the file offsets that seekHead records for any element
// ID in targets. A SeekPosition counts from the start of the Segment's body.
func (r *containerReader) seekElements(seekHead, segment ebmlElement, targets ...uint32) (map[uint32]int64, error) {
	b, err := r.body(seekHead, maxSeekHeadBytes)
	if err != nil {
		return nil, err
	}
	want := make(map[string]uint32, len(targets))
	for _, id := range targets {
		want[string(bytes.TrimLeft(binary.BigEndian.AppendUint32(nil, id), "\x00"))] = id
	}
	found := map[uint32]int64{}
	err = r.children(b, func(id uint32, seek []byte) error {
		if id != ebmlIDSeek || len(found) == len(want) {
			return nil
		}
		var target []byte
		var pos uint64
		var hasPos bool
		err := r.children(seek, func(id uint32, v []byte) error {
			switch id {
			case ebmlIDSeekID:
				target = v
			case ebmlIDSeekPosition:
				pos, hasPos = ebmlUint(v)
			}
			return nil
		})
		if err != nil || !hasPos {
			return err
		}
		matchID, ok := want[string(target)]
		if !ok {
			return nil
		}
		if _, seen := found[matchID]; seen {
			return nil
		}
		if pos >= uint64(segment.size) {
			return r.invalid("seek position past the segment")
		}
		found[matchID] = segment.start + int64(pos)
		return nil
	})
	return found, err
}

// matroskaChapterElement reads a Chapters element, at most
// maxChapterFileBytes, and picks its chapters as chapter XML's are picked.
// Only Chapters, EditionEntry, ChapterAtom and ChapterDisplay are entered, so
// the depth read is fixed; a nested ChapterAtom (a sub-chapter) is skipped
// whole.
func (r *containerReader) matroskaChapterElement(e ebmlElement) ([]Chapter, error) {
	b, err := r.body(e, maxChapterFileBytes)
	if err != nil {
		return nil, err
	}
	var editions []matroskaEdition
	err = r.children(b, func(id uint32, body []byte) error {
		if id != ebmlIDEditionEntry {
			return nil
		}
		edition, err := r.matroskaEdition(body)
		editions = append(editions, edition)
		return err
	})
	if err != nil {
		return nil, err
	}
	chapters, err := pickMatroskaChapters(editions)
	if err != nil {
		return nil, r.invalid(err.Error())
	}
	return chapters, nil
}

// matroskaEdition reads one EditionEntry: its flags and its top-level atoms,
// refusing more than maxChapters of them.
func (r *containerReader) matroskaEdition(b []byte) (matroskaEdition, error) {
	var edition matroskaEdition
	err := r.children(b, func(id uint32, body []byte) error {
		switch id {
		case ebmlIDEditionFlagHidden:
			v, _ := ebmlUint(body)
			edition.hidden = v != 0
		case ebmlIDEditionFlagDefault:
			v, _ := ebmlUint(body)
			edition.isDefault = v != 0
		case ebmlIDChapterAtom:
			if len(edition.atoms) == maxChapters {
				return r.invalid("too many chapters")
			}
			atom, err := r.matroskaAtom(body)
			edition.atoms = append(edition.atoms, atom)
			return err
		}
		return nil
	})
	return edition, err
}

// matroskaAtom reads one ChapterAtom: its start, its flags, and the first
// ChapString of its first ChapterDisplay as its title.
func (r *containerReader) matroskaAtom(b []byte) (matroskaAtom, error) {
	atom := matroskaAtom{enabled: true}
	hasTitle := false
	err := r.children(b, func(id uint32, body []byte) error {
		switch id {
		case ebmlIDChapterTimeStart:
			ns, ok := ebmlUint(body)
			atom.startMs = int64(ns / 1_000_000)
			atom.hasStart = ok && ns/1_000_000 <= maxChapterMs
		case ebmlIDChapterFlagHidden:
			v, _ := ebmlUint(body)
			atom.hidden = v != 0
		case ebmlIDChapterFlagEnabled:
			v, _ := ebmlUint(body)
			atom.enabled = v != 0
		case ebmlIDChapterDisplay:
			if hasTitle {
				return nil
			}
			hasTitle = true
			return r.children(body, func(id uint32, s []byte) error {
				if id == ebmlIDChapString && atom.title == "" {
					atom.title = string(bytes.TrimRight(s, "\x00"))
				}
				return nil
			})
		}
		return nil
	})
	return atom, err
}
