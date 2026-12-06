package photoretouchutil

import (
	"errors"
	"fmt"
	"image"
	"math"

	"github.com/autobutler-org/quark/pkg/util/photorenderutil"
)

// validate reports whether a region can be rendered.
func (region Region) validate() error {
	switch region.Effect {
	case EffectBlur, EffectPixelate:
	default:
		return fmt.Errorf("effect must be %s or %s", EffectBlur, EffectPixelate)
	}
	switch region.Shape {
	case ShapeRectangle, ShapeEllipse:
		if len(region.Points) != 2 {
			return fmt.Errorf("a %s takes two points", region.Shape)
		}
	case ShapeFreehand:
		if len(region.Points) < 3 || len(region.Points) > MaxPoints {
			return fmt.Errorf("a freehand shape takes 3 to %d points", MaxPoints)
		}
	default:
		return fmt.Errorf("shape must be %s, %s or %s", ShapeRectangle, ShapeEllipse, ShapeFreehand)
	}
	if math.IsNaN(region.Strength) || region.Strength < 0 || region.Strength > 1 {
		return errors.New("strength must be between 0 and 1")
	}
	for _, p := range region.Points {
		if math.IsNaN(p.X) || math.IsNaN(p.Y) || p.X < 0 || p.X > 1 || p.Y < 0 || p.Y > 1 {
			return errors.New("points must lie inside the photo")
		}
	}
	return nil
}

// prepare fixes the edit to the photo's size.
func prepare(photo *photorenderutil.Photo, r Retouch) photorenderutil.Output {
	w, h := photo.Size()
	rt := &retoucher{photo: photo, w: w, h: h}
	widest := 0
	for _, region := range r.Regions {
		if o, ok := newOp(region, w, h); ok {
			rt.ops = append(rt.ops, o)
			widest = max(widest, o.halo)
		}
	}
	return photorenderutil.Output{
		Width: w, Height: h,
		BandRows: min(max(photorenderutil.DefaultBandRows, 2*widest), maxBandRows),
		Renderer: rt,
	}
}

// newOp fixes a region to a w × h photo. A region that covers no pixel's
// center is no op.
func newOp(region Region, w, h int) (op, bool) {
	xs, ys := make([]float64, len(region.Points)), make([]float64, len(region.Points))
	minX, minY, maxX, maxY := math.Inf(1), math.Inf(1), math.Inf(-1), math.Inf(-1)
	for i, p := range region.Points {
		xs[i], ys[i] = p.X*float64(w), p.Y*float64(h)
		minX, maxX = math.Min(minX, xs[i]), math.Max(maxX, xs[i])
		minY, maxY = math.Min(minY, ys[i]), math.Max(maxY, ys[i])
	}
	bounds := image.Rect(
		int(math.Floor(minX)), int(math.Floor(minY)),
		int(math.Ceil(maxX)), int(math.Ceil(maxY)),
	).Intersect(image.Rect(0, 0, w, h))
	if bounds.Empty() {
		return op{}, false
	}
	o := op{bounds: bounds, inside: insideFunc(region.Shape, xs, ys, minX, minY, maxX, maxY)}
	longSide := max(w, h)
	switch region.Effect {
	case EffectBlur:
		radii := boxRadii(BlurSigma(longSide, bounds.Dx(), bounds.Dy(), region.Strength))
		for _, r := range radii {
			o.halo += r
		}
		o.apply = func(buf *image.RGBA, target image.Rectangle, scratch *[]byte) {
			blur(buf, target, o.halo, radii, o.inside, w, h, scratch)
		}
	case EffectPixelate:
		block := BlockSize(longSide, bounds.Dx(), bounds.Dy(), region.Strength)
		o.halo = block - 1
		o.apply = func(buf *image.RGBA, target image.Rectangle, _ *[]byte) {
			pixelate(buf, target, block, o.inside, w, h)
		}
	}
	return o, true
}

// insideFunc tests a pixel's center against a shape whose points, in
// pixels, are xs and ys, with the bounding box given.
func insideFunc(shape Shape, xs, ys []float64, minX, minY, maxX, maxY float64) func(x, y int) bool {
	switch shape {
	case ShapeRectangle:
		return func(x, y int) bool {
			px, py := float64(x)+0.5, float64(y)+0.5
			return px >= minX && px < maxX && py >= minY && py < maxY
		}
	case ShapeEllipse:
		cx, cy := (minX+maxX)/2, (minY+maxY)/2
		rx, ry := (maxX-minX)/2, (maxY-minY)/2
		return func(x, y int) bool {
			if rx <= 0 || ry <= 0 {
				return false
			}
			dx, dy := (float64(x)+0.5-cx)/rx, (float64(y)+0.5-cy)/ry
			return dx*dx+dy*dy <= 1
		}
	}
	return func(x, y int) bool {
		px, py := float64(x)+0.5, float64(y)+0.5
		in := false
		for i, j := 0, len(xs)-1; i < len(xs); j, i = i, i+1 {
			if (ys[i] > py) != (ys[j] > py) && px < (xs[j]-xs[i])*(py-ys[i])/(ys[j]-ys[i])+xs[i] {
				in = !in
			}
		}
		return in
	}
}

// boxRadii are the radii of the blurPasses box blurs that together
// approximate a Gaussian blur of standard deviation sigma.
// https://www.peterkovesi.com/papers/FastGaussianSmoothing.pdf
func boxRadii(sigma float64) []int {
	const n = blurPasses
	ideal := math.Sqrt(12*sigma*sigma/n + 1)
	wl := int(math.Floor(ideal))
	if wl%2 == 0 {
		wl--
	}
	wl = max(wl, 1)
	wu := wl + 2
	m := int(math.Round((12*sigma*sigma - n*float64(wl*wl) - 4*n*float64(wl) - 3*n) / (-4*float64(wl) - 4)))
	radii := make([]int, n)
	for i := range radii {
		size := wu
		if i < m {
			size = wl
		}
		radii[i] = (size - 1) / 2
	}
	return radii
}

// Render fills dst with the retouched photo. Each region that reaches dst,
// directly or through the ones after it, is applied in order to a buffer
// holding dst and the margin those regions read around it.
func (rt *retoucher) Render(dst *image.RGBA) {
	photoRect := image.Rect(0, 0, rt.w, rt.h)
	targets := make([]image.Rectangle, len(rt.ops))
	need := dst.Rect
	for k := len(rt.ops) - 1; k >= 0; k-- {
		o := rt.ops[k]
		targets[k] = o.bounds.Intersect(need)
		if !targets[k].Empty() {
			need = need.Union(targets[k].Inset(-o.halo)).Intersect(photoRect)
		}
	}
	buf := rgbaIn(need, &rt.buf)
	for y := need.Min.Y; y < need.Max.Y; y++ {
		for x := need.Min.X; x < need.Max.X; x++ {
			buf.SetRGBA(x, y, rt.photo.At(x, y))
		}
	}
	for k, o := range rt.ops {
		if !targets[k].Empty() {
			o.apply(buf, targets[k], &rt.scratch)
		}
	}
	for y := dst.Rect.Min.Y; y < dst.Rect.Max.Y; y++ {
		copy(dst.Pix[dst.PixOffset(dst.Rect.Min.X, y):dst.PixOffset(dst.Rect.Max.X-1, y)+4],
			buf.Pix[buf.PixOffset(dst.Rect.Min.X, y):buf.PixOffset(dst.Rect.Max.X-1, y)+4])
	}
}

// rgbaIn is an RGBA image of rect on the bytes in *pix, grown as needed.
func rgbaIn(rect image.Rectangle, pix *[]byte) *image.RGBA {
	n := 4 * rect.Dx() * rect.Dy()
	if cap(*pix) < n {
		*pix = make([]byte, n)
	}
	return &image.RGBA{Pix: (*pix)[:n], Stride: 4 * rect.Dx(), Rect: rect}
}

// blur sets the pixels of target inside the region to the region's
// Gaussian blur: a horizontal and then a vertical box blur for each radius,
// over target and the margin they read, with the photo's edge repeated
// beyond it. buf holds that margin; scratch is reused for the blur.
func blur(buf *image.RGBA, target image.Rectangle, halo int, radii []int, inside func(x, y int) bool, w, h int, scratch *[]byte) {
	area := target.Inset(-halo).Intersect(image.Rect(0, 0, w, h))
	tmp := rgbaIn(area, scratch)
	for y := area.Min.Y; y < area.Max.Y; y++ {
		copy(tmp.Pix[tmp.PixOffset(area.Min.X, y):tmp.PixOffset(area.Max.X-1, y)+4],
			buf.Pix[buf.PixOffset(area.Min.X, y):buf.PixOffset(area.Max.X-1, y)+4])
	}
	line := make([]byte, 4*max(area.Dx(), area.Dy()))
	for _, r := range radii {
		for y := area.Min.Y; y < area.Max.Y; y++ {
			boxPass(tmp.Pix[tmp.PixOffset(area.Min.X, y):], 4, area.Dx(), r, line)
		}
		for x := area.Min.X; x < area.Max.X; x++ {
			boxPass(tmp.Pix[tmp.PixOffset(x, area.Min.Y):], tmp.Stride, area.Dy(), r, line)
		}
	}
	for y := target.Min.Y; y < target.Max.Y; y++ {
		for x := target.Min.X; x < target.Max.X; x++ {
			if inside(x, y) {
				buf.SetRGBA(x, y, tmp.RGBAAt(x, y))
			}
		}
	}
}

// boxPass box-blurs, in place, the n pixels of pix that lie step bytes
// apart, with radius r, repeating the end pixels beyond the ends. Each
// output is the rounded mean of the 2r + 1 pixels around it. line is
// scratch of at least 4n bytes.
func boxPass(pix []byte, step, n, r int, line []byte) {
	for i := range n {
		copy(line[4*i:4*i+4], pix[i*step:i*step+4])
	}
	size := 2*r + 1
	at := func(i, c int) int { return int(line[4*min(max(i, 0), n-1)+c]) }
	for c := range 4 {
		acc := 0
		for k := -r; k <= r; k++ {
			acc += at(k, c)
		}
		for i := range n {
			pix[i*step+c] = byte((acc + r) / size)
			acc += at(i+r+1, c) - at(i-r, c)
		}
	}
}

// pixelate sets the pixels of target inside the region to the mean of the
// block they fall in. Blocks are block × block squares on a grid from the
// photo's top-left corner, cut off at its edges. buf holds every block that
// reaches target whole.
func pixelate(buf *image.RGBA, target image.Rectangle, block int, inside func(x, y int) bool, w, h int) {
	photoRect := image.Rect(0, 0, w, h)
	for cy := target.Min.Y / block * block; cy < target.Max.Y; cy += block {
		for cx := target.Min.X / block * block; cx < target.Max.X; cx += block {
			cell := image.Rect(cx, cy, cx+block, cy+block).Intersect(photoRect)
			var sum [4]int
			for y := cell.Min.Y; y < cell.Max.Y; y++ {
				for x := cell.Min.X; x < cell.Max.X; x++ {
					p := buf.Pix[buf.PixOffset(x, y):]
					sum[0] += int(p[0])
					sum[1] += int(p[1])
					sum[2] += int(p[2])
					sum[3] += int(p[3])
				}
			}
			n := cell.Dx() * cell.Dy()
			var mean [4]byte
			for c := range 4 {
				mean[c] = byte((sum[c] + n/2) / n)
			}
			paint := cell.Intersect(target)
			for y := paint.Min.Y; y < paint.Max.Y; y++ {
				for x := paint.Min.X; x < paint.Max.X; x++ {
					if inside(x, y) {
						copy(buf.Pix[buf.PixOffset(x, y):], mean[:])
					}
				}
			}
		}
	}
}

// cspell:ignore photorenderutil photoretouchutil
