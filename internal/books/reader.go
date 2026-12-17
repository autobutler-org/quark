package books

// cspell:ignore epubutil reflowable

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"

	"github.com/autobutler-org/quark/pkg/util/epubutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// RefusalCode says, in a word the client can switch on, why a book cannot
// be read.
type RefusalCode string

// The refusal codes.
const (
	// RefusalProtected is a DRM-protected book.
	RefusalProtected RefusalCode = "protected"
	// RefusalFixedLayout is a fixed-layout book, whose pages the reader
	// does not draw.
	RefusalFixedLayout RefusalCode = "fixedLayout"
	// RefusalMalformed is a file that is not a readable EPUB: not a zip, a
	// truncated one, or one with no package document.
	RefusalMalformed RefusalCode = "malformed"
	// RefusalTooLarge is a book or a part of one past a reading bound.
	RefusalTooLarge RefusalCode = "tooLarge"
)

// Refusal is a book this server will not read, and why.
type Refusal struct {
	Code RefusalCode
	Err  error
}

func (r *Refusal) Error() string { return r.Err.Error() }
func (r *Refusal) Unwrap() error { return r.Err }

// HTTPStatus answers a refusal with 422: the request was sound, the book
// is not one the reader can show.
func (r *Refusal) HTTPStatus() int { return http.StatusUnprocessableEntity }

var (
	// ErrNoDevice is a serial with no files namespace: a drive that is not
	// plugged in. Its text is the one every files route answers with, which
	// the app reads as "this drive isn't connected" (#3981).
	ErrNoDevice = errors.New("storage device not found")
	// ErrNoBook is a path with no file at it.
	ErrNoBook = errors.New("file not found")
)

// refusalFor names why err stops a book from being read, or nil when err is
// not about the book itself.
func refusalFor(err error) *Refusal {
	switch {
	case errors.Is(err, epubutil.ErrProtected):
		return &Refusal{Code: RefusalProtected, Err: errors.New("this book is copy-protected")}
	case errors.Is(err, epubutil.ErrTooLarge):
		return &Refusal{Code: RefusalTooLarge, Err: err}
	case errors.Is(err, epubutil.ErrMalformed):
		return &Refusal{Code: RefusalMalformed, Err: err}
	}
	return nil
}

// Unreadable is why the reader cannot show book's chapters, or nil when it
// can: protection first, since a protected book cannot be read at all, and
// then a fixed layout.
func Unreadable(book *epubutil.Book) *Refusal {
	switch {
	case book.Protected:
		return refusalFor(epubutil.ErrProtected)
	case book.Layout == epubutil.LayoutFixed:
		return &Refusal{Code: RefusalFixedLayout, Err: errors.New("this book has a fixed layout, which the reader does not show")}
	}
	return nil
}

// OpenEPUBParams names one EPUB on one drive.
type OpenEPUBParams struct {
	Ctx      context.Context
	Registry vfs.Registry
	// Serial is the drive, empty for the internal one.
	Serial string
	// Path is the book's files-relative path.
	Path string
}

// OpenEPUBResult is an opened EPUB, read in place.
type OpenEPUBResult struct {
	Book *epubutil.Book
	// Source and Size are the file the book was read from, for
	// [epubutil.WriteChapter] and [epubutil.OpenImage].
	Source io.ReaderAt
	Size   int64
	// Close closes the file.
	Close func() error
}

// OpenEPUB opens the EPUB at Path on the drive Serial and reads its
// package document, never the file whole. A drive that is not plugged in is
// [ErrNoDevice], a path with no file [ErrNoBook], and a file that is not a
// readable EPUB a [*Refusal]. On success the caller closes the result.
func OpenEPUB(params OpenEPUBParams) (OpenEPUBResult, error) {
	fsys, err := vfs.FilesFS(params.Registry, params.Serial)
	if errors.Is(err, vfs.ErrNotFound) {
		return OpenEPUBResult{}, ErrNoDevice
	}
	if err != nil {
		return OpenEPUBResult{}, err
	}
	f, err := fsys.Open(params.Ctx, params.Path)
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrIsDirectory) || errors.Is(err, vfs.ErrPermissionDenied) {
		return OpenEPUBResult{}, ErrNoBook
	}
	if err != nil {
		return OpenEPUBResult{}, fmt.Errorf("opening %s: %w", params.Path, err)
	}
	size, err := f.Seek(0, io.SeekEnd)
	if err != nil {
		_ = f.Close()
		return OpenEPUBResult{}, fmt.Errorf("sizing %s: %w", params.Path, err)
	}
	book, err := epubutil.Open(f, size)
	if err != nil {
		_ = f.Close()
		if refusal := refusalFor(err); refusal != nil {
			return OpenEPUBResult{}, refusal
		}
		return OpenEPUBResult{}, fmt.Errorf("reading %s: %w", params.Path, err)
	}
	return OpenEPUBResult{Book: book, Source: f, Size: size, Close: f.Close}, nil
}

// ManifestJSON is what GET /books/manifest answers: what an EPUB says about
// itself and how it reads, short of its text.
type ManifestJSON struct {
	Metadata MetadataJSON `json:"metadata"`
	// Contents is the table of contents, empty when the book has none.
	Contents []ContentsJSON `json:"contents"`
	// Spine is the reading order; GET /books/chapter takes an index into it.
	Spine []SpineJSON `json:"spine"`
	// Layout is reflowable or fixed.
	Layout   string `json:"layout"`
	HasCover bool   `json:"hasCover"`
	// Cover is the cover picture's part, for GET /books/part; absent when
	// the book has no cover that endpoint serves.
	Cover string `json:"cover,omitempty"`
	// Unreadable is why the reader cannot show the book's chapters: a
	// protected book or a fixed-layout one. Absent when it can.
	Unreadable *RefusalJSON `json:"unreadable,omitempty"`
}

// MetadataJSON is a book's OPF metadata.
type MetadataJSON struct {
	Title     string       `json:"title"`
	TitleSort string       `json:"titleSort,omitempty"`
	Authors   []AuthorJSON `json:"authors"`
	Series    string       `json:"series,omitempty"`
	// SeriesIndex is the book's number in its series; 0 when it has none.
	SeriesIndex float64 `json:"seriesIndex,omitempty"`
	Language    string  `json:"language,omitempty"`
	Publisher   string  `json:"publisher,omitempty"`
	Published   string  `json:"published,omitempty"`
	// Description is plain text, any markup the book gave it dropped;
	// paragraphs are apart by a blank line.
	Description string   `json:"description,omitempty"`
	Identifiers []string `json:"identifiers"`
}

// AuthorJSON is one author of a book.
type AuthorJSON struct {
	Name   string `json:"name"`
	FileAs string `json:"fileAs,omitempty"`
}

// ContentsJSON is one table of contents entry.
type ContentsJSON struct {
	Title string `json:"title"`
	// Spine is the index of the chapter the entry points at, -1 for none.
	Spine    int            `json:"spine"`
	Fragment string         `json:"fragment,omitempty"`
	Children []ContentsJSON `json:"children,omitempty"`
}

// SpineJSON is one part of the reading order.
type SpineJSON struct {
	Part      string `json:"part"`
	MediaType string `json:"mediaType"`
	// Linear is false for a part read only when something links to it.
	Linear bool `json:"linear"`
	// Size is the uncompressed size the zip declares, the weight of the
	// part in the whole book's progress.
	Size int64 `json:"size"`
}

// RefusalJSON is why a book cannot be read.
type RefusalJSON struct {
	Error string `json:"error"`
	// Code is protected, fixedLayout, malformed or tooLarge.
	Code RefusalCode `json:"code"`
}

// Manifest maps what [epubutil.Open] read into the manifest JSON.
func Manifest(book *epubutil.Book) ManifestJSON {
	m := book.Metadata
	out := ManifestJSON{
		Metadata: MetadataJSON{
			Title: m.Title, TitleSort: m.TitleSort, Authors: make([]AuthorJSON, 0, len(m.Authors)),
			Series: m.Series, SeriesIndex: m.SeriesIndex, Language: m.Language, Publisher: m.Publisher,
			Published: m.Published, Description: m.Description, Identifiers: append([]string{}, m.Identifiers...),
		},
		Contents: contentsJSON(book.Contents),
		Spine:    make([]SpineJSON, 0, len(book.Spine)),
		Layout:   string(book.Layout),
	}
	for _, a := range m.Authors {
		out.Metadata.Authors = append(out.Metadata.Authors, AuthorJSON{Name: a.Name, FileAs: a.FileAs})
	}
	for _, s := range book.Spine {
		out.Spine = append(out.Spine, SpineJSON{Part: s.Part, MediaType: s.MediaType, Linear: s.Linear, Size: s.Size})
	}
	if img, ok := book.Image(book.Cover); ok {
		out.HasCover, out.Cover = true, img.Part
	}
	if refusal := Unreadable(book); refusal != nil {
		out.Unreadable = &RefusalJSON{Error: refusal.Error(), Code: refusal.Code}
	}
	return out
}

func contentsJSON(entries []epubutil.ContentsEntry) []ContentsJSON {
	out := make([]ContentsJSON, 0, len(entries))
	for _, e := range entries {
		entry := ContentsJSON{Title: e.Title, Spine: e.Spine, Fragment: e.Fragment}
		if len(e.Children) > 0 {
			entry.Children = contentsJSON(e.Children)
		}
		out = append(out, entry)
	}
	return out
}
