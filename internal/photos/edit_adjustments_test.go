package photos

import (
	"reflect"
	"strings"
	"testing"
)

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
