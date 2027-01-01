package photos

import (
	"bytes"
	"context"
	"encoding/json"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"io"
	"math"
	"os"
	"testing"

	"github.com/autobutler-org/quark/pkg/vfs"
)

// detailVectorFile is testdata/detail_vectors.json: test pattern images,
// detail and effects adjustments, and the color each probe pixel must come
// out as, worked out by testdata/detail_vectors.py from the written
// formulas.
type detailVectorFile struct {
	Tolerance int `json:"tolerance"`
	Images    map[string]struct {
		Width  int `json:"width"`
		Height int `json:"height"`
	} `json:"images"`
	Vectors []struct {
		Name        string      `json:"name"`
		Image       string      `json:"image"`
		Adjustments Adjustments `json:"adjustments"`
		Probes      []struct {
			X      int      `json:"x"`
			Y      int      `json:"y"`
			Expect [3]uint8 `json:"expect"`
		} `json:"probes"`
	} `json:"vectors"`
}

// patternHash is detail_vectors.py's mix: MurmurHash3's finalizer over the
// point and a seed.
func patternHash(x, y int, seed uint32) uint32 {
	k := uint32(x)*0x8da6b343 ^ uint32(y)*0xd8163841 ^ seed
	k ^= k >> 16
	k *= 0x85ebca6b
	k ^= k >> 13
	k *= 0xc2b2ae35
	k ^= k >> 16
	return k
}

// testPattern is detail_vectors.py's pattern: checks, ramps and hashed
// noise.
func testPattern(w, h int) *image.RGBA {
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			n := int(patternHash(x, y, 0x1234567))
			img.SetRGBA(x, y, color.RGBA{
				R: uint8(30 + 140*((x/37+y/23)%2) + n&31),
				G: uint8(50 + x*120/w + (n>>5)&31),
				B: uint8(70 + y*100/h + (n>>10)&15 + 40*((x/53)%2)),
				A: 255,
			})
		}
	}
	return img
}

// TestDetailVectorsOnPreviewAndSave runs every detail and effects vector
// through the save, rendered in bands with their halo, written and read
// back, and through the preview at the photo's own size, rendered in one
// piece, and checks each probe pixel on both.
func TestDetailVectorsOnPreviewAndSave(t *testing.T) {
	raw, err := os.ReadFile("testdata/detail_vectors.json")
	if err != nil {
		t.Fatal(err)
	}
	var vf detailVectorFile
	if err := json.Unmarshal(raw, &vf); err != nil {
		t.Fatal(err)
	}
	if len(vf.Vectors) == 0 {
		t.Fatal("no vectors")
	}
	ctx := context.Background()
	sources := map[string][]byte{}
	for name, size := range vf.Images {
		sources[name] = adjustEncodePNG(t, testPattern(size.Width, size.Height))
	}
	for _, v := range vf.Vectors {
		// This one turns on every effect, so the race detector sees all the
		// code. All vectors take most of a minute there (#5807).
		if raceEnabled && v.Name != "everything" {
			continue
		}
		t.Run(v.Name, func(t *testing.T) {
			src := sources[v.Image]
			size := vf.Images[v.Image]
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
			preview := adjustRender(preparePreview(decodePhoto(t, src, "a.png"), v.Adjustments, max(size.Width, size.Height)))
			for _, path := range []struct {
				name string
				img  image.Image
			}{{"save", saved}, {"preview", preview}} {
				for _, p := range v.Probes {
					c := color.RGBAModel.Convert(path.img.At(p.X, p.Y)).(color.RGBA)
					if !adjustNear(c.R, p.Expect[0], vf.Tolerance) || !adjustNear(c.G, p.Expect[1], vf.Tolerance) || !adjustNear(c.B, p.Expect[2], vf.Tolerance) {
						t.Errorf("%s: pixel (%d, %d) = %d,%d,%d, want %v ±%d", path.name, p.X, p.Y, c.R, c.G, c.B, p.Expect, vf.Tolerance)
					}
				}
			}
		})
	}
}

// everyDetail sets every detail and effects slider.
var everyDetail = Adjustments{
	Clarity: 0.6, SharpenAmount: 0.9, SharpenRadius: 0.5, SharpenThreshold: 0.2,
	NoiseLuminance: 0.7, NoiseColor: 0.8,
	VignetteAmount: -0.6, VignetteMidpoint: -0.2, VignetteRoundness: 0.4, VignetteFeather: 0.3,
	GrainAmount: 0.4, GrainSize: 0.5,
}

// TestDetailRendersTheSameInAnyPieces renders a photo whole, in the bands
// the save asks for, and in narrow column strips as a JPEG turned a quarter
// is rendered, and wants the same bytes from each: the halo around a piece
// is wide enough that no pixel sees where the piece was cut.
func TestDetailRendersTheSameInAnyPieces(t *testing.T) {
	const w, h = 2400, 150
	p := decodePhoto(t, adjustEncodePNG(t, testPattern(w, h)), "a.png")
	out := prepareFull(p, everyDetail)
	if halo := out.Renderer.(*adjuster).detail.halo; halo < 3 || out.BandRows != 4*halo {
		t.Fatalf("halo %d, band of %d rows", halo, out.BandRows)
	}
	whole := adjustRender(out)
	for _, piece := range []image.Point{{w, out.BandRows}, {w, 7}, {37, h}} {
		img := image.NewRGBA(image.Rect(0, 0, w, h))
		for y := 0; y < h; y += piece.Y {
			for x := 0; x < w; x += piece.X {
				out.Renderer.Render(img.SubImage(image.Rect(x, y, min(x+piece.X, w), min(y+piece.Y, h))).(*image.RGBA))
			}
		}
		if !bytes.Equal(img.Pix, whole.Pix) {
			t.Fatalf("rendered in %d × %d pieces, the photo differs from rendering it whole", piece.X, piece.Y)
		}
	}
}

// TestGrainIsTheSameEveryTime: the grain comes from a fixed seed, so two
// renders of the same edit match, and it moves a flat gray up and down
// around where it was.
func TestGrainIsTheSameEveryTime(t *testing.T) {
	p := decodePhoto(t, adjustEncodePNG(t, uniform(300, 200, [3]uint8{128, 128, 128})), "a.png")
	adj := Adjustments{GrainAmount: 1, GrainSize: 1}
	a, b := adjustRender(prepareFull(p, adj)), adjustRender(prepareFull(p, adj))
	if !bytes.Equal(a.Pix, b.Pix) {
		t.Fatal("the same grain rendered twice differs")
	}
	lo, hi, sum := 255, 0, 0
	for i := 0; i < len(a.Pix); i += 4 {
		v := int(a.Pix[i])
		lo, hi, sum = min(lo, v), max(hi, v), sum+v
	}
	if mean := float64(sum) / float64(len(a.Pix)/4); hi-lo < 10 || math.Abs(mean-128) > 3 {
		t.Fatalf("grain spans %d to %d around a mean of %.1f, want a spread around 128", lo, hi, mean)
	}
}

// TestDetailPreviewShowsWhatTheSaveWrites is TestPreviewShowsWhatTheSaveWrites
// for the detail and effects sliders: the radii are shares of the long
// side, so a preview at a quarter of the size, averaged pixels in, matches
// the full render averaged down.
func TestDetailPreviewShowsWhatTheSaveWrites(t *testing.T) {
	const w, h, side = 1600, 1200, 400
	p := decodePhoto(t, adjustEncodePNG(t, testPattern(w, h)), "a.png")
	for _, tc := range []struct {
		name string
		adj  Adjustments
	}{
		{"sharpening", Adjustments{SharpenAmount: 1, SharpenRadius: 1}},
		{"noise reduction", Adjustments{NoiseLuminance: 1, NoiseColor: 1}},
		{"clarity", Adjustments{Clarity: 1}},
		{"vignette", Adjustments{VignetteAmount: -1, VignetteRoundness: -0.5}},
		{"grain", Adjustments{GrainAmount: 1, GrainSize: 1}},
		{"everything", everyDetail},
	} {
		if raceEnabled && tc.name != "everything" {
			continue
		}
		t.Run(tc.name, func(t *testing.T) {
			full := adjustRender(prepareFull(p, tc.adj))
			preview := adjustRender(preparePreview(p, tc.adj, side))
			var sum float64
			n := 0
			for y := range h / 4 {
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
						sum += math.Abs(float64(got) - acc[i]/16)
						n++
					}
				}
			}
			if mean := sum / float64(n); mean > 2 {
				t.Fatalf("preview differs from the save by %.2f on average", mean)
			}
		})
	}
}

func TestDetailSlidersHaveTheirRanges(t *testing.T) {
	for _, adj := range []Adjustments{
		{SharpenAmount: -0.1}, {SharpenThreshold: -0.5}, {NoiseLuminance: -1}, {NoiseColor: 1.5},
		{GrainAmount: -0.2}, {GrainSize: 1.1}, {Clarity: -1.1}, {VignetteFeather: math.NaN()},
		{VignetteAmount: 2}, {VignetteMidpoint: -1.5}, {VignetteRoundness: 1.01}, {SharpenRadius: -2},
	} {
		if err := adj.Validate(); err == nil {
			t.Fatalf("%+v is valid", adj)
		}
	}
	for _, adj := range []Adjustments{
		{SharpenAmount: 1, SharpenRadius: -1, SharpenThreshold: 1}, {VignetteAmount: -1, VignetteFeather: -1},
		{GrainSize: -1}, {Clarity: -1},
	} {
		if err := adj.Validate(); err != nil {
			t.Fatalf("%+v: %v", adj, err)
		}
	}
	var adj Adjustments
	if err := json.Unmarshal([]byte(`{"sharpenAmount":0.5,"noiseColor":0.25,"vignetteRoundness":-0.5,"grainSize":1}`), &adj); err != nil {
		t.Fatal(err)
	}
	if adj.SharpenAmount != 0.5 || adj.NoiseColor != 0.25 || adj.VignetteRoundness != -0.5 || adj.GrainSize != 1 || adj.IsIdentity() {
		t.Fatalf("decoded %+v", adj)
	}
}

// countingRenderer fills its rectangles gray and counts them.
type countingRenderer struct{ calls int }

func (c *countingRenderer) Render(dst *image.RGBA) {
	c.calls++
	for i := range dst.Pix {
		dst.Pix[i] = 128
	}
}

// TestJPEGBandsFollowTheEncodersBlocks: the JPEG encoder reads blocks 16
// rows tall, so a band of rows that is not a multiple of 16 is rounded up
// to one; otherwise each block across a band's edge would render both
// bands again, column after column.
func TestJPEGBandsFollowTheEncodersBlocks(t *testing.T) {
	var b bytes.Buffer
	if err := jpeg.Encode(&b, uniform(256, 100, [3]uint8{1, 2, 3}), nil); err != nil {
		t.Fatal(err)
	}
	p := decodePhoto(t, b.Bytes(), "a.jpg")
	r := &countingRenderer{}
	if err := encode(context.Background(), io.Discard, p, Output{Width: 256, Height: 100, BandRows: 20, Renderer: r}); err != nil {
		t.Fatal(err)
	}
	if r.calls != 4 {
		t.Fatalf("rendered %d bands, want 4 of 32 rows", r.calls)
	}
}

// cspell:ignore finalizer

// TestDetailSlidersAtZeroAreNotWritten: adjustments without detail or
// effects write the JSON they wrote before #4538.
func TestDetailSlidersAtZeroAreNotWritten(t *testing.T) {
	out, err := json.Marshal(Adjustments{Tint: 0.1, GrainAmount: 0.5})
	if err != nil {
		t.Fatal(err)
	}
	want := `{"highlights":0,"shadows":0,"whites":0,"blacks":0,"localContrast":0,"vibrance":0,"tint":0.1,"grainAmount":0.5}`
	if string(out) != want {
		t.Fatalf("wrote %s, want %s", out, want)
	}
}
