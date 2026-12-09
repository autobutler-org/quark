package photoutil

import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"sort"

	"github.com/bep/imagemeta"
)

// MetadataPolicy is how much of a photo's EXIF a copy of it carries (#4209,
// #4177). Whatever the policy, the copy's orientation tag is 1, because its
// pixels are already upright, and it carries no maker note, embedded
// thumbnail or XMP: a maker note's offsets do not survive being moved, a
// thumbnail shows the photo as it was before an edit or a resize, and XMP can
// repeat the location this would have removed.
type MetadataPolicy string

const (
	// MetadataKeepAll keeps every EXIF tag but those every policy drops.
	MetadataKeepAll MetadataPolicy = "keep"
	// MetadataRemoveLocation drops the GPS tags.
	MetadataRemoveLocation MetadataPolicy = "remove-location"
	// MetadataRemoveLocationAndCamera drops the GPS tags and what names the
	// camera: its make, model, lens, serial numbers and owner.
	MetadataRemoveLocationAndCamera MetadataPolicy = "remove-location-camera"
)

// Valid reports whether p is one of the policies above.
func (p MetadataPolicy) Valid() bool {
	switch p {
	case MetadataKeepAll, MetadataRemoveLocation, MetadataRemoveLocationAndCamera:
		return true
	}
	return false
}

// MaxExifBytes is the most EXIF a copy carries: what one JPEG APP1 segment
// holds after its "Exif\0\0" header. A source's EXIF larger than this is not
// read, and a copy whose rewritten EXIF would be larger carries none.
const MaxExifBytes = 0xFFFF - 2 - 6

// ErrNoExif reports a source with no EXIF block [ReadExif] can find.
var ErrNoExif = errors.New("no EXIF")

// ReadExif returns the EXIF block of a JPEG, PNG or WebP read from the start
// of r: the TIFF structure, without the "Exif\0\0" header some formats put in
// front of it. It reads segment and chunk headers and seeks past the rest, so
// it costs the block itself and nothing else. A format it does not read, a
// source with no EXIF, and a block over [MaxExifBytes] are [ErrNoExif].
func ReadExif(r io.ReadSeeker, format imagemeta.ImageFormat) ([]byte, error) {
	if _, err := r.Seek(0, io.SeekStart); err != nil {
		return nil, err
	}
	var (
		block []byte
		err   error
	)
	switch format {
	case imagemeta.JPEG:
		block, err = jpegExif(r)
	case imagemeta.PNG:
		block, err = pngExif(r)
	case imagemeta.WebP:
		block, err = webpExif(r)
	default:
		return nil, ErrNoExif
	}
	if errors.Is(err, io.EOF) || errors.Is(err, io.ErrUnexpectedEOF) {
		return nil, ErrNoExif
	}
	if err != nil {
		return nil, err
	}
	return bytes.TrimPrefix(block, exifHeader), nil
}

// RewriteExifParams is an EXIF block to rewrite for a copy of its photo.
type RewriteExifParams struct {
	// Exif is the source's block, as [ReadExif] returns it.
	Exif   []byte
	Policy MetadataPolicy
	// Width and Height are the copy's, written to its pixel dimension tags.
	// Zero drops those tags instead.
	Width, Height int
}

// RewriteExif returns the EXIF block a copy of a photo carries under
// params.Policy, in the source's byte order. Tags are kept with their bytes
// as they were. A block it cannot parse is an error, and so is a result over
// [MaxExifBytes]; either way the copy should carry no EXIF.
func RewriteExif(params RewriteExifParams) ([]byte, error) {
	if !params.Policy.Valid() {
		return nil, fmt.Errorf("unknown metadata policy %q", params.Policy)
	}
	src, err := parseExif(params.Exif)
	if err != nil {
		return nil, err
	}

	ifd0 := src.keep(src.ifd0, params.Policy, ifd0Dropped)
	ifd0 = setShort(src.order, ifd0, tagOrientation, 1)
	var exifIFD, gpsIFD []exifEntry
	if src.exif != nil {
		exifIFD = src.keep(src.exif, params.Policy, exifDropped)
		if params.Width > 0 && params.Height > 0 {
			exifIFD = setLong(src.order, exifIFD, tagPixelXDimension, uint32(params.Width))
			exifIFD = setLong(src.order, exifIFD, tagPixelYDimension, uint32(params.Height))
		}
	}
	if src.gps != nil && params.Policy == MetadataKeepAll {
		gpsIFD = src.gps
	}

	// The sub-IFDs follow IFD0, so IFD0's size, pointers included, places them.
	if len(exifIFD) > 0 {
		ifd0 = setLong(src.order, ifd0, tagExifPointer, 0)
	}
	if len(gpsIFD) > 0 {
		ifd0 = setLong(src.order, ifd0, tagGPSPointer, 0)
	}
	if len(ifd0) == 0 {
		return nil, nil
	}
	exifAt := uint32(8 + ifdSize(ifd0))
	gpsAt := exifAt + uint32(ifdSize(exifIFD))
	if len(exifIFD) > 0 {
		ifd0 = setLong(src.order, ifd0, tagExifPointer, exifAt)
	}
	if len(gpsIFD) > 0 {
		ifd0 = setLong(src.order, ifd0, tagGPSPointer, gpsAt)
	}

	var out bytes.Buffer
	out.Write(src.header())
	writeIFD(&out, src.order, ifd0)
	writeIFD(&out, src.order, exifIFD)
	writeIFD(&out, src.order, gpsIFD)
	if out.Len() > MaxExifBytes {
		return nil, fmt.Errorf("rewritten EXIF is %d bytes, over %d", out.Len(), MaxExifBytes)
	}
	return out.Bytes(), nil
}

// The tags a rewrite reads or sets by number.
const (
	tagOrientation     = 0x0112
	tagExifPointer     = 0x8769
	tagGPSPointer      = 0x8825
	tagPixelXDimension = 0xA002
	tagPixelYDimension = 0xA003
)

// pngEnd is the type of the chunk that ends a PNG.
var pngEnd = string([]byte{0x49, 0x45, 0x4E, 0x44})

// exifHeader comes before the TIFF structure in a JPEG's APP1 segment, and
// some writers put it in front of a PNG's or WebP's EXIF as well.
var exifHeader = []byte("Exif\x00\x00")

// ifd0Dropped are the IFD0 tags no copy keeps: pointers rebuilt or left out,
// the layout of the source's own pixels and thumbnail, and blocks that are
// not EXIF.
var ifd0Dropped = map[uint16]bool{
	0x0100: true, 0x0101: true, // ImageWidth, ImageLength
	0x0103: true, 0x0106: true, 0x0115: true, 0x011C: true, // Compression, PhotometricInterpretation, SamplesPerPixel, PlanarConfiguration
	0x0102: true,                             // BitsPerSample
	0x0111: true, 0x0116: true, 0x0117: true, // StripOffsets, RowsPerStrip, StripByteCounts
	0x0142: true, 0x0143: true, 0x0144: true, 0x0145: true, // tile layout
	0x014A: true,               // SubIFDs
	0x0201: true, 0x0202: true, // JPEGInterchangeFormat, its length
	0x02BC:         true,                      // XMP
	0x83BB:         true,                      // press metadata
	0x8773:         true,                      // ICC profile
	tagExifPointer: true, tagGPSPointer: true, // rebuilt
	0xA005: true, // Interoperability pointer, which some writers put here
	0x927C: true, // MakerNote, which some writers put here
}

// exifDropped are the Exif IFD tags no copy keeps.
var exifDropped = map[uint16]bool{
	0x927C: true, // MakerNote
	0xA005: true, // Interoperability pointer
}

// exportCameraTags name the camera, in IFD0 or the Exif IFD: what
// [MetadataRemoveLocationAndCamera] removes besides the location.
var exportCameraTags = map[uint16]bool{
	0x010F: true, // Make
	0x0110: true, // Model
	0xC614: true, // UniqueCameraModel
	0xA420: true, // ImageUniqueID
	0xA430: true, // CameraOwnerName
	0xA431: true, // BodySerialNumber
	0xA432: true, // LensSpecification
	0xA433: true, // LensMake
	0xA434: true, // LensModel
	0xA435: true, // LensSerialNumber
}

// exifTypeSizes is the size of one value of each TIFF field type. A field of
// any other type is dropped, since its size is unknown.
var exifTypeSizes = map[uint16]int{
	1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8,
}

// maxIFDEntries bounds an IFD's entry count, which a corrupt block can claim
// to be anything up to 65535.
const maxIFDEntries = 1000

// exifOrder is a byte order that reads and appends: binary.LittleEndian or
// binary.BigEndian.
type exifOrder interface {
	binary.ByteOrder
	binary.AppendByteOrder
}

// exifEntry is one field of an IFD with its value's bytes, in the block's
// byte order.
type exifEntry struct {
	tag, typ uint16
	count    uint32
	value    []byte
}

// parsedExif is an EXIF block's three IFDs. exif and gps are nil when IFD0
// does not point at them.
type parsedExif struct {
	order           exifOrder
	ifd0, exif, gps []exifEntry
}

// header is a TIFF header in p's byte order whose IFD0 follows it.
func (p parsedExif) header() []byte {
	h := make([]byte, 8)
	if p.order == binary.BigEndian {
		copy(h, "MM")
	} else {
		copy(h, "II")
	}
	p.order.PutUint16(h[2:], 42)
	p.order.PutUint32(h[4:], 8)
	return h
}

// keep is entries without those every policy drops and those policy drops.
func (p parsedExif) keep(entries []exifEntry, policy MetadataPolicy, dropped map[uint16]bool) []exifEntry {
	kept := make([]exifEntry, 0, len(entries))
	for _, e := range entries {
		if dropped[e.tag] || (policy == MetadataRemoveLocationAndCamera && exportCameraTags[e.tag]) {
			continue
		}
		kept = append(kept, e)
	}
	return kept
}

// parseExif reads IFD0 of a TIFF-structured EXIF block, and the Exif and GPS
// IFDs it points at. The IFD after IFD0, which holds the thumbnail, is not
// read.
func parseExif(block []byte) (parsedExif, error) {
	var p parsedExif
	if len(block) < 8 {
		return p, errors.New("EXIF block is too short")
	}
	switch string(block[:2]) {
	case "II":
		p.order = binary.LittleEndian
	case "MM":
		p.order = binary.BigEndian
	default:
		return p, errors.New("EXIF block has no byte order")
	}
	if p.order.Uint16(block[2:]) != 42 {
		return p, errors.New("EXIF block is not TIFF")
	}
	var err error
	if p.ifd0, err = readExifIFD(block, p.order, p.order.Uint32(block[4:])); err != nil {
		return p, err
	}
	for _, e := range p.ifd0 {
		if (e.tag != tagExifPointer && e.tag != tagGPSPointer) || e.count != 1 || len(e.value) != 4 {
			continue
		}
		sub, err := readExifIFD(block, p.order, p.order.Uint32(e.value))
		if err != nil {
			return p, err
		}
		if e.tag == tagExifPointer {
			p.exif = sub
		} else {
			p.gps = sub
		}
	}
	return p, nil
}

// readExifIFD reads the IFD at offset off of block.
func readExifIFD(block []byte, order exifOrder, off uint32) ([]exifEntry, error) {
	if uint64(off)+2 > uint64(len(block)) {
		return nil, errors.New("EXIF IFD is out of range")
	}
	n := int(order.Uint16(block[off:]))
	if n > maxIFDEntries || int(off)+2+12*n > len(block) {
		return nil, errors.New("EXIF IFD is out of range")
	}
	entries := make([]exifEntry, 0, n)
	for i := range n {
		raw := block[int(off)+2+12*i:]
		e := exifEntry{tag: order.Uint16(raw), typ: order.Uint16(raw[2:]), count: order.Uint32(raw[4:])}
		size, ok := exifTypeSizes[e.typ]
		if !ok || uint64(e.count)*uint64(size) > MaxExifBytes {
			continue
		}
		length := int(e.count) * size
		if length <= 4 {
			e.value = bytes.Clone(raw[8 : 8+length])
		} else {
			at := order.Uint32(raw[8:])
			if uint64(at)+uint64(length) > uint64(len(block)) {
				continue
			}
			e.value = bytes.Clone(block[at : int(at)+length])
		}
		entries = append(entries, e)
	}
	return entries, nil
}

// setShort sets tag in entries to a single SHORT v, if entries has it.
func setShort(order exifOrder, entries []exifEntry, tag, v uint16) []exifEntry {
	for i := range entries {
		if entries[i].tag == tag {
			entries[i] = exifEntry{tag: tag, typ: 3, count: 1, value: order.AppendUint16(nil, v)}
		}
	}
	return entries
}

// setLong sets tag in entries to a single LONG v, adding it if entries does
// not have it.
func setLong(order exifOrder, entries []exifEntry, tag uint16, v uint32) []exifEntry {
	e := exifEntry{tag: tag, typ: 4, count: 1, value: order.AppendUint32(nil, v)}
	for i := range entries {
		if entries[i].tag == tag {
			entries[i] = e
			return entries
		}
	}
	return append(entries, e)
}

// ifdSize is how many bytes writeIFD writes for entries: the directory and
// the values too long to sit in it, each padded to an even length. An empty
// IFD is left out and costs nothing.
func ifdSize(entries []exifEntry) int {
	if len(entries) == 0 {
		return 0
	}
	size := 2 + 12*len(entries) + 4
	for _, e := range entries {
		if len(e.value) > 4 {
			size += len(e.value) + len(e.value)%2
		}
	}
	return size
}

// writeIFD appends an IFD of entries, sorted by tag as TIFF requires, to out,
// with its long values after it and no next IFD. It writes nothing for no
// entries.
func writeIFD(out *bytes.Buffer, order exifOrder, entries []exifEntry) {
	if len(entries) == 0 {
		return
	}
	sort.SliceStable(entries, func(i, j int) bool { return entries[i].tag < entries[j].tag })
	start := out.Len()
	data := uint32(start + 2 + 12*len(entries) + 4)
	var values bytes.Buffer
	dir := order.AppendUint16(nil, uint16(len(entries)))
	for _, e := range entries {
		dir = order.AppendUint16(dir, e.tag)
		dir = order.AppendUint16(dir, e.typ)
		dir = order.AppendUint32(dir, e.count)
		if len(e.value) <= 4 {
			field := make([]byte, 4)
			copy(field, e.value)
			dir = append(dir, field...)
			continue
		}
		dir = order.AppendUint32(dir, data+uint32(values.Len()))
		values.Write(e.value)
		if len(e.value)%2 == 1 {
			values.WriteByte(0)
		}
	}
	dir = order.AppendUint32(dir, 0)
	out.Write(dir)
	out.Write(values.Bytes())
}

// jpegExif finds the APP1 segment holding EXIF in a JPEG, stopping at the
// first scan.
func jpegExif(r io.ReadSeeker) ([]byte, error) {
	var soi [2]byte
	if _, err := io.ReadFull(r, soi[:]); err != nil {
		return nil, err
	}
	if soi != [2]byte{0xFF, 0xD8} {
		return nil, ErrNoExif
	}
	for {
		var marker [2]byte
		if _, err := io.ReadFull(r, marker[:]); err != nil {
			return nil, err
		}
		if marker[0] != 0xFF {
			return nil, ErrNoExif
		}
		switch m := marker[1]; {
		case m == 0xFF:
			// A fill byte: the marker is the next byte.
			if _, err := r.Seek(-1, io.SeekCurrent); err != nil {
				return nil, err
			}
			continue
		case m == 0xDA || m == 0xD9:
			return nil, ErrNoExif
		case m == 0x01 || (m >= 0xD0 && m <= 0xD7):
			continue
		}
		var size [2]byte
		if _, err := io.ReadFull(r, size[:]); err != nil {
			return nil, err
		}
		n := int64(binary.BigEndian.Uint16(size[:])) - 2
		if n < 0 {
			return nil, ErrNoExif
		}
		if marker[1] == 0xE1 && n >= int64(len(exifHeader)) {
			payload := make([]byte, n)
			if _, err := io.ReadFull(r, payload); err != nil {
				return nil, err
			}
			if bytes.HasPrefix(payload, exifHeader) {
				return payload, nil
			}
			continue
		}
		if _, err := r.Seek(n, io.SeekCurrent); err != nil {
			return nil, err
		}
	}
}

// pngExif finds the eXIf chunk of a PNG.
func pngExif(r io.ReadSeeker) ([]byte, error) {
	var sig [8]byte
	if _, err := io.ReadFull(r, sig[:]); err != nil {
		return nil, err
	}
	if string(sig[:]) != "\x89PNG\r\n\x1a\n" {
		return nil, ErrNoExif
	}
	for {
		var head [8]byte
		if _, err := io.ReadFull(r, head[:]); err != nil {
			return nil, err
		}
		n := int64(binary.BigEndian.Uint32(head[:4]))
		switch string(head[4:]) {
		case pngEnd:
			return nil, ErrNoExif
		case "eXIf":
			return readChunk(r, n)
		}
		if _, err := r.Seek(n+4, io.SeekCurrent); err != nil {
			return nil, err
		}
	}
}

// webpExif finds the EXIF chunk of a WebP.
func webpExif(r io.ReadSeeker) ([]byte, error) {
	var head [12]byte
	if _, err := io.ReadFull(r, head[:]); err != nil {
		return nil, err
	}
	if string(head[:4]) != "RIFF" || string(head[8:]) != "WEBP" {
		return nil, ErrNoExif
	}
	for {
		var chunk [8]byte
		if _, err := io.ReadFull(r, chunk[:]); err != nil {
			return nil, err
		}
		n := int64(binary.LittleEndian.Uint32(chunk[4:]))
		if string(chunk[:4]) == "EXIF" {
			return readChunk(r, n)
		}
		if _, err := r.Seek(n+n%2, io.SeekCurrent); err != nil {
			return nil, err
		}
	}
}

// readChunk reads the n bytes of an EXIF chunk, refusing one over
// [MaxExifBytes] plus a header.
func readChunk(r io.Reader, n int64) ([]byte, error) {
	if n > MaxExifBytes+int64(len(exifHeader)) {
		return nil, ErrNoExif
	}
	block := make([]byte, n)
	if _, err := io.ReadFull(r, block); err != nil {
		return nil, err
	}
	return block, nil
}
