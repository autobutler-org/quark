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
	"math"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// vectorsPath holds the mapping test vectors, which pin the formula
// docs/architecture/photo-edits.md writes down. The preview and the save
// both map through the same mapper. Run with UPDATE_VECTORS=1 to rewrite the
// expected values after a deliberate change.
const vectorsPath = "testdata/geometry_vectors.json"

type vectorPoint struct {
	In   [2]float64 `json:"in"`
	Out  [2]float64 `json:"out"`
	Gain float64    `json:"gain"`
}

type geometryVectorCase struct {
	Name     string        `json:"name"`
	Width    float64       `json:"width"`
	Height   float64       `json:"height"`
	Geometry Geometry      `json:"geometry"`
	Crop     float64       `json:"crop"`
	Points   []vectorPoint `json:"points"`
}

func TestMappingMatchesTheSharedVectors(t *testing.T) {
	raw, err := os.ReadFile(vectorsPath)
	if err != nil {
		t.Fatal(err)
	}
	var cases []geometryVectorCase
	if err := json.Unmarshal(raw, &cases); err != nil {
		t.Fatal(err)
	}
	update := os.Getenv("UPDATE_VECTORS") == "1"
	for ci := range cases {
		c := &cases[ci]
		if err := c.Geometry.Validate(); err != nil {
			t.Fatalf("%s: %v", c.Name, err)
		}
		m := newMapper(c.Geometry, c.Width, c.Height)
		if update {
			c.Crop = m.crop
		} else if math.Abs(m.crop-c.Crop) > 1e-9 {
			t.Errorf("%s: crop %v, want %v", c.Name, m.crop, c.Crop)
		}
		for pi := range c.Points {
			p := &c.Points[pi]
			x, y, gain := m.sourceFraction(p.In[0], p.In[1])
			if update {
				p.Out, p.Gain = [2]float64{x, y}, gain
				continue
			}
			if math.Abs(x-p.Out[0]) > 1e-9 || math.Abs(y-p.Out[1]) > 1e-9 || math.Abs(gain-p.Gain) > 1e-9 {
				t.Errorf("%s: %v maps to (%v, %v) gain %v, want %v gain %v", c.Name, p.In, x, y, gain, p.Out, p.Gain)
			}
		}
	}
	if update {
		out, err := json.MarshalIndent(cases, "", "  ")
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(vectorsPath, append(out, '\n'), 0o644); err != nil {
			t.Fatal(err)
		}
	}
}

func TestGeometryValidate(t *testing.T) {
	t.Parallel()
	square := []GeometryPoint{{0.1, 0.1}, {0.9, 0.1}, {0.9, 0.9}, {0.1, 0.9}}
	for name, tc := range map[string]struct {
		g  Geometry
		ok bool
	}{
		"zero":                {Geometry{}, true},
		"ends of the sliders": {Geometry{Vertical: 1, Horizontal: -1, Distortion: 1, Vignette: -1}, true},
		"corners":             {Geometry{Corners: square}, true},
		"slider past its end": {Geometry{Vertical: 1.01}, false},
		"not a number":        {Geometry{Distortion: math.NaN()}, false},
		"three corners":       {Geometry{Corners: square[:3]}, false},
		"corner outside":      {Geometry{Corners: []GeometryPoint{{-0.1, 0}, {1, 0}, {1, 1}, {0, 1}}}, false},
		"crossed corners":     {Geometry{Corners: []GeometryPoint{{0, 0}, {1, 1}, {1, 0}, {0, 1}}}, false},
		"concave corners":     {Geometry{Corners: []GeometryPoint{{0, 0}, {1, 0}, {0.3, 0.3}, {0, 1}}}, false},
		"sliver":              {Geometry{Corners: []GeometryPoint{{0, 0}, {1, 0}, {1, 0.005}, {0, 0.005}}}, false},
		"near-collinear edge": {Geometry{Corners: []GeometryPoint{{0, 0}, {0.5, 0}, {1, 1e-16}, {0, 1}}}, false},
		"nearly flat corner":  {Geometry{Corners: []GeometryPoint{{0, 0}, {0.5, 0}, {1, 1e-5}, {0, 1}}}, false},
		"valid lens profile": {Geometry{LensProfile: &LensProfile{
			Name:       "Canon EF 16-35mm",
			Distortion: &LensDistortion{Model: LensDistortionModelPTLens, A: 0.01, B: -0.02, C: 0.005, Scale: 1.8},
			Vignetting: &LensVignetting{Model: LensVignettingModelPA, K1: -0.5, K2: 0.1, K3: -0.02, Scale: 1.0},
		}}, true},
		"unknown distortion model": {Geometry{LensProfile: &LensProfile{
			Distortion: &LensDistortion{Model: "acm", Scale: 1.5},
		}}, false},
		"non-positive distortion scale": {Geometry{LensProfile: &LensProfile{
			Distortion: &LensDistortion{Model: LensDistortionModelPoly3, K1: -0.02, Scale: 0},
		}}, false},
		"out-of-range distortion coefficient": {Geometry{LensProfile: &LensProfile{
			Distortion: &LensDistortion{Model: LensDistortionModelPoly5, K1: 99, Scale: 1.5},
		}}, false},
		"unknown vignetting model": {Geometry{LensProfile: &LensProfile{
			Vignetting: &LensVignetting{Model: "acm", K1: -0.2, Scale: 1.0},
		}}, false},
		"NaN vignetting coefficient": {Geometry{LensProfile: &LensProfile{
			Vignetting: &LensVignetting{Model: LensVignettingModelPA, K1: math.NaN(), Scale: 1.0},
		}}, false},
	} {
		err := tc.g.Validate()
		if (err == nil) != tc.ok {
			t.Errorf("%s: Validate() = %v", name, err)
		}
		if err != nil && !errors.Is(err, ErrInvalidGeometry) {
			t.Errorf("%s: %v is not ErrInvalidGeometry", name, err)
		}
	}
}

func TestIsIdentity(t *testing.T) {
	t.Parallel()
	full := []GeometryPoint{{0, 0}, {1, 0}, {1, 1}, {0, 1}}
	skewed := []GeometryPoint{{0.1, 0}, {1, 0}, {1, 1}, {0, 1}}
	for name, tc := range map[string]struct {
		g    Geometry
		want bool
	}{
		"zero":                            {Geometry{}, true},
		"crop alone":                      {Geometry{CropToClean: true}, true},
		"full frame corners":              {Geometry{Corners: full}, true},
		"full frame ignores sliders":      {Geometry{Vertical: 0.5, Horizontal: -0.3, Corners: full}, true},
		"full frame with distortion":      {Geometry{Vertical: 0.5, Corners: full, Distortion: 0.2}, false},
		"full frame with vignette":        {Geometry{Horizontal: -0.3, Corners: full, Vignette: 0.1}, false},
		"non-full-frame corners":          {Geometry{Corners: skewed}, false},
		"vertical slider without corners": {Geometry{Vertical: 0.5}, false},
		"horizontal without corners":      {Geometry{Horizontal: -0.5}, false},
		"incomplete corners":              {Geometry{Corners: full[:3]}, false},
		"empty lens profile":              {Geometry{LensProfile: &LensProfile{Name: "Empty"}}, true},
		"zero-coefficient lens profile":   {Geometry{LensProfile: &LensProfile{Distortion: &LensDistortion{Model: LensDistortionModelPoly3, Scale: 1.8}}}, true},
		"non-zero distortion profile":     {Geometry{LensProfile: &LensProfile{Distortion: &LensDistortion{Model: LensDistortionModelPoly3, K1: -0.02, Scale: 1.8}}}, false},
		"non-zero vignetting profile":     {Geometry{LensProfile: &LensProfile{Vignetting: &LensVignetting{Model: LensVignettingModelPA, K1: -0.3, Scale: 1}}}, false},
	} {
		if got := tc.g.IsIdentity(); got != tc.want {
			t.Errorf("%s: IsIdentity() = %v, want %v", name, got, tc.want)
		}
	}
}

func TestDegenerateHomographyAndNaNSampleReturnTransparent(t *testing.T) {
	t.Parallel()
	m := &mapper{
		w: 100, h: 100, r: math.Hypot(100, 100) / 2,
		// d = x, which vanishes at the center (fx = 50) and gives 0/0 there.
		homography: [9]float64{1, 0, 0, 0, 1, 0, 1, 0, 0},
		crop:       1,
	}
	sx, sy, gain := m.source(50, 50)
	if math.IsNaN(sx) || math.IsNaN(sy) || math.IsNaN(gain) {
		t.Fatalf("source at singular point returned NaN: (%v, %v, %v)", sx, sy, gain)
	}
	if m.inside(50, 50) {
		t.Errorf("singular point reported inside photo")
	}

	photo, err := Decode(bytes.NewReader(whiteJPEG(t, 16, 16)), "white.jpg")
	if err != nil {
		t.Fatal(err)
	}
	wp := &warper{p: photo, m: m, w: 16, h: 16, samples: 1}
	for name, args := range map[string][3]float64{
		"NaN coords":    {math.NaN(), math.NaN(), 1},
		"NaN x":         {math.NaN(), 4, 1},
		"NaN y":         {4, math.NaN(), 1},
		"Inf x":         {math.Inf(1), 4, 1},
		"NaN gain":      {4, 4, math.NaN()},
		"positive Inf":  {4, 4, math.Inf(1)},
		"negative Inf":  {4, 4, math.Inf(-1)},
		"from singular": {sx, sy, gain},
	} {
		if got := wp.sample(args[0], args[1], args[2]); got != ([4]float64{}) {
			t.Errorf("%s: sample = %v, want zero", name, got)
		}
	}
}

// The straightness tests photograph a grid of straight lines through a
// "camera" (a lens model or a tilted view written out here, apart from the
// renderer), correct the photo through the whole save path (JPEG in, Render,
// JPEG out), and measure how far each line strays from a straight one.

const (
	gridW = 600
	gridH = 400
	// straightTolerance is how far, in pixels of a 600 × 400 photo, a
	// corrected line may stray from the straight line fitted through it.
	straightTolerance = 1.0
)

// gridFractions are where the grid's lines run, as fractions of the frame.
var gridFractions = []float64{0.2, 0.4, 0.6, 0.8}

// photographGrid draws the grid's lines as a camera mapping frame pixels to
// photo pixels would record them, and encodes the photo as a JPEG.
func photographGrid(t *testing.T, camera func(x, y float64) (float64, float64)) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, gridW, gridH))
	for i := range img.Pix {
		img.Pix[i] = 255
	}
	dot := func(x, y float64) {
		for dy := -2; dy <= 2; dy++ {
			for dx := -2; dx <= 2; dx++ {
				px, py := int(math.Floor(x))+dx, int(math.Floor(y))+dy
				if math.Hypot(float64(px)+0.5-x, float64(py)+0.5-y) <= 1.6 {
					img.Set(px, py, color.Black)
				}
			}
		}
	}
	const steps = 6000
	for _, f := range gridFractions {
		for i := range steps + 1 {
			s := float64(i) / steps
			dot(camera(s*gridW, f*gridH))
			dot(camera(f*gridW, s*gridH))
		}
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, &jpeg.Options{Quality: 95}); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// worstStray finds each grid line in img near where it should run and
// returns the farthest any of them strays from the straight line fitted
// through it, in pixels, or +Inf when a line is not where it should be at
// all. Only the middle 80% of each line is measured, so
// the crossings near the edge of a warped photo do not count.
func worstStray(img image.Image) float64 {
	b := img.Bounds()
	dark := func(x, y int) float64 {
		r, g, bl, _ := img.At(b.Min.X+x, b.Min.Y+y).RGBA()
		return math.Max(0, 1-float64(r+g+bl)/3/65535*1.25)
	}
	worst := 0.0
	measure := func(n, length int, at func(along, across int) float64, expect float64) {
		var xs, ys []float64
		for along := length / 10; along < length*9/10; along++ {
			// Skip where a crossing line runs through.
			crossing := false
			for _, f := range gridFractions {
				if math.Abs(float64(along)-f*float64(length)) < 8 {
					crossing = true
				}
			}
			if crossing {
				continue
			}
			sum, weight := 0.0, 0.0
			for across := int(expect) - 14; across <= int(expect)+14; across++ {
				if across < 0 || across >= n {
					continue
				}
				d := at(along, across)
				sum += d * (float64(across) + 0.5)
				weight += d
			}
			if weight < 0.5 {
				worst = math.Inf(1)
				return
			}
			xs = append(xs, float64(along))
			ys = append(ys, sum/weight)
		}
		worst = math.Max(worst, strayFromFit(xs, ys))
	}
	w, h := b.Dx(), b.Dy()
	for _, f := range gridFractions {
		measure(h, w, func(along, across int) float64 { return dark(along, across) }, f*float64(h))
		measure(w, h, func(along, across int) float64 { return dark(across, along) }, f*float64(w))
	}
	return worst
}

// strayFromFit is the largest distance of a point from the least-squares
// line through all of them.
func strayFromFit(xs, ys []float64) float64 {
	n := float64(len(xs))
	var sx, sy, sxx, sxy float64
	for i := range xs {
		sx += xs[i]
		sy += ys[i]
		sxx += xs[i] * xs[i]
		sxy += xs[i] * ys[i]
	}
	slope := (n*sxy - sx*sy) / (n*sxx - sx*sx)
	intercept := (sy - slope*sx) / n
	worst := 0.0
	for i := range xs {
		worst = math.Max(worst, math.Abs(ys[i]-(slope*xs[i]+intercept))/math.Hypot(1, slope))
	}
	return worst
}

func decodeJPEG(t *testing.T, b []byte) image.Image {
	t.Helper()
	img, err := jpeg.Decode(bytes.NewReader(b))
	if err != nil {
		t.Fatal(err)
	}
	return img
}

// geometryRender corrects a photo at full size, through the path Save takes.
func geometryRender(t *testing.T, photo []byte, name string, g Geometry) ([]byte, EncodeResult) {
	t.Helper()
	p, err := Decode(bytes.NewReader(photo), name)
	if err != nil {
		t.Fatal(err)
	}
	var out bytes.Buffer
	result, err := Encode(EncodeParams{LoadedPhoto: p, Output: geometryPrepareFull(p, g), Dest: &out})
	if err != nil {
		t.Fatal(err)
	}
	return out.Bytes(), result
}

// quadCamera is a camera that looked at the frame at an angle: the frame's
// corners land on quad, in fractions of the photo.
func quadCamera(quad [4]GeometryPoint) func(x, y float64) (float64, float64) {
	frame := [4][2]float64{{0, 0}, {gridW, 0}, {gridW, gridH}, {0, gridH}}
	var to [4][2]float64
	for i, p := range quad {
		to[i] = [2]float64{p.X * gridW, p.Y * gridH}
	}
	hm := solveHomography(frame, to)
	return func(x, y float64) (float64, float64) {
		d := hm[6]*x + hm[7]*y + hm[8]
		return (hm[0]*x + hm[1]*y + hm[2]) / d, (hm[3]*x + hm[4]*y + hm[5]) / d
	}
}

func TestCorrectionsStraightenAPhotographedGrid(t *testing.T) {
	t.Parallel()
	r := math.Hypot(gridW, gridH) / 2
	// A barrel lens: the lens model written out in the frame's pixels.
	barrel := func(k float64) func(x, y float64) (float64, float64) {
		return func(x, y float64) (float64, float64) {
			qx, qy := (x-gridW/2)/r, (y-gridH/2)/r
			f := 1 - k + k*(qx*qx+qy*qy)
			return gridW/2 + qx*f*r, gridH/2 + qy*f*r
		}
	}
	// A lensfun camera in Hugin coordinates (r_h = 1 at half the calibration
	// sensor's shorter side), scaled by calibrationCrop / cameraCrop.
	huginCamera := func(cropRatio float64, factor func(rh float64) float64) func(x, y float64) (float64, float64) {
		// 600x400 is 3:2, so half the shorter side is gridH/2 = 200 px.
		halfShort := float64(gridH) / 2
		return func(x, y float64) (float64, float64) {
			dx, dy := x-gridW/2, y-gridH/2
			rh := math.Hypot(dx, dy) / halfShort * cropRatio
			f := factor(rh)
			return gridW/2 + dx*f, gridH/2 + dy*f
		}
	}
	// The top of the frame 15% narrower each side: a building leaning back.
	leaning := [4]GeometryPoint{{0.15, 0}, {0.85, 0}, {1, 1}, {0, 1}}
	// A sign photographed from below and to the right.
	sign := [4]GeometryPoint{{0.12, 0.08}, {0.95, 0.2}, {0.85, 0.93}, {0.05, 0.85}}
	s32 := math.Hypot(1.5, 1)
	for name, tc := range map[string]struct {
		camera func(x, y float64) (float64, float64)
		fix    Geometry
	}{
		"vertical keystone":   {quadCamera(leaning), Geometry{Vertical: 0.3 / maxKeystone}},
		"horizontal keystone": {quadCamera([4]GeometryPoint{{0, 0}, {1, 0.1}, {1, 0.9}, {0, 1}}), Geometry{Horizontal: 0.2 / maxKeystone}},
		"four corners":        {quadCamera(sign), Geometry{Corners: sign[:]}},
		"barrel distortion":   {barrel(-0.15), Geometry{Distortion: 0.15 / maxDistortion}},
		"pincushion":          {barrel(0.12), Geometry{Distortion: -0.12 / maxDistortion}},
		"lensfun poly3": {
			huginCamera(1, func(rh float64) float64 { return 1 - (-0.04) + (-0.04)*rh*rh }),
			Geometry{LensProfile: &LensProfile{Distortion: &LensDistortion{Model: LensDistortionModelPoly3, K1: -0.04, Scale: s32}}},
		},
		"lensfun poly5": {
			huginCamera(1, func(rh float64) float64 { return 1 + (-0.06)*rh*rh + 0.006*rh*rh*rh*rh }),
			Geometry{LensProfile: &LensProfile{Distortion: &LensDistortion{Model: LensDistortionModelPoly5, K1: -0.06, K2: 0.006, Scale: s32}}},
		},
		"lensfun ptlens": {
			huginCamera(1, func(rh float64) float64 {
				a, b, c := 0.01, -0.08, 0.01
				return a*rh*rh*rh + b*rh*rh + c*rh + (1 - a - b - c)
			}),
			Geometry{LensProfile: &LensProfile{Distortion: &LensDistortion{Model: LensDistortionModelPTLens, A: 0.01, B: -0.08, C: 0.01, Scale: s32}}},
		},
		"lensfun ptlens with APS-C crop": {
			huginCamera(1.0/1.5, func(rh float64) float64 {
				a, b, c := 0.02, -0.09, 0.01
				return a*rh*rh*rh + b*rh*rh + c*rh + (1 - a - b - c)
			}),
			Geometry{LensProfile: &LensProfile{Distortion: &LensDistortion{Model: LensDistortionModelPTLens, A: 0.02, B: -0.09, C: 0.01, Scale: s32 / 1.5}}},
		},
	} {
		t.Run(name, func(t *testing.T) {
			photo := photographGrid(t, tc.camera)
			if stray := worstStray(decodeJPEG(t, photo)); stray < 5 {
				t.Fatalf("the photographed grid strays only %.2f px; the camera bends nothing", stray)
			}
			out, result := geometryRender(t, photo, "grid.jpg", tc.fix)
			if result.Format != "jpeg" || result.Width != gridW || result.Height != gridH {
				t.Fatalf("rendered %+v", result)
			}
			if stray := worstStray(decodeJPEG(t, out)); stray > straightTolerance {
				t.Errorf("a corrected line strays %.2f px from straight, over %.1f", stray, straightTolerance)
			}
		})
	}
}

func whiteJPEG(t *testing.T, w, h int) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for i := range img.Pix {
		img.Pix[i] = 255
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, &jpeg.Options{Quality: 95}); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// darkestEdge is the darkest pixel on the image's outer rows and columns,
// as 0 (black) to 255.
func darkestEdge(img image.Image) uint8 {
	b := img.Bounds()
	darkest := uint8(255)
	for x := b.Min.X; x < b.Max.X; x++ {
		for y := b.Min.Y; y < b.Max.Y; y++ {
			if x != b.Min.X && x != b.Max.X-1 && y != b.Min.Y && y != b.Max.Y-1 {
				continue
			}
			g := color.GrayModel.Convert(img.At(x, y)).(color.Gray).Y
			darkest = min(darkest, g)
		}
	}
	return darkest
}

func TestCropToCleanLeavesNoEmptyEdge(t *testing.T) {
	photo := whiteJPEG(t, 300, 200)
	g := Geometry{Distortion: 1, Vertical: 0.5}
	out, _ := geometryRender(t, photo, "white.jpg", g)
	if darkestEdge(decodeJPEG(t, out)) > 40 {
		t.Fatal("correcting barrel distortion left no empty area to crop; the test checks nothing")
	}
	g.CropToClean = true
	out, result := geometryRender(t, photo, "white.jpg", g)
	if result.Width >= 300 || result.Height >= 200 {
		t.Fatalf("cropped to %dx%d, no smaller than the photo", result.Width, result.Height)
	}
	if ratio := float64(result.Width) / float64(result.Height); math.Abs(ratio-1.5) > 0.02 {
		t.Errorf("cropped to %dx%d, not the photo's 3:2", result.Width, result.Height)
	}
	if d := darkestEdge(decodeJPEG(t, out)); d < 200 {
		t.Errorf("the cropped photo's edge has a pixel at %d, an empty area left in", d)
	}
}

func TestVignetteBrightensTheCorners(t *testing.T) {
	t.Parallel()
	gray := image.NewGray(image.Rect(0, 0, 200, 100))
	for i := range gray.Pix {
		gray.Pix[i] = 100
	}
	var buf bytes.Buffer
	if err := png.Encode(&buf, gray); err != nil {
		t.Fatal(err)
	}
	out, result := geometryRender(t, buf.Bytes(), "gray.png", Geometry{Vignette: 1})
	if result.Format != "png" {
		t.Fatalf("a PNG rendered as %s", result.Format)
	}
	img, err := png.Decode(bytes.NewReader(out))
	if err != nil {
		t.Fatal(err)
	}
	level := func(x, y int) uint8 { return color.GrayModel.Convert(img.At(x, y)).(color.Gray).Y }
	if c := level(100, 50); c < 99 || c > 101 {
		t.Errorf("the center moved to %d", c)
	}
	// A corner pixel's center is just inside radius 1, where the gain is 2.
	if c := level(0, 0); c < 190 || c > 200 {
		t.Errorf("the corner is %d, want about 200", c)
	}
}

func TestVignettePAProfileRestoresUniformGray(t *testing.T) {
	t.Parallel()
	const w, h = 150, 100
	const base = 180.0
	k1, k2, k3 := -0.65, 0.2, -0.05
	scale := 1.0 / 1.5
	halfDiag := math.Hypot(w, h) / 2

	src := image.NewGray(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			rv := math.Hypot(float64(x)+0.5-w/2, float64(y)+0.5-h/2) / halfDiag * scale
			r2 := rv * rv
			falloff := 1 + k1*r2 + k2*r2*r2 + k3*r2*r2*r2
			src.SetGray(x, y, color.Gray{Y: uint8(math.Round(base * falloff))})
		}
	}
	var buf bytes.Buffer
	if err := png.Encode(&buf, src); err != nil {
		t.Fatal(err)
	}
	g := Geometry{LensProfile: &LensProfile{
		Name:       "Test PA",
		Vignetting: &LensVignetting{Model: LensVignettingModelPA, K1: k1, K2: k2, K3: k3, Scale: scale},
	}}
	out, _ := geometryRender(t, buf.Bytes(), "vig.png", g)
	img, err := png.Decode(bytes.NewReader(out))
	if err != nil {
		t.Fatal(err)
	}
	level := func(x, y int) uint8 { return color.GrayModel.Convert(img.At(x, y)).(color.Gray).Y }
	for _, pt := range [][2]int{{w / 2, h / 2}, {0, 0}, {w - 1, h - 1}, {w / 4, h / 4}} {
		if got := level(pt[0], pt[1]); math.Abs(float64(got)-base) > 2 {
			t.Errorf("pixel (%d,%d) = %d, want %.0f ± 2", pt[0], pt[1], got, base)
		}
	}
}

// geometryExifJPEG puts an EXIF segment naming orientation, an XMP segment and an
// Adobe segment after a JPEG's SOI.
func geometryExifJPEG(t *testing.T, img image.Image, orientation byte) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, &jpeg.Options{Quality: 95}); err != nil {
		t.Fatal(err)
	}
	tiff := []byte("MM\x00\x2a\x00\x00\x00\x08\x00\x01\x01\x12\x00\x03\x00\x00\x00\x01\x00" +
		string([]byte{orientation}) + "\x00\x00\x00\x00\x00\x00")
	exif := append([]byte("Exif\x00\x00"), tiff...)
	xmp := []byte("http://ns.adobe.com/xap/1.0/\x00<x:xmpmeta MotionPhoto/>")
	adobe := []byte("Adobe\x00\x64\x00\x00\x00\x00\x01")
	segment := func(marker byte, payload []byte) []byte {
		n := len(payload) + 2
		return append([]byte{0xff, marker, byte(n >> 8), byte(n)}, payload...)
	}
	b := buf.Bytes()
	out := append([]byte{}, b[:2]...)
	out = append(out, segment(0xe1, exif)...)
	out = append(out, segment(0xe1, xmp)...)
	out = append(out, segment(0xee, adobe)...)
	return append(out, b[2:]...)
}

func TestJPEGKeepsItsEXIFAndOrientation(t *testing.T) {
	t.Parallel()
	// A gradient, stored on its side with EXIF orientation 6.
	upright := image.NewRGBA(image.Rect(0, 0, 160, 120))
	for y := range 120 {
		for x := range 160 {
			upright.Set(x, y, color.RGBA{R: uint8(x * 255 / 160), G: uint8(y * 255 / 120), B: 80, A: 255})
		}
	}
	stored := image.NewRGBA(image.Rect(0, 0, 120, 160))
	for y := range 160 {
		for x := range 120 {
			// Orientation 6 shows stored (x, y) at upright (h-1-y, x).
			stored.Set(x, y, upright.At(159-y, x))
		}
	}
	g := Geometry{Vertical: 0.6, Distortion: 0.3}
	sideways, result := geometryRender(t, geometryExifJPEG(t, stored, 6), "side.jpg", g)
	if result.Width != 120 || result.Height != 160 {
		t.Fatalf("rendered %dx%d, not in the stored frame", result.Width, result.Height)
	}
	if GetOrientation(bytes.NewReader(sideways), ImageFormatFromPath("x.jpg")) != 6 {
		t.Error("the EXIF orientation was not carried over")
	}
	if !bytes.Contains(sideways, []byte("Exif\x00\x00")) {
		t.Error("the EXIF segment was dropped")
	}
	if bytes.Contains(sideways, []byte("MotionPhoto")) || bytes.Contains(sideways, []byte("Adobe\x00")) {
		t.Error("XMP or the Adobe segment was carried over")
	}

	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, upright, &jpeg.Options{Quality: 95}); err != nil {
		t.Fatal(err)
	}
	straight, _ := geometryRender(t, buf.Bytes(), "up.jpg", g)
	turned, err := DecodeImageUpright(bytes.NewReader(sideways))
	if err != nil {
		t.Fatal(err)
	}
	want := decodeJPEG(t, straight)
	if turned.Bounds().Size() != want.Bounds().Size() {
		t.Fatalf("upright size %v, want %v", turned.Bounds().Size(), want.Bounds().Size())
	}
	var diff, n float64
	for y := range 120 {
		for x := range 160 {
			a, _, _, _ := turned.At(turned.Bounds().Min.X+x, turned.Bounds().Min.Y+y).RGBA()
			b, _, _, _ := want.At(x, y).RGBA()
			diff += math.Abs(float64(a>>8) - float64(b>>8))
			n++
		}
	}
	if mean := diff / n; mean > 3 {
		t.Errorf("the sideways photo corrected and turned upright differs by %.1f a pixel from the upright one corrected", mean)
	}
}

func TestPreviewDrawsTheSaveSmaller(t *testing.T) {
	t.Parallel()
	photo := photographGrid(t, quadCamera([4]GeometryPoint{{0.2, 0}, {0.8, 0}, {1, 1}, {0, 1}}))
	g := Geometry{Vertical: 0.6, Distortion: 0.2}
	full, _ := geometryRender(t, photo, "grid.jpg", g)
	var out bytes.Buffer
	result, err := PreviewGeometry(PreviewGeometryParams{Source: bytes.NewReader(photo), Name: "grid.jpg", Geometry: g, MaxSide: gridW / 2, Dest: &out})
	if err != nil {
		t.Fatal(err)
	}
	if result.Width != gridW/2 || result.Height != gridH/2 {
		t.Fatalf("previewed at %dx%d, want %dx%d", result.Width, result.Height, gridW/2, gridH/2)
	}
	small, want := decodeJPEG(t, out.Bytes()), decodeJPEG(t, full)
	var diff, n float64
	for y := range result.Height {
		for x := range result.Width {
			a, _, _, _ := small.At(x, y).RGBA()
			var sum float64
			for _, d := range [4][2]int{{0, 0}, {1, 0}, {0, 1}, {1, 1}} {
				b, _, _, _ := want.At(2*x+d[0], 2*y+d[1]).RGBA()
				sum += float64(b >> 8)
			}
			diff += math.Abs(float64(a>>8) - sum/4)
			n++
		}
	}
	if mean := diff / n; mean > 6 {
		t.Errorf("the preview differs from the save, shrunk, by %.1f a pixel", mean)
	}
}

func TestPreviewRefusesWhatItCannotDecode(t *testing.T) {
	t.Parallel()
	_, err := PreviewGeometry(PreviewGeometryParams{
		Source: strings.NewReader("\x00\x00\x00\x18ftyp\x00heic not really"), Name: "IMG.heic", Dest: &bytes.Buffer{},
	})
	if !errors.Is(err, ErrUnsupportedImage) {
		t.Errorf("got %v, want ErrUnsupportedImage", err)
	}
}

type saveFixture struct {
	fs    vfs.VFS
	root  string
	store *EditStore
}

func newSaveFixture(t *testing.T) *saveFixture {
	t.Helper()
	root := t.TempDir()
	fsys, err := vfstest.NewLocalVFS(root, "files")
	if err != nil {
		t.Fatal(err)
	}
	return &saveFixture{fs: fsys, root: root, store: NewEditStore()}
}

func (f *saveFixture) write(t *testing.T, rel string, b []byte) {
	t.Helper()
	full := filepath.Join(f.root, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(full, b, 0o644); err != nil {
		t.Fatal(err)
	}
}

func (f *saveFixture) sum(t *testing.T, rel string) [32]byte {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(f.root, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatal(err)
	}
	return sha256.Sum256(b)
}

func TestGeometrySaveKeepsTheOriginalForRevert(t *testing.T) {
	t.Parallel()
	f := newSaveFixture(t)
	photo := geometryExifJPEG(t, image.NewGray(image.Rect(0, 0, 64, 48)), 1)
	f.write(t, "Trip/house.jpg", photo)
	before := f.sum(t, "Trip/house.jpg")
	ctx := context.Background()

	result, err := SaveGeometry(SaveGeometryParams{
		Ctx: ctx, FS: f.fs, Store: f.store, Path: "Trip/house.jpg",
		Geometry: Geometry{Vertical: 0.5},
	})
	if err != nil {
		t.Fatal(err)
	}
	if result != "Trip/house.jpg" {
		t.Errorf("saved to %q", result)
	}
	if f.sum(t, "Trip/house.jpg") == before {
		t.Fatal("the photo did not change")
	}
	if f.sum(t, "Trip/.quark-originals/house.jpg") != before {
		t.Fatal("the kept original is not the photo's bytes")
	}
	if err := f.store.Revert(RevertParams{Ctx: ctx, FS: f.fs, Path: "Trip/house.jpg"}); err != nil {
		t.Fatal(err)
	}
	if f.sum(t, "Trip/house.jpg") != before {
		t.Error("revert did not restore the original's bytes")
	}
}

func TestSaveAsCopyLeavesTheOriginalAlone(t *testing.T) {
	t.Parallel()
	f := newSaveFixture(t)
	f.write(t, "house.jpg", whiteJPEG(t, 64, 48))
	before := f.sum(t, "house.jpg")

	result, err := SaveGeometry(SaveGeometryParams{
		Ctx: context.Background(), FS: f.fs, Store: f.store, Path: "house.jpg", AsCopy: true,
		Geometry: Geometry{Distortion: 0.5, CropToClean: true},
	})
	if err != nil {
		t.Fatal(err)
	}
	if result != "house (edited).jpg" {
		t.Errorf("copied to %q", result)
	}
	if f.sum(t, "house.jpg") != before {
		t.Error("the original changed")
	}
	if _, err := os.Stat(filepath.Join(f.root, ".quark-originals")); !os.IsNotExist(err) {
		t.Error("a copy kept an original aside")
	}
	if f.sum(t, result) == before {
		t.Error("the copy is the original")
	}
}

func TestSaveRefusesBeforeTouchingAnything(t *testing.T) {
	t.Parallel()
	f := newSaveFixture(t)
	f.write(t, "IMG.heic", []byte("\x00\x00\x00\x18ftyp\x00heic"))
	ctx := context.Background()
	for name, tc := range map[string]struct {
		params SaveGeometryParams
		want   error
	}{
		"bad geometry":     {SaveGeometryParams{Path: "IMG.heic", Geometry: Geometry{Vignette: 2}}, ErrInvalidGeometry},
		"nothing to apply": {SaveGeometryParams{Path: "IMG.heic", Geometry: Geometry{CropToClean: true}}, ErrInvalidGeometry},
		"missing photo":    {SaveGeometryParams{Path: "nope.jpg", Geometry: Geometry{Vignette: 0.5}}, ErrNotFound},
		"HEIC":             {SaveGeometryParams{Path: "IMG.heic", Geometry: Geometry{Vignette: 0.5}}, ErrUnsupportedImage},
	} {
		tc.params.Ctx, tc.params.FS, tc.params.Store = ctx, f.fs, f.store
		if _, err := SaveGeometry(tc.params); !errors.Is(err, tc.want) {
			t.Errorf("%s: got %v, want %v", name, err, tc.want)
		}
	}
	if _, err := os.Stat(filepath.Join(f.root, ".quark-originals")); !os.IsNotExist(err) {
		t.Error("a refused save kept an original aside")
	}
}
