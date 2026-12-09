package photoretouchutil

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

	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/photorenderutil"
	"github.com/autobutler-org/quark/pkg/vfs"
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

func encodePNG(t *testing.T, img image.Image) []byte {
	t.Helper()
	var b bytes.Buffer
	if err := png.Encode(&b, img); err != nil {
		t.Fatal(err)
	}
	return b.Bytes()
}

// render runs the whole pipeline on a PNG and decodes the result.
func render(t *testing.T, img image.Image, r Retouch) *image.RGBA {
	t.Helper()
	var out bytes.Buffer
	res, err := Render(RenderParams{Source: bytes.NewReader(encodePNG(t, img)), Name: "p.png", Retouch: r, Dest: &out})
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
	return Region{Effect: effect, Shape: ShapeRectangle, Points: []Point{{x0, y0}, {x1, y1}}, Strength: strength}
}

func redEyeAt(x0, y0, x1, y1 float64) Region {
	return Region{Effect: EffectRedEye, Shape: ShapeEllipse, Points: []Point{{x0, y0}, {x1, y1}}}
}

// TestRedEyeOnlyTouchesRedPixelsInside draws two red pupils on the shared
// pattern, one inside the ellipse and one outside it: only the red-dominant
// pixels inside lose their red, to the mean of their green and blue.
func TestRedEyeOnlyTouchesRedPixelsInside(t *testing.T) {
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
	got := render(t, src, Retouch{Regions: []Region{region}})
	o, _ := newOp(region, w, h)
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
	const w, h = 300, 200
	src := pattern(w, h)
	region := rect(EffectPixelate, 0.1, 0.15, 0.7, 0.9, 0)
	got := render(t, src, Retouch{Regions: []Region{region}})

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
	const w, h = 240, 180
	src := pattern(w, h)
	shapes := []Region{
		{Shape: ShapeEllipse, Points: []Point{{0.2, 0.2}, {0.6, 0.7}}},
		{Shape: ShapeFreehand, Points: []Point{{0.5, 0.1}, {0.9, 0.5}, {0.6, 0.95}, {0.3, 0.6}}},
		{Shape: ShapeRectangle, Points: []Point{{0.9, 0.9}, {0.4, 0.3}}},
	}
	for _, effect := range []Effect{EffectBlur, EffectPixelate} {
		for _, region := range shapes {
			region.Effect = effect
			t.Run(string(effect)+"/"+string(region.Shape), func(t *testing.T) {
				got := render(t, src, Retouch{Regions: []Region{region}})
				o, _ := newOp(region, w, h)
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
// render of the whole photo gives.
func TestBandsMatchOneWholeRender(t *testing.T) {
	const w, h = 160, 220
	src := pattern(w, h)
	r := Retouch{Regions: []Region{
		rect(EffectBlur, 0.1, 0.1, 0.6, 0.5, 0.5),
		rect(EffectPixelate, 0.4, 0.3, 0.9, 0.8, 0.2),
		{Effect: EffectBlur, Shape: ShapeEllipse, Points: []Point{{0.2, 0.45}, {0.8, 0.95}}, Strength: 1},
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
			t.Fatalf("bands of %v differ from the whole render", band.Size())
		}
	}
}

func boolInt(b bool) int {
	if b {
		return 1
	}
	return 0
}

func decodeForTest(t *testing.T, img image.Image) *photorenderutil.Photo {
	t.Helper()
	p, err := photorenderutil.Decode(bytes.NewReader(encodePNG(t, img)), "p.png")
	if err != nil {
		t.Fatal(err)
	}
	return p
}

// TestBlurFloorErasesDetail checks the redaction floor: fine black and white
// stripes, the stand-in for text, come out of the weakest blur as an even
// gray.
func TestBlurFloorErasesDetail(t *testing.T) {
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
	got := render(t, src, Retouch{Regions: []Region{region}})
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

func TestValidate(t *testing.T) {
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
	} {
		if err := r.Validate(); !errors.Is(err, ErrInvalidRetouch) {
			t.Errorf("%s: Validate = %v, want ErrInvalidRetouch", name, err)
		}
	}
	if err := (Retouch{Regions: []Region{ok}}).Validate(); err != nil {
		t.Errorf("Validate = %v", err)
	}
}

// vectorFile is testdata/vectors.json, which the quark_widgets
// PhotoRetouchRenderer test reads too, so the preview and the save agree
// pixel for pixel.
type vectorFile struct {
	Width  int          `json:"width"`
	Height int          `json:"height"`
	Cases  []vectorCase `json:"cases"`
}

type vectorCase struct {
	Name    string  `json:"name"`
	Retouch Retouch `json:"retouch"`
	// RGBA is the expected result, base64.
	RGBA string `json:"rgba"`
}

func vectorCases() []vectorCase {
	return []vectorCase{
		{Name: "blur rectangle", Retouch: Retouch{Regions: []Region{rect(EffectBlur, 0.1, 0.2, 0.7, 0.8, 0.3)}}},
		{Name: "pixelate ellipse", Retouch: Retouch{Regions: []Region{{Effect: EffectPixelate, Shape: ShapeEllipse, Points: []Point{{0.15, 0.1}, {0.85, 0.75}}, Strength: 0.6}}}},
		{Name: "freehand blur over pixelate", Retouch: Retouch{Regions: []Region{
			rect(EffectPixelate, 0, 0, 0.6, 0.6, 0),
			{Effect: EffectBlur, Shape: ShapeFreehand, Points: []Point{{0.3, 0.05}, {0.95, 0.4}, {0.5, 0.95}, {0.05, 0.5}, {0.6, 0.5}}, Strength: 1},
		}}},
		{Name: "red eye ellipse", Retouch: Retouch{Regions: []Region{redEyeAt(0.1, 0.05, 0.9, 0.95)}}},
		{Name: "red eye over pixelate", Retouch: Retouch{Regions: []Region{
			rect(EffectPixelate, 0.3, 0.3, 1, 1, 0.4),
			redEyeAt(0.4, 0.2, 0.95, 0.9),
		}}},
	}
}

func TestSharedVectors(t *testing.T) {
	const path = "testdata/vectors.json"
	const w, h = 48, 36
	src := pattern(w, h)
	photo := decodeForTest(t, src)
	file := vectorFile{Width: w, Height: h}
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
	var want vectorFile
	if err := json.Unmarshal(data, &want); err != nil {
		t.Fatal(err)
	}
	if len(want.Cases) != len(file.Cases) {
		t.Fatalf("%s has %d cases, want %d", path, len(want.Cases), len(file.Cases))
	}
	for i, c := range file.Cases {
		if want.Cases[i].RGBA != c.RGBA {
			t.Errorf("%s: the render differs from %s", c.Name, path)
		}
	}
}

func TestOverlappingBlursDoNotRerenderPerBand(t *testing.T) {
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
		t.Fatal("banded overlapping blurs differ from whole render")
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
		t.Fatal("bounded render left the photo unchanged")
	}
}

func TestRenderAbortsMidRenderOnCancel(t *testing.T) {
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
	_, err := photorenderutil.Encode(photorenderutil.EncodeParams{
		Ctx: ctx, Photo: photo, Output: out, Dest: &dest,
	})
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("Encode after mid-render cancel = %v, want context.Canceled", err)
	}
	if ran != 1 {
		t.Fatalf("ran %d ops after cancel, want 1", ran)
	}
}

func TestRenderAbortsOnCanceledContext(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	var dest bytes.Buffer
	_, err := Render(RenderParams{
		Ctx:     ctx,
		Source:  bytes.NewReader(encodePNG(t, pattern(32, 32))),
		Name:    "a.png",
		Retouch: Retouch{Regions: []Region{rect(EffectBlur, 0.1, 0.1, 0.9, 0.9, 0)}},
		Dest:    &dest,
	})
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("Render with canceled context = %v, want context.Canceled", err)
	}
}

func TestSaveAbortsOnCanceledContext(t *testing.T) {
	fsys, err := vfs.NewLocalVFS(t.TempDir(), "files")
	if err != nil {
		t.Fatal(err)
	}
	src := encodePNG(t, pattern(64, 64))
	if err := fsys.Write(context.Background(), "a.png", bytes.NewReader(src), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	_, err = Save(SaveParams{
		Ctx:     ctx,
		FS:      fsys,
		Store:   photoeditutil.NewStore(),
		Path:    "a.png",
		AsCopy:  true,
		Retouch: Retouch{Regions: []Region{rect(EffectBlur, 0.1, 0.1, 0.9, 0.9, 0.5)}},
	})
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("Save with canceled context = %v, want context.Canceled", err)
	}
}
