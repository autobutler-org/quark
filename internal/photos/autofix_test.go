package photos

import (
	"encoding/json"
	"image"
	"image/color"
	"math"
	"os"
	"reflect"
	"testing"
)

// autoFixtures are the fixed image set auto-fix's values are pinned on
// (#4197): the corpus's real photos, and synthetic ones drawn here from
// integer arithmetic alone, so they are the same pixels on every machine.
func autoFixtures(t *testing.T) map[string]*LoadedPhoto {
	t.Helper()
	fixtures := map[string]*LoadedPhoto{}
	for name, file := range map[string]string{
		"corpus png":  "testdata/formats/png/photo.png",
		"corpus jpeg": "testdata/formats/jpeg/orientation-6.jpg",
	} {
		raw, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		fixtures[name] = decodePhoto(t, raw, file)
	}
	draw := func(name string, w, h int, at func(x, y int) color.RGBA) {
		img := image.NewRGBA(image.Rect(0, 0, w, h))
		for y := range h {
			for x := range w {
				img.SetRGBA(x, y, at(x, y))
			}
		}
		fixtures[name] = decodePhoto(t, adjustEncodePNG(t, img), name+".png")
	}
	// A dim, flat ramp with a blue cast: every step should move.
	draw("dim blue ramp", 300, 200, func(x, _ int) color.RGBA {
		v := uint8(40 + x*100/299)
		return color.RGBA{R: v, G: v + 5, B: v + 30, A: 255}
	})
	// A neutral ramp from black to white: already right, nothing moves.
	draw("full gray ramp", 256, 64, func(x, _ int) color.RGBA {
		v := uint8(x)
		return color.RGBA{R: v, G: v, B: v, A: 255}
	})
	// Black: too dark to balance or lift.
	draw("black", 64, 64, func(_, _ int) color.RGBA { return color.RGBA{A: 255} })
	// A bright, warm ramp: pulled down and cooled.
	draw("bright warm ramp", 200, 300, func(_, y int) color.RGBA {
		v := uint8(150 + y*80/299)
		return color.RGBA{R: v + 20, G: v, B: v - 40, A: 255}
	})
	// Half transparent: the clear half is left out of the histogram.
	draw("half clear", 100, 100, func(x, _ int) color.RGBA {
		if x < 50 {
			return color.RGBA{}
		}
		v := uint8(60 + x)
		return color.RGBA{R: v, G: v, B: v, A: 255}
	})
	return fixtures
}

// autoFixWant pins auto-fix's adjustments on each fixture. A change to the
// formula that moves one is a change people will see on their photos, and
// docs/architecture/photo-edits.md moves with it.
var autoFixWant = map[string]string{
	"black":            `{"highlights":0,"shadows":0,"whites":0,"blacks":0,"localContrast":0,"vibrance":0,"tint":0}`,
	"bright warm ramp": `{"highlights":0,"shadows":0,"whites":0,"blacks":0,"localContrast":0,"vibrance":0,"tint":0,"levels":{"rgb":{"black":0.25,"white":0.898,"gamma":0.667},"red":{"black":0,"white":1,"gamma":0.8},"green":{"black":0,"white":1,"gamma":0.892},"blue":{"black":0,"white":1,"gamma":1.25}}}`,
	"half clear":       `{"highlights":0,"shadows":0,"whites":0,"blacks":0,"localContrast":0,"vibrance":0,"tint":0,"levels":{"rgb":{"black":0.25,"white":0.75,"gamma":0.922}}}`,
	"corpus png":       `{"highlights":0,"shadows":0,"whites":0,"blacks":0,"localContrast":0,"vibrance":0,"tint":0,"levels":{"rgb":{"black":0.102,"white":1,"gamma":1},"red":{"black":0,"white":1,"gamma":0.931},"green":{"black":0,"white":1,"gamma":1.01},"blue":{"black":0,"white":1,"gamma":1.062}}}`,
	"corpus jpeg":      `{"highlights":0,"shadows":0,"whites":0,"blacks":0,"localContrast":0,"vibrance":0,"tint":0,"levels":{"rgb":{"black":0.09,"white":1,"gamma":1},"red":{"black":0,"white":1,"gamma":0.932},"blue":{"black":0,"white":1,"gamma":1.062}}}`,
	"dim blue ramp":    `{"highlights":0,"shadows":0,"whites":0,"blacks":0,"localContrast":0,"vibrance":0,"tint":0,"levels":{"rgb":{"black":0.2,"white":0.75,"gamma":1.222},"red":{"black":0,"white":1,"gamma":1.133},"green":{"black":0,"white":1,"gamma":1.074},"blue":{"black":0,"white":1,"gamma":0.82}}}`,
	"full gray ramp":   `{"highlights":0,"shadows":0,"whites":0,"blacks":0,"localContrast":0,"vibrance":0,"tint":0}`,
}

func TestAutoFix_FixturesArePinned(t *testing.T) {
	t.Parallel()
	for name, photo := range autoFixtures(t) {
		got, err := json.Marshal(autoFix(photo))
		if err != nil {
			t.Fatal(err)
		}
		if want, ok := autoFixWant[name]; !ok || string(got) != want {
			t.Errorf("%s: auto-fix = %s, want %s", name, got, want)
		}
	}
}

// Auto-fix chooses only adjustments the Quark accepts, and chooses the same
// ones every time.
func TestAutoFix_ValidAndRepeatable(t *testing.T) {
	t.Parallel()
	for name, photo := range autoFixtures(t) {
		first := autoFix(photo)
		if err := first.Validate(); err != nil {
			t.Errorf("%s: %v", name, err)
		}
		for range 3 {
			if again := autoFix(photo); !reflect.DeepEqual(again, first) {
				t.Fatalf("%s: auto-fix = %+v, then %+v", name, first, again)
			}
		}
	}
}

// Rendered, auto-fix brings the dim blue ramp's channels together and its
// mean brightness toward the middle.
func TestAutoFix_CorrectsTheRamp(t *testing.T) {
	t.Parallel()
	photo := autoFixtures(t)["dim blue ramp"]
	means := func(adj Adjustments) [3]float64 {
		out := preparePreview(photo, adj, 64)
		img := image.NewRGBA(image.Rect(0, 0, out.Width, out.Height))
		out.Renderer.Render(img)
		var sum [3]float64
		for i := 0; i < len(img.Pix); i += 4 {
			for c := range sum {
				sum[c] += float64(img.Pix[i+c])
			}
		}
		n := float64(len(img.Pix) / 4)
		return [3]float64{sum[0] / n, sum[1] / n, sum[2] / n}
	}
	spread := func(m [3]float64) float64 { return max(m[0], m[1], m[2]) - min(m[0], m[1], m[2]) }
	before, after := means(Adjustments{}), means(autoFix(photo))
	if spread(after) >= spread(before)/2 {
		t.Errorf("channel means %v became %v; want the cast at least halved", before, after)
	}
	mid := func(m [3]float64) float64 { return math.Abs((m[0]+m[1]+m[2])/3 - 127.5) }
	if mid(after) >= mid(before) {
		t.Errorf("mean moved from %v to %v; want nearer the middle", before, after)
	}
}
