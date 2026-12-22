package books

// cspell:ignore archiveutil cbzutil epubutil mobiutil txtbookutil reflowable

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"path"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/archiveutil"
	"github.com/autobutler-org/quark/pkg/util/cbzutil"
	"github.com/autobutler-org/quark/pkg/util/docreadutil"
	"github.com/autobutler-org/quark/pkg/util/epubutil"
	"github.com/autobutler-org/quark/pkg/util/fb2util"
	"github.com/autobutler-org/quark/pkg/util/mobiutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/txtbookutil"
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
	var encrypted *archiveutil.EncryptedError
	var limit *archiveutil.LimitError
	var unsafe *archiveutil.UnsafeEntryError
	var unsupported *archiveutil.UnsupportedError
	switch {
	case errors.Is(err, epubutil.ErrProtected), errors.Is(err, mobiutil.ErrProtected):
		return &Refusal{Code: RefusalProtected, Err: errors.New("this book is copy-protected")}
	case errors.As(err, &encrypted):
		return &Refusal{Code: RefusalProtected, Err: errors.New("this comic is password-protected")}
	case errors.Is(err, epubutil.ErrTooLarge), errors.Is(err, txtbookutil.ErrTooLarge), errors.Is(err, mobiutil.ErrTooLarge), errors.As(err, &limit):
		return &Refusal{Code: RefusalTooLarge, Err: err}
	case errors.Is(err, epubutil.ErrMalformed), errors.Is(err, mobiutil.ErrMalformed), errors.As(err, &unsafe), errors.As(err, &unsupported):
		return &Refusal{Code: RefusalMalformed, Err: err}
	}
	return nil
}

// isNoChapter reports whether err means the requested chapter does not exist.
func isNoChapter(err error) bool {
	return errors.Is(err, epubutil.ErrNoChapter) || errors.Is(err, fb2util.ErrNoChapter) || errors.Is(err, txtbookutil.ErrNoChapter) || errors.Is(err, mobiutil.ErrNoChapter)
}

// isNoImage reports whether err means the requested picture does not exist.
func isNoImage(err error) bool {
	return errors.Is(err, epubutil.ErrNoImage) || errors.Is(err, fb2util.ErrNoImage) || errors.Is(err, mobiutil.ErrNoImage)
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

// UnreadableMobi is why the reader cannot show a Kindle book's chapters, or nil
// when it can.
func UnreadableMobi(book *mobiutil.Book) *Refusal {
	switch {
	case book.Protected:
		return refusalFor(mobiutil.ErrProtected)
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

// OpenEPUBResult is an opened book (EPUB or Kindle), read in place.
type OpenEPUBResult struct {
	Book *epubutil.Book
	Mobi *mobiutil.Book
	// Source and Size are the file the book was read from, for
	// streaming chapters and images.
	Source io.ReaderAt
	Size   int64
	// Close closes the file.
	Close func() error
}

// isPlainTextBook reports whether relPath is a .txt file the reader can open
// as a plain-text book (#4911).
func isPlainTextBook(relPath string) bool {
	return strings.EqualFold(path.Ext(relPath), ".txt")
}

// Manifest returns the ManifestJSON for this opened book.
func (o OpenEPUBResult) Manifest() ManifestJSON {
	if o.Mobi != nil {
		return ManifestMobi(o.Mobi)
	}
	return Manifest(o.Book)
}

// Unreadable returns why this book's chapters cannot be shown, or nil.
func (o OpenEPUBResult) Unreadable() *Refusal {
	if o.Mobi != nil {
		return UnreadableMobi(o.Mobi)
	}
	return Unreadable(o.Book)
}

// WriteChapter streams chapter index into out as NDJSON document blocks.
func (o OpenEPUBResult) WriteChapter(ctx context.Context, index int, out io.Writer) (docreadutil.ConvertResult, error) {
	if o.Mobi != nil {
		return mobiutil.WriteChapter(mobiutil.ChapterParams{
			Ctx:    ctx,
			Source: o.Source,
			Size:   o.Size,
			Book:   o.Mobi,
			Spine:  index,
			Out:    out,
		})
	}
	return epubutil.WriteChapter(epubutil.ChapterParams{
		Ctx:    ctx,
		Source: o.Source,
		Size:   o.Size,
		Book:   o.Book,
		Spine:  index,
		Out:    out,
	})
}

// OpenImage opens one raster picture from this opened book.
func (o OpenEPUBResult) OpenImage(part string) (epubutil.Image, io.ReadCloser, error) {
	if o.Mobi != nil {
		res, err := mobiutil.OpenImage(mobiutil.ImageParams{
			Source: o.Source, Size: o.Size, Book: o.Mobi, Part: part,
		})
		return res.Image, res.Reader, err
	}
	res, err := epubutil.OpenImage(epubutil.ImageParams{
		Source: o.Source, Size: o.Size, Book: o.Book, Part: part,
	})
	return res.Image, res.Reader, err
}

// OpenEPUB opens the EPUB or Kindle book at Path on the drive Serial and reads
// its header/metadata in place, never the file whole. A drive that is not
// plugged in is [ErrNoDevice], a path with no file [ErrNoBook], and a file that
// is not readable a [*Refusal]. On success the caller closes the result.
func OpenEPUB(params OpenEPUBParams) (OpenEPUBResult, error) {
	f, size, err := openBookFile(params.Ctx, params.Registry, params.Serial, params.Path)
	if err != nil {
		return OpenEPUBResult{}, err
	}
	var res OpenEPUBResult
	if storageutil.DetermineFileTypeFromPath(params.Path) == storageutil.FileTypeMobi {
		var mobi *mobiutil.Book
		mobi, err = mobiutil.Open(f, size)
		res = OpenEPUBResult{Mobi: mobi, Source: f, Size: size, Close: f.Close}
	} else {
		var book *epubutil.Book
		book, err = epubutil.Open(f, size)
		res = OpenEPUBResult{Book: book, Source: f, Size: size, Close: f.Close}
	}
	if err != nil {
		_ = f.Close()
		if refusal := refusalFor(err); refusal != nil {
			return OpenEPUBResult{}, refusal
		}
		return OpenEPUBResult{}, fmt.Errorf("reading %s: %w", params.Path, err)
	}
	return res, nil
}

// OpenComicParams names one comic (.cbz, .cbr, .cb7, or .cbt) on one drive.
type OpenComicParams struct {
	Ctx      context.Context
	Registry vfs.Registry
	// Serial is the drive, empty for the internal one.
	Serial string
	// Path is the comic's files-relative path.
	Path string
	// Cache is the bounded on-disk LRU page cache used for sequential comic
	// formats (.cbr, .cb7, .cbt). When nil, [NewDefaultComicCache] is used.
	Cache *ComicCache
}

// OpenComicResult is an opened comic archive.
type OpenComicResult struct {
	Comic *cbzutil.Comic
	// Source and Size are set for in-place CBZ comics, for [cbzutil.OpenPage].
	Source io.ReaderAt
	Size   int64
	// Close closes any underlying open file.
	Close func() error
}

// OpenComic opens the comic at Path on the drive Serial. CBZ archives are read
// in place via [cbzutil.Open]; sequential/solid archives (.cbr, .cb7, .cbt)
// are extracted once into params.Cache and served from there (#4910).
func OpenComic(params OpenComicParams) (OpenComicResult, error) {
	if storageutil.DetermineFileTypeFromPath(params.Path) == storageutil.FileTypeCBZ {
		f, size, err := openBookFile(params.Ctx, params.Registry, params.Serial, params.Path)
		if err != nil {
			return OpenComicResult{}, err
		}
		comic, err := cbzutil.Open(f, size)
		if err != nil {
			_ = f.Close()
			if refusal := refusalFor(err); refusal != nil {
				return OpenComicResult{}, refusal
			}
			return OpenComicResult{}, fmt.Errorf("reading %s: %w", params.Path, err)
		}
		return OpenComicResult{Comic: comic, Source: f, Size: size, Close: f.Close}, nil
	}

	fsys, info, err := statBookFile(params.Ctx, params.Registry, params.Serial, params.Path)
	if err != nil {
		return OpenComicResult{}, err
	}
	cache := params.Cache
	if cache == nil {
		cache = NewDefaultComicCache()
	}
	comic, err := cache.OpenManifest(params.Ctx, fsys, params.Serial, params.Path, info)
	if err != nil {
		if refusal := refusalFor(err); refusal != nil {
			return OpenComicResult{}, refusal
		}
		return OpenComicResult{}, fmt.Errorf("reading %s: %w", params.Path, err)
	}
	return OpenComicResult{Comic: comic, Close: func() error { return nil }}, nil
}

// OpenComicPageParams names one page of a comic on one drive.
type OpenComicPageParams struct {
	Ctx      context.Context
	Registry vfs.Registry
	Serial   string
	Path     string
	Index    int
	Cache    *ComicCache
}

// OpenComicPageResult is a streamed comic page image. Close Reader when done.
type OpenComicPageResult struct {
	Page   cbzutil.Page
	Reader io.ReadCloser
}

// OpenComicPage opens a single page image of a CBZ, CBR, CB7, or CBT comic for
// streaming. CBZ pages stream directly out of the zip in place; CBR, CB7, and
// CBT pages stream directly from the bounded on-disk LRU cache.
func OpenComicPage(params OpenComicPageParams) (OpenComicPageResult, error) {
	if storageutil.DetermineFileTypeFromPath(params.Path) == storageutil.FileTypeCBZ {
		opened, err := OpenComic(OpenComicParams{
			Ctx:      params.Ctx,
			Registry: params.Registry,
			Serial:   params.Serial,
			Path:     params.Path,
		})
		if err != nil {
			return OpenComicPageResult{}, err
		}
		page, err := cbzutil.OpenPage(cbzutil.PageParams{
			Source: opened.Source,
			Size:   opened.Size,
			Comic:  opened.Comic,
			Index:  params.Index,
		})
		if err != nil {
			_ = opened.Close()
			if refusal := refusalFor(err); refusal != nil {
				return OpenComicPageResult{}, refusal
			}
			return OpenComicPageResult{}, err
		}
		return OpenComicPageResult{
			Page: page.Page,
			Reader: &multiCloserReader{
				ReadCloser: page.Reader,
				extraClose: opened.Close,
			},
		}, nil
	}

	fsys, info, err := statBookFile(params.Ctx, params.Registry, params.Serial, params.Path)
	if err != nil {
		return OpenComicPageResult{}, err
	}
	cache := params.Cache
	if cache == nil {
		cache = NewDefaultComicCache()
	}
	page, err := cache.OpenPage(params.Ctx, fsys, params.Serial, params.Path, info, params.Index)
	if err != nil {
		if refusal := refusalFor(err); refusal != nil {
			return OpenComicPageResult{}, refusal
		}
		return OpenComicPageResult{}, err
	}
	return OpenComicPageResult{Page: page.Page, Reader: page.Reader}, nil
}

type multiCloserReader struct {
	io.ReadCloser
	extraClose func() error
}

func (r *multiCloserReader) Close() error {
	err := r.ReadCloser.Close()
	if cerr := r.extraClose(); err == nil {
		err = cerr
	}
	return err
}

func statBookFile(ctx context.Context, registry vfs.Registry, serial, relPath string) (vfs.VFS, vfs.FileInfo, error) {
	fsys, err := vfs.FilesFS(registry, serial)
	if errors.Is(err, vfs.ErrNotFound) {
		return nil, vfs.FileInfo{}, ErrNoDevice
	}
	if err != nil {
		return nil, vfs.FileInfo{}, err
	}
	info, err := fsys.Stat(ctx, relPath)
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrPermissionDenied) || (err == nil && info.IsDir) {
		return nil, vfs.FileInfo{}, ErrNoBook
	}
	if err != nil {
		return nil, vfs.FileInfo{}, fmt.Errorf("stat %s: %w", relPath, err)
	}
	return fsys, info, nil
}

// OpenedBookResult is an opened EPUB, FB2, Kindle, or plain-text book, read in place.
type OpenedBookResult struct {
	Format Format
	EPUB   *epubutil.Book
	FB2    *fb2util.Book
	Mobi   *mobiutil.Book
	TXT    *txtbookutil.Book
	Title  string
	Source io.ReaderAt
	Size   int64
	Close  func() error
}

// OpenTXTResult is an opened plain-text book, read in place.
type OpenTXTResult struct {
	Book   *txtbookutil.Book
	Title  string
	Source io.ReaderAt
	Size   int64
	Close  func() error
}

// OpenBook opens the EPUB, FB2, Kindle, or plain-text book at Path on the drive
// Serial, reading its structure in place. A drive that is not plugged in is
// [ErrNoDevice], a path with no file [ErrNoBook], and an unreadable file a
// [*Refusal].
func OpenBook(params OpenEPUBParams) (OpenedBookResult, error) {
	if isPlainTextBook(params.Path) {
		res, err := OpenTXT(params)
		if err != nil {
			return OpenedBookResult{}, err
		}
		return OpenedBookResult{TXT: res.Book, Title: res.Title, Source: res.Source, Size: res.Size, Close: res.Close}, nil
	}
	fileType := storageutil.DetermineFileTypeFromPath(params.Path)
	f, size, err := openBookFile(params.Ctx, params.Registry, params.Serial, params.Path)
	if err != nil {
		return OpenedBookResult{}, err
	}
	switch fileType {
	case storageutil.FileTypeFB2:
		book, err := fb2util.Open(f, size)
		if err != nil {
			_ = f.Close()
			if refusal := refusalFor(err); refusal != nil {
				return OpenedBookResult{}, refusal
			}
			return OpenedBookResult{}, fmt.Errorf("reading %s: %w", params.Path, err)
		}
		return OpenedBookResult{Format: FormatFB2, FB2: book, Source: f, Size: size, Close: f.Close}, nil
	case storageutil.FileTypeMobi:
		book, err := mobiutil.Open(f, size)
		if err != nil {
			_ = f.Close()
			if refusal := refusalFor(err); refusal != nil {
				return OpenedBookResult{}, refusal
			}
			return OpenedBookResult{}, fmt.Errorf("reading %s: %w", params.Path, err)
		}
		return OpenedBookResult{Format: formatForPath(params.Path), Mobi: book, Source: f, Size: size, Close: f.Close}, nil
	default:
		book, err := epubutil.Open(f, size)
		if err != nil {
			_ = f.Close()
			if refusal := refusalFor(err); refusal != nil {
				return OpenedBookResult{}, refusal
			}
			return OpenedBookResult{}, fmt.Errorf("reading %s: %w", params.Path, err)
		}
		return OpenedBookResult{Format: FormatEPUB, EPUB: book, Source: f, Size: size, Close: f.Close}, nil
	}
}

// OpenTXT opens the plain-text file at Path on the drive Serial and scans its
// chapter boundaries and headings in a streaming pass without reading the file
// whole (#4911). On success the caller closes the result.
func OpenTXT(params OpenEPUBParams) (OpenTXTResult, error) {
	f, size, err := openBookFile(params.Ctx, params.Registry, params.Serial, params.Path)
	if err != nil {
		return OpenTXTResult{}, err
	}
	book, err := txtbookutil.OpenContext(params.Ctx, f, size)
	if err != nil {
		_ = f.Close()
		if refusal := refusalFor(err); refusal != nil {
			return OpenTXTResult{}, refusal
		}
		return OpenTXTResult{}, fmt.Errorf("reading %s: %w", params.Path, err)
	}
	title := strings.TrimSuffix(path.Base(params.Path), path.Ext(params.Path))
	return OpenTXTResult{Book: book, Title: title, Source: f, Size: size, Close: f.Close}, nil
}

func openBookFile(ctx context.Context, registry vfs.Registry, serial, relPath string) (vfs.File, int64, error) {
	fsys, err := vfs.FilesFS(registry, serial)
	if errors.Is(err, vfs.ErrNotFound) {
		return nil, 0, ErrNoDevice
	}
	if err != nil {
		return nil, 0, err
	}
	f, err := fsys.Open(ctx, relPath)
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrIsDirectory) || errors.Is(err, vfs.ErrPermissionDenied) {
		return nil, 0, ErrNoBook
	}
	if err != nil {
		return nil, 0, fmt.Errorf("opening %s: %w", relPath, err)
	}
	size, err := f.Seek(0, io.SeekEnd)
	if err != nil {
		_ = f.Close()
		return nil, 0, fmt.Errorf("sizing %s: %w", relPath, err)
	}
	return f, size, nil
}

// Manifest returns the manifest JSON for an opened EPUB, FB2, Kindle, or plain-text book.
func (o OpenedBookResult) Manifest() ManifestJSON {
	switch {
	case o.FB2 != nil:
		return ManifestFB2(o.FB2)
	case o.Mobi != nil:
		return ManifestMobi(o.Mobi)
	case o.TXT != nil:
		return ManifestTXT(o.TXT, o.Title)
	default:
		return Manifest(o.EPUB)
	}
}

// Unreadable returns why the reader cannot show the book, or nil when it can.
func (o OpenedBookResult) Unreadable() *Refusal {
	switch {
	case o.Mobi != nil:
		return UnreadableMobi(o.Mobi)
	case o.EPUB != nil:
		return Unreadable(o.EPUB)
	default:
		return nil
	}
}

// WriteChapter streams one spine chapter as NDJSON document blocks.
func (o OpenedBookResult) WriteChapter(ctx context.Context, spine int, out io.Writer, limits docreadutil.Limits) (docreadutil.ConvertResult, error) {
	switch {
	case o.FB2 != nil:
		return fb2util.WriteChapter(fb2util.ChapterParams{
			Ctx: ctx, Source: o.Source, Size: o.Size, Book: o.FB2, Spine: spine, Out: out, Limits: limits,
		})
	case o.Mobi != nil:
		return mobiutil.WriteChapter(mobiutil.ChapterParams{
			Ctx: ctx, Source: o.Source, Size: o.Size, Book: o.Mobi, Spine: spine, Out: out, Limits: limits,
		})
	case o.TXT != nil:
		return txtbookutil.WriteChapter(txtbookutil.ChapterParams{
			Ctx: ctx, Source: o.Source, Size: o.Size, Book: o.TXT, Spine: spine, Out: out, Limits: limits,
		})
	default:
		return epubutil.WriteChapter(epubutil.ChapterParams{
			Ctx: ctx, Source: o.Source, Size: o.Size, Book: o.EPUB, Spine: spine, Out: out, Limits: limits,
		})
	}
}

// OpenImage opens one raster picture from the book for streaming.
func (o OpenedBookResult) OpenImage(part string) (epubutil.ImageResult, error) {
	switch {
	case o.TXT != nil:
		return epubutil.ImageResult{}, epubutil.ErrNoImage
	case o.FB2 != nil:
		res, err := fb2util.OpenImage(fb2util.ImageParams{
			Source: o.Source, Size: o.Size, Book: o.FB2, Part: part,
		})
		return epubutil.ImageResult{Image: res.Image, Reader: res.Reader}, err
	case o.Mobi != nil:
		res, err := mobiutil.OpenImage(mobiutil.ImageParams{
			Source: o.Source, Size: o.Size, Book: o.Mobi, Part: part,
		})
		return epubutil.ImageResult{Image: res.Image, Reader: res.Reader}, err
	default:
		return epubutil.OpenImage(epubutil.ImageParams{
			Source: o.Source, Size: o.Size, Book: o.EPUB, Part: part,
		})
	}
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

// corrected is m with c laid over it. A corrected title or author list drops
// the sort forms the book gave for the old ones.
func (m MetadataJSON) corrected(c Correction) MetadataJSON {
	d := c.Apply(Details{Title: m.Title, Series: m.Series, SeriesIndex: m.SeriesIndex})
	if c.Title != nil {
		m.Title, m.TitleSort = d.Title, ""
	}
	if c.Authors != nil {
		m.Authors = make([]AuthorJSON, 0, len(d.Authors))
		for _, name := range d.Authors {
			m.Authors = append(m.Authors, AuthorJSON{Name: name})
		}
	}
	m.Series, m.SeriesIndex = d.Series, d.SeriesIndex
	return m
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
	return buildManifest(book.Metadata, book.Contents, book.Spine, book.Layout, book.Cover, book.Image, Unreadable(book))
}

// ManifestFB2 maps what [fb2util.Open] read into the manifest JSON.
func ManifestFB2(book *fb2util.Book) ManifestJSON {
	return buildManifest(book.Metadata, book.Contents, book.Spine, epubutil.LayoutReflowable, book.Cover, book.Image, nil)
}

// ManifestMobi maps what [mobiutil.Open] read into the manifest JSON.
func ManifestMobi(book *mobiutil.Book) ManifestJSON {
	return buildManifest(book.Metadata, book.Contents, book.Spine, book.Layout, book.Cover, book.Image, UnreadableMobi(book))
}

func buildManifest(
	m epubutil.Metadata,
	contents []epubutil.ContentsEntry,
	spine []epubutil.SpineItem,
	layout epubutil.Layout,
	cover string,
	image func(string) (epubutil.Image, bool),
	refusal *Refusal,
) ManifestJSON {
	out := ManifestJSON{
		Metadata: MetadataJSON{
			Title: m.Title, TitleSort: m.TitleSort, Authors: make([]AuthorJSON, 0, len(m.Authors)),
			Series: m.Series, SeriesIndex: m.SeriesIndex, Language: m.Language, Publisher: m.Publisher,
			Published: m.Published, Description: m.Description, Identifiers: append([]string{}, m.Identifiers...),
		},
		Contents: contentsJSON(contents),
		Spine:    make([]SpineJSON, 0, len(spine)),
		Layout:   string(layout),
	}
	for _, a := range m.Authors {
		out.Metadata.Authors = append(out.Metadata.Authors, AuthorJSON{Name: a.Name, FileAs: a.FileAs})
	}
	for _, s := range spine {
		out.Spine = append(out.Spine, SpineJSON{Part: s.Part, MediaType: s.MediaType, Linear: s.Linear, Size: s.Size})
	}
	if img, ok := image(cover); ok {
		out.HasCover, out.Cover = true, img.Part
	}
	if refusal != nil {
		out.Unreadable = &RefusalJSON{Error: refusal.Error(), Code: refusal.Code}
	}
	return out
}

// ManifestTXT maps what [txtbookutil.Open] read into the manifest JSON.
func ManifestTXT(book *txtbookutil.Book, title string) ManifestJSON {
	contents := make([]ContentsJSON, 0, len(book.Contents))
	for _, e := range book.Contents {
		contents = append(contents, ContentsJSON{Title: e.Title, Spine: e.Spine, Fragment: e.Fragment})
	}
	spine := make([]SpineJSON, 0, len(book.Chapters))
	for _, ch := range book.Chapters {
		spine = append(spine, SpineJSON{
			Part:      ch.Part,
			MediaType: "text/plain",
			Linear:    true,
			Size:      ch.End - ch.Start,
		})
	}
	return ManifestJSON{
		Metadata: MetadataJSON{
			Title:       title,
			Authors:     []AuthorJSON{},
			Identifiers: []string{},
		},
		Contents: contents,
		Spine:    spine,
		Layout:   string(epubutil.LayoutReflowable),
	}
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

// ComicManifestJSON is what GET /books/comic answers: a CBZ comic's
// ComicInfo.xml metadata, natural-ordered image pages, and reading direction.
type ComicManifestJSON struct {
	Metadata ComicMetadataJSON `json:"metadata"`
	Pages    []ComicPageJSON   `json:"pages"`
	// RightToLeft is true when ComicInfo.xml declares Manga reading order.
	RightToLeft bool `json:"rightToLeft"`
	// MaxPageBytes is the server's per-page byte limit for GET /books/comic/page.
	MaxPageBytes int64 `json:"maxPageBytes"`
}

// ComicMetadataJSON is a CBZ comic's ComicInfo.xml metadata.
type ComicMetadataJSON struct {
	Title       string   `json:"title"`
	Authors     []string `json:"authors"`
	Series      string   `json:"series,omitempty"`
	SeriesIndex float64  `json:"seriesIndex,omitempty"`
	Language    string   `json:"language,omitempty"`
	Publisher   string   `json:"publisher,omitempty"`
	Published   string   `json:"published,omitempty"`
	Description string   `json:"description,omitempty"`
}

// corrected is m with c laid over it.
func (m ComicMetadataJSON) corrected(c Correction) ComicMetadataJSON {
	d := c.Apply(Details{Title: m.Title, Authors: m.Authors, Series: m.Series, SeriesIndex: m.SeriesIndex})
	m.Title, m.Authors, m.Series, m.SeriesIndex = d.Title, d.Authors, d.Series, d.SeriesIndex
	return m
}

// ComicPageJSON is one image page in natural order.
type ComicPageJSON struct {
	Index     int    `json:"index"`
	Name      string `json:"name"`
	MediaType string `json:"mediaType"`
	// Size is the uncompressed size the zip directory declares.
	Size int64 `json:"size"`
}

// ComicManifest maps what [cbzutil.Open] read into the comic manifest JSON.
func ComicManifest(comic *cbzutil.Comic) ComicManifestJSON {
	m := comic.Metadata
	authors := make([]string, len(m.Authors))
	copy(authors, m.Authors)
	pages := make([]ComicPageJSON, 0, len(comic.Pages))
	for _, p := range comic.Pages {
		pages = append(pages, ComicPageJSON{
			Index:     p.Index,
			Name:      p.Name,
			MediaType: p.MediaType,
			Size:      p.Size,
		})
	}
	return ComicManifestJSON{
		Metadata: ComicMetadataJSON{
			Title:       m.Title,
			Authors:     authors,
			Series:      m.Series,
			SeriesIndex: m.SeriesIndex,
			Language:    m.Language,
			Publisher:   m.Publisher,
			Published:   m.Published,
			Description: m.Description,
		},
		Pages:        pages,
		RightToLeft:  comic.RightToLeft,
		MaxPageBytes: cbzutil.MaxPageBytes,
	}
}
