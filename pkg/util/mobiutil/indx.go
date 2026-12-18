package mobiutil

// cspell:ignore indx tagx idxt cncx fdst kf8 epubutil mobiutil

import (
	"encoding/binary"
	"fmt"
	"io"
	"math/bits"
	"sort"
	"strconv"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/epubutil"
)

const maxTagxControlBytes = 64

// tagDef is one 4-byte entry of a TAGX table.
type tagDef struct {
	tag       uint8
	numValues uint8
	bitmask   uint8
	eof       uint8
}

// indxEntry is one decoded record from a secondary INDX section.
type indxEntry struct {
	name string
	tags map[uint8][]uint64
}

// indxTable is a parsed primary INDX + secondary INDX + CNCX string table.
type indxTable struct {
	encoding uint32
	entries  []indxEntry
	cncx     [][]byte
}

// cncxString resolves a CNCX byte offset into a decoded string.
func (t *indxTable) cncxString(off uint64) string {
	recIdx := int(off >> 16)
	pos := int(off & 0xFFFF)
	if recIdx < 0 || recIdx >= len(t.cncx) {
		return ""
	}
	rec := t.cncx[recIdx]
	if pos >= len(rec) {
		return ""
	}
	slen, consumed, ok := readForwardVWI(rec, pos)
	if !ok || consumed == 0 {
		return ""
	}
	start := pos + consumed
	end := uint64(start) + slen
	if end > uint64(len(rec)) || slen > MaxFieldBytes*4 {
		return ""
	}
	return decodeText(rec[start:end], t.encoding)
}

// readINDX parses the primary INDX record at primaryIdx, its secondary INDX
// records, and any trailing CNCX string records, enforcing all package bounds.
func readINDX(src io.ReaderAt, records []pdbRecord, primaryIdx int, defaultEnc uint32) (*indxTable, error) {
	if primaryIdx < 0 || primaryIdx >= len(records) {
		return nil, fmt.Errorf("%w: INDX index %d out of range", ErrMalformed, primaryIdx)
	}
	primary, err := readRecord(src, records[primaryIdx], MaxINDXRecordBytes)
	if err != nil {
		return nil, err
	}
	if len(primary) < 52 || string(primary[0:4]) != "INDX" {
		return nil, fmt.Errorf("%w: invalid INDX header", ErrMalformed)
	}
	hdrLen := binary.BigEndian.Uint32(primary[4:8])
	if hdrLen < 52 || uint64(hdrLen) > uint64(len(primary)) {
		return nil, fmt.Errorf("%w: invalid INDX header length %d", ErrMalformed, hdrLen)
	}
	secCount := binary.BigEndian.Uint32(primary[20:24])
	enc := binary.BigEndian.Uint32(primary[24:28])
	if enc != encodingCP1252 && enc != encodingUTF8 {
		enc = defaultEnc
	}
	cncxCount := binary.BigEndian.Uint32(primary[48:52])
	if secCount > MaxINDXRecords || cncxCount > MaxINDXRecords || uint64(secCount)+uint64(cncxCount) > MaxINDXRecords {
		return nil, fmt.Errorf("%w: INDX record count (%d+%d) exceeds limit %d", ErrTooLarge, secCount, cncxCount, MaxINDXRecords)
	}
	if uint64(primaryIdx)+1+uint64(secCount)+uint64(cncxCount) > uint64(len(records)) {
		return nil, fmt.Errorf("%w: INDX secondary/CNCX records exceed PDB record count", ErrMalformed)
	}

	// Parse TAGX section if present.
	var numCtrl int
	var tagDefs []tagDef
	tagxOff := uint32(0)
	if hdrLen >= 184 && len(primary) >= 184 {
		tagxOff = binary.BigEndian.Uint32(primary[180:184])
	}
	if tagxOff > 0 && uint64(tagxOff)+12 <= uint64(len(primary)) && string(primary[tagxOff:tagxOff+4]) == "TAGX" {
		tagxLen := binary.BigEndian.Uint32(primary[tagxOff+4 : tagxOff+8])
		ctrlBytes := binary.BigEndian.Uint32(primary[tagxOff+8 : tagxOff+12])
		if tagxLen < 12 || uint64(tagxOff)+uint64(tagxLen) > uint64(len(primary)) || (tagxLen-12)%4 != 0 {
			return nil, fmt.Errorf("%w: invalid TAGX length %d", ErrMalformed, tagxLen)
		}
		if ctrlBytes > maxTagxControlBytes {
			return nil, fmt.Errorf("%w: TAGX control bytes %d exceeds limit", ErrTooLarge, ctrlBytes)
		}
		numCtrl = int(ctrlBytes)
		numDefs := (tagxLen - 12) / 4
		tagDefs = make([]tagDef, numDefs)
		for i := range numDefs {
			base := int(tagxOff) + 12 + int(i)*4
			tagDefs[i] = tagDef{
				tag:       primary[base],
				numValues: primary[base+1],
				bitmask:   primary[base+2],
				eof:       primary[base+3],
			}
		}
	}

	tbl := &indxTable{encoding: enc}

	// Read secondary INDX records.
	for i := range secCount {
		rec, err := readRecord(src, records[primaryIdx+1+int(i)], MaxINDXRecordBytes)
		if err != nil {
			return nil, err
		}
		if len(rec) < 24 || string(rec[0:4]) != "INDX" {
			return nil, fmt.Errorf("%w: invalid secondary INDX record", ErrMalformed)
		}
		idxtStart := binary.BigEndian.Uint32(rec[16:20])
		entryCount := binary.BigEndian.Uint32(rec[20:24])
		if entryCount == 0 {
			continue
		}
		if uint64(len(tbl.entries))+uint64(entryCount) > MaxINDXEntries {
			return nil, fmt.Errorf("%w: INDX entries exceed limit %d", ErrTooLarge, MaxINDXEntries)
		}
		if uint64(idxtStart)+4+uint64(entryCount)*2 > uint64(len(rec)) || string(rec[idxtStart:idxtStart+4]) != "IDXT" {
			return nil, fmt.Errorf("%w: invalid IDXT table in INDX record", ErrMalformed)
		}
		offs := make([]int, entryCount)
		for j := range entryCount {
			o := int(binary.BigEndian.Uint16(rec[int(idxtStart)+4+int(j)*2:]))
			if o >= int(idxtStart) {
				return nil, fmt.Errorf("%w: IDXT entry offset %d outside record", ErrMalformed, o)
			}
			offs[j] = o
		}
		for j := range int(entryCount) {
			start := offs[j]
			end := int(idxtStart)
			if j+1 < int(entryCount) && offs[j+1] > start {
				end = offs[j+1]
			}
			if start >= end {
				continue
			}
			nameLen := int(rec[start])
			if start+1+nameLen > end {
				return nil, fmt.Errorf("%w: INDX entry name exceeds bounds", ErrMalformed)
			}
			name := decodeText(rec[start+1:start+1+nameLen], enc)
			tags, err := parseTagxEntry(rec[start+1+nameLen:end], numCtrl, tagDefs)
			if err != nil {
				return nil, err
			}
			tbl.entries = append(tbl.entries, indxEntry{name: name, tags: tags})
		}
	}

	// Read CNCX string records.
	if cncxCount > 0 {
		tbl.cncx = make([][]byte, 0, cncxCount)
		base := primaryIdx + 1 + int(secCount)
		for i := range cncxCount {
			rec, err := readRecord(src, records[base+int(i)], MaxINDXRecordBytes)
			if err != nil {
				return nil, err
			}
			tbl.cncx = append(tbl.cncx, rec)
		}
	}

	return tbl, nil
}

// parseTagxEntry decodes one INDX entry's tag bytes according to TAGX.
func parseTagxEntry(data []byte, numCtrl int, defs []tagDef) (map[uint8][]uint64, error) {
	tags := map[uint8][]uint64{}
	if numCtrl == 0 || len(defs) == 0 || len(data) < numCtrl {
		return tags, nil
	}
	ctrl := data[:numCtrl]
	pos := numCtrl

	type pendingTag struct {
		tag        uint8
		valueCount uint64
		valueBytes uint64
		numValues  uint8
	}
	var pendingTags []pendingTag
	ctrlIdx := 0
	for _, d := range defs {
		if d.eof == 1 {
			ctrlIdx++
			continue
		}
		if ctrlIdx >= len(ctrl) || d.bitmask == 0 {
			continue
		}
		val := ctrl[ctrlIdx] & d.bitmask
		if val == 0 {
			continue
		}
		if val == d.bitmask {
			if bits.OnesCount8(d.bitmask) > 1 {
				valLen, consumed, ok := readForwardVWI(data, pos)
				if !ok {
					return nil, fmt.Errorf("%w: truncated TAGX variable length", ErrMalformed)
				}
				pos += consumed
				pendingTags = append(pendingTags, pendingTag{tag: d.tag, valueBytes: valLen, numValues: d.numValues})
			} else {
				pendingTags = append(pendingTags, pendingTag{tag: d.tag, valueCount: 1, numValues: d.numValues})
			}
		} else {
			shifted := uint64(val >> uint(bits.TrailingZeros8(d.bitmask)))
			pendingTags = append(pendingTags, pendingTag{tag: d.tag, valueCount: shifted, numValues: d.numValues})
		}
	}

	for _, pt := range pendingTags {
		if pt.valueBytes > 0 {
			end := uint64(pos) + pt.valueBytes
			if end > uint64(len(data)) {
				return nil, fmt.Errorf("%w: TAGX tag payload exceeds entry bounds", ErrMalformed)
			}
			for pos < int(end) {
				v, consumed, ok := readForwardVWI(data, pos)
				if !ok || pos+consumed > int(end) {
					return nil, fmt.Errorf("%w: truncated TAGX VWI", ErrMalformed)
				}
				pos += consumed
				tags[pt.tag] = append(tags[pt.tag], v)
			}
		} else {
			total := pt.valueCount * uint64(pt.numValues)
			if total > 4096 {
				return nil, fmt.Errorf("%w: TAGX value count %d exceeds bound", ErrTooLarge, total)
			}
			for range total {
				v, consumed, ok := readForwardVWI(data, pos)
				if !ok {
					return nil, fmt.Errorf("%w: truncated TAGX VWI", ErrMalformed)
				}
				pos += consumed
				tags[pt.tag] = append(tags[pt.tag], v)
			}
		}
	}
	return tags, nil
}

// readForwardVWI reads a big-endian 7-bit-per-byte variable-width integer
// terminated by a byte with bit 7 (0x80) set.
func readForwardVWI(data []byte, pos int) (val uint64, consumed int, ok bool) {
	for i := 0; i < 9 && pos+i < len(data); i++ {
		b := data[pos+i]
		val = (val << 7) | uint64(b&0x7F)
		if b&0x80 != 0 {
			return val, i + 1, true
		}
	}
	return 0, 0, false
}

// readFDST parses a KF8 FDST flow offset table.
func readFDST(src io.ReaderAt, records []pdbRecord, fdstIdx int, textLen int64) ([]byteRange, error) {
	if fdstIdx < 0 || fdstIdx >= len(records) {
		return nil, fmt.Errorf("%w: FDST index %d out of range", ErrMalformed, fdstIdx)
	}
	data, err := readRecord(src, records[fdstIdx], MaxINDXRecordBytes)
	if err != nil {
		return nil, err
	}
	if len(data) < 12 || string(data[0:4]) != "FDST" {
		return nil, fmt.Errorf("%w: invalid FDST header", ErrMalformed)
	}
	secStart := binary.BigEndian.Uint32(data[4:8])
	numFlows := binary.BigEndian.Uint32(data[8:12])
	if numFlows > MaxFDSTFlows {
		return nil, fmt.Errorf("%w: FDST flow count %d exceeds limit %d", ErrTooLarge, numFlows, MaxFDSTFlows)
	}
	if uint64(secStart)+uint64(numFlows)*8 > uint64(len(data)) {
		return nil, fmt.Errorf("%w: FDST table exceeds record length", ErrMalformed)
	}
	flows := make([]byteRange, numFlows)
	for i := range numFlows {
		base := int(secStart) + int(i)*8
		s := int64(binary.BigEndian.Uint32(data[base : base+4]))
		e := int64(binary.BigEndian.Uint32(data[base+4 : base+8]))
		if s < 0 || e < s || e > textLen {
			return nil, fmt.Errorf("%w: FDST flow %d range [%d, %d) outside text length %d", ErrMalformed, i, s, e, textLen)
		}
		flows[i] = byteRange{start: s, end: e}
	}
	return flows, nil
}

// measureTextRecords performs a single streaming pass over all text records to
// compute exact cumulative byte offsets without buffering the text stream.
func (b *Book) measureTextRecords(src io.ReaderAt) error {
	b.recordOffs = make([]int64, b.header.textRecordCount+1)
	var total int64
	for i := range b.header.textRecordCount {
		rec, err := b.readTextRecord(src, i)
		if err != nil {
			return err
		}
		total += int64(len(rec))
		if b.header.textLength > 0 && total > b.header.textLength {
			total = b.header.textLength
		}
		if total > MaxTotalTextBytes {
			return fmt.Errorf("%w: decompressed text exceeds %d bytes", ErrTooLarge, MaxTotalTextBytes)
		}
		b.recordOffs[i+1] = total
	}
	return nil
}

// loadKF8 reads FDST flows and Skeleton + Fragment INDX tables for a KF8/AZW3
// book and builds Book.Spine.
func (b *Book) loadKF8(src io.ReaderAt) error {
	if err := b.measureTextRecords(src); err != nil {
		return err
	}
	textLen := b.textStreamLen()

	// Parse FDST flows if present; otherwise Flow 0 is the full text stream.
	if b.header.fdstRecordOffset >= 0 {
		fdstIdx := resolveMagicRecord(src, b.records, b.header.baseRecord, b.header.fdstRecordOffset, "FDST")
		if fdstIdx < 0 {
			return fmt.Errorf("%w: missing FDST record", ErrMalformed)
		}
		flows, err := readFDST(src, b.records, fdstIdx, textLen)
		if err != nil {
			return err
		}
		b.flows = flows
	} else {
		b.flows = []byteRange{{start: 0, end: textLen}}
	}
	if len(b.flows) == 0 {
		return nil
	}
	flow0Len := b.flows[0].end - b.flows[0].start

	// Parse Skeleton and Fragment INDX tables if present.
	skelIdx := resolveMagicRecord(src, b.records, b.header.baseRecord, b.header.skelIndex, "INDX")
	fragIdx := resolveMagicRecord(src, b.records, b.header.baseRecord, b.header.fragIndex, "INDX")
	if skelIdx < 0 || fragIdx < 0 {
		// Fallback: treat Flow 0 as a single chapter (if non-empty).
		if flow0Len > 0 {
			b.skeletons = []kf8Skeleton{{name: "SKEL0", start: 0, length: flow0Len}}
			b.Spine = []epubutil.SpineItem{{
				Part:      "ch/0",
				MediaType: "application/xhtml+xml",
				Linear:    true,
				Size:      flow0Len,
			}}
		}
		return nil
	}

	skelTbl, err := readINDX(src, b.records, skelIdx, b.header.textEncoding)
	if err != nil {
		return err
	}
	fragTbl, err := readINDX(src, b.records, fragIdx, b.header.textEncoding)
	if err != nil {
		return err
	}

	// Build skeleton list.
	for _, e := range skelTbl.entries {
		if len(b.skeletons) >= MaxSpine {
			break
		}
		posVals := e.tags[6]
		if len(posVals) < 2 {
			continue
		}
		start := int64(posVals[0])
		length := int64(posVals[1])
		if start < 0 || length < 0 || start+length > flow0Len {
			return fmt.Errorf("%w: KF8 skeleton range [%d, %d) outside flow 0 (%d bytes)", ErrMalformed, start, start+length, flow0Len)
		}
		fragCount := 0
		if fc := e.tags[1]; len(fc) > 0 {
			fragCount = int(fc[0])
		}
		b.skeletons = append(b.skeletons, kf8Skeleton{
			name:      e.name,
			fragCount: fragCount,
			start:     start,
			length:    length,
		})
	}

	// Build fragment list.
	hasExplicitFileNum := false
	for _, e := range fragTbl.entries {
		posVals := e.tags[6]
		if len(posVals) < 2 {
			continue
		}
		start := int64(posVals[0])
		length := int64(posVals[1])
		if start < 0 || length < 0 || start+length > flow0Len {
			return fmt.Errorf("%w: KF8 fragment range [%d, %d) outside flow 0 (%d bytes)", ErrMalformed, start, start+length, flow0Len)
		}
		insertPos, _ := strconv.ParseInt(strings.TrimSpace(e.name), 10, 64)
		fileNum := -1
		if fn := e.tags[3]; len(fn) > 0 {
			fileNum = int(fn[0])
			hasExplicitFileNum = true
		}
		seqNum := 0
		if sn := e.tags[4]; len(sn) > 0 {
			seqNum = int(sn[0])
		}
		aid := ""
		if a := e.tags[2]; len(a) > 0 {
			aid = epubutil.Clip(fragTbl.cncxString(a[0]), 128)
		}
		b.fragments = append(b.fragments, kf8Fragment{
			insertPos: insertPos,
			aid:       aid,
			fileNum:   fileNum,
			seqNum:    seqNum,
			start:     start,
			length:    length,
		})
	}

	// If fragments did not carry explicit tag 3 fileNum, assign them in order
	// using each skeleton's fragCount.
	if !hasExplicitFileNum {
		fi := 0
		for si, sk := range b.skeletons {
			for range sk.fragCount {
				if fi >= len(b.fragments) {
					break
				}
				b.fragments[fi].fileNum = si
				fi++
			}
		}
	}

	// Compute total chapter size for each skeleton and populate Spine.
	b.Spine = make([]epubutil.SpineItem, len(b.skeletons))
	sizes := make([]int64, len(b.skeletons))
	for i, sk := range b.skeletons {
		sizes[i] = sk.length
	}
	for _, fr := range b.fragments {
		if fr.fileNum >= 0 && fr.fileNum < len(sizes) {
			sizes[fr.fileNum] += fr.length
		}
	}
	for i := range b.skeletons {
		b.Spine[i] = epubutil.SpineItem{
			Part:      fmt.Sprintf("ch/%d", i),
			MediaType: "application/xhtml+xml",
			Linear:    true,
			Size:      sizes[i],
		}
	}
	return nil
}

// parseNCX builds a bounded table of contents tree from an NCX INDX record.
func (b *Book) parseNCX(src io.ReaderAt, ncxIdx int) ([]epubutil.ContentsEntry, error) {
	tbl, err := readINDX(src, b.records, ncxIdx, b.header.textEncoding)
	if err != nil {
		return nil, err
	}
	type rawEntry struct {
		title    string
		spine    int
		fragment string
		depth    int
		parent   int
		hasPar   bool
	}
	raw := make([]rawEntry, 0, min(len(tbl.entries), MaxContents))
	for _, e := range tbl.entries {
		if len(raw) >= MaxContents {
			break
		}
		title := ""
		if lbl := e.tags[3]; len(lbl) > 0 {
			title = epubutil.Clip(tbl.cncxString(lbl[0]), MaxFieldBytes)
		}
		if title == "" {
			continue
		}
		spine := -1
		fragment := ""
		if b.IsKF8 {
			if pos := e.tags[6]; len(pos) >= 1 {
				fid := int(pos[0])
				if fid >= 0 && fid < len(b.fragments) {
					fn := b.fragments[fid].fileNum
					if fn >= 0 && fn < len(b.Spine) {
						spine = fn
					}
				}
			}
			if spine < 0 {
				if off := e.tags[1]; len(off) >= 1 {
					spine = b.spineForKF8Offset(int64(off[0]))
				}
			}
		} else if off := e.tags[1]; len(off) >= 1 {
			byteOff := int64(off[0])
			if idx := b.spineForMOBI6Offset(byteOff); idx >= 0 {
				spine = idx
				if byteOff > b.chapters[idx].start {
					fragment = fmt.Sprintf("pos-%d", byteOff)
				}
			}
		}
		depth := 0
		if d := e.tags[4]; len(d) > 0 {
			depth = int(d[0])
		}
		parent := -1
		hasPar := false
		if p := e.tags[21]; len(p) > 0 && p[0] != noIndex {
			parent = int(p[0])
			hasPar = true
		}
		raw = append(raw, rawEntry{
			title: title, spine: spine, fragment: fragment,
			depth: depth, parent: parent, hasPar: hasPar,
		})
	}
	if len(raw) == 0 {
		return nil, nil
	}

	// Build nested tree respecting MaxContentsDepth.
	type node struct {
		entry    epubutil.ContentsEntry
		children []*node
		depth    int
	}
	nodes := make([]*node, len(raw))
	var roots []*node
	for i, r := range raw {
		nodes[i] = &node{
			entry: epubutil.ContentsEntry{
				Title:    r.title,
				Spine:    r.spine,
				Fragment: r.fragment,
			},
			depth: r.depth,
		}
	}
	for i, r := range raw {
		if r.hasPar && r.parent >= 0 && r.parent < i {
			p := nodes[r.parent]
			if p.depth+1 < MaxContentsDepth {
				nodes[i].depth = p.depth + 1
				p.children = append(p.children, nodes[i])
			}
		} else {
			roots = append(roots, nodes[i])
		}
	}
	var build func([]*node, int) []epubutil.ContentsEntry
	build = func(list []*node, level int) []epubutil.ContentsEntry {
		if level > MaxContentsDepth || len(list) == 0 {
			return nil
		}
		out := make([]epubutil.ContentsEntry, 0, len(list))
		for _, n := range list {
			e := n.entry
			if len(n.children) > 0 && level < MaxContentsDepth {
				e.Children = build(n.children, level+1)
			}
			out = append(out, e)
		}
		return out
	}
	return build(roots, 1), nil
}

// spineForMOBI6Offset returns the chapter index containing byteOff, or -1.
func (b *Book) spineForMOBI6Offset(byteOff int64) int {
	if len(b.chapters) == 0 || byteOff < 0 {
		return -1
	}
	idx := sort.Search(len(b.chapters), func(i int) bool {
		return b.chapters[i].end > byteOff
	})
	if idx >= len(b.chapters) {
		return len(b.chapters) - 1
	}
	return idx
}

// spineForKF8Offset maps a Flow 0 byte offset to a KF8 skeleton index, or -1.
func (b *Book) spineForKF8Offset(byteOff int64) int {
	for i, sk := range b.skeletons {
		if byteOff >= sk.start && byteOff < sk.start+sk.length {
			return i
		}
	}
	for _, fr := range b.fragments {
		if byteOff >= fr.start && byteOff < fr.start+fr.length {
			if fr.fileNum >= 0 && fr.fileNum < len(b.Spine) {
				return fr.fileNum
			}
		}
	}
	return -1
}
