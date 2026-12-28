package photos

import (
	"image"
	"image/color"
	"reflect"
	"strings"
	"testing"
	"time"
)

// The view of an oriented photo reads the same pixels applyExifOrientation
// copies, for every orientation.
func TestOrientedViewMatchesApplyExifOrientation(t *testing.T) {
	t.Parallel()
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
	t.Parallel()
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

// TestLookBackGap: a photo is in an earlier year's look-back when it was
// taken within LookBackDays of that year's copy of today, across a year's
// end, and on the 28th when today is a leap day (#3497).
func TestLookBackGap(t *testing.T) {
	t.Parallel()
	day := func(y int, m time.Month, d int) time.Time { return time.Date(y, m, d, 12, 0, 0, 0, time.UTC) }
	for _, tc := range []struct {
		name         string
		today, taken time.Time
		yearsAgo     int
		gap          int
		ok           bool
	}{
		{"same day last year", day(2026, 6, 15), day(2025, 6, 15), 1, 0, true},
		{"same day five years ago", day(2026, 6, 15), day(2021, 6, 15), 5, 0, true},
		{"three days later", day(2026, 6, 15), day(2024, 6, 18), 2, 3, true},
		{"three days earlier", day(2026, 6, 15), day(2024, 6, 12), 2, -3, true},
		{"four days off", day(2026, 6, 15), day(2024, 6, 19), 0, 0, false},
		{"this year", day(2026, 6, 15), day(2026, 6, 14), 0, 0, false},
		{"into next year", day(2026, 12, 30), day(2025, 1, 1), 2, 2, true},
		{"back into last year", day(2026, 1, 1), day(2024, 12, 30), 1, -2, true},
		{"a few days ago over new year", day(2027, 1, 2), day(2026, 12, 31), 0, 0, false},
		{"leap day to the 28th", day(2028, 2, 29), day(2027, 2, 28), 1, 0, true},
		{"leap day to a leap day", day(2028, 2, 29), day(2024, 2, 29), 4, 0, true},
		{"the 28th from a leap year's 1st of March", day(2028, 3, 1), day(2027, 2, 28), 1, -1, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			yearsAgo, gap, ok := lookBackGap(tc.today, tc.taken)
			if ok != tc.ok || (ok && (yearsAgo != tc.yearsAgo || gap != tc.gap)) {
				t.Errorf("lookBackGap = %d years, %d days, %v; want %d, %d, %v", yearsAgo, gap, ok, tc.yearsAgo, tc.gap, tc.ok)
			}
		})
	}
}

// TestLookBack_RefusesAnOffsetNoZoneUses mirrors PhotoTimeline's bound.
func TestLookBack_RefusesAnOffsetNoZoneUses(t *testing.T) {
	if _, err := LookBack(LookBackParams{UTCOffsetMinutes: MaxUTCOffsetMinutes + 1}); err != ErrInvalidUTCOffset {
		t.Errorf("err = %v, want ErrInvalidUTCOffset", err)
	}
}

// saveAdjusted saves content over p as an adjust save that rendered adj.
func (f *fixture) saveAdjusted(t *testing.T, p, content string, adj Adjustments) {
	t.Helper()
	if _, err := f.store.Save(SaveEditParams{
		Ctx: f.ctx, FS: f.fs, Path: p, Content: strings.NewReader(content),
		Instructions: &EditInstructions{Adjustments: &adj},
	}); err != nil {
		t.Fatalf("Save(%s): %v", p, err)
	}
}

// saved reads the adjustments kept for p.
func (f *fixture) saved(t *testing.T, p string) *Adjustments {
	t.Helper()
	adj, err := SavedAdjustments(f.ctx, f.fs, p)
	if err != nil {
		t.Fatalf("SavedAdjustments(%s): %v", p, err)
	}
	return adj
}

// recorded is adjustments with a slider, a level, a curve and a color band
// set, so a record that loses any part of them is caught.
func recorded() Adjustments {
	return Adjustments{
		Shadows: 0.25,
		Tint:    -0.1,
		Levels:  Levels{Red: &Level{Black: 0.02, White: 0.97, Gamma: 1.1}},
		Curves:  Curves{RGB: []CurvePoint{{X: 0, Y: 0.05}, {X: 1, Y: 1}}},
		HSL:     HSL{Orange: ColorBand{Saturation: 0.3}},
	}
}

// The adjust save that keeps a photo's original keeps its adjustments, which
// read back the same, and Revert drops them with the original (#4656).
func TestSavedAdjustments_KeptByTheSaveThatKeepsTheOriginal(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.write(t, "trip/beach.jpg", jpegA)
	if got := f.saved(t, "trip/beach.jpg"); got != nil {
		t.Fatalf("an unedited photo has adjustments %+v", got)
	}

	f.saveAdjusted(t, "trip/beach.jpg", jpegB, recorded())
	if got, want := f.saved(t, "trip/beach.jpg"), recorded(); got == nil || !reflect.DeepEqual(*got, want) {
		t.Fatalf("kept adjustments = %+v, want %+v", got, want)
	}

	if err := f.store.Revert(RevertParams{Ctx: f.ctx, FS: f.fs, Path: "trip/beach.jpg"}); err != nil {
		t.Fatal(err)
	}
	if got := f.saved(t, "trip/beach.jpg"); got != nil {
		t.Errorf("a reverted photo still has adjustments %+v", got)
	}
	if f.exists(InstructionsPath("trip/beach.jpg")) {
		t.Error("revert left the instructions behind")
	}
}

// A later save over the photo starts from the edited file, not the original,
// so the kept adjustments no longer describe it and go: another adjust save
// as much as any other edit.
func TestSavedAdjustments_GoWithTheNextSave(t *testing.T) {
	t.Parallel()
	for name, next := range map[string]func(f *fixture, t *testing.T){
		"another adjust": func(f *fixture, t *testing.T) { f.saveAdjusted(t, "a.jpg", jpegC, Adjustments{Blacks: 0.5}) },
		"another edit":   func(f *fixture, t *testing.T) { f.save(t, "a.jpg", jpegC) },
	} {
		t.Run(name, func(t *testing.T) {
			f := newFixture(t)
			f.write(t, "a.jpg", jpegA)
			f.saveAdjusted(t, "a.jpg", jpegB, recorded())
			next(f, t)
			if got := f.saved(t, "a.jpg"); got != nil {
				t.Errorf("adjustments after %s = %+v, want none", name, got)
			}
		})
	}
}

// Kept instructions that are not valid adjustments, or change nothing, offer
// none.
func TestSavedAdjustments_IgnoresABadRecord(t *testing.T) {
	t.Parallel()
	for name, adj := range map[string]Adjustments{
		"out of range": {Shadows: 7},
		"identity":     {},
	} {
		t.Run(name, func(t *testing.T) {
			f := newFixture(t)
			f.write(t, "a.jpg", jpegA)
			f.saveAdjusted(t, "a.jpg", jpegB, adj)
			if got := f.saved(t, "a.jpg"); got != nil {
				t.Errorf("record read as %+v", got)
			}
		})
	}
}

// A moved or renamed photo takes its kept adjustments along with its
// original.
func TestFollow_MovesTheAdjustments(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.write(t, "a.jpg", jpegA)
	f.saveAdjusted(t, "a.jpg", jpegB, recorded())
	if err := f.fs.Move(f.ctx, "a.jpg", "dir/renamed.jpg"); err != nil {
		t.Fatal(err)
	}
	if _, err := f.store.Follow(FollowParams{Ctx: f.ctx, FS: f.fs, OldPath: "a.jpg", NewPath: "dir/renamed.jpg"}); err != nil {
		t.Fatal(err)
	}
	if got := f.saved(t, "dir/renamed.jpg"); got == nil || got.Shadows != 0.25 {
		t.Fatalf("adjustments beside the moved photo = %+v, want the saved ones", got)
	}
}
