package photogeometryutil

import (
	"bytes"
	"image"
	"image/color"
	"image/png"
	"math"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/photorenderutil"
)

// referenceSample is the bilinear sampler the geometry renderer carried
// before it moved onto photorenderutil.Photo.Sample (#4515), copied as it
// was. It pins the move to the same pixels, bit for bit.
func referenceSample(p *photorenderutil.Photo, x, y, gain float64) [4]float64 {
	w, h := p.Size()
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
		v := p.At(q.x, q.y)
		c[0] += float64(v.R) * q.w
		c[1] += float64(v.G) * q.w
		c[2] += float64(v.B) * q.w
		c[3] += float64(v.A) * q.w
	}
	return [4]float64{c[0] * gain, c[1] * gain, c[2] * gain, c[3]}
}

// referenceRender is warper.Render as it was, over referenceSample.
func referenceRender(wp *warper, dst *image.RGBA) {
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
					s := referenceSample(wp.p, ux, uy, gain)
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

// translucentPNG is a varied photo with an alpha channel, so the sampler's
// alpha and premultiplied colors are both exercised.
func translucentPNG(t *testing.T, w, h int) []byte {
	t.Helper()
	img := image.NewNRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			img.SetNRGBA(x, y, color.NRGBA{
				R: uint8(x * 255 / w), G: uint8(y * 255 / h),
				B: uint8((x*7 + y*13) % 256), A: uint8(64 + (x+y)%192),
			})
		}
	}
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// TestRenderMatchesThePrivateSampler renders full-size saves and previews
// through Photo.Sample and through the sampler the geometry package used to
// keep, and requires the same pixels from both.
func TestRenderMatchesThePrivateSampler(t *testing.T) {
	varied := image.NewRGBA(image.Rect(0, 0, 90, 60))
	for y := range 60 {
		for x := range 90 {
			varied.SetRGBA(x, y, color.RGBA{R: uint8(x * 255 / 90), G: uint8(y * 255 / 60), B: uint8((x * y) % 256), A: 255})
		}
	}
	photos := map[string]struct {
		name string
		b    []byte
	}{
		"jpeg upright":          {"a.jpg", exifJPEG(t, varied, 1)},
		"jpeg orientation 6":    {"a.jpg", exifJPEG(t, varied, 6)},
		"jpeg orientation 3":    {"a.jpg", exifJPEG(t, varied, 3)},
		"png with transparency": {"a.png", translucentPNG(t, 70, 50)},
	}
	geometries := map[string]Geometry{
		"keystone":       {Vertical: 0.6, Horizontal: -0.4},
		"lens":           {Distortion: 0.8, Vignette: -0.7},
		"corners":        {Corners: []Point{{0.1, 0.05}, {0.95, 0.1}, {0.9, 0.9}, {0.02, 0.97}}},
		"everything":     {Vertical: -0.5, Horizontal: 0.3, Distortion: -0.6, Vignette: 0.9, CropToClean: true},
		"pincushion out": {Distortion: -1, Vignette: 1},
	}
	for pn, photo := range photos {
		p, err := photorenderutil.Decode(bytes.NewReader(photo.b), photo.name)
		if err != nil {
			t.Fatalf("%s: %v", pn, err)
		}
		for gn, g := range geometries {
			for kind, out := range map[string]photorenderutil.Output{
				"save":    prepareFull(p, g),
				"preview": preparePreview(p, g, 24),
			} {
				wp := out.Renderer.(*warper)
				got := image.NewRGBA(image.Rect(0, 0, out.Width, out.Height))
				want := image.NewRGBA(got.Rect)
				wp.Render(got)
				referenceRender(wp, want)
				if !bytes.Equal(got.Pix, want.Pix) {
					t.Errorf("%s, %s, %s: rendered pixels differ from the private sampler's", pn, gn, kind)
				}
			}
		}
	}
}
