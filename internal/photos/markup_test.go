package photos

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"image"
	"image/color"
	"image/png"
	"runtime"
	"strconv"
	"testing"
)

var (
	markupGray = color.RGBA{R: 128, G: 128, B: 128, A: 255}
	markupRed  = MarkupColor{R: 255}
	markupBlue = MarkupColor{B: 255}
)

// flat is a w × h photo of one color.
func markupFlat(w, h int, c color.RGBA) *image.RGBA {
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			img.SetRGBA(x, y, c)
		}
	}
	return img
}

func markupEncodePNG(t *testing.T, img image.Image) []byte {
	t.Helper()
	var b bytes.Buffer
	if err := png.Encode(&b, img); err != nil {
		t.Fatal(err)
	}
	return b.Bytes()
}

// render runs the whole pipeline on a PNG and decodes the result.
func renderMarkupPNG(t *testing.T, img image.Image, m Markup) *image.RGBA {
	t.Helper()
	var out bytes.Buffer
	res, err := RenderMarkup(RenderMarkupParams{Source: bytes.NewReader(markupEncodePNG(t, img)), Name: "p.png", Markup: m, Dest: &out})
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

func markupOf(tool MarkupTool, c MarkupColor, width float64, pts ...MarkupPoint) MarkupMark {
	return MarkupMark{Tool: tool, Points: pts, Color: c, Width: width}
}

// markupPressed is mark drawn with a stylus pressing as hard as pressures.
func markupPressed(mark MarkupMark, pressures ...float64) MarkupMark {
	mark.Pressures = pressures
	return mark
}

func TestMarkupValidateRefuses(t *testing.T) {
	t.Parallel()
	ok := markupOf(MarkupPen, markupRed, 0.01, MarkupPoint{0.5, 0.5})
	tooMany := make([]MarkupMark, MaxMarkupMarks+1)
	for i := range tooMany {
		tooMany[i] = ok
	}
	cases := map[string]Markup{
		"no marks":           {},
		"too many marks":     {Marks: tooMany},
		"unknown tool":       {Marks: []MarkupMark{markupOf("spray", markupRed, 0.01, MarkupPoint{0.5, 0.5})}},
		"pen without points": {Marks: []MarkupMark{markupOf(MarkupPen, markupRed, 0.01)}},
		"too many points":    {Marks: []MarkupMark{markupOf(MarkupPen, markupRed, 0.01, make([]MarkupPoint, MaxMarkupPoints+1)...)}},
		"arrow of one point": {Marks: []MarkupMark{markupOf(MarkupArrow, markupRed, 0.01, MarkupPoint{0.1, 0.1})}},
		"rectangle of three": {Marks: []MarkupMark{markupOf(MarkupRectangle, markupRed, 0.01, MarkupPoint{0, 0}, MarkupPoint{1, 1}, MarkupPoint{0, 1})}},
		"zero width":         {Marks: []MarkupMark{markupOf(MarkupPen, markupRed, 0, MarkupPoint{0.5, 0.5})}},
		"too wide":           {Marks: []MarkupMark{markupOf(MarkupPen, markupRed, MaxMarkupWidth*1.01, MarkupPoint{0.5, 0.5})}},
		"point off photo":    {Marks: []MarkupMark{markupOf(MarkupEllipse, markupRed, 0.01, MarkupPoint{0, 0}, MarkupPoint{1.2, 1})}},
		"pressures short":    {Marks: []MarkupMark{markupPressed(markupOf(MarkupPen, markupRed, 0.01, MarkupPoint{0, 0}, MarkupPoint{1, 1}), 0.5)}},
		"pressure above 1":   {Marks: []MarkupMark{markupPressed(markupOf(MarkupPen, markupRed, 0.01, MarkupPoint{0.5, 0.5}), 1.5)}},
		"pressure below 0":   {Marks: []MarkupMark{markupPressed(markupOf(MarkupPen, markupRed, 0.01, MarkupPoint{0.5, 0.5}), -0.1)}},
		"pressured arrow":    {Marks: []MarkupMark{markupPressed(markupOf(MarkupArrow, markupRed, 0.01, MarkupPoint{0, 0}, MarkupPoint{1, 1}), 1, 1)}},
	}
	for name, m := range cases {
		t.Run(name, func(t *testing.T) {
			if err := m.Validate(); !errors.Is(err, ErrInvalidMarkup) {
				t.Fatalf("Validate = %v, want ErrInvalidMarkup", err)
			}
		})
	}
	valid := Markup{Marks: []MarkupMark{
		ok,
		markupOf(MarkupHighlighter, markupBlue, MaxMarkupWidth, MarkupPoint{0, 0}, MarkupPoint{1, 1}),
		markupOf(MarkupArrow, markupRed, 0.02, MarkupPoint{0, 0}, MarkupPoint{1, 1}),
		markupOf(MarkupRectangle, markupRed, 0.02, MarkupPoint{0.2, 0.2}, MarkupPoint{0.4, 0.4}),
		markupOf(MarkupEllipse, markupRed, 0.02, MarkupPoint{0.2, 0.2}, MarkupPoint{0.4, 0.4}),
		markupPressed(markupOf(MarkupPen, markupRed, 0.02, MarkupPoint{0.2, 0.2}, MarkupPoint{0.4, 0.4}), 0, 1),
	}}
	if err := valid.Validate(); err != nil {
		t.Fatalf("Validate = %v", err)
	}
}

// A pen line across the middle paints the pixels it covers in its color and
// leaves the rest of the photo as it was.
func TestMarkupPenPaintsItsLineOnly(t *testing.T) {
	t.Parallel()
	// 0.05 of the 100-pixel long side is a line 5 pixels wide.
	got := renderMarkupPNG(t, markupFlat(100, 60, markupGray), Markup{Marks: []MarkupMark{
		markupOf(MarkupPen, markupRed, 0.05, MarkupPoint{0.1, 0.5}, MarkupPoint{0.9, 0.5}),
	}})
	if c := got.RGBAAt(50, 30); c != (color.RGBA{R: 255, A: 255}) {
		t.Fatalf("on the line = %v, want markupRed", c)
	}
	for _, p := range []image.Point{{50, 20}, {50, 40}, {2, 30}, {97, 30}} {
		if c := got.RGBAAt(p.X, p.Y); c != markupGray {
			t.Fatalf("%v off the line = %v, want the photo", p, c)
		}
	}
}

// A pen line drawn harder toward one end is wider there: its width at each
// point is its pressure times the mark's width, and it narrows smoothly in
// between.
func TestMarkupPressureWidensTheLine(t *testing.T) {
	t.Parallel()
	// 0.1 of the 200-pixel long side: 4 pixels wide at the left end, 20 at
	// the right.
	got := renderMarkupPNG(t, markupFlat(200, 60, markupGray), Markup{Marks: []MarkupMark{
		markupPressed(markupOf(MarkupPen, markupRed, 0.1, MarkupPoint{0.1, 0.5}, MarkupPoint{0.4, 0.5}), 0.2, 1),
	}})
	red := color.RGBA{R: 255, A: 255}
	// Halfway, the line is 12 pixels wide.
	for _, p := range []image.Point{{20, 30}, {50, 25}, {50, 34}, {80, 21}, {80, 38}} {
		if c := got.RGBAAt(p.X, p.Y); c != red {
			t.Fatalf("%v on the line = %v, want markupRed", p, c)
		}
	}
	for _, p := range []image.Point{{20, 26}, {20, 33}, {50, 22}, {50, 37}} {
		if c := got.RGBAAt(p.X, p.Y); c != markupGray {
			t.Fatalf("%v off the line = %v, want the photo", p, c)
		}
	}
}

// A highlighter shows the photo through its color, and where it crosses
// itself it is no darker than anywhere else along it.
func TestMarkupHighlighterIsEvenWhereItCrossesItself(t *testing.T) {
	t.Parallel()
	got := renderMarkupPNG(t, markupFlat(100, 100, markupGray), Markup{Marks: []MarkupMark{
		markupOf(MarkupHighlighter, markupBlue, 0.06,
			MarkupPoint{0.2, 0.2}, MarkupPoint{0.8, 0.8}, MarkupPoint{0.8, 0.2}, MarkupPoint{0.2, 0.8}),
	}})
	crossing, along := got.RGBAAt(50, 50), got.RGBAAt(30, 30)
	if crossing != along {
		t.Fatalf("crossing = %v, along the line = %v, want the same", crossing, along)
	}
	if along == markupGray || along.B <= along.R || along.R == 0 {
		t.Fatalf("highlighted = %v, want the photo tinted markupBlue", along)
	}
}

// A rectangle and an ellipse are outlines: their middle keeps the photo.
func TestMarkupShapesAreOutlines(t *testing.T) {
	t.Parallel()
	for _, tool := range []MarkupTool{MarkupRectangle, MarkupEllipse} {
		t.Run(string(tool), func(t *testing.T) {
			got := renderMarkupPNG(t, markupFlat(100, 100, markupGray), Markup{Marks: []MarkupMark{
				markupOf(tool, markupRed, 0.04, MarkupPoint{0.2, 0.3}, MarkupPoint{0.8, 0.7}),
			}})
			if c := got.RGBAAt(50, 50); c != markupGray {
				t.Fatalf("middle = %v, want the photo", c)
			}
			// The left side's middle lies on both outlines.
			if c := got.RGBAAt(20, 50); c.R != 255 || c.G != 0 {
				t.Fatalf("left side = %v, want markupRed", c)
			}
			if c := got.RGBAAt(5, 5); c != markupGray {
				t.Fatalf("outside = %v, want the photo", c)
			}
		})
	}
}

// An arrow has a head at its second point, and none at its first.
func TestMarkupArrowHasAHeadAtItsTip(t *testing.T) {
	t.Parallel()
	got := renderMarkupPNG(t, markupFlat(200, 100, markupGray), Markup{Marks: []MarkupMark{
		markupOf(MarkupArrow, markupRed, 0.01, MarkupPoint{0.1, 0.5}, MarkupPoint{0.9, 0.5}),
	}})
	// The head's arms run back from (180, 50) at 30°, 8 pixels long: their
	// ends are near (173, 46) and (173, 54).
	for _, p := range []image.Point{{174, 46}, {174, 53}} {
		if c := got.RGBAAt(p.X, p.Y); c.R < 200 || c.G > 60 {
			t.Fatalf("head at %v = %v, want markupRed", p, c)
		}
	}
	for _, p := range []image.Point{{26, 46}, {26, 53}} {
		if c := got.RGBAAt(p.X, p.Y); c != markupGray {
			t.Fatalf("tail at %v = %v, want the photo", p, c)
		}
	}
}

// Marks draw in order, so a later one covers an earlier one.
func TestMarkupLaterMarksCoverEarlierOnes(t *testing.T) {
	t.Parallel()
	got := renderMarkupPNG(t, markupFlat(100, 100, markupGray), Markup{Marks: []MarkupMark{
		markupOf(MarkupPen, markupRed, 0.05, MarkupPoint{0.1, 0.5}, MarkupPoint{0.9, 0.5}),
		markupOf(MarkupPen, markupBlue, 0.05, MarkupPoint{0.5, 0.1}, MarkupPoint{0.5, 0.9}),
	}})
	if c := got.RGBAAt(50, 50); c != (color.RGBA{B: 255, A: 255}) {
		t.Fatalf("crossing = %v, want markupBlue on top", c)
	}
}

// The photo rendered a band at a time, whatever the band, matches the photo
// rendered whole: a mark split across bands has no seam.
func TestMarkupBandsHaveNoSeams(t *testing.T) {
	t.Parallel()
	// 90 pixels wide rasterizes in fixed point, 600 in floating point.
	for _, w := range []int{90, 600} {
		t.Run(strconv.Itoa(w), func(t *testing.T) { markupBandsMatchWhole(t, w) })
	}
}

// markupSample is a markup of every kind of line: a pen through three points,
// a highlighter, an ellipse and an arrow.
func markupSample() Markup {
	return Markup{Marks: []MarkupMark{
		markupOf(MarkupPen, markupRed, 0.03, MarkupPoint{0.1, 0.1}, MarkupPoint{0.5, 0.9}, MarkupPoint{0.9, 0.2}),
		markupOf(MarkupHighlighter, markupBlue, 0.08, MarkupPoint{0.05, 0.5}, MarkupPoint{0.95, 0.55}),
		markupOf(MarkupEllipse, markupRed, 0.02, MarkupPoint{0.3, 0.3}, MarkupPoint{0.7, 0.8}),
		markupOf(MarkupArrow, markupBlue, 0.02, MarkupPoint{0.9, 0.9}, MarkupPoint{0.4, 0.4}),
	}}
}

// A markup with no pressures saves byte for byte as it did before pen
// pressure (#4643). The hashes are of the pixels RenderMarkup wrote for
// markupSample on a w × 150 photo, three bands tall, before pressure existed.
//
// The hashes were taken on amd64. Go fuses a multiply and an add into one
// rounding on arm64, so a blended pixel there can differ by one (#5153).
func TestMarkupWithoutPressuresRendersAsBefore(t *testing.T) {
	t.Parallel()
	if runtime.GOARCH != "amd64" {
		t.Skip("the pinned hashes hold only for amd64 floating point")
	}
	want := map[int]string{
		90:  "26ca61b4869a1076c3d9507e57214616ea95f8f41892838a12c2c262e8a4c5ef",
		600: "7141921382347e791397562d2058e8263f4b397301ed9c60d7ba5af460ab16da",
	}
	for w, hash := range want {
		sum := sha256.Sum256(renderMarkupPNG(t, markupFlat(w, 150, markupGray), markupSample()).Pix)
		if got := hex.EncodeToString(sum[:]); got != hash {
			t.Errorf("%d wide: hash = %s, want %s", w, got, hash)
		}
	}
}

func markupBandsMatchWhole(t *testing.T, w int) {
	src := markupEncodePNG(t, markupFlat(w, 70, markupGray))
	photo, err := Decode(bytes.NewReader(src), "p.png")
	if err != nil {
		t.Fatal(err)
	}
	m := markupSample()
	m.Marks = append(m.Marks, markupPressed(
		markupOf(MarkupHighlighter, markupRed, 0.06, MarkupPoint{0.1, 0.8}, MarkupPoint{0.3, 0.2}, MarkupPoint{0.35, 0.25}, MarkupPoint{0.9, 0.6}),
		0.1, 1, 0.05, 0.6,
	))
	// Two lines of text, each split across bands of every height below.
	m.Marks = append(m.Marks, MarkupMark{Tool: MarkupText, Points: []MarkupPoint{{0.05, 0.2}}, Color: markupBlue, Text: "Seam? Øg\nqjy @ 8%", Size: 0.12})
	whole := image.NewRGBA(image.Rect(0, 0, w, 70))
	prepareMarkup(context.Background(), photo, m).Renderer.Render(whole)
	for _, rows := range []int{1, 7, 16} {
		out := prepareMarkup(context.Background(), photo, m)
		for y := 0; y < 70; y += rows {
			band := image.NewRGBA(image.Rect(0, y, w, min(y+rows, 70)))
			out.Renderer.Render(band)
			for by := band.Rect.Min.Y; by < band.Rect.Max.Y; by++ {
				for x := range w {
					if band.RGBAAt(x, by) != whole.RGBAAt(x, by) {
						t.Fatalf("bands of %d: (%d, %d) = %v, whole = %v", rows, x, by, band.RGBAAt(x, by), whole.RGBAAt(x, by))
					}
				}
			}
		}
	}
}

func TestMarkupRenderStopsOnCanceledContext(t *testing.T) {
	t.Parallel()
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	var out bytes.Buffer
	_, err := RenderMarkup(RenderMarkupParams{
		Ctx: ctx, Source: bytes.NewReader(markupEncodePNG(t, markupFlat(10, 10, markupGray))), Name: "p.png", Dest: &out,
		Markup: Markup{Marks: []MarkupMark{markupOf(MarkupPen, markupRed, 0.1, MarkupPoint{0.5, 0.5})}},
	})
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("Render = %v, want context.Canceled", err)
	}
}

// cspell:ignore rasterizes nqjy
