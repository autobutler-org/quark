package epubutil

// cspell:ignore epubutil

import (
	"cmp"
	"errors"
	"fmt"
	"io"
	"slices"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/officezip"
)

// MaxImageBytes bounds one picture [OpenImage] reads out of a book.
const MaxImageBytes = 32 << 20

// ErrNoImage is a part the book's manifest does not list as a picture
// [OpenImage] serves.
var ErrNoImage = errors.New("epubutil: no such picture")

// imageTypes are the media types of a manifest item kept as a picture.
// They are raster formats a browser never runs: an SVG can carry script,
// so it is not one of them.
var imageTypes = map[string]bool{
	"image/png":  true,
	"image/jpeg": true,
	"image/gif":  true,
	"image/webp": true,
}

// Image is one picture the book's manifest lists.
type Image struct {
	// Part is the part name inside the package.
	Part string
	// MediaType is the manifest's media type, one of the raster types
	// [OpenImage] serves, in lowercase.
	MediaType string
	// Size is the uncompressed size the zip directory declares.
	Size int64
}

// images is the manifest items of a picture media type that resolve to a
// part the package holds, sorted by part name.
func (st *opf) images(pkg *officezip.Package, opfPath string) []Image {
	out := []Image{}
	seen := map[string]bool{}
	for _, item := range st.manifest {
		mediaType := strings.ToLower(strings.TrimSpace(item.mediaType))
		if !imageTypes[mediaType] {
			continue
		}
		part, _, ok := resolveHref(opfPath, item.href)
		if !ok || seen[strings.ToLower(part)] {
			continue
		}
		size, ok := pkg.DeclaredSize(part)
		if !ok {
			continue
		}
		seen[strings.ToLower(part)] = true
		out = append(out, Image{Part: part, MediaType: mediaType, Size: size})
	}
	slices.SortFunc(out, func(a, b Image) int { return cmp.Compare(a.Part, b.Part) })
	return out
}

// Image is the picture the manifest lists at part, matched ignoring case as
// part names are, and false when it lists none there.
func (b *Book) Image(part string) (Image, bool) {
	for _, img := range b.Images {
		if strings.EqualFold(img.Part, part) {
			return img, true
		}
	}
	return Image{}, false
}

// imageLimits are the officezip bounds a picture is read under.
var imageLimits = func() officezip.Limits {
	l := limits
	l.MaxPartBytes = MaxImageBytes
	l.MaxTotalBytes = MaxImageBytes
	return l
}()

// ImageParams says which picture [OpenImage] opens.
type ImageParams struct {
	// Source and Size are the EPUB, read in place.
	Source io.ReaderAt
	Size   int64
	// Book is what [Open] read from Source.
	Book *Book
	// Part is the picture's part name.
	Part string
}

// ImageResult is an opened picture.
type ImageResult struct {
	Image Image
	// Reader streams the picture, capped at [MaxImageBytes]. Close it when
	// done.
	Reader io.ReadCloser
}

// OpenImage opens one picture the book's manifest lists with a raster media
// type, streamed from the package and never read whole. A part the manifest
// does not list that way is [ErrNoImage], a protected book [ErrProtected],
// and a picture past [MaxImageBytes] [ErrTooLarge].
func OpenImage(params ImageParams) (ImageResult, error) {
	book := params.Book
	if book == nil {
		return ImageResult{}, fmt.Errorf("%w: %s", ErrNoImage, params.Part)
	}
	if book.Protected {
		return ImageResult{}, ErrProtected
	}
	img, ok := book.Image(params.Part)
	if !ok {
		return ImageResult{}, fmt.Errorf("%w: %s", ErrNoImage, params.Part)
	}
	pkg, err := officezip.Open(params.Source, params.Size, imageLimits)
	if err != nil {
		return ImageResult{}, err
	}
	rc, err := pkg.PartLimited(img.Part, MaxImageBytes)
	if err != nil {
		return ImageResult{}, err
	}
	return ImageResult{Image: img, Reader: rc}, nil
}
