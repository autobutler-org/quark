package photos

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"io"
	"math"
	"os"
	"runtime"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// adjustVectorFile is testdata/adjust_vectors.json: uniform photos, their adjustments,
// and the color each must come out as, worked out from the written formula
// by an implementation that is not this one.
type adjustVectorFile struct {
	Tolerance int `json:"tolerance"`
	Vectors   []struct {
		Name        string      `json:"name"`
		Input       [3]uint8    `json:"input"`
		Adjustments Adjustments `json:"adjustments"`
		Expect      [3]uint8    `json:"expect"`
	} `json:"vectors"`
}

func loadVectors(t *testing.T) adjustVectorFile {
	t.Helper()
	raw, err := os.ReadFile("testdata/adjust_vectors.json")
	if err != nil {
		t.Fatal(err)
	}
	var vf adjustVectorFile
	if err := json.Unmarshal(raw, &vf); err != nil {
		t.Fatal(err)
	}
	return vf
}

func uniform(w, h int, c [3]uint8) *image.RGBA {
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for i := 0; i < len(img.Pix); i += 4 {
		img.Pix[i], img.Pix[i+1], img.Pix[i+2], img.Pix[i+3] = c[0], c[1], c[2], 255
	}
	return img
}

func adjustEncodePNG(t *testing.T, img image.Image) []byte {
	t.Helper()
	var b bytes.Buffer
	if err := png.Encode(&b, img); err != nil {
		t.Fatal(err)
	}
	return b.Bytes()
}

func decodePhoto(t *testing.T, data []byte, name string) *LoadedPhoto {
	t.Helper()
	p, err := Decode(bytes.NewReader(data), name)
	if err != nil {
		t.Fatal(err)
	}
	return p
}

func adjustRender(out Output) *image.RGBA {
	img := image.NewRGBA(image.Rect(0, 0, out.Width, out.Height))
	out.Renderer.Render(img)
	return img
}

func adjustNear(a, b uint8, tol int) bool {
	d := int(a) - int(b)
	return d >= -tol && d <= tol
}

func checkUniform(t *testing.T, path string, img image.Image, want [3]uint8, tol int) {
	t.Helper()
	b := img.Bounds()
	for y := b.Min.Y; y < b.Max.Y; y++ {
		for x := b.Min.X; x < b.Max.X; x++ {
			c := color.RGBAModel.Convert(img.At(x, y)).(color.RGBA)
			if !adjustNear(c.R, want[0], tol) || !adjustNear(c.G, want[1], tol) || !adjustNear(c.B, want[2], tol) {
				t.Fatalf("%s: pixel (%d, %d) = %d,%d,%d, want %v ±%d", path, x, y, c.R, c.G, c.B, want, tol)
			}
		}
	}
}

func newFS(t *testing.T) *vfstest.LocalVFS {
	t.Helper()
	fsys, err := vfstest.NewLocalVFS(t.TempDir(), "files")
	if err != nil {
		t.Fatal(err)
	}
	return fsys
}

func adjustReadAll(t *testing.T, fsys vfs.VFS, p string) []byte {
	t.Helper()
	f, err := fsys.Open(context.Background(), p)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = f.Close() }()
	data, err := io.ReadAll(f)
	if err != nil {
		t.Fatal(err)
	}
	return data
}

// TestVectorsOnPreviewAndSave runs every vector through both paths: the
// save, written to disk and read back, and the preview, at full size and
// scaled down.
func TestVectorsOnPreviewAndSave(t *testing.T) {
	vf := loadVectors(t)
	if len(vf.Vectors) == 0 {
		t.Fatal("no vectors")
	}
	ctx := context.Background()
	for _, v := range vf.Vectors {
		t.Run(v.Name, func(t *testing.T) {
			src := adjustEncodePNG(t, uniform(12, 8, v.Input))
			fsys := newFS(t)
			if err := fsys.Write(ctx, "a.png", bytes.NewReader(src), vfs.WriteOptions{}); err != nil {
				t.Fatal(err)
			}
			res, err := SaveAdjust(SaveAdjustParams{
				Ctx: ctx, FS: fsys, Store: NewEditStore(), Path: "a.png",
				AsCopy: true, Adjustments: v.Adjustments,
			})
			if err != nil {
				t.Fatal(err)
			}
			saved, err := png.Decode(bytes.NewReader(adjustReadAll(t, fsys, res.Path)))
			if err != nil {
				t.Fatal(err)
			}
			checkUniform(t, "save", saved, v.Expect, vf.Tolerance)

			p := decodePhoto(t, src, "a.png")
			for _, side := range []int{12, 3} {
				checkUniform(t, "preview", adjustRender(preparePreview(p, v.Adjustments, side)), v.Expect, vf.Tolerance)
			}
		})
	}
}

// scene is a photo with dark and bright regions and color, for comparing
// the preview with the save away from uniform color.
func scene(w, h int) *image.RGBA {
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			base := 40.0
			if x > w/2 {
				base = 200
			}
			wave := 30 * math.Sin(float64(x)/7) * math.Cos(float64(y)/5)
			img.SetRGBA(x, y, color.RGBA{
				R: uint8(min(max(base+wave, 0), 255)),
				G: uint8(min(max(base*0.8+float64(y*60/h), 0), 255)),
				B: uint8(min(max(base*0.6+float64(x*50/w), 0), 255)),
				A: 255,
			})
		}
	}
	return img
}

// TestPreviewShowsWhatTheSaveWrites compares a scaled-down preview with the
// full adjustRender scaled down the same way. The preview adjusts averaged
// pixels, and the save averages adjusted ones, so they differ only where
// the adjustment bends sharply inside one preview pixel: at the scene's
// edge from dark to bright, which levels and curves that steepen the
// middle tones, or color bands that pull the hues either side of it apart,
// make a little sharper still.
func TestPreviewShowsWhatTheSaveWrites(t *testing.T) {
	light := Adjustments{Highlights: -0.5, Shadows: 0.7, Whites: 0.3, Blacks: -0.4, LocalContrast: 0.8, Vibrance: 0.5, Tint: -0.2}
	all := light
	all.Levels = Levels{RGB: &Level{Black: 0.05, White: 0.95, Gamma: 1.2}, Blue: &Level{Black: 0, White: 0.9, Gamma: 0.9}}
	all.Curves = Curves{RGB: []CurvePoint{{0, 0}, {0.25, 0.2}, {0.75, 0.8}, {1, 1}}, Red: []CurvePoint{{0, 0.05}, {1, 0.95}}}
	hsl := light
	hsl.HSL = HSL{
		Red:    ColorBand{Hue: 0.6, Saturation: -0.4, Luminance: 0.3},
		Orange: ColorBand{Saturation: 0.8},
		Green:  ColorBand{Hue: -1, Luminance: -0.5},
		Blue:   ColorBand{Saturation: 1, Luminance: 0.6},
	}
	const w, h, side = 400, 300, 100
	p := decodePhoto(t, adjustEncodePNG(t, scene(w, h)), "a.png")
	for _, tc := range []struct {
		name  string
		adj   Adjustments
		worst float64
	}{
		{"light and color", light, 12},
		{"with levels and curves", all, 24},
		{"with color bands", hsl, 24},
	} {
		t.Run(tc.name, func(t *testing.T) {
			full := adjustRender(prepareFull(p, tc.adj))
			preview := adjustRender(preparePreview(p, tc.adj, side))
			if preview.Bounds().Dx() != side || preview.Bounds().Dy() != 75 {
				t.Fatalf("preview is %v, want 100 × 75", preview.Bounds())
			}
			var sum, worst float64
			n := 0
			for y := range 75 {
				for x := range side {
					var acc [3]float64
					for yy := y * 4; yy < y*4+4; yy++ {
						for xx := x * 4; xx < x*4+4; xx++ {
							c := full.RGBAAt(xx, yy)
							acc[0], acc[1], acc[2] = acc[0]+float64(c.R), acc[1]+float64(c.G), acc[2]+float64(c.B)
						}
					}
					c := preview.RGBAAt(x, y)
					for i, got := range []uint8{c.R, c.G, c.B} {
						d := math.Abs(float64(got) - acc[i]/16)
						sum += d
						worst = max(worst, d)
						n++
					}
				}
			}
			if mean := sum / float64(n); mean > 1.5 || worst > tc.worst {
				t.Fatalf("preview differs from the save by %.2f on average, %.0f at worst", mean, worst)
			}
		})
	}
}

// TestLocalContrastFollowsTheSurroundings: the same gray brightens on the
// dark side of a photo and darkens on the bright side.
func TestLocalContrastFollowsTheSurroundings(t *testing.T) {
	const w, h = 512, 128
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			v := uint8(20)
			if x >= w/2 {
				v = 235
			}
			if x%64 == 32 {
				v = 128
			}
			img.SetRGBA(x, y, color.RGBA{R: v, G: v, B: v, A: 255})
		}
	}
	p := decodePhoto(t, adjustEncodePNG(t, img), "a.png")
	out := adjustRender(prepareFull(p, Adjustments{LocalContrast: 1}))
	dark, bright := out.RGBAAt(96, 64).R, out.RGBAAt(w-96, 64).R
	if dark <= 128 || bright >= 128 {
		t.Fatalf("mid gray became %d on the dark side and %d on the bright side", dark, bright)
	}
}

func TestToneCurveNeverFalls(t *testing.T) {
	for _, adj := range []Adjustments{
		{Shadows: -1, Blacks: 1},
		{Highlights: 1, Whites: -1},
		{Shadows: 1, Highlights: -1, Blacks: -1, Whites: 1},
		{Shadows: -1, Highlights: -1, Blacks: -1, Whites: -1},
	} {
		curve := toneCurve(adj)
		for i := 1; i < len(curve); i++ {
			if curve[i] < curve[i-1] {
				t.Fatalf("%+v: the curve falls at %d", adj, i)
			}
		}
	}
}

// TestMonotoneCurveKeepsTheShapeOfItsPoints: through points that rise the
// curve never falls, it goes through every point, it stays between the
// values of the points either side of it, and it is flat past its ends.
func TestMonotoneCurveKeepsTheShapeOfItsPoints(t *testing.T) {
	pts := []CurvePoint{{0.1, 0.05}, {0.2, 0.5}, {0.3, 0.52}, {0.7, 0.55}, {0.9, 1}}
	c := newMonotoneCurve(pts)
	for _, p := range pts {
		if got := c.at(p.X); math.Abs(got-p.Y) > 1e-12 {
			t.Fatalf("at(%g) = %g, want %g", p.X, got, p.Y)
		}
	}
	prev := c.at(0)
	if prev != 0.05 || c.at(1) != 1 {
		t.Fatalf("past its ends the curve is %g and %g, want 0.05 and 1", prev, c.at(1))
	}
	for i := 1; i <= 1000; i++ {
		v := c.at(float64(i) / 1000)
		if v < prev {
			t.Fatalf("the curve falls at %g", float64(i)/1000)
		}
		prev = v
	}
	for k := range len(pts) - 1 {
		for x := pts[k].X; x < pts[k+1].X; x += 0.001 {
			if v := c.at(x); v < pts[k].Y-1e-12 || v > pts[k+1].Y+1e-12 {
				t.Fatalf("at(%g) = %g overshoots %v to %v", x, v, pts[k], pts[k+1])
			}
		}
	}
}

func TestIdentityLevelsAndCurvesChangeNothing(t *testing.T) {
	diag := []CurvePoint{{0, 0}, {0.5, 0.5}, {1, 1}}
	adj := Adjustments{
		Levels: Levels{RGB: &Level{Black: 0, White: 1, Gamma: 1}},
		Curves: Curves{Red: diag, Green: []CurvePoint{{0, 0}, {1, 1}}},
	}
	if !adj.IsIdentity() {
		t.Fatal("identity levels and curves are not the identity")
	}
	for i, table := range channelCurves(adj) {
		if table != nil {
			t.Fatalf("identity levels and curves tabulate channel %d", i)
		}
	}
	for _, changed := range []Adjustments{
		{Levels: Levels{Green: &Level{Black: 0.1, White: 1, Gamma: 1}}},
		{Curves: Curves{Blue: []CurvePoint{{0, 0}, {0.5, 0.6}, {1, 1}}}},
		{Curves: Curves{RGB: []CurvePoint{{0.2, 0.2}, {1, 1}}}},
	} {
		if changed.IsIdentity() {
			t.Fatalf("%+v is the identity", changed)
		}
	}
}

func TestPreviewDrawsAnUnadjustedPhotoAndKeepsItsSize(t *testing.T) {
	src := adjustEncodePNG(t, uniform(40, 20, [3]uint8{120, 80, 40}))
	var out bytes.Buffer
	res, err := PreviewAdjust(PreviewAdjustParams{Source: bytes.NewReader(src), Name: "a.png", MaxSide: 10, Dest: &out})
	if err != nil {
		t.Fatal(err)
	}
	if res.Width != 10 || res.Height != 5 {
		t.Fatalf("preview is %d × %d, want 10 × 5", res.Width, res.Height)
	}
	img, err := jpeg.Decode(&out)
	if err != nil {
		t.Fatal(err)
	}
	checkUniform(t, "preview", img, [3]uint8{120, 80, 40}, 3)

	out.Reset()
	if res, err = PreviewAdjust(PreviewAdjustParams{Source: bytes.NewReader(src), Name: "a.png", Dest: &out}); err != nil || res.Width != 40 {
		t.Fatalf("a small photo's preview = %+v, %v, want its own size", res, err)
	}
}

func TestInvalidAdjustmentsAreRefused(t *testing.T) {
	for _, adj := range []Adjustments{
		{Shadows: 1.5}, {Tint: -2}, {Vibrance: math.NaN()},
		{Levels: Levels{RGB: &Level{Black: 0.6, White: 0.4, Gamma: 1}}},
		{Levels: Levels{Red: &Level{Black: -0.1, White: 1, Gamma: 1}}},
		{Levels: Levels{Green: &Level{Black: 0, White: 1.2, Gamma: 1}}},
		{Levels: Levels{Blue: &Level{Black: 0, White: 1, Gamma: 0}}},
		{Levels: Levels{Blue: &Level{Black: 0, White: 1, Gamma: 11}}},
		{Curves: Curves{RGB: []CurvePoint{{0.5, 0.5}}}},
		{Curves: Curves{Red: []CurvePoint{{0, 0}, {0.5, 0.4}, {0.5, 0.6}, {1, 1}}}},
		{Curves: Curves{Green: []CurvePoint{{0, 0}, {0.6, 0.4}, {0.4, 0.6}, {1, 1}}}},
		{Curves: Curves{Blue: []CurvePoint{{0, 0}, {1, 1.5}}}},
		{Curves: Curves{RGB: seventeenPoints()}},
		{HSL: HSL{Aqua: ColorBand{Hue: 1.01}}},
		{HSL: HSL{Purple: ColorBand{Saturation: -2}}},
		{HSL: HSL{Magenta: ColorBand{Luminance: math.NaN()}}},
	} {
		if err := adj.Validate(); !errors.Is(err, ErrInvalidAdjustments) {
			t.Fatalf("%+v: Validate = %v", adj, err)
		}
		if _, err := PreviewAdjust(PreviewAdjustParams{Adjustments: adj}); !errors.Is(err, ErrInvalidAdjustments) {
			t.Fatalf("%+v: Preview = %v", adj, err)
		}
	}
	if _, err := SaveAdjust(SaveAdjustParams{}); !errors.Is(err, ErrInvalidAdjustments) {
		t.Fatalf("Save with nothing to apply = %v", err)
	}
}

// seventeenPoints is one point past MaxCurvePoints, on the diagonal.
func seventeenPoints() []CurvePoint {
	pts := make([]CurvePoint, MaxCurvePoints+1)
	for i := range pts {
		v := float64(i) / MaxCurvePoints
		pts[i] = CurvePoint{v, v}
	}
	return pts
}

// TestAdjustmentsReadLevelsAndCurvesAsTheRequestSendsThem: the JSON a client
// sends decodes to what Validate and the renderer read, and adjustments
// without levels or curves write none.
func TestAdjustmentsReadLevelsAndCurvesAsTheRequestSendsThem(t *testing.T) {
	var adj Adjustments
	err := json.Unmarshal([]byte(`{"shadows":0.2,"levels":{"red":{"black":0.1,"white":0.9,"gamma":1.5}},`+
		`"curves":{"rgb":[{"x":0,"y":0},{"x":0.5,"y":0.6},{"x":1,"y":1}]}}`), &adj)
	if err != nil {
		t.Fatal(err)
	}
	if adj.Levels.Red == nil || *adj.Levels.Red != (Level{0.1, 0.9, 1.5}) || len(adj.Curves.RGB) != 3 || adj.Curves.RGB[1] != (CurvePoint{0.5, 0.6}) {
		t.Fatalf("decoded %+v", adj)
	}
	if err := adj.Validate(); err != nil {
		t.Fatal(err)
	}
	out, err := json.Marshal(Adjustments{Tint: 0.1})
	if err != nil {
		t.Fatal(err)
	}
	if bytes.Contains(out, []byte("levels")) || bytes.Contains(out, []byte("curves")) {
		t.Fatalf("adjustments without levels or curves wrote %s", out)
	}
}

func TestAdjustmentsReadColorBandsAsTheRequestSendsThem(t *testing.T) {
	var adj Adjustments
	if err := json.Unmarshal([]byte(`{"hsl":{"aqua":{"hue":0.2,"saturation":-0.5,"luminance":1}}}`), &adj); err != nil {
		t.Fatal(err)
	}
	if adj.HSL.Aqua != (ColorBand{0.2, -0.5, 1}) || adj.IsIdentity() || adj.Validate() != nil {
		t.Fatalf("decoded %+v", adj)
	}
	out, err := json.Marshal(Adjustments{Tint: 0.1, HSL: HSL{Blue: ColorBand{Hue: 0.5}}})
	if err != nil {
		t.Fatal(err)
	}
	if want := `"hsl":{"blue":{"hue":0.5,"saturation":0,"luminance":0}}`; !bytes.Contains(out, []byte(want)) {
		t.Fatalf("wrote %s, want it to hold %s", out, want)
	}
	if out, _ = json.Marshal(Adjustments{Tint: 0.1}); bytes.Contains(out, []byte("hsl")) {
		t.Fatalf("adjustments without color bands wrote %s", out)
	}
}

// TestColorBandsBlendSmoothlyAroundTheCircle turns a fully saturated color
// around the hue circle a tenth of a degree at a time, with every band set
// differently, and checks that no step jumps: the blend between two bands
// has no seams at their centers or where magenta meets red.
func TestColorBandsBlendSmoothlyAroundTheCircle(t *testing.T) {
	adj := Adjustments{HSL: HSL{
		Red: ColorBand{1, -1, 1}, Orange: ColorBand{-1, 1, -1}, Yellow: ColorBand{0.5, 0, 0.5},
		Green: ColorBand{-0.5, 0.5, 0}, Aqua: ColorBand{1, 1, -1}, Blue: ColorBand{-1, -1, 1},
		Purple: ColorBand{0, 0.7, -0.7}, Magenta: ColorBand{0.8, -0.3, 0.2},
	}}
	a := &adjuster{}
	for i, b := range adj.HSL.bands() {
		a.bands[i] = b.band
	}
	pr, pg, pb := a.shiftBands(hslToRGB(0, 1, 0.5))
	for k := 1; k <= 3600; k++ {
		r, g, b := a.shiftBands(hslToRGB(math.Mod(float64(k)/10, 360), 1, 0.5))
		if d := max(math.Abs(r-pr), math.Abs(g-pg), math.Abs(b-pb)); d > 0.03 {
			t.Fatalf("at %g° the color jumps by %g", float64(k)/10, d)
		}
		pr, pg, pb = r, g, b
	}
}

// TestSaveRevertsAndCopiesByteForByte: Save keeps the original for Revert,
// whose bytes hash the same as before; Save as copy leaves the photo alone.
func TestSaveRevertsAndCopiesByteForByte(t *testing.T) {
	ctx := context.Background()
	fsys := newFS(t)
	var b bytes.Buffer
	if err := jpeg.Encode(&b, scene(64, 48), nil); err != nil {
		t.Fatal(err)
	}
	original := b.Bytes()
	sum := sha256.Sum256(original)
	if err := fsys.Write(ctx, "Trip/a.jpg", bytes.NewReader(original), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	store := NewEditStore()
	adj := Adjustments{Shadows: 0.5}

	copied, err := SaveAdjust(SaveAdjustParams{Ctx: ctx, FS: fsys, Store: store, Path: "Trip/a.jpg", AsCopy: true, Adjustments: adj})
	if err != nil || copied.Path != "Trip/a (edited).jpg" {
		t.Fatalf("Save as copy = %+v, %v", copied, err)
	}
	if sha256.Sum256(adjustReadAll(t, fsys, "Trip/a.jpg")) != sum {
		t.Fatal("Save as copy changed the photo")
	}

	if _, err := SaveAdjust(SaveAdjustParams{Ctx: ctx, FS: fsys, Store: store, Path: "Trip/a.jpg", Adjustments: adj}); err != nil {
		t.Fatal(err)
	}
	if sha256.Sum256(adjustReadAll(t, fsys, "Trip/a.jpg")) == sum {
		t.Fatal("Save did not change the photo")
	}
	if err := store.Revert(RevertParams{Ctx: ctx, FS: fsys, Path: "Trip/a.jpg"}); err != nil {
		t.Fatal(err)
	}
	if sha256.Sum256(adjustReadAll(t, fsys, "Trip/a.jpg")) != sum {
		t.Fatal("Revert did not restore the original's bytes")
	}
}

// fiftyMP is a 50 MP photo whose pixels are worked out as the encoder reads
// them, so making it costs no memory.
type fiftyMP struct{}

func (fiftyMP) ColorModel() color.Model { return color.RGBAModel }
func (fiftyMP) Bounds() image.Rectangle { return image.Rect(0, 0, 8660, 5774) }
func (fiftyMP) At(x, y int) color.Color {
	return color.RGBA{R: uint8(x), G: uint8(y), B: uint8(x ^ y), A: 255}
}

// TestSaveHeapAt50MP measures the heap a 50 MP save peaks at. It is slow,
// so it runs only with QUARK_HEAP_TEST=1; the PR that changes the pipeline
// writes down what it printed.
func TestSaveHeapAt50MP(t *testing.T) {
	if os.Getenv("QUARK_HEAP_TEST") != "1" {
		t.Skip("set QUARK_HEAP_TEST=1 to measure the heap of a 50 MP save")
	}
	ctx := context.Background()
	fsys := newFS(t)
	pr, pw := io.Pipe()
	go func() { pw.CloseWithError(jpeg.Encode(pw, fiftyMP{}, &jpeg.Options{Quality: 90})) }()
	if err := fsys.Write(ctx, "big.jpg", pr, vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	light := Adjustments{
		Shadows: 0.4, Highlights: -0.3, LocalContrast: 0.5, Vibrance: 0.3, Tint: 0.1,
		Levels: Levels{RGB: &Level{Black: 0.05, White: 0.95, Gamma: 1.1}},
		Curves: Curves{RGB: []CurvePoint{{0, 0}, {0.25, 0.2}, {0.75, 0.8}, {1, 1}}, Blue: []CurvePoint{{0, 0}, {1, 0.9}}},
	}
	detail := light
	detail.Clarity, detail.SharpenAmount, detail.SharpenRadius = 0.5, 0.8, 1
	detail.NoiseLuminance, detail.NoiseColor = 0.6, 1
	detail.VignetteAmount, detail.GrainAmount = -0.5, 0.4
	for _, tc := range []struct {
		name string
		adj  Adjustments
	}{{"light, color, levels and curves", light}, {"with every detail and effect", detail}} {
		runtime.GC()
		var base runtime.MemStats
		runtime.ReadMemStats(&base)

		var peak atomic.Uint64
		stop := make(chan struct{})
		done := make(chan struct{})
		go func() {
			defer close(done)
			var m runtime.MemStats
			for {
				runtime.ReadMemStats(&m)
				if m.HeapInuse > peak.Load() {
					peak.Store(m.HeapInuse)
				}
				select {
				case <-stop:
					return
				case <-time.After(20 * time.Millisecond):
				}
			}
		}()
		start := time.Now()
		_, err := SaveAdjust(SaveAdjustParams{
			Ctx: ctx, FS: fsys, Store: NewEditStore(), Path: "big.jpg", AsCopy: true, Adjustments: tc.adj,
		})
		close(stop)
		<-done
		if err != nil {
			t.Fatal(err)
		}
		t.Logf("50 MP save, %s: %.1fs, heap in use peaked %d MiB above the %d MiB before it", tc.name,
			time.Since(start).Seconds(), (peak.Load()-base.HeapInuse)>>20, base.HeapInuse>>20)
	}
}
