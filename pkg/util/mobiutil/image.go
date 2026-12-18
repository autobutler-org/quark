package mobiutil

// cspell:ignore epubutil mobiutil exth

import (
	"bytes"
	"cmp"
	"fmt"
	"io"
	"slices"

	"github.com/autobutler-org/quark/pkg/util/epubutil"
)

// ImageParams says which picture [OpenImage] opens.
type ImageParams struct {
	// Source and Size are the Kindle book, read in place.
	Source io.ReaderAt
	Size   int64
	// Book is what [Open] or [OpenMetadata] read from Source.
	Book *Book
	// Part is the picture's part name (e.g. "img/1.jpg").
	Part string
}

// ImageResult is an opened picture.
type ImageResult struct {
	Image epubutil.Image
	// Reader streams the picture straight from Source, capped at [MaxImageBytes].
	Reader io.ReadCloser
}

// OpenImage opens one raster picture the book holds, streamed directly from
// Source via io.NewSectionReader without buffering the file or image whole.
// A part not listed as a raster image is [ErrNoImage], a protected book is
// [ErrProtected], and an image past [MaxImageBytes] is [ErrTooLarge].
func OpenImage(params ImageParams) (ImageResult, error) {
	book := params.Book
	if book == nil {
		return ImageResult{}, fmt.Errorf("%w: %s", ErrNoImage, params.Part)
	}
	if book.Protected {
		return ImageResult{}, ErrProtected
	}
	entry, ok := book.imagesByPart[lowerASCII(params.Part)]
	if !ok {
		return ImageResult{}, fmt.Errorf("%w: %s", ErrNoImage, params.Part)
	}
	if entry.recordIdx < 0 || entry.recordIdx >= len(book.records) {
		return ImageResult{}, fmt.Errorf("%w: %s", ErrNoImage, params.Part)
	}
	rec := book.records[entry.recordIdx]
	if rec.length > MaxImageBytes {
		return ImageResult{}, fmt.Errorf("%w: image %s is %d bytes (limit %d)", ErrTooLarge, entry.img.Part, rec.length, MaxImageBytes)
	}
	if rec.offset < 0 || rec.offset+rec.length > params.Size {
		return ImageResult{}, fmt.Errorf("%w: image %s out of file bounds", ErrMalformed, entry.img.Part)
	}
	sr := io.NewSectionReader(params.Source, rec.offset, rec.length)
	return ImageResult{Image: entry.img, Reader: io.NopCloser(sr)}, nil
}

// scanImages sniffs the first 12 bytes of each resource record starting at
// firstImageIndex to catalog validated raster images (JPEG, PNG, GIF, WebP)
// and resolve the EXTH cover/thumbnail record.
func (b *Book) scanImages(src io.ReaderAt) {
	first := b.header.firstImageIndex
	if first < 0 || first >= len(b.records) {
		return
	}
	limit := len(b.records)
	// In combo MOBI+KF8 files, shared images sit before the KF8 boundary.
	if b.header.baseRecord > first && b.header.baseRecord < limit {
		limit = b.header.baseRecord
	}
	if limit-first > MaxImages {
		limit = first + MaxImages
	}

	var magic [12]byte
	for i := first; i < limit; i++ {
		rec := b.records[i]
		if rec.length < 4 {
			continue
		}
		n := int(min(rec.length, int64(len(magic))))
		if _, err := src.ReadAt(magic[:n], rec.offset); err != nil {
			continue
		}
		if n >= 8 && string(magic[:8]) == "BOUNDARY" {
			break
		}
		mediaType, ext := sniffRasterImage(magic[:n])
		if mediaType == "" {
			continue
		}
		idx1 := (i - first) + 1 // 1-based resource index (recindex / kindle:embed)
		part := fmt.Sprintf("img/%d%s", idx1, ext)
		img := epubutil.Image{Part: part, MediaType: mediaType, Size: rec.length}
		b.Images = append(b.Images, img)
		b.imagesByPart[part] = imageRecord{img: img, recordIdx: i}
		b.imagesByIdx[idx1] = part
	}
	slices.SortFunc(b.Images, func(a, c epubutil.Image) int { return cmp.Compare(a.Part, c.Part) })

	if !b.header.hasFakeCover && b.header.coverOffset >= 0 {
		if part, ok := b.imagesByIdx[b.header.coverOffset+1]; ok {
			b.Cover = part
			return
		}
	}
	if b.header.thumbOffset >= 0 {
		if part, ok := b.imagesByIdx[b.header.thumbOffset+1]; ok {
			b.Cover = part
		}
	}
}

// sniffRasterImage identifies PNG, JPEG, GIF, and WebP from their leading magic
// bytes. SVG and all other formats are refused (matching epubutil's raster-only
// security policy).
func sniffRasterImage(b []byte) (mediaType, ext string) {
	switch {
	case len(b) >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF:
		return "image/jpeg", ".jpg"
	case len(b) >= 8 && bytes.Equal(b[:8], []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n'}):
		return "image/png", ".png"
	case len(b) >= 6 && (string(b[:6]) == "GIF87a" || string(b[:6]) == "GIF89a"):
		return "image/gif", ".gif"
	case len(b) >= 12 && string(b[:4]) == "RIFF" && string(b[8:12]) == "WEBP":
		return "image/webp", ".webp"
	default:
		return "", ""
	}
}
