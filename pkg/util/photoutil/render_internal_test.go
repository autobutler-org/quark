package photoutil

import (
	"image"
	"image/color"
	"testing"
)

// The view of an oriented photo reads the same pixels applyExifOrientation
// copies, for every orientation.
func TestOrientedViewMatchesApplyExifOrientation(t *testing.T) {
	src := image.NewRGBA(image.Rect(0, 0, 3, 2))
	for i := range src.Pix {
		src.Pix[i] = uint8(i * 7)
	}
	for o := 1; o <= 8; o++ {
		want := applyExifOrientation(src, o)
		got := orientedView{src: src, orientation: o}
		if got.Bounds() != want.Bounds() {
			t.Fatalf("orientation %d: bounds %v, want %v", o, got.Bounds(), want.Bounds())
		}
		b := want.Bounds()
		for y := b.Min.Y; y < b.Max.Y; y++ {
			for x := b.Min.X; x < b.Max.X; x++ {
				if color.RGBAModel.Convert(got.At(x, y)) != want.At(x, y) {
					t.Fatalf("orientation %d: pixel (%d, %d) differs", o, x, y)
				}
			}
		}
	}
}

// A viewer turn composes with the EXIF orientation into one orientation.
func TestComposeOrientation(t *testing.T) {
	for _, tc := range []struct {
		orientation int
		quarters    int64
		want        int
	}{
		{1, 0, 1}, {1, 1, 6}, {1, 2, 3}, {1, 3, 8}, {6, 1, 3}, {6, 3, 1}, {8, 1, 1}, {1, -1, 8}, {0, 1, 6},
		{2, 2, 4},
	} {
		if got := composeOrientation(tc.orientation, tc.quarters); got != tc.want {
			t.Errorf("composeOrientation(%d, %d) = %d, want %d", tc.orientation, tc.quarters, got, tc.want)
		}
	}
}
