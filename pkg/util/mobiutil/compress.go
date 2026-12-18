package mobiutil

// cspell:ignore huff cdic palmdoc mobiutil

import (
	"encoding/binary"
	"fmt"
	"io"
	"sort"
)

const maxHuffDepth = 32

// huffEntry is one decoded entry of HUFF dict1.
type huffEntry struct {
	codeLen uint8
	term    bool
	maxCode uint32
}

// cdicRecord holds one validated CDIC dictionary record.
type cdicRecord struct {
	data      []byte
	headerLen int
	offsets   []uint16
}

// huffDecoder holds the HUFF/CDIC tables needed to decompress text records
// with compression = 17480.
type huffDecoder struct {
	dict1      [256]huffEntry
	minCode    [33]uint64
	maxCodeRaw [33]uint64
	entryBits  uint
	numPhrases uint32
	cdicRecs   []cdicRecord
}

// loadHuffCDIC reads the HUFF record at huffIdx and the following CDIC
// records, enforcing strict bounds on every offset, count, and size.
func loadHuffCDIC(src io.ReaderAt, records []pdbRecord, huffIdx, huffCount int) (*huffDecoder, error) {
	if huffCount < 2 || huffCount > MaxHuffRecords {
		return nil, fmt.Errorf("%w: invalid HUFF/CDIC record count %d", ErrMalformed, huffCount)
	}
	if huffIdx < 0 || huffIdx+huffCount > len(records) {
		return nil, fmt.Errorf("%w: HUFF/CDIC records [%d, %d) out of range", ErrMalformed, huffIdx, huffIdx+huffCount)
	}

	huffData, err := readRecord(src, records[huffIdx], MaxHuffRecordBytes)
	if err != nil {
		return nil, err
	}
	if len(huffData) < 24 || string(huffData[0:4]) != "HUFF" {
		return nil, fmt.Errorf("%w: invalid HUFF header", ErrMalformed)
	}
	hdrLen := binary.BigEndian.Uint32(huffData[4:8])
	off1 := binary.BigEndian.Uint32(huffData[8:12])
	off2 := binary.BigEndian.Uint32(huffData[12:16])
	if hdrLen < 24 || uint64(off1)+1024 > uint64(len(huffData)) || uint64(off2)+256 > uint64(len(huffData)) {
		return nil, fmt.Errorf("%w: HUFF table offsets out of bounds", ErrMalformed)
	}

	h := &huffDecoder{}
	for i := range 256 {
		v := binary.BigEndian.Uint32(huffData[int(off1)+i*4:])
		h.dict1[i] = huffEntry{
			codeLen: uint8(v & 0x1F),
			term:    v&0x80 != 0,
			maxCode: v >> 8,
		}
	}
	for codeLen := 1; codeLen <= 32; codeLen++ {
		base := int(off2) + (codeLen-1)*8
		vMin := uint64(binary.BigEndian.Uint32(huffData[base : base+4]))
		vMax := uint64(binary.BigEndian.Uint32(huffData[base+4 : base+8]))
		shift := uint(32 - codeLen)
		h.minCode[codeLen] = vMin << shift
		h.maxCodeRaw[codeLen] = vMax
	}

	cdicCount := huffCount - 1
	h.cdicRecs = make([]cdicRecord, 0, cdicCount)
	collected := uint32(0)
	for i := range cdicCount {
		cdicData, err := readRecord(src, records[huffIdx+1+i], MaxHuffRecordBytes)
		if err != nil {
			return nil, err
		}
		if len(cdicData) < 16 || string(cdicData[0:4]) != "CDIC" {
			return nil, fmt.Errorf("%w: invalid CDIC header at record %d", ErrMalformed, huffIdx+1+i)
		}
		cHdrLen := binary.BigEndian.Uint32(cdicData[4:8])
		phrases := binary.BigEndian.Uint32(cdicData[8:12])
		bits := binary.BigEndian.Uint32(cdicData[12:16])
		if cHdrLen < 16 || uint64(cHdrLen) > uint64(len(cdicData)) {
			return nil, fmt.Errorf("%w: invalid CDIC header length %d", ErrMalformed, cHdrLen)
		}
		if bits == 0 || bits > 18 {
			return nil, fmt.Errorf("%w: invalid CDIC entry bits %d", ErrMalformed, bits)
		}
		if phrases > MaxCDICEntries {
			return nil, fmt.Errorf("%w: CDIC phrases %d exceeds limit %d", ErrTooLarge, phrases, MaxCDICEntries)
		}
		if i == 0 {
			h.numPhrases = phrases
			h.entryBits = uint(bits)
		} else if phrases != h.numPhrases || uint(bits) != h.entryBits {
			return nil, fmt.Errorf("%w: inconsistent CDIC header parameters", ErrMalformed)
		}

		perRecord := uint32(1) << h.entryBits
		n := uint32(0)
		if collected < h.numPhrases {
			n = min(perRecord, h.numPhrases-collected)
		}
		if uint64(cHdrLen)+uint64(n)*2 > uint64(len(cdicData)) {
			return nil, fmt.Errorf("%w: CDIC offset table exceeds record length", ErrMalformed)
		}
		offs := make([]uint16, n)
		for j := range n {
			offs[j] = binary.BigEndian.Uint16(cdicData[int(cHdrLen)+int(j)*2:])
		}
		collected += n
		h.cdicRecs = append(h.cdicRecs, cdicRecord{
			data:      cdicData,
			headerLen: int(cHdrLen),
			offsets:   offs,
		})
	}
	return h, nil
}

// decompress decodes one HUFF/CDIC-compressed text record into a slice bounded
// by maxOut bytes.
func (h *huffDecoder) decompress(src []byte, maxOut int) ([]byte, error) {
	if maxOut > MaxTextRecordBytes {
		maxOut = MaxTextRecordBytes
	}
	limit := min(maxOut, max(len(src)*MaxRatio, 4096))
	dst := make([]byte, 0, min(limit, 4096))
	if err := h.decodeInto(src, &dst, limit, 0); err != nil {
		return nil, err
	}
	return dst, nil
}

func (h *huffDecoder) decodeInto(src []byte, dst *[]byte, limit, depth int) error {
	if depth > maxHuffDepth {
		return fmt.Errorf("%w: HUFF/CDIC recursion depth exceeded", ErrMalformed)
	}
	totalBits := len(src) * 8
	bitPos := 0
	for bitPos < totalBits {
		code := peek32(src, bitPos)
		t1 := h.dict1[code>>24]
		codeLen := int(t1.codeLen)
		var idx uint64
		if t1.term {
			if codeLen == 0 || codeLen > 8 {
				return fmt.Errorf("%w: invalid HUFF terminal code length %d", ErrMalformed, codeLen)
			}
			prefix := uint64(code >> uint(32-codeLen))
			if prefix > uint64(t1.maxCode) {
				return fmt.Errorf("%w: HUFF terminal code out of range", ErrMalformed)
			}
			idx = uint64(t1.maxCode) - prefix
		} else {
			if codeLen == 0 {
				codeLen = 1
			}
			for codeLen < 32 && uint64(code) < h.minCode[codeLen] {
				codeLen++
			}
			if codeLen < 1 || codeLen > 32 {
				return fmt.Errorf("%w: invalid HUFF extended code length %d", ErrMalformed, codeLen)
			}
			prefix := uint64(code >> uint(32-codeLen))
			maxCode := h.maxCodeRaw[codeLen]
			if prefix > maxCode {
				return fmt.Errorf("%w: HUFF extended code out of range", ErrMalformed)
			}
			idx = maxCode - prefix
		}
		if bitPos+codeLen > totalBits {
			// Trailing zero padding bits at end of byte-aligned stream.
			break
		}
		bitPos += codeLen

		if idx >= uint64(h.numPhrases) {
			return fmt.Errorf("%w: HUFF dictionary index %d out of range", ErrMalformed, idx)
		}
		cdicIdx := int(idx >> h.entryBits)
		localIdx := int(idx & ((uint64(1) << h.entryBits) - 1))
		if cdicIdx >= len(h.cdicRecs) || localIdx >= len(h.cdicRecs[cdicIdx].offsets) {
			return fmt.Errorf("%w: CDIC slice index out of range", ErrMalformed)
		}
		cr := h.cdicRecs[cdicIdx]
		entryPos := cr.headerLen + int(cr.offsets[localIdx])
		if entryPos+2 > len(cr.data) {
			return fmt.Errorf("%w: CDIC entry header out of bounds", ErrMalformed)
		}
		rawLen := binary.BigEndian.Uint16(cr.data[entryPos : entryPos+2])
		byteLen := int(rawLen & 0x7FFF)
		isFinal := rawLen&0x8000 != 0
		if entryPos+2+byteLen > len(cr.data) {
			return fmt.Errorf("%w: CDIC entry payload out of bounds", ErrMalformed)
		}
		payload := cr.data[entryPos+2 : entryPos+2+byteLen]
		if isFinal {
			if len(*dst)+len(payload) > limit {
				return fmt.Errorf("%w: decompressed HUFF record exceeds limit", ErrTooLarge)
			}
			*dst = append(*dst, payload...)
		} else {
			if err := h.decodeInto(payload, dst, limit, depth+1); err != nil {
				return err
			}
		}
	}
	return nil
}

// peek32 reads up to 32 big-endian bits starting at bitPos, right-padded with 0.
func peek32(src []byte, bitPos int) uint32 {
	bytePos := bitPos >> 3
	bitOff := uint(bitPos & 7)
	var v uint64
	for i := range 5 {
		v <<= 8
		if bytePos+i < len(src) {
			v |= uint64(src[bytePos+i])
		}
	}
	return uint32((v << bitOff) >> 8)
}

// stripTrailingBytes removes MOBI extra trailing data entries (extraRecordDataFlags)
// from the end of a compressed text record before decompression.
func stripTrailingBytes(data []byte, flags uint16) []byte {
	if flags == 0 || len(data) == 0 {
		return data
	}
	// Process high bits (15 down to 1): each set bit denotes a trailing entry
	// whose size (including its own backward-encoded VWI) sits at the end.
	for bit := uint(15); bit >= 1; bit-- {
		if flags&(1<<bit) == 0 {
			continue
		}
		if len(data) == 0 {
			return nil
		}
		size := 0
		shift := uint(0)
		for i := len(data) - 1; i >= 0 && shift < 28; i-- {
			b := data[i]
			size |= int(b&0x7F) << shift
			shift += 7
			if b&0x80 != 0 {
				break
			}
		}
		if size <= 0 || size > len(data) {
			return nil
		}
		data = data[:len(data)-size]
	}
	// Bit 0: multibyte character overlap count in low 2 bits of last byte + 1.
	if flags&0x0001 != 0 && len(data) > 0 {
		n := int(data[len(data)-1]&0x03) + 1
		if n > len(data) {
			return nil
		}
		data = data[:len(data)-n]
	}
	return data
}

// decompressPalmDOC decodes a PalmDOC (LZ77) compressed record into a slice
// bounded by maxOut bytes and MaxRatio.
func decompressPalmDOC(src []byte, maxOut int) ([]byte, error) {
	if maxOut > MaxTextRecordBytes {
		maxOut = MaxTextRecordBytes
	}
	limit := min(maxOut, max(len(src)*MaxRatio, 4096))
	dst := make([]byte, 0, min(limit, 4096))
	for i := 0; i < len(src); {
		b := src[i]
		i++
		switch {
		case b == 0x00 || (b >= 0x09 && b <= 0x7F):
			if len(dst)+1 > limit {
				return nil, fmt.Errorf("%w: PalmDOC record exceeds limit", ErrTooLarge)
			}
			dst = append(dst, b)
		case b >= 0x01 && b <= 0x08:
			n := int(b)
			if i+n > len(src) {
				return nil, fmt.Errorf("%w: truncated PalmDOC literal run", ErrMalformed)
			}
			if len(dst)+n > limit {
				return nil, fmt.Errorf("%w: PalmDOC record exceeds limit", ErrTooLarge)
			}
			dst = append(dst, src[i:i+n]...)
			i += n
		case b >= 0x80 && b <= 0xBF:
			if i >= len(src) {
				return nil, fmt.Errorf("%w: truncated PalmDOC distance-length pair", ErrMalformed)
			}
			pair := (uint16(b) << 8) | uint16(src[i])
			i++
			dist := int((pair >> 3) & 0x07FF)
			length := int(pair&0x0007) + 3
			if dist == 0 || dist > len(dst) {
				return nil, fmt.Errorf("%w: invalid PalmDOC back-reference distance %d (have %d)", ErrMalformed, dist, len(dst))
			}
			if len(dst)+length > limit {
				return nil, fmt.Errorf("%w: PalmDOC record exceeds limit", ErrTooLarge)
			}
			for range length {
				dst = append(dst, dst[len(dst)-dist])
			}
		default: // 0xC0..0xFF: space + (b ^ 0x80)
			if len(dst)+2 > limit {
				return nil, fmt.Errorf("%w: PalmDOC record exceeds limit", ErrTooLarge)
			}
			dst = append(dst, ' ', b^0x80)
		}
	}
	return dst, nil
}

// readTextRecord reads and decompresses the text record at 0-based textIdx.
func (b *Book) readTextRecord(src io.ReaderAt, textIdx int) ([]byte, error) {
	if textIdx < 0 || textIdx >= b.header.textRecordCount {
		return nil, fmt.Errorf("%w: text record %d out of range", ErrMalformed, textIdx)
	}
	pdbIdx := b.header.baseRecord + 1 + textIdx
	if pdbIdx < 0 || pdbIdx >= len(b.records) {
		return nil, fmt.Errorf("%w: PDB record %d out of range", ErrMalformed, pdbIdx)
	}
	raw, err := readRecord(src, b.records[pdbIdx], MaxRawTextRecordBytes)
	if err != nil {
		return nil, err
	}
	raw = stripTrailingBytes(raw, b.header.extraDataFlags)
	maxOut := max(b.header.recordSize, 4096)
	if maxOut > MaxTextRecordBytes {
		maxOut = MaxTextRecordBytes
	}
	switch b.header.compression {
	case compressionNone:
		if len(raw) > maxOut {
			return nil, fmt.Errorf("%w: uncompressed text record exceeds limit", ErrTooLarge)
		}
		return raw, nil
	case compressionPalmDOC:
		return decompressPalmDOC(raw, maxOut)
	case compressionHuff:
		if b.huff == nil {
			return nil, fmt.Errorf("%w: missing HUFF/CDIC tables", ErrMalformed)
		}
		return b.huff.decompress(raw, maxOut)
	default:
		return nil, fmt.Errorf("%w: unsupported compression %d", ErrMalformed, b.header.compression)
	}
}

// textStreamReader streams a half-open byte range [pos, end) from a Book's
// decompressed text stream, reading and decompressing at most one PDB text
// record into memory at a time.
type textStreamReader struct {
	src    io.ReaderAt
	book   *Book
	pos    int64
	end    int64
	recIdx int
	buf    []byte
	bufOff int
}

func newTextStreamReader(src io.ReaderAt, book *Book, start, end int64) *textStreamReader {
	if start < 0 {
		start = 0
	}
	if end < start {
		end = start
	}
	total := book.textStreamLen()
	if end > total {
		end = total
	}
	if start > end {
		start = end
	}
	// Binary-search recordOffs for the record containing start.
	recIdx := 0
	if len(book.recordOffs) > 1 && start < total {
		// Find largest i where recordOffs[i] <= start.
		recIdx = sort.Search(len(book.recordOffs)-1, func(i int) bool {
			return book.recordOffs[i+1] > start
		})
	}
	return &textStreamReader{
		src:    src,
		book:   book,
		pos:    start,
		end:    end,
		recIdx: recIdx,
	}
}

func (b *Book) textStreamLen() int64 {
	if len(b.recordOffs) == 0 {
		return 0
	}
	return b.recordOffs[len(b.recordOffs)-1]
}

func (r *textStreamReader) Read(p []byte) (int, error) {
	if r.pos >= r.end {
		return 0, io.EOF
	}
	for r.bufOff >= len(r.buf) {
		if r.recIdx >= r.book.header.textRecordCount || r.recIdx+1 >= len(r.book.recordOffs) {
			return 0, io.EOF
		}
		data, err := r.book.readTextRecord(r.src, r.recIdx)
		if err != nil {
			return 0, err
		}
		recStart := r.book.recordOffs[r.recIdx]
		recEnd := r.book.recordOffs[r.recIdx+1]
		wantLen := int(recEnd - recStart)
		if len(data) > wantLen {
			data = data[:wantLen]
		}
		skip := int(r.pos - recStart)
		if skip < 0 {
			skip = 0
		}
		if skip > len(data) {
			skip = len(data)
		}
		r.buf = data[skip:]
		r.bufOff = 0
		r.recIdx++
		if len(r.buf) == 0 && r.pos >= r.end {
			return 0, io.EOF
		}
	}
	remain := r.end - r.pos
	avail := len(r.buf) - r.bufOff
	n := min(len(p), avail)
	if int64(n) > remain {
		n = int(remain)
	}
	copy(p[:n], r.buf[r.bufOff:r.bufOff+n])
	r.bufOff += n
	r.pos += int64(n)
	return n, nil
}
