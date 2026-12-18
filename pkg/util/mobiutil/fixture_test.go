package mobiutil_test

// cspell:ignore epubutil mobiutil palmdb palmdoc exth huff cdic fdst indx tagx idxt cncx kf8 filepos recindex pagebreak mbp

import (
	"bytes"
	"encoding/binary"
	"fmt"
)

// tinyPNG and tinyJPEG are minimal valid raster image headers/payloads for tests.
var (
	tinyPNG  = []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n', 0, 0, 0, 0}
	tinyJPEG = []byte{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 'J', 'F', 'I', 'F', 0x00, 0x01}
)

type exthEntry struct {
	typ uint32
	val []byte
}

func exthString(typ uint32, s string) exthEntry {
	return exthEntry{typ: typ, val: []byte(s)}
}

func exthU32(typ uint32, v uint32) exthEntry {
	var b [4]byte
	binary.BigEndian.PutUint32(b[:], v)
	return exthEntry{typ: typ, val: b[:]}
}

// buildPalmDB packages records into a valid PalmDB container with BOOK/MOBI header.
func buildPalmDB(name string, records [][]byte) []byte {
	var hdr [78]byte
	copy(hdr[0:32], name)
	copy(hdr[60:64], "BOOK")
	copy(hdr[64:68], "MOBI")
	binary.BigEndian.PutUint16(hdr[76:78], uint16(len(records)))

	tableEnd := 78 + len(records)*8 + 2 // +2 standard gap bytes
	var out bytes.Buffer
	out.Write(hdr[:])

	off := uint32(tableEnd)
	for i, rec := range records {
		var entry [8]byte
		binary.BigEndian.PutUint32(entry[0:4], off)
		entry[4] = 0
		entry[5] = byte(i >> 16)
		entry[6] = byte(i >> 8)
		entry[7] = byte(i)
		out.Write(entry[:])
		off += uint32(len(rec))
	}
	out.Write([]byte{0, 0})
	for _, rec := range records {
		out.Write(rec)
	}
	return out.Bytes()
}

type headerOpts struct {
	compression     uint16
	textLength      uint32
	textRecordCount uint16
	recordSize      uint16
	encryptionType  uint16
	textEncoding    uint32
	fileVersion     uint32
	fullName        string
	locale          uint32
	firstImageIndex uint32
	huffOffset      uint32
	huffCount       uint32
	fdstOffset      uint32
	fdstCount       uint32
	extraDataFlags  uint16
	ncxIndex        uint32
	fragIndex       uint32
	skelIndex       uint32
	exth            []exthEntry
}

func buildMOBIHeaderRecord(o headerOpts) []byte {
	if o.compression == 0 {
		o.compression = 1
	}
	if o.recordSize == 0 {
		o.recordSize = 4096
	}
	if o.textEncoding == 0 {
		o.textEncoding = 65001
	}
	if o.fileVersion == 0 {
		o.fileVersion = 6
	}
	if o.firstImageIndex == 0 {
		o.firstImageIndex = 0xFFFFFFFF
	}
	if o.huffOffset == 0 {
		o.huffOffset = 0xFFFFFFFF
	}
	if o.fdstOffset == 0 {
		o.fdstOffset = 0xFFFFFFFF
	}
	if o.ncxIndex == 0 {
		o.ncxIndex = 0xFFFFFFFF
	}
	if o.fragIndex == 0 {
		o.fragIndex = 0xFFFFFFFF
	}
	if o.skelIndex == 0 {
		o.skelIndex = 0xFFFFFFFF
	}

	const mobiHdrLen = 248 // covers up to offset 16+248 = 264 (includes skelIndex at 252)
	buf := make([]byte, 16+mobiHdrLen)

	// PalmDOC header (0..16)
	binary.BigEndian.PutUint16(buf[0:2], o.compression)
	binary.BigEndian.PutUint32(buf[4:8], o.textLength)
	binary.BigEndian.PutUint16(buf[8:10], o.textRecordCount)
	binary.BigEndian.PutUint16(buf[10:12], o.recordSize)
	binary.BigEndian.PutUint16(buf[12:14], o.encryptionType)

	// MOBI header (16..264)
	copy(buf[16:20], "MOBI")
	binary.BigEndian.PutUint32(buf[20:24], mobiHdrLen)
	binary.BigEndian.PutUint32(buf[24:28], 2) // Mobipocket Book
	binary.BigEndian.PutUint32(buf[28:32], o.textEncoding)
	binary.BigEndian.PutUint32(buf[36:40], o.fileVersion)
	binary.BigEndian.PutUint32(buf[92:96], o.locale)
	binary.BigEndian.PutUint32(buf[108:112], o.firstImageIndex)
	binary.BigEndian.PutUint32(buf[112:116], o.huffOffset)
	binary.BigEndian.PutUint32(buf[116:120], o.huffCount)
	if len(o.exth) > 0 {
		binary.BigEndian.PutUint32(buf[128:132], 0x40)
	}
	if o.fileVersion >= 8 {
		binary.BigEndian.PutUint32(buf[192:196], o.fdstOffset)
		binary.BigEndian.PutUint32(buf[196:200], o.fdstCount)
	}
	binary.BigEndian.PutUint16(buf[242:244], o.extraDataFlags)
	binary.BigEndian.PutUint32(buf[244:248], o.ncxIndex)
	if o.fileVersion >= 8 {
		binary.BigEndian.PutUint32(buf[248:252], o.fragIndex)
		binary.BigEndian.PutUint32(buf[252:256], o.skelIndex)
	}

	// EXTH section
	if len(o.exth) > 0 {
		var exth bytes.Buffer
		exth.WriteString("EXTH")
		exth.Write(make([]byte, 8)) // placeholder length & count
		for _, e := range o.exth {
			var rh [8]byte
			binary.BigEndian.PutUint32(rh[0:4], e.typ)
			binary.BigEndian.PutUint32(rh[4:8], uint32(8+len(e.val)))
			exth.Write(rh[:])
			exth.Write(e.val)
		}
		for exth.Len()%4 != 0 {
			exth.WriteByte(0)
		}
		eb := exth.Bytes()
		binary.BigEndian.PutUint32(eb[4:8], uint32(len(eb)))
		binary.BigEndian.PutUint32(eb[8:12], uint32(len(o.exth)))
		buf = append(buf, eb...)
	}

	if o.fullName != "" {
		fnOff := uint32(len(buf))
		buf = append(buf, []byte(o.fullName)...)
		buf = append(buf, 0, 0)
		binary.BigEndian.PutUint32(buf[84:88], fnOff)
		binary.BigEndian.PutUint32(buf[88:92], uint32(len(o.fullName)))
	}
	return buf
}

// compressPalmDOC encodes data using PalmDOC LZ77 (exercising literal bytes,
// space+char pairs, literal runs, and LZ77 distance/length back-references).
func compressPalmDOC(data []byte) []byte {
	var out bytes.Buffer
	for i := 0; i < len(data); {
		// Try LZ77 back-reference (length 3..10, distance 1..2047).
		bestDist, bestLen := 0, 0
		maxDist := min(i, 2047)
		for dist := 1; dist <= maxDist; dist++ {
			maxL := min(10, len(data)-i)
			l := 0
			for l < maxL && data[i-dist+l] == data[i+l] {
				l++
			}
			if l > bestLen {
				bestDist, bestLen = dist, l
			}
		}
		if bestLen >= 3 {
			pair := uint16(0x8000) | (uint16(bestDist) << 3) | uint16(bestLen-3)
			out.WriteByte(byte(pair >> 8))
			out.WriteByte(byte(pair))
			i += bestLen
			continue
		}
		// Space + printable ASCII pair (0xC0..0xFF).
		if data[i] == ' ' && i+1 < len(data) && data[i+1] >= 0x40 && data[i+1] <= 0x7F {
			out.WriteByte(data[i+1] ^ 0x80)
			i += 2
			continue
		}
		b := data[i]
		if b == 0x00 || (b >= 0x09 && b <= 0x7F) {
			out.WriteByte(b)
			i++
		} else {
			// Literal run for high/control bytes.
			runLen := 1
			for runLen < 8 && i+runLen < len(data) {
				c := data[i+runLen]
				if c >= 0x09 && c <= 0x7F {
					break
				}
				runLen++
			}
			out.WriteByte(byte(runLen))
			out.Write(data[i : i+runLen])
			i += runLen
		}
	}
	return out.Bytes()
}

// buildHuffCDIC builds a valid HUFF record, CDIC record, and encodes a text
// payload with fixed 8-bit terminal codes (for every byte 0..255) plus a
// 9-bit extended code for a recursive CDIC phrase (to test BOTH dict1 terminal
// and dict2 extended + recursive CDIC decoding!).
func buildHuffCDIC(phraseText string) (huffRec, cdicRec []byte, encode func([]byte) []byte) {
	// Entries 0..255: literal single bytes 0x00..0xFF (isFinal = 1).
	// Entry 256: literal phraseText (isFinal = 1).
	// Entry 257: recursive HUFF-encoded reference to entry 256 (isFinal = 0).
	//
	// Code assignment (big-endian Huffman tree):
	// - 9-bit codes 0x000 (000000000) -> entry 257 (recursive!)
	// - 9-bit codes 0x001 (000000001) -> entry 256 (phrase!)
	// Wait: let's keep codes prefix-free!
	// Prefix '0' (top bit 0) -> 9-bit codes:
	//   0_00000000 (0) -> idx 257 (maxCode9 - 0 => maxCode9 = 257)
	//   0_00000001 (1) -> idx 256 (257 - 1 = 256)
	//   0_00000010 (2) .. 0_11111111 (255) -> idx 255..2
	// Actually simpler: make ALL 258 entries 9-bit codes!
	// 9-bit code space has 512 codes (0..511):
	//   minCode9 = 512 - 258 = 254, maxCode9 = 511.
	//   code c in [254..511] maps to index = 511 - c in [0..257]!
	// Wait: let's ALSO include a 1-bit terminal code so we exercise BOTH dict1
	// terminal (term=1) AND dict2 extended (term=0)!
	// Prefix-free assignment:
	//   - 1-bit code '1' (prefix 1): terminal! maps to entry 0 (' ' space!).
	//     dict1[128..255]: codeLen=1, term=1, maxCode=1 -> idx = 1 - 1 = 0!
	//   - 10-bit codes starting with '0' (top bit 0, values 254..511 -> 258 codes):
	//     dict1[0..127]: codeLen=10, term=0, maxCode=0!
	//     dict2[codeLen=10]: vMin = 254, vMax = 511!
	//     code c in [254..511] -> idx = 511 - c in [0..257]!
	//     Let:
	//       idx 0 = " " (used by 1-bit code '1')
	//       idx 1..256 = literal bytes 0x00..0xFF (idx = int(b) + 1)
	//       idx 257 = recursive HUFF entry encoding phraseText!
	// Verify prefix-free:
	//   - 1-bit code starts with bit 1 (byte >= 0x80).
	//   - 10-bit codes 254..511 in 10 bits are 00_11111110..01_11111111 (top bit is ALWAYS 0, byte < 0x80)!
	//   - Zero overlap!

	huffRec = make([]byte, 24+1024+256)
	copy(huffRec[0:4], "HUFF")
	binary.BigEndian.PutUint32(huffRec[4:8], 24)
	binary.BigEndian.PutUint32(huffRec[8:12], 24)       // offset1 = 24
	binary.BigEndian.PutUint32(huffRec[12:16], 24+1024) // offset2 = 1048

	// dict1
	for i := range 256 {
		var v uint32
		if i >= 128 {
			// 1-bit terminal code '1' -> maxCode=1, term=0x80, codeLen=1
			v = (1 << 8) | 0x80 | 1
		} else {
			// Extended 10-bit code
			v = 10
		}
		binary.BigEndian.PutUint32(huffRec[24+i*4:], v)
	}
	// dict2: codeLen 1..32 -> set codeLen 10: vMin=254, vMax=511
	for cl := 1; cl <= 32; cl++ {
		base := 24 + 1024 + (cl-1)*8
		if cl == 10 {
			binary.BigEndian.PutUint32(huffRec[base:base+4], 254)
			binary.BigEndian.PutUint32(huffRec[base+4:base+8], 511)
		} else {
			binary.BigEndian.PutUint32(huffRec[base:base+4], 0xFFFFFFFF)
			binary.BigEndian.PutUint32(huffRec[base+4:base+8], 0)
		}
	}

	writeBits := func(codes []struct {
		val uint32
		nb  int
	}) []byte {
		var out []byte
		var cur byte
		used := 0
		for _, c := range codes {
			for bit := c.nb - 1; bit >= 0; bit-- {
				cur = (cur << 1) | byte((c.val>>uint(bit))&1)
				used++
				if used == 8 {
					out = append(out, cur)
					cur, used = 0, 0
				}
			}
		}
		if used > 0 {
			cur <<= uint(8 - used)
			out = append(out, cur)
		}
		return out
	}

	encodeRaw := func(data []byte) []byte {
		var codes []struct {
			val uint32
			nb  int
		}
		for _, b := range data {
			if b == ' ' {
				codes = append(codes, struct {
					val uint32
					nb  int
				}{1, 1})
			} else {
				idx := uint32(b) + 1
				codes = append(codes, struct {
					val uint32
					nb  int
				}{511 - idx, 10})
			}
		}
		return writeBits(codes)
	}

	// Build CDIC entries: 258 entries (entryBits = 9 -> 512 slots).
	const numPhrases = 258
	const entryBits = 9
	entries := make([][]byte, numPhrases)
	isFinal := make([]bool, numPhrases)
	entries[0], isFinal[0] = []byte(" "), true
	for b := range 256 {
		entries[b+1], isFinal[b+1] = []byte{byte(b)}, true
	}
	// Entry 257 is a recursive HUFF-encoded payload of phraseText!
	entries[257], isFinal[257] = encodeRaw([]byte(phraseText)), false

	const cdicHdrLen = 16
	var cdic bytes.Buffer
	var chdr [cdicHdrLen]byte
	copy(chdr[0:4], "CDIC")
	binary.BigEndian.PutUint32(chdr[4:8], cdicHdrLen)
	binary.BigEndian.PutUint32(chdr[8:12], numPhrases)
	binary.BigEndian.PutUint32(chdr[12:16], entryBits)
	cdic.Write(chdr[:])

	var payload bytes.Buffer
	offs := make([]uint16, numPhrases)
	baseOff := numPhrases * 2
	for i := range numPhrases {
		offs[i] = uint16(baseOff + payload.Len())
		rawLen := uint16(len(entries[i]))
		if isFinal[i] {
			rawLen |= 0x8000
		}
		var bh [2]byte
		binary.BigEndian.PutUint16(bh[:], rawLen)
		payload.Write(bh[:])
		payload.Write(entries[i])
	}
	for _, o := range offs {
		var ob [2]byte
		binary.BigEndian.PutUint16(ob[:], o)
		cdic.Write(ob[:])
	}
	cdic.Write(payload.Bytes())
	cdicRec = cdic.Bytes()

	encode = func(data []byte) []byte {
		var codes []struct {
			val uint32
			nb  int
		}
		phrase := []byte(phraseText)
		for i := 0; i < len(data); {
			if len(phrase) > 0 && bytes.HasPrefix(data[i:], phrase) {
				// Emit entry 257 (recursive!).
				codes = append(codes, struct {
					val uint32
					nb  int
				}{511 - 257, 10})
				i += len(phrase)
				continue
			}
			b := data[i]
			if b == ' ' {
				codes = append(codes, struct {
					val uint32
					nb  int
				}{1, 1})
			} else {
				codes = append(codes, struct {
					val uint32
					nb  int
				}{511 - (uint32(b) + 1), 10})
			}
			i++
		}
		return writeBits(codes)
	}
	return huffRec, cdicRec, encode
}

func writeForwardVWI(buf *bytes.Buffer, v uint64) {
	var chunks [10]byte
	n := 0
	for {
		chunks[n] = byte(v & 0x7F)
		n++
		v >>= 7
		if v == 0 {
			break
		}
	}
	for i := n - 1; i >= 0; i-- {
		b := chunks[i]
		if i == 0 {
			b |= 0x80
		}
		buf.WriteByte(b)
	}
}

type testTagDef struct {
	tag, numValues, bitmask, eof uint8
}

type testINDXEntry struct {
	name string
	ctrl []byte
	vals []uint64
}

// buildINDX builds a primary INDX record, one secondary INDX record, and an
// optional CNCX record from the given TAGX definitions and entries.
func buildINDX(defs []testTagDef, numCtrl int, entries []testINDXEntry, cncxStrings []string) ([][]byte, []uint64) {
	// Build CNCX record if strings provided.
	var cncxRec []byte
	var cncxOffs []uint64
	if len(cncxStrings) > 0 {
		var cb bytes.Buffer
		for _, s := range cncxStrings {
			cncxOffs = append(cncxOffs, uint64(cb.Len()))
			writeForwardVWI(&cb, uint64(len(s)))
			cb.WriteString(s)
		}
		cncxRec = cb.Bytes()
	}

	// Primary INDX (192-byte header + TAGX).
	primary := make([]byte, 192)
	copy(primary[0:4], "INDX")
	binary.BigEndian.PutUint32(primary[4:8], 192)
	binary.BigEndian.PutUint32(primary[20:24], 1)     // 1 secondary INDX record
	binary.BigEndian.PutUint32(primary[24:28], 65001) // UTF-8
	if len(cncxRec) > 0 {
		binary.BigEndian.PutUint32(primary[48:52], 1) // 1 CNCX record
	}
	binary.BigEndian.PutUint32(primary[180:184], 192) // tagxOffset = 192

	var tagx bytes.Buffer
	tagx.WriteString("TAGX")
	var th [8]byte
	binary.BigEndian.PutUint32(th[0:4], uint32(12+len(defs)*4))
	binary.BigEndian.PutUint32(th[4:8], uint32(numCtrl))
	tagx.Write(th[:])
	for _, d := range defs {
		tagx.Write([]byte{d.tag, d.numValues, d.bitmask, d.eof})
	}
	primary = append(primary, tagx.Bytes()...)

	// Secondary INDX (192-byte header + entries + IDXT).
	var sec bytes.Buffer
	secHdr := make([]byte, 192)
	copy(secHdr[0:4], "INDX")
	binary.BigEndian.PutUint32(secHdr[4:8], 192)
	binary.BigEndian.PutUint32(secHdr[20:24], uint32(len(entries)))
	sec.Write(secHdr)

	entryOffs := make([]uint16, len(entries))
	for i, e := range entries {
		entryOffs[i] = uint16(sec.Len())
		sec.WriteByte(byte(len(e.name)))
		sec.WriteString(e.name)
		sec.Write(e.ctrl)
		for _, v := range e.vals {
			writeForwardVWI(&sec, v)
		}
	}
	idxtOff := uint32(sec.Len())
	sec.WriteString("IDXT")
	for _, o := range entryOffs {
		var ob [2]byte
		binary.BigEndian.PutUint16(ob[:], o)
		sec.Write(ob[:])
	}
	secBytes := sec.Bytes()
	binary.BigEndian.PutUint32(secBytes[16:20], idxtOff)

	recs := [][]byte{primary, secBytes}
	if len(cncxRec) > 0 {
		recs = append(recs, cncxRec)
	}
	return recs, cncxOffs
}

func buildFDST(flows [][2]uint32) []byte {
	buf := make([]byte, 12+len(flows)*8)
	copy(buf[0:4], "FDST")
	binary.BigEndian.PutUint32(buf[4:8], 12)
	binary.BigEndian.PutUint32(buf[8:12], uint32(len(flows)))
	for i, f := range flows {
		binary.BigEndian.PutUint32(buf[12+i*8:], f[0])
		binary.BigEndian.PutUint32(buf[16+i*8:], f[1])
	}
	return buf
}

// buildSyntheticAZW3 constructs a complete KF8 (AZW3) book with two chapters
// (reconstructed from skeletons + fragments), a CSS flow, an embedded PNG
// image + JPEG cover, a cross-chapter kindle:pos:fid link, and a nested NCX TOC.
func buildSyntheticAZW3(compression uint16, encrypted bool) []byte {
	// Skeleton 0: <html><head><link rel="stylesheet" href="kindle:flow:0001"/></head><body></body></html>
	// Insert fragment 0 right before </body>!
	skel0Head := `<html><head><link rel="stylesheet" href="kindle:flow:0001"/></head><body>`
	skel0Tail := `</body></html>`
	skel0 := skel0Head + skel0Tail
	frag0 := `<h1>Chapter One</h1><p class="lead">Hello KF8 world.</p><p><img src="kindle:embed:0002" alt="Diagram"/></p><p><a href="kindle:pos:fid:0001:off:0000000000">Go to Two</a></p>`

	skel1Head := `<html><body>`
	skel1Tail := `</body></html>`
	skel1 := skel1Head + skel1Tail
	frag1 := `<h1>Chapter Two</h1><p>Second chapter text.</p>`

	cssFlow := `.lead { font-style: italic; }`

	// Flow 0 concatenates skel0, frag0, skel1, frag1.
	var flow0 bytes.Buffer
	s0Off := uint32(flow0.Len())
	flow0.WriteString(skel0)
	f0Off := uint32(flow0.Len())
	flow0.WriteString(frag0)
	s1Off := uint32(flow0.Len())
	flow0.WriteString(skel1)
	f1Off := uint32(flow0.Len())
	flow0.WriteString(frag1)

	flow0End := uint32(flow0.Len())
	flow1Start := flow0End
	flow0.WriteString(cssFlow)
	flow1End := uint32(flow0.Len())

	allText := flow0.Bytes()
	var textRec []byte
	switch compression {
	case 2:
		textRec = compressPalmDOC(allText)
	default:
		textRec = allText
	}

	// Build FDST.
	fdstRec := buildFDST([][2]uint32{{0, flow0End}, {flow1Start, flow1End}})

	// Build Skeleton INDX: tag 1 (fragCount, 1 val, mask 0x01), tag 6 (start+len, 2 vals, mask 0x02).
	skelDefs := []testTagDef{
		{tag: 1, numValues: 1, bitmask: 0x01, eof: 0},
		{tag: 6, numValues: 2, bitmask: 0x02, eof: 0},
		{eof: 1},
	}
	skelEntries := []testINDXEntry{
		{name: "SKEL0000000000", ctrl: []byte{0x03}, vals: []uint64{1, uint64(s0Off), uint64(len(skel0))}},
		{name: "SKEL0000000001", ctrl: []byte{0x03}, vals: []uint64{1, uint64(s1Off), uint64(len(skel1))}},
	}
	skelRecs, _ := buildINDX(skelDefs, 1, skelEntries, nil)

	// Build Fragment INDX: tag 2 (aid cncx), tag 3 (fileNum), tag 4 (seqNum), tag 6 (start+len).
	fragDefs := []testTagDef{
		{tag: 2, numValues: 1, bitmask: 0x01, eof: 0},
		{tag: 3, numValues: 1, bitmask: 0x02, eof: 0},
		{tag: 4, numValues: 1, bitmask: 0x04, eof: 0},
		{tag: 6, numValues: 2, bitmask: 0x08, eof: 0},
		{eof: 1},
	}
	// Fragment names are decimal insertPos inside Flow 0!
	insert0 := fmt.Sprintf("%010d", int(s0Off)+len(skel0Head))
	insert1 := fmt.Sprintf("%010d", int(s1Off)+len(skel1Head))
	fragEntries := []testINDXEntry{
		{name: insert0, ctrl: []byte{0x0F}, vals: []uint64{0, 0, 0, uint64(f0Off), uint64(len(frag0))}},
		{name: insert1, ctrl: []byte{0x0F}, vals: []uint64{0, 1, 0, uint64(f1Off), uint64(len(frag1))}},
	}
	_, cncxOffs := buildINDX(fragDefs, 1, fragEntries, []string{"aid-0", "aid-1"})
	// Patch CNCX offsets properly by rebuilding with actual offsets.
	fragEntries[0].vals[0] = cncxOffs[0]
	fragEntries[1].vals[0] = cncxOffs[1]
	fragRecs, _ := buildINDX(fragDefs, 1, fragEntries, []string{"aid-0", "aid-1"})

	// Build NCX INDX: tag 3 (label cncx), tag 4 (depth), tag 6 (fid+off), tag 21 (parent).
	ncxDefs := []testTagDef{
		{tag: 3, numValues: 1, bitmask: 0x01, eof: 0},
		{tag: 4, numValues: 1, bitmask: 0x02, eof: 0},
		{tag: 6, numValues: 2, bitmask: 0x04, eof: 0},
		{tag: 21, numValues: 1, bitmask: 0x08, eof: 0},
		{eof: 1},
	}
	ncxLabels := []string{"Chapter One", "Chapter Two"}
	_, labelOffs := buildINDX(ncxDefs, 1, nil, ncxLabels)
	ncxEntries := []testINDXEntry{
		{name: "000", ctrl: []byte{0x07}, vals: []uint64{labelOffs[0], 0, 0, 0}},
		{name: "001", ctrl: []byte{0x0F}, vals: []uint64{labelOffs[1], 1, 1, 0, 0}},
	}
	ncxRecs, _ := buildINDX(ncxDefs, 1, ncxEntries, ncxLabels)

	// Record layout:
	// 0: KF8 Header
	// 1: textRec
	// 2: FDST
	// 3..4: skelRecs (2)
	// 5..7: fragRecs (3)
	// 8..10: ncxRecs (3)
	// 11: tinyJPEG (image index 1, coverOffset = 0)
	// 12: tinyPNG  (image index 2, kindle:embed:0002)
	fdstIdx := uint32(2)
	skelIdx := uint32(3)
	fragIdx := skelIdx + uint32(len(skelRecs))
	ncxIdx := fragIdx + uint32(len(fragRecs))
	firstImgIdx := ncxIdx + uint32(len(ncxRecs))

	encType := uint16(0)
	if encrypted {
		encType = 2
	}
	hdrRec := buildMOBIHeaderRecord(headerOpts{
		compression:     compression,
		textLength:      uint32(len(allText)),
		textRecordCount: 1,
		recordSize:      4096,
		encryptionType:  encType,
		textEncoding:    65001,
		fileVersion:     8,
		fullName:        "KF8 Title",
		firstImageIndex: firstImgIdx,
		fdstOffset:      fdstIdx,
		fdstCount:       2,
		skelIndex:       skelIdx,
		fragIndex:       fragIdx,
		ncxIndex:        ncxIdx,
		exth: []exthEntry{
			exthString(503, "The KF8 Novel"),
			exthString(100, "Ada Lovelace"),
			exthString(101, "Analytical Press"),
			exthString(103, "<p>A <b>bold</b> description.</p>"),
			exthString(104, "9780123456789"),
			exthString(106, "2026-01-15"),
			exthString(524, "en"),
			exthU32(201, 0), // cover = image record firstImageIndex + 0 (tinyJPEG)
		},
	})

	records := [][]byte{hdrRec, textRec, fdstRec}
	records = append(records, skelRecs...)
	records = append(records, fragRecs...)
	records = append(records, ncxRecs...)
	records = append(records, tinyJPEG, tinyPNG)
	return buildPalmDB("KF8_Novel", records)
}

// buildSyntheticMOBI6 builds an older MOBI6 book with two chapters split by
// <mbp:pagebreak/>, a cross-chapter filepos link, an embedded recindex image,
// and optional compression (1=none, 2=PalmDOC, 17480=HUFF/CDIC).
func buildSyntheticMOBI6(compression uint16, encrypted bool) []byte {
	ch1Prefix := `<html><body><h1>First Part</h1><p>Start reading. `
	// Placeholder for link — we compute exact byte offset of ch2Anchor below.
	linkTmpl := `<a filepos="%010d">Jump ahead</a></p><p><img recindex="00002" alt="Map"/></p><mbp:pagebreak/>`
	ch2Head := `<h2>Second Part</h2>`
	ch2Body := `<p>Destination paragraph.</p></body></html>`

	// Calculate exact offset of ch2Body inside the decompressed HTML stream.
	linkSample := fmt.Sprintf(linkTmpl, 0)
	targetOff := len(ch1Prefix) + len(linkSample) + len(ch2Head)
	fullHTML := ch1Prefix + fmt.Sprintf(linkTmpl, targetOff) + ch2Head + ch2Body

	var textRecs [][]byte
	var huffRecs [][]byte
	switch compression {
	case 1:
		// Split across 2 records to test multi-record streaming.
		mid := len(fullHTML) / 2
		textRecs = [][]byte{[]byte(fullHTML[:mid]), []byte(fullHTML[mid:])}
	case 2:
		mid := len(fullHTML) / 2
		textRecs = [][]byte{compressPalmDOC([]byte(fullHTML[:mid])), compressPalmDOC([]byte(fullHTML[mid:]))}
	case 17480:
		huff, cdic, enc := buildHuffCDIC("Destination paragraph.")
		huffRecs = [][]byte{huff, cdic}
		textRecs = [][]byte{enc([]byte(fullHTML))}
	}

	firstImgIdx := uint32(1 + len(textRecs))
	huffOff := uint32(0xFFFFFFFF)
	huffCnt := uint32(0)
	if len(huffRecs) > 0 {
		huffOff = firstImgIdx + 2 // after the 2 image records
		huffCnt = uint32(len(huffRecs))
	}

	encType := uint16(0)
	if encrypted {
		encType = 2
	}
	hdrRec := buildMOBIHeaderRecord(headerOpts{
		compression:     compression,
		textLength:      uint32(len(fullHTML)),
		textRecordCount: uint16(len(textRecs)),
		recordSize:      4096,
		encryptionType:  encType,
		textEncoding:    65001,
		fileVersion:     6,
		fullName:        "MOBI6 Fallback Title",
		locale:          0x09, // English
		firstImageIndex: firstImgIdx,
		huffOffset:      huffOff,
		huffCount:       huffCnt,
		exth: []exthEntry{
			exthString(503, "Old Mobi Tale"),
			exthString(100, "Herman Melville"),
			exthString(524, "en-US"),
			exthU32(201, 0), // cover = tinyJPEG
		},
	})

	records := [][]byte{hdrRec}
	records = append(records, textRecs...)
	records = append(records, tinyJPEG, tinyPNG)
	records = append(records, huffRecs...)
	return buildPalmDB("Old_Mobi", records)
}

// buildSyntheticComboMOBIAndKF8 builds a dual-format combo file with a MOBI6
// section at record 0, shared images before BOUNDARY, and a KF8 section after
// BOUNDARY pointed to by EXTH 121.
func buildSyntheticComboMOBIAndKF8() []byte {
	mobi6HTML := []byte(`<html><body><p>Legacy MOBI6 fallback.</p></body></html>`)

	// KF8 section records (relative to kf8Base):
	skelHead := `<html><body>`
	skelTail := `</body></html>`
	skel := skelHead + skelTail
	frag := `<h1>Combo KF8 Chapter</h1><p>Modern KF8 content with <img src="kindle:embed:0002" alt="Shared"/></p>`
	flow0 := skel + frag
	fdstRec := buildFDST([][2]uint32{{0, uint32(len(flow0))}})

	skelDefs := []testTagDef{
		{tag: 1, numValues: 1, bitmask: 0x01, eof: 0},
		{tag: 6, numValues: 2, bitmask: 0x02, eof: 0},
		{eof: 1},
	}
	skelRecs, _ := buildINDX(skelDefs, 1, []testINDXEntry{
		{name: "SKEL0", ctrl: []byte{0x03}, vals: []uint64{1, 0, uint64(len(skel))}},
	}, nil)

	fragDefs := []testTagDef{
		{tag: 3, numValues: 1, bitmask: 0x01, eof: 0},
		{tag: 6, numValues: 2, bitmask: 0x02, eof: 0},
		{eof: 1},
	}
	fragRecs, _ := buildINDX(fragDefs, 1, []testINDXEntry{
		{name: fmt.Sprintf("%010d", len(skelHead)), ctrl: []byte{0x03}, vals: []uint64{0, uint64(len(skel)), uint64(len(frag))}},
	}, nil)

	// Layout:
	// 0: MOBI6 header (EXTH 121 = kf8Base = 5, firstImageIndex = 2, coverOffset = 0)
	// 1: MOBI6 text
	// 2: tinyJPEG (shared cover)
	// 3: tinyPNG  (shared inline image, kindle:embed:0002)
	// 4: "BOUNDARY"
	// 5: KF8 header (base = 5; relative fdst=2, skel=3, frag=5)
	// 6: KF8 text
	// 7: FDST
	// 8..9: skelRecs
	// 10..11: fragRecs
	const kf8Base = uint32(5)
	mobi6Hdr := buildMOBIHeaderRecord(headerOpts{
		compression:     1,
		textLength:      uint32(len(mobi6HTML)),
		textRecordCount: 1,
		fileVersion:     6,
		fullName:        "Combo Book",
		firstImageIndex: 2,
		exth: []exthEntry{
			exthString(503, "Combo Masterpiece"),
			exthString(100, "Grace Hopper"),
			exthU32(121, kf8Base),
			exthU32(201, 0),
		},
	})
	kf8Hdr := buildMOBIHeaderRecord(headerOpts{
		compression:     1,
		textLength:      uint32(len(flow0)),
		textRecordCount: 1,
		fileVersion:     8,
		firstImageIndex: 0xFFFFFFFF, // falls back to MOBI6's shared firstImageIndex!
		fdstOffset:      2,          // relative to kf8Base (5+2=7)
		fdstCount:       1,
		skelIndex:       3, // relative to kf8Base (5+3=8)
		fragIndex:       3 + uint32(len(skelRecs)),
		exth: []exthEntry{
			exthString(524, "en"),
		},
	})

	records := [][]byte{
		mobi6Hdr,
		mobi6HTML,
		tinyJPEG,
		tinyPNG,
		[]byte("BOUNDARY"),
		kf8Hdr,
		[]byte(flow0),
		fdstRec,
	}
	records = append(records, skelRecs...)
	records = append(records, fragRecs...)
	return buildPalmDB("Combo_Book", records)
}
