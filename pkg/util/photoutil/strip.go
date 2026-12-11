package photoutil

import (
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net/http"
	"regexp"
	"slices"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

// StripOptions says which metadata a copy of a photo leaving the Quark loses
// (#4177). The stored file is never changed: stripping only overlays what a
// reader of the copy sees.
type StripOptions struct {
	// Location removes the GPS tags: EXIF's GPS IFD and the GPS fields of XMP.
	Location bool
	// Camera removes the camera details: make, model, lens, serial numbers,
	// the owner's name and the maker note.
	Camera bool
}

// Any reports whether the options remove anything.
func (o StripOptions) Any() bool {
	return o.Location || o.Camera
}

// StripSource is what a stripped copy reads from: a file that seeks and reads
// at an offset, as a vfs.File does.
type StripSource interface {
	io.ReaderAt
}

// StrippedFile is a copy of a photo with metadata blanked. It is the same
// length as its source, so it serves Range requests, resumes, and fills a zip
// entry whose size was declared from the source's stat.
type StrippedFile interface {
	io.ReadSeeker
	io.ReaderAt
}

// StripMetadataParams names the photo to strip.
type StripMetadataParams struct {
	// Src is the stored file. It is only read.
	Src StripSource
	// Size is Src's length, from its stat.
	Size int64
	// Options says what goes.
	Options StripOptions
}

// StripMetadataResult is the copy to serve.
type StripMetadataResult struct {
	// Supported is false when the file is not a JPEG, PNG or WebP, which are
	// the formats the stripper can rewrite. File is then the source unchanged,
	// and the caller has to say that nothing was removed.
	Supported bool
	// File reads the copy: the source with every blanked range overlaid. It
	// reads through to Src, so the caller keeps Src open while File is in use.
	File StrippedFile
}

// ErrCannotStrip is returned, wrapping the cause, for a JPEG, PNG or WebP
// whose metadata the stripper could not walk: a truncated or malformed file.
// The copy cannot be vouched for, so the caller must not serve it as
// stripped.
var ErrCannotStrip error = serverutil.NewHttpError(http.StatusUnprocessableEntity, "location could not be removed from this photo")

// ErrTooMuchMetadata is returned for a photo whose metadata the stripper will
// not hold in memory: more segments, or more rewritten bytes, than any camera
// writes. Only a crafted file reaches it, and it arrives inside
// ErrCannotStrip.
var ErrTooMuchMetadata = errors.New("photo carries too much metadata to strip")

// StripMetadata plans a copy of a photo without the metadata opts names. It
// reads only the metadata segments, never the image data, and never
// rewrites the length of anything: tags are removed from their IFD in place
// and their values zeroed, XMP properties are overwritten with spaces, and a
// block that cannot be parsed is zeroed whole (or, in PNG and WebP, renamed
// to a chunk readers skip). The orientation tag and the pixels are kept, so
// the copy looks the same. Memory is bounded by the metadata, at most 64 KiB
// per JPEG segment and maxStripBytes in all.
//
// JPEG covers the secondary images an MPF index lists (an HDR gain map, a
// depth map). The video a motion photo appends after the JPEG is copied as
// it is: videos are out of scope for now.
func StripMetadata(params StripMetadataParams) (StripMetadataResult, error) {
	unchanged := StripMetadataResult{File: io.NewSectionReader(params.Src, 0, params.Size)}
	if !params.Options.Any() {
		return unchanged, nil
	}
	head := make([]byte, 12)
	n, err := params.Src.ReadAt(head, 0)
	if err != nil && !errors.Is(err, io.EOF) {
		return StripMetadataResult{}, fmt.Errorf("read photo header: %w", err)
	}
	head = head[:n]

	p := &stripPlanner{src: params.Src, size: params.Size, opts: params.Options}
	switch {
	case len(head) >= 3 && head[0] == 0xFF && head[1] == 0xD8 && head[2] == 0xFF:
		err = p.planJPEG(0, 0)
	case len(head) >= 8 && string(head[:8]) == pngSignature:
		err = p.planPNG()
	case len(head) >= 12 && string(head[:4]) == "RIFF" && string(head[8:12]) == "WEBP":
		err = p.planWebP()
	default:
		return unchanged, nil
	}
	if err != nil {
		return StripMetadataResult{}, fmt.Errorf("%w: %w", ErrCannotStrip, err)
	}
	return StripMetadataResult{
		Supported: true,
		File:      io.NewSectionReader(&patchedReaderAt{src: params.Src, patches: p.patches}, 0, params.Size),
	}, nil
}

// maxStripBytes bounds the rewritten bytes one photo's plan holds.
const maxStripBytes = 1 << 20

// maxStripBlocks bounds how many segments or chunks one photo's plan walks.
const maxStripBlocks = 4096

// patch overlays a range of the source: data when it is set, n zero bytes
// when it is not.
type patch struct {
	off  int64
	data []byte
	n    int64
}

func (p patch) len() int64 {
	if p.data != nil {
		return int64(len(p.data))
	}
	return p.n
}

// patchedReaderAt reads src with patches laid over it, later ones winning.
type patchedReaderAt struct {
	src     io.ReaderAt
	patches []patch
}

func (r *patchedReaderAt) ReadAt(b []byte, off int64) (int, error) {
	n, err := r.src.ReadAt(b, off)
	end := off + int64(n)
	for _, p := range r.patches {
		lo, hi := max(off, p.off), min(end, p.off+p.len())
		if lo >= hi {
			continue
		}
		dst := b[lo-off : hi-off]
		if p.data != nil {
			copy(dst, p.data[lo-p.off:hi-p.off])
		} else {
			clear(dst)
		}
	}
	return n, err
}

// stripPlanner collects the patches for one photo.
type stripPlanner struct {
	src     io.ReaderAt
	size    int64
	opts    StripOptions
	patches []patch
	bytes   int
	blocks  int
}

// read returns n bytes of the source at off, refusing a range past its end.
func (p *stripPlanner) read(off, n int64) ([]byte, error) {
	if off < 0 || n < 0 || off+n > p.size {
		return nil, fmt.Errorf("metadata at %d runs past the end of the file", off)
	}
	if p.bytes+int(n) > maxStripBytes {
		return nil, ErrTooMuchMetadata
	}
	b := make([]byte, n)
	if _, err := p.src.ReadAt(b, off); err != nil {
		return nil, fmt.Errorf("read metadata: %w", err)
	}
	return b, nil
}

// step counts one segment or chunk walked.
func (p *stripPlanner) step() error {
	p.blocks++
	if p.blocks > maxStripBlocks {
		return ErrTooMuchMetadata
	}
	return nil
}

// set overlays data at off.
func (p *stripPlanner) set(off int64, data []byte) error {
	p.bytes += len(data)
	if p.bytes > maxStripBytes {
		return ErrTooMuchMetadata
	}
	p.patches = append(p.patches, patch{off: off, data: data})
	return nil
}

// zero overlays n zero bytes at off.
func (p *stripPlanner) zero(off, n int64) {
	p.patches = append(p.patches, patch{off: off, n: n})
}

// stripTIFFBlock strips an EXIF TIFF structure held in b, reporting whether
// anything changed. A structure it cannot parse is zeroed whole, which drops
// every tag, orientation included: the location goes either way.
func (p *stripPlanner) stripTIFFBlock(b []byte) bool {
	orig := slices.Clone(b)
	if err := stripTIFF(b, p.opts); err != nil {
		clear(b)
	}
	return !slices.Equal(orig, b)
}

// TIFF tags the stripper knows.
const (
	tagExifIFD = 0x8769
	tagGPSInfo = 0x8825
)

// cameraTags are the tags StripOptions.Camera removes, from IFD0 and the EXIF
// IFD alike.
var cameraTags = map[uint16]bool{
	0x010F: true, // Make
	0x0110: true, // Model
	0x927C: true, // MakerNote
	0xA430: true, // CameraOwnerName
	0xA431: true, // BodySerialNumber
	0xA432: true, // LensSpecification
	0xA433: true, // LensMake
	0xA434: true, // LensModel
	0xA435: true, // LensSerialNumber
	0xC62F: true, // CameraSerialNumber (DNG)
}

// tiffTypeSizes is the byte size of each TIFF field type.
var tiffTypeSizes = map[uint16]uint32{
	1: 1, 2: 1, 6: 1, 7: 1,
	3: 2, 8: 2,
	4: 4, 9: 4, 11: 4, 13: 4,
	5: 8, 10: 8, 12: 8,
}

// tiffBlock is a TIFF structure read whole: an EXIF segment or chunk.
type tiffBlock struct {
	b  []byte
	bo binary.ByteOrder
}

var errBadTIFF = errors.New("malformed TIFF structure")

func newTIFFBlock(b []byte) (tiffBlock, uint32, error) {
	if len(b) < 8 {
		return tiffBlock{}, 0, errBadTIFF
	}
	var bo binary.ByteOrder
	switch string(b[:2]) {
	case "II":
		bo = binary.LittleEndian
	case "MM":
		bo = binary.BigEndian
	default:
		return tiffBlock{}, 0, errBadTIFF
	}
	if bo.Uint16(b[2:4]) != 42 {
		return tiffBlock{}, 0, errBadTIFF
	}
	return tiffBlock{b: b, bo: bo}, bo.Uint32(b[4:8]), nil
}

// ifdEntry is one 12-byte IFD entry.
type ifdEntry struct {
	tag   uint16
	typ   uint16
	count uint32
	// value is the entry's last four bytes: the value itself, or its offset.
	value uint32
	raw   []byte
}

// valueRange returns where the entry's value sits out of line, or ok false
// when it fits in the entry.
func (e ifdEntry) valueRange(t tiffBlock) (off, n uint32, ok bool, err error) {
	size, known := tiffTypeSizes[e.typ]
	if !known {
		return 0, 0, false, errBadTIFF
	}
	total := uint64(size) * uint64(e.count)
	if total <= 4 {
		return 0, 0, false, nil
	}
	if uint64(e.value)+total > uint64(len(t.b)) {
		return 0, 0, false, errBadTIFF
	}
	return e.value, uint32(total), true, nil
}

// ifd reads the IFD at off: its entries and the offset of the next one.
func (t tiffBlock) ifd(off uint32) ([]ifdEntry, uint32, error) {
	if uint64(off)+2 > uint64(len(t.b)) {
		return nil, 0, errBadTIFF
	}
	n := uint32(t.bo.Uint16(t.b[off:]))
	end := uint64(off) + 2 + 12*uint64(n) + 4
	if end > uint64(len(t.b)) {
		return nil, 0, errBadTIFF
	}
	entries := make([]ifdEntry, n)
	for i := range entries {
		raw := t.b[off+2+12*uint32(i) : off+2+12*uint32(i)+12]
		entries[i] = ifdEntry{
			tag:   t.bo.Uint16(raw[0:2]),
			typ:   t.bo.Uint16(raw[2:4]),
			count: t.bo.Uint32(raw[4:8]),
			value: t.bo.Uint32(raw[8:12]),
			raw:   slices.Clone(raw),
		}
	}
	return entries, t.bo.Uint32(t.b[end-4:]), nil
}

// removeTags drops the entries drop selects from the IFD at off, zeroing
// their out-of-line values. The kept entries move up, the next-IFD offset
// follows them, and the freed bytes at the end are zeroed, so nothing moves
// that another offset points at.
func (t tiffBlock) removeTags(off uint32, drop func(ifdEntry) bool) error {
	entries, next, err := t.ifd(off)
	if err != nil {
		return err
	}
	kept := entries[:0:0]
	for _, e := range entries {
		if !drop(e) {
			kept = append(kept, e)
			continue
		}
		vOff, vLen, outOfLine, err := e.valueRange(t)
		if err != nil {
			return err
		}
		if outOfLine {
			clear(t.b[vOff : vOff+vLen])
		}
	}
	if len(kept) == len(entries) {
		return nil
	}
	region := t.b[off : off+2+12*uint32(len(entries))+4]
	clear(region)
	t.bo.PutUint16(region[0:2], uint16(len(kept)))
	for i, e := range kept {
		copy(region[2+12*i:], e.raw)
	}
	t.bo.PutUint32(region[2+12*len(kept):], next)
	return nil
}

// blankIFD zeroes the IFD at off and every out-of-line value it holds.
func (t tiffBlock) blankIFD(off uint32) error {
	entries, _, err := t.ifd(off)
	if err != nil {
		return err
	}
	for _, e := range entries {
		vOff, vLen, outOfLine, err := e.valueRange(t)
		if err != nil {
			return err
		}
		if outOfLine {
			clear(t.b[vOff : vOff+vLen])
		}
	}
	clear(t.b[off : off+2+12*uint32(len(entries))+4])
	return nil
}

// stripTIFF removes what opts names from the EXIF TIFF structure in b, in
// place and without changing its length. It walks IFD0 and the IFDs chained
// after it (the thumbnail's IFD1), and the EXIF IFD they point at.
func stripTIFF(b []byte, opts StripOptions) error {
	t, off, err := newTIFFBlock(b)
	if err != nil {
		return err
	}
	seen := map[uint32]bool{}
	for off != 0 {
		if seen[off] || len(seen) > 8 {
			return errBadTIFF
		}
		seen[off] = true
		entries, next, err := t.ifd(off)
		if err != nil {
			return err
		}
		for _, e := range entries {
			switch {
			case e.tag == tagGPSInfo && opts.Location:
				if err := t.blankIFD(e.value); err != nil {
					return err
				}
			case e.tag == tagExifIFD && opts.Camera:
				if err := t.removeTags(e.value, func(e ifdEntry) bool { return cameraTags[e.tag] }); err != nil {
					return err
				}
			}
		}
		if err := t.removeTags(off, func(e ifdEntry) bool {
			return (opts.Location && e.tag == tagGPSInfo) || (opts.Camera && cameraTags[e.tag])
		}); err != nil {
			return err
		}
		off = next
	}
	return nil
}

// xmpOpenTag matches the opening tag of an XMP property element, or a whole
// attribute, capturing its qualified name. Element and attribute forms are
// told apart by the first byte.
var (
	xmpElement   = regexp.MustCompile(`<([A-Za-z][\w.-]*:[A-Za-z][\w.-]*)[\s/>]`)
	xmpAttribute = regexp.MustCompile(`\s([A-Za-z][\w.-]*:[A-Za-z][\w.-]*)\s*=\s*("[^"]*"|'[^']*')`)
)

// xmpCameraNames are the XMP property names, without their prefix, that
// StripOptions.Camera removes: tiff:, exifEX: and aux: spell the EXIF camera
// tags this way.
var xmpCameraNames = map[string]bool{
	"Make": true, "Model": true, "SerialNumber": true, "InternalSerialNumber": true,
	"BodySerialNumber": true, "CameraOwnerName": true, "OwnerName": true,
	"Lens": true, "LensID": true, "LensInfo": true, "LensMake": true, "LensModel": true,
	"LensSerialNumber": true, "LensSpecification": true,
}

// xmpDrops reports whether the XMP property qualified goes under opts. Location
// is every property whose local name starts with GPS in any case, which
// covers exif:GPSLatitude and the drone vendors' GpsLatitude alike.
func xmpDrops(qualified string, opts StripOptions) bool {
	local := qualified[strings.IndexByte(qualified, ':')+1:]
	return (opts.Location && strings.HasPrefix(strings.ToLower(local), "gps")) ||
		(opts.Camera && xmpCameraNames[local])
}

// blankXMP overwrites the properties opts names in the XMP packet b with
// spaces, in place. Spaces stand where an attribute or an element was, which
// keeps the packet well-formed XML at the same length.
func blankXMP(b []byte, opts StripOptions) {
	for _, m := range xmpAttribute.FindAllSubmatchIndex(b, -1) {
		if xmpDrops(string(b[m[2]:m[3]]), opts) {
			fillSpaces(b[m[0]:m[1]])
		}
	}
	for pos := 0; pos < len(b); {
		m := xmpElement.FindSubmatchIndex(b[pos:])
		if m == nil {
			return
		}
		start, qualified := pos+m[0], string(b[pos+m[2]:pos+m[3]])
		pos += m[1]
		if !xmpDrops(qualified, opts) {
			continue
		}
		gt := indexFrom(b, ">", start)
		if gt < 0 {
			return
		}
		end := gt + 1
		if b[gt-1] != '/' {
			closing := "</" + qualified + ">"
			c := indexFrom(b, closing, end)
			if c < 0 {
				return
			}
			end = c + len(closing)
		}
		fillSpaces(b[start:end])
		pos = end
	}
}

func indexFrom(b []byte, s string, from int) int {
	i := strings.Index(string(b[from:]), s)
	if i < 0 {
		return -1
	}
	return from + i
}

func fillSpaces(b []byte) {
	for i := range b {
		b[i] = ' '
	}
}
