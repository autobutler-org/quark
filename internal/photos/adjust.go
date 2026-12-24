// Package photos owns the photo library, indexing, decoding, metadata, editing/adjustments/geometry/retouch/presets, tags, places, thumbnails, exports, and HTTP routes.
package photos

import (
	"context"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"math"
	"net/http"
)

// validate reports the first adjustment out of its range, or the first
// curve that is not one.
func (a Adjustments) validate() error {
	for _, s := range a.sliders() {
		if math.IsNaN(s.value) || s.value < s.min || s.value > 1 {
			return fmt.Errorf("%w: %s must be from %g to 1", ErrInvalidAdjustments, s.name, s.min)
		}
	}
	for _, c := range a.channels() {
		if err := validateLevel(c.level); err != nil {
			return fmt.Errorf("%w: levels.%s: %s", ErrInvalidAdjustments, c.name, err)
		}
		if err := validateCurve(c.curve); err != nil {
			return fmt.Errorf("%w: curves.%s: %s", ErrInvalidAdjustments, c.name, err)
		}
	}
	return nil
}

// sliders are the light, color, detail and effects sliders and every band's
// hue, saturation and luminance, each with its JSON name and its least
// value: -1, or 0 for an amount that has no opposite.
func (a Adjustments) sliders() []namedValue {
	s := []namedValue{
		{"highlights", a.Highlights, -1},
		{"shadows", a.Shadows, -1},
		{"whites", a.Whites, -1},
		{"blacks", a.Blacks, -1},
		{"localContrast", a.LocalContrast, -1},
		{"vibrance", a.Vibrance, -1},
		{"tint", a.Tint, -1},
		{"clarity", a.Clarity, -1},
		{"sharpenAmount", a.SharpenAmount, 0},
		{"sharpenRadius", a.SharpenRadius, -1},
		{"sharpenThreshold", a.SharpenThreshold, 0},
		{"noiseLuminance", a.NoiseLuminance, 0},
		{"noiseColor", a.NoiseColor, 0},
		{"vignetteAmount", a.VignetteAmount, -1},
		{"vignetteMidpoint", a.VignetteMidpoint, -1},
		{"vignetteRoundness", a.VignetteRoundness, -1},
		{"vignetteFeather", a.VignetteFeather, -1},
		{"grainAmount", a.GrainAmount, 0},
		{"grainSize", a.GrainSize, -1},
	}
	for _, b := range a.HSL.bands() {
		s = append(s,
			namedValue{"hsl." + b.name + ".hue", b.band.Hue, -1},
			namedValue{"hsl." + b.name + ".saturation", b.band.Saturation, -1},
			namedValue{"hsl." + b.name + ".luminance", b.band.Luminance, -1},
		)
	}
	return s
}

// bands are the eight color bands in the order of bandCenters, each with
// its JSON name.
func (h HSL) bands() [8]namedBand {
	return [8]namedBand{
		{"red", h.Red},
		{"orange", h.Orange},
		{"yellow", h.Yellow},
		{"green", h.Green},
		{"aqua", h.Aqua},
		{"blue", h.Blue},
		{"purple", h.Purple},
		{"magenta", h.Magenta},
	}
}

// channels are the level and the curve of the three channels together, then
// of red, green and blue.
func (a Adjustments) channels() [4]channelAdjustments {
	l, c := a.Levels, a.Curves
	return [4]channelAdjustments{
		{"rgb", l.RGB, c.RGB},
		{"red", l.Red, c.Red},
		{"green", l.Green, c.Green},
		{"blue", l.Blue, c.Blue},
	}
}

// validateLevel says what is wrong with l, which nil is not.
func validateLevel(l *Level) error {
	switch {
	case l == nil:
		return nil
	case math.IsNaN(l.Black) || math.IsNaN(l.White) || l.Black < 0 || l.White > 1:
		return errors.New("black and white must be from 0 to 1")
	case l.Black >= l.White:
		return errors.New("black must be below white")
	case math.IsNaN(l.Gamma) || l.Gamma < MinGamma || l.Gamma > MaxGamma:
		return fmt.Errorf("gamma must be from %g to %g", float64(MinGamma), float64(MaxGamma))
	}
	return nil
}

// validateCurve says what is wrong with pts, which no points is not.
func validateCurve(pts []CurvePoint) error {
	if len(pts) == 0 {
		return nil
	}
	if len(pts) < 2 || len(pts) > MaxCurvePoints {
		return fmt.Errorf("a curve has 2 to %d points", MaxCurvePoints)
	}
	for i, p := range pts {
		if math.IsNaN(p.X) || math.IsNaN(p.Y) || p.X < 0 || p.X > 1 || p.Y < 0 || p.Y > 1 {
			return errors.New("points must be from 0 to 1")
		}
		if i > 0 && p.X <= pts[i-1].X {
			return errors.New("x must strictly rise")
		}
	}
	return nil
}

// levelIsIdentity reports whether l changes nothing.
func levelIsIdentity(l *Level) bool {
	return l == nil || (l.Black == 0 && l.White == 1 && l.Gamma == 1)
}

// curveIsIdentity reports whether pts change nothing: none, or the diagonal
// from 0 to 1 and every point on it.
func curveIsIdentity(pts []CurvePoint) bool {
	if len(pts) == 0 {
		return true
	}
	if pts[0].X != 0 || pts[len(pts)-1].X != 1 {
		return false
	}
	for _, p := range pts {
		if p.X != p.Y {
			return false
		}
	}
	return true
}

// previewSide is the long side a preview asked for at maxSide is drawn at.
func previewSide(maxSide int) int {
	if maxSide <= 0 {
		return DefaultPreviewSide
	}
	return min(maxSide, MaxPreviewSide)
}

// prepareFull is the photo adjusted at its own size, for a save.
func prepareFull(p *LoadedPhoto, adj Adjustments) Output {
	w, h := p.Size()
	return newAdjuster(p, adj, w, h, p.At).output()
}

// preparePreview is the photo adjusted at no more than side pixels on its
// long side. Each preview pixel is the average of the photo's pixels it
// covers.
func preparePreview(p *LoadedPhoto, adj Adjustments, side int) Output {
	w, h := p.Size()
	pw, ph := w, h
	if long := max(w, h); long > side {
		pw = max(1, int(math.Round(float64(w)*float64(side)/float64(long))))
		ph = max(1, int(math.Round(float64(h)*float64(side)/float64(long))))
	}
	sample := p.At
	if pw != w || ph != h {
		sample = func(x, y int) color.RGBA {
			return boxAverage(p, x*w/pw, max((x+1)*w/pw, x*w/pw+1), y*h/ph, max((y+1)*h/ph, y*h/ph+1))
		}
	}
	return newAdjuster(p, adj, pw, ph, sample).output()
}

// boxAverage is the average of the photo's upright pixels in [x0, x1) ×
// [y0, y1), premultiplied.
func boxAverage(p *LoadedPhoto, x0, x1, y0, y1 int) color.RGBA {
	var r, g, b, a, n int
	for y := y0; y < y1; y++ {
		for x := x0; x < x1; x++ {
			c := p.At(x, y)
			r, g, b, a = r+int(c.R), g+int(c.G), b+int(c.B), a+int(c.A)
			n++
		}
	}
	return color.RGBA{
		R: uint8((r + n/2) / n), G: uint8((g + n/2) / n),
		B: uint8((b + n/2) / n), A: uint8((a + n/2) / n),
	}
}

// newAdjuster is the renderer for adj on a w × h output whose pixels sample
// gives. The masks, when local contrast or clarity needs one, are built from
// the photo at its full size whatever the output's, so a preview reads the
// masks the save does.
func newAdjuster(p *LoadedPhoto, adj Adjustments, w, h int, sample func(x, y int) color.RGBA) *adjuster {
	a := &adjuster{adj: adj, curve: toneCurve(adj), channel: channelCurves(adj), w: w, h: h, sample: sample}
	for i, b := range adj.HSL.bands() {
		a.bands[i] = b.band
		a.hsl = a.hsl || b.band != ColorBand{}
	}
	if adj.LocalContrast != 0 {
		a.mask = buildMask(p, maskLongSide, maskBlurRadius)
	}
	if adj.Clarity != 0 {
		a.clarity = buildMask(p, clarityLongSide, clarityBlurRadius)
	}
	a.detail = newDetail(adj, max(w, h))
	if adj.VignetteAmount != 0 {
		a.vignette = newVignette(adj, w, h)
	}
	if adj.GrainAmount != 0 {
		a.grain = newGrain(adj, w, h)
	}
	return a
}

// output is the adjuster's Output: bands tall enough that the halo the
// detail step reads around them is shared by four times as many rows.
func (a *adjuster) output() Output {
	out := Output{Width: a.w, Height: a.h, Renderer: a}
	if a.detail != nil {
		out.BandRows = min(max(DefaultBandRows, 4*a.detail.halo), maxBandRows)
	}
	return out
}

// Render fills dst with the adjusted pixels. With noise reduction or
// sharpening set, it first runs the detail step over dst and a halo of
// pixels around it, edges repeating, and adjusts what that leaves; the
// halo is wide enough that each pixel of dst comes out as it would from
// the whole photo at once. Rows are shared out among the CPUs.
func (a *adjuster) Render(dst *image.RGBA) {
	r := dst.Rect
	if r.Empty() {
		return
	}
	var t *tile
	if a.detail != nil {
		t = a.detail.run(a, r)
	}
	parallelRows(r.Min.Y, r.Max.Y, func(y0, y1 int) {
		for y := y0; y < y1; y++ {
			for x := r.Min.X; x < r.Max.X; x++ {
				c := a.sample(x, y)
				if c.A == 0 {
					dst.SetRGBA(x, y, c)
					continue
				}
				alpha := float64(c.A) / 255
				var cr, cg, cb float64
				if t != nil {
					cr, cg, cb = t.at(x, y)
				} else {
					cr, cg, cb = float64(c.R)/255/alpha, float64(c.G)/255/alpha, float64(c.B)/255/alpha
				}
				cr, cg, cb = a.pixel(x, y, cr, cg, cb)
				dst.SetRGBA(x, y, color.RGBA{R: to8(cr * alpha), G: to8(cg * alpha), B: to8(cb * alpha), A: c.A})
			}
		}
	})
}

// pixel adjusts the color of output pixel (x, y), its channels from 0 to 1
// as the detail step leaves them: steps 1 to 7 with the pixel's
// surroundings read from the masks, then the vignette and the grain, which
// read where the pixel is in the photo.
func (a *adjuster) pixel(x, y int, r, g, b float64) (float64, float64, float64) {
	var m, c float64
	if a.mask != nil {
		m = a.mask.at(x, y, a.w, a.h)
	}
	if a.clarity != nil {
		c = a.clarity.at(x, y, a.w, a.h)
	}
	r, g, b = a.apply(r, g, b, m, c)
	if a.vignette != nil {
		r, g, b = a.vignette.apply(x, y, r, g, b)
	}
	if a.grain != nil {
		r, g, b = a.grain.apply(x, y, r, g, b)
	}
	return r, g, b
}

// apply is the adjustment of one color, its channels sRGB-encoded from 0 to
// 1, whose surroundings' luminance is m at the local contrast mask's radius
// and c at clarity's. The steps run in this order:
//
//  1. Tint scales red and blue by 1 + 0.1·tint and green by 1 − 0.1·tint.
//  2. The tone curve maps the luminance L to T(L), from blacks, shadows,
//     highlights and whites.
//  3. Local contrast adds 0.4·lc·(0.5 − m)·4·T(1 − T) to it, and clarity
//     clarity·(L₀ − c)·4·T(1 − T), L₀ being the luminance before tint.
//  4. The color is scaled by the new luminance over the old, which keeps
//     its hue, and each channel is held to 0 to 1.
//  5. Vibrance moves each channel away from the luminance by a factor of
//     1 + vibrance·(1 − s), s being the color's max minus min channel.
//  6. Levels, then curves, map each channel through its channel curve.
//  7. The color bands shift the color's hue, saturation and lightness.
func (a *adjuster) apply(r, g, b, m, c float64) (float64, float64, float64) {
	adj := a.adj
	l0 := luma(r, g, b)
	r, g, b = r*(1+tintShift*adj.Tint), g*(1-tintShift*adj.Tint), b*(1+tintShift*adj.Tint)

	l := clamp01(luma(r, g, b))
	t := lookup(a.curve, l)
	if adj.LocalContrast != 0 {
		t = clamp01(t + localShift*adj.LocalContrast*(0.5-m)*4*t*(1-t))
	}
	if adj.Clarity != 0 {
		t = clamp01(t + adj.Clarity*(l0-c)*4*t*(1-t))
	}
	if l < 1e-6 {
		r, g, b = t, t, t
	} else {
		k := t / l
		r, g, b = clamp01(r*k), clamp01(g*k), clamp01(b*k)
	}

	if adj.Vibrance != 0 {
		y := luma(r, g, b)
		f := 1 + adj.Vibrance*(1-(max(r, g, b)-min(r, g, b)))
		r, g, b = clamp01(y+(r-y)*f), clamp01(y+(g-y)*f), clamp01(y+(b-y)*f)
	}

	if t := a.channel[0]; t != nil {
		r = lookup(t, r)
	}
	if t := a.channel[1]; t != nil {
		g = lookup(t, g)
	}
	if t := a.channel[2]; t != nil {
		b = lookup(t, b)
	}

	if a.hsl {
		r, g, b = a.shiftBands(r, g, b)
	}
	return r, g, b
}

// shiftBands is step 7: the color, its channels from 0 to 1, as HSL, its
// hue H in degrees between band centers c₀ and c₁, t = (H − c₀) / (c₁ − c₀)
// of the way from one to the other. The shifts are the two bands' blended
// by w = t²(3 − 2t), c₀'s by 1 − w and c₁'s by w, each scaled by
// g = min(1, C / 0.25), C being the color's chroma, its largest channel
// minus its smallest, so a gray moves not at all and a near gray little.
// Hue turns by 30°·hue, saturation becomes S·(1 + sat), and lightness moves
// lum·0.5 of the way to 1, or to 0 below 0, each shift already scaled by g.
func (a *adjuster) shiftBands(r, g, b float64) (float64, float64, float64) {
	hi, lo := max(r, g, b), min(r, g, b)
	c := hi - lo
	if c == 0 {
		return r, g, b
	}
	var h float64
	switch hi {
	case r:
		h = 60 * math.Mod((g-b)/c+6, 6)
	case g:
		h = 60 * ((b-r)/c + 2)
	default:
		h = 60 * ((r-g)/c + 4)
	}
	l := (hi + lo) / 2
	s := clamp01(c / (1 - math.Abs(2*l-1)))

	i := 0
	for i < len(a.bands)-1 && h >= bandCenters[i+1] {
		i++
	}
	t := (h - bandCenters[i]) / (bandCenters[i+1] - bandCenters[i])
	w := t * t * (3 - 2*t)
	b0, b1 := a.bands[i], a.bands[(i+1)%len(a.bands)]
	strength := min(1, c/fullChroma)
	blend := func(v0, v1 float64) float64 { return strength * (v0*(1-w) + v1*w) }
	dh := blend(b0.Hue, b1.Hue)
	ds := blend(b0.Saturation, b1.Saturation)
	dl := blend(b0.Luminance, b1.Luminance)

	h = math.Mod(h+hueShift*dh+360, 360)
	s = clamp01(s * (1 + ds))
	if dl > 0 {
		l += bandLumShift * dl * (1 - l)
	} else {
		l += bandLumShift * dl * l
	}
	return hslToRGB(h, s, l)
}

// hslToRGB is the color of hue h in degrees, saturation s and lightness l,
// each channel from 0 to 1.
func hslToRGB(h, s, l float64) (float64, float64, float64) {
	c := (1 - math.Abs(2*l-1)) * s
	x := c * (1 - math.Abs(math.Mod(h/60, 2)-1))
	var r, g, b float64
	switch {
	case h < 60:
		r, g = c, x
	case h < 120:
		r, g = x, c
	case h < 180:
		g, b = c, x
	case h < 240:
		g, b = x, c
	case h < 300:
		r, b = x, c
	default:
		r, b = c, x
	}
	m := l - c/2
	return clamp01(r + m), clamp01(g + m), clamp01(b + m)
}

// channelCurves tabulates, for red, green and blue, the channel curve at
// curveSteps+1 values from 0 to 1: the channel's own level, the three
// channels' level, the channel's own curve and the three channels' curve,
// in that order, each worked out exactly at every entry. A channel that
// none of them changes has no table.
func channelCurves(adj Adjustments) [3][]float64 {
	ch := adj.channels()
	all := ch[0]
	var tables [3][]float64
	for i, own := range ch[1:] {
		var steps []func(float64) float64
		for _, l := range []*Level{own.level, all.level} {
			if !levelIsIdentity(l) {
				steps = append(steps, l.apply)
			}
		}
		for _, c := range [][]CurvePoint{own.curve, all.curve} {
			if !curveIsIdentity(c) {
				steps = append(steps, newMonotoneCurve(c).at)
			}
		}
		if len(steps) == 0 {
			continue
		}
		table := make([]float64, curveSteps+1)
		for k := range table {
			v := float64(k) / curveSteps
			for _, step := range steps {
				v = step(v)
			}
			table[k] = v
		}
		tables[i] = table
	}
	return tables
}

// apply is the level of v, from 0 to 1.
func (l *Level) apply(v float64) float64 {
	t := clamp01((v - l.Black) / (l.White - l.Black))
	return math.Pow(t, 1/l.Gamma)
}

// newMonotoneCurve is the monotone piecewise cubic Hermite interpolant
// (PCHIP, Fritsch and Butland's, as SciPy's PchipInterpolator and MATLAB's
// pchip compute it) through pts, at least two with x strictly rising. An
// inner point's slope is 0 where the curve turns, and otherwise the weighted
// harmonic mean of the slopes of the lines to its neighbors; an end's is the
// three-point estimate, held to the line's sign and to three times its
// slope. Two points make a straight line.
func newMonotoneCurve(pts []CurvePoint) monotoneCurve {
	n := len(pts)
	x, y := make([]float64, n), make([]float64, n)
	for i, p := range pts {
		x[i], y[i] = p.X, p.Y
	}
	h, d := make([]float64, n-1), make([]float64, n-1)
	for k := range n - 1 {
		h[k] = x[k+1] - x[k]
		d[k] = (y[k+1] - y[k]) / h[k]
	}
	m := make([]float64, n)
	if n == 2 {
		m[0], m[1] = d[0], d[0]
		return monotoneCurve{x: x, y: y, m: m}
	}
	for k := 1; k < n-1; k++ {
		if d[k-1] == 0 || d[k] == 0 || math.Signbit(d[k-1]) != math.Signbit(d[k]) {
			continue
		}
		w1, w2 := 2*h[k]+h[k-1], h[k]+2*h[k-1]
		m[k] = (w1 + w2) / (w1/d[k-1] + w2/d[k])
	}
	m[0] = endSlope(h[0], h[1], d[0], d[1])
	m[n-1] = endSlope(h[n-2], h[n-3], d[n-2], d[n-3])
	return monotoneCurve{x: x, y: y, m: m}
}

// endSlope is the slope at an end of a monotone curve whose first line, the
// one at the end, is h0 wide with slope d0 and whose second is h1 wide with
// slope d1.
func endSlope(h0, h1, d0, d1 float64) float64 {
	s := ((2*h0+h1)*d0 - h0*d1) / (h0 + h1)
	switch {
	case sign(s) != sign(d0):
		return 0
	case sign(d0) != sign(d1) && math.Abs(s) > 3*math.Abs(d0):
		return 3 * d0
	}
	return s
}

// sign is -1, 0 or 1.
func sign(v float64) int {
	switch {
	case v > 0:
		return 1
	case v < 0:
		return -1
	}
	return 0
}

// at is the curve at v, flat past its first and last points, held to 0 to 1.
func (c monotoneCurve) at(v float64) float64 {
	n := len(c.x)
	if v <= c.x[0] {
		return c.y[0]
	}
	if v >= c.x[n-1] {
		return c.y[n-1]
	}
	k := 0
	for v > c.x[k+1] {
		k++
	}
	h := c.x[k+1] - c.x[k]
	t := (v - c.x[k]) / h
	t2, t3 := t*t, t*t*t
	return clamp01((2*t3-3*t2+1)*c.y[k] + (t3-2*t2+t)*h*c.m[k] +
		(-2*t3+3*t2)*c.y[k+1] + (t3-t2)*h*c.m[k+1])
}

// toneCurve tabulates the tone curve T at curveSteps+1 luminances from 0 to
// 1. T(L) is L moved by
//
//	blacks·0.15·(1 − L)³ + shadows·0.945·L·(1 − L)² +
//	highlights·0.945·L²·(1 − L) + whites·0.15·L³,
//
// held to 0 to 1 and then made to never fall as L rises: each entry is at
// least the one before it. 0.945 is 0.14 × 27/4, which puts the shadows'
// and the highlights' peak move at 0.14.
func toneCurve(adj Adjustments) []float64 {
	curve := make([]float64, curveSteps+1)
	prev := 0.0
	for i := range curve {
		l := float64(i) / curveSteps
		d := 1 - l
		v := l +
			adj.Blacks*endShift*d*d*d +
			adj.Shadows*midShift*27/4*l*d*d +
			adj.Highlights*midShift*27/4*l*l*d +
			adj.Whites*endShift*l*l*l
		v = max(clamp01(v), prev)
		curve[i], prev = v, v
	}
	return curve
}

// lookup is the curve at luminance l, interpolated between its entries.
func lookup(curve []float64, l float64) float64 {
	pos := l * curveSteps
	i := min(int(pos), curveSteps-1)
	f := pos - float64(i)
	return curve[i] + (curve[i+1]-curve[i])*f
}

// buildMask averages the photo's upright luminance onto a grid at most
// longSide cells on its long side, then blurs it with three box blurs of
// radius cells, each way, edges repeating.
func buildMask(p *LoadedPhoto, longSide, radius int) *mask {
	w, h := p.Size()
	long := max(w, h)
	cells := min(longSide, long)
	mw := max(1, int(math.Round(float64(w)*float64(cells)/float64(long))))
	mh := max(1, int(math.Round(float64(h)*float64(cells)/float64(long))))
	sum := make([]float64, mw*mh)
	count := make([]int, mw*mh)
	for y := range h {
		cy := y * mh / h
		for x := range w {
			c := p.At(x, y)
			l := 0.0
			if c.A > 0 {
				alpha := float64(c.A) / 255
				l = luma(float64(c.R)/255/alpha, float64(c.G)/255/alpha, float64(c.B)/255/alpha)
			}
			i := cy*mw + x*mw/w
			sum[i] += l
			count[i]++
		}
	}
	for i := range sum {
		if count[i] > 0 {
			sum[i] /= float64(count[i])
		}
	}
	m := &mask{w: mw, h: mh, v: sum}
	tmp := make([]float64, len(sum))
	for range 3 {
		boxBlur(m.v, tmp, mw, mh, 1, mw, radius)
		boxBlur(tmp, m.v, mh, mw, mw, 1, radius)
	}
	return m
}

// boxBlur blurs src into dst along one axis: lines of n cells, cell k of
// line j at j·lineStep + k·cellStep, each the mean of the cells within
// r of it, the line's end cells repeating past its ends. Each
// cell of dst is at the same index as the src cell it blurs.
func boxBlur(src, dst []float64, n, lines, cellStep, lineStep, r int) {
	for j := range lines {
		base := j * lineStep
		at := func(k int) float64 { return src[base+min(max(k, 0), n-1)*cellStep] }
		s := 0.0
		for k := -r; k <= r; k++ {
			s += at(k)
		}
		for k := range n {
			dst[base+k*cellStep] = s / float64(2*r+1)
			s += at(k+r+1) - at(k-r)
		}
	}
}

// at is the mask at output pixel (x, y) of a w × h output, read bilinearly
// at the pixel's center.
func (m *mask) at(x, y, w, h int) float64 {
	u := (float64(x)+0.5)*float64(m.w)/float64(w) - 0.5
	v := (float64(y)+0.5)*float64(m.h)/float64(h) - 0.5
	u, v = min(max(u, 0), float64(m.w-1)), min(max(v, 0), float64(m.h-1))
	x0, y0 := int(u), int(v)
	x1, y1 := min(x0+1, m.w-1), min(y0+1, m.h-1)
	fx, fy := u-float64(x0), v-float64(y0)
	top := m.v[y0*m.w+x0]*(1-fx) + m.v[y0*m.w+x1]*fx
	bottom := m.v[y1*m.w+x0]*(1-fx) + m.v[y1*m.w+x1]*fx
	return top*(1-fy) + bottom*fy
}

// luma is the Rec. 709 weighted sum of the channels.
func luma(r, g, b float64) float64 { return lumaR*r + lumaG*g + lumaB*b }

// clamp01 holds v to 0 to 1. It branches rather than calling min and max,
// which check for NaN and cost more where every pixel calls it; NaN stays
// NaN either way.
func clamp01(v float64) float64 {
	if v < 0 {
		return 0
	}
	if v > 1 {
		return 1
	}
	return v
}

// to8 is v, from 0 to 1, as an 8-bit channel, rounded.
func to8(v float64) uint8 { return uint8(math.Round(clamp01(v) * 255)) }

// ErrInvalidAdjustments is an adjustment outside its range, a curve that is
// not one, or a save with nothing to apply.
var ErrInvalidAdjustments error = serverutil.NewHttpError(http.StatusBadRequest, "invalid photo adjustments")

// Adjustments are the light, color, detail and effects sliders, the levels
// and curves, and the color bands. A slider is from -1 to 1, or from 0 to 1
// for an amount with no opposite. The zero value changes nothing. The
// detail and effects sliders (#4538) are left out of the JSON at 0, like the
// levels, curves and color bands, so what is written without them reads as
// it did before them.
type Adjustments struct {
	// Highlights brightens (above 0) or recovers (below 0) the bright tones,
	// most strongly at two-thirds luminance.
	Highlights float64 `json:"highlights"`
	// Shadows lifts (above 0) or deepens (below 0) the dark tones, most
	// strongly at one-third luminance.
	Shadows float64 `json:"shadows"`
	// Whites moves the white end of the tones, toward clipping above 0.
	Whites float64 `json:"whites"`
	// Blacks moves the black end of the tones, lifting black above 0.
	Blacks float64 `json:"blacks"`
	// LocalContrast brightens the parts of the photo whose surroundings are
	// dark and holds back those whose surroundings are bright, above 0, and
	// the reverse below 0.
	LocalContrast float64 `json:"localContrast"`
	// Vibrance raises the saturation of muted colors more than of saturated
	// ones, above 0, and lowers it below 0.
	Vibrance float64 `json:"vibrance"`
	// Tint shifts colors toward magenta above 0 and green below 0.
	Tint float64 `json:"tint"`
	// Clarity raises the contrast of middle tones against their surroundings
	// about 1% of the photo's long side away, above 0, and softens it below
	// (#4538).
	Clarity float64 `json:"clarity,omitzero"`
	// SharpenAmount, from 0 to 1, sharpens the photo's luminance with an
	// unsharp mask (#4538).
	SharpenAmount float64 `json:"sharpenAmount,omitzero"`
	// SharpenRadius sets the unsharp mask's blur, from 0.5 to 2.5
	// four-thousandths of the photo's long side, 1.5 at 0.
	SharpenRadius float64 `json:"sharpenRadius,omitzero"`
	// SharpenThreshold, from 0 to 1, spares detail fainter than up to 0.1 of
	// full scale from sharpening, so smooth areas and noise stay smooth.
	SharpenThreshold float64 `json:"sharpenThreshold,omitzero"`
	// NoiseLuminance, from 0 to 1, smooths noise in the luminance with an
	// edge-preserving (bilateral) filter (#4538).
	NoiseLuminance float64 `json:"noiseLuminance,omitzero"`
	// NoiseColor, from 0 to 1, smooths blotches of color noise by blurring
	// the chroma.
	NoiseColor float64 `json:"noiseColor,omitzero"`
	// VignetteAmount darkens the photo's edges below 0 and lightens them
	// above 0 (#4538).
	VignetteAmount float64 `json:"vignetteAmount,omitzero"`
	// VignetteMidpoint moves where the vignette starts outward, above 0, or
	// inward, below 0.
	VignetteMidpoint float64 `json:"vignetteMidpoint,omitzero"`
	// VignetteRoundness turns the vignette from an oval that follows the
	// frame, at 0, toward a circle above 0 and toward a rounded rectangle
	// below 0.
	VignetteRoundness float64 `json:"vignetteRoundness,omitzero"`
	// VignetteFeather widens the vignette's soft edge above 0 and hardens it
	// below 0.
	VignetteFeather float64 `json:"vignetteFeather,omitzero"`
	// GrainAmount, from 0 to 1, adds film grain from a fixed seed, so the
	// same edit renders the same grain every time (#4538).
	GrainAmount float64 `json:"grainAmount,omitzero"`
	// GrainSize makes the grain coarser above 0 and finer below 0.
	GrainSize float64 `json:"grainSize,omitzero"`
	// Levels move each channel's black point, white point and gamma.
	Levels Levels `json:"levels,omitzero"`
	// Curves map each channel through a curve the person drew.
	Curves Curves `json:"curves,omitzero"`
	// HSL shifts the hue, saturation and luminance of each of eight color
	// bands.
	HSL HSL `json:"hsl,omitzero"`
}

// HSL is a ColorBand for each of the eight bands of hue (#4537), centered at
// red 0°, orange 30°, yellow 60°, green 120°, aqua 180°, blue 240°, purple
// 270° and magenta 300°. A pixel takes a smooth blend of the two bands its
// hue falls between.
type HSL struct {
	Red     ColorBand `json:"red,omitzero"`
	Orange  ColorBand `json:"orange,omitzero"`
	Yellow  ColorBand `json:"yellow,omitzero"`
	Green   ColorBand `json:"green,omitzero"`
	Aqua    ColorBand `json:"aqua,omitzero"`
	Blue    ColorBand `json:"blue,omitzero"`
	Purple  ColorBand `json:"purple,omitzero"`
	Magenta ColorBand `json:"magenta,omitzero"`
}

// ColorBand is the shift of one band of hue, each from -1 to 1, 0 changing
// nothing.
type ColorBand struct {
	// Hue turns the band's colors by up to 30° toward the next band, above 0,
	// or the one before it, below 0.
	Hue float64 `json:"hue"`
	// Saturation scales the band's saturation by 1 + saturation, so -1 turns
	// it gray.
	Saturation float64 `json:"saturation"`
	// Luminance moves the band's lightness up to halfway to white, above 0,
	// or to black, below 0.
	Luminance float64 `json:"luminance"`
}

// Levels are a Level for the three channels together and one for each. A
// nil one changes nothing.
type Levels struct {
	RGB   *Level `json:"rgb,omitempty"`
	Red   *Level `json:"red,omitempty"`
	Green *Level `json:"green,omitempty"`
	Blue  *Level `json:"blue,omitempty"`
}

// Level maps a channel value v, from 0 to 1, to ((v − Black) / (White −
// Black))^(1/Gamma), held to 0 to 1. Black 0, White 1 and Gamma 1 change
// nothing.
type Level struct {
	// Black is the value that becomes black, from 0 to just below White.
	Black float64 `json:"black"`
	// White is the value that becomes white, up to 1.
	White float64 `json:"white"`
	// Gamma brightens the middle tones above 1 and darkens them below, from
	// MinGamma to MaxGamma.
	Gamma float64 `json:"gamma"`
}

// MinGamma and MaxGamma bound a Level's Gamma.
const (
	MinGamma = 0.1
	MaxGamma = 10
)

// Curves are a curve for the three channels together and one for each. An
// empty one changes nothing.
type Curves struct {
	RGB   []CurvePoint `json:"rgb,omitempty"`
	Red   []CurvePoint `json:"red,omitempty"`
	Green []CurvePoint `json:"green,omitempty"`
	Blue  []CurvePoint `json:"blue,omitempty"`
}

// CurvePoint is a point a person placed on a curve: the value X, from 0 to
// 1, becomes Y, from 0 to 1.
type CurvePoint struct {
	X float64 `json:"x"`
	Y float64 `json:"y"`
}

// MaxCurvePoints is how many points a curve can have.
const MaxCurvePoints = 16

// IsIdentity reports whether a changes nothing.
func (a Adjustments) IsIdentity() bool {
	for _, s := range a.sliders() {
		if s.value != 0 {
			return false
		}
	}
	for _, c := range a.channels() {
		if !levelIsIdentity(c.level) || !curveIsIdentity(c.curve) {
			return false
		}
	}
	return true
}

// Validate reports whether every slider is a number in its range, every
// band's hue, saturation and luminance is a number from -1 to 1, every
// level has its black point below its white point and a gamma from MinGamma
// to MaxGamma, and every curve has 2 to MaxCurvePoints points from 0 to 1
// whose x strictly rises, or none.
func (a Adjustments) Validate() error { return a.validate() }

// DefaultPreviewSide is the long side, in pixels, a preview is drawn at when
// its request does not say.
const DefaultPreviewSide = 1280

// MaxPreviewSide bounds a preview's long side, and so what one costs.
const MaxPreviewSide = 2048

// PreviewAdjustParams draws a small adjusted copy of a photo.
type PreviewAdjustParams struct {
	// Source is the photo. It is read from the start, more than once.
	Source io.ReadSeeker
	// Name is the photo's file name, which names its metadata format.
	Name        string
	Adjustments Adjustments
	// MaxSide is the preview's long side at most; a photo smaller than that
	// keeps its size. Zero is DefaultPreviewSide, and it is held to
	// MaxPreviewSide.
	MaxSide int
	// Dest receives the preview, an upright JPEG.
	Dest io.Writer
}

// PreviewAdjustResult describes a preview.
type PreviewAdjustResult struct {
	// Width and Height are the preview's upright size.
	Width, Height int
}

// Preview decodes the photo and writes it adjusted, upright and no larger
// than MaxSide, as a JPEG with no metadata. Adjustments that change nothing
// draw the photo as it is, for the editor to start from.
func PreviewAdjust(params PreviewAdjustParams) (PreviewAdjustResult, error) {
	if err := params.Adjustments.validate(); err != nil {
		return PreviewAdjustResult{}, err
	}
	photo, err := Decode(params.Source, params.Name)
	if err != nil {
		return PreviewAdjustResult{}, err
	}
	out := preparePreview(photo, params.Adjustments, previewSide(params.MaxSide))
	img := image.NewRGBA(image.Rect(0, 0, out.Width, out.Height))
	rows := out.BandRows
	if rows < 1 {
		rows = out.Height
	}
	for y := 0; y < out.Height; y += rows {
		out.Renderer.Render(img.SubImage(image.Rect(0, y, out.Width, min(y+rows, out.Height))).(*image.RGBA))
	}
	if err := jpeg.Encode(params.Dest, img, &jpeg.Options{Quality: previewQuality}); err != nil {
		return PreviewAdjustResult{}, err
	}
	return PreviewAdjustResult{Width: out.Width, Height: out.Height}, nil
}

// SaveAdjustParams renders adjustments and finishes the edit.
type SaveAdjustParams struct {
	Ctx context.Context
	FS  vfs.VFS
	// Bus hears about the file written. Nil publishes nothing.
	Bus *eventbus.Bus
	// Queries, when set, updates photo_hashes on replace edits (#3701).
	Queries db.Querier
	// Serial is the device FS belongs to, empty for the internal drive.
	Serial string
	// Store finishes the edit and keeps the original.
	Store *EditStore
	// Path is the photo's path on FS.
	Path string
	// AsCopy writes the result as a new photo instead of over this one.
	AsCopy bool
	// DestDir is, with AsCopy, the folder the copy goes to. Empty is the
	// photo's own.
	DestDir     string
	Adjustments Adjustments
}

// SaveAdjustResult is where the edit landed.
type SaveAdjustResult struct {
	// Path is the photo itself after a save over it, or the new copy.
	Path string
}

// Save renders the adjustments from the photo at Path, at full size, and
// finishes the edit through photorenderutil.SaveRendered: over the photo, keeping
// its original, or as a copy. A save over the photo that keeps its original
// keeps the adjustments as the edit's instructions (#4656). Adjustments that change nothing are
// ErrInvalidAdjustments.
func SaveAdjust(params SaveAdjustParams) (SaveAdjustResult, error) {
	if err := params.Adjustments.validate(); err != nil {
		return SaveAdjustResult{}, err
	}
	if params.Adjustments.IsIdentity() {
		return SaveAdjustResult{}, errNothingToApply
	}
	saved, err := SaveRendered(SaveRenderedParams{
		Ctx: params.Ctx, FS: params.FS, Bus: params.Bus, Queries: params.Queries, Serial: params.Serial,
		Store: params.Store, Path: params.Path, AsCopy: params.AsCopy, DestDir: params.DestDir,
		Prepare: func(p *LoadedPhoto) (Output, error) {
			return prepareFull(p, params.Adjustments), nil
		},
		Instructions: &EditInstructions{Adjustments: &params.Adjustments},
	})
	if err != nil {
		return SaveAdjustResult{}, err
	}
	return SaveAdjustResult(saved), nil
}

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
	// hueShift is how far, in degrees, a band's hue ±1 turns its colors.
	hueShift = 30
	// bandLumShift is how far a band's luminance ±1 moves its lightness of
	// the way to white or black.
	bandLumShift = 0.5
	// fullChroma is the chroma, largest channel minus smallest, from which
	// the color bands shift a color at full strength; below it, toward gray,
	// they shift it less in proportion.
	fullChroma = 0.25
	// clarityLongSide and clarityBlurRadius are the clarity mask's grid, in
	// cells on its long side, and the radius of each of its three box blurs:
	// a blur of about 0.9% of the photo's long side.
	clarityLongSide   = 512
	clarityBlurRadius = 4
)

// bandCenters are the hues, in degrees, the eight color bands are centered
// at, red to magenta, and red again at 360° to close the circle.
var bandCenters = [9]float64{0, 30, 60, 120, 180, 240, 270, 300, 360}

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
	// bands are the eight color bands, red to magenta; hsl is whether any
	// of them changes anything.
	bands [8]ColorBand
	hsl   bool
	// mask is nil when local contrast is 0, and clarity nil when clarity
	// is.
	mask, clarity *mask
	// detail is nil when noise reduction and sharpening are both 0, vignette
	// nil when its amount is, and grain nil when its amount is.
	detail   *detail
	vignette *vignette
	grain    *grain
	// w and h are the output's upright size.
	w, h int
	// sample is the source color for output pixel (x, y), premultiplied.
	sample func(x, y int) color.RGBA
}

// namedValue is a slider's value, its JSON name and its least value.
type namedValue struct {
	name  string
	value float64
	min   float64
}

// channelAdjustments are the level and the curve of one channel, or of the
// three together, and the channel's JSON name.
type channelAdjustments struct {
	name  string
	level *Level
	curve []CurvePoint
}

// namedBand is a color band and its JSON name.
type namedBand struct {
	name string
	band ColorBand
}

// monotoneCurve is a monotone cubic through points x, y with slope m at
// each.
type monotoneCurve struct {
	x, y, m []float64
}

// cspell:ignore unsharp
