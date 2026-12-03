// Package photoutil reads, transforms, and thumbnails photo and video files:
// listing the photo library through each device's VFS namespace, extracting
// EXIF metadata, correcting orientation, converting camera RAW, generating
// thumbnails, and comparing images by perceptual hash.
package photoutil

import (
	"context"
	"fmt"
	"image"
	// Registers the GIF decoder with image.Decode.
	_ "image/gif"
	"io"
	"path"
	"path/filepath"
	"strings"
	"time"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"

	// Registers the BMP decoder with image.Decode.
	_ "golang.org/x/image/bmp"
	// Registers the TIFF decoder with image.Decode.
	_ "golang.org/x/image/tiff"
	// Registers the WebP decoder with image.Decode.
	_ "golang.org/x/image/webp"
)

// MarkDocumentMedia records that every media file beneath dir belongs to an
// embedded document rather than the photo library. The marker is kept inside
// a reserved hidden bookkeeping directory, so it moves with the media folder
// without surfacing as a user file.
func MarkDocumentMedia(ctx context.Context, fsys vfs.VFS, dir string) error {
	marker := documentMediaMarker(path.Clean(dir))
	if err := fsys.MkdirAll(ctx, path.Dir(marker)); err != nil {
		return fmt.Errorf("create document media marker directory: %w", err)
	}
	if err := fsys.Write(ctx, marker, strings.NewReader("1\n"), vfs.WriteOptions{}); err != nil {
		_ = fsys.Delete(ctx, marker, vfs.DeleteOptions{})
		return fmt.Errorf("write document media marker: %w", err)
	}
	return nil
}

// IsDocumentMedia reports whether relPath is beneath a directory marked by
// [MarkDocumentMedia]. It checks ancestors so a document importer may keep an
// internal hierarchy beneath one owned media directory.
func IsDocumentMedia(ctx context.Context, fsys vfs.VFS, relPath string) bool {
	for dir := path.Dir(path.Clean(relPath)); dir != "." && dir != "/"; dir = path.Dir(dir) {
		if _, err := fsys.Stat(ctx, documentMediaMarker(dir)); err == nil {
			return true
		}
	}
	return false
}

// IsHEICFile reports whether filePath names a HEIC or HEIF image. The device
// has no HEIC decoder (#2382): such a file is served as it is, and its
// thumbnail is one a client rendered.
func IsHEICFile(filePath string) bool {
	switch strings.ToLower(filepath.Ext(filePath)) {
	case ".heic", ".heif":
		return true
	}
	return false
}

// ExifData holds extracted EXIF fields in a format-agnostic way.
// Works for JPEG, HEIC/HEIF, PNG, WebP, TIFF, and RAW formats.
type ExifData struct {
	Orientation  int
	DateTaken    *time.Time
	Make         string
	Model        string
	LensModel    string
	Aperture     float64
	ShutterSpeed [2]int64 // numerator, denominator
	ISO          int
	FocalLength  float64
	Latitude     float64
	Longitude    float64
	HasGPS       bool
	Width        int
	Height       int
	// GPano holds the Google Photo Sphere XMP tags a panorama or a 360 photo
	// carries, zero-valued for a photo without them.
	GPano GPano
}

// GPano is the part of the Google Photo Sphere XMP schema (the GPano
// namespace) that says how a photo was projected: Google's phones, Insta360
// and Ricoh Theta cameras, and most phone panorama modes write it.
type GPano struct {
	// ProjectionType is GPano:ProjectionType, lowercased: "equirectangular"
	// for a photo sphere, "cylindrical" for some panoramas. Empty without
	// one.
	ProjectionType string
	// FullWidth and FullHeight are the size, in pixels, of the whole sphere
	// the image is a part of (GPano:FullPanoWidthPixels and
	// GPano:FullPanoHeightPixels).
	FullWidth  int
	FullHeight int
	// CroppedWidth, CroppedHeight and CroppedTop place the image inside that
	// sphere (GPano:CroppedAreaImageWidthPixels,
	// GPano:CroppedAreaImageHeightPixels and GPano:CroppedAreaTopPixels).
	CroppedWidth  int
	CroppedHeight int
	CroppedTop    int
}

// GenerateThumbnailParams contains parameters for generating a thumbnail
type GenerateThumbnailParams struct {
	FilePath string
	Width    uint
	Height   uint
}

// GenerateThumbnailResult contains the result of generating a thumbnail
type GenerateThumbnailResult struct {
	Thumbnail image.Image
	Format    string
	// DHash is the perceptual hash of the whole upright source image, taken
	// before the crop and before any user rotation, so every size tier and
	// every path to the same file agrees on it (#1666). Empty for video.
	DHash string
}

// ApplyRotation rotates img by quarters × 90° clockwise.
// Negative values are normalized: -1 → 3, -2 → 2, etc.
func ApplyRotation(img image.Image, quarters int64) image.Image {
	// The EXIF orientations that turn an image 0°, 90°, 180° and 270°
	// clockwise.
	return applyExifOrientation(img, [4]int{1, 6, 3, 8}[((quarters%4)+4)%4])
}

// GenerateThumbnailFromReader creates a thumbnail from a seekable source: EXIF
// is read back after the decode has consumed it. A vfs.File seeks, so a
// library photo is never buffered; holding the whole image to get a seek put
// a multi-hundred-megabyte TIFF on the heap per request (#1723).
// ext is the lowercase file extension (e.g. ".jpg") used for format detection.
// RAW and video files are not supported — a RAW goes through GenerateRawThumbnail.
func GenerateThumbnailFromReader(rs io.ReadSeeker, ext string, width, height uint) (*GenerateThumbnailResult, error) {
	fileType := storageutil.DetermineFileTypeFromPath("file" + ext)
	if fileType != storageutil.FileTypeImage {
		return nil, fmt.Errorf("GenerateThumbnailFromReader: unsupported file type for extension %q", ext)
	}

	img, format, err := DecodeImage(rs)
	if err != nil {
		return nil, fmt.Errorf("GenerateThumbnailFromReader: %w", err)
	}
	orientation := sourceOrientation(rs, ImageFormatFromPath("file"+ext))

	cropped, err := uprightThumbnail(img, orientation, width, height)
	if err != nil {
		return nil, fmt.Errorf("GenerateThumbnailFromReader: crop: %w", err)
	}
	return &GenerateThumbnailResult{Thumbnail: cropped, Format: format, DHash: uprightDHash(img, orientation)}, nil
}

// GenerateRawThumbnailParams names a camera RAW in a namespace and the
// thumbnail size to make of it.
type GenerateRawThumbnailParams struct {
	Ctx     context.Context
	FS      vfs.VFS
	RelPath string
	Width   uint
	Height  uint
}

// GenerateRawThumbnail creates a thumbnail of a camera RAW from the preview
// it carries, read from the namespace ([DecodeRaw]), turned upright, with
// the dHash of the whole upright preview.
func GenerateRawThumbnail(params GenerateRawThumbnailParams) (*GenerateThumbnailResult, error) {
	raw, err := DecodeRaw(DecodeRawParams{Ctx: params.Ctx, FS: params.FS, RelPath: params.RelPath})
	if err != nil {
		return nil, fmt.Errorf("failed to convert RAW file: %w", err)
	}
	thumbnail, err := uprightThumbnail(raw.Image, raw.Orientation, params.Width, params.Height)
	if err != nil {
		return nil, fmt.Errorf("crop RAW thumbnail: %w", err)
	}
	return &GenerateThumbnailResult{Thumbnail: thumbnail, Format: "jpeg", DHash: uprightDHash(raw.Image, raw.Orientation)}, nil
}

// GenerateThumbnailFromImage creates a thumbnail from an image that is
// already decoded and upright, such as a video's keyframe. It has no source
// format to report beyond the JPEG the thumbnail is cached as, and no DHash.
func GenerateThumbnailFromImage(img image.Image, width, height uint) (*GenerateThumbnailResult, error) {
	cropped, format, err := cropToFit(img, width, height)
	if err != nil {
		return nil, fmt.Errorf("failed to generate thumbnail: %w", err)
	}
	return &GenerateThumbnailResult{Thumbnail: cropped, Format: format}, nil
}

// GenerateThumbnail creates a thumbnail image from an image file, a camera
// RAW from its embedded preview. A video's frame goes through
// GenerateThumbnailFromImage instead.
func GenerateThumbnail(params GenerateThumbnailParams) (*GenerateThumbnailResult, error) {
	ext := strings.ToLower(filepath.Ext(params.FilePath))
	if storageutil.DetermineFileTypeFromPath("file"+ext) != storageutil.FileTypeImage {
		return nil, fmt.Errorf("unsupported file type for thumbnail: %s", ext)
	}

	img, orientation, format, err := decodeImageFile(params.FilePath)
	if err != nil {
		return nil, fmt.Errorf("failed to generate thumbnail: %w", err)
	}
	thumbnail, err := uprightThumbnail(img, orientation, params.Width, params.Height)
	if err != nil {
		return nil, fmt.Errorf("failed to generate thumbnail: %w", err)
	}

	return &GenerateThumbnailResult{
		Thumbnail: thumbnail,
		Format:    format,
		DHash:     uprightDHash(img, orientation),
	}, nil
}
