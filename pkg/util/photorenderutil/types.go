package photorenderutil

import (
	"context"
	"errors"
	"image"
	"image/color"
	"io"
)

// jpegQuality is the quality an edited JPEG is written at: high enough that
// one round of editing does not show.
const jpegQuality = 92

// maxMetadataBytes bounds the metadata carried over from a JPEG. EXIF and an
// ICC profile are a few hundred kilobytes at most; this only stops a file
// made of nothing but segments from being buffered whole.
const maxMetadataBytes = 4 << 20

// errSaveFinished closes the pipe from the encoder once the save stopped
// reading.
var errSaveFinished = errors.New("photorenderutil: save finished")

// fetchFunc reads the stored source's pixel at (x, y), premultiplied.
type fetchFunc func(x, y int) color.RGBA

// bandImage is the output as an image.Image whose pixels are rendered a band
// of rows at a time, as an encoder reads them, in the frame it is stored in.
type bandImage struct {
	ctx    context.Context
	p      *Photo
	out    Output
	rows   int
	bounds image.Rectangle
	// band holds the stored rows rendered last.
	band *image.RGBA
	// upright is the rectangle of the upright output a band covers, which
	// the renderer fills.
	upright *image.RGBA
}

// ColorModel is RGBA.
func (b *bandImage) ColorModel() color.Model { return color.RGBAModel }

// Bounds is the output's size as stored, from the origin.
func (b *bandImage) Bounds() image.Rectangle { return b.bounds }

// At renders the band holding row y, unless it is the one rendered last.
func (b *bandImage) At(x, y int) color.Color {
	if !(image.Point{X: x, Y: y}).In(b.bounds) {
		return color.RGBA{}
	}
	if y < b.band.Rect.Min.Y || y >= b.band.Rect.Max.Y {
		y0 := y - y%b.rows
		b.renderBand(y0, min(y0+b.rows, b.bounds.Dy()))
	}
	return b.band.RGBAAt(x, y)
}

// writerFunc adapts a function to io.Writer.
type writerFunc func(p []byte) (int, error)

func (f writerFunc) Write(p []byte) (int, error) { return f(p) }

// ctxWriter fails every Write once ctx is canceled, so an encoder stops
// writing promptly instead of finishing a canceled photo.
type ctxWriter struct {
	ctx context.Context
	w   io.Writer
}

func (cw ctxWriter) Write(p []byte) (int, error) {
	if err := cw.ctx.Err(); err != nil {
		return 0, err
	}
	return cw.w.Write(p)
}

// cspell:ignore photorenderutil photoretouchutil
