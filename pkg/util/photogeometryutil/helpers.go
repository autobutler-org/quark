package photogeometryutil

import (
	"image"
	"image/color"
	"math"

	"github.com/autobutler-org/quark/pkg/util/photorenderutil"
)

// newMapper fixes g to a photo of upright size w × h.
func newMapper(g Geometry, w, h float64) *mapper {
	m := &mapper{
		w: w, h: h, r: math.Hypot(w, h) / 2,
		k:    -maxDistortion * g.Distortion,
		kv:   -maxVignette * g.Vignette,
		crop: 1,
	}
	quad := g.Corners
	if len(quad) != 4 {
		quad = keystoneQuad(g.Vertical, g.Horizontal)
	}
	a, b := w/2/m.r, h/2/m.r
	frame := [4][2]float64{{-a, -b}, {a, -b}, {a, b}, {-a, b}}
	var to [4][2]float64
	for i, p := range quad {
		to[i] = [2]float64{(p.X*w - w/2) / m.r, (p.Y*h - h/2) / m.r}
	}
	m.homography = solveHomography(frame, to)
	if g.CropToClean {
		m.crop = m.cleanCrop()
	}
	return m
}

// keystoneQuad is the part of the photo, as four corners, that the keystone
// sliders stretch to fill the frame. Each slider draws one edge in toward
// the middle, so the result never reaches outside the photo.
func keystoneQuad(vertical, horizontal float64) []Point {
	q := []Point{{0, 0}, {1, 0}, {1, 1}, {0, 1}}
	pull := func(i int, alongX bool, t float64) {
		if alongX {
			q[i].X = 0.5 + (q[i].X-0.5)*(1-t)
		} else {
			q[i].Y = 0.5 + (q[i].Y-0.5)*(1-t)
		}
	}
	if t := maxKeystone * math.Abs(vertical); vertical > 0 {
		pull(0, true, t)
		pull(1, true, t)
	} else if vertical < 0 {
		pull(2, true, t)
		pull(3, true, t)
	}
	if t := maxKeystone * math.Abs(horizontal); horizontal > 0 {
		pull(1, false, t)
		pull(2, false, t)
	} else if horizontal < 0 {
		pull(0, false, t)
		pull(3, false, t)
	}
	return q
}

// solveHomography finds the projective transform taking each from[i] to
// to[i], by Gaussian elimination on the eight equations the four pairs give.
func solveHomography(from, to [4][2]float64) [9]float64 {
	var a [8][9]float64
	for i := range 4 {
		x, y, u, v := from[i][0], from[i][1], to[i][0], to[i][1]
		a[2*i] = [9]float64{x, y, 1, 0, 0, 0, -x * u, -y * u, u}
		a[2*i+1] = [9]float64{0, 0, 0, x, y, 1, -x * v, -y * v, v}
	}
	for col := range 8 {
		pivot := col
		for row := col + 1; row < 8; row++ {
			if math.Abs(a[row][col]) > math.Abs(a[pivot][col]) {
				pivot = row
			}
		}
		a[col], a[pivot] = a[pivot], a[col]
		if a[col][col] == 0 {
			// Validate refuses a degenerate shape; this keeps a bad one
			// from dividing by zero.
			return [9]float64{1, 0, 0, 0, 1, 0, 0, 0, 1}
		}
		for row := range 8 {
			if row == col {
				continue
			}
			f := a[row][col] / a[col][col]
			for k := col; k < 9; k++ {
				a[row][k] -= f * a[col][k]
			}
		}
	}
	var hm [9]float64
	for i := range 8 {
		hm[i] = a[i][8] / a[i][i]
	}
	hm[8] = 1
	return hm
}

// source maps a point of the uncropped corrected frame, in upright pixels,
// to the upright source pixel it is drawn from, and the gain that corrects
// that pixel's vignetting.
func (m *mapper) source(fx, fy float64) (sx, sy, gain float64) {
	x, y := (fx-m.w/2)/m.r, (fy-m.h/2)/m.r
	hm := &m.homography
	d := hm[6]*x + hm[7]*y + hm[8]
	if math.IsNaN(d) || math.Abs(d) < minHomographyDenominator {
		return -m.w - 1, -m.h - 1, 0
	}
	qx, qy := (hm[0]*x+hm[1]*y+hm[2])/d, (hm[3]*x+hm[4]*y+hm[5])/d
	f := 1 - m.k + m.k*(qx*qx+qy*qy)
	px, py := qx*f, qy*f
	gain = 1 / (1 + m.kv*(px*px+py*py))
	return m.w/2 + px*m.r, m.h/2 + py*m.r, gain
}

// sourceFraction is source in fractions of the photo's width and height,
// which is how the test vectors shared with the Flutter preview are written.
func (m *mapper) sourceFraction(fx, fy float64) (sx, sy, gain float64) {
	sx, sy, gain = m.source(fx*m.w, fy*m.h)
	return sx / m.w, sy / m.h, gain
}

// frame maps a point of the output, in upright pixels of an output w × h,
// to the uncropped frame.
func (m *mapper) frame(ox, oy float64, w, h int) (float64, float64) {
	return m.w/2 + (ox-float64(w)/2)*m.crop*m.w/float64(w),
		m.h/2 + (oy-float64(h)/2)*m.crop*m.h/float64(h)
}

// inside reports whether a frame point draws from inside the photo.
func (m *mapper) inside(fx, fy float64) bool {
	sx, sy, _ := m.source(fx, fy)
	const eps = 1e-6
	return sx >= -eps*m.w && sx <= m.w*(1+eps) && sy >= -eps*m.h && sy <= m.h*(1+eps)
}

// cleanCrop finds the largest centered crop, in the photo's proportions,
// whose every point draws from inside the photo. It checks the crop's edges:
// the corrections are smooth enough that an empty area always reaches one.
func (m *mapper) cleanCrop() float64 {
	clean := func(s float64) bool {
		hw, hh := m.w*s/2, m.h*s/2
		for i := 0; i <= cropEdgeSamples; i++ {
			t := -1 + 2*float64(i)/cropEdgeSamples
			cx, cy := m.w/2, m.h/2
			if !m.inside(cx+t*hw, cy-hh) || !m.inside(cx+t*hw, cy+hh) ||
				!m.inside(cx-hw, cy+t*hh) || !m.inside(cx+hw, cy+t*hh) {
				return false
			}
		}
		return true
	}
	if clean(1) {
		return 1
	}
	lo, hi := minCropScale, 1.0
	for range cropIterations {
		mid := (lo + hi) / 2
		if clean(mid) {
			lo = mid
		} else {
			hi = mid
		}
	}
	return lo
}

// convexQuad reports whether four points, in order, make a convex shape
// enclosing at least minCornerArea of the photo.
func convexQuad(q []Point) bool {
	sign, area := 0.0, 0.0
	for i := range 4 {
		a, b, c := q[i], q[(i+1)%4], q[(i+2)%4]
		cross := (b.X-a.X)*(c.Y-b.Y) - (b.Y-a.Y)*(c.X-b.X)
		if math.IsNaN(cross) || math.Abs(cross) < minCornerCross || (sign != 0 && (cross > 0) != (sign > 0)) {
			return false
		}
		sign = cross
		area += a.X*b.Y - b.X*a.Y
	}
	return math.Abs(area)/2 >= minCornerArea
}

// isFullFrame reports whether four corners are the photo's own, which
// changes nothing.
func isFullFrame(q []Point) bool {
	return len(q) == 4 && q[0] == Point{0, 0} && q[1] == Point{1, 0} && q[2] == Point{1, 1} && q[3] == Point{0, 1}
}

// previewSide is the long side a preview asked for at maxSide is drawn at.
func previewSide(maxSide int) int {
	if maxSide <= 0 {
		return DefaultPreviewSide
	}
	return min(maxSide, MaxPreviewSide)
}

// outputSize is the upright size of the corrected photo: the photo's own,
// less the clean crop.
func outputSize(p *photorenderutil.Photo, m *mapper) (int, int) {
	w, h := p.Size()
	return max(1, int(math.Round(float64(w)*m.crop))), max(1, int(math.Round(float64(h)*m.crop)))
}

// prepareFull is the photo corrected at its own size, less the clean crop,
// for a save.
func prepareFull(p *photorenderutil.Photo, g Geometry) photorenderutil.Output {
	w, h := p.Size()
	m := newMapper(g, float64(w), float64(h))
	ow, oh := outputSize(p, m)
	return photorenderutil.Output{Width: ow, Height: oh, Renderer: &warper{p: p, m: m, w: ow, h: oh, samples: 1}}
}

// preparePreview is the photo corrected at no more than side pixels on its
// long side. The mapping is the save's, on the full photo; each preview
// pixel averages a few samples of it, so a shrunk preview does not alias.
func preparePreview(p *photorenderutil.Photo, g Geometry, side int) photorenderutil.Output {
	w, h := p.Size()
	m := newMapper(g, float64(w), float64(h))
	ow, oh := outputSize(p, m)
	pw, ph := ow, oh
	if long := max(ow, oh); long > side {
		pw = max(1, int(math.Round(float64(ow)*float64(side)/float64(long))))
		ph = max(1, int(math.Round(float64(oh)*float64(side)/float64(long))))
	}
	samples := min(maxSamples, max(1, int(math.Ceil(float64(ow)/float64(pw)))))
	return photorenderutil.Output{Width: pw, Height: ph, Renderer: &warper{p: p, m: m, w: pw, h: ph, samples: samples}}
}

// Render fills dst, in the output's upright coordinates, with the corrected
// photo.
func (wp *warper) Render(dst *image.RGBA) {
	n := float64(wp.samples)
	weight := 1 / (n * n)
	for y := dst.Rect.Min.Y; y < dst.Rect.Max.Y; y++ {
		for x := dst.Rect.Min.X; x < dst.Rect.Max.X; x++ {
			var c [4]float64
			for j := range wp.samples {
				for i := range wp.samples {
					ox, oy := float64(x)+(float64(i)+0.5)/n, float64(y)+(float64(j)+0.5)/n
					fx, fy := wp.m.frame(ox, oy, wp.w, wp.h)
					ux, uy, gain := wp.m.source(fx, fy)
					s := wp.sample(ux, uy, gain)
					c[0] += s[0] * weight
					c[1] += s[1] * weight
					c[2] += s[2] * weight
					c[3] += s[3] * weight
				}
			}
			a := min(math.Round(c[3]), 255)
			channel := func(v float64) uint8 { return uint8(min(math.Round(v), a)) }
			dst.SetRGBA(x, y, color.RGBA{R: channel(c[0]), G: channel(c[1]), B: channel(c[2]), A: uint8(a)})
		}
	}
}

// sample reads the upright photo at a point bilinearly, premultiplied, and
// scales its color by gain. A point outside the photo is transparent, which
// a JPEG writes as black.
func (wp *warper) sample(x, y, gain float64) [4]float64 {
	w, h := wp.p.Size()
	if !(x >= 0 && y >= 0 && x <= float64(w) && y <= float64(h)) || math.IsNaN(gain) || math.IsInf(gain, 0) {
		return [4]float64{}
	}
	px := min(max(x-0.5, 0), float64(w-1))
	py := min(max(y-0.5, 0), float64(h-1))
	x0, y0 := int(px), int(py)
	x1, y1 := min(x0+1, w-1), min(y0+1, h-1)
	tx, ty := px-float64(x0), py-float64(y0)
	var c [4]float64
	for _, q := range [4]struct {
		x, y int
		w    float64
	}{
		{x0, y0, (1 - tx) * (1 - ty)}, {x1, y0, tx * (1 - ty)},
		{x0, y1, (1 - tx) * ty}, {x1, y1, tx * ty},
	} {
		if q.w == 0 {
			continue
		}
		v := wp.p.At(q.x, q.y)
		c[0] += float64(v.R) * q.w
		c[1] += float64(v.G) * q.w
		c[2] += float64(v.B) * q.w
		c[3] += float64(v.A) * q.w
	}
	return [4]float64{c[0] * gain, c[1] * gain, c[2] * gain, c[3]}
}
