package mtxutil

// cspell:ignore cmap CTF DSIG fpgm Glyf glyf Hdmx hdmx hhea hmtx loca Loca LTSH maxp mtxutil PCLT sfnt Sfnt Vdmx vdmx VDMX

import (
	"encoding/binary"
	"slices"
)

// byteReader reads big-endian values from a decoded block. Past the end it
// reads zeros and records that it ran out; callers check ok before they
// trust what they read.
type byteReader struct {
	b   []byte
	pos int
	bad bool
}

func (r *byteReader) ok() bool { return !r.bad }

func (r *byteReader) next(n int) []byte {
	if n < 0 || n > len(r.b)-r.pos {
		r.bad = true
		r.pos = len(r.b)
		return make([]byte, max(n, 0))
	}
	p := r.b[r.pos : r.pos+n]
	r.pos += n
	return p
}

func (r *byteReader) u8() int  { return int(r.next(1)[0]) }
func (r *byteReader) u16() int { return int(binary.BigEndian.Uint16(r.next(2))) }
func (r *byteReader) i16() int { return int(int16(binary.BigEndian.Uint16(r.next(2)))) }

// u255 reads a 255USHORT.
func (r *byteReader) u255() int {
	switch code := r.u8(); code {
	case 253:
		return r.u16()
	case 255:
		return 253 + r.u8()
	case 254:
		return 506 + r.u8()
	default:
		return code
	}
}

// s255 reads a 255SHORT.
func (r *byteReader) s255() int {
	code := r.u8()
	if code == 253 {
		return r.i16()
	}
	sign := 1
	if code == 250 {
		sign = -1
		code = r.u8()
	}
	switch code {
	case 255:
		return sign * (250 + r.u8())
	case 254:
		return sign * (500 + r.u8())
	default:
		return sign * code
	}
}

// sfnt layout constants: the offset table, a table record, and the fields
// rebuilding reads or patches.
const (
	sfntHeaderBytes     = 12
	sfntRecordBytes     = 16
	headCheckSumAdjust  = 8
	headUnitsPerEm      = 18
	headIndexToLoc      = 50
	headMinBytes        = 54
	maxpNumGlyphs       = 4
	hheaNumberOfHMetric = 34
	hheaMinBytes        = 36
	checkSumMagic       = 0xB1B0AFBA
	shortLocaMax        = 0x1FFFE
)

// tableOrder is the order tables are written in, where present: the
// OpenType recommendation for TrueType fonts. It keeps OS/2, which a
// reader checks the license in, near the front.
var tableOrder = []string{
	"head", "hhea", "maxp", "OS/2", "hmtx", "LTSH", "VDMX", "hdmx", "cmap",
	"fpgm", "prep", "cvt ", "loca", "glyf", "kern", "name", "post", "gasp", "PCLT", "DSIG",
}

type sfntTable struct {
	tag  string
	data []byte
}

// buildSfnt rebuilds a TrueType font from the three CTF blocks: the font
// with its 'glyf', 'cvt ', 'hdmx' and 'VDMX' tables re-encoded and 'loca'
// left empty, then the glyphs' push data and their instructions.
func buildSfnt(b1, b2, b3 []byte, limit int) ([]byte, error) {
	if len(b1) < sfntHeaderBytes {
		return nil, malformed("no table directory")
	}
	n := int(binary.BigEndian.Uint16(b1[4:6]))
	if n == 0 || sfntHeaderBytes+n*sfntRecordBytes > len(b1) {
		return nil, malformed("table directory out of range")
	}
	tables := make([]sfntTable, n)
	byTag := map[string]int{}
	for i := range n {
		rec := b1[sfntHeaderBytes+i*sfntRecordBytes:]
		tag := string(rec[0:4])
		off, size := int64(binary.BigEndian.Uint32(rec[8:12])), int64(binary.BigEndian.Uint32(rec[12:16]))
		if off+size > int64(len(b1)) {
			return nil, malformed("table " + tag + " out of range")
		}
		if _, dup := byTag[tag]; dup {
			return nil, malformed("table " + tag + " repeated")
		}
		byTag[tag] = i
		tables[i] = sfntTable{tag: tag, data: b1[off : off+size]}
	}
	table := func(tag string) []byte {
		if i, ok := byTag[tag]; ok {
			return tables[i].data
		}
		return nil
	}

	head, maxp := table("head"), table("maxp")
	if _, ok := byTag["glyf"]; ok {
		if len(head) < headMinBytes || len(maxp) < maxpNumGlyphs+2 {
			return nil, malformed("glyf without head or maxp")
		}
		if _, ok := byTag["loca"]; !ok {
			return nil, malformed("glyf without loca")
		}
		numGlyphs := int(binary.BigEndian.Uint16(maxp[maxpNumGlyphs:]))
		glyf, loca, err := buildGlyf(table("glyf"), b2, b3, numGlyphs, limit)
		if err != nil {
			return nil, err
		}
		head = slices.Clone(head)
		longLoca := binary.BigEndian.Uint16(head[headIndexToLoc:]) != 0 || len(glyf) > shortLocaMax
		binary.BigEndian.PutUint16(head[headIndexToLoc:], 0)
		if longLoca {
			binary.BigEndian.PutUint16(head[headIndexToLoc:], 1)
		}
		tables[byTag["head"]].data = head
		tables[byTag["glyf"]].data = glyf
		tables[byTag["loca"]].data = encodeLoca(loca, longLoca)
	}
	if i, ok := byTag["cvt "]; ok {
		cvt, err := decodeCvt(tables[i].data)
		if err != nil {
			return nil, err
		}
		tables[i].data = cvt
	}
	if i, ok := byTag["hdmx"]; ok {
		hdmx, err := decodeHdmx(tables[i].data, head, maxp, table("hhea"), table("hmtx"), limit)
		if err != nil {
			return nil, err
		}
		tables[i].data = hdmx
	}
	if i, ok := byTag["VDMX"]; ok {
		vdmx, err := decodeVdmx(tables[i].data, limit)
		if err != nil {
			return nil, err
		}
		tables[i].data = vdmx
	}
	return writeSfnt(b1[:sfntHeaderBytes], tables, limit)
}

// writeSfnt lays the tables out after a fresh directory, in tableOrder and
// then directory order, each padded to four bytes, and sets the checksums.
func writeSfnt(header []byte, tables []sfntTable, limit int) ([]byte, error) {
	size := sfntHeaderBytes + len(tables)*sfntRecordBytes
	for _, t := range tables {
		size += (len(t.data) + 3) &^ 3
	}
	if size > limit {
		return nil, ErrTooLarge
	}
	order := make([]int, len(tables))
	for i := range order {
		order[i] = i
	}
	rank := func(tag string) int {
		if r := slices.Index(tableOrder, tag); r >= 0 {
			return r
		}
		return len(tableOrder)
	}
	slices.SortStableFunc(order, func(a, b int) int { return rank(tables[a].tag) - rank(tables[b].tag) })

	out := make([]byte, size)
	copy(out, header)
	offset := sfntHeaderBytes + len(tables)*sfntRecordBytes
	headAt := -1
	for _, i := range order {
		t := tables[i]
		copy(out[offset:], t.data)
		rec := out[sfntHeaderBytes+i*sfntRecordBytes:]
		copy(rec[0:4], t.tag)
		if t.tag == "head" && len(t.data) >= headMinBytes {
			headAt = offset
			binary.BigEndian.PutUint32(out[offset+headCheckSumAdjust:], 0)
		}
		binary.BigEndian.PutUint32(rec[4:8], checkSum(out[offset:offset+(len(t.data)+3)&^3]))
		binary.BigEndian.PutUint32(rec[8:12], uint32(offset))
		binary.BigEndian.PutUint32(rec[12:16], uint32(len(t.data)))
		offset += (len(t.data) + 3) &^ 3
	}
	if headAt >= 0 {
		binary.BigEndian.PutUint32(out[headAt+headCheckSumAdjust:], checkSumMagic-checkSum(out))
	}
	return out, nil
}

func checkSum(b []byte) uint32 {
	var sum uint32
	for i := 0; i+4 <= len(b); i += 4 {
		sum += binary.BigEndian.Uint32(b[i:])
	}
	return sum
}

func encodeLoca(loca []int, long bool) []byte {
	if long {
		out := make([]byte, 4*len(loca))
		for i, o := range loca {
			binary.BigEndian.PutUint32(out[4*i:], uint32(o))
		}
		return out
	}
	out := make([]byte, 2*len(loca))
	for i, o := range loca {
		binary.BigEndian.PutUint16(out[2*i:], uint16(o/2))
	}
	return out
}

// decodeCvt rebuilds 'cvt ': a count, then each value as its difference
// from the one before, in one to three bytes.
func decodeCvt(in []byte) ([]byte, error) {
	r := &byteReader{b: in}
	n := r.u16()
	out := make([]byte, 0, 2*n)
	value := int16(0)
	for range n {
		var delta int
		switch code := r.u8(); {
		case code < 238:
			delta = code
		case code >= 248:
			delta = r.u8() + (code-247)*238
		case code >= 239:
			delta = -(r.u8() + (code-239)*238)
		default:
			delta = r.i16()
		}
		value += int16(delta)
		out = binary.BigEndian.AppendUint16(out, uint16(value))
	}
	if !r.ok() {
		return nil, malformed("truncated cvt")
	}
	return out, nil
}
