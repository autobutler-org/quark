package photos

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"os"
	"reflect"
	"regexp"
	"strconv"
	"strings"
	"testing"

	"golang.org/x/image/font/gofont/goregular"
)

// The fixture quark_widgets' PhotoMarkupMark test writes with toJson.
const markupTextFixture = "../../packages/quark_widgets/test/fixtures/photo_markup_text_mark.json"

func textMark(text string, size float64, at MarkupPoint) MarkupMark {
	return MarkupMark{Tool: MarkupText, Points: []MarkupPoint{at}, Color: markupRed, Text: text, Size: size}
}

// The editor's preview and the save set text in the same font: the TTF
// quark_widgets bundles is Go Regular, byte for byte.
func TestMarkupTextFontMatchesTheEditors(t *testing.T) {
	t.Parallel()
	bundled, err := os.ReadFile("../../packages/quark_widgets/fonts/GoRegular.ttf")
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(bundled, goregular.TTF) {
		t.Fatal("packages/quark_widgets/fonts/GoRegular.ttf is not golang.org/x/image's Go Regular; copy goregular.TTF over it")
	}
}

// The editor drops exactly the characters the Quark refuses: its list of
// what Go Regular draws is the font's own.
func TestMarkupTextCoverageMatchesTheEditors(t *testing.T) {
	t.Parallel()
	src, err := os.ReadFile("../../packages/quark_widgets/lib/src/models/photo_markup_text_coverage.dart")
	if err != nil {
		t.Fatal(err)
	}
	var editors [][2]rune
	for _, m := range regexp.MustCompile(`\(0x([0-9A-F]+), 0x([0-9A-F]+)\)`).FindAllStringSubmatch(string(src), -1) {
		lo, _ := strconv.ParseInt(m[1], 16, 32)
		hi, _ := strconv.ParseInt(m[2], 16, 32)
		editors = append(editors, [2]rune{rune(lo), rune(hi)})
	}
	if want := markupTextCoverage(); !reflect.DeepEqual(editors, want) {
		var b strings.Builder
		for _, r := range want {
			fmt.Fprintf(&b, "  (0x%04X, 0x%04X),\n", r[0], r[1])
		}
		t.Fatalf("photoMarkupTextCoverage has %d ranges, Go Regular %d; the list should read:\n%s", len(editors), len(want), b.String())
	}
}

// A text mark as the editor's toJson writes it decodes, validates, and
// encodes back to the same JSON.
func TestMarkupTextMarkRoundTrips(t *testing.T) {
	t.Parallel()
	fixture, err := os.ReadFile(markupTextFixture)
	if err != nil {
		t.Fatal(err)
	}
	var mark MarkupMark
	if err := json.Unmarshal(fixture, &mark); err != nil {
		t.Fatal(err)
	}
	if err := (Markup{Marks: []MarkupMark{mark}}).Validate(); err != nil {
		t.Fatalf("Validate = %v", err)
	}
	back, err := json.Marshal(mark)
	if err != nil {
		t.Fatal(err)
	}
	var want, got any
	if err := json.Unmarshal(fixture, &want); err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal(back, &got); err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("round trip = %s, want %s", back, fixture)
	}
}

func TestMarkupTextValidateRefuses(t *testing.T) {
	t.Parallel()
	at := MarkupPoint{0.1, 0.1}
	twoPoints := textMark("hi", 0.05, at)
	twoPoints.Points = append(twoPoints.Points, at)
	cases := map[string]MarkupMark{
		"empty":           textMark("", 0.05, at),
		"only spaces":     textMark(" \n ", 0.05, at),
		"too long":        textMark(strings.Repeat("a", MaxMarkupTextRunes+1), 0.05, at),
		"too many lines":  textMark(strings.Repeat("a\n", MaxMarkupTextLines)+"a", 0.05, at),
		"no glyph":        textMark("hi 🙂", 0.05, at),
		"control":         textMark("a\tb", 0.05, at),
		"carriage return": textMark("a\r\nb", 0.05, at),
		"bad UTF-8":       textMark("a\xffb", 0.05, at),
		"zero size":       textMark("hi", 0, at),
		"too big":         textMark("hi", MaxMarkupTextSize*1.01, at),
		"two points":      twoPoints,
		"off photo":       textMark("hi", 0.05, MarkupPoint{1.1, 0.5}),
	}
	for name, mark := range cases {
		t.Run(name, func(t *testing.T) {
			if err := (Markup{Marks: []MarkupMark{mark}}).Validate(); !errors.Is(err, ErrInvalidMarkup) {
				t.Fatalf("Validate = %v, want ErrInvalidMarkup", err)
			}
		})
	}
	perEdit := make([]MarkupMark, MaxMarkupTextRunesPerEdit/MaxMarkupTextRunes+1)
	for i := range perEdit {
		perEdit[i] = textMark(strings.Repeat("a", MaxMarkupTextRunes), 0.05, at)
	}
	if err := (Markup{Marks: perEdit}).Validate(); !errors.Is(err, ErrInvalidMarkup) {
		t.Fatalf("Validate of %d characters = %v, want ErrInvalidMarkup", len(perEdit)*MaxMarkupTextRunes, err)
	}
	ok := textMark(strings.Repeat("é", MaxMarkupTextRunes-MaxMarkupTextLines+1)+strings.Repeat("\n", MaxMarkupTextLines-1), MaxMarkupTextSize, at)
	if err := (Markup{Marks: []MarkupMark{ok, textMark("Ωδ Жж ½ €", 0.01, at)}}).Validate(); err != nil {
		t.Fatalf("Validate = %v", err)
	}
}

// Text is filled in its color, an "O"'s counter keeps the photo, and the
// photo outside the glyphs is untouched.
func TestMarkupTextFillsGlyphsAndKeepsCounters(t *testing.T) {
	t.Parallel()
	// An em of 0.25 × 400 = 100 pixels puts the baseline 95 pixels down.
	got := renderMarkupPNG(t, markupFlat(400, 400, markupGray), Markup{Marks: []MarkupMark{
		textMark("O", 0.25, MarkupPoint{0.1, 0.1}),
	}})
	o := markupBox(got, markupGray)
	if o.Empty() {
		t.Fatal("nothing was drawn")
	}
	if o.Min.X < 40 || o.Max.Y > 40+95+2 || o.Min.Y < 40 {
		t.Fatalf("the O spans %v, want it right of x=40 and between y=40 and the baseline at 135", o)
	}
	mid := image.Pt((o.Min.X+o.Max.X)/2, (o.Min.Y+o.Max.Y)/2)
	if c := got.RGBAAt(mid.X, mid.Y); c != markupGray {
		t.Fatalf("the counter at %v = %v, want the photo", mid, c)
	}
	// The left of the O's ring, at its middle height, is solid.
	for x := o.Min.X; x < mid.X; x++ {
		if c := got.RGBAAt(x, mid.Y); c.R == 255 && c.G == 0 {
			return
		}
	}
	t.Fatalf("no solid red along the O's left side at y=%d", mid.Y)
}

// A second line sits MarkupTextLineHeight ems below the first.
func TestMarkupTextSetsOneLinePerNewline(t *testing.T) {
	t.Parallel()
	one := markupBox(renderMarkupPNG(t, markupFlat(200, 200, markupGray), Markup{Marks: []MarkupMark{
		textMark("H", 0.1, MarkupPoint{0.1, 0.1}),
	}}), markupGray)
	two := markupBox(renderMarkupPNG(t, markupFlat(200, 200, markupGray), Markup{Marks: []MarkupMark{
		textMark("H\nH", 0.1, MarkupPoint{0.1, 0.1}),
	}}), markupGray)
	// The em is 20 pixels, so the second H's bottom is 24 below the first's.
	if two.Min != one.Min || two.Max.X != one.Max.X || two.Max.Y-one.Max.Y != 24 {
		t.Fatalf("one line %v, two lines %v, want the second 24 pixels lower", one, two)
	}
}

// markupBox is the bounding box of the pixels of img that are not bg.
func markupBox(img *image.RGBA, bg interface{ RGBA() (r, g, b, a uint32) }) image.Rectangle {
	var box image.Rectangle
	for y := img.Rect.Min.Y; y < img.Rect.Max.Y; y++ {
		for x := img.Rect.Min.X; x < img.Rect.Max.X; x++ {
			r, g, b, a := img.RGBAAt(x, y).RGBA()
			br, bgG, bb, ba := bg.RGBA()
			if r != br || g != bgG || b != bb || a != ba {
				box = box.Union(image.Rect(x, y, x+1, y+1))
			}
		}
	}
	return box
}

// cspell:ignore goregular gofont xffb
