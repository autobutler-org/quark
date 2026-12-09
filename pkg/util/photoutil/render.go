package photoutil

import (
	"encoding/binary"
	"errors"
	"fmt"
	"hash/crc32"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"io"

	"github.com/bep/imagemeta"
)

// RenderFormat is a format [Render] encodes.
type RenderFormat string

const (
	// RenderJPEG is baseline JPEG, at RenderParams.Quality.
	RenderJPEG RenderFormat = "jpeg"
	// RenderPNG is lossless PNG.
	RenderPNG RenderFormat = "png"
)

// Extension is the file extension, dot included, a copy in f is named with.
func (f RenderFormat) Extension() string {
	if f == RenderPNG {
		return ".png"
	}
	return ".jpg"
}

// ContentType is f's MIME type.
func (f RenderFormat) ContentType() string {
	if f == RenderPNG {
		return "image/png"
	}
	return "image/jpeg"
}

// DefaultRenderQuality is the JPEG quality a render asks for when it names
// none.
const DefaultRenderQuality = 90

// RenderParams is a photo to render anew.
type RenderParams struct {
	// Src is the photo, read from its start. It is decoded through [DecodeImage], so it is bounded
	// by [MaxDecodePixels], and its EXIF is read from it in place.
	Src io.ReadSeeker
	// RotationQuarters is the turn, in quarters clockwise, the viewer shows
	// the photo with on top of its EXIF orientation (photo_rotations).
	RotationQuarters int64
	// LongEdge caps the long edge, in pixels, of the result. Zero, or a value
	// at or over the photo's own, keeps its size: a render never upscales.
	LongEdge int
	Format   RenderFormat
	// Quality is the JPEG quality, 1 to 100; zero is [DefaultRenderQuality].
	// PNG ignores it.
	Quality int
	// Metadata is how much of the photo's EXIF the result carries.
	Metadata MetadataPolicy
	// Dst receives the encoded result as it is encoded.
	Dst io.Writer
}

// RenderResult describes what was rendered.
type RenderResult struct {
	Width, Height int
}

// ErrRenderNotStarted wraps a failure that happened before [Render] wrote a
// byte to Dst: the photo could not be read or decoded.
var ErrRenderNotStarted = errors.New("nothing was written")

// Render decodes a photo, turns it upright by its EXIF orientation and its
// viewer rotation, scales it down to LongEdge, and encodes it to Dst with the
// EXIF params.Metadata allows. The result's orientation tag is 1.
//
// The decode is the only full-size buffer. The scale reads the photo as it
// is stored, averaging it down by a whole factor in place before the Lanczos
// pass, and turning it costs a copy of the scaled result only; at its own
// size a turned photo is read through a view, never copied. A failure before
// the first byte reaches Dst also wraps [ErrRenderNotStarted].
func Render(params RenderParams) (RenderResult, error) {
	if params.Format != RenderJPEG && params.Format != RenderPNG {
		return RenderResult{}, fmt.Errorf("%w: cannot encode %q", ErrRenderNotStarted, params.Format)
	}
	img, format, err := DecodeImage(params.Src)
	if err != nil {
		return RenderResult{}, errors.Join(ErrRenderNotStarted, err)
	}
	formats := map[string]imagemeta.ImageFormat{
		"jpeg": imagemeta.JPEG,
		"png":  imagemeta.PNG,
		"webp": imagemeta.WebP,
		"tiff": imagemeta.TIFF,
	}
	orientation := composeOrientation(sourceOrientation(params.Src, formats[format]), params.RotationQuarters)

	b := img.Bounds()
	if long := max(b.Dx(), b.Dy()); params.LongEdge > 0 && long > params.LongEdge {
		if k := min(long/params.LongEdge, min(b.Dx(), b.Dy())); k >= 2 {
			img = boxReduce(img, k)
			b = img.Bounds()
		}
		img = fitLongEdge(img, uint(b.Dx()), uint(b.Dy()), uint(params.LongEdge))
		img = applyExifOrientation(img, orientation)
	} else if orientation > 1 {
		img = orientedView{src: img, orientation: orientation}
	}
	result := RenderResult{Width: img.Bounds().Dx(), Height: img.Bounds().Dy()}

	var exif []byte
	if block, err := ReadExif(params.Src, formats[format]); err == nil {
		// A block that does not parse is left out rather than failing the render.
		exif, _ = RewriteExif(RewriteExifParams{
			Exif: block, Policy: params.Metadata, Width: result.Width, Height: result.Height,
		})
	}

	if params.Format == RenderPNG {
		dst := params.Dst
		if len(exif) > 0 {
			// The eXIf chunk follows the signature and IHDR, the first 33 bytes.
			dst = &insertWriter{w: params.Dst, after: 8 + 25, insert: pngChunk("eXIf", exif)}
		}
		err = png.Encode(dst, img)
	} else {
		quality := params.Quality
		if quality == 0 {
			quality = DefaultRenderQuality
		}
		dst := params.Dst
		if len(exif) > 0 {
			// The APP1 segment follows the SOI marker, the first 2 bytes.
			dst = &insertWriter{w: params.Dst, after: 2, insert: jpegApp1(exif)}
		}
		err = jpeg.Encode(dst, onWhite(img), &jpeg.Options{Quality: min(max(quality, 1), 100)})
	}
	if err != nil {
		return RenderResult{}, fmt.Errorf("encode %s: %w", params.Format, err)
	}
	return result, nil
}

// boxReduce averages each k × k block of img into one pixel, reading img in
// place. The Lanczos scale that follows copies its source whole, three bytes
// a pixel, so this first step is what keeps a large photo's scale to a
// fraction of its decode (#4209). The k-1 rows and columns at most that do
// not fill a block are left out.
func boxReduce(img image.Image, k int) *image.RGBA {
	b := img.Bounds()
	w, h := b.Dx()/k, b.Dy()/k
	out := image.NewRGBA(image.Rect(0, 0, w, h))
	sums := make([]uint64, 4*w)
	n := uint64(k * k)
	for oy := range h {
		clear(sums)
		for y := oy * k; y < oy*k+k; y++ {
			for x := range w * k {
				r, g, bl, a := img.At(b.Min.X+x, b.Min.Y+y).RGBA()
				i := 4 * (x / k)
				sums[i] += uint64(r >> 8)
				sums[i+1] += uint64(g >> 8)
				sums[i+2] += uint64(bl >> 8)
				sums[i+3] += uint64(a >> 8)
			}
		}
		row := out.Pix[oy*out.Stride:]
		for i, sum := range sums {
			row[i] = uint8(sum / n)
		}
	}
	return out
}

// composeOrientation is the one EXIF orientation that does what orientation
// does followed by quarters turns clockwise.
func composeOrientation(orientation int, quarters int64) int {
	if orientation < 1 || orientation > 8 {
		orientation = 1
	}
	quarters = ((quarters % 4) + 4) % 4
	if quarters == 0 {
		return orientation
	}
	// Each orientation moves the corners of a 2 × 3 image somewhere
	// different, so following them names the composite.
	const w, h = 2, 3
	moved := func(o, x, y int) (int, int) {
		ux, uy := uprightCoord(o, w, h, x, y)
		uw, uh := w, h
		if swapsAxes(o) {
			uw, uh = h, w
		}
		for range quarters {
			ux, uy = uprightCoord(6, uw, uh, ux, uy)
			uw, uh = uh, uw
		}
		return ux, uy
	}
	for candidate := 1; candidate <= 8; candidate++ {
		same := true
		for y := range h {
			for x := range w {
				cx, cy := uprightCoord(candidate, w, h, x, y)
				mx, my := moved(orientation, x, y)
				same = same && cx == mx && cy == my
			}
		}
		if same {
			return candidate
		}
	}
	return orientation
}

// orientedView is src turned upright by an EXIF orientation, read in place.
type orientedView struct {
	src         image.Image
	orientation int
}

func (v orientedView) ColorModel() color.Model { return v.src.ColorModel() }

func (v orientedView) Bounds() image.Rectangle {
	b := v.src.Bounds()
	if swapsAxes(v.orientation) {
		return image.Rect(0, 0, b.Dy(), b.Dx())
	}
	return image.Rect(0, 0, b.Dx(), b.Dy())
}

// At reads the source pixel the orientation puts at (x, y). Orientations 6
// and 8 undo each other; every other one is its own inverse.
func (v orientedView) At(x, y int) color.Color {
	inverse := v.orientation
	switch inverse {
	case 6:
		inverse = 8
	case 8:
		inverse = 6
	}
	b := v.Bounds()
	sx, sy := uprightCoord(inverse, b.Dx(), b.Dy(), x, y)
	sb := v.src.Bounds()
	return v.src.At(sb.Min.X+sx, sb.Min.Y+sy)
}

// Opaque lets the PNG encoder ask the source rather than scan every pixel.
func (v orientedView) Opaque() bool {
	o, ok := v.src.(interface{ Opaque() bool })
	return ok && o.Opaque()
}

// onWhite is img with any transparency laid over white, which JPEG, having
// no alpha, would otherwise lay over black. An opaque image is returned as it
// is, so the JPEG encoder keeps its fast paths.
func onWhite(img image.Image) image.Image {
	if o, ok := img.(interface{ Opaque() bool }); ok && o.Opaque() {
		return img
	}
	return whiteBacked{img}
}

// whiteBacked is an image over a white background.
type whiteBacked struct{ image.Image }

func (w whiteBacked) ColorModel() color.Model { return color.RGBAModel }

func (w whiteBacked) At(x, y int) color.Color {
	r, g, b, a := w.Image.At(x, y).RGBA()
	return color.RGBA64{
		R: uint16(r + 0xFFFF - a), G: uint16(g + 0xFFFF - a), B: uint16(b + 0xFFFF - a), A: 0xFFFF,
	}
}

// insertWriter passes the first after bytes written to it through to w, then
// insert, then everything else.
type insertWriter struct {
	w       io.Writer
	after   int
	insert  []byte
	written int
}

func (iw *insertWriter) Write(p []byte) (int, error) {
	if iw.insert == nil {
		return iw.w.Write(p)
	}
	head := min(len(p), iw.after-iw.written)
	n, err := iw.w.Write(p[:head])
	iw.written += n
	if err != nil || head == len(p) && iw.written < iw.after {
		return n, err
	}
	if _, err := iw.w.Write(iw.insert); err != nil {
		return n, err
	}
	iw.insert = nil
	rest, err := iw.w.Write(p[head:])
	return n + rest, err
}

// pngChunk is a PNG chunk of type kind holding data.
func pngChunk(kind string, data []byte) []byte {
	chunk := binary.BigEndian.AppendUint32(nil, uint32(len(data)))
	chunk = append(chunk, kind...)
	chunk = append(chunk, data...)
	return binary.BigEndian.AppendUint32(chunk, crc32.ChecksumIEEE(chunk[4:]))
}

// jpegApp1 is a JPEG APP1 segment holding the EXIF block exif.
func jpegApp1(exif []byte) []byte {
	segment := []byte{0xFF, 0xE1}
	segment = binary.BigEndian.AppendUint16(segment, uint16(2+len(exifHeader)+len(exif)))
	segment = append(segment, exifHeader...)
	return append(segment, exif...)
}
