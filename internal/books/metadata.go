package books

// cspell:ignore archiveutil cbzutil epubutil mobiutil

import (
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"math"
	"path"
	"strconv"
	"strings"

	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/pkg/util/archiveutil"
	"github.com/autobutler-org/quark/pkg/util/audiobookutil"
	"github.com/autobutler-org/quark/pkg/util/cbzutil"
	"github.com/autobutler-org/quark/pkg/util/epubutil"
	"github.com/autobutler-org/quark/pkg/util/fb2util"
	"github.com/autobutler-org/quark/pkg/util/mobiutil"
	"github.com/autobutler-org/quark/pkg/util/officezip"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// Field bounds, so a hostile book cannot make its metadata large. A PDF's
// fields are held to the bounds an EPUB's are.
const (
	// maxFieldBytes bounds a title, an author, a series, a sort form.
	maxFieldBytes = epubutil.MaxFieldBytes
	// maxAuthors bounds the authors kept, and the identifiers.
	maxAuthors = epubutil.MaxAuthors
	// MaxCoverBytes bounds a cover image read by [ReadCover].
	MaxCoverBytes = 10 << 20
	// sidecarListLimit is how many entries a folder may hold and still be
	// read as a Calibre book folder.
	sidecarListLimit = 64
)

// The Calibre sidecar files beside a book.
const (
	sidecarOPF   = "metadata.opf"
	sidecarCover = "cover.jpg"
)

var (
	// ErrNotABook is a path that names neither a PDF nor an EPUB.
	ErrNotABook = errors.New("books: not a book")
	// ErrNoCover is a [Cover] that names no cover.
	ErrNoCover = errors.New("books: the book has no cover")
	// ErrCoverTooLarge is a cover image past [MaxCoverBytes].
	ErrCoverTooLarge = errors.New("books: the cover is too large")
	// ErrCoverNotImage is a chosen cover that is not a picture the Quark can
	// decode.
	ErrCoverNotImage = errors.New("books: the cover is not a picture")
)

// Format is a book's file format.
type Format string

// The formats [ReadMetadata] reads, plus [FormatComic] and [FormatKindle] as
// listing filters matching comic archives (cbz, cbr, cb7, cbt) and Kindle
// books (mobi, azw3).
const (
	FormatEPUB      Format = "epub"
	FormatFB2       Format = "fb2"
	FormatPDF       Format = "pdf"
	FormatCBZ       Format = "cbz"
	FormatCBR       Format = "cbr"
	FormatCB7       Format = "cb7"
	FormatCBT       Format = "cbt"
	FormatComic     Format = "comic"
	FormatMOBI      Format = "mobi"
	FormatAZW3      Format = "azw3"
	FormatKindle    Format = "kindle"
	FormatAudiobook Format = "audiobook"
)

// IsComic reports whether f is one of the comic archive formats.
func (f Format) IsComic() bool {
	return f == FormatCBZ || f == FormatCBR || f == FormatCB7 || f == FormatCBT
}

// formatForPath returns the book format for p, or "" when p is not a book.
func formatForPath(p string) Format {
	switch storageutil.DetermineFileTypeFromPath(p) {
	case storageutil.FileTypeEpub:
		return FormatEPUB
	case storageutil.FileTypeFB2:
		return FormatFB2
	case storageutil.FileTypePDF:
		return FormatPDF
	case storageutil.FileTypeCBZ:
		return FormatCBZ
	case storageutil.FileTypeCBR:
		return FormatCBR
	case storageutil.FileTypeCB7:
		return FormatCB7
	case storageutil.FileTypeCBT:
		return FormatCBT
	case storageutil.FileTypeMobi:
		if strings.EqualFold(path.Ext(p), ".azw3") {
			return FormatAZW3
		}
		return FormatMOBI
	default:
		if audiobookutil.IsSingleFileAudiobook(p) {
			return FormatAudiobook
		}
		return ""
	}
}

// CoverKind says where a book's cover is.
type CoverKind string

// Where a cover can be.
const (
	// CoverNone is a book without a cover.
	CoverNone CoverKind = ""
	// CoverPackage is an image inside an EPUB; [Cover.Path] is its part name.
	CoverPackage CoverKind = "package"
	// CoverSidecar is a cover image beside the book (Calibre's cover.jpg or an
	// audiobook folder's cover/folder image); [Cover.Path] is its path in the
	// namespace.
	CoverSidecar CoverKind = "sidecar"
	// CoverAudio is an embedded cover picture inside an audio file;
	// [Cover.Path] is the audio file's path in the namespace.
	CoverAudio CoverKind = "audio"
	// CoverChosen is a picture a person chose (#5229), kept in book_edits;
	// [Cover.Path] is its version.
	CoverChosen CoverKind = "chosen"
)

// Cover is where a book's cover image is. [ReadCover] reads it.
type Cover struct {
	Kind CoverKind
	Path string
}

// Version names a chosen cover's picture, for a thumbnail address that changes
// when it does; empty for a book's own cover, which has none.
func (c Cover) Version() string {
	if c.Kind == CoverChosen {
		return c.Path
	}
	return ""
}

// Author is one of a book's authors.
type Author struct {
	// Name is the name as the book gives it: "Herman Melville".
	Name string
	// SortName is the name to sort by: "Melville, Herman". It is the
	// book's file-as when it gives one, and is derived from Name otherwise.
	SortName string
}

// Metadata is what a book is called and who wrote it.
type Metadata struct {
	Title string
	// SortTitle is Title with a leading "A", "An" or "The" moved to the
	// end ("Hobbit, The"), or the book's own title sort when it gives one.
	SortTitle string
	Authors   []Author
	// Series is the series the book belongs to, and SeriesIndex its place
	// in it; 0 is no place given.
	Series      string
	SeriesIndex float64
	// Language is a BCP 47 tag, "" when the book does not say.
	Language string
	// Publisher, Published (the publication date as the book writes it,
	// "2001" or "2001-05-17"), Description (plain text, at most
	// 4 KiB) and Identifiers ("isbn:9780…", "urn:uuid:…") come from an OPF
	// only, and are empty when it does not say.
	Publisher   string
	Published   string
	Description string
	Identifiers []string
	Format      Format
	// PageCount is a PDF's page count, 0 for an EPUB or when unknown.
	PageCount int
	Cover     Cover
	// KOReaderHash is KOReader's 12 KiB partial-MD5 document checksum, empty
	// for audiobooks (#4922).
	KOReaderHash string
}

// ReadMetadata reads the book at p in fsys without reading its content.
// Sources are taken in order of trust: a Calibre metadata.opf in the book's
// own folder when that folder holds one book (in one or more formats), then
// the book itself (an EPUB's package document, a PDF's information
// dictionary, or an audiobook's audio tags), then the file or folder name.
// A book that is damaged, encrypted, or not what its name says falls through
// to the next source; it is never an error. The error is for a path that
// cannot be read at all, or that does not name a PDF, EPUB, or audiobook
// ([ErrNotABook]).
func ReadMetadata(ctx context.Context, fsys vfs.VFS, p string) (Metadata, error) {
	if info, err := fsys.Stat(ctx, p); err == nil && info.IsDir {
		return readAudiobookFolderMetadata(ctx, fsys, p)
	}
	var m Metadata
	format := formatForPath(p)
	if format == "" {
		return Metadata{}, fmt.Errorf("%w: %s", ErrNotABook, p)
	}
	m.Format = format
	f, err := fsys.Open(ctx, p)
	if err != nil {
		return Metadata{}, fmt.Errorf("opening %s: %w", p, err)
	}
	defer func() { _ = f.Close() }()
	size, err := f.Seek(0, io.SeekEnd)
	if err != nil {
		return Metadata{}, fmt.Errorf("sizing %s: %w", p, err)
	}

	switch m.Format {
	case FormatEPUB:
		if book, err := epubutil.Open(f, size); err == nil {
			m.apply(book.Metadata)
			if book.Cover != "" {
				m.Cover = Cover{Kind: CoverPackage, Path: book.Cover}
			}
		}
	case FormatFB2:
		if book, err := fb2util.Open(f, size); err == nil {
			m.apply(book.Metadata)
			if book.Cover != "" {
				m.Cover = Cover{Kind: CoverPackage, Path: book.Cover}
			}
		}
	case FormatMOBI, FormatAZW3:
		if book, err := mobiutil.OpenMetadata(f, size); err == nil {
			m.apply(book.Metadata)
			if !book.Protected && book.Cover != "" {
				m.Cover = Cover{Kind: CoverPackage, Path: book.Cover}
			}
		}
	case FormatPDF:
		if info, err := readPDFInfo(f, size); err == nil {
			m.Title = clip(strings.TrimSpace(info.Title))
			for _, name := range strings.Split(info.Author, ";") {
				if name = clip(strings.TrimSpace(name)); name != "" && len(m.Authors) < maxAuthors {
					m.Authors = append(m.Authors, Author{Name: name})
				}
			}
			m.PageCount = info.PageCount
		}
	case FormatCBZ:
		if comic, err := cbzutil.Open(f, size); err == nil {
			m.applyComic(comic)
		}
	case FormatCBR, FormatCB7, FormatCBT:
		if comic, err := readArchiveComicMetadata(ctx, fsys, p); err == nil {
			m.applyComic(comic)
		}
	case FormatAudiobook:
		if res, err := music.Read(music.ReadParams{File: f, Size: size}); err == nil {
			applyAudioTags(&m, res.Tags, p, false)
		}
	}
	if m.Format != FormatAudiobook {
		if hash, hashErr := PartialMD5(f); hashErr == nil {
			m.KOReaderHash = hash
		}
	}
	if err := ctx.Err(); err != nil {
		return Metadata{}, err
	}
	readSidecar(ctx, fsys, p, &m)
	if m.Format == FormatAudiobook && m.Cover.Kind == CoverNone {
		if coverPath := findAudiobookFolderCover(ctx, fsys, audiobookutil.FolderOf(p), true); coverPath != "" {
			m.Cover = Cover{Kind: CoverSidecar, Path: coverPath}
		}
	}

	return finalizeMetadata(m, bookStem(path.Base(p))), nil
}

// readAudiobookFolderMetadata reads metadata for a one-book-per-folder
// audiobook directory from its first chapter file's tags, any folder cover
// image or Calibre metadata.opf, and its folder name.
func readAudiobookFolderMetadata(ctx context.Context, fsys vfs.VFS, dir string) (Metadata, error) {
	folder, err := audiobookutil.ClassifyFolder(ctx, fsys, dir, func(c context.Context, fi vfs.FileInfo) string {
		return music.ReadGenre(c, fsys, fi)
	})
	if err != nil {
		return Metadata{}, fmt.Errorf("reading %s: %w", dir, err)
	}
	if !folder.IsAudiobook {
		return Metadata{}, fmt.Errorf("%w: %s", ErrNotABook, dir)
	}
	m := Metadata{Format: FormatAudiobook}
	first := folder.Files[0]
	if f, err := fsys.Open(ctx, first.Path); err == nil {
		if res, readErr := music.Read(music.ReadParams{File: f, Size: first.Size}); readErr == nil {
			applyAudioTags(&m, res.Tags, first.Path, true)
		}
		_ = f.Close()
	}
	if err := ctx.Err(); err != nil {
		return Metadata{}, err
	}
	if coverPath := findAudiobookFolderCover(ctx, fsys, dir, false); coverPath != "" && m.Cover.Kind == CoverNone {
		m.Cover = Cover{Kind: CoverSidecar, Path: coverPath}
	}
	readFolderOPF(ctx, fsys, dir, &m)
	return finalizeMetadata(m, path.Base(dir)), nil
}

func applyAudioTags(m *Metadata, tags music.Tags, audioPath string, folderBook bool) {
	if folderBook {
		m.Title = clip(strings.TrimSpace(tags.Album))
	} else {
		m.Title = clip(strings.TrimSpace(tags.Title))
		if m.Title == "" {
			m.Title = clip(strings.TrimSpace(tags.Album))
		}
	}
	author := strings.TrimSpace(tags.AlbumArtist)
	if author == "" {
		author = strings.TrimSpace(tags.Artist)
	}
	if author != "" {
		m.Authors = []Author{{Name: clip(author)}}
	}
	if tags.Year > 0 {
		m.Published = strconv.Itoa(tags.Year)
	}
	if tags.Picture != nil {
		m.Cover = Cover{Kind: CoverAudio, Path: audioPath}
	}
}

func finalizeMetadata(m Metadata, fallbackTitle string) Metadata {
	if m.Title == "" {
		m.Title = clip(fallbackTitle)
	}
	if m.SortTitle == "" {
		m.SortTitle = sortTitle(m.Title)
	}
	for i, a := range m.Authors {
		if a.SortName == "" {
			m.Authors[i].SortName = sortName(a.Name)
		}
	}
	return m
}

// audiobookCoverNames and audiobookCoverExts match the cover naming preference
// used by the music library (cover/folder/front/album as jpg/jpeg/png).
var (
	audiobookCoverNames = []string{"cover", "folder", "front", "album"}
	audiobookCoverExts  = []string{".jpg", ".jpeg", ".png"}
)

// findAudiobookFolderCover picks the best-ranked cover image in dir. When
// requireSoleBook is true (for a single-file audiobook), a library root folder
// or a folder holding other books is skipped so one cover.jpg is not shared
// across unrelated books.
func findAudiobookFolderCover(ctx context.Context, fsys vfs.VFS, dir string, requireSoleBook bool) string {
	if dir == "" || audiobookutil.IsAudiobookRootDir(dir) || audiobookutil.IsBooksRootDir(dir) {
		return ""
	}
	entries, err := fsys.List(ctx, dir, &vfs.ListFilter{MaxResults: sidecarListLimit + 1, SkipFolderSizes: true})
	if err != nil || len(entries) > sidecarListLimit {
		return ""
	}
	if requireSoleBook {
		booksCount := 0
		for _, e := range entries {
			if !e.IsDir && (isBook(e.Name) || audiobookutil.IsAudioFile(e.Name)) {
				booksCount++
				if booksCount > 1 {
					return ""
				}
			}
		}
	}
	bestName, bestRank := "", -1
	for _, e := range entries {
		if e.IsDir || e.Size > MaxCoverBytes {
			continue
		}
		lower := strings.ToLower(e.Name)
		ext := path.Ext(lower)
		stem := strings.TrimSuffix(lower, ext)
		for b, base := range audiobookCoverNames {
			for x, wantExt := range audiobookCoverExts {
				if stem == base && ext == wantExt {
					rank := b*len(audiobookCoverExts) + x
					if bestRank < 0 || rank < bestRank {
						bestName, bestRank = e.Name, rank
					}
				}
			}
		}
	}
	if bestRank < 0 {
		return ""
	}
	return path.Join(dir, bestName)
}

// readFolderOPF overlays a Calibre metadata.opf (and cover.jpg) inside a
// folder audiobook onto m when present and readable.
func readFolderOPF(ctx context.Context, fsys vfs.VFS, dir string, m *Metadata) {
	opfPath := path.Join(dir, sidecarOPF)
	fi, err := fsys.Stat(ctx, opfPath)
	if err != nil || fi.IsDir || fi.Size > epubutil.MaxPackageBytes {
		return
	}
	f, err := fsys.Open(ctx, opfPath)
	if err != nil {
		return
	}
	defer func() { _ = f.Close() }()
	o, err := epubutil.ReadOPF(f)
	if err != nil {
		return
	}
	m.apply(o)
	coverPath := path.Join(dir, sidecarCover)
	if cfi, err := fsys.Stat(ctx, coverPath); err == nil && !cfi.IsDir {
		m.Cover = Cover{Kind: CoverSidecar, Path: coverPath}
	}
}

// apply lays an OPF's fields over m, each only where the OPF has one. An
// OPF that names authors replaces the authors m had.
func (m *Metadata) apply(o epubutil.Metadata) {
	if o.Title != "" {
		m.Title, m.SortTitle = o.Title, o.TitleSort
	}
	if len(o.Authors) > 0 {
		m.Authors = make([]Author, len(o.Authors))
		for i, a := range o.Authors {
			m.Authors[i] = Author{Name: a.Name, SortName: a.FileAs}
		}
	}
	if o.Series != "" {
		m.Series, m.SeriesIndex = o.Series, o.SeriesIndex
	}
	if o.Language != "" {
		m.Language = o.Language
	}
	if o.Publisher != "" {
		m.Publisher = o.Publisher
	}
	if o.Published != "" {
		m.Published = o.Published
	}
	if o.Description != "" {
		m.Description = o.Description
	}
	if len(o.Identifiers) > 0 {
		m.Identifiers = o.Identifiers
	}
}

// applyComic lays a CBZ archive's ComicInfo.xml metadata, page count, and
// first natural-order image cover onto m.
func (m *Metadata) applyComic(comic *cbzutil.Comic) {
	c := comic.Metadata
	if c.Title != "" {
		m.Title = clip(c.Title)
	}
	if len(c.Authors) > 0 {
		m.Authors = make([]Author, 0, min(len(c.Authors), maxAuthors))
		for _, name := range c.Authors {
			if len(m.Authors) >= maxAuthors {
				break
			}
			m.Authors = append(m.Authors, Author{Name: clip(name)})
		}
	}
	if c.Series != "" {
		m.Series, m.SeriesIndex = clip(c.Series), c.SeriesIndex
	}
	if c.Language != "" {
		m.Language = c.Language
	}
	if c.Publisher != "" {
		m.Publisher = clip(c.Publisher)
	}
	if c.Published != "" {
		m.Published = c.Published
	}
	if c.Description != "" {
		m.Description = c.Description
	}
	m.PageCount = len(comic.Pages)
	if len(comic.Pages) > 0 {
		m.Cover = Cover{Kind: CoverPackage, Path: comic.Pages[0].Part}
	}
}

// readSidecar lays a Calibre folder's metadata.opf and cover.jpg over m. A
// folder is a Calibre book folder when every book in it shares p's base name
// — Calibre keeps one book per folder, in each of its formats — and it holds
// a metadata.opf. A sidecar that cannot be read is passed over.
func readSidecar(ctx context.Context, fsys vfs.VFS, p string, m *Metadata) {
	dir := path.Dir(p)
	if dir == "." {
		dir = ""
	}
	entries, err := fsys.List(ctx, dir, &vfs.ListFilter{MaxResults: sidecarListLimit + 1, SkipFolderSizes: true})
	if err != nil || len(entries) > sidecarListLimit {
		return
	}
	stem := bookStem(path.Base(p))
	var opf, cover *vfs.FileInfo
	for i, e := range entries {
		switch {
		case e.IsDir:
		case e.Name == sidecarOPF:
			opf = &entries[i]
		case e.Name == sidecarCover:
			cover = &entries[i]
		case isBook(e.Name) && bookStem(e.Name) != stem:
			return
		}
	}
	if opf == nil || opf.Size > epubutil.MaxPackageBytes {
		return
	}
	f, err := fsys.Open(ctx, path.Join(dir, sidecarOPF))
	if err != nil {
		return
	}
	defer func() { _ = f.Close() }()
	o, err := epubutil.ReadOPF(f)
	if err != nil {
		return
	}
	m.apply(o)
	if cover != nil {
		m.Cover = Cover{Kind: CoverSidecar, Path: path.Join(dir, sidecarCover)}
	}
}

// ReadCover reads the cover image of the book at p, as [ReadMetadata]
// found it, at most [MaxCoverBytes] of it.
func ReadCover(ctx context.Context, fsys vfs.VFS, p string, cover Cover) ([]byte, error) {
	switch cover.Kind {
	case CoverSidecar:
		f, err := fsys.Open(ctx, cover.Path)
		if err != nil {
			return nil, fmt.Errorf("opening %s: %w", cover.Path, err)
		}
		defer func() { _ = f.Close() }()
		return readCoverBytes(f)
	case CoverPackage:
		if ft := storageutil.DetermineFileTypeFromPath(p); ft == storageutil.FileTypeCBR || ft == storageutil.FileTypeCB7 || ft == storageutil.FileTypeCBT {
			return readArchiveCover(ctx, fsys, p, cover.Path)
		}
		f, err := fsys.Open(ctx, p)
		if err != nil {
			return nil, fmt.Errorf("opening %s: %w", p, err)
		}
		defer func() { _ = f.Close() }()
		size, err := f.Seek(0, io.SeekEnd)
		if err != nil {
			return nil, fmt.Errorf("sizing %s: %w", p, err)
		}
		switch storageutil.DetermineFileTypeFromPath(p) {
		case storageutil.FileTypeFB2:
			book, err := fb2util.Open(f, size)
			if err != nil {
				return nil, fmt.Errorf("reading %s: %w", p, err)
			}
			img, err := fb2util.OpenImage(fb2util.ImageParams{
				Source: f, Size: size, Book: book, Part: cover.Path, MaxBytes: MaxCoverBytes,
			})
			if errors.Is(err, fb2util.ErrNoImage) {
				return nil, ErrNoCover
			}
			if errors.Is(err, fb2util.ErrTooLarge) {
				return nil, ErrCoverTooLarge
			}
			if err != nil {
				return nil, fmt.Errorf("reading %s: %w", cover.Path, err)
			}
			defer func() { _ = img.Reader.Close() }()
			return readCoverBytes(img.Reader)
		case storageutil.FileTypeMobi:
			book, err := mobiutil.OpenMetadata(f, size)
			if err != nil {
				return nil, fmt.Errorf("reading %s: %w", p, err)
			}
			img, err := mobiutil.OpenImage(mobiutil.ImageParams{Source: f, Size: size, Book: book, Part: cover.Path})
			if errors.Is(err, mobiutil.ErrTooLarge) {
				return nil, ErrCoverTooLarge
			}
			if errors.Is(err, mobiutil.ErrNoImage) || errors.Is(err, mobiutil.ErrProtected) {
				return nil, ErrNoCover
			}
			if err != nil {
				return nil, fmt.Errorf("reading %s: %w", cover.Path, err)
			}
			defer func() { _ = img.Reader.Close() }()
			return readCoverBytes(img.Reader)
		}
		pkg, err := officezip.Open(f, size, officezip.Limits{
			MaxEntries:   epubutil.MaxEntries,
			MaxPartBytes: MaxCoverBytes,
			MaxRatio:     epubutil.MaxRatio,
		})
		if err != nil {
			return nil, fmt.Errorf("reading %s: %w", p, err)
		}
		part, err := pkg.PartLimited(cover.Path, MaxCoverBytes)
		if errors.Is(err, officezip.ErrTooLarge) {
			return nil, ErrCoverTooLarge
		}
		if err != nil {
			return nil, fmt.Errorf("reading %s: %w", cover.Path, err)
		}
		defer func() { _ = part.Close() }()
		return readCoverBytes(part)
	case CoverAudio:
		audioPath := cover.Path
		if audioPath == "" {
			audioPath = p
		}
		f, err := fsys.Open(ctx, audioPath)
		if err != nil {
			return nil, fmt.Errorf("opening %s: %w", audioPath, err)
		}
		defer func() { _ = f.Close() }()
		size, err := f.Seek(0, io.SeekEnd)
		if err != nil {
			return nil, fmt.Errorf("sizing %s: %w", audioPath, err)
		}
		pic, err := music.ReadPicture(music.ReadPictureParams{File: f, Size: size})
		if errors.Is(err, music.ErrNoPicture) {
			return nil, ErrNoCover
		}
		if err != nil {
			return nil, fmt.Errorf("reading %s: %w", audioPath, err)
		}
		if int64(len(pic.Data)) > MaxCoverBytes {
			return nil, ErrCoverTooLarge
		}
		return pic.Data, nil
	}
	return nil, ErrNoCover
}

// readArchiveComicMetadata scans a sequential comic archive (.cbr, .cb7, .cbt)
// for its natural-ordered raster image entries and optional ComicInfo.xml
// without extracting page images.
func readArchiveComicMetadata(ctx context.Context, fsys vfs.VFS, p string) (*cbzutil.Comic, error) {
	var (
		pages          []cbzutil.Page
		comicMeta      cbzutil.Metadata
		comicRTL       bool
		comicInfoDepth = math.MaxInt
	)
	err := archiveutil.WalkCapped(ctx, fsys, p, comicArchiveLimits(), func(e archiveutil.Entry) error {
		if e.IsDir || e.IsLink || cbzutil.IsIgnoredEntry(e.Name) {
			return nil
		}
		base := path.Base(e.Name)
		depth := strings.Count(e.Name, "/") + 1
		if strings.EqualFold(base, "ComicInfo.xml") && depth < comicInfoDepth {
			rc, err := e.Open()
			if err != nil {
				return err
			}
			meta, rtl, parseErr := cbzutil.ParseComicInfo(rc, cbzutil.Limits{})
			_ = rc.Close()
			if parseErr == nil {
				comicMeta = meta
				comicRTL = rtl
				comicInfoDepth = depth
			}
			return nil
		}
		mediaType, ok := cbzutil.ImageMediaType(e.Name)
		if !ok {
			return nil
		}
		pages = append(pages, cbzutil.Page{
			Part:      e.Name,
			Name:      base,
			MediaType: mediaType,
			Size:      e.Size,
		})
		return nil
	})
	if err != nil {
		return nil, err
	}
	return &cbzutil.Comic{
		Metadata:    comicMeta,
		Pages:       cbzutil.SortPages(pages),
		RightToLeft: comicRTL,
	}, nil
}

// readArchiveCover reads one cover image entry out of a sequential comic
// archive (.cbr, .cb7, .cbt), capped at [MaxCoverBytes], stopping the archive
// walk as soon as the entry is read.
func readArchiveCover(ctx context.Context, fsys vfs.VFS, p, entryPath string) ([]byte, error) {
	limits := archiveutil.Limits{
		MaxEntries:    cbzutil.MaxEntries,
		MaxEntryBytes: MaxCoverBytes,
		MaxTotalBytes: cbzutil.MaxArchiveTotalBytes,
		MaxDepth:      cbzutil.MaxPathDepth,
	}
	var coverBytes []byte
	found := false
	err := archiveutil.WalkCapped(ctx, fsys, p, limits, func(e archiveutil.Entry) error {
		if e.IsDir || e.IsLink || e.Name != entryPath {
			return nil
		}
		rc, err := e.Open()
		if err != nil {
			return err
		}
		defer func() { _ = rc.Close() }()
		data, err := readCoverBytes(rc)
		if err != nil {
			return err
		}
		coverBytes = data
		found = true
		return fs.SkipAll
	})
	var limitErr *archiveutil.LimitError
	if errors.As(err, &limitErr) {
		return nil, ErrCoverTooLarge
	}
	if err != nil {
		return nil, fmt.Errorf("reading %s: %w", p, err)
	}
	if !found {
		return nil, ErrNoCover
	}
	return coverBytes, nil
}

// readCoverBytes reads r whole when it holds at most MaxCoverBytes.
func readCoverBytes(r io.Reader) ([]byte, error) {
	data, overflow, err := readBounded(r, MaxCoverBytes)
	if overflow || errors.Is(err, officezip.ErrTooLarge) {
		return nil, ErrCoverTooLarge
	}
	if err != nil {
		return nil, fmt.Errorf("reading the cover: %w", err)
	}
	return data, nil
}

// readBounded reads up to limit bytes from r and reports whether r held more
// than limit bytes. Buffer growth is capped at limit and uses make directly
// instead of bytes.Buffer, which otherwise doubles past limit on the overflow
// probe and doubles every growth allocation again under -race.
func readBounded(r io.Reader, limit int64) ([]byte, bool, error) {
	if limit < 0 {
		return nil, true, nil
	}
	var buf []byte
	for int64(len(buf)) < limit {
		if len(buf) == cap(buf) {
			nextCap := min(max(int64(cap(buf))*2, 512), limit)
			grown := make([]byte, len(buf), nextCap)
			copy(grown, buf)
			buf = grown
		}
		n, err := r.Read(buf[len(buf):cap(buf)])
		if n > 0 {
			buf = buf[:len(buf)+n]
		}
		if errors.Is(err, io.EOF) {
			return buf, false, nil
		}
		if err != nil {
			return buf, false, err
		}
	}
	var extra [1]byte
	for {
		n, err := r.Read(extra[:])
		if n > 0 && (err == nil || errors.Is(err, io.EOF)) {
			return buf, true, nil
		}
		if errors.Is(err, io.EOF) {
			return buf, false, nil
		}
		if err != nil {
			return buf, false, err
		}
	}
}

// sortTitle moves a leading English article to the end: "The Hobbit" sorts
// as "Hobbit, The".
func sortTitle(title string) string {
	for _, article := range []string{"A ", "An ", "The "} {
		if len(title) > len(article) && strings.EqualFold(title[:len(article)], article) {
			return clip(strings.TrimSpace(title[len(article):]) + ", " + strings.TrimSpace(title[:len(article)]))
		}
	}
	return title
}

// nameSuffixes stay after the given names when a name is turned around.
var nameSuffixes = map[string]bool{"jr": true, "jr.": true, "sr": true, "sr.": true, "ii": true, "iii": true, "iv": true}

// sortName turns "Herman Melville" into "Melville, Herman". A name that
// already has a comma, or is one word, is left as it is.
func sortName(name string) string {
	words := strings.Fields(name)
	if strings.Contains(name, ",") || len(words) < 2 {
		return name
	}
	suffix := ""
	if last := words[len(words)-1]; len(words) > 2 && nameSuffixes[strings.ToLower(last)] {
		suffix, words = ", "+last, words[:len(words)-1]
	}
	n := len(words) - 1
	return clip(words[n] + ", " + strings.Join(words[:n], " ") + suffix)
}

// clip caps a field at maxFieldBytes.
func clip(s string) string { return epubutil.Clip(s, maxFieldBytes) }

// bookStem strips a book file name's extension, including the compound
// ".fb2.zip" suffix.
func bookStem(name string) string {
	lower := strings.ToLower(name)
	if strings.HasSuffix(lower, ".fb2.zip") {
		return name[:len(name)-len(".fb2.zip")]
	}
	return strings.TrimSuffix(name, path.Ext(name))
}
