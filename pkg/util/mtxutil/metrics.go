package mtxutil

// cspell:ignore hdmx hhea hmtx maxp mtxutil Mult ppem VDMX

import "encoding/binary"

// uncompressedVersion reports whether a CTF 'hdmx' or 'VDMX' version marks
// a table MTX could not compress, which it stores as it was with its
// version v written as 0xFFFF - v.
func uncompressedVersion(v int) bool { return v > 0x7FFF }

// restoreUncompressed returns a copy of a table MTX stored uncompressed,
// with its version put back.
func restoreUncompressed(in []byte, version int) []byte {
	out := append([]byte(nil), in...)
	binary.BigEndian.PutUint16(out, uint16(0xFFFF-version))
	return out
}

// magnitudeReader reads MTX's magnitude dependent values, section 5.3: as
// many one bits as the magnitude, a zero, then a sign bit when the value is
// not zero. Bits are read least significant first.
type magnitudeReader struct {
	b   []byte
	bit int
	bad bool
}

func (m *magnitudeReader) readBit() bool {
	if m.bit >= 8*len(m.b) {
		m.bad = true
		return false
	}
	v := m.b[m.bit/8]>>(m.bit%8)&1 != 0
	m.bit++
	return v
}

func (m *magnitudeReader) value() int {
	n := 0
	for m.readBit() {
		if n++; n > 0xFFFF {
			m.bad = true
			return 0
		}
	}
	if n != 0 && m.readBit() {
		return -n
	}
	return n
}

// nextByte is the offset of the first byte the reader has not started.
func (m *magnitudeReader) nextByte() int { return (m.bit + 7) / 8 }

// decodeHdmx rebuilds 'hdmx'. Each device record's widths are stored as their
// difference from the advance width in 'hmtx' scaled to the record's size.
func decodeHdmx(in, head, maxp, hhea, hmtx []byte, limit int) ([]byte, error) {
	r := &byteReader{b: in}
	version, numRecords, recordSize := r.u16(), r.u16(), int(int32(binary.BigEndian.Uint32(r.next(4))))
	if !r.ok() {
		return nil, malformed("truncated hdmx")
	}
	if uncompressedVersion(version) {
		return restoreUncompressed(in, version), nil
	}
	if len(head) < headMinBytes || len(maxp) < maxpNumGlyphs+2 || len(hhea) < hheaMinBytes {
		return nil, malformed("hdmx without head, maxp or hhea")
	}
	numGlyphs := int(binary.BigEndian.Uint16(maxp[maxpNumGlyphs:]))
	unitsPerEm := int(binary.BigEndian.Uint16(head[headUnitsPerEm:]))
	numHMetrics := int(binary.BigEndian.Uint16(hhea[hheaNumberOfHMetric:]))
	if unitsPerEm == 0 || numHMetrics == 0 || 4*numHMetrics > len(hmtx) {
		return nil, malformed("hdmx metrics")
	}
	if recordSize < 2+numGlyphs || int64(numRecords)*int64(recordSize) > int64(limit) {
		return nil, malformed("hdmx record size")
	}
	advance := func(glyph int) int {
		return int(binary.BigEndian.Uint16(hmtx[4*min(glyph, numHMetrics-1):]))
	}
	out := make([]byte, 8+numRecords*recordSize)
	copy(out, in[:8])
	for i := range numRecords {
		copy(out[8+i*recordSize:], r.next(2)) // pixel size, maximum width
	}
	bits := &magnitudeReader{b: in[min(r.pos, len(in)):]}
	for i := range numRecords {
		record := out[8+i*recordSize:]
		ppem := int(record[0])
		for g := range numGlyphs {
			predicted := ((64*ppem*advance(g)+unitsPerEm/2)/unitsPerEm + 32) / 64
			record[2+g] = byte(predicted + bits.value())
		}
	}
	if !r.ok() || bits.bad {
		return nil, malformed("truncated hdmx")
	}
	return out, nil
}

// decodeVdmx rebuilds 'VDMX'. Its header is stored as it is; each group of
// records is stored as its multipliers and, per record, the differences
// from the predicted size, yMax and yMin.
func decodeVdmx(in []byte, limit int) ([]byte, error) {
	r := &byteReader{b: in}
	version, numRecs, numRatios := r.u16(), r.u16(), r.u16()
	if !r.ok() {
		return nil, malformed("truncated VDMX")
	}
	if uncompressedVersion(version) {
		return restoreUncompressed(in, version), nil
	}
	r.next(4 * numRatios)
	first := 0
	for i := range numRatios {
		if offset := r.u16(); i == 0 {
			first = offset
		}
	}
	if !r.ok() || numRatios == 0 || first < r.pos || first > len(in) {
		return nil, malformed("VDMX header")
	}
	out := append([]byte(nil), in[:first]...)
	r.pos = first
	for range numRecs {
		recs, yMaxMult, yMinMult := r.u16(), r.i16(), r.i16()
		if !r.ok() || len(out)+4+6*recs > limit {
			return nil, malformed("truncated VDMX group")
		}
		group := len(out)
		out = append(out, make([]byte, 4)...)
		binary.BigEndian.PutUint16(out[group:], uint16(recs))
		bits := &magnitudeReader{b: in[r.pos:]}
		predictedPPEM := 8
		for j := range recs {
			ppem := predictedPPEM + bits.value()
			yMax := (ppem*yMaxMult+1024)/2048 + bits.value()
			yMin := -((ppem*yMinMult + 1024) / 2048) + bits.value()
			out = binary.BigEndian.AppendUint16(out, uint16(ppem))
			out = binary.BigEndian.AppendUint16(out, uint16(yMax))
			out = binary.BigEndian.AppendUint16(out, uint16(yMin))
			if j == 0 {
				out[group+2] = byte(ppem)
			}
			out[group+3] = byte(ppem)
			predictedPPEM = ppem + 1
		}
		if bits.bad {
			return nil, malformed("truncated VDMX group")
		}
		r.pos += bits.nextByte()
	}
	return out, nil
}
