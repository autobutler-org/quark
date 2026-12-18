package mobiutil

// cspell:ignore epubutil mobiutil palmdb palmdoc exth huff cdic fdst indx kf8

import "github.com/autobutler-org/quark/pkg/util/epubutil"

// Book is what a Kindle file (.mobi, .azw3, .azw) says about itself, short of
// its chapter text, together with the bounded record offsets needed to stream
// individual chapters and images on demand from the original io.ReaderAt.
type Book struct {
	Metadata epubutil.Metadata
	// Spine is the reading order: one entry per KF8 skeleton, or per MOBI6
	// chapter split at <mbp:pagebreak/> (with a bounded size fallback).
	Spine []epubutil.SpineItem
	// Contents is the table of contents from the NCX INDX, empty when absent.
	Contents []epubutil.ContentsEntry
	// Cover is the part name of the cover image (for OpenImage), "" when none.
	Cover string
	// Images are the validated raster pictures (PNG, JPEG, GIF, WebP) found in
	// the file's resource records, sorted by part name.
	Images []epubutil.Image
	Layout epubutil.Layout
	// Protected reports DRM (any non-zero encryption_type in a MOBI header).
	Protected bool
	// IsKF8 reports whether the active section is KF8 (AZW3), including the
	// KF8 half of a combo MOBI+KF8 file.
	IsKF8 bool

	// Internal bounded tables used by WriteChapter and OpenImage.
	records      []pdbRecord
	header       mobiHeader
	huff         *huffDecoder
	flows        []byteRange
	skeletons    []kf8Skeleton
	fragments    []kf8Fragment
	chapters     []byteRange
	recordOffs   []int64 // cumulative decompressed byte offset at start of each text record
	fileposMarks []int64 // sorted referenced filepos byte offsets (MOBI6)
	imagesByPart map[string]imageRecord
	imagesByIdx  map[int]string // 1-based image resource index -> part name
}

// Image returns the picture at part (matched ignoring case), or false.
func (b *Book) Image(part string) (epubutil.Image, bool) {
	if b == nil {
		return epubutil.Image{}, false
	}
	if rec, ok := b.imagesByPart[lowerASCII(part)]; ok {
		return rec.img, true
	}
	return epubutil.Image{}, false
}

// pdbRecord is one PalmDB record's validated byte range in the file.
type pdbRecord struct {
	offset int64
	length int64
}

// mobiHeader is the parsed PalmDOC + MOBI + EXTH header for the active section.
type mobiHeader struct {
	baseRecord       int // 0 for standalone MOBI6/AZW3, kf8Boundary for combo KF8
	compression      uint16
	textLength       int64
	textRecordCount  int
	recordSize       int
	encryptionType   uint16
	textEncoding     uint32
	fileVersion      uint32
	firstImageIndex  int // -1 when absent
	huffRecordOffset int // -1 when absent
	huffRecordCount  int
	extraDataFlags   uint16
	fdstRecordOffset int // -1 when absent
	fdstCount        int
	ncxIndex         int // -1 when absent
	fragIndex        int // -1 when absent
	skelIndex        int // -1 when absent
	kf8Boundary      int // -1 when absent
	coverOffset      int // -1 when absent
	thumbOffset      int // -1 when absent
	hasFakeCover     bool
	rawTitle         string
	locale           uint32
	exthAuthors      []string
	exthTitle        string
	exthPublisher    string
	exthDescription  string
	exthPublished    string
	exthLanguage     string
	exthIdentifiers  []string
}

// byteRange is a half-open [start, end) range in the decompressed text stream.
type byteRange struct {
	start int64
	end   int64
}

// kf8Skeleton is one KF8 XHTML skeleton entry from the skeleton INDX.
type kf8Skeleton struct {
	name      string
	fragCount int
	start     int64
	length    int64
}

// kf8Fragment is one KF8 XHTML fragment entry from the fragment INDX.
type kf8Fragment struct {
	insertPos int64
	aid       string
	fileNum   int
	seqNum    int
	start     int64
	length    int64
}

// imageRecord links a manifest Image to its PDB record index.
type imageRecord struct {
	img       epubutil.Image
	recordIdx int
}
