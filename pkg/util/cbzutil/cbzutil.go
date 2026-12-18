// Package cbzutil reads a CBZ comic book archive in place: its image pages in
// natural order, its optional ComicInfo.xml metadata and reading direction, and
// streams one page image at a time without buffering the archive or image whole.
//
// A CBZ is untrusted input. [Open] reads it through [officezip], which bounds
// the zip's entry count and central directory size before archive/zip reads a
// byte, refuses entry names that climb out of the archive or collide ignoring
// case, caps every entry's decompression size and compression ratio, and bounds
// ComicInfo.xml's size, element count, and nesting depth. Only supported raster
// image entries (JPEG, PNG, GIF, WebP) are kept as pages; everything else is
// skipped.
package cbzutil

// cspell:ignore cbzutil comicinfo

import (
	"errors"
	"fmt"
	"io"
	"math"
	"path"
	"slices"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/officezip"
)

// Bounds on what a CBZ archive may cost to open and read.
const (
	// MaxEntries bounds the zip's entries.
	MaxEntries = 10_000
	// MaxDirectoryBytes bounds the zip's central directory size.
	MaxDirectoryBytes = 16 << 20 // 16 MiB
	// MaxComicInfoBytes bounds ComicInfo.xml uncompressed.
	MaxComicInfoBytes = 1 << 20 // 1 MiB
	// MaxPageBytes bounds one decoded page image streamed out of a comic.
	MaxPageBytes = 32 << 20 // 32 MiB
	// MaxArchiveTotalBytes bounds the sum of declared uncompressed sizes
	// across all entries in the archive, rejecting zip bombs at Open time.
	MaxArchiveTotalBytes = 4 << 30 // 4 GiB
	// MaxPathDepth bounds how many path segments an entry name may have.
	MaxPathDepth = 64
	// MaxElements bounds the XML elements of ComicInfo.xml.
	MaxElements = 50_000
	// MaxDepth bounds how deeply ComicInfo.xml's elements nest.
	MaxDepth = 64
	// MaxRatio bounds the compression ratio a part read may declare.
	MaxRatio = 200
	// MaxFieldBytes bounds a title, author, series, or publisher field.
	MaxFieldBytes = 512
	// MaxLanguageBytes bounds a language tag and publication date.
	MaxLanguageBytes = 35
	// MaxDescriptionBytes bounds a comic summary/description.
	MaxDescriptionBytes = 4 << 10
	// MaxAuthors bounds how many writers are kept from ComicInfo.xml.
	MaxAuthors = 32
)

var (
	// ErrMalformed is a file that is not a readable CBZ zip archive or holds
	// unsafe or duplicate entry names. It is [officezip.ErrMalformed].
	ErrMalformed = officezip.ErrMalformed
	// ErrTooLarge is a CBZ archive or page past one of its [Limits]. It is
	// [officezip.ErrTooLarge].
	ErrTooLarge = officezip.ErrTooLarge
	// ErrNoPage is a page index outside the comic's page list.
	ErrNoPage = errors.New("cbzutil: no such page")
)

// Limits bounds what opening and reading a CBZ archive may cost. Any zero
// field takes its package default.
type Limits struct {
	MaxEntries           int
	MaxDirectoryBytes    int64
	MaxComicInfoBytes    int64
	MaxPageBytes         int64
	MaxArchiveTotalBytes int64
	MaxPathDepth         int
	MaxElements          int
	MaxDepth             int
	MaxRatio             int
}

func (l Limits) withDefaults() Limits {
	orDefault := func(v, def int64) int64 {
		if v <= 0 {
			return def
		}
		return v
	}
	l.MaxEntries = int(orDefault(int64(l.MaxEntries), MaxEntries))
	l.MaxDirectoryBytes = orDefault(l.MaxDirectoryBytes, MaxDirectoryBytes)
	l.MaxComicInfoBytes = orDefault(l.MaxComicInfoBytes, MaxComicInfoBytes)
	l.MaxPageBytes = orDefault(l.MaxPageBytes, MaxPageBytes)
	l.MaxArchiveTotalBytes = orDefault(l.MaxArchiveTotalBytes, MaxArchiveTotalBytes)
	l.MaxPathDepth = int(orDefault(int64(l.MaxPathDepth), MaxPathDepth))
	l.MaxElements = int(orDefault(int64(l.MaxElements), MaxElements))
	l.MaxDepth = int(orDefault(int64(l.MaxDepth), MaxDepth))
	l.MaxRatio = int(orDefault(int64(l.MaxRatio), MaxRatio))
	return l
}

// Metadata holds the bibliographic fields parsed from ComicInfo.xml.
type Metadata struct {
	Title       string
	Series      string
	SeriesIndex float64
	Authors     []string
	Publisher   string
	Published   string
	Language    string
	Description string
}

// Page is one raster image page inside a CBZ archive.
type Page struct {
	// Index is the 0-based page position in natural reading order.
	Index int
	// Part is the exact entry path inside the zip archive.
	Part string
	// Name is the entry's base file name.
	Name string
	// MediaType is the raster image MIME type (image/jpeg, image/png,
	// image/gif, or image/webp).
	MediaType string
	// Size is the uncompressed byte length declared by the zip directory.
	Size int64
}

// Comic is an opened CBZ archive's directory and ComicInfo.xml metadata.
type Comic struct {
	Metadata    Metadata
	Pages       []Page
	RightToLeft bool
}

// supportedImageMediaTypes maps supported raster comic page extensions to
// their MIME types. SVG is intentionally excluded because it is XML and can
// carry active content.
var supportedImageMediaTypes = map[string]string{
	".jpg":  "image/jpeg",
	".jpeg": "image/jpeg",
	".png":  "image/png",
	".gif":  "image/gif",
	".webp": "image/webp",
}

// ImageMediaType reports the raster image MIME type for a comic page filename
// (JPEG, PNG, GIF, or WebP) and true if supported. SVG is excluded because it
// is XML and can carry active content.
func ImageMediaType(name string) (string, bool) {
	mt, ok := supportedImageMediaTypes[strings.ToLower(path.Ext(path.Base(name)))]
	return mt, ok
}

// IsIgnoredEntry reports whether name is macOS archive junk (__MACOSX/ folders
// or AppleDouble ._foo resource fork files) that should be skipped.
func IsIgnoredEntry(name string) bool {
	return isIgnoredEntry(name)
}

// SortPages sorts pages in natural path order and assigns their 0-based Index.
func SortPages(pages []Page) []Page {
	slices.SortFunc(pages, func(a, b Page) int {
		return compareNaturalPaths(a.Part, b.Part)
	})
	for i := range pages {
		pages[i].Index = i
	}
	if pages == nil {
		return []Page{}
	}
	return pages
}

// Open reads the CBZ archive held by src, size bytes long, using default limits.
func Open(src io.ReaderAt, size int64) (*Comic, error) {
	return OpenWithLimits(src, size, Limits{})
}

// OpenWithLimits reads the CBZ archive held by src, size bytes long, enforcing
// limits on entry count, directory size, entry path depth, total declared size,
// and ComicInfo.xml parsing.
func OpenWithLimits(src io.ReaderAt, size int64, limits Limits) (*Comic, error) {
	limits = limits.withDefaults()
	ozLimits := officezip.Limits{
		MaxEntries:        limits.MaxEntries,
		MaxDirectoryBytes: limits.MaxDirectoryBytes,
		MaxPartBytes:      limits.MaxComicInfoBytes,
		MaxTotalBytes:     limits.MaxComicInfoBytes,
		MaxElements:       limits.MaxElements,
		MaxDepth:          limits.MaxDepth,
		MaxRatio:          limits.MaxRatio,
	}
	pkg, err := officezip.Open(src, size, ozLimits)
	if err != nil {
		return nil, err
	}

	var totalDeclared int64
	var pages []Page
	comicInfoPart := ""
	comicInfoDepth := math.MaxInt

	for _, name := range pkg.Names() {
		trimmed := strings.TrimSuffix(name, "/")
		depth := strings.Count(trimmed, "/") + 1
		if depth > limits.MaxPathDepth {
			return nil, fmt.Errorf("%w: entry %q exceeds maximum folder depth of %d", ErrTooLarge, name, limits.MaxPathDepth)
		}
		declared, _ := pkg.DeclaredSize(name)
		if declared > limits.MaxArchiveTotalBytes-totalDeclared {
			return nil, fmt.Errorf("%w: archive exceeds maximum total size of %d bytes", ErrTooLarge, limits.MaxArchiveTotalBytes)
		}
		totalDeclared += declared

		if strings.HasSuffix(name, "/") || isIgnoredEntry(name) {
			continue
		}
		base := path.Base(name)
		if strings.EqualFold(base, "ComicInfo.xml") && depth < comicInfoDepth {
			comicInfoPart = name
			comicInfoDepth = depth
			continue
		}
		mediaType, ok := supportedImageMediaTypes[strings.ToLower(path.Ext(base))]
		if !ok {
			continue
		}
		pages = append(pages, Page{
			Part:      name,
			Name:      base,
			MediaType: mediaType,
			Size:      declared,
		})
	}

	pages = SortPages(pages)

	comic := &Comic{Pages: pages}
	if comicInfoPart != "" {
		dec, err := pkg.XMLLimited(comicInfoPart, limits.MaxComicInfoBytes)
		if err != nil {
			if errors.Is(err, ErrTooLarge) {
				return nil, err
			}
			return comic, nil
		}
		meta, rtl, err := parseComicInfo(dec)
		_ = dec.Close()
		if err != nil {
			if errors.Is(err, ErrTooLarge) {
				return nil, err
			}
			return comic, nil
		}
		comic.Metadata = meta
		comic.RightToLeft = rtl
	}
	return comic, nil
}

// isIgnoredEntry skips macOS archive junk (__MACOSX/ folders and AppleDouble
// ._foo resource fork files) that often share image extensions.
func isIgnoredEntry(name string) bool {
	for _, seg := range strings.Split(name, "/") {
		if seg == "__MACOSX" {
			return true
		}
	}
	return strings.HasPrefix(path.Base(name), "._")
}

// PageParams names the comic page [OpenPage] opens for streaming.
type PageParams struct {
	// Source and Size are the CBZ file, read in place.
	Source io.ReaderAt
	Size   int64
	// Comic is what [Open] or [OpenWithLimits] read from Source.
	Comic *Comic
	// Index is the 0-based page index in Comic.Pages.
	Index int
	// Limits bounds reading the page; zero fields take package defaults.
	Limits Limits
}

// PageResult is a streamed comic page image. Close Reader when done.
type PageResult struct {
	Page   Page
	Reader io.ReadCloser
}

// OpenPage opens one image page of a comic for streaming without buffering the
// archive or image in memory. An out-of-range index is [ErrNoPage], and a page
// exceeding [Limits.MaxPageBytes] or [Limits.MaxRatio] is [ErrTooLarge].
func OpenPage(params PageParams) (PageResult, error) {
	if params.Comic == nil || params.Index < 0 || params.Index >= len(params.Comic.Pages) {
		return PageResult{}, fmt.Errorf("%w: %d", ErrNoPage, params.Index)
	}
	limits := params.Limits.withDefaults()
	page := params.Comic.Pages[params.Index]
	pkg, err := officezip.Open(params.Source, params.Size, officezip.Limits{
		MaxEntries:        limits.MaxEntries,
		MaxDirectoryBytes: limits.MaxDirectoryBytes,
		MaxPartBytes:      limits.MaxPageBytes,
		MaxTotalBytes:     limits.MaxPageBytes,
		MaxRatio:          limits.MaxRatio,
	})
	if err != nil {
		return PageResult{}, err
	}
	rc, err := pkg.PartLimited(page.Part, limits.MaxPageBytes)
	if err != nil {
		return PageResult{}, err
	}
	return PageResult{Page: page, Reader: rc}, nil
}
