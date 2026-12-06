package photogeometryutil

import (
	"errors"
	"image"
	"image/color"
)

// The strength of each slider at its end. They are part of the edit's
// meaning: quark_widgets' PhotoGeometry holds the same numbers, and the
// vectors in testdata/vectors.json pin both.
const (
	// maxKeystone is how far, as a fraction of the photo's width or height,
	// a keystone slider at its end draws one edge in toward the middle.
	maxKeystone = 0.35
	// maxDistortion is the lens coefficient a distortion slider reaches.
	maxDistortion = 0.2
	// maxVignette is the falloff coefficient a vignette slider reaches. At 1
	// a corner is brightened twice over.
	maxVignette = 0.5
)

// minCornerArea is the smallest share of the photo four corners may enclose.
const minCornerArea = 0.01

// minCropScale is the smallest crop the clean rectangle may shrink to, as a
// share of the photo's width.
const minCropScale = 0.05

// cropEdgeSamples is how many points along each edge of a candidate crop are
// checked for falling outside the photo.
const cropEdgeSamples = 64

// cropIterations is how many halvings the search for the clean crop runs:
// far below a pixel on any photo.
const cropIterations = 40

// bandRows is how many output rows are rendered at once. JPEG encodes 16
// rows of blocks at a time, so a band of 16 is rendered exactly once.
const bandRows = 16

// jpegQuality is the quality a corrected JPEG is encoded at.
const jpegQuality = 92

// maxMetadataBytes bounds the JPEG metadata carried over from the source.
const maxMetadataBytes = 4 << 20

// errSaveFinished stops an encoder whose save has stopped reading.
var errSaveFinished = errors.New("photo geometry: save finished")

// mapper is a Geometry fixed to one photo's upright size. It maps a point of
// the corrected photo to the point of the source it is drawn from.
type mapper struct {
	// w and h are the photo's upright size in pixels, r half its diagonal.
	// Points are normalized by r around the center, so a corner is at
	// radius 1 whatever the photo's shape.
	w, h, r float64
	// homography maps a normalized point of the corrected frame to the
	// lens-corrected photo.
	homography [9]float64
	// k is the lens distortion coefficient, kv the vignette's.
	k, kv float64
	// crop is the share of the frame the output keeps, centered.
	crop float64
}

// fetchFunc reads a source pixel, premultiplied, as 0-255 channels.
type fetchFunc func(x, y int) (r, g, b, a float64)

// renderer is a decoded photo ready to render.
type renderer struct {
	m           *mapper
	fetch       fetchFunc
	orientation int
	// srcW and srcH are the source's size as stored.
	srcW, srcH int
	// outW and outH are the output's upright size.
	outW, outH int
	outFormat  string
	// keepStored writes the output in the source's stored frame, for a JPEG
	// that carries its EXIF orientation over.
	keepStored bool
	// metadata is the JPEG segments copied after the output's SOI.
	metadata []byte
}

// bandImage is the corrected photo as an image.Image whose pixels are
// rendered a band of rows at a time, as an encoder reads them.
type bandImage struct {
	r      *renderer
	bounds image.Rectangle
	band   *image.RGBA
}

// ColorModel is RGBA.
func (b *bandImage) ColorModel() color.Model { return color.RGBAModel }

// Bounds is the output's size, from the origin.
func (b *bandImage) Bounds() image.Rectangle { return b.bounds }

// At renders the band holding row y, unless it is the one rendered last.
func (b *bandImage) At(x, y int) color.Color {
	if !(image.Point{X: x, Y: y}).In(b.bounds) {
		return color.RGBA{}
	}
	if y < b.band.Rect.Min.Y || y >= b.band.Rect.Max.Y {
		y0 := y - y%bandRows
		b.band.Rect = image.Rect(0, y0, b.bounds.Dx(), min(y0+bandRows, b.bounds.Dy()))
		b.r.renderBand(b.band, b.bounds.Dx(), b.bounds.Dy())
	}
	return b.band.RGBAAt(x, y)
}

// writerFunc adapts a function to io.Writer.
type writerFunc func(p []byte) (int, error)

func (f writerFunc) Write(p []byte) (int, error) { return f(p) }
