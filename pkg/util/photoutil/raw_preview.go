package photoutil

// cspell:ignore IFDs MRM PRVW THMB ftyp moov eaf42b5e Fujifilm RAF MRW TTW CMT1 Jpg SOF SOI SubIFDs IIRO IIRS FUJIFILMCCD

import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"io"

	"github.com/bep/imagemeta"
)

// ErrNoRawPreview reports a camera RAW in which no embedded JPEG preview
// could be found: an unknown container, a malformed one, or one that carries
// no preview Go can decode.
var ErrNoRawPreview = errors.New("no embedded preview in RAW file")

// RawPreviewParams names a camera RAW file to find the embedded preview of.
type RawPreviewParams struct {
	// Source reads the file at an offset: a vfs.File or an os.File.
	Source io.ReaderAt
	// Size is the file's length in bytes, from Stat.
	Size int64
}

// RawPreviewResult is the largest JPEG preview a RAW file carries.
type RawPreviewResult struct {
	// Preview reads the JPEG in place inside Source; nothing is copied.
	Preview *io.SectionReader
	// Offset is where the JPEG starts in the file.
	Offset int64
	// Length is the JPEG's length in bytes.
	Length int64
	// Orientation is the EXIF orientation that turns the preview upright: the
	// RAW's own (TIFF IFD0, or CR3's CMT1), else the preview's EXIF, else 1.
	Orientation int
}

// The bounds every container walk keeps to, so a malformed file costs an
// error rather than a loop, a panic or a large allocation.
const (
	maxRawIFDs       = 64
	maxRawIFDEntries = 4096
	maxRawSubIFDs    = 64
	maxRawBoxDepth   = 64
	maxRawBoxes      = 4096
	maxRawMRWBlocks  = 64
	maxJPEGSegments  = 256
)

// The TIFF tags a RAW preview is found by, beyond those tiff_large.go names.
const (
	tiffTagJPEGOffset = 0x0201 // JPEGInterchangeFormat
	tiffTagJPEGLength = 0x0202 // JPEGInterchangeFormatLength
	rw2TagJpgFromRaw  = 0x002E // Panasonic RW2 JpgFromRaw
)

// The two Canon CR3 uuid boxes: the one inside moov holding THMB and the
// CMT1 TIFF, and the top-level one holding PRVW.
var (
	cr3CanonUUID   = []byte{0x85, 0xc0, 0xb6, 0x87, 0x82, 0x0f, 0x11, 0xe0, 0x81, 0x11, 0xf4, 0xce, 0x46, 0x2b, 0x6a, 0x48}
	cr3PreviewUUID = []byte{0xea, 0xf4, 0x2b, 0x5e, 0x1c, 0x98, 0x4b, 0x88, 0xb9, 0xfb, 0xb7, 0xdc, 0x40, 0x6e, 0x4d, 0x16}
)

// RawPreview finds the largest JPEG preview embedded in a camera RAW file,
// picking the container by its magic bytes rather than its extension: TIFF
// and its ORF and RW2 variants (CR2, NEF, ARW, DNG, PEF, ...), Fujifilm RAF,
// Minolta MRW and Canon CR3. Of several previews the one with the most pixels
// wins, then the one with the most bytes. Only the headers are read; the
// preview stays in Source and Preview reads it in place. A file with no
// preview, or one too malformed to walk, is [ErrNoRawPreview].
func RawPreview(params RawPreviewParams) (RawPreviewResult, error) {
	if params.Source == nil || params.Size < 16 {
		return RawPreviewResult{}, fmt.Errorf("%w: file is too short", ErrNoRawPreview)
	}
	var head [16]byte
	if _, err := params.Source.ReadAt(head[:], 0); err != nil {
		return RawPreviewResult{}, fmt.Errorf("%w: %w", ErrNoRawPreview, err)
	}
	s := &rawScan{ra: params.Source, size: params.Size}
	var err error
	switch {
	case isRawTIFFHeader(head[:]):
		err = s.tiff(0, params.Size)
	case bytes.HasPrefix(head[:], []byte("FUJIFILMCCD-RAW")):
		err = s.raf()
	case bytes.HasPrefix(head[:], []byte("\x00MRM")):
		err = s.mrw()
	case bytes.Equal(head[4:8], []byte("ftyp")):
		err = s.bmff(0, params.Size, 0)
	default:
		return RawPreviewResult{}, fmt.Errorf("%w: unrecognized container", ErrNoRawPreview)
	}

	best, ok := s.best()
	if !ok {
		if err != nil {
			return RawPreviewResult{}, fmt.Errorf("%w: %w", ErrNoRawPreview, err)
		}
		return RawPreviewResult{}, ErrNoRawPreview
	}
	preview := io.NewSectionReader(params.Source, best.offset, best.length)
	orientation := s.orientation
	if orientation == 0 {
		orientation = GetOrientation(preview, imagemeta.JPEG)
		if _, err := preview.Seek(0, io.SeekStart); err != nil {
			return RawPreviewResult{}, err
		}
	}
	return RawPreviewResult{Preview: preview, Offset: best.offset, Length: best.length, Orientation: orientation}, nil
}

// rawScan collects preview candidates out of one RAW file.
type rawScan struct {
	ra   io.ReaderAt
	size int64
	// orientation is the container's EXIF orientation, 0 until one is read.
	orientation int
	candidates  []rawCandidate
}

// rawCandidate is a byte range that may hold a JPEG preview.
type rawCandidate struct {
	offset, length int64
}

// rawTIFF walks the directories of one TIFF held at base in the file. Every
// offset inside it counts from base.
type rawTIFF struct {
	scan  *rawScan
	base  int64
	size  int64
	order binary.ByteOrder
	seen  map[int64]bool
	dirs  int
}

// isRawTIFFHeader reports whether head starts with a TIFF header or one of
// the variants camera makers use: Olympus ORF's IIRO and IIRS, and
// Panasonic RW2's IIU.
func isRawTIFFHeader(head []byte) bool {
	if isTIFFHeader(head) {
		return true
	}
	for _, magic := range []string{"IIRO", "IIRS", "IIU\x00"} {
		if bytes.HasPrefix(head, []byte(magic)) {
			return true
		}
	}
	return false
}

// readAt reads len(buf) bytes at off, refusing a range outside the file
// before reading it.
func (s *rawScan) readAt(buf []byte, off int64) error {
	if off < 0 || off > s.size-int64(len(buf)) {
		return fmt.Errorf("range %d+%d is outside the %d-byte file", off, len(buf), s.size)
	}
	_, err := s.ra.ReadAt(buf, off)
	return err
}

// add records a candidate the file can hold.
func (s *rawScan) add(offset, length int64) {
	if offset > 0 && length > 0 && offset <= s.size-length {
		s.candidates = append(s.candidates, rawCandidate{offset: offset, length: length})
	}
}

// best is the candidate holding a JPEG Go decodes with the most pixels, then
// the most bytes.
func (s *rawScan) best() (rawCandidate, bool) {
	var best rawCandidate
	var bestPixels int64 = -1
	for _, c := range s.candidates {
		pixels, ok := s.jpegPixels(c)
		if !ok {
			continue
		}
		if pixels > bestPixels || (pixels == bestPixels && c.length > best.length) {
			best, bestPixels = c, pixels
		}
	}
	return best, bestPixels >= 0
}

// jpegPixels reads the frame header of the JPEG c holds. It reports false
// for a range that does not start with a JPEG SOI, or whose frame is one Go
// cannot decode: a lossless JPEG is how many RAWs store the sensor data
// itself, not a preview.
func (s *rawScan) jpegPixels(c rawCandidate) (int64, bool) {
	var b [9]byte
	if err := s.readAt(b[:2], c.offset); err != nil || b[0] != 0xFF || b[1] != 0xD8 {
		return 0, false
	}
	pos, end := c.offset+2, c.offset+c.length
	for range maxJPEGSegments {
		if pos+4 > end || s.readAt(b[:4], pos) != nil || b[0] != 0xFF {
			return 0, false
		}
		switch marker := b[1]; {
		case marker == 0xFF: // fill byte
			pos++
			continue
		case marker == 0xC0 || marker == 0xC1 || marker == 0xC2: // baseline, extended, progressive
			if pos+9 > end || s.readAt(b[:9], pos) != nil {
				return 0, false
			}
			h, w := int64(binary.BigEndian.Uint16(b[5:])), int64(binary.BigEndian.Uint16(b[7:]))
			return w * h, w > 0 && h > 0
		case marker >= 0xC3 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC,
			marker == 0xD9, marker == 0xDA:
			// A frame Go has no decoder for, or the image ended or its
			// scan began with no frame header.
			return 0, false
		}
		n := int64(binary.BigEndian.Uint16(b[2:]))
		if n < 2 {
			return 0, false
		}
		pos += 2 + n
	}
	return 0, false
}

// tiff walks the TIFF held at base for length bytes: IFD0's chain and the
// SubIFDs of each directory, taking the orientation from IFD0.
func (s *rawScan) tiff(base, length int64) error {
	var head [8]byte
	if err := s.readAt(head[:], base); err != nil {
		return fmt.Errorf("tiff header: %w", err)
	}
	t := &rawTIFF{scan: s, base: base, size: length, seen: map[int64]bool{}}
	switch string(head[:2]) {
	case "II":
		t.order = binary.LittleEndian
	case "MM":
		t.order = binary.BigEndian
	default:
		return errors.New("tiff header: no byte-order mark")
	}
	return t.walk(int64(t.order.Uint32(head[4:])), 0, true)
}

// walk reads the directory chain starting at off. A broken directory ends
// its chain and is reported; candidates found before it are kept.
func (t *rawTIFF) walk(off int64, depth int, ifd0 bool) error {
	var errs []error
	for off != 0 && !t.seen[off] {
		if t.dirs >= maxRawIFDs {
			return errors.Join(append(errs, fmt.Errorf("more than %d directories", maxRawIFDs))...)
		}
		t.seen[off] = true
		t.dirs++
		next, subs, err := t.readIFD(off, ifd0)
		if err != nil {
			return errors.Join(append(errs, err)...)
		}
		ifd0 = false
		if depth < 4 {
			for _, sub := range subs {
				if err := t.walk(sub, depth+1, false); err != nil {
					errs = append(errs, err)
				}
			}
		}
		off = next
	}
	return errors.Join(errs...)
}

// readIFD reads the directory at off, records its preview candidates, and
// returns the offsets of the next directory and its SubIFDs.
func (t *rawTIFF) readIFD(off int64, ifd0 bool) (int64, []int64, error) {
	if off < 0 || off > t.size-2 {
		return 0, nil, fmt.Errorf("tiff directory at %d is outside the file", off)
	}
	var countBuf [2]byte
	if err := t.scan.readAt(countBuf[:], t.base+off); err != nil {
		return 0, nil, fmt.Errorf("tiff directory at %d: %w", off, err)
	}
	n := int64(t.order.Uint16(countBuf[:]))
	if n > maxRawIFDEntries {
		return 0, nil, fmt.Errorf("tiff directory at %d claims %d entries", off, n)
	}
	if off+2+n*12 > t.size {
		return 0, nil, fmt.Errorf("tiff directory at %d runs past the end", off)
	}
	// The next-directory offset is optional at the very end of the file.
	withNext := off+2+n*12+4 <= t.size
	buf := make([]byte, n*12, n*12+4)
	if withNext {
		buf = buf[:n*12+4]
	}
	if err := t.scan.readAt(buf, t.base+off+2); err != nil {
		return 0, nil, fmt.Errorf("tiff directory at %d: %w", off, err)
	}

	var compression, stripOffset, stripLength, jpegOffset, jpegLength int64
	var subs []int64
	for i := range n {
		e := buf[i*12 : i*12+12]
		tag, typ, count, value := t.order.Uint16(e), t.order.Uint16(e[2:]), int64(t.order.Uint32(e[4:])), e[8:12]
		switch tag {
		case tiffTagOrientation:
			if v, ok := t.scalar(typ, count, value); ok && ifd0 && v >= 1 && v <= 8 {
				t.scan.orientation = int(v)
			}
		case tiffTagCompression:
			compression, _ = t.scalar(typ, count, value)
		case tiffTagStripOffsets, tiffTagTileOffsets:
			stripOffset, _ = t.scalar(typ, count, value)
		case tiffTagStripByteCounts, tiffTagTileByteCounts:
			stripLength, _ = t.scalar(typ, count, value)
		case tiffTagJPEGOffset:
			jpegOffset, _ = t.scalar(typ, count, value)
		case tiffTagJPEGLength:
			jpegLength, _ = t.scalar(typ, count, value)
		case rw2TagJpgFromRaw:
			if typ == 7 && count > 4 { // UNDEFINED bytes stored at an offset
				t.add(int64(t.order.Uint32(value)), count)
			}
		case tiffTagSubIFDs:
			subs = t.offsets(typ, count, value)
		}
	}
	t.add(jpegOffset, jpegLength)
	if compression == 6 || compression == 7 {
		t.add(stripOffset, stripLength)
	}
	var next int64
	if withNext {
		next = int64(t.order.Uint32(buf[n*12:]))
	}
	return next, subs, nil
}

// add records a candidate at an offset inside this TIFF.
func (t *rawTIFF) add(offset, length int64) {
	if offset > 0 && length > 0 && offset <= t.size-length {
		t.scan.add(t.base+offset, length)
	}
}

// scalar reads a single SHORT or LONG value stored inline. A list (several
// strips or tiles) is not one, and has no single preview in it.
func (t *rawTIFF) scalar(typ uint16, count int64, value []byte) (int64, bool) {
	if count != 1 {
		return 0, false
	}
	switch typ {
	case 3: // SHORT
		return int64(t.order.Uint16(value)), true
	case 4, 13: // LONG, IFD
		return int64(t.order.Uint32(value)), true
	}
	return 0, false
}

// offsets reads the SubIFDs list, at most maxRawSubIFDs of it.
func (t *rawTIFF) offsets(typ uint16, count int64, value []byte) []int64 {
	if typ != 4 && typ != 13 || count < 1 {
		return nil
	}
	count = min(count, maxRawSubIFDs)
	data := value
	if count > 1 {
		at := int64(t.order.Uint32(value))
		if at < 0 || at > t.size-count*4 {
			return nil
		}
		data = make([]byte, count*4)
		if t.scan.readAt(data, t.base+at) != nil {
			return nil
		}
	}
	out := make([]int64, count)
	for i := range out {
		out[i] = int64(t.order.Uint32(data[i*4:]))
	}
	return out
}

// raf reads a Fujifilm RAF's fixed header: the JPEG's offset and length sit
// at byte 84, big-endian.
func (s *rawScan) raf() error {
	var b [8]byte
	if err := s.readAt(b[:], 84); err != nil {
		return fmt.Errorf("raf header: %w", err)
	}
	s.add(int64(binary.BigEndian.Uint32(b[:])), int64(binary.BigEndian.Uint32(b[4:])))
	return nil
}

// mrw walks a Minolta MRW's header blocks to the TTW block, which holds a
// TIFF whose offsets count from the block's start.
func (s *rawScan) mrw() error {
	var b [8]byte
	if err := s.readAt(b[:], 0); err != nil {
		return fmt.Errorf("mrw header: %w", err)
	}
	end := 8 + int64(binary.BigEndian.Uint32(b[4:]))
	if end > s.size {
		return fmt.Errorf("mrw header runs past the end")
	}
	pos := int64(8)
	for range maxRawMRWBlocks {
		if pos+8 > end {
			break
		}
		if err := s.readAt(b[:], pos); err != nil {
			return fmt.Errorf("mrw block at %d: %w", pos, err)
		}
		length := int64(binary.BigEndian.Uint32(b[4:]))
		if length > end-pos-8 {
			return fmt.Errorf("mrw block at %d runs past the header", pos)
		}
		if string(b[:4]) == "\x00TTW" {
			return s.tiff(pos+8, length)
		}
		pos += 8 + length
	}
	return errors.New("mrw: no TTW block")
}

// bmff walks the ISO-BMFF boxes between off and end, the way a Canon CR3 is
// laid out: moov's Canon uuid box holds THMB and the CMT1 TIFF, and a
// top-level uuid box holds PRVW.
func (s *rawScan) bmff(off, end int64, depth int) error {
	if depth > maxRawBoxDepth {
		return fmt.Errorf("boxes nested over %d deep", maxRawBoxDepth)
	}
	for boxes := 0; off+8 <= end; boxes++ {
		if boxes >= maxRawBoxes {
			return fmt.Errorf("more than %d boxes", maxRawBoxes)
		}
		var b [16]byte
		if err := s.readAt(b[:8], off); err != nil {
			return fmt.Errorf("box at %d: %w", off, err)
		}
		size, typ, body := int64(binary.BigEndian.Uint32(b[:])), string(b[4:8]), off+8
		switch size {
		case 0: // to the end
			size = end - off
		case 1: // 64-bit size follows
			if err := s.readAt(b[8:16], off+8); err != nil {
				return fmt.Errorf("box at %d: %w", off, err)
			}
			large := binary.BigEndian.Uint64(b[8:16])
			if large > uint64(end-off) {
				return fmt.Errorf("box at %d runs past its parent", off)
			}
			size, body = int64(large), off+16
		}
		if size < body-off || size > end-off {
			return fmt.Errorf("box at %d has size %d", off, size)
		}
		boxEnd := off + size
		var err error
		switch typ {
		case "moov":
			err = s.bmff(body, boxEnd, depth+1)
		case "uuid":
			err = s.cr3UUID(body, boxEnd, depth)
		case "THMB", "PRVW":
			// Both carry the JPEG's length at byte 20 and the JPEG at 24.
			var n [4]byte
			if off+24 <= boxEnd && s.readAt(n[:], off+20) == nil {
				if length := int64(binary.BigEndian.Uint32(n[:])); length <= boxEnd-off-24 {
					s.add(off+24, length)
				}
			}
		case "CMT1":
			err = s.tiff(body, boxEnd-body)
		}
		if err != nil {
			return err
		}
		off = boxEnd
	}
	return nil
}

// cr3UUID walks the children of a uuid box Canon writes, skipping any other.
func (s *rawScan) cr3UUID(body, end int64, depth int) error {
	var id [16]byte
	if body+16 > end {
		return nil
	}
	if err := s.readAt(id[:], body); err != nil {
		return fmt.Errorf("uuid box at %d: %w", body, err)
	}
	switch {
	case bytes.Equal(id[:], cr3CanonUUID):
		return s.bmff(body+16, end, depth+1)
	case bytes.Equal(id[:], cr3PreviewUUID):
		// Eight bytes of header come between the uuid and the PRVW box.
		return s.bmff(body+24, end, depth+1)
	}
	return nil
}
