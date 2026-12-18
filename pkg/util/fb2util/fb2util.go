// Package fb2util reads FictionBook 2.x (.fb2) files — plain XML or wrapped
// as a single .fb2 inside a .fb2.zip or .fbz zip archive — in place: metadata
// from <title-info>, chapters and table of contents from nested <section>
// elements, note bodies from <body name="notes">, and streaming base64-decoded
// <binary> pictures.
//
// An FB2 file is untrusted input. Zip wrappers are opened through [officezip],
// bounding entry count, directory size, compression ratio, and uncompressed
// bytes. XML is decoded with non-UTF-8 encodings honored from the XML
// declaration (such as windows-1251, koi8-r, or iso-8859-1), and streamed
// through a text splitter that breaks arbitrarily large text and <binary>
// nodes into fixed chunks so neither [Open], [WriteChapter], nor [OpenImage]
// ever buffers a whole document or picture in memory. Element count, nesting
// depth, single-tag size, spine length, TOC depth/count, and every metadata
// field are strictly bounded.
package fb2util

import (
	"errors"
	"fmt"
	"io"
	"path"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/epubutil"
	"github.com/autobutler-org/quark/pkg/util/officezip"
)

// Bounds on what an FB2 file may cost to read and what is kept from it.
const (
	// MaxZipEntries bounds the entries of a .fb2.zip or .fbz archive.
	MaxZipEntries = 64
	// MaxDocumentBytes bounds the uncompressed XML read in one pass. A book
	// with a 100 MiB embedded base64 picture is ~134 MiB of XML, so this
	// bounds total read time while still streaming large embedded pictures.
	MaxDocumentBytes = 256 << 20
	// MaxElements bounds the XML elements read in one pass.
	MaxElements = 500_000
	// MaxDepth bounds how deeply XML elements may nest.
	MaxDepth = 64
	// MaxRatio bounds the declared compression ratio for .fb2.zip / .fbz.
	MaxRatio = 200
	// MaxSpine bounds the chapters kept in the reading order.
	MaxSpine = epubutil.MaxSpine
	// MaxContents bounds the table of contents entries kept across all levels.
	MaxContents = epubutil.MaxContents
	// MaxContentsDepth bounds how deeply the table of contents nests.
	MaxContentsDepth = epubutil.MaxContentsDepth
	// MaxImages bounds the <binary> pictures indexed.
	MaxImages = 10_000
	// MaxAnchors bounds the id-to-spine entries recorded for links and notes.
	MaxAnchors = 50_000
	// MaxFieldBytes bounds a title, author, series, or TOC entry title.
	MaxFieldBytes = epubutil.MaxFieldBytes
	// MaxLanguageBytes bounds a language tag or publication date.
	MaxLanguageBytes = epubutil.MaxLanguageBytes
	// MaxDescriptionBytes bounds the <annotation> description.
	MaxDescriptionBytes = epubutil.MaxDescriptionBytes
	// MaxAuthors bounds the authors and identifiers kept.
	MaxAuthors = epubutil.MaxAuthors
	// MaxImageBytes is the default cap on one picture [OpenImage] streams,
	// matching [epubutil.MaxImageBytes].
	MaxImageBytes = epubutil.MaxImageBytes
	// maxTagBytes bounds a single XML tag, comment, or processing instruction.
	maxTagBytes = 256 << 10
	// splitTextAt bounds a single XML text or CDATA chunk before the stream
	// splitter breaks it so encoding/xml never buffers huge text or <binary>
	// nodes.
	splitTextAt = 64 << 10
)

var (
	// ErrMalformed is a file that is not a readable FB2 or FB2 archive:
	// truncated, invalid XML, unknown encoding, or a zip without a single
	// .fb2 entry. It is [officezip.ErrMalformed].
	ErrMalformed = officezip.ErrMalformed
	// ErrTooLarge is an FB2 file or picture past one of the bounds. It is
	// [officezip.ErrTooLarge].
	ErrTooLarge = officezip.ErrTooLarge
	// ErrNoChapter is a spine index the book does not have.
	ErrNoChapter = errors.New("fb2util: no such chapter")
	// ErrNoImage is a picture id the book does not hold as a raster image.
	ErrNoImage = errors.New("fb2util: no such picture")
)

// zipLimits are the officezip bounds a .fb2.zip or .fbz archive is opened under.
var zipLimits = officezip.Limits{
	MaxEntries:    MaxZipEntries,
	MaxPartBytes:  MaxDocumentBytes,
	MaxTotalBytes: MaxDocumentBytes,
	MaxElements:   MaxElements,
	MaxDepth:      MaxDepth,
	MaxRatio:      MaxRatio,
}

// Open reads the FB2 held by src, size bytes long — either a plain .fb2 XML
// file or a .fb2.zip / .fbz archive holding a single .fb2 entry — and returns
// its metadata, reading order, table of contents, cover, and indexed raster
// pictures. Neither the document nor any <binary> picture is buffered whole.
func Open(src io.ReaderAt, size int64) (*Book, error) {
	stream, err := openXMLStream(src, size, "", MaxDocumentBytes)
	if err != nil {
		return nil, err
	}
	defer func() { _ = stream.Close() }()
	book, err := parseBook(stream.dec)
	if err != nil {
		return nil, err
	}
	book.zipEntry = stream.zipEntry
	return book, nil
}

// isZipMagic reports whether the first 4 bytes of src are a zip header.
func isZipMagic(src io.ReaderAt, size int64) bool {
	if size < 4 {
		return false
	}
	var magic [4]byte
	n, _ := src.ReadAt(magic[:], 0)
	if n < 4 {
		return false
	}
	return magic[0] == 'P' && magic[1] == 'K' &&
		((magic[2] == 0x03 && magic[3] == 0x04) || (magic[2] == 0x05 && magic[3] == 0x06))
}

// findFB2Entry locates the single .fb2 file inside a .fb2.zip or .fbz archive,
// skipping directories and macOS resource-fork metadata (__MACOSX/ or ._).
func findFB2Entry(pkg *officezip.Package) (string, error) {
	var found string
	for _, name := range pkg.Names() {
		if strings.HasSuffix(name, "/") {
			continue
		}
		if strings.HasPrefix(name, "__MACOSX/") || strings.HasPrefix(path.Base(name), "._") {
			continue
		}
		if strings.EqualFold(path.Ext(name), ".fb2") {
			if found != "" {
				return "", fmt.Errorf("%w: zip archive holds more than one .fb2 entry", ErrMalformed)
			}
			found = name
		}
	}
	if found == "" {
		return "", fmt.Errorf("%w: zip archive holds no .fb2 entry", ErrMalformed)
	}
	return found, nil
}

func eqFold(a, b string) bool { return strings.EqualFold(a, b) }

func clip(s string) string { return epubutil.Clip(s, MaxFieldBytes) }
