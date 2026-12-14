package photos

import (
	"image"
	"math"
	"runtime"
	"sync"
)

// This file is the detail and effects adjustments (#4538): noise reduction
// and sharpening, which read around each pixel and so run over a tile, and
// the vignette and the grain, which read where a pixel is in the photo.
// docs/architecture/photo-edits.md writes down each formula; a change here
// is a change there.

// The detail and effects constants. Every radius and size is in units of
// 1/detailScale of the photo's long side, so a preview and the save blur
// the same share of the picture.
const (
	// detailScale is how many units the photo's long side is: a radius of 1
	// is one pixel on a photo 4000 pixels long, two on one 8000 long.
	detailScale = 4000
	// noiseLumaSigma is the spatial sigma, in units, of the luminance noise
	// reduction's bilateral filter.
	noiseLumaSigma = 1.0
	// noiseRangeSigma is its range sigma at noiseLuminance 1: a neighbor
	// whose luminance differs by much more than noiseLuminance·0.1 counts
	// for little.
	noiseRangeSigma = 0.1
	// noiseColorSigma is the sigma, in units, of the chroma blur.
	noiseColorSigma = 3.0
	// sharpenSigma is the unsharp mask's sigma, in units, at radius 0, and
	// sharpenSigmaSpan how far radius ±1 moves it.
	sharpenSigma     = 1.5
	sharpenSigmaSpan = 1.0
	// sharpenGain is how many times the detail sharpening 1 adds back.
	sharpenGain = 2.0
	// sharpenThresholdSpan is the detail, as a share of full scale, below
	// which threshold 1 starts to hold sharpening back.
	sharpenThresholdSpan = 0.1
	// vignetteMid is the distance from the center, 1 at the middle of an
	// edge, where the vignette is half done at midpoint 0, and
	// vignetteMidSpan how far midpoint ±1 moves it.
	vignetteMid     = 0.85
	vignetteMidSpan = 0.45
	// vignetteHalf is half the width of its soft edge at feather 0, and
	// vignetteHalfSpan the share of that feather ±1 adds or takes away.
	vignetteHalf     = 0.3
	vignetteHalfSpan = 0.9
	// vignetteSquare is how much roundness -1 raises the distance's
	// exponent above 2, toward a rectangle.
	vignetteSquare = 6
	// grainCell is the grain's cell, in units, at size 0; size ±1 doubles or
	// halves it.
	grainCell = 2.0
	// grainStrength is how far grain 1 moves a channel at most.
	grainStrength = 0.15
	// grainSeed is the grain's fixed seed.
	grainSeed = 0x5bd1e995
	// maxGrainSamples bounds how many points a side the grain is averaged
	// at over one output pixel.
	maxGrainSamples = 4
	// rangeSteps is how many steps the bilateral filter's range weight is
	// tabulated in, over differences from 0 to 1, each read at the nearest.
	rangeSteps = 4096
	// minRowsPerWorker is the fewest rows parallelRows gives one goroutine.
	minRowsPerWorker = 8
)

// detail is the noise reduction and the sharpening of one output, its
// kernels sized for that output's long side.
type detail struct {
	adj Adjustments
	// luma is the luminance noise reduction's spatial kernel, and rangeW
	// its range weight tabulated at rangeSteps+1 differences from 0 to 1;
	// both nil when it is 0.
	luma, rangeW []float32
	// chroma is the color noise reduction's kernel, nil when it is 0.
	chroma []float32
	// sharp is the unsharp mask's kernel, nil when sharpening is 0.
	sharp []float32
	// halo is how many pixels around a pixel the step reads to set it.
	halo int
	// planes are four scratch planes, reused from band to band.
	planes [4][]float32
}

// newDetail is the detail step for an output long pixels on its long side,
// or nil when noise reduction and sharpening are all 0.
func newDetail(adj Adjustments, long int) *detail {
	if adj.NoiseLuminance == 0 && adj.NoiseColor == 0 && adj.SharpenAmount == 0 {
		return nil
	}
	px := float64(long) / detailScale
	d := &detail{adj: adj}
	if adj.NoiseLuminance > 0 {
		d.luma = gaussKernel(noiseLumaSigma * px)
		sr := noiseRangeSigma * adj.NoiseLuminance
		d.rangeW = make([]float32, rangeSteps+1)
		for i := range d.rangeW {
			v := float64(i) / rangeSteps
			d.rangeW[i] = float32(math.Exp(-v * v / (2 * sr * sr)))
		}
	}
	if adj.NoiseColor > 0 {
		d.chroma = gaussKernel(noiseColorSigma * px)
	}
	if adj.SharpenAmount > 0 {
		d.sharp = gaussKernel((sharpenSigma + sharpenSigmaSpan*adj.SharpenRadius) * px)
	}
	d.halo = max(len(d.luma), len(d.chroma))/2 + len(d.sharp)/2
	return d
}

// gaussKernel is a normalized Gaussian of sigma s pixels: sampled at whole
// pixels out to ⌈3s⌉ from s = 0.5, and below that, where sampling would
// leave nothing but the center, the three taps (s²/2, 1 − s², s²/2), which
// spread by the same variance s².
func gaussKernel(s float64) []float32 {
	if s < 0.5 {
		w := s * s / 2
		return []float32{float32(w), float32(1 - 2*w), float32(w)}
	}
	r := int(math.Ceil(3 * s))
	k := make([]float64, 2*r+1)
	sum := 0.0
	for i := range k {
		x := float64(i - r)
		k[i] = math.Exp(-x * x / (2 * s * s))
		sum += k[i]
	}
	out := make([]float32, len(k))
	for i := range k {
		out[i] = float32(k[i] / sum)
	}
	return out
}

// tile is the color of every pixel of rect as the detail step leaves it,
// channels from 0 to 1, row by row.
type tile struct {
	rect    image.Rectangle
	r, g, b []float32
}

// at is the color of pixel (x, y), which rect holds.
func (t *tile) at(x, y int) (float64, float64, float64) {
	i := (y-t.rect.Min.Y)*t.rect.Dx() + x - t.rect.Min.X
	return float64(t.r[i]), float64(t.g[i]), float64(t.b[i])
}

// run is the detail step over r and its halo, edges repeating, the tile
// clipped to the output: the photo's colors as luminance Y and chroma R − Y
// and B − Y; the luminance through the bilateral filter, across then down;
// the chroma blurred, across then down, and moved noiseColor of the way to
// the blur; back to RGB, held to 0 to 1; then the unsharp mask on the
// luminance. Each stage leaves the pixels within its radius of a cut edge
// wrong, and the halo is the sum of the radii, so every pixel of r is right.
func (d *detail) run(a *adjuster, r image.Rectangle) *tile {
	area := r.Inset(-d.halo).Intersect(image.Rect(0, 0, a.w, a.h))
	w, h := area.Dx(), area.Dy()
	n := w * h
	for i := range d.planes {
		if cap(d.planes[i]) < n {
			// Sized for r with a halo all around, the largest tile a band
			// as tall as r can need, so a band taller than the first, which
			// starts at the photo's edge, finds the planes big enough.
			d.planes[i] = make([]float32, max(n, min(r.Dx()+2*d.halo, a.w)*min(r.Dy()+2*d.halo, a.h)))
		}
		d.planes[i] = d.planes[i][:n]
	}
	y, cr, cb, t0 := d.planes[0], d.planes[1], d.planes[2], d.planes[3]
	parallelRows(0, h, func(y0, y1 int) {
		for j := y0; j < y1; j++ {
			for i := range w {
				c := a.sample(area.Min.X+i, area.Min.Y+j)
				var rr, gg, bb float64
				if c.A > 0 {
					alpha := float64(c.A) / 255
					rr, gg, bb = float64(c.R)/255/alpha, float64(c.G)/255/alpha, float64(c.B)/255/alpha
				}
				l := luma(rr, gg, bb)
				k := j*w + i
				y[k], cr[k], cb[k] = float32(l), float32(rr-l), float32(bb-l)
			}
		}
	})

	if d.luma != nil {
		d.bilateralAcross(y, t0, w, h)
		d.bilateralDown(t0, y, w, h)
	}
	if d.chroma != nil {
		f := float32(d.adj.NoiseColor)
		for _, ch := range [2][]float32{cr, cb} {
			blurAcross(ch, t0, w, h, d.chroma)
			blurDown(t0, w, h, d.chroma, func(j int, blurred []float32) {
				row := ch[j*w : (j+1)*w]
				for i, v := range blurred {
					row[i] += f * (v - row[i])
				}
			})
		}
	}
	// Back to RGB, in place: the planes become red, green and blue.
	parallelRows(0, h, func(y0, y1 int) {
		for k := y0 * w; k < y1*w; k++ {
			l := float64(y[k])
			rr, bb := l+float64(cr[k]), l+float64(cb[k])
			gg := (l - lumaR*rr - lumaB*bb) / lumaG
			y[k], cr[k], cb[k] = float32(clamp01(rr)), float32(clamp01(gg)), float32(clamp01(bb))
		}
	})
	t := &tile{rect: area, r: y, g: cr, b: cb}
	if d.sharp != nil {
		d.sharpen(t, t0)
	}
	return t
}

// bilateralAcross filters each row of the w × h plane src into dst: each
// value becomes the mean of those within the kernel's reach, weighted by the
// kernel and by exp(−Δ²/2σᵣ²), Δ being how far each one is from it, the
// row's ends repeating.
func (d *detail) bilateralAcross(src, dst []float32, w, h int) {
	k, rw := d.luma, d.rangeW
	r := len(k) / 2
	parallelRows(0, h, func(y0, y1 int) {
		for j := y0; j < y1; j++ {
			row, out := src[j*w:(j+1)*w], dst[j*w:(j+1)*w]
			for i, c := range row {
				var sw, sv float32
				for t, kw := range k {
					v := row[min(max(i+t-r, 0), w-1)]
					wt := kw * rw[rangeIndex(v-c)]
					sw += wt
					sv += wt * v
				}
				out[i] = sv / sw
			}
		}
	})
}

// bilateralDown is bilateralAcross down the columns, a row at a time.
func (d *detail) bilateralDown(src, dst []float32, w, h int) {
	k, rw := d.luma, d.rangeW
	r := len(k) / 2
	parallelRows(0, h, func(y0, y1 int) {
		sw, sv := make([]float32, w), make([]float32, w)
		for j := y0; j < y1; j++ {
			clear(sw)
			clear(sv)
			center := src[j*w : (j+1)*w]
			for t, kw := range k {
				in := src[min(max(j+t-r, 0), h-1)*w:][:w]
				for i, v := range in {
					wt := kw * rw[rangeIndex(v-center[i])]
					sw[i] += wt
					sv[i] += wt * v
				}
			}
			out := dst[j*w : (j+1)*w]
			for i := range out {
				out[i] = sv[i] / sw[i]
			}
		}
	})
}

// rangeIndex is the entry of the range weight's table nearest a difference
// of v, which is held to -1 to 1.
func rangeIndex(v float32) int {
	if v < 0 {
		v = -v
	}
	if v > 1 {
		v = 1
	}
	return int(v*rangeSteps + 0.5)
}

// blurAcross blurs each row of the w × h plane src into dst by kernel k, the
// row's ends repeating.
func blurAcross(src, dst []float32, w, h int, k []float32) {
	parallelRows(0, h, func(y0, y1 int) {
		for j := y0; j < y1; j++ {
			blurRow(src[j*w:(j+1)*w], dst[j*w:(j+1)*w], k)
		}
	})
}

// blurRow blurs row into out by kernel k, the row's ends repeating.
func blurRow(row, out, k []float32) {
	r, w := len(k)/2, len(row)
	for i := range row {
		var s float32
		if i >= r && i+r < w {
			win := row[i-r : i+r+1]
			for t, kw := range k {
				s += kw * win[t]
			}
		} else {
			for t, kw := range k {
				s += kw * row[min(max(i+t-r, 0), w-1)]
			}
		}
		out[i] = s
	}
}

// blurDown blurs the w × h plane src down its columns by kernel k, the
// columns' ends repeating, and hands each row of the blur to fn, which may
// change any plane but src. The rows are shared out among the CPUs.
func blurDown(src []float32, w, h int, k []float32, fn func(j int, blurred []float32)) {
	r := len(k) / 2
	parallelRows(0, h, func(y0, y1 int) {
		acc := make([]float32, w)
		for j := y0; j < y1; j++ {
			clear(acc)
			for t, kw := range k {
				in := src[min(max(j+t-r, 0), h-1)*w:][:w]
				for i, v := range in {
					acc[i] += kw * v
				}
			}
			fn(j, acc)
		}
	})
}

// sharpen is the unsharp mask, in place on t: with Y the luminance and B
// its Gaussian blur, the detail D = Y − B is held back below the threshold
// τ = 0.1·threshold to D·|D|/τ, and sharpenGain·amount·D is added to every
// channel, which is held to 0 to 1. tmp is a scratch plane.
func (d *detail) sharpen(t *tile, tmp []float32) {
	w, h := t.rect.Dx(), t.rect.Dy()
	lumaAt := func(k int) float32 {
		return float32(luma(float64(t.r[k]), float64(t.g[k]), float64(t.b[k])))
	}
	parallelRows(0, h, func(y0, y1 int) {
		row := make([]float32, w)
		for j := y0; j < y1; j++ {
			for i := range row {
				row[i] = lumaAt(j*w + i)
			}
			blurRow(row, tmp[j*w:(j+1)*w], d.sharp)
		}
	})
	gain := sharpenGain * d.adj.SharpenAmount
	tau := sharpenThresholdSpan * d.adj.SharpenThreshold
	// Each row's own pixels are still as the blur read them when its turn
	// comes, so the luminance is worked out again rather than kept.
	blurDown(tmp, w, h, d.sharp, func(j int, blurred []float32) {
		for i, b := range blurred {
			k := j*w + i
			dd := float64(lumaAt(k) - b)
			if tau > 0 && math.Abs(dd) < tau {
				dd *= math.Abs(dd) / tau
			}
			add := gain * dd
			t.r[k] = float32(clamp01(float64(t.r[k]) + add))
			t.g[k] = float32(clamp01(float64(t.g[k]) + add))
			t.b[k] = float32(clamp01(float64(t.b[k]) + add))
		}
	})
}

// vignette darkens or lightens a pixel by how far it is from the center.
type vignette struct {
	amount, mid, half, p, sx, sy float64
	w, h                         int
}

// newVignette is the vignette for a w × h output. Each pixel's center,
// from -1 to 1 across the output each way, is scaled toward a circle by
// roundness above 0, and its distance from the center taken with exponent
// p = 2 − 6·roundness below 0, toward a rectangle.
func newVignette(adj Adjustments, w, h int) *vignette {
	v := &vignette{
		amount: adj.VignetteAmount,
		mid:    vignetteMid + vignetteMidSpan*adj.VignetteMidpoint,
		half:   vignetteHalf * (1 + vignetteHalfSpan*adj.VignetteFeather),
		p:      2, sx: 1, sy: 1, w: w, h: h,
	}
	long := float64(max(w, h))
	if rd := adj.VignetteRoundness; rd > 0 {
		v.sx = 1 + rd*(float64(w)/long-1)
		v.sy = 1 + rd*(float64(h)/long-1)
	} else {
		v.p = 2 - vignetteSquare*rd
	}
	return v
}

// apply is the vignette at output pixel (x, y): s the smoothstep from
// mid − half to mid + half of the distance, and k = amount·s, each channel
// becomes c·(1 + k) when k is below 0 and c + k·(1 − c) above.
func (v *vignette) apply(x, y int, r, g, b float64) (float64, float64, float64) {
	u := math.Abs(((float64(x)+0.5)/float64(v.w)*2 - 1) * v.sx)
	q := math.Abs(((float64(y)+0.5)/float64(v.h)*2 - 1) * v.sy)
	dist := math.Pow(math.Pow(u, v.p)+math.Pow(q, v.p), 1/v.p)
	k := v.amount * smoothstep(v.mid-v.half, v.mid+v.half, dist)
	if k < 0 {
		return r * (1 + k), g * (1 + k), b * (1 + k)
	}
	return r + k*(1-r), g + k*(1-g), b + k*(1-b)
}

// smoothstep is 0 below e0, 1 above e1, and t²(3 − 2t) between.
func smoothstep(e0, e1, v float64) float64 {
	t := clamp01((v - e0) / (e1 - e0))
	return t * t * (3 - 2*t)
}

// grain is monochrome value noise from a fixed seed, in the photo's own
// coordinates, so a preview and the save draw the same grain.
type grain struct {
	amount float64
	// cell is the grain's cell in output pixels; n is how many points a side
	// each pixel averages it at.
	cell float64
	n    int
}

// newGrain is the grain for a w × h output. Its cell is
// grainCell·2^size units of the long side, and each pixel averages the
// noise at n × n points spread evenly over it, n = ⌈2 / cell⌉ held to 1 to
// maxGrainSamples, so a pixel wider than half a cell shows the grain's mean
// over it, as the save averaged down to that pixel would.
func newGrain(adj Adjustments, w, h int) *grain {
	cell := grainCell * math.Exp2(adj.GrainSize) * float64(max(w, h)) / detailScale
	n := min(max(int(math.Ceil(2/cell)), 1), maxGrainSamples)
	return &grain{amount: adj.GrainAmount, cell: cell, n: n}
}

// apply adds grainStrength·amount·G to each channel of output pixel (x, y),
// G the noise averaged over it, and holds the channel to 0 to 1.
func (g *grain) apply(x, y int, r, gr, b float64) (float64, float64, float64) {
	sum := 0.0
	for j := range g.n {
		for i := range g.n {
			sum += valueNoise(
				(float64(x)+(float64(i)+0.5)/float64(g.n))/g.cell,
				(float64(y)+(float64(j)+0.5)/float64(g.n))/g.cell,
			)
		}
	}
	add := grainStrength * g.amount * sum / float64(g.n*g.n)
	return clamp01(r + add), clamp01(gr + add), clamp01(b + add)
}

// valueNoise is the noise at (u, v), in cells: the lattice values at the
// four corners of the cell around it, blended by the smoothstep of where it
// falls inside, across and then down.
func valueNoise(u, v float64) float64 {
	fu, fv := math.Floor(u), math.Floor(v)
	i, j := int(fu), int(fv)
	su, sv := smoothstep(0, 1, u-fu), smoothstep(0, 1, v-fv)
	top := lattice(i, j) + (lattice(i+1, j)-lattice(i, j))*su
	bottom := lattice(i, j+1) + (lattice(i+1, j+1)-lattice(i, j+1))*su
	return top + (bottom-top)*sv
}

// lattice is the grain's value at lattice point (i, j), from -1 to 1:
// the 32-bit i·0x8da6b343 XOR j·0xd8163841 XOR grainSeed, through
// MurmurHash3's finalizer, over 2³², stretched to -1 to 1.
func lattice(i, j int) float64 {
	k := uint32(i)*0x8da6b343 ^ uint32(j)*0xd8163841 ^ grainSeed
	k ^= k >> 16
	k *= 0x85ebca6b
	k ^= k >> 13
	k *= 0xc2b2ae35
	k ^= k >> 16
	return float64(k)/(1<<32)*2 - 1
}

// parallelRows calls fn over [lo, hi) split into one run of rows per CPU,
// each at least minRowsPerWorker, and waits for them all.
func parallelRows(lo, hi int, fn func(y0, y1 int)) {
	n := hi - lo
	workers := min(runtime.GOMAXPROCS(0), n/minRowsPerWorker)
	if workers <= 1 {
		fn(lo, hi)
		return
	}
	chunk := (n + workers - 1) / workers
	var wg sync.WaitGroup
	for y := lo; y < hi; y += chunk {
		wg.Add(1)
		go func(y0, y1 int) {
			defer wg.Done()
			fn(y0, y1)
		}(y, min(y+chunk, hi))
	}
	wg.Wait()
}

// cspell:ignore bilateral unsharp smoothstep finalizer
