package photos

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"image"
	"image/color"
	"image/png"
	"math"
	"os"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// pattern is the fixed test image the Go and Dart tests share: busy enough
// that a blur or a block average changes every pixel it touches.
func pattern(w, h int) *image.RGBA {
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			img.SetRGBA(x, y, color.RGBA{
				R: uint8((x*37 + y*11) % 256),
				G: uint8((x*5 + y*53) % 256),
				B: uint8((x*x + y*7) % 256),
				A: 255,
			})
		}
	}
	return img
}

func retouchEncodePNG(t *testing.T, img image.Image) []byte {
	t.Helper()
	var b bytes.Buffer
	if err := png.Encode(&b, img); err != nil {
		t.Fatal(err)
	}
	return b.Bytes()
}

// retouchRender runs the whole pipeline on a PNG and decodes the result.
func retouchRender(t *testing.T, img image.Image, r Retouch) *image.RGBA {
	t.Helper()
	var out bytes.Buffer
	res, err := RenderRetouch(RenderRetouchParams{Source: bytes.NewReader(retouchEncodePNG(t, img)), Name: "p.png", Retouch: r, Dest: &out})
	if err != nil {
		t.Fatal(err)
	}
	if res.Format != "png" {
		t.Fatalf("format = %q, want png", res.Format)
	}
	got, err := png.Decode(&out)
	if err != nil {
		t.Fatal(err)
	}
	rgba := image.NewRGBA(got.Bounds())
	for y := got.Bounds().Min.Y; y < got.Bounds().Max.Y; y++ {
		for x := got.Bounds().Min.X; x < got.Bounds().Max.X; x++ {
			rgba.Set(x, y, got.At(x, y))
		}
	}
	return rgba
}

func rect(effect Effect, x0, y0, x1, y1, strength float64) Region {
	return Region{Effect: effect, Shape: ShapeRectangle, Points: []RetouchPoint{{x0, y0}, {x1, y1}}, Strength: strength}
}

func redEyeAt(x0, y0, x1, y1 float64) Region {
	return Region{Effect: EffectRedEye, Shape: ShapeEllipse, Points: []RetouchPoint{{x0, y0}, {x1, y1}}}
}

func cloneStroke(brush Brush, offX, offY float64, points ...RetouchPoint) Region {
	return Region{Effect: EffectClone, Shape: ShapeStroke, Points: points, Brush: &brush, Offset: &RetouchPoint{offX, offY}}
}

func healStroke(brush Brush, offX, offY float64, points ...RetouchPoint) Region {
	r := cloneStroke(brush, offX, offY, points...)
	r.Effect = EffectHeal
	return r
}

// background is a smooth photo, a gradient each way, standing in for skin
// or sky: a heal's patch from elsewhere on it is brighter or darker than the
// spot's surroundings by a fixed amount.
func background(w, h int) *image.RGBA {
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			img.SetRGBA(x, y, color.RGBA{R: uint8(60 + x/2), G: uint8(100 + y/3), B: uint8(140 + (x+y)/4), A: 255})
		}
	}
	return img
}

// TestHealBlendsASpotIntoTheBackground plants a dark spot of radius 6 on a
// gradient and heals it from a patch 30 pixels right and 10 down, which is
// brighter. Every pixel under the brush lands within 2 levels of the clean
// background, the tolerance of the gradient's own rounding, where a clone
// from the same patch would be 15 levels off, and nothing outside the
// brush's footprint changes.
func TestHealBlendsASpotIntoTheBackground(t *testing.T) {
	const w, h = 160, 120
	clean := background(w, h)
	spotted := background(w, h)
	const cx, cy = 60, 50
	for y := range h {
		for x := range w {
			if dx, dy := float64(x)+0.5-cx, float64(y)+0.5-cy; dx*dx+dy*dy < 36 {
				spotted.SetRGBA(x, y, color.RGBA{R: 20, G: 15, B: 10, A: 255})
			}
		}
	}
	// A radius of 12 pixels, at full weight to 7.2: past the spot's edge.
	brush := Brush{Size: 24.0 / w, Hardness: 0.6, Opacity: 1}
	at := RetouchPoint{cx / float64(w), cy / float64(h)}
	healed := retouchRender(t, spotted, Retouch{Regions: []Region{healStroke(brush, 30.0/w, 10.0/h, at)}})
	cloned := retouchRender(t, spotted, Retouch{Regions: []Region{cloneStroke(brush, 30.0/w, 10.0/h, at)}})

	worstClone := 0
	for y := range h {
		for x := range w {
			dx, dy := float64(x)+0.5-cx, float64(y)+0.5-cy
			got, want := healed.RGBAAt(x, y), clean.RGBAAt(x, y)
			if dx*dx+dy*dy >= 144 {
				if got != spotted.RGBAAt(x, y) {
					t.Fatalf("pixel (%d, %d) outside the brush = %v, want it unchanged", x, y, got)
				}
				continue
			}
			c := cloned.RGBAAt(x, y)
			for ch, pair := range [][3]uint8{{got.R, want.R, c.R}, {got.G, want.G, c.G}, {got.B, want.B, c.B}} {
				if d := int(pair[0]) - int(pair[1]); d < -2 || d > 2 {
					t.Fatalf("pixel (%d, %d) channel %d = %d, want %d within 2", x, y, ch, pair[0], pair[1])
				}
				if dx*dx+dy*dy < 36 {
					worstClone = max(worstClone, int(pair[2])-int(pair[1]), int(pair[1])-int(pair[2]))
				}
			}
		}
	}
	if worstClone < 10 {
		t.Fatalf("a clone from the same patch is at most %d levels off; the test needs a patch that differs", worstClone)
	}
}

// TestHealBandsMatchOneWholeRender checks the tiling with heals: one heals
// next to a blur, so its ring is read through the blur, and one heals over a
// clone. Band by band equals one whole retouchRender, with the ring read a few rows
// at a time and whole, and with clone sources kept and not.
func TestHealBandsMatchOneWholeRender(t *testing.T) {
	const w, h = 160, 220
	src := pattern(w, h)
	r := Retouch{Regions: []Region{
		rect(EffectBlur, 0.05, 0.3, 0.5, 0.6, 0.5),
		healStroke(Brush{Size: 0.12, Hardness: 0.3, Opacity: 1}, 0.3, -0.2, RetouchPoint{0.2, 0.62}, RetouchPoint{0.4, 0.75}),
		cloneStroke(Brush{Size: 0.1, Hardness: 0.7, Opacity: 1}, 0.05, 0.02, RetouchPoint{0.6, 0.4}, RetouchPoint{0.8, 0.5}),
		healStroke(Brush{Size: 0.08, Hardness: 0.5, Opacity: 0.8}, -0.4, 0.1, RetouchPoint{0.7, 0.45}, RetouchPoint{0.75, 0.48}),
	}}
	photo := decodeForTest(t, src)
	whole := image.NewRGBA(image.Rect(0, 0, w, h))
	prepare(context.Background(), photo, r).Renderer.Render(whole)
	if bytes.Equal(whole.Pix, src.Pix) {
		t.Fatal("the edit changed nothing")
	}

	origKeep, origRows := maxSourcePixels, healStatRows
	t.Cleanup(func() { maxSourcePixels, healStatRows = origKeep, origRows })
	for _, rows := range []int{origRows, 3} {
		for _, keep := range []int64{origKeep, 0} {
			maxSourcePixels, healStatRows = keep, rows
			for _, band := range []image.Rectangle{image.Rect(0, 0, w, 7), image.Rect(0, 0, 9, h)} {
				out := prepare(context.Background(), photo, r)
				got := image.NewRGBA(whole.Rect)
				for off := 0; ; off++ {
					r := band.Add(image.Pt(band.Dx()*off*boolInt(band.Dx() < w), band.Dy()*off*boolInt(band.Dy() < h))).Intersect(whole.Rect)
					if r.Empty() {
						break
					}
					out.Renderer.Render(got.SubImage(r).(*image.RGBA))
				}
				if !bytes.Equal(got.Pix, whole.Pix) {
					t.Fatalf("bands of %v, ring rows %d, keeping %d source pixels, differ from the whole retouchRender", band.Size(), rows, keep)
				}
			}
		}
	}
}

// TestHealCanceledWhilePrimingWritesNothing cancels before the ring is read:
// the band is left as it was, and a later retouchRender with a live context primes
// and heals.
func TestHealCanceledWhilePrimingWritesNothing(t *testing.T) {
	const w, h = 64, 48
	src := pattern(w, h)
	photo := decodeForTest(t, src)
	r := Retouch{Regions: []Region{healStroke(Brush{Size: 0.2, Hardness: 0.5, Opacity: 1}, 0.4, 0, RetouchPoint{0.3, 0.5})}}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	dst := image.NewRGBA(src.Rect)
	prepare(ctx, photo, r).Renderer.Render(dst)
	if !bytes.Equal(dst.Pix, make([]byte, len(dst.Pix))) {
		t.Fatal("a canceled retouchRender wrote pixels")
	}
	prepare(context.Background(), photo, r).Renderer.Render(dst)
	if bytes.Equal(dst.Pix, src.Pix) {
		t.Fatal("the heal changed nothing")
	}
}

// TestCloneCopiesUnderTheBrushOnly paints a feathered clone stroke on the
// shared pattern and checks every pixel against the copy worked out in
// floating point, from the distance to the stroke: within one level under
// the brush, which is the rounding of the weight to 1/256 and of the blend,
// and unchanged outside its footprint.
func TestCloneCopiesUnderTheBrushOnly(t *testing.T) {
	t.Parallel()
	const w, h = 200, 120
	src := pattern(w, h)
	brush := Brush{Size: 0.1, Hardness: 0.4, Opacity: 0.8}
	region := cloneStroke(brush, 0.4, -0.25, RetouchPoint{0.15, 0.5}, RetouchPoint{0.3, 0.6}, RetouchPoint{0.45, 0.55})
	got := retouchRender(t, src, Retouch{Regions: []Region{region}})

	radius := brush.Size * w / 2
	core := brush.Hardness * radius
	dx, dy := 80, -30
	path := [][2]float64{{30, 60}, {60, 72}, {90, 66}}
	copied, full := 0, 0
	for y := range h {
		for x := range w {
			px, py := float64(x)+0.5, float64(y)+0.5
			d := math.Inf(1)
			for i := 1; i < len(path); i++ {
				d = math.Min(d, segmentDistance(px, py, path[i-1], path[i]))
			}
			s, g := src.RGBAAt(x, y), got.RGBAAt(x, y)
			if d >= radius || y+dy < 0 {
				if g != s {
					t.Fatalf("pixel (%d, %d) outside the brush = %v, want %v", x, y, g, s)
				}
				continue
			}
			a := brush.Opacity * math.Min(1, (radius-d)/(radius-core))
			c := src.RGBAAt(x+dx, y+dy)
			for ch, pair := range [][2]uint8{{s.R, c.R}, {s.G, c.G}, {s.B, c.B}} {
				want := float64(pair[0])*(1-a) + float64(pair[1])*a
				have := float64([]uint8{g.R, g.G, g.B}[ch])
				if math.Abs(have-want) > 1 {
					t.Fatalf("pixel (%d, %d) channel %d = %v, want %.2f within 1", x, y, ch, have, want)
				}
			}
			copied++
			if d <= core {
				full++
			}
		}
	}
	if copied < 1500 || full < 500 {
		t.Fatalf("the brush covered %d pixels, %d at full weight; want both many", copied, full)
	}
}

// segmentDistance is how far (px, py) lies from the segment a to b.
func segmentDistance(px, py float64, a, b [2]float64) float64 {
	ex, ey := b[0]-a[0], b[1]-a[1]
	t := ((px-a[0])*ex + (py-a[1])*ey) / (ex*ex + ey*ey)
	t = math.Min(math.Max(t, 0), 1)
	return math.Hypot(px-(a[0]+t*ex), py-(a[1]+t*ey))
}

// TestCloneHardBrushCopiesExactly checks a hard, opaque dab: every pixel
// whose center is inside the circle becomes the pixel the offset away, and
// a source past the photo's edge leaves a pixel as it was.
func TestCloneHardBrushCopiesExactly(t *testing.T) {
	t.Parallel()
	const w, h = 100, 80
	src := pattern(w, h)
	region := cloneStroke(Brush{Size: 0.2, Hardness: 1, Opacity: 1}, 0.5, 0, RetouchPoint{0.6, 0.5})
	got := retouchRender(t, src, Retouch{Regions: []Region{region}})
	for y := range h {
		for x := range w {
			dx, dy := float64(x)+0.5-60, float64(y)+0.5-40
			want := src.RGBAAt(x, y)
			if dx*dx+dy*dy < 100 && x+50 < w {
				want = src.RGBAAt(x+50, y)
			}
			if g := got.RGBAAt(x, y); g != want {
				t.Fatalf("pixel (%d, %d) = %v, want %v", x, y, g, want)
			}
		}
	}
}

// TestCloneBandsMatchOneWholeRender checks the tiling with clones: one copies
// out of a blur far away, a second copies over its own path, and a blur over
// both reads what they left. Band by band equals one whole retouchRender, with each
// clone's source kept from band to band and with none kept.
func TestCloneBandsMatchOneWholeRender(t *testing.T) {
	const w, h = 160, 220
	src := pattern(w, h)
	r := Retouch{Regions: []Region{
		rect(EffectBlur, 0.05, 0.6, 0.5, 0.95, 0.5),
		cloneStroke(Brush{Size: 0.15, Hardness: 0.3, Opacity: 0.9}, 0.1, 0.65, RetouchPoint{0.1, 0.1}, RetouchPoint{0.5, 0.2}, RetouchPoint{0.3, 0.3}),
		cloneStroke(Brush{Size: 0.1, Hardness: 0.7, Opacity: 1}, 0.05, 0.02, RetouchPoint{0.6, 0.4}, RetouchPoint{0.8, 0.5}),
		{Effect: EffectBlur, Shape: ShapeEllipse, Points: []RetouchPoint{{0.2, 0.15}, {0.9, 0.55}}, Strength: 0.2},
	}}
	photo := decodeForTest(t, src)
	whole := image.NewRGBA(image.Rect(0, 0, w, h))
	prepare(context.Background(), photo, r).Renderer.Render(whole)
	if bytes.Equal(whole.Pix, src.Pix) {
		t.Fatal("the edit changed nothing")
	}

	orig := maxSourcePixels
	t.Cleanup(func() { maxSourcePixels = orig })
	for _, keep := range []int64{orig, 0} {
		maxSourcePixels = keep
		for _, band := range []image.Rectangle{image.Rect(0, 0, w, 7), image.Rect(0, 0, 9, h)} {
			out := prepare(context.Background(), photo, r)
			got := image.NewRGBA(whole.Rect)
			for off := 0; ; off++ {
				r := band.Add(image.Pt(band.Dx()*off*boolInt(band.Dx() < w), band.Dy()*off*boolInt(band.Dy() < h))).Intersect(whole.Rect)
				if r.Empty() {
					break
				}
				out.Renderer.Render(got.SubImage(r).(*image.RGBA))
			}
			if !bytes.Equal(got.Pix, whole.Pix) {
				t.Fatalf("bands of %v, keeping %d source pixels, differ from the whole retouchRender", band.Size(), keep)
			}
		}
	}
}

// TestRedEyeOnlyTouchesRedPixelsInside draws two red pupils on the shared
// pattern, one inside the ellipse and one outside it: only the red-dominant
// pixels inside lose their red, to the mean of their green and blue.
func TestRedEyeOnlyTouchesRedPixelsInside(t *testing.T) {
	t.Parallel()
	const w, h = 200, 120
	src := pattern(w, h)
	pupil := func(cx, cy int) {
		for y := cy - 12; y <= cy+12; y++ {
			for x := cx - 12; x <= cx+12; x++ {
				if (x-cx)*(x-cx)+(y-cy)*(y-cy) <= 144 {
					src.SetRGBA(x, y, color.RGBA{R: 200, G: 40, B: 50, A: 255})
				}
			}
		}
	}
	pupil(50, 60)
	pupil(150, 60)
	region := redEyeAt(0.1, 0.2, 0.4, 0.8)
	got := retouchRender(t, src, Retouch{Regions: []Region{region}})
	o, _ := newOp(region, w, h, nil, 0)
	fixed, kept := 0, 0
	for y := range h {
		for x := range w {
			s, g := src.RGBAAt(x, y), got.RGBAAt(x, y)
			want := s
			if o.inside(x, y) && s.R > 60 && 2*int(s.R) > 3*int(max(s.G, s.B)) {
				want.R = uint8((int(s.G) + int(s.B)) / 2)
				fixed++
			} else if o.inside(x, y) {
				kept++
			}
			if g != want {
				t.Fatalf("pixel (%d, %d) = %v, want %v (from %v)", x, y, g, want, s)
			}
		}
	}
	if fixed < 400 || kept < 1000 {
		t.Fatalf("fixed %d red pixels and kept %d others inside, want both many", fixed, kept)
	}
	if p := got.RGBAAt(50, 60); p != (color.RGBA{R: 45, G: 40, B: 50, A: 255}) {
		t.Fatalf("the pupil inside = %v, want its red at the mean of green and blue", p)
	}
	if p := got.RGBAAt(150, 60); p != (color.RGBA{R: 200, G: 40, B: 50, A: 255}) {
		t.Fatalf("the pupil outside = %v, want it as it was", p)
	}
}

func TestPixelateIsBlockAverages(t *testing.T) {
	t.Parallel()
	const w, h = 300, 200
	src := pattern(w, h)
	region := rect(EffectPixelate, 0.1, 0.15, 0.7, 0.9, 0)
	got := retouchRender(t, src, Retouch{Regions: []Region{region}})

	bounds := image.Rect(30, 30, 210, 180)
	block := BlockSize(w, bounds.Dx(), bounds.Dy(), 0)
	if block < 2 {
		t.Fatalf("block = %d", block)
	}
	for y := range h {
		for x := range w {
			want := src.RGBAAt(x, y)
			if (image.Point{X: x, Y: y}).In(bounds) {
				cell := image.Rect(x/block*block, y/block*block, x/block*block+block, y/block*block+block).Intersect(src.Rect)
				var sum [3]int
				for cy := cell.Min.Y; cy < cell.Max.Y; cy++ {
					for cx := cell.Min.X; cx < cell.Max.X; cx++ {
						p := src.RGBAAt(cx, cy)
						sum[0] += int(p.R)
						sum[1] += int(p.G)
						sum[2] += int(p.B)
					}
				}
				n := cell.Dx() * cell.Dy()
				want = color.RGBA{R: uint8((sum[0] + n/2) / n), G: uint8((sum[1] + n/2) / n), B: uint8((sum[2] + n/2) / n), A: 255}
			}
			if g := got.RGBAAt(x, y); g != want {
				t.Fatalf("pixel (%d, %d) = %v, want %v", x, y, g, want)
			}
		}
	}
}

func TestEffectsChangeNothingOutsideTheirShape(t *testing.T) {
	t.Parallel()
	const w, h = 240, 180
	src := pattern(w, h)
	shapes := []Region{
		{Shape: ShapeEllipse, Points: []RetouchPoint{{0.2, 0.2}, {0.6, 0.7}}},
		{Shape: ShapeFreehand, Points: []RetouchPoint{{0.5, 0.1}, {0.9, 0.5}, {0.6, 0.95}, {0.3, 0.6}}},
		{Shape: ShapeRectangle, Points: []RetouchPoint{{0.9, 0.9}, {0.4, 0.3}}},
	}
	for _, effect := range []Effect{EffectBlur, EffectPixelate} {
		for _, region := range shapes {
			region.Effect = effect
			t.Run(string(effect)+"/"+string(region.Shape), func(t *testing.T) {
				got := retouchRender(t, src, Retouch{Regions: []Region{region}})
				o, _ := newOp(region, w, h, nil, 0)
				changed := 0
				for y := range h {
					for x := range w {
						same := got.RGBAAt(x, y) == src.RGBAAt(x, y)
						if !o.inside(x, y) && !same {
							t.Fatalf("pixel (%d, %d) outside the shape changed", x, y)
						}
						if !same {
							changed++
						}
					}
				}
				if changed < 1000 {
					t.Fatalf("only %d pixels changed inside the shape", changed)
				}
			})
		}
	}
}

// TestBandsMatchOneWholeRender checks the tiling: a stack of overlapping
// regions rendered band by band, in both orientations of band, is what one
// retouchRender of the whole photo gives.
func TestBandsMatchOneWholeRender(t *testing.T) {
	t.Parallel()
	const w, h = 160, 220
	src := pattern(w, h)
	r := Retouch{Regions: []Region{
		rect(EffectBlur, 0.1, 0.1, 0.6, 0.5, 0.5),
		rect(EffectPixelate, 0.4, 0.3, 0.9, 0.8, 0.2),
		{Effect: EffectBlur, Shape: ShapeEllipse, Points: []RetouchPoint{{0.2, 0.45}, {0.8, 0.95}}, Strength: 1},
	}}
	photo := decodeForTest(t, src)
	out := prepare(context.Background(), photo, r)
	whole := image.NewRGBA(image.Rect(0, 0, w, h))
	out.Renderer.Render(whole)

	for _, band := range []image.Rectangle{image.Rect(0, 0, w, 7), image.Rect(0, 0, 9, h)} {
		got := image.NewRGBA(whole.Rect)
		for off := 0; ; off++ {
			r := band.Add(image.Pt(band.Dx()*off*boolInt(band.Dx() < w), band.Dy()*off*boolInt(band.Dy() < h))).Intersect(whole.Rect)
			if r.Empty() {
				break
			}
			out.Renderer.Render(got.SubImage(r).(*image.RGBA))
		}
		if !bytes.Equal(got.Pix, whole.Pix) {
			t.Fatalf("bands of %v differ from the whole retouchRender", band.Size())
		}
	}
}

func boolInt(b bool) int {
	if b {
		return 1
	}
	return 0
}

func decodeForTest(t *testing.T, img image.Image) *LoadedPhoto {
	t.Helper()
	p, err := Decode(bytes.NewReader(retouchEncodePNG(t, img)), "p.png")
	if err != nil {
		t.Fatal(err)
	}
	return p
}

// TestBlurFloorErasesDetail checks the redaction floor: fine black and white
// stripes, the stand-in for text, come out of the weakest blur as an even
// gray.
func TestBlurFloorErasesDetail(t *testing.T) {
	t.Parallel()
	const w, h = 400, 300
	src := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			v := uint8(0)
			if (x/3)%2 == 0 {
				v = 255
			}
			src.SetRGBA(x, y, color.RGBA{R: v, G: v, B: v, A: 255})
		}
	}
	region := rect(EffectBlur, 0.25, 0.4, 0.75, 0.6, 0)
	got := retouchRender(t, src, Retouch{Regions: []Region{region}})
	lo, hi := 255, 0
	for y := 130; y < 170; y++ {
		for x := 120; x < 280; x++ {
			v := int(got.RGBAAt(x, y).R)
			lo, hi = min(lo, v), max(hi, v)
		}
	}
	if hi-lo > 8 {
		t.Fatalf("the blurred stripes still range over %d levels", hi-lo)
	}
}

func TestStrengthFloorsAndCeilings(t *testing.T) {
	t.Parallel()
	if s := BlurSigma(4000, 1000, 60, 0); s != 16 {
		t.Errorf("a text line's sigma = %v, want the long-side floor 16", s)
	}
	if s := BlurSigma(4000, 400, 400, 0); s != 50 {
		t.Errorf("a face's sigma = %v, want an eighth of it, 50", s)
	}
	if s := BlurSigma(4000, 4000, 3000, 1); s != 120 {
		t.Errorf("the whole photo's sigma = %v, want the ceiling 120", s)
	}
	if b := BlockSize(4000, 400, 400, 0); b != 67 {
		t.Errorf("a face's block = %d, want a sixth of it, 67", b)
	}
	if b := BlockSize(100, 10, 10, 0); b != 2 {
		t.Errorf("a tiny block = %d, want 2", b)
	}
	if a, b := BlurSigma(4000, 400, 400, 0), BlurSigma(4000, 400, 400, 0.5); b <= a {
		t.Errorf("strength did not raise sigma: %v then %v", a, b)
	}
}

func TestBoxRadiiApproximateSigma(t *testing.T) {
	t.Parallel()
	for _, sigma := range []float64{2, 5.5, 16, 120} {
		var variance float64
		for _, r := range boxRadii(sigma) {
			size := float64(2*r + 1)
			variance += (size*size - 1) / 12
		}
		if got := math.Sqrt(variance); math.Abs(got-sigma) > 0.6 {
			t.Errorf("sigma %v: boxes give %v", sigma, got)
		}
	}
}

func TestRetouchValidate(t *testing.T) {
	ok := rect(EffectBlur, 0.1, 0.1, 0.2, 0.2, 0.5)
	for name, r := range map[string]Retouch{
		"empty":        {},
		"effect":       {Regions: []Region{{Effect: "sharpen", Shape: ShapeRectangle, Points: ok.Points}}},
		"shape":        {Regions: []Region{{Effect: EffectBlur, Shape: "star", Points: ok.Points}}},
		"rect points":  {Regions: []Region{{Effect: EffectBlur, Shape: ShapeRectangle, Points: ok.Points[:1]}}},
		"red eye rect": {Regions: []Region{rect(EffectRedEye, 0.1, 0.1, 0.2, 0.2, 0)}},
		"freehand":     {Regions: []Region{{Effect: EffectBlur, Shape: ShapeFreehand, Points: ok.Points}}},
		"strength":     {Regions: []Region{rect(EffectBlur, 0.1, 0.1, 0.2, 0.2, 1.5)}},
		"outside":      {Regions: []Region{rect(EffectBlur, -0.1, 0.1, 0.2, 0.2, 0)}},
		"nan":          {Regions: []Region{rect(EffectBlur, math.NaN(), 0.1, 0.2, 0.2, 0)}},
		"many regions": {Regions: make([]Region, MaxRegions+1)},
		"clone rect":   {Regions: []Region{{Effect: EffectClone, Shape: ShapeRectangle, Points: ok.Points, Brush: &Brush{Size: 0.1}, Offset: &RetouchPoint{}}}},
		"blur stroke":  {Regions: []Region{{Effect: EffectBlur, Shape: ShapeStroke, Points: ok.Points}}},
		"clone brush":  {Regions: []Region{{Effect: EffectClone, Shape: ShapeStroke, Points: ok.Points, Offset: &RetouchPoint{}}}},
		"clone offset": {Regions: []Region{{Effect: EffectClone, Shape: ShapeStroke, Points: ok.Points, Brush: &Brush{Size: 0.1}}}},
		"brush size":   {Regions: []Region{cloneStroke(Brush{Size: 0.5}, 0.1, 0.1, ok.Points...)}},
		"brush zero":   {Regions: []Region{cloneStroke(Brush{}, 0.1, 0.1, ok.Points...)}},
		"opacity":      {Regions: []Region{cloneStroke(Brush{Size: 0.1, Opacity: 2}, 0.1, 0.1, ok.Points...)}},
		"far offset":   {Regions: []Region{cloneStroke(Brush{Size: 0.1}, 1.5, 0.1, ok.Points...)}},
		"blur brush":   {Regions: []Region{{Effect: EffectBlur, Shape: ShapeRectangle, Points: ok.Points, Brush: &Brush{Size: 0.1}}}},
		"no stroke":    {Regions: []Region{cloneStroke(Brush{Size: 0.1}, 0.1, 0.1)}},
		"heal ellipse": {Regions: []Region{{Effect: EffectHeal, Shape: ShapeEllipse, Points: ok.Points, Brush: &Brush{Size: 0.1}, Offset: &RetouchPoint{}}}},
		"heal brush":   {Regions: []Region{{Effect: EffectHeal, Shape: ShapeStroke, Points: ok.Points, Offset: &RetouchPoint{}}}},
		"heal offset":  {Regions: []Region{healStroke(Brush{Size: 0.1}, 0.1, -1.5, ok.Points...)}},
	} {
		if err := r.Validate(); !errors.Is(err, ErrInvalidRetouch) {
			t.Errorf("%s: Validate = %v, want ErrInvalidRetouch", name, err)
		}
	}
	dab := cloneStroke(Brush{Size: 0.1, Hardness: 0.5, Opacity: 1}, -0.2, 0.3, RetouchPoint{0.5, 0.5})
	heal := healStroke(Brush{Size: 0.05, Hardness: 0.5, Opacity: 1}, 0.1, 0, RetouchPoint{0.5, 0.5}, RetouchPoint{0.52, 0.5})
	if err := (Retouch{Regions: []Region{ok, dab, heal}}).Validate(); err != nil {
		t.Errorf("Validate = %v", err)
	}
}

// retouchVectorFile is testdata/retouch_vectors.json, which the quark_widgets
// PhotoRetouchRenderer test reads too, so the preview and the save agree
// pixel for pixel.
type retouchVectorFile struct {
	Width  int                 `json:"width"`
	Height int                 `json:"height"`
	Cases  []retouchVectorCase `json:"cases"`
}

type retouchVectorCase struct {
	Name    string  `json:"name"`
	Retouch Retouch `json:"retouch"`
	// RGBA is the expected result, base64.
	RGBA string `json:"rgba"`
}

func vectorCases() []retouchVectorCase {
	return []retouchVectorCase{
		{Name: "blur rectangle", Retouch: Retouch{Regions: []Region{rect(EffectBlur, 0.1, 0.2, 0.7, 0.8, 0.3)}}},
		{Name: "pixelate ellipse", Retouch: Retouch{Regions: []Region{{Effect: EffectPixelate, Shape: ShapeEllipse, Points: []RetouchPoint{{0.15, 0.1}, {0.85, 0.75}}, Strength: 0.6}}}},
		{Name: "freehand blur over pixelate", Retouch: Retouch{Regions: []Region{
			rect(EffectPixelate, 0, 0, 0.6, 0.6, 0),
			{Effect: EffectBlur, Shape: ShapeFreehand, Points: []RetouchPoint{{0.3, 0.05}, {0.95, 0.4}, {0.5, 0.95}, {0.05, 0.5}, {0.6, 0.5}}, Strength: 1},
		}}},
		{Name: "red eye ellipse", Retouch: Retouch{Regions: []Region{redEyeAt(0.1, 0.05, 0.9, 0.95)}}},
		{Name: "red eye over pixelate", Retouch: Retouch{Regions: []Region{
			rect(EffectPixelate, 0.3, 0.3, 1, 1, 0.4),
			redEyeAt(0.4, 0.2, 0.95, 0.9),
		}}},
		{Name: "clone hard stroke", Retouch: Retouch{Regions: []Region{
			cloneStroke(Brush{Size: 0.2, Hardness: 1, Opacity: 1}, 0.45, 0.1, RetouchPoint{0.1, 0.2}, RetouchPoint{0.3, 0.7}),
		}}},
		{Name: "clone feathered over pixelate", Retouch: Retouch{Regions: []Region{
			rect(EffectPixelate, 0.5, 0, 1, 1, 0.3),
			cloneStroke(Brush{Size: 0.25, Hardness: 0.2, Opacity: 0.7}, 0.5, -0.05, RetouchPoint{0.05, 0.3}, RetouchPoint{0.25, 0.5}, RetouchPoint{0.15, 0.85}),
		}}},
		{Name: "clone over its own path", Retouch: Retouch{Regions: []Region{
			cloneStroke(Brush{Size: 0.15, Hardness: 0.5, Opacity: 1}, 0.04, 0.03, RetouchPoint{0.2, 0.2}, RetouchPoint{0.8, 0.3}, RetouchPoint{0.5, 0.9}),
		}}},
		{Name: "heal feathered dab", Retouch: Retouch{Regions: []Region{
			healStroke(Brush{Size: 0.2, Hardness: 0.4, Opacity: 1}, 0.35, 0.2, RetouchPoint{0.3, 0.4}),
		}}},
		{Name: "heal stroke beside a blur", Retouch: Retouch{Regions: []Region{
			rect(EffectBlur, 0, 0, 0.5, 0.45, 0.2),
			healStroke(Brush{Size: 0.15, Hardness: 0.6, Opacity: 0.9}, 0.4, 0.1, RetouchPoint{0.2, 0.55}, RetouchPoint{0.4, 0.6}, RetouchPoint{0.3, 0.7}),
		}}},
		{Name: "heal off the edge", Retouch: Retouch{Regions: []Region{
			healStroke(Brush{Size: 0.25, Hardness: 0, Opacity: 0.7}, -0.3, -0.1, RetouchPoint{0.5, 0.1}, RetouchPoint{0.9, 0.05}),
		}}},
	}
}

func TestSharedVectors(t *testing.T) {
	const path = "testdata/retouch_vectors.json"
	const w, h = 48, 36
	src := pattern(w, h)
	photo := decodeForTest(t, src)
	file := retouchVectorFile{Width: w, Height: h}
	for _, c := range vectorCases() {
		dst := image.NewRGBA(src.Rect)
		prepare(context.Background(), photo, c.Retouch).Renderer.Render(dst)
		c.RGBA = base64.StdEncoding.EncodeToString(dst.Pix)
		file.Cases = append(file.Cases, c)
	}
	if os.Getenv("UPDATE_VECTORS") != "" {
		data, err := json.MarshalIndent(file, "", "  ")
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, append(data, '\n'), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("%v (UPDATE_VECTORS=1 writes it)", err)
	}
	var want retouchVectorFile
	if err := json.Unmarshal(data, &want); err != nil {
		t.Fatal(err)
	}
	if len(want.Cases) != len(file.Cases) {
		t.Fatalf("%s has %d cases, want %d", path, len(want.Cases), len(file.Cases))
	}
	for i, c := range file.Cases {
		if want.Cases[i].RGBA != c.RGBA {
			t.Errorf("%s: the retouchRender differs from %s", c.Name, path)
		}
	}
}

func TestOverlappingBlursDoNotRerenderPerBand(t *testing.T) {
	t.Parallel()
	const w, h = 160, 220
	src := pattern(w, h)
	r := Retouch{Regions: []Region{
		rect(EffectBlur, 0.05, 0.05, 0.95, 0.95, 1),
		rect(EffectBlur, 0.1, 0.1, 0.9, 0.9, 1),
		rect(EffectBlur, 0.15, 0.15, 0.85, 0.85, 1),
		rect(EffectBlur, 0.2, 0.2, 0.8, 0.8, 1),
	}}
	photo := decodeForTest(t, src)

	whole := image.NewRGBA(image.Rect(0, 0, w, h))
	prepare(context.Background(), photo, r).Renderer.Render(whole)

	out := prepare(context.Background(), photo, r)
	rt := out.Renderer.(*retoucher)
	calls := 0
	for i := range rt.ops {
		orig := rt.ops[i].apply
		rt.ops[i].apply = func(ctx context.Context, buf *image.RGBA, target image.Rectangle, scratch *[]byte) {
			calls++
			orig(ctx, buf, target, scratch)
		}
	}

	got := image.NewRGBA(whole.Rect)
	const bandH = 16
	for y := 0; y < h; y += bandH {
		band := image.Rect(0, y, w, min(y+bandH, h))
		out.Renderer.Render(got.SubImage(band).(*image.RGBA))
	}
	if !bytes.Equal(got.Pix, whole.Pix) {
		t.Fatal("banded overlapping blurs differ from whole retouchRender")
	}
	if calls != len(rt.ops) {
		t.Fatalf("overlapping blurs ran ops %d times across bands, want %d (once each)", calls, len(rt.ops))
	}
}

func TestOverlappingBlursBoundWorkingMemory(t *testing.T) {
	const w, h = 160, 220
	origCap := maxWorkingPixels
	// Cap working memory to 60 rows (9,600 pixels = 38.4 KiB), smaller than the
	// full 160x220 (35,200 pixels) photo.
	maxWorkingPixels = w * 60
	t.Cleanup(func() { maxWorkingPixels = origCap })

	src := pattern(w, h)
	regions := make([]Region, 16)
	for i := range regions {
		regions[i] = rect(EffectBlur, 0, 0, 1, 1, 1)
	}
	photo := decodeForTest(t, src)
	out := prepare(context.Background(), photo, Retouch{Regions: regions})
	rt := out.Renderer.(*retoucher)

	got := image.NewRGBA(image.Rect(0, 0, w, h))
	const bandH = 16
	for y := 0; y < h; y += bandH {
		band := image.Rect(0, y, w, min(y+bandH, h))
		out.Renderer.Render(got.SubImage(band).(*image.RGBA))
	}
	limitBytes := int(4 * maxWorkingPixels)
	if cap(rt.buf) > limitBytes {
		t.Fatalf("buf grew to %d bytes, want <= %d", cap(rt.buf), limitBytes)
	}
	if cap(rt.scratch) > limitBytes {
		t.Fatalf("scratch grew to %d bytes, want <= %d", cap(rt.scratch), limitBytes)
	}
	if bytes.Equal(got.Pix, src.Pix) {
		t.Fatal("bounded retouchRender left the photo unchanged")
	}
}

func TestRenderAbortsMidRenderOnCancel(t *testing.T) {
	t.Parallel()
	const w, h = 160, 220
	src := pattern(w, h)
	r := Retouch{Regions: []Region{
		rect(EffectBlur, 0.1, 0.1, 0.9, 0.9, 1),
		rect(EffectBlur, 0.1, 0.1, 0.9, 0.9, 1),
		rect(EffectBlur, 0.1, 0.1, 0.9, 0.9, 1),
		rect(EffectBlur, 0.1, 0.1, 0.9, 0.9, 1),
	}}
	photo := decodeForTest(t, src)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	out := prepare(ctx, photo, r)
	rt := out.Renderer.(*retoucher)
	ran := 0
	for i := range rt.ops {
		orig := rt.ops[i].apply
		rt.ops[i].apply = func(c context.Context, buf *image.RGBA, target image.Rectangle, scratch *[]byte) {
			ran++
			cancel()
			orig(c, buf, target, scratch)
		}
	}
	var dest bytes.Buffer
	_, err := Encode(EncodeParams{
		Ctx: ctx, LoadedPhoto: photo, Output: out, Dest: &dest,
	})
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("Encode after mid-retouchRender cancel = %v, want context.Canceled", err)
	}
	if ran != 1 {
		t.Fatalf("ran %d ops after cancel, want 1", ran)
	}
}

func TestRenderAbortsOnCanceledContext(t *testing.T) {
	t.Parallel()
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	var dest bytes.Buffer
	_, err := RenderRetouch(RenderRetouchParams{
		Ctx:     ctx,
		Source:  bytes.NewReader(retouchEncodePNG(t, pattern(32, 32))),
		Name:    "a.png",
		Retouch: Retouch{Regions: []Region{rect(EffectBlur, 0.1, 0.1, 0.9, 0.9, 0)}},
		Dest:    &dest,
	})
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("Render with canceled context = %v, want context.Canceled", err)
	}
}

func TestSaveAbortsOnCanceledContext(t *testing.T) {
	t.Parallel()
	fsys, err := vfstest.NewLocalVFS(t.TempDir(), "files")
	if err != nil {
		t.Fatal(err)
	}
	src := retouchEncodePNG(t, pattern(64, 64))
	if err := fsys.Write(context.Background(), "a.png", bytes.NewReader(src), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	_, err = SaveRetouch(SaveRetouchParams{
		Ctx:     ctx,
		FS:      fsys,
		Store:   NewEditStore(),
		Path:    "a.png",
		AsCopy:  true,
		Retouch: Retouch{Regions: []Region{rect(EffectBlur, 0.1, 0.1, 0.9, 0.9, 0.5)}},
	})
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("Save with canceled context = %v, want context.Canceled", err)
	}
}

// cloneStrokesBudget stops a render in
// TestCloneManyOverlappingStrokesStayLinearAndBounded that hangs. The op counts
// prove the work stays bounded, so two minutes is only a stop, far above the
// seconds a render takes on a busy runner (#5685). Under -race the budget is
// dropped, since the detector alone slows a render about tenfold (#4652).
func cloneStrokesBudget() (context.Context, context.CancelFunc) {
	if raceEnabled {
		return context.WithCancel(context.Background())
	}
	return context.WithTimeout(context.Background(), 2*time.Minute)
}

// countOps wraps every op of rt and returns the running total of applies.
func countOps(rt *retoucher) *int {
	calls := new(int)
	for i := range rt.ops {
		orig := rt.ops[i].apply
		rt.ops[i].apply = func(c context.Context, buf *image.RGBA, target image.Rectangle, scratch *[]byte) {
			*calls++
			orig(c, buf, target, scratch)
		}
	}
	return calls
}

func TestCloneManyOverlappingStrokesStayLinearAndBounded(t *testing.T) {
	const w, h = 160, 220
	src := pattern(w, h)
	photo := decodeForTest(t, src)
	regions := make([]Region, MaxRegions)
	for i := range regions {
		offY := 0.35
		if i%2 == 1 {
			offY = -0.35
		}
		regions[i] = cloneStroke(
			Brush{Size: 0.2, Hardness: 0.5, Opacity: 0.8},
			0, offY,
			RetouchPoint{0.15, 0.15}, RetouchPoint{0.85, 0.85},
		)
	}
	r := Retouch{Regions: regions}

	t.Run("cached within working budget", func(t *testing.T) {
		origSource := maxSourcePixels
		maxSourcePixels = 0
		t.Cleanup(func() { maxSourcePixels = origSource })

		ctx, cancel := cloneStrokesBudget()
		defer cancel()

		whole := image.NewRGBA(image.Rect(0, 0, w, h))
		prepare(ctx, photo, r).Renderer.Render(whole)
		if err := ctx.Err(); err != nil {
			t.Fatalf("whole retouchRender did not finish in time: %v", err)
		}

		out := prepare(ctx, photo, r)
		rt := out.Renderer.(*retoucher)
		calls := countOps(rt)

		got := image.NewRGBA(whole.Rect)
		const bandH = 16
		for y := 0; y < h; y += bandH {
			band := image.Rect(0, y, w, min(y+bandH, h))
			out.Renderer.Render(got.SubImage(band).(*image.RGBA))
		}
		if err := ctx.Err(); err != nil {
			t.Fatalf("banded retouchRender did not finish in time: %v", err)
		}
		if !bytes.Equal(got.Pix, whole.Pix) {
			t.Fatal("banded overlapping clones differ from whole retouchRender")
		}
		if *calls != len(rt.ops) {
			t.Fatalf("overlapping clones ran ops %d times across bands, want %d (once each)", *calls, len(rt.ops))
		}
		if rt.sources != nil {
			t.Fatal("rt.sources was not released after populating rt.cached")
		}
	})

	t.Run("working memory capped and uncached sources", func(t *testing.T) {
		origCap := maxWorkingPixels
		origSource := maxSourcePixels
		maxWorkingPixels = w * 40
		maxSourcePixels = 0
		t.Cleanup(func() {
			maxWorkingPixels = origCap
			maxSourcePixels = origSource
		})

		ctx, cancel := cloneStrokesBudget()
		defer cancel()

		out := prepare(ctx, photo, r)
		rt := out.Renderer.(*retoucher)
		calls := countOps(rt)
		got := image.NewRGBA(image.Rect(0, 0, w, h))
		const bandH = 16
		for y := 0; y < h; y += bandH {
			band := image.Rect(0, y, w, min(y+bandH, h))
			out.Renderer.Render(got.SubImage(band).(*image.RGBA))
		}
		if err := ctx.Err(); err != nil {
			t.Fatalf("capped overlapping clones did not finish in time: %v", err)
		}
		// Each band applies an op at most once, and an op's uncached source
		// applies the ops before it at most once more. Sources that recursed
		// into each other would multiply past this.
		n, bands := len(rt.ops), (h+bandH-1)/bandH
		if limit := bands * (n + n*(n-1)/2); *calls > limit {
			t.Fatalf("capped overlapping clones ran ops %d times, want <= %d", *calls, limit)
		}
		limitBytes := int(4 * maxWorkingPixels)
		if cap(rt.buf) > limitBytes {
			t.Fatalf("buf grew to %d bytes, want <= %d", cap(rt.buf), limitBytes)
		}
		if cap(rt.scratch) > limitBytes {
			t.Fatalf("scratch grew to %d bytes, want <= %d", cap(rt.scratch), limitBytes)
		}
		if cap(rt.srcBuf) > limitBytes {
			t.Fatalf("srcBuf grew to %d bytes, want <= %d", cap(rt.srcBuf), limitBytes)
		}
		if bytes.Equal(got.Pix, src.Pix) {
			t.Fatal("bounded overlapping clone retouchRender left the photo unchanged")
		}
	})
}

func TestCloneSourceHaloPreservedWhenWorkingMemoryCapped(t *testing.T) {
	const w, h = 200, 200
	src := pattern(w, h)
	photo := decodeForTest(t, src)
	r := Retouch{Regions: []Region{
		rect(EffectBlur, 0.2, 0.2, 0.9, 0.9, 0.5),
		cloneStroke(Brush{Size: 0.15, Hardness: 1, Opacity: 1}, 0.45, 0.45, RetouchPoint{0.15, 0.15}),
	}}

	whole := image.NewRGBA(image.Rect(0, 0, w, h))
	prepare(context.Background(), photo, r).Renderer.Render(whole)

	origCap := maxWorkingPixels
	origSource := maxSourcePixels
	// Below w*h (40,000) and below fullNeed, but large enough to hold the
	// 30x30 clone source sub-rectangle plus its horizontal and vertical blur
	// halo on all sides.
	maxWorkingPixels = 10_000
	t.Cleanup(func() {
		maxWorkingPixels = origCap
		maxSourcePixels = origSource
	})

	for _, keep := range []int64{origSource, 0} {
		maxSourcePixels = keep
		out := prepare(context.Background(), photo, r)
		got := image.NewRGBA(whole.Rect)
		const bandH = 16
		for y := 0; y < h; y += bandH {
			band := image.Rect(0, y, w, min(y+bandH, h))
			out.Renderer.Render(got.SubImage(band).(*image.RGBA))
		}
		if !bytes.Equal(got.Pix, whole.Pix) {
			t.Fatalf("capped clone from blurred sub-rect (keep=%d) differs from whole retouchRender", keep)
		}
	}
}

func TestCloneOffPhotoSourceIsNoop(t *testing.T) {
	t.Parallel()
	const w, h = 100, 80
	src := pattern(w, h)
	photo := decodeForTest(t, src)
	blurOnly := Retouch{Regions: []Region{
		rect(EffectBlur, 0, 0, 1, 1, 0.3),
	}}
	withOffPhotoClone := Retouch{Regions: []Region{
		rect(EffectBlur, 0, 0, 1, 1, 0.3),
		cloneStroke(Brush{Size: 0.1, Hardness: 1, Opacity: 1}, 0.6, 0, RetouchPoint{0.6, 0.5}),
	}}

	want := image.NewRGBA(image.Rect(0, 0, w, h))
	prepare(context.Background(), photo, blurOnly).Renderer.Render(want)

	out := prepare(context.Background(), photo, withOffPhotoClone)
	rt := out.Renderer.(*retoucher)
	got := image.NewRGBA(image.Rect(0, 0, w, h))
	out.Renderer.Render(got)
	if !bytes.Equal(got.Pix, want.Pix) {
		t.Fatal("off-photo clone changed rendered pixels")
	}
	if rt.sources[1] != nil {
		t.Fatal("off-photo clone populated rt.sources instead of returning early")
	}
}

type cancelAfterContext struct {
	context.Context
	calls int
	limit int
}

func (c *cancelAfterContext) Err() error {
	c.calls++
	if c.calls > c.limit {
		return context.Canceled
	}
	return nil
}

func TestCloneAbortsDuringSegmentMaskOnCancel(t *testing.T) {
	t.Parallel()
	const w, h = 128, 128
	buf := pattern(w, h)
	before := append([]byte(nil), buf.Pix...)
	src := pattern(w, h)
	for i := 0; i < len(src.Pix); i += 4 {
		src.Pix[i] ^= 0xff
		src.Pix[i+1] ^= 0xff
		src.Pix[i+2] ^= 0xff
	}
	s := newStroke([]float64{32, 32}, []float64{0, 128}, &Brush{Size: 0.5, Hardness: 1, Opacity: 1}, w)
	ctx := &cancelAfterContext{Context: context.Background(), limit: 2}
	clone(ctx, buf, image.Rect(0, 0, 64, 128), src, nil, image.Rect(0, 0, w, h), image.Pt(64, 0), s, [3]int{})
	if !bytes.Equal(buf.Pix, before) {
		t.Fatal("clone did not abort during segment mask loop when context canceled")
	}
}

func TestHealChainedClonesOverBlurMatchesSequentialAndBands(t *testing.T) {
	const w, h = 200, 100
	src := pattern(w, h)
	// High-contrast patch inside (0,0)-(40,40): white frame around a black
	// center (8,8)-(32,32), so blurring (0,0)-(40,40) significantly raises
	// the brightness of (8,8)-(32,32) and therefore Op 1, Op 2, and Op 3's
	// heal shift.
	for y := range 40 {
		for x := range 40 {
			if x >= 8 && x < 32 && y >= 8 && y < 32 {
				src.SetRGBA(x, y, color.RGBA{A: 255})
			} else {
				src.SetRGBA(x, y, color.RGBA{R: 255, G: 255, B: 255, A: 255})
			}
		}
	}
	r := Retouch{Regions: []Region{
		// Op 0: blur at (0,0)-(40,40)
		rect(EffectBlur, 0, 0, 40.0/w, 40.0/h, 1),
		// Op 1: clone at (68,8)-(92,32) copying from (8,8)-(32,32)
		cloneStroke(Brush{Size: 24.0 / w, Hardness: 1, Opacity: 1}, -60.0/w, 0, RetouchPoint{80.0 / w, 20.0 / h}),
		// Op 2: clone at (128,8)-(152,32) copying from (68,8)-(92,32)
		cloneStroke(Brush{Size: 24.0 / w, Hardness: 1, Opacity: 1}, -60.0/w, 0, RetouchPoint{140.0 / w, 20.0 / h}),
		// Op 3: heal at (132,12)-(148,28) whose ring (128,8)-(152,32) overlaps Op 2
		healStroke(Brush{Size: 16.0 / w, Hardness: 1, Opacity: 1}, 0, 40.0/h, RetouchPoint{140.0 / w, 20.0 / h}),
	}}
	if err := r.Validate(); err != nil {
		t.Fatalf("Validate = %v", err)
	}

	// Sequential forward reference retouchRender: one op at a time so each op sees
	// the exact output of all preceding ops without recursion.
	ref := src
	for _, region := range r.Regions {
		p := decodeForTest(t, ref)
		next := image.NewRGBA(src.Rect)
		prepare(context.Background(), p, Retouch{Regions: []Region{region}}).Renderer.Render(next)
		ref = next
	}

	photo := decodeForTest(t, src)
	whole := image.NewRGBA(src.Rect)
	prepare(context.Background(), photo, r).Renderer.Render(whole)
	if !bytes.Equal(whole.Pix, ref.Pix) {
		t.Fatal("whole retouchRender differs from sequential reference (heal shift did not see blurred Op 2)")
	}

	for _, band := range []image.Rectangle{image.Rect(0, 0, w, 7), image.Rect(0, 0, 9, h)} {
		out := prepare(context.Background(), photo, r)
		got := image.NewRGBA(whole.Rect)
		for off := 0; ; off++ {
			sub := band.Add(image.Pt(band.Dx()*off*boolInt(band.Dx() < w), band.Dy()*off*boolInt(band.Dy() < h))).Intersect(whole.Rect)
			if sub.Empty() {
				break
			}
			out.Renderer.Render(got.SubImage(sub).(*image.RGBA))
		}
		if !bytes.Equal(got.Pix, whole.Pix) {
			t.Fatalf("bands of %v differ from whole retouchRender", band.Size())
		}
	}

	// A depth-truncated rt.source call must not poison rt.sources[k].
	out := prepare(context.Background(), photo, r)
	rt := out.Renderer.(*retoucher)
	if _, _, ok := rt.source(2, rt.ops[2].sourceArea); !ok {
		t.Fatal("rt.source returned !ok")
	}
	if rt.sources[2] != nil {
		t.Fatal("depth-truncated rt.source cached degraded buffer into rt.sources[2]")
	}
}

func TestHealAbortsDuringRingMaskOnCancel(t *testing.T) {
	const w, h = 128, 128
	const numPoints = 256
	xs, ys := make([]float64, numPoints), make([]float64, numPoints)
	points := make([]RetouchPoint, numPoints)
	for i := range numPoints {
		x := 16.0 + float64(i%32)*2
		y := 16.0 + float64(i/32)*12
		xs[i], ys[i] = x, y
		points[i] = RetouchPoint{X: x / w, Y: y / h}
	}
	s := newStroke(xs, ys, &Brush{Size: 0.1, Hardness: 0.5, Opacity: 1}, w)
	inner, outer := s.ring()
	band := image.Rect(0, 0, w, h)

	ctx := &cancelAfterContext{Context: context.Background(), limit: 2}
	if _, ok := ringMask(ctx, band, inner, outer, nil); ok {
		t.Fatal("ringMask returned ok = true after context canceled")
	}
	if ctx.calls != 3 {
		t.Fatalf("ringMask checked context %d times, want 3 (aborted promptly)", ctx.calls)
	}

	// End-to-end through Render on a multi-segment heal: canceling during
	// ringMask aborts healShift and writes nothing into dst.
	src := pattern(w, h)
	photo := decodeForTest(t, src)
	r := Retouch{Regions: []Region{
		healStroke(Brush{Size: 0.1, Hardness: 0.5, Opacity: 1}, 0.25, 0, points...),
	}}
	renderCtx := &cancelAfterContext{Context: context.Background(), limit: 5}
	dst := image.NewRGBA(src.Rect)
	prepare(renderCtx, photo, r).Renderer.Render(dst)
	if !bytes.Equal(dst.Pix, make([]byte, len(dst.Pix))) {
		t.Fatal("Render wrote pixels after canceling during heal ringMask")
	}
}
