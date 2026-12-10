package photoadjustutil

// cspell:ignore interpolant PCHIP Fritsch Butland's Pchip pchip

import (
	"errors"
	"fmt"
	"image"
	"image/color"
	"math"

	"github.com/autobutler-org/quark/pkg/util/photorenderutil"
)

// validate reports the first adjustment out of its range, or the first
// curve that is not one.
func (a Adjustments) validate() error {
	for _, s := range a.sliders() {
		if math.IsNaN(s.value) || s.value < -1 || s.value > 1 {
			return fmt.Errorf("%w: %s must be from -1 to 1", ErrInvalidAdjustments, s.name)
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

// sliders are the light and color sliders, each with its JSON name.
func (a Adjustments) sliders() []namedValue {
	return []namedValue{
		{"highlights", a.Highlights},
		{"shadows", a.Shadows},
		{"whites", a.Whites},
		{"blacks", a.Blacks},
		{"localContrast", a.LocalContrast},
		{"vibrance", a.Vibrance},
		{"tint", a.Tint},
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
func prepareFull(p *photorenderutil.Photo, adj Adjustments) photorenderutil.Output {
	w, h := p.Size()
	a := newAdjuster(p, adj, w, h, p.At)
	return photorenderutil.Output{Width: w, Height: h, Renderer: a}
}

// preparePreview is the photo adjusted at no more than side pixels on its
// long side. Each preview pixel is the average of the photo's pixels it
// covers.
func preparePreview(p *photorenderutil.Photo, adj Adjustments, side int) photorenderutil.Output {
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
	a := newAdjuster(p, adj, pw, ph, sample)
	return photorenderutil.Output{Width: pw, Height: ph, Renderer: a}
}

// boxAverage is the average of the photo's upright pixels in [x0, x1) ×
// [y0, y1), premultiplied.
func boxAverage(p *photorenderutil.Photo, x0, x1, y0, y1 int) color.RGBA {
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
// gives. The mask, when local contrast needs one, is built from the photo
// at its full size whatever the output's, so a preview reads the mask the
// save does.
func newAdjuster(p *photorenderutil.Photo, adj Adjustments, w, h int, sample func(x, y int) color.RGBA) *adjuster {
	a := &adjuster{adj: adj, curve: toneCurve(adj), channel: channelCurves(adj), w: w, h: h, sample: sample}
	if adj.LocalContrast != 0 {
		a.mask = buildMask(p)
	}
	return a
}

// Render fills dst with the adjusted pixels.
func (a *adjuster) Render(dst *image.RGBA) {
	for y := dst.Rect.Min.Y; y < dst.Rect.Max.Y; y++ {
		for x := dst.Rect.Min.X; x < dst.Rect.Max.X; x++ {
			m := 0.0
			if a.mask != nil {
				m = a.mask.at(x, y, a.w, a.h)
			}
			dst.SetRGBA(x, y, a.pixel(a.sample(x, y), m))
		}
	}
}

// pixel adjusts one premultiplied color whose surroundings' luminance is m.
// Transparent pixels pass through; a translucent one is adjusted as its
// color and keeps its alpha.
func (a *adjuster) pixel(c color.RGBA, m float64) color.RGBA {
	if c.A == 0 {
		return c
	}
	alpha := float64(c.A) / 255
	r, g, b := float64(c.R)/255/alpha, float64(c.G)/255/alpha, float64(c.B)/255/alpha
	r, g, b = a.apply(r, g, b, m)
	return color.RGBA{R: to8(r * alpha), G: to8(g * alpha), B: to8(b * alpha), A: c.A}
}

// apply is the adjustment of one color, its channels sRGB-encoded from 0 to
// 1, whose surroundings' luminance is m. The steps run in this order:
//
//  1. Tint scales red and blue by 1 + 0.1·tint and green by 1 − 0.1·tint.
//  2. The tone curve maps the luminance L to T(L), from blacks, shadows,
//     highlights and whites.
//  3. Local contrast adds 0.4·lc·(0.5 − m)·4·T(1 − T) to it.
//  4. The color is scaled by the new luminance over the old, which keeps
//     its hue, and each channel is held to 0 to 1.
//  5. Vibrance moves each channel away from the luminance by a factor of
//     1 + vibrance·(1 − s), s being the color's max minus min channel.
//  6. Levels, then curves, map each channel through its channel curve.
func (a *adjuster) apply(r, g, b, m float64) (float64, float64, float64) {
	adj := a.adj
	r, g, b = r*(1+tintShift*adj.Tint), g*(1-tintShift*adj.Tint), b*(1+tintShift*adj.Tint)

	l := clamp01(luma(r, g, b))
	t := lookup(a.curve, l)
	if adj.LocalContrast != 0 {
		t = clamp01(t + localShift*adj.LocalContrast*(0.5-m)*4*t*(1-t))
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
	return r, g, b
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
// maskLongSide cells on its long side, then blurs it with three box blurs
// of maskBlurRadius cells, each way, edges repeating.
func buildMask(p *photorenderutil.Photo) *mask {
	w, h := p.Size()
	long := max(w, h)
	cells := min(maskLongSide, long)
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
		boxBlur(m.v, tmp, mw, mh, 1, mw)
		boxBlur(tmp, m.v, mh, mw, mw, 1)
	}
	return m
}

// boxBlur blurs src into dst along one axis: lines of n cells, cell k of
// line j at j·lineStep + k·cellStep, each the mean of the cells within
// maskBlurRadius of it, the line's end cells repeating past its ends. Each
// cell of dst is at the same index as the src cell it blurs.
func boxBlur(src, dst []float64, n, lines, cellStep, lineStep int) {
	r := maskBlurRadius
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

// clamp01 holds v to 0 to 1.
func clamp01(v float64) float64 { return min(max(v, 0), 1) }

// to8 is v, from 0 to 1, as an 8-bit channel, rounded.
func to8(v float64) uint8 { return uint8(math.Round(clamp01(v) * 255)) }
