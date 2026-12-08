package photoadjustutil

import (
	"fmt"
	"image"
	"image/color"
	"math"

	"github.com/autobutler-org/quark/pkg/util/photorenderutil"
)

// validate reports the first adjustment that is not a number from -1 to 1.
func (a Adjustments) validate() error {
	for _, field := range []struct {
		name  string
		value float64
	}{
		{"highlights", a.Highlights},
		{"shadows", a.Shadows},
		{"whites", a.Whites},
		{"blacks", a.Blacks},
		{"localContrast", a.LocalContrast},
		{"vibrance", a.Vibrance},
		{"tint", a.Tint},
	} {
		if math.IsNaN(field.value) || field.value < -1 || field.value > 1 {
			return fmt.Errorf("%w: %s must be from -1 to 1", ErrInvalidAdjustments, field.name)
		}
	}
	return nil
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
	a := &adjuster{adj: adj, curve: toneCurve(adj), w: w, h: h, sample: sample}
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
	return r, g, b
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
