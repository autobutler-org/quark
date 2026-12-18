// Package mobiutil reads unprotected Kindle books (.mobi, .azw3, .azw) in
// place from an io.ReaderAt: PalmDB headers, PalmDOC/MOBI headers, EXTH
// metadata, PalmDOC and HUFF/CDIC decompression, KF8 (AZW3) FDST/INDX
// skeleton+fragment reconstruction, older MOBI6 chapter splitting, and raster
// image extraction. [WriteChapter] streams one chapter through
// [docreadutil.ConvertXHTML] so Kindle files produce the exact same NDJSON
// block stream as EPUB.
//
// Kindle files are untrusted binary input. Every offset, record length,
// decompressed size, and table count is bounds-checked against the file size
// and package limits before use, and text is decompressed record-by-record so
// the whole file is never buffered in memory. Any non-zero encryption type in
// a MOBI header stops parsing immediately and marks the book protected without
// attempting decryption.
package mobiutil

// cspell:ignore epubutil mobiutil docreadutil palmdb palmdoc exth huff cdic fdst indx kf8 azw reflowable

import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"strings"
	"unicode/utf8"

	"github.com/autobutler-org/quark/pkg/util/epubutil"
)

// Bounds on what a Kindle file may cost to read and what is kept from it.
const (
	// MaxRecords bounds the PalmDB record table.
	MaxRecords = 32_768
	// MaxHeaderRecordBytes bounds a single MOBI/KF8 header record (record 0 or
	// the KF8 boundary record).
	MaxHeaderRecordBytes = 1 << 20
	// MaxTextRecordBytes bounds one decompressed text record. Normal MOBI
	// records are 4 KiB; 32 KiB leaves generous headroom while refusing bogus
	// 65535-byte declarations without allocating.
	MaxTextRecordBytes = 32 << 10
	// MaxRawTextRecordBytes bounds one compressed text record read from disk.
	MaxRawTextRecordBytes = 256 << 10
	// MaxTotalTextBytes bounds the declared and actual decompressed text stream.
	MaxTotalTextBytes = 64 << 20
	// MaxChapterBytes bounds one streamed chapter.
	MaxChapterBytes = epubutil.MaxChapterBytes
	// MaxImageBytes bounds one picture [OpenImage] reads out of a book.
	MaxImageBytes = epubutil.MaxImageBytes
	// MaxEXTHRecords bounds the EXTH metadata records read.
	MaxEXTHRecords = 4_096
	// MaxHuffRecords bounds the HUFF + CDIC records read.
	MaxHuffRecords = 64
	// MaxHuffRecordBytes bounds one HUFF or CDIC record.
	MaxHuffRecordBytes = 2 << 20
	// MaxCDICEntries bounds total dictionary phrases across all CDIC records.
	MaxCDICEntries = 1 << 18
	// MaxFDSTFlows bounds the number of FDST flows kept.
	MaxFDSTFlows = 4_096
	// MaxINDXRecords bounds secondary INDX + CNCX records per index.
	MaxINDXRecords = 1_024
	// MaxINDXRecordBytes bounds one INDX or CNCX record.
	MaxINDXRecordBytes = 2 << 20
	// MaxINDXEntries bounds total entries parsed from one INDX table.
	MaxINDXEntries = 65_536
	// MaxImages bounds the resource records scanned for raster images.
	MaxImages = 10_000
	// MaxRatio bounds the decompression ratio of any compressed text record.
	MaxRatio = 200
	// MaxSpine bounds the chapters kept in the reading order.
	MaxSpine = epubutil.MaxSpine
	// MaxContents bounds the table of contents entries kept.
	MaxContents = epubutil.MaxContents
	// MaxContentsDepth bounds how deeply the table of contents nests.
	MaxContentsDepth = epubutil.MaxContentsDepth
	// MaxFieldBytes bounds a title, author, publisher, identifier, or TOC title.
	MaxFieldBytes = epubutil.MaxFieldBytes
	// MaxLanguageBytes bounds a language tag or date.
	MaxLanguageBytes = epubutil.MaxLanguageBytes
	// MaxDescriptionBytes bounds a description.
	MaxDescriptionBytes = epubutil.MaxDescriptionBytes
	// MaxAuthors bounds authors and identifiers kept.
	MaxAuthors = epubutil.MaxAuthors
	// maxAutoChapterBytes is the bounded fallback chapter size for older MOBI6
	// files that have no <mbp:pagebreak/> markers.
	maxAutoChapterBytes = 64 << 10
	// maxFileposTargets bounds referenced filepos anchors tracked for MOBI6.
	maxFileposTargets = 4_096
)

// PalmDOC compression constants.
const (
	compressionNone    uint16 = 1
	compressionPalmDOC uint16 = 2
	compressionHuff    uint16 = 17480
)

// Text encoding constants in the MOBI header.
const (
	encodingCP1252 uint32 = 1252
	encodingUTF8   uint32 = 65001
)

const (
	pdbHeaderSize = 78
	pdbEntrySize  = 8
	noIndex       = 0xFFFFFFFF
)

var (
	// ErrMalformed is a file that is not a readable MOBI/AZW3 book: bad PalmDB
	// header, out-of-range offsets, invalid compression stream, or damaged
	// INDX/FDST tables.
	ErrMalformed = errors.New("mobiutil: malformed kindle book")
	// ErrTooLarge is a book or a part of one past a package bound.
	ErrTooLarge = errors.New("mobiutil: kindle book exceeds size limits")
	// ErrProtected is a DRM-protected Kindle book (non-zero encryption_type).
	ErrProtected = errors.New("mobiutil: the book is DRM-protected")
	// ErrNoChapter is a spine index the book does not have.
	ErrNoChapter = errors.New("mobiutil: no such chapter")
	// ErrNoImage is a part the book does not list as a raster picture.
	ErrNoImage = errors.New("mobiutil: no such picture")
)

// Open reads the Kindle book (.mobi, .azw3, .azw) held by src, size bytes long.
// It reads headers, EXTH metadata, index tables, and image signatures in place
// from src without buffering the file whole. A DRM-protected book stops
// immediately upon detecting a non-zero encryption_type and returns a Book
// with Protected set to true.
func Open(src io.ReaderAt, size int64) (*Book, error) {
	return openBook(src, size, false)
}

// OpenMetadata reads only the headers, EXTH metadata, and cover/image catalog
// of the Kindle book held by src without reading or decompressing any text
// records or INDX tables. Use it for library indexing and cover extraction.
func OpenMetadata(src io.ReaderAt, size int64) (*Book, error) {
	return openBook(src, size, true)
}

func openBook(src io.ReaderAt, size int64, metadataOnly bool) (*Book, error) {
	if src == nil || size < pdbHeaderSize {
		return nil, fmt.Errorf("%w: file too small", ErrMalformed)
	}
	dbName, records, err := readPalmDB(src, size)
	if err != nil {
		return nil, err
	}
	if len(records) == 0 {
		return nil, fmt.Errorf("%w: no records", ErrMalformed)
	}
	hdr0, err := readMOBIHeader(src, records[0], 0)
	if err != nil {
		return nil, err
	}

	// Stop immediately on any non-zero encryption_type before reading any
	// other records, text, indices, or images.
	if hdr0.encryptionType != 0 {
		return &Book{
			Metadata:  buildMetadata(dbName, hdr0, mobiHeader{}),
			Layout:    epubutil.LayoutReflowable,
			Protected: true,
		}, nil
	}

	active := hdr0
	fallback := mobiHeader{}
	// Combo MOBI6+KF8: follow EXTH 121 (KF8 boundary) to the KF8 section.
	if hdr0.fileVersion < 8 && hdr0.kf8Boundary > 0 && hdr0.kf8Boundary < len(records) {
		if kf8Hdr, kerr := readMOBIHeader(src, records[hdr0.kf8Boundary], hdr0.kf8Boundary); kerr == nil {
			if kf8Hdr.encryptionType != 0 {
				return &Book{
					Metadata:  buildMetadata(dbName, kf8Hdr, hdr0),
					Layout:    epubutil.LayoutReflowable,
					Protected: true,
				}, nil
			}
			if kf8Hdr.fileVersion >= 8 {
				fallback = hdr0
				active = kf8Hdr
				// In combo files, image records are shared and live before the
				// KF8 boundary, so fall back to MOBI6's image/cover offsets.
				if active.firstImageIndex < 0 || active.firstImageIndex >= len(records) {
					active.firstImageIndex = hdr0.firstImageIndex
				}
				if active.coverOffset < 0 && hdr0.coverOffset >= 0 {
					active.coverOffset = hdr0.coverOffset
					active.hasFakeCover = hdr0.hasFakeCover
				}
				if active.thumbOffset < 0 && hdr0.thumbOffset >= 0 {
					active.thumbOffset = hdr0.thumbOffset
				}
			}
		}
	}

	if err := validateTextHeader(active, len(records)); err != nil {
		return nil, err
	}

	book := &Book{
		Metadata:     buildMetadata(dbName, active, fallback),
		Layout:       epubutil.LayoutReflowable,
		IsKF8:        active.fileVersion >= 8,
		records:      records,
		header:       active,
		imagesByPart: map[string]imageRecord{},
		imagesByIdx:  map[int]string{},
	}

	// Scan raster image records (12-byte magic sniff only) and select cover.
	book.scanImages(src)
	if metadataOnly {
		return book, nil
	}

	// Load HUFF/CDIC tables if needed.
	if active.compression == compressionHuff {
		huffIdx := resolveMagicRecord(src, records, active.baseRecord, active.huffRecordOffset, "HUFF")
		if huffIdx < 0 {
			return nil, fmt.Errorf("%w: missing HUFF record", ErrMalformed)
		}
		h, err := loadHuffCDIC(src, records, huffIdx, active.huffRecordCount)
		if err != nil {
			return nil, err
		}
		book.huff = h
	}

	// Build spine (KF8 via FDST+INDX, MOBI6 via streaming chapter scan).
	if book.IsKF8 {
		if err := book.loadKF8(src); err != nil {
			return nil, err
		}
	} else {
		if err := book.scanMOBI6(src); err != nil {
			return nil, err
		}
	}

	// Parse NCX table of contents if present (best-effort, matching epubutil).
	if active.ncxIndex >= 0 {
		if ncxIdx := resolveMagicRecord(src, records, active.baseRecord, active.ncxIndex, "INDX"); ncxIdx >= 0 {
			if contents, err := book.parseNCX(src, ncxIdx); err == nil {
				book.Contents = contents
			}
		}
	}

	return book, nil
}

// readPalmDB reads and validates the 78-byte PalmDB header and record offset
// table. Every offset is checked against size before returning.
func readPalmDB(src io.ReaderAt, size int64) (string, []pdbRecord, error) {
	var hdr [pdbHeaderSize]byte
	if _, err := src.ReadAt(hdr[:], 0); err != nil {
		return "", nil, fmt.Errorf("%w: reading PalmDB header: %v", ErrMalformed, err)
	}
	dbType := string(hdr[60:64])
	dbCreator := string(hdr[64:68])
	if dbType != "BOOK" || dbCreator != "MOBI" {
		return "", nil, fmt.Errorf("%w: not a MOBI database (%q/%q)", ErrMalformed, dbType, dbCreator)
	}
	numRecords := int(binary.BigEndian.Uint16(hdr[76:78]))
	if numRecords == 0 {
		return "", nil, fmt.Errorf("%w: database has zero records", ErrMalformed)
	}
	if numRecords > MaxRecords {
		return "", nil, fmt.Errorf("%w: %d records exceeds limit %d", ErrTooLarge, numRecords, MaxRecords)
	}
	tableBytes := int64(numRecords) * pdbEntrySize
	tableEnd := int64(pdbHeaderSize) + tableBytes
	if tableEnd > size {
		return "", nil, fmt.Errorf("%w: record table (%d bytes) exceeds file size (%d)", ErrMalformed, tableEnd, size)
	}

	// Read the validated record table in one bounded slice (at most 256 KiB).
	rawTable := make([]byte, tableBytes)
	if _, err := src.ReadAt(rawTable, pdbHeaderSize); err != nil {
		return "", nil, fmt.Errorf("%w: reading record table: %v", ErrMalformed, err)
	}

	offsets := make([]int64, numRecords)
	for i := range numRecords {
		off := int64(binary.BigEndian.Uint32(rawTable[i*pdbEntrySize:]))
		if off < tableEnd || off > size {
			return "", nil, fmt.Errorf("%w: record %d offset %d outside [%d, %d]", ErrMalformed, i, off, tableEnd, size)
		}
		if i > 0 && off < offsets[i-1] {
			return "", nil, fmt.Errorf("%w: record %d offset %d precedes record %d (%d)", ErrMalformed, i, off, i-1, offsets[i-1])
		}
		offsets[i] = off
	}

	records := make([]pdbRecord, numRecords)
	for i := range numRecords {
		end := size
		if i+1 < numRecords {
			end = offsets[i+1]
		}
		records[i] = pdbRecord{offset: offsets[i], length: end - offsets[i]}
	}

	dbName := strings.TrimRight(string(bytes.TrimRight(hdr[0:32], "\x00")), " ")
	return dbName, records, nil
}

// readRecord reads one PDB record into a byte slice, bounded by limit.
func readRecord(src io.ReaderAt, rec pdbRecord, limit int64) ([]byte, error) {
	if rec.length < 0 {
		return nil, fmt.Errorf("%w: negative record length", ErrMalformed)
	}
	if rec.length > limit {
		return nil, fmt.Errorf("%w: record length %d exceeds limit %d", ErrTooLarge, rec.length, limit)
	}
	buf := make([]byte, rec.length)
	if rec.length == 0 {
		return buf, nil
	}
	if _, err := src.ReadAt(buf, rec.offset); err != nil {
		return nil, fmt.Errorf("%w: reading record at %d: %v", ErrMalformed, rec.offset, err)
	}
	return buf, nil
}

// readMOBIHeader parses a PalmDOC + MOBI + EXTH header record.
func readMOBIHeader(src io.ReaderAt, rec pdbRecord, baseRecord int) (mobiHeader, error) {
	if rec.length < 16 {
		return mobiHeader{}, fmt.Errorf("%w: header record too short (%d bytes)", ErrMalformed, rec.length)
	}
	data, err := readRecord(src, rec, MaxHeaderRecordBytes)
	if err != nil {
		return mobiHeader{}, err
	}
	h := mobiHeader{
		baseRecord:       baseRecord,
		compression:      binary.BigEndian.Uint16(data[0:2]),
		textLength:       int64(binary.BigEndian.Uint32(data[4:8])),
		textRecordCount:  int(binary.BigEndian.Uint16(data[8:10])),
		recordSize:       int(binary.BigEndian.Uint16(data[10:12])),
		encryptionType:   binary.BigEndian.Uint16(data[12:14]),
		textEncoding:     encodingUTF8,
		firstImageIndex:  -1,
		huffRecordOffset: -1,
		fdstRecordOffset: -1,
		ncxIndex:         -1,
		fragIndex:        -1,
		skelIndex:        -1,
		kf8Boundary:      -1,
		coverOffset:      -1,
		thumbOffset:      -1,
	}

	if len(data) < 24 || string(data[16:20]) != "MOBI" {
		return mobiHeader{}, fmt.Errorf("%w: missing MOBI header signature", ErrMalformed)
	}
	hdrLen := binary.BigEndian.Uint32(data[20:24])
	if hdrLen < 16 || uint64(16)+uint64(hdrLen) > uint64(len(data)) {
		return mobiHeader{}, fmt.Errorf("%w: invalid MOBI header length %d", ErrMalformed, hdrLen)
	}
	hdrEnd := 16 + int(hdrLen)

	u32 := func(off int) (uint32, bool) {
		if off+4 > hdrEnd {
			return 0, false
		}
		return binary.BigEndian.Uint32(data[off : off+4]), true
	}
	u16 := func(off int) (uint16, bool) {
		if off+2 > hdrEnd {
			return 0, false
		}
		return binary.BigEndian.Uint16(data[off : off+2]), true
	}

	if v, ok := u32(28); ok && (v == encodingCP1252 || v == encodingUTF8) {
		h.textEncoding = v
	}
	if v, ok := u32(36); ok {
		h.fileVersion = v
	}
	if fnOff, ok := u32(84); ok {
		if fnLen, ok := u32(88); ok && fnLen > 0 {
			end := uint64(fnOff) + uint64(fnLen)
			if end <= uint64(len(data)) && fnLen <= MaxFieldBytes*4 {
				h.rawTitle = decodeText(data[fnOff:end], h.textEncoding)
			}
		}
	}
	if v, ok := u32(92); ok {
		h.locale = v
	}
	if v, ok := u32(108); ok && v != noIndex {
		h.firstImageIndex = int(v)
	}
	if v, ok := u32(112); ok && v != noIndex {
		h.huffRecordOffset = int(v)
	}
	if v, ok := u32(116); ok {
		h.huffRecordCount = int(v)
	}
	exthFlags, _ := u32(128)

	if h.fileVersion >= 8 {
		if v, ok := u32(192); ok && v != noIndex {
			h.fdstRecordOffset = int(v)
		}
		if v, ok := u32(196); ok {
			h.fdstCount = int(v)
		}
	}
	if v, ok := u16(242); ok {
		h.extraDataFlags = v
	}
	if v, ok := u32(244); ok && v != noIndex {
		h.ncxIndex = int(v)
	}
	if h.fileVersion >= 8 {
		if v, ok := u32(248); ok && v != noIndex {
			h.fragIndex = int(v)
		}
		if v, ok := u32(252); ok && v != noIndex {
			h.skelIndex = int(v)
		}
	}

	if exthFlags&0x40 != 0 && hdrEnd+12 <= len(data) && string(data[hdrEnd:hdrEnd+4]) == "EXTH" {
		if err := parseEXTH(data[hdrEnd:], &h); err != nil {
			return mobiHeader{}, err
		}
	}

	return h, nil
}

// parseEXTH reads EXTH metadata records from exth, bounds-checking every
// declared length and count against len(exth).
func parseEXTH(exth []byte, h *mobiHeader) error {
	if len(exth) < 12 || string(exth[0:4]) != "EXTH" {
		return nil
	}
	totalLen := binary.BigEndian.Uint32(exth[4:8])
	count := binary.BigEndian.Uint32(exth[8:12])
	if totalLen < 12 || uint64(totalLen) > uint64(len(exth)) {
		return fmt.Errorf("%w: EXTH length %d outside header record (%d bytes)", ErrMalformed, totalLen, len(exth))
	}
	if count > MaxEXTHRecords {
		return fmt.Errorf("%w: EXTH record count %d exceeds limit %d", ErrTooLarge, count, MaxEXTHRecords)
	}
	pos := 12
	end := int(totalLen)
	for range count {
		if pos+8 > end {
			return fmt.Errorf("%w: truncated EXTH record", ErrMalformed)
		}
		recType := binary.BigEndian.Uint32(exth[pos : pos+4])
		recLen := binary.BigEndian.Uint32(exth[pos+4 : pos+8])
		if recLen < 8 || uint64(pos)+uint64(recLen) > uint64(end) {
			return fmt.Errorf("%w: invalid EXTH record length %d", ErrMalformed, recLen)
		}
		val := exth[pos+8 : pos+int(recLen)]
		pos += int(recLen)

		switch recType {
		case 100: // Author
			if len(h.exthAuthors) < MaxAuthors {
				if s := epubutil.Clip(decodeText(val, h.textEncoding), MaxFieldBytes); s != "" {
					h.exthAuthors = append(h.exthAuthors, s)
				}
			}
		case 101: // Publisher
			if h.exthPublisher == "" {
				h.exthPublisher = epubutil.Clip(decodeText(val, h.textEncoding), MaxFieldBytes)
			}
		case 103: // Description
			if h.exthDescription == "" {
				h.exthDescription = epubutil.PlainDescription(decodeText(val, h.textEncoding), MaxDescriptionBytes)
			}
		case 104: // ISBN
			if len(h.exthIdentifiers) < MaxAuthors {
				if s := epubutil.Clip(decodeText(val, h.textEncoding), MaxFieldBytes); s != "" {
					h.exthIdentifiers = append(h.exthIdentifiers, epubutil.Clip("isbn:"+s, MaxFieldBytes))
				}
			}
		case 106: // Publishing date
			if h.exthPublished == "" {
				h.exthPublished = epubutil.Clip(decodeText(val, h.textEncoding), MaxLanguageBytes)
			}
		case 113, 504: // ASIN
			if len(h.exthIdentifiers) < MaxAuthors {
				if s := epubutil.Clip(decodeText(val, h.textEncoding), MaxFieldBytes); s != "" {
					h.exthIdentifiers = append(h.exthIdentifiers, epubutil.Clip("asin:"+s, MaxFieldBytes))
				}
			}
		case 121: // KF8 boundary record index
			if len(val) == 4 {
				if v := binary.BigEndian.Uint32(val); v != noIndex {
					h.kf8Boundary = int(v)
				}
			}
		case 201: // Cover offset (relative to firstImageIndex)
			if len(val) == 4 {
				if v := binary.BigEndian.Uint32(val); v != noIndex {
					h.coverOffset = int(v)
				}
			}
		case 202: // Thumbnail offset (fallback cover)
			if len(val) == 4 {
				if v := binary.BigEndian.Uint32(val); v != noIndex {
					h.thumbOffset = int(v)
				}
			}
		case 203: // Has fake cover
			if len(val) == 4 && binary.BigEndian.Uint32(val) == 1 {
				h.hasFakeCover = true
			}
		case 503: // Updated title
			if s := epubutil.Clip(decodeText(val, h.textEncoding), MaxFieldBytes); s != "" {
				h.exthTitle = s
			}
		case 524: // Language
			if h.exthLanguage == "" {
				h.exthLanguage = epubutil.Clip(decodeText(val, h.textEncoding), MaxLanguageBytes)
			}
		}
	}
	return nil
}

// validateTextHeader enforces size and count bounds on the PalmDOC text header
// before any text records are read.
func validateTextHeader(h mobiHeader, numRecords int) error {
	switch h.compression {
	case compressionNone, compressionPalmDOC, compressionHuff:
	default:
		return fmt.Errorf("%w: unsupported compression type %d", ErrMalformed, h.compression)
	}
	if h.textLength < 0 || h.textLength > MaxTotalTextBytes {
		return fmt.Errorf("%w: text length %d exceeds limit %d", ErrTooLarge, h.textLength, MaxTotalTextBytes)
	}
	if h.textRecordCount > 0 {
		if h.recordSize == 0 {
			return fmt.Errorf("%w: zero text record size", ErrMalformed)
		}
		if h.recordSize > MaxTextRecordBytes {
			return fmt.Errorf("%w: text record size %d exceeds limit %d", ErrTooLarge, h.recordSize, MaxTextRecordBytes)
		}
		if h.baseRecord+1+h.textRecordCount > numRecords {
			return fmt.Errorf("%w: text record count %d exceeds available records %d", ErrMalformed, h.textRecordCount, numRecords)
		}
	}
	return nil
}

// resolveMagicRecord checks baseRecord+offset first (standard for standalone
// and Kindlegen combo KF8 sections) and falls back to absolute offset,
// confirming the 4-byte record signature matches magic.
func resolveMagicRecord(src io.ReaderAt, records []pdbRecord, baseRecord, offset int, magic string) int {
	if offset < 0 {
		return -1
	}
	check := func(idx int) bool {
		if idx < 0 || idx >= len(records) || records[idx].length < int64(len(magic)) {
			return false
		}
		var sig [4]byte
		if _, err := src.ReadAt(sig[:len(magic)], records[idx].offset); err != nil {
			return false
		}
		return string(sig[:len(magic)]) == magic
	}
	if baseRecord > 0 && check(baseRecord+offset) {
		return baseRecord + offset
	}
	if check(offset) {
		return offset
	}
	return -1
}

// buildMetadata constructs bounded epubutil.Metadata from primary (and optional
// fallback) headers plus the PalmDB database name.
func buildMetadata(dbName string, primary, fallback mobiHeader) epubutil.Metadata {
	var m epubutil.Metadata
	first := func(vals ...string) string {
		for _, v := range vals {
			if s := epubutil.Clip(v, MaxFieldBytes); s != "" {
				return s
			}
		}
		return ""
	}
	m.Title = first(primary.exthTitle, primary.rawTitle, fallback.exthTitle, fallback.rawTitle, dbName)
	authors := primary.exthAuthors
	if len(authors) == 0 {
		authors = fallback.exthAuthors
	}
	for _, name := range authors {
		if len(m.Authors) >= MaxAuthors {
			break
		}
		m.Authors = append(m.Authors, epubutil.Author{Name: name})
	}
	m.Publisher = first(primary.exthPublisher, fallback.exthPublisher)
	m.Published = epubutil.Clip(first(primary.exthPublished, fallback.exthPublished), MaxLanguageBytes)
	if primary.exthDescription != "" {
		m.Description = primary.exthDescription
	} else {
		m.Description = fallback.exthDescription
	}
	lang := first(primary.exthLanguage, fallback.exthLanguage, localeTag(primary.locale), localeTag(fallback.locale))
	m.Language = epubutil.Clip(lang, MaxLanguageBytes)
	ids := primary.exthIdentifiers
	if len(ids) == 0 {
		ids = fallback.exthIdentifiers
	}
	if len(ids) > 0 {
		m.Identifiers = append([]string(nil), ids[:min(len(ids), MaxAuthors)]...)
	}
	return m
}

// decodeText decodes a raw MOBI header or EXTH string according to encoding.
func decodeText(b []byte, encoding uint32) string {
	if encoding == encodingCP1252 {
		return decodeCP1252(b)
	}
	return string(b)
}

// cp1252High maps Windows-1252 bytes 0x80..0x9F to Unicode runes.
var cp1252High = [32]rune{
	0x20AC, 0xFFFD, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
	0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0xFFFD, 0x017D, 0xFFFD,
	0xFFFD, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
	0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0xFFFD, 0x017E, 0x0178,
}

// decodeCP1252 converts Windows-1252 bytes to UTF-8.
func decodeCP1252(b []byte) string {
	var sb strings.Builder
	sb.Grow(len(b))
	for _, c := range b {
		switch {
		case c < 0x80:
			sb.WriteByte(c)
		case c < 0xA0:
			sb.WriteRune(cp1252High[c-0x80])
		default:
			sb.WriteRune(rune(c))
		}
	}
	return sb.String()
}

// cp1252Reader streams Windows-1252 bytes from r as UTF-8.
type cp1252Reader struct {
	r   io.Reader
	in  [4096]byte
	out []byte
}

func (c *cp1252Reader) Read(p []byte) (int, error) {
	if len(c.out) > 0 {
		n := copy(p, c.out)
		c.out = c.out[n:]
		return n, nil
	}
	n, err := c.r.Read(c.in[:])
	if n == 0 {
		return 0, err
	}
	c.out = c.out[:0]
	for _, b := range c.in[:n] {
		switch {
		case b < 0x80:
			c.out = append(c.out, b)
		case b < 0xA0:
			c.out = utf8.AppendRune(c.out, cp1252High[b-0x80])
		default:
			c.out = utf8.AppendRune(c.out, rune(b))
		}
	}
	copied := copy(p, c.out)
	c.out = c.out[copied:]
	return copied, err
}

// localeTag maps the MOBI header's primary language ID (low byte of locale) to
// a BCP 47 tag when EXTH 524 is absent.
func localeTag(locale uint32) string {
	switch locale & 0xFF {
	case 0x01:
		return "ar"
	case 0x04:
		return "zh"
	case 0x05:
		return "cs"
	case 0x06:
		return "da"
	case 0x07:
		return "de"
	case 0x08:
		return "el"
	case 0x09:
		return "en"
	case 0x0A:
		return "es"
	case 0x0B:
		return "fi"
	case 0x0C:
		return "fr"
	case 0x0D:
		return "he"
	case 0x0E:
		return "hu"
	case 0x10:
		return "it"
	case 0x11:
		return "ja"
	case 0x12:
		return "ko"
	case 0x13:
		return "nl"
	case 0x14:
		return "no"
	case 0x15:
		return "pl"
	case 0x16:
		return "pt"
	case 0x18:
		return "ro"
	case 0x19:
		return "ru"
	case 0x1D:
		return "sv"
	case 0x1F:
		return "tr"
	case 0x22:
		return "uk"
	case 0x2A:
		return "vi"
	default:
		return ""
	}
}

func lowerASCII(s string) string {
	return strings.ToLower(s)
}
