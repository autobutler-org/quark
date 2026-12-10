package photoadjustutil

import (
	"fmt"
	"image/color"
)

// errNothingToApply is a save whose adjustments change nothing.
var errNothingToApply = fmt.Errorf("%w: nothing to apply", ErrInvalidAdjustments)

// The formula's constants. docs/architecture/photo-edits.md writes the same
// numbers; a change here is a change there.
const (
	// Rec. 709 luma weights, applied to the sRGB-encoded channels.
	lumaR, lumaG, lumaB = 0.2126, 0.7152, 0.0722
	// tintShift is how far tint ±1 scales red and blue one way and green
	// the other.
	tintShift = 0.1
	// endShift is how far blacks or whites ±1 moves the end of the tones.
	endShift = 0.15
	// midShift is how far shadows or highlights ±1 moves the tone at its
	// peak, one-third or two-thirds luminance.
	midShift = 0.14
	// localShift is how far local contrast ±1 moves a midtone whose
	// surroundings are black or white.
	localShift = 0.4
	// curveSteps is how many steps the tone curve and the channel curves are
	// tabulated in.
	curveSteps = 1024
	// maskLongSide is the long side, in cells, of the grid the local
	// contrast mask is averaged onto.
	maskLongSide = 128
	// maskBlurRadius is the radius, in cells, of each of the three box blurs
	// that blur the mask: about 5% of the photo's long side.
	maskBlurRadius = 5
	// previewQuality is the JPEG quality of a preview.
	previewQuality = 85
)

// mask is the local contrast mask: the photo's upright luminance averaged
// onto a w × h grid and blurred.
type mask struct {
	w, h int
	v    []float64
}

// adjuster renders adjusted pixels a rectangle at a time.
type adjuster struct {
	adj Adjustments
	// curve is the tone curve at curveSteps+1 evenly spaced luminances.
	curve []float64
	// channel is the red, green and blue channel curves, levels and curves
	// together, at curveSteps+1 evenly spaced values; nil for a channel they
	// leave alone.
	channel [3][]float64
	// mask is nil when local contrast is 0.
	mask *mask
	// w and h are the output's upright size.
	w, h int
	// sample is the source color for output pixel (x, y), premultiplied.
	sample func(x, y int) color.RGBA
}

// namedValue is a slider's value and its JSON name.
type namedValue struct {
	name  string
	value float64
}

// channelAdjustments are the level and the curve of one channel, or of the
// three together, and the channel's JSON name.
type channelAdjustments struct {
	name  string
	level *Level
	curve []CurvePoint
}

// monotoneCurve is a monotone cubic through points x, y with slope m at
// each.
type monotoneCurve struct {
	x, y, m []float64
}
