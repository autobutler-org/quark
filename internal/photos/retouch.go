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
	"io"
	"math"
	"net/http"
)

// validate reports whether a region can be rendered.
func (region Region) validate() error {
	switch region.Effect {
	case EffectBlur, EffectPixelate:
	case EffectRedEye:
		if region.Shape != ShapeEllipse {
			return fmt.Errorf("%s takes an %s", EffectRedEye, ShapeEllipse)
		}
	case EffectClone, EffectHeal:
		if region.Shape != ShapeStroke {
			return fmt.Errorf("%s takes a %s", region.Effect, ShapeStroke)
		}
		if err := region.validateBrush(); err != nil {
			return err
		}
	default:
		return fmt.Errorf("effect must be %s, %s, %s, %s or %s", EffectBlur, EffectPixelate, EffectRedEye, EffectClone, EffectHeal)
	}
	if !region.Effect.paints() && (region.Brush != nil || region.Offset != nil) {
		return fmt.Errorf("only %s and %s take a brush and an offset", EffectClone, EffectHeal)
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
	case ShapeStroke:
		if !region.Effect.paints() {
			return fmt.Errorf("only %s and %s take a %s", EffectClone, EffectHeal, ShapeStroke)
		}
		if len(region.Points) < 1 || len(region.Points) > MaxPoints {
			return fmt.Errorf("a stroke takes 1 to %d points", MaxPoints)
		}
	default:
		return fmt.Errorf("shape must be %s, %s, %s or %s", ShapeRectangle, ShapeEllipse, ShapeFreehand, ShapeStroke)
	}
	if !between(region.Strength, 0, 1) {
		return errors.New("strength must be between 0 and 1")
	}
	for _, p := range region.Points {
		if !between(p.X, 0, 1) || !between(p.Y, 0, 1) {
			return errors.New("points must lie inside the photo")
		}
	}
	return nil
}

// paints reports whether the effect paints a stroke with a brush, copying
// from an offset: a clone or a heal.
func (e Effect) paints() bool {
	return e == EffectClone || e == EffectHeal
}

// validateBrush reports whether a clone's or a heal's brush and offset can be
// rendered.
func (region Region) validateBrush() error {
	b, off := region.Brush, region.Offset
	if b == nil || off == nil {
		return fmt.Errorf("a %s takes a brush and an offset", region.Effect)
	}
	if math.IsNaN(b.Size) || b.Size <= 0 || b.Size > MaxBrushSize {
		return fmt.Errorf("brush size must be above 0 and at most %v", MaxBrushSize)
	}
	if !between(b.Hardness, 0, 1) || !between(b.Opacity, 0, 1) {
		return errors.New("brush hardness and opacity must be between 0 and 1")
	}
	if !between(off.X, -1, 1) || !between(off.Y, -1, 1) {
		return errors.New("the offset must be between -1 and 1 each way")
	}
	return nil
}

// between reports whether v is a number from lo to hi.
func between(v, lo, hi float64) bool {
	return !math.IsNaN(v) && v >= lo && v <= hi
}

// prepare fixes the edit to the photo's size.
func prepare(ctx context.Context, photo *LoadedPhoto, r Retouch) Output {
	w, h := photo.Size()
	photoRect := image.Rect(0, 0, w, h)
	rt := &retoucher{ctx: ctx, photo: photo, w: w, h: h}
	widest := 0
	for _, region := range r.Regions {
		if o, ok := newOp(region, w, h, rt, len(rt.ops)); ok {
			rt.ops = append(rt.ops, o)
			widest = max(widest, o.halo)
			rt.dirty = rt.dirty.Union(o.bounds)
			rt.fullNeed = rt.fullNeed.
				Union(o.bounds.Inset(-o.halo).Intersect(photoRect)).
				Union(o.sourceArea).
				Union(o.ringArea).
				Union(o.ringSourceArea)
		}
	}
	rt.hasOverlap = opsOverlap(rt.ops, photoRect)
	rt.sources = make([]*image.RGBA, len(rt.ops))
	return Output{
		Width: w, Height: h,
		BandRows: min(max(DefaultBandRows, 2*widest), maxBandRows),
		Renderer: rt,
	}
}

// opsOverlap reports whether any later op's halo, clone source, or heal rings
// reach into an earlier op's bounds, which causes dependencies to chain across
// bands.
func opsOverlap(ops []op, photoRect image.Rectangle) bool {
	for i := range ops {
		for j := i + 1; j < len(ops); j++ {
			if ops[j].bounds.Inset(-ops[j].halo).Intersect(photoRect).Overlaps(ops[i].bounds) {
				return true
			}
			if ops[j].sourceArea.Overlaps(ops[i].bounds) {
				return true
			}
			if ops[j].ringArea.Overlaps(ops[i].bounds) || ops[j].ringSourceArea.Overlaps(ops[i].bounds) {
				return true
			}
		}
	}
	return false
}

// newOp fixes a region to a w × h photo as op k of rt. A region that covers
// no pixel's center is no op. A clone or a heal reads the photo as the ops
// before it leave it through rt; any other region does not use rt.
func newOp(region Region, w, h int, rt *retoucher, k int) (op, bool) {
	xs, ys := make([]float64, len(region.Points)), make([]float64, len(region.Points))
	minX, minY, maxX, maxY := math.Inf(1), math.Inf(1), math.Inf(-1), math.Inf(-1)
	for i, p := range region.Points {
		xs[i], ys[i] = p.X*float64(w), p.Y*float64(h)
		minX, maxX = math.Min(minX, xs[i]), math.Max(maxX, xs[i])
		minY, maxY = math.Min(minY, ys[i]), math.Max(maxY, ys[i])
	}
	longSide := max(w, h)
	var s stroke
	if region.Effect.paints() {
		s = newStroke(xs, ys, region.Brush, longSide)
		minX, minY, maxX, maxY = minX-s.radius, minY-s.radius, maxX+s.radius, maxY+s.radius
	}
	photoRect := image.Rect(0, 0, w, h)
	bounds := image.Rect(
		int(math.Floor(minX)), int(math.Floor(minY)),
		int(math.Ceil(maxX)), int(math.Ceil(maxY)),
	).Intersect(photoRect)
	if bounds.Empty() {
		return op{}, false
	}
	o := op{bounds: bounds}
	switch region.Effect {
	case EffectBlur:
		radii := boxRadii(BlurSigma(longSide, bounds.Dx(), bounds.Dy(), region.Strength))
		for _, r := range radii {
			o.halo += r
		}
		o.apply = func(ctx context.Context, buf *image.RGBA, target image.Rectangle, scratch *[]byte) {
			blur(ctx, buf, target, o.halo, radii, o.inside, scratch)
		}
	case EffectPixelate:
		block := BlockSize(longSide, bounds.Dx(), bounds.Dy(), region.Strength)
		o.halo = block - 1
		o.apply = func(ctx context.Context, buf *image.RGBA, target image.Rectangle, _ *[]byte) {
			pixelate(ctx, buf, target, block, o.inside)
		}
	case EffectRedEye:
		o.apply = func(ctx context.Context, buf *image.RGBA, target image.Rectangle, _ *[]byte) {
			redEye(ctx, buf, target, o.inside)
		}
	case EffectClone, EffectHeal:
		o.offset = image.Pt(
			int(math.Round(region.Offset.X*float64(w))),
			int(math.Round(region.Offset.Y*float64(h))),
		)
		o.sourceArea = o.bounds.Add(o.offset).Intersect(photoRect)
		o.inside = func(x, y int) bool { return s.weight(float64(x)+0.5, float64(y)+0.5) > 0 }
		// shift stays zero for a clone. A heal works it out once, from the
		// whole ring, so every band adds the same.
		var shift [3]int
		var shifted bool
		if region.Effect == EffectHeal {
			_, outer := s.ring()
			o.ringArea = outer.reach(0, len(outer.xs)-1).Intersect(photoRect).Intersect(photoRect.Sub(o.offset))
			o.ringSourceArea = o.ringArea.Add(o.offset).Intersect(photoRect)
			o.prime = func() bool {
				if shifted {
					return true
				}
				var ok bool
				shift, ok = rt.healShift(k, s, o.offset, o.ringArea, nil)
				if ok {
					shifted = true
				}
				return ok
			}
		}
		o.apply = func(ctx context.Context, buf *image.RGBA, target image.Rectangle, scratch *[]byte) {
			srcArea := target.Add(o.offset).Intersect(photoRect)
			if srcArea.Empty() {
				return
			}
			if region.Effect == EffectHeal && !shifted {
				var ok bool
				if rt.ringsValidIn(k, buf, o.ringArea, o.ringSourceArea) {
					shift, ok = rt.healShift(k, s, o.offset, o.ringArea, buf)
				} else {
					shift, ok = rt.healShift(k, s, o.offset, o.ringArea, nil)
				}
				if !ok {
					return
				}
				shifted = true
			}
			src, photo, ok := rt.cloneSource(k, buf, target, srcArea, scratch)
			if ok {
				clone(ctx, buf, target, src, photo, photoRect, o.offset, s, shift)
			}
		}
		return o, true
	}
	o.inside = insideFunc(region.Shape, xs, ys, minX, minY, maxX, maxY)
	return o, true
}

// newStroke fixes a clone's path, in pixels, and brush to a photo whose long
// side is longSide pixels.
func newStroke(xs, ys []float64, b *Brush, longSide int) stroke {
	radius := b.Size * float64(longSide) / 2
	return stroke{xs: xs, ys: ys, radius: radius, core: b.Hardness * radius, opacity: b.Opacity}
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
// holding dst and the margin those regions read around it. When overlapping
// regions chain across bands and their combined area fits within
// maxWorkingPixels, that area is rendered once and reused for subsequent
// bands; otherwise the working window around dst is capped to
// maxWorkingPixels.
func (rt *retoucher) Render(dst *image.RGBA) {
	if rt.canceled() {
		return
	}
	if !dst.Rect.Overlaps(rt.dirty) {
		rt.copyPhoto(dst)
		return
	}
	if rt.cached != nil {
		rt.copyFromCached(dst)
		return
	}
	photoRect := image.Rect(0, 0, rt.w, rt.h)
	if rt.hasOverlap && dst.Rect != photoRect && pixelCount(rt.fullNeed) <= maxWorkingPixels {
		buf := rgbaIn(rt.fullNeed, &rt.buf)
		if !rt.fillPhoto(buf, rt.fullNeed) {
			return
		}
		rt.validRect = rt.fullNeed
		for _, o := range rt.ops {
			if rt.canceled() {
				rt.validRect = image.Rectangle{}
				return
			}
			o.apply(rt.ctx, buf, o.bounds, &rt.scratch)
		}
		rt.validRect = image.Rectangle{}
		if rt.canceled() {
			return
		}
		rt.scratch = nil
		rt.sources = nil
		rt.cached = buf
		rt.copyFromCached(dst)
		return
	}
	if dst.Rect != photoRect && !rt.primed {
		for _, o := range rt.ops {
			if o.prime != nil && !o.prime() {
				return
			}
		}
		rt.primed = true
	}
	buf := rt.renderArea(dst.Rect, len(rt.ops), &rt.buf)
	if buf == nil {
		return
	}
	for y := dst.Rect.Min.Y; y < dst.Rect.Max.Y; y++ {
		copy(dst.Pix[dst.PixOffset(dst.Rect.Min.X, y):dst.PixOffset(dst.Rect.Max.X-1, y)+4],
			buf.Pix[buf.PixOffset(dst.Rect.Min.X, y):buf.PixOffset(dst.Rect.Max.X-1, y)+4])
	}
}

// renderArea renders area with the first n ops applied, on the bytes in
// *pix, and returns it, or nil when canceled. Each op that reaches area,
// directly or through the ones after it, is applied in order to a buffer
// holding area and the margin those ops read around it, capped to
// maxWorkingPixels.
func (rt *retoucher) renderArea(area image.Rectangle, n int, pix *[]byte) *image.RGBA {
	capRect := clampRect(area, image.Rect(0, 0, rt.w, rt.h), maxWorkingPixels)
	targets := make([]image.Rectangle, n)
	needBefore := make([]image.Rectangle, n)
	need := area
	for k := n - 1; k >= 0; k-- {
		needBefore[k] = need
		o := rt.ops[k]
		targets[k] = o.bounds.Intersect(need)
		if !targets[k].Empty() {
			need = need.Union(targets[k].Inset(-o.halo)).Intersect(capRect)
		}
	}
	buf := rgbaIn(need, pix)
	if !rt.fillPhoto(buf, need) {
		return nil
	}
	prevValid := rt.validRect
	defer func() { rt.validRect = prevValid }()
	for k, o := range rt.ops[:n] {
		if rt.canceled() {
			return nil
		}
		if !targets[k].Empty() {
			rt.validRect = needBefore[k]
			o.apply(rt.ctx, buf, targets[k], &rt.scratch)
		}
	}
	if rt.canceled() {
		return nil
	}
	return buf
}

// cloneSource returns an RGBA image covering srcArea as ops 0..k-1 leave it,
// or the raw photo when no earlier op applies (or recursion depth is capped).
// ok is false when canceled. When buf already holds valid 0..k-1 pixels over
// srcArea, it reads buf directly (copying a snapshot into scratch if target
// overlaps srcArea so self-overlapping strokes do not smear).
func (rt *retoucher) cloneSource(k int, buf *image.RGBA, target, srcArea image.Rectangle, scratch *[]byte) (*image.RGBA, *LoadedPhoto, bool) {
	if srcArea.In(buf.Rect) && (srcArea.In(rt.validRect) || !rt.priorOverlaps(k, srcArea)) {
		if !target.Overlaps(srcArea) {
			return buf, nil, true
		}
		snap := rgbaIn(srcArea, scratch)
		for y := srcArea.Min.Y; y < srcArea.Max.Y; y++ {
			copy(snap.Pix[snap.PixOffset(srcArea.Min.X, y):snap.PixOffset(srcArea.Max.X-1, y)+4],
				buf.Pix[buf.PixOffset(srcArea.Min.X, y):buf.PixOffset(srcArea.Max.X-1, y)+4])
		}
		return snap, nil, true
	}
	return rt.source(k, srcArea)
}

func (rt *retoucher) priorOverlaps(k int, area image.Rectangle) bool {
	for i := range k {
		if rt.ops[i].bounds.Overlaps(area) {
			return true
		}
	}
	return false
}

// source is the photo over area, which lies within it, as the ops before op
// k leave it: what clone k copies from. The first call renders the clone's
// whole source area and keeps it, when it fits maxSourcePixels, so later
// bands reuse it; otherwise each call renders only area into a reusable
// buffer. Recursion is bounded to depth 1 so chains of uncached overlapping
// clones stay bounded in CPU and memory. ok is false when canceled.
func (rt *retoucher) source(k int, area image.Rectangle) (*image.RGBA, *LoadedPhoto, bool) {
	if rt.canceled() {
		return nil, nil, false
	}
	if k < len(rt.sources) {
		if kept := rt.sources[k]; kept != nil && area.In(kept.Rect) {
			return kept, nil, true
		}
	}
	if !rt.priorOverlaps(k, area) {
		return nil, rt.photo, true
	}
	if rt.sourceDepth > 0 {
		rt.sourceTruncated = true
		return nil, rt.photo, true
	}
	rt.sourceDepth++
	rt.sourceTruncated = false
	defer func() {
		rt.sourceDepth--
		rt.sourceTruncated = false
	}()
	whole := rt.ops[k].sourceArea
	if pixelCount(whole) <= maxWorkingPixels && rt.sourcePixels+pixelCount(whole) <= maxSourcePixels {
		var pix []byte
		img := rt.renderArea(whole, k, &pix)
		if img == nil {
			return nil, nil, false
		}
		if !rt.sourceTruncated && rt.sourcePixels+pixelCount(img.Rect) <= maxSourcePixels {
			rt.sources[k] = img
			rt.sourcePixels += pixelCount(img.Rect)
		}
		return img, nil, true
	}
	img := rt.renderArea(area, k, &rt.srcBuf)
	if img == nil {
		return nil, nil, false
	}
	return img, nil, true
}

// ringsValidIn reports whether buf already holds exact ops 0..k-1 over both a
// heal's ring and its shifted ring.
func (rt *retoucher) ringsValidIn(k int, buf *image.RGBA, ringArea, ringSourceArea image.Rectangle) bool {
	valid := func(area image.Rectangle) bool {
		return area.In(buf.Rect) && (area.In(rt.validRect) || !rt.priorOverlaps(k, area))
	}
	return valid(ringArea) && valid(ringSourceArea)
}

// healShift is what heal k adds to each channel it copies: the mean color of
// the ring around its stroke s less the mean of the same ring offset away,
// over the ring pixels that have both inside the photo, as the ops before k
// leave them. When direct is non-nil, both ring sides are read from direct
// (which already holds exact ops 0..k-1 over area and area+offset); otherwise
// each band is rendered on its own buffer so it costs a band's memory however
// large the stroke. ok is false when canceled.
func (rt *retoucher) healShift(k int, s stroke, offset image.Point, area image.Rectangle, direct *image.RGBA) (shift [3]int, ok bool) {
	if area.Empty() {
		return shift, true
	}
	inner, outer := s.ring()
	var sums [2][3]int64
	var n int64
	var pix []byte
	var ring []byte
	for y0 := area.Min.Y; y0 < area.Max.Y; y0 += healStatRows {
		if rt.canceled() {
			return shift, false
		}
		band := image.Rect(area.Min.X, y0, area.Max.X, min(y0+healStatRows, area.Max.Y))
		ring, ok = ringMask(rt.ctx, band, inner, outer, ring)
		if !ok {
			return shift, false
		}
		for side, at := range [2]image.Point{{}, offset} {
			view := band.Add(at)
			img := direct
			if img == nil {
				if rt.priorOverlaps(k, view) {
					if img = rt.renderArea(view, k, &pix); img == nil {
						return shift, false
					}
				} else if rt.canceled() {
					return shift, false
				}
			}
			for y := band.Min.Y; y < band.Max.Y; y++ {
				if y&63 == 0 && rt.canceled() {
					return shift, false
				}
				for x := band.Min.X; x < band.Max.X; x++ {
					if ring[(y-band.Min.Y)*band.Dx()+x-band.Min.X] != ringMark {
						continue
					}
					var c color.RGBA
					if img != nil {
						c = img.RGBAAt(x+at.X, y+at.Y)
					} else {
						c = rt.photo.At(x+at.X, y+at.Y)
					}
					sums[side][0] += int64(c.R)
					sums[side][1] += int64(c.G)
					sums[side][2] += int64(c.B)
					if side == 0 {
						n++
					}
				}
			}
		}
	}
	if rt.canceled() {
		return shift, false
	}
	if n > 0 {
		for c := range shift {
			shift[c] = int(math.Round(float64(sums[0][c]-sums[1][c]) / float64(n)))
		}
	}
	return shift, true
}

// ringMask marks, for each pixel of band, whether its center lies in the
// ring between inner and outer: nearer than outer's radius to the path and
// not nearer than inner's. Each segment only visits the pixels outer can
// reach. mask is reused when it is big enough (0 = unset, ringMark = in ring,
// ringCovered = inside inner). ok is false when ctx is canceled.
func ringMask(ctx context.Context, band image.Rectangle, inner, outer stroke, mask []byte) ([]byte, bool) {
	n := band.Dx() * band.Dy()
	if cap(mask) < n {
		mask = make([]byte, n)
	}
	mask = mask[:n]
	clear(mask)
	innerR2 := inner.radius * inner.radius
	outerR2 := outer.radius * outer.radius
	for i := range max(len(outer.xs)-1, 1) {
		if ctx != nil && i&63 == 0 && ctx.Err() != nil {
			return mask, false
		}
		j := min(i+1, len(outer.xs)-1)
		ax, ay, bx, by := outer.xs[i], outer.ys[i], outer.xs[j], outer.ys[j]
		reach := outer.reach(i, j).Intersect(band)
		for y := reach.Min.Y; y < reach.Max.Y; y++ {
			if ctx != nil && y&63 == 0 && ctx.Err() != nil {
				return mask, false
			}
			for x := reach.Min.X; x < reach.Max.X; x++ {
				at := (y-band.Min.Y)*band.Dx() + x - band.Min.X
				if mask[at] == ringCovered {
					continue
				}
				d2 := segmentDistance2(float64(x)+0.5, float64(y)+0.5, ax, ay, bx, by)
				if d2 < innerR2 {
					mask[at] = ringCovered
				} else if d2 < outerR2 {
					mask[at] = ringMark
				}
			}
		}
	}
	return mask, true
}

func (rt *retoucher) canceled() bool {
	return rt.ctx != nil && rt.ctx.Err() != nil
}

func (rt *retoucher) fillPhoto(buf *image.RGBA, area image.Rectangle) bool {
	for y := area.Min.Y; y < area.Max.Y; y++ {
		if y&63 == 0 && rt.canceled() {
			return false
		}
		for x := area.Min.X; x < area.Max.X; x++ {
			buf.SetRGBA(x, y, rt.photo.At(x, y))
		}
	}
	return !rt.canceled()
}

func (rt *retoucher) copyPhoto(dst *image.RGBA) {
	rt.fillPhoto(dst, dst.Rect)
}

func (rt *retoucher) copyFromCached(dst *image.RGBA) {
	c := rt.cached
	cr := c.Rect
	for y := dst.Rect.Min.Y; y < dst.Rect.Max.Y; y++ {
		if y&63 == 0 && rt.canceled() {
			return
		}
		if y < cr.Min.Y || y >= cr.Max.Y {
			for x := dst.Rect.Min.X; x < dst.Rect.Max.X; x++ {
				dst.SetRGBA(x, y, rt.photo.At(x, y))
			}
			continue
		}
		x0, x1 := max(dst.Rect.Min.X, cr.Min.X), min(dst.Rect.Max.X, cr.Max.X)
		for x := dst.Rect.Min.X; x < x0; x++ {
			dst.SetRGBA(x, y, rt.photo.At(x, y))
		}
		if x0 < x1 {
			copy(dst.Pix[dst.PixOffset(x0, y):dst.PixOffset(x1-1, y)+4],
				c.Pix[c.PixOffset(x0, y):c.PixOffset(x1-1, y)+4])
		}
		for x := x1; x < dst.Rect.Max.X; x++ {
			dst.SetRGBA(x, y, rt.photo.At(x, y))
		}
	}
}

func pixelCount(r image.Rectangle) int64 {
	return int64(r.Dx()) * int64(r.Dy())
}

// clampRect returns the largest rectangle inside photo containing dst whose
// pixel count does not exceed maxPixels (or dst itself if dst already exceeds
// maxPixels).
func clampRect(dst, photo image.Rectangle, maxPixels int64) image.Rectangle {
	if pixelCount(photo) <= maxPixels {
		return photo
	}
	if pixelCount(dst) >= maxPixels || dst.Empty() {
		return dst
	}
	if dst.Dx() == photo.Dx() {
		maxRows := max(dst.Dy(), int(maxPixels/int64(dst.Dx())))
		extra := maxRows - dst.Dy()
		y0 := max(photo.Min.Y, dst.Min.Y-extra/2)
		y1 := min(photo.Max.Y, y0+maxRows)
		y0 = max(photo.Min.Y, y1-maxRows)
		return image.Rect(photo.Min.X, y0, photo.Max.X, y1)
	}
	if dst.Dy() == photo.Dy() {
		maxCols := max(dst.Dx(), int(maxPixels/int64(dst.Dy())))
		extra := maxCols - dst.Dx()
		x0 := max(photo.Min.X, dst.Min.X-extra/2)
		x1 := min(photo.Max.X, x0+maxCols)
		x0 = max(photo.Min.X, x1-maxCols)
		return image.Rect(x0, photo.Min.Y, x1, photo.Max.Y)
	}
	lo, hi := 0, max(photo.Dx(), photo.Dy())
	for lo < hi {
		mid := lo + (hi-lo+1)/2
		if pixelCount(dst.Inset(-mid).Intersect(photo)) <= maxPixels {
			lo = mid
		} else {
			hi = mid - 1
		}
	}
	return dst.Inset(-lo).Intersect(photo)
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
// over target and the margin they read within buf, with the edge repeated
// beyond it. scratch is reused for the blur.
func blur(ctx context.Context, buf *image.RGBA, target image.Rectangle, halo int, radii []int, inside func(x, y int) bool, scratch *[]byte) {
	if ctx != nil && ctx.Err() != nil {
		return
	}
	area := target.Inset(-halo).Intersect(buf.Rect)
	if area.Empty() {
		return
	}
	tmp := rgbaIn(area, scratch)
	for y := area.Min.Y; y < area.Max.Y; y++ {
		copy(tmp.Pix[tmp.PixOffset(area.Min.X, y):tmp.PixOffset(area.Max.X-1, y)+4],
			buf.Pix[buf.PixOffset(area.Min.X, y):buf.PixOffset(area.Max.X-1, y)+4])
	}
	line := make([]byte, 4*max(area.Dx(), area.Dy()))
	for _, r := range radii {
		for y := area.Min.Y; y < area.Max.Y; y++ {
			if ctx != nil && y&63 == 0 && ctx.Err() != nil {
				return
			}
			boxPass(tmp.Pix[tmp.PixOffset(area.Min.X, y):], 4, area.Dx(), r, line)
		}
		for x := area.Min.X; x < area.Max.X; x++ {
			if ctx != nil && x&63 == 0 && ctx.Err() != nil {
				return
			}
			boxPass(tmp.Pix[tmp.PixOffset(x, area.Min.Y):], tmp.Stride, area.Dy(), r, line)
		}
	}
	for y := target.Min.Y; y < target.Max.Y; y++ {
		if ctx != nil && y&63 == 0 && ctx.Err() != nil {
			return
		}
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
// photo's top-left corner, cut off at buf's edges.
func pixelate(ctx context.Context, buf *image.RGBA, target image.Rectangle, block int, inside func(x, y int) bool) {
	for cy := target.Min.Y / block * block; cy < target.Max.Y; cy += block {
		if ctx != nil && ctx.Err() != nil {
			return
		}
		for cx := target.Min.X / block * block; cx < target.Max.X; cx += block {
			cell := image.Rect(cx, cy, cx+block, cy+block).Intersect(buf.Rect)
			if cell.Empty() {
				continue
			}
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

// redEye sets the red of each red-dominant pixel of target inside the region
// to the mean of its green and blue, which takes the color out of a pupil lit
// by a flash and darkens it. A pixel is red-dominant when its red is above
// redEyeMinRed and more than redEyeRatio times its green and its blue; skin,
// lips and the white of the eye fall short of that and keep their color. Each
// pixel reads only itself, so the effect has no halo.
func redEye(ctx context.Context, buf *image.RGBA, target image.Rectangle, inside func(x, y int) bool) {
	for y := target.Min.Y; y < target.Max.Y; y++ {
		if ctx != nil && y&63 == 0 && ctx.Err() != nil {
			return
		}
		for x := target.Min.X; x < target.Max.X; x++ {
			if !inside(x, y) {
				continue
			}
			p := buf.Pix[buf.PixOffset(x, y):]
			r, g, b := int(p[0]), int(p[1]), int(p[2])
			if r > redEyeMinRed && redEyeRatioDen*r > redEyeRatioNum*max(g, b) {
				p[0] = byte((g + b) / 2)
			}
		}
	}
}

// weight is the brush's weight at (px, py), in pixels, from 0 to 256: the
// opacity, falling from the core to nothing at the radius, at the path's
// nearest point. Each product is rounded on its own (float64(...) keeps Go
// from fusing a multiply and an add) so quark_widgets' PhotoRetouchRenderer
// lands on the same number.
func (s stroke) weight(px, py float64) int {
	if len(s.xs) == 1 {
		return s.segmentWeight(px, py, s.xs[0], s.ys[0], s.xs[0], s.ys[0])
	}
	best := 0
	for i := 1; i < len(s.xs); i++ {
		best = max(best, s.segmentWeight(px, py, s.xs[i-1], s.ys[i-1], s.xs[i], s.ys[i]))
	}
	return best
}

// segmentWeight is the brush's weight at (px, py) from the segment a to b.
func (s stroke) segmentWeight(px, py, ax, ay, bx, by float64) int {
	d2 := segmentDistance2(px, py, ax, ay, bx, by)
	if d2 >= s.radius*s.radius {
		return 0
	}
	alpha := 1.0
	if d2 > s.core*s.core {
		alpha = (s.radius - math.Sqrt(d2)) / (s.radius - s.core)
	}
	return int(math.Round(float64(s.opacity*alpha) * 256))
}

// segmentDistance2 is the square of the distance from (px, py) to the
// segment a to b, each product rounded on its own as quark_widgets'
// PhotoRetouchRenderer rounds it.
func segmentDistance2(px, py, ax, ay, bx, by float64) float64 {
	ex, ey := bx-ax, by-ay
	t := 0.0
	if l2 := float64(ex*ex) + float64(ey*ey); l2 > 0 {
		t = min(max((float64((px-ax)*ex)+float64((py-ay)*ey))/l2, 0), 1)
	}
	qx, qy := px-(ax+float64(t*ex)), py-(ay+float64(t*ey))
	return float64(qx*qx) + float64(qy*qy)
}

// ring is a heal's inner and outer edge: the stroke's path with its brush's
// radius, and with the radius widened by healRingShare of it, at least
// healRingMin pixels.
func (s stroke) ring() (inner, outer stroke) {
	inner = stroke{xs: s.xs, ys: s.ys, radius: s.radius}
	outer = inner
	outer.radius = s.radius + math.Max(healRingMin, healRingShare*s.radius)
	return inner, outer
}

// reach is the box of pixels the stroke's brush can reach from its points i
// to j: the whole path for 0 and the last point, one segment for i and i+1.
func (s stroke) reach(i, j int) image.Rectangle {
	minX, minY, maxX, maxY := math.Inf(1), math.Inf(1), math.Inf(-1), math.Inf(-1)
	for p := i; p <= j; p++ {
		minX, maxX = math.Min(minX, s.xs[p]), math.Max(maxX, s.xs[p])
		minY, maxY = math.Min(minY, s.ys[p]), math.Max(maxY, s.ys[p])
	}
	return image.Rect(
		int(math.Floor(minX-s.radius)), int(math.Floor(minY-s.radius)),
		int(math.Ceil(maxX+s.radius)), int(math.Ceil(maxY+s.radius)),
	)
}

// clone blends the pixels of target under the stroke toward the source
// offset away, by the brush's weight: out = (dst·(256 − w) + src·w + 128) /
// 256 per channel, the source's red, green and blue first moved by shift (a
// heal's; zero for a clone) and kept between 0 and its alpha. When src is nil,
// pixels are read directly from photo within photoRect. A pixel whose source lies outside src (or photoRect), which is
// outside the photo, keeps its own. Each segment only visits the pixels its
// brush can reach, and a pixel takes the most weight any segment gives it.
func clone(ctx context.Context, buf *image.RGBA, target image.Rectangle, src *image.RGBA, photo *LoadedPhoto, photoRect image.Rectangle, offset image.Point, s stroke, shift [3]int) {
	tw := target.Dx()
	mask := make([]uint16, tw*target.Dy())
	segments := max(len(s.xs)-1, 1)
	for i := range segments {
		if ctx != nil && i&63 == 0 && ctx.Err() != nil {
			return
		}
		j := min(i+1, len(s.xs)-1)
		ax, ay, bx, by := s.xs[i], s.ys[i], s.xs[j], s.ys[j]
		reach := s.reach(i, j).Intersect(target)
		for y := reach.Min.Y; y < reach.Max.Y; y++ {
			if ctx != nil && y&63 == 0 && ctx.Err() != nil {
				return
			}
			for x := reach.Min.X; x < reach.Max.X; x++ {
				at := (y-target.Min.Y)*tw + x - target.Min.X
				if q := s.segmentWeight(float64(x)+0.5, float64(y)+0.5, ax, ay, bx, by); q > int(mask[at]) {
					mask[at] = uint16(q)
				}
			}
		}
	}
	for y := target.Min.Y; y < target.Max.Y; y++ {
		if ctx != nil && y&63 == 0 && ctx.Err() != nil {
			return
		}
		for x := target.Min.X; x < target.Max.X; x++ {
			q := int(mask[(y-target.Min.Y)*tw+x-target.Min.X])
			if q == 0 {
				continue
			}
			from := image.Pt(x+offset.X, y+offset.Y)
			var sr, sg, sb, sa int
			if src != nil {
				if !from.In(src.Rect) {
					continue
				}
				c := src.Pix[src.PixOffset(from.X, from.Y):]
				sr, sg, sb, sa = int(c[0]), int(c[1]), int(c[2]), int(c[3])
			} else {
				if !from.In(photoRect) {
					continue
				}
				c := photo.At(from.X, from.Y)
				sr, sg, sb, sa = int(c.R), int(c.G), int(c.B), int(c.A)
			}
			if shift != [3]int{} {
				sr, sg, sb = min(max(sr+shift[0], 0), sa), min(max(sg+shift[1], 0), sa), min(max(sb+shift[2], 0), sa)
			}
			d := buf.Pix[buf.PixOffset(x, y):]
			d[0] = byte((int(d[0])*(256-q) + sr*q + 128) >> 8)
			d[1] = byte((int(d[1])*(256-q) + sg*q + 128) >> 8)
			d[2] = byte((int(d[2])*(256-q) + sb*q + 128) >> 8)
			d[3] = byte((int(d[3])*(256-q) + sa*q + 128) >> 8)
		}
	}
}

// ErrInvalidRetouch is an edit with no regions, or a region that is out of
// range or not a shape.
var ErrInvalidRetouch error = serverutil.NewHttpError(http.StatusBadRequest, "invalid photo retouch")

// Effect is what a region does to the pixels inside it.
type Effect string

const (
	// EffectBlur blurs the region.
	EffectBlur Effect = "blur"
	// EffectPixelate replaces the region with averaged square blocks.
	EffectPixelate Effect = "pixelate"
	// EffectRedEye takes the red out of the red-dominant pixels inside an
	// ellipse drawn around an eye lit by a flash. It ignores the strength.
	EffectRedEye Effect = "redEye"
	// EffectClone paints pixels copied from Offset away along a stroke, with
	// a round Brush. It takes a stroke and ignores the strength.
	EffectClone Effect = "clone"
	// EffectHeal paints a spot over like EffectClone, and shifts what it
	// copies by the difference between the mean color of the ring around the
	// stroke and that of the ring around its source, so the patch takes on
	// the spot's surroundings. It takes a stroke, a Brush and an Offset, and
	// ignores the strength.
	EffectHeal Effect = "heal"
)

// Shape is how a region's points outline it.
type Shape string

const (
	// ShapeRectangle is the rectangle with two opposite corners at the
	// region's two points.
	ShapeRectangle Shape = "rectangle"
	// ShapeEllipse is the ellipse filling that rectangle.
	ShapeEllipse Shape = "ellipse"
	// ShapeFreehand is the closed outline through the region's points, in
	// order. Where it crosses itself, the even-odd rule decides.
	ShapeFreehand Shape = "freehand"
	// ShapeStroke is the open path through the region's points, in order,
	// painted with the region's brush. Only a clone and a heal take it.
	ShapeStroke Shape = "stroke"
)

// MaxRegions bounds how many regions one edit holds.
const MaxRegions = 64

// MaxPoints bounds how many points one freehand region or stroke holds.
const MaxPoints = 2048

// RetouchPoint is a place in a photo as fractions of its upright width and height:
// (0, 0) is the top-left corner and (1, 1) the bottom-right.
type RetouchPoint struct {
	X float64 `json:"x"`
	Y float64 `json:"y"`
}

// Region is one region a person drew, and what it does.
type Region struct {
	Effect Effect `json:"effect"`
	Shape  Shape  `json:"shape"`
	// Points outline the region: two opposite corners for a rectangle or an
	// ellipse, at least three for a freehand shape, and the path a stroke
	// follows, at least one.
	Points []RetouchPoint `json:"points"`
	// Strength runs from 0, the floor that keeps what is hidden unreadable,
	// to 1, four times as strong.
	Strength float64 `json:"strength"`
	// Brush paints a stroke. Only a clone and a heal have one.
	Brush *Brush `json:"brush,omitempty"`
	// Offset is, for a clone or a heal, where its pixels come from relative
	// to where they land, as fractions of the upright width and height: a
	// pixel at p copies the one at p + Offset. Only a clone and a heal have
	// one. The editor finds a heal's; the Quark never searches.
	Offset *RetouchPoint `json:"offset,omitempty"`
}

// Brush is a round brush. A pixel within Hardness × the radius of the
// stroke's path takes the full Opacity; past that the weight falls in a
// straight line to nothing at the radius.
type Brush struct {
	// Size is the brush's diameter as a fraction of the photo's long side,
	// above 0 and at most MaxBrushSize.
	Size float64 `json:"size"`
	// Hardness runs from 0, feathered from the path out, to 1, a hard edge.
	Hardness float64 `json:"hardness"`
	// Opacity runs from 0, nothing copied, to 1, the source replaces the
	// pixel.
	Opacity float64 `json:"opacity"`
}

// MaxBrushSize bounds a brush's diameter, as a fraction of the photo's long
// side.
const MaxBrushSize = 0.25

// Retouch is one retouch edit: its regions, applied in order, so a later one
// works on what the earlier ones left, and a clone or a heal copies from it
// too.
type Retouch struct {
	Regions []Region `json:"regions"`
}

// Validate reports whether r can be rendered.
func (r Retouch) Validate() error {
	if len(r.Regions) == 0 {
		return fmt.Errorf("%w: nothing to apply", ErrInvalidRetouch)
	}
	if len(r.Regions) > MaxRegions {
		return fmt.Errorf("%w: at most %d regions", ErrInvalidRetouch, MaxRegions)
	}
	for i, region := range r.Regions {
		if err := region.validate(); err != nil {
			return fmt.Errorf("%w: region %d: %w", ErrInvalidRetouch, i+1, err)
		}
	}
	return nil
}

// RenderRetouchParams renders a retouch edit.
type RenderRetouchParams struct {
	// Ctx stops rendering when canceled. Nil never cancels.
	Ctx context.Context
	// Source is the photo. It is read from the start, more than once.
	Source io.ReadSeeker
	// Name is the photo's file name, which names its metadata format.
	Name    string
	Retouch Retouch
	// Dest receives the rendered photo: a PNG for a PNG, a JPEG for anything
	// else.
	Dest io.Writer
}

// RenderRetouchResult describes a rendered photo.
type RenderRetouchResult struct {
	// Format is "jpeg" or "png".
	Format string
	// Width and Height are the rendered photo's size as stored.
	Width, Height int
}

// Render decodes the photo and writes it retouched, as photorenderutil
// encodes it.
func RenderRetouch(params RenderRetouchParams) (RenderRetouchResult, error) {
	if params.Ctx != nil {
		if err := params.Ctx.Err(); err != nil {
			return RenderRetouchResult{}, err
		}
	}
	if err := params.Retouch.Validate(); err != nil {
		return RenderRetouchResult{}, err
	}
	photo, err := Decode(params.Source, params.Name)
	if err != nil {
		return RenderRetouchResult{}, err
	}
	out := prepare(params.Ctx, photo, params.Retouch)
	encoded, err := Encode(EncodeParams{
		Ctx: params.Ctx, LoadedPhoto: photo, Output: out, Dest: params.Dest,
	})
	if err != nil {
		return RenderRetouchResult{}, err
	}
	return RenderRetouchResult(encoded), nil
}

// SaveRetouchParams renders a retouch edit and finishes it.
type SaveRetouchParams struct {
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
	DestDir string
	Retouch Retouch
}

// SaveRetouchResult is where the edit landed.

// Path is the photo itself after a save over it, or the new copy.

// Save renders the edit from the photo at Path and finishes it through
// photorenderutil.SaveRendered: over the photo, keeping its original, or as a copy.
func SaveRetouch(params SaveRetouchParams) (string,

	error) {
	if params.Ctx != nil {
		if err := params.Ctx.Err(); err != nil {
			return "", err
		}
	}
	if err := params.Retouch.Validate(); err != nil {
		return "", err
	}
	saved, err := SaveRendered(SaveRenderedParams{
		Ctx: params.Ctx, FS: params.FS, Bus: params.Bus, Queries: params.Queries, Serial: params.Serial,
		Store: params.Store, Path: params.Path, AsCopy: params.AsCopy, DestDir: params.DestDir,
		Prepare: func(p *LoadedPhoto) (Output, error) {
			return prepare(params.Ctx, p, params.Retouch), nil
		},
	})
	if err != nil {
		return "", err
	}
	return saved.Path, nil
}

// BlurSigma is the Gaussian blur's standard deviation, in pixels, for a
// region whose bounding box is regionW × regionH pixels in a photo whose long
// side is longSide pixels, at strength 0 to 1. The floor is the larger of a
// share of the photo's long side and a share of the region's short side, so
// a face or a line of text drawn around closely is blurred past reading
// whatever its size; the ceiling bounds the work.
func BlurSigma(longSide, regionW, regionH int, strength float64) float64 {
	floor := math.Max(minBlurSigma*float64(longSide), float64(min(regionW, regionH))/blurRegionDivisor)
	return math.Min(floor*(1+strengthRange*strength), maxBlurSigma*float64(longSide))
}

// BlockSize is the pixelation's block side, in pixels, as BlurSigma sets the
// blur's: a share of the photo's long side or of the region's short side,
// whichever is larger, at least two pixels.
func BlockSize(longSide, regionW, regionH int, strength float64) int {
	floor := math.Max(minBlockShare*float64(longSide), float64(min(regionW, regionH))/blockRegionDivisor)
	return max(2, int(math.Round(math.Min(floor*(1+strengthRange*strength), maxBlockShare*float64(longSide)))))
}

// The blur's and the pixelation's floor and ceiling, as shares of the
// photo's long side and of the region's short side. A blur whose standard
// deviation is an eighth of a region's short side, or a block a sixth of it,
// leaves a face or a line of text drawn around closely as a smear of color.
// The quark_widgets PhotoRetouchRenderer uses the same numbers.
const (
	minBlurSigma       = 0.004
	maxBlurSigma       = 0.03
	blurRegionDivisor  = 8
	minBlockShare      = 0.008
	maxBlockShare      = 0.06
	blockRegionDivisor = 6
	// strengthRange is how far above its floor strength 1 takes an effect:
	// strength s multiplies the floor by 1 + strengthRange × s.
	strengthRange = 3
)

// The red-eye threshold: a pixel is red-dominant when its red is above
// redEyeMinRed and more than redEyeRatioNum / redEyeRatioDen (1.5) times
// both its green and its blue. A pupil lit by a flash is well past both; the
// floor keeps dark, noisy pixels whose red only wins by a few levels as they
// are. The ratio is a fraction so Go and Dart compare whole numbers alike.
// The quark_widgets PhotoRetouchRenderer uses the same numbers.
const (
	redEyeMinRed   = 60
	redEyeRatioNum = 3
	redEyeRatioDen = 2
)

// A heal matches its patch's color to the ring of pixels just outside its
// brush: those farther than the brush's radius from the stroke's path and
// nearer than the radius plus healRingShare of it, and at least healRingMin
// pixels. The quark_widgets PhotoRetouchRenderer uses the same numbers.
const (
	healRingMin   = 2
	healRingShare = 0.5
	// ringMark and ringCovered are the non-zero states in ringMask's single
	// reusable byte buffer (0 = unset, ringMark = in ring, ringCovered =
	// covered by the brush).
	ringMark    byte = 1
	ringCovered byte = 2
)

// healStatRows bounds the rows of the ring a heal reads at a time to work out
// its color shift, so a long stroke over a large photo is summed band by band.
// A var so a test can make the bands small.
var healStatRows = 256

// blurPasses is how many box blurs make up the Gaussian blur.
const blurPasses = 3

// maxBandRows bounds the band a retouch asks the pipeline for, and so the
// memory one band costs.
const maxBandRows = 512

// maxWorkingPixels bounds the RGBA working buffer a retouch may allocate
// (16M pixels = 64 MiB): big enough to hold a band plus its halo at 64 MP or
// to cache overlapping regions across a 12-16 MP photo, while preventing a
// deep stack of overlapping blurs on a 64 MP photo from allocating full-frame
// working and scratch buffers.
var maxWorkingPixels int64 = 16 << 20

// op is one region fixed to a photo's size: what it covers and how to apply
// it.
type op struct {
	// bounds is the region's bounding box in pixels, inside the photo.
	bounds image.Rectangle
	// inside reports whether the pixel at (x, y) is in the region.
	inside func(x, y int) bool
	// halo is how far outside a pixel the effect reads to set it, from the
	// buffer it applies to. A clone reads its source elsewhere (offset).
	halo int
	// offset is, for a clone, how far from each pixel the source it copies
	// lies. The source comes from retoucher.source, not from the buffer, so
	// it adds nothing to halo however far away it is.
	offset image.Point
	// sourceArea is, for a clone, the bounding box inside the photo that its
	// stroke copies from. Empty for non-clones or off-photo clones.
	sourceArea image.Rectangle
	// ringArea is, for a heal, the bounding box of pixels whose centers can
	// lie in its ring and whose offset source also lies in the photo.
	ringArea image.Rectangle
	// ringSourceArea is ringArea shifted by offset, inside the photo.
	ringSourceArea image.Rectangle
	// prime, when set, works out what the op needs from outside any one band
	// (a heal's color shift) before the first band renders, with the ops
	// before it already primed. It reports false when canceled.
	prime func() bool
	// apply sets the pixels of target, inside the region, in buf. buf holds
	// target and whatever margin around it fits the working budget. scratch is
	// bytes the effect may reuse from one call to the next.
	apply func(ctx context.Context, buf *image.RGBA, target image.Rectangle, scratch *[]byte)
}

// retoucher renders a retouch edit a rectangle at a time.
type retoucher struct {
	ctx        context.Context
	photo      *LoadedPhoto
	w, h       int
	ops        []op
	dirty      image.Rectangle
	fullNeed   image.Rectangle
	hasOverlap bool
	// cached holds fullNeed rendered once when overlapping ops fit inside
	// maxWorkingPixels, so each band copies from it instead of re-running
	// the overlapping blur chain.
	cached *image.RGBA
	// buf, scratch and srcBuf are reused from one band to the next.
	buf, scratch, srcBuf []byte
	// validRect is the rectangle in the current render buffer over which all
	// earlier ops have been applied, so a clone whose source lies inside it
	// can read from the buffer directly without recursing into source.
	validRect image.Rectangle
	// sourceDepth tracks nested calls into source so uncached clones never
	// recurse past depth 1.
	sourceDepth int
	// sourceTruncated records whether a nested call to source fell back to the
	// raw photo due to sourceDepth > 0, so the outer call skips caching the
	// degraded buffer in sources.
	sourceTruncated bool
	// sources holds, by op, the whole source area of a clone rendered as the
	// ops before it leave it, while sourcePixels stays within
	// maxSourcePixels.
	sources      []*image.RGBA
	sourcePixels int64
	// primed is set once every op's prime has run.
	primed bool
}

// maxSourcePixels bounds the clone sources a retoucher keeps from one band to
// the next. A source past it is rendered again for each band that needs it.
var maxSourcePixels = maxWorkingPixels / 4

// stroke is a clone's path and brush fixed to a photo's size, in pixels.
type stroke struct {
	xs, ys []float64
	// radius is the brush's; inside core, the weight is the full opacity.
	radius, core float64
	opacity      float64
}
