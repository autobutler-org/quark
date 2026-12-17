// Package epubutil reads an EPUB in place: what the book is (its OPF
// metadata), the order it reads in (the spine), its table of contents, its
// cover, its layout, and whether it is DRM-protected. [WriteChapter] streams
// one chapter's text as docreadutil's block stream, and [OpenImage] one of
// the raster pictures its manifest lists.
//
// An EPUB is untrusted input. [Open] reads it through [officezip], which
// bounds the zip's entry count and directory, refuses entry names that climb
// out of the package, caps every part it unpacks and the package's total,
// refuses a part that declares a compression ratio past [MaxRatio], and
// bounds each XML part's element count and depth. Only the parts asked for
// are read, straight from the [io.ReaderAt]; nothing is read whole. On top
// of that this package bounds what it keeps: the spine's length, the table of
// contents' size and depth, and every metadata field. Every href is resolved
// inside the package after percent-decoding, and one that escapes it is
// dropped.
package epubutil

// cspell:ignore rootfile rootfiles oebps dtbncx epubutil reflowable

import (
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/autobutler-org/quark/pkg/util/officezip"
)

// Bounds on what an EPUB may cost to read and what is kept from it.
const (
	// MaxEntries bounds the zip's entries.
	MaxEntries = 10_000
	// MaxPackageBytes bounds one XML part read: the container, the package
	// document, the navigation document, the NCX, encryption.xml, a cover
	// page.
	MaxPackageBytes = 4 << 20
	// maxUnpacked bounds what one Open unpacks, every part together.
	maxUnpacked = 24 << 20
	// maxElements bounds the elements of one XML part.
	maxElements = 100_000
	// maxDepth bounds how deeply one XML part's elements nest.
	maxDepth = 64
	// MaxRatio bounds the compression ratio a part read may declare.
	MaxRatio = 200
	// MaxSpine bounds the spine's length, and the manifest items kept.
	MaxSpine = 10_000
	// MaxContents bounds the table of contents' entries, all levels
	// together.
	MaxContents = 5_000
	// MaxContentsDepth bounds how deeply the table of contents nests; an
	// entry deeper is left out.
	MaxContentsDepth = 8
	// MaxFieldBytes bounds a title, an author, a series, a sort form, an
	// identifier, a table of contents title.
	MaxFieldBytes = 512
	// MaxLanguageBytes bounds a language tag and a date.
	MaxLanguageBytes = 35
	// MaxDescriptionBytes bounds a description.
	MaxDescriptionBytes = 4 << 10
	// MaxAuthors bounds the authors kept, and the identifiers.
	MaxAuthors = 32
)

// The parts an EPUB keeps in fixed places.
const (
	containerPart  = "META-INF/container.xml"
	encryptionPart = "META-INF/encryption.xml"
	rightsPart     = "META-INF/rights.xml"
	opfMediaType   = "application/oebps-package+xml"
	ncxMediaType   = "application/x-dtbncx+xml"
)

var (
	// ErrMalformed is a file that is not a readable EPUB: not a zip, a zip
	// with an unsafe entry name, no container.xml or package document, or
	// malformed XML in either. It is [officezip.ErrMalformed].
	ErrMalformed = officezip.ErrMalformed
	// ErrTooLarge is an EPUB past one of the bounds. It is
	// [officezip.ErrTooLarge].
	ErrTooLarge = officezip.ErrTooLarge
)

// limits are the officezip bounds an EPUB is read under.
var limits = officezip.Limits{
	MaxEntries:    MaxEntries,
	MaxPartBytes:  MaxPackageBytes,
	MaxTotalBytes: maxUnpacked,
	MaxElements:   maxElements,
	MaxDepth:      maxDepth,
	MaxRatio:      MaxRatio,
}

// Open reads the EPUB held by src, size bytes long: the OPF package document
// META-INF/container.xml names, the spine, the table of contents, the cover,
// the layout and the protection. A container or package document that
// cannot be read is an error, [ErrMalformed] or [ErrTooLarge]. A table of
// contents that cannot be read is no contents, and an encryption.xml that
// cannot be read marks the book protected; neither is an error.
func Open(src io.ReaderAt, size int64) (*Book, error) {
	pkg, err := officezip.Open(src, size, limits)
	if err != nil {
		return nil, err
	}
	opfPath, err := packagePath(pkg)
	if err != nil {
		return nil, err
	}
	dec, err := pkg.XML(opfPath)
	if err != nil {
		return nil, err
	}
	doc, err := parseOPF(dec)
	_ = dec.Close()
	if err != nil {
		return nil, err
	}
	b := &Book{Package: opfPath, Metadata: doc.finish(), Layout: LayoutReflowable}
	if doc.layout != "" {
		b.Layout = doc.layout
	}
	b.Spine = doc.readingOrder(pkg, opfPath)
	b.Cover = doc.cover(pkg, opfPath)
	b.Images = doc.images(pkg, opfPath)
	b.Contents = doc.contents(pkg, opfPath, b.Spine)
	b.Protected = protected(pkg)
	return b, nil
}

// ReadOPF reads the metadata of a package document on its own, such as the
// metadata.opf Calibre keeps beside a book, at most [MaxPackageBytes] of it.
func ReadOPF(r io.Reader) (Metadata, error) {
	limited := &io.LimitedReader{R: r, N: MaxPackageBytes + 1}
	doc, err := parseOPF(xml.NewDecoder(limited))
	if limited.N <= 0 {
		return Metadata{}, fmt.Errorf("%w: the package document is larger than %d bytes", ErrTooLarge, MaxPackageBytes)
	}
	if err != nil {
		return Metadata{}, err
	}
	return doc.finish(), nil
}

// xContainer is an EPUB's META-INF/container.xml.
type xContainer struct {
	Rootfiles []struct {
		FullPath  string `xml:"full-path,attr"`
		MediaType string `xml:"media-type,attr"`
	} `xml:"rootfiles>rootfile"`
}

// packagePath reads container.xml for the package document's part name: the
// first rootfile of the OPF media type, or else the first rootfile.
func packagePath(pkg *officezip.Package) (string, error) {
	dec, err := pkg.XML(containerPart)
	if errors.Is(err, officezip.ErrMissingPart) {
		return "", fmt.Errorf("%w: no %s", ErrMalformed, containerPart)
	}
	if err != nil {
		return "", err
	}
	var container xContainer
	err = dec.Decode(&container)
	_ = dec.Close()
	if err != nil {
		return "", partError(containerPart, err)
	}
	found := ""
	for _, rf := range container.Rootfiles {
		part, ok := officezip.ResolveTarget("", rf.FullPath)
		if !ok || !pkg.Has(part) {
			continue
		}
		if rf.MediaType == opfMediaType {
			return part, nil
		}
		if found == "" {
			found = part
		}
	}
	if found == "" {
		return "", fmt.Errorf("%w: container.xml names no package document", ErrMalformed)
	}
	return found, nil
}

// partError reports a part that failed to decode: a limit it broke stays
// what it is, and anything else is malformed.
func partError(name string, err error) error {
	if errors.Is(err, ErrTooLarge) || errors.Is(err, ErrMalformed) {
		return err
	}
	return fmt.Errorf("%w: %s: %v", ErrMalformed, name, err)
}

// Clip cleans s for display and caps it at n bytes: runs of whitespace
// become one space, other control characters and invalid UTF-8 are dropped,
// and the cut falls on a character boundary.
func Clip(s string, n int) string {
	s = strings.Join(strings.Fields(strings.Map(func(r rune) rune {
		if r == utf8.RuneError || (unicode.IsControl(r) && !unicode.IsSpace(r)) {
			return -1
		}
		return r
	}, s)), " ")
	if len(s) <= n {
		return s
	}
	for n > 0 && !utf8.RuneStart(s[n]) {
		n--
	}
	return s[:n]
}

// clip caps a field at MaxFieldBytes.
func clip(s string) string { return Clip(s, MaxFieldBytes) }
