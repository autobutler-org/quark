package epubutil

// cspell:ignore epubutil

import (
	"context"
	"errors"
	"fmt"
	"io"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/docreadutil"
	"github.com/autobutler-org/quark/pkg/util/officezip"
)

// MaxChapterBytes bounds one chapter unpacked. A chapter is streamed, so
// this bounds the time a read takes, not the memory it holds.
const MaxChapterBytes = 64 << 20

// maxStylesheetBytes is what the package budget allows a chapter's
// stylesheets beside the chapter itself.
const maxStylesheetBytes = 1 << 20

// chapterTypes are the media types of a spine item read as a chapter.
var chapterTypes = map[string]bool{
	"application/xhtml+xml": true,
	"text/html":             true,
	"image/svg+xml":         true,
}

var (
	// ErrNoChapter is a spine index the book does not have, or a spine
	// item that is not text.
	ErrNoChapter = errors.New("epubutil: no such chapter")
	// ErrProtected is a book whose chapters are DRM-protected, which
	// cannot be read.
	ErrProtected = errors.New("epubutil: the book is DRM-protected")
)

// chapterLimits are the officezip bounds a chapter is read under: the
// package's, with room for one chapter and its stylesheets.
var chapterLimits = func() officezip.Limits {
	l := limits
	l.MaxPartBytes = MaxChapterBytes
	l.MaxTotalBytes = MaxChapterBytes + maxStylesheetBytes
	return l
}()

// ChapterParams says which chapter [WriteChapter] streams and where.
type ChapterParams struct {
	// Ctx ends the stream early when it is done; nil never does.
	Ctx context.Context
	// Source and Size are the EPUB, read in place.
	Source io.ReaderAt
	Size   int64
	// Book is what [Open] read from Source.
	Book *Book
	// Spine is the chapter's index in Book.Spine.
	Spine int
	// Out receives the NDJSON block stream.
	Out io.Writer
	// Limits bounds the conversion; zero is docreadutil's defaults. A
	// caller that wants only the opening of a chapter lowers
	// MaxOutputBytes, which also bounds the text held for a paragraph not
	// yet written.
	Limits docreadutil.Limits
}

// WriteChapter streams one chapter of the reading order as docreadutil's
// NDJSON block stream, one block per line, never holding the chapter
// whole: see [docreadutil.ConvertXHTML] for what the chapter becomes and
// what is never shown. An image names its part in the package, and a link
// to another part of the reading order carries a [docreadutil.Locator].
//
// A spine index the book does not have is [ErrNoChapter], and a protected
// book [ErrProtected], both before anything is written. A chapter past
// [MaxChapterBytes] is [ErrTooLarge].
func WriteChapter(params ChapterParams) (docreadutil.ConvertResult, error) {
	book := params.Book
	if book == nil || params.Spine < 0 || params.Spine >= len(book.Spine) {
		return docreadutil.ConvertResult{}, fmt.Errorf("%w: %d", ErrNoChapter, params.Spine)
	}
	if book.Protected {
		return docreadutil.ConvertResult{}, ErrProtected
	}
	item := book.Spine[params.Spine]
	if !chapterTypes[item.MediaType] {
		return docreadutil.ConvertResult{}, fmt.Errorf("%w: %s is %s", ErrNoChapter, item.Part, item.MediaType)
	}
	pkg, err := officezip.Open(params.Source, params.Size, chapterLimits)
	if err != nil {
		return docreadutil.ConvertResult{}, err
	}
	rc, err := pkg.PartLimited(item.Part, MaxChapterBytes)
	if err != nil {
		return docreadutil.ConvertResult{}, err
	}
	defer rc.Close()
	spine := make(map[string]int, len(book.Spine))
	for i, s := range book.Spine {
		if _, seen := spine[strings.ToLower(s.Part)]; !seen {
			spine[strings.ToLower(s.Part)] = i
		}
	}
	return docreadutil.ConvertXHTML(docreadutil.XHTMLParams{
		Ctx:     params.Ctx,
		Source:  rc,
		Package: chapterPackage{pkg: pkg, part: item.Part, spine: spine},
		Spine:   params.Spine,
		Out:     params.Out,
		Limits:  params.Limits,
	})
}

// chapterPackage is the package as a chapter sees it.
type chapterPackage struct {
	pkg *officezip.Package
	// part is the chapter's part name, which hrefs resolve against.
	part string
	// spine maps a lowercased part name to its index in the reading
	// order.
	spine map[string]int
}

// Resolve resolves an href's path against the chapter to a part the
// package holds.
func (c chapterPackage) Resolve(href string) (string, bool) {
	part, ok := officezip.ResolveTarget(c.part, href)
	if !ok || !c.pkg.Has(part) {
		return "", false
	}
	return part, true
}

// Spine is a part's index in the reading order.
func (c chapterPackage) Spine(part string) (int, bool) {
	i, ok := c.spine[strings.ToLower(part)]
	return i, ok
}

// Open opens a part, capped at limit bytes.
func (c chapterPackage) Open(part string, limit int64) (io.ReadCloser, error) {
	return c.pkg.PartLimited(part, limit)
}
