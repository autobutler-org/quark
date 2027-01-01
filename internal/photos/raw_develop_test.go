package photos

// cspell:ignore dcraw maxval srgb midtones unclipped

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"math"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func mustLocalVFS(t *testing.T, dir string) *vfstest.LocalVFS {
	t.Helper()
	fsys, err := vfstest.NewLocalVFS(dir, "files")
	if err != nil {
		t.Fatalf("NewLocalVFS(%q): %v", dir, err)
	}
	return fsys
}

func TestRawDevelopRecipe_ValidateAndIdentity(t *testing.T) {
	if !(RawDevelopRecipe{}).IsIdentity() {
		t.Fatal("zero recipe should be identity")
	}
	if !(RawDevelopRecipe{WhiteBalance: "as_shot"}).IsIdentity() {
		t.Fatal("as_shot with zero sliders should be identity")
	}
	if (RawDevelopRecipe{Exposure: 0.5}).IsIdentity() {
		t.Fatal("non-zero exposure should not be identity")
	}

	valid := RawDevelopRecipe{
		Exposure:     1.25,
		Warmth:       -0.4,
		Tint:         0.2,
		Highlights:   0.8,
		WhiteBalance: "cloudy",
	}
	if err := valid.Validate(); err != nil {
		t.Fatalf("valid recipe rejected: %v", err)
	}

	badCases := []struct {
		name   string
		recipe RawDevelopRecipe
	}{
		{"exposure low", RawDevelopRecipe{Exposure: -2.1}},
		{"exposure high", RawDevelopRecipe{Exposure: 2.1}},
		{"exposure nan", RawDevelopRecipe{Exposure: math.NaN()}},
		{"exposure inf", RawDevelopRecipe{Exposure: math.Inf(1)}},
		{"warmth low", RawDevelopRecipe{Warmth: -1.1}},
		{"warmth high", RawDevelopRecipe{Warmth: 1.1}},
		{"tint high", RawDevelopRecipe{Tint: 1.5}},
		{"highlights low", RawDevelopRecipe{Highlights: -0.05}},
		{"highlights high", RawDevelopRecipe{Highlights: 1.05}},
		{"unknown wb", RawDevelopRecipe{WhiteBalance: "neon"}},
	}
	for _, tc := range badCases {
		t.Run(tc.name, func(t *testing.T) {
			err := tc.recipe.Validate()
			if !errors.Is(err, ErrInvalidRawDevelop) {
				t.Fatalf("Validate(%+v) = %v, want ErrInvalidRawDevelop", tc.recipe, err)
			}
		})
	}
}

func TestRawRecipeMultipliers_LuminanceNormalized(t *testing.T) {
	for _, recipe := range []RawDevelopRecipe{
		{},
		{Warmth: 1.0},
		{Warmth: -1.0},
		{Tint: 0.8},
		{Tint: -0.8},
		{WhiteBalance: "tungsten", Warmth: 0.3},
		{WhiteBalance: "shade", Tint: -0.2},
	} {
		r, g, b := RawRecipeMultipliers(recipe)
		luma := 0.2126*r + 0.7152*g + 0.0722*b
		if math.Abs(luma-1.0) > 1e-9 {
			t.Errorf("recipe %+v: luminance = %v, want 1.0", recipe, luma)
		}
	}

	rWarm, _, bWarm := RawRecipeMultipliers(RawDevelopRecipe{Warmth: 0.8})
	if rWarm <= bWarm {
		t.Fatalf("positive warmth should boost red over blue: r=%v b=%v", rWarm, bWarm)
	}
	rCool, _, bCool := RawRecipeMultipliers(RawDevelopRecipe{Warmth: -0.8})
	if bCool <= rCool {
		t.Fatalf("negative warmth should boost blue over red: r=%v b=%v", rCool, bCool)
	}
}

func TestApplyRawDevelopPixel_ExposureWarmthHighlights(t *testing.T) {
	// Identity preserves exact linear-to-sRGB mapping.
	id := PrepareRawDevelopMath(RawDevelopRecipe{})
	r0, g0, b0 := ApplyRawDevelopPixel(0.18, 0.18, 0.18, id)
	wantMid := uint8(math.Round(LinearToSRGB(0.18) * 255.0))
	if r0 != wantMid || g0 != wantMid || b0 != wantMid {
		t.Fatalf("identity(0.18) = (%d,%d,%d), want %d", r0, g0, b0, wantMid)
	}

	// Exposure +1 EV doubles linear light; -1 EV halves it.
	bright := PrepareRawDevelopMath(RawDevelopRecipe{Exposure: 1.0})
	dark := PrepareRawDevelopMath(RawDevelopRecipe{Exposure: -1.0})
	rb, _, _ := ApplyRawDevelopPixel(0.18, 0.18, 0.18, bright)
	rd, _, _ := ApplyRawDevelopPixel(0.18, 0.18, 0.18, dark)
	if rb <= r0 || rd >= r0 {
		t.Fatalf("exposure monotonicity failed: dark=%d mid=%d bright=%d", rd, r0, rb)
	}

	// Warmth shifts red up and blue down on neutral gray.
	warm := PrepareRawDevelopMath(RawDevelopRecipe{Warmth: 0.75})
	rw, _, bw := ApplyRawDevelopPixel(0.25, 0.25, 0.25, warm)
	if rw <= bw {
		t.Fatalf("warmth +0.75 gave r=%d <= b=%d", rw, bw)
	}

	// Highlight recovery brings back separation between two clipped linear
	// values (1.0 and 1.8) that clip identically to 255 without recovery,
	// while leaving midtones below the knee untouched.
	noHL := PrepareRawDevelopMath(RawDevelopRecipe{Highlights: 0})
	fullHL := PrepareRawDevelopMath(RawDevelopRecipe{Highlights: 1.0})

	c1r, _, _ := ApplyRawDevelopPixel(1.0, 1.0, 1.0, noHL)
	c2r, _, _ := ApplyRawDevelopPixel(1.8, 1.8, 1.8, noHL)
	if c1r != 255 || c2r != 255 {
		t.Fatalf("without highlight recovery expected clipped 255, got %d and %d", c1r, c2r)
	}

	h1r, _, _ := ApplyRawDevelopPixel(1.0, 1.0, 1.0, fullHL)
	h2r, _, _ := ApplyRawDevelopPixel(1.8, 1.8, 1.8, fullHL)
	if h1r >= 250 || h2r >= 250 || h2r <= h1r {
		t.Fatalf("highlight recovery should separate clipped headroom below 255: L=1.0->%d L=1.8->%d", h1r, h2r)
	}

	// Midtones below the highlight knee are unchanged by highlight recovery.
	mr0, mg0, mb0 := ApplyRawDevelopPixel(0.20, 0.20, 0.20, noHL)
	mr1, mg1, mb1 := ApplyRawDevelopPixel(0.20, 0.20, 0.20, fullHL)
	if mr0 != mr1 || mg0 != mg1 || mb0 != mb1 {
		t.Fatalf("midtones changed under highlight recovery: (%d,%d,%d) vs (%d,%d,%d)", mr0, mg0, mb0, mr1, mg1, mb1)
	}

	// Partial-channel clipping (red clipped, green/blue unclipped) is
	// pulled toward highlight neutrality to suppress color casts.
	pr0, pg0, _ := ApplyRawDevelopPixel(1.4, 0.65, 0.65, noHL)
	pr1, pg1, _ := ApplyRawDevelopPixel(1.4, 0.65, 0.65, fullHL)
	if int(pr1)-int(pg1) >= int(pr0)-int(pg0) {
		t.Fatalf("partial-clip highlight recovery did not reduce R-G spread: before=%d after=%d", int(pr0)-int(pg0), int(pr1)-int(pg1))
	}
}

func TestComputeAutoRawRecipe_Deterministic(t *testing.T) {
	// Underexposed neutral image -> positive exposure, ~0 warmth, 0 highlights.
	var darkStats RawDevelopStats
	for range 1000 {
		darkStats.Add(0.05, 0.05, 0.05)
	}
	darkRecipe := ComputeAutoRawRecipe(darkStats)
	if darkRecipe.Exposure <= 0.5 {
		t.Fatalf("dark photo auto exposure = %v, want > 0.5", darkRecipe.Exposure)
	}
	if darkRecipe.Warmth != 0 {
		t.Fatalf("neutral dark photo auto warmth = %v, want 0", darkRecipe.Warmth)
	}
	if darkRecipe != ComputeAutoRawRecipe(darkStats) {
		t.Fatal("ComputeAutoRawRecipe is not deterministic")
	}

	// Overexposed bright photo with strong blue cast -> negative exposure,
	// positive warmth, and highlight recovery enabled.
	var brightCool RawDevelopStats
	for range 700 {
		brightCool.Add(0.30, 0.45, 0.65)
	}
	for range 300 {
		brightCool.Add(0.95, 0.95, 0.98)
	}
	bcRecipe := ComputeAutoRawRecipe(brightCool)
	if bcRecipe.Exposure >= 0 {
		t.Fatalf("bright photo auto exposure = %v, want < 0", bcRecipe.Exposure)
	}
	if bcRecipe.Warmth <= 0 {
		t.Fatalf("cool blue-tinted photo auto warmth = %v, want > 0", bcRecipe.Warmth)
	}
	if bcRecipe.Highlights <= 0 {
		t.Fatalf("clipped highlight photo auto highlights = %v, want > 0", bcRecipe.Highlights)
	}
	if err := bcRecipe.Validate(); err != nil {
		t.Fatalf("auto recipe failed validation: %v", err)
	}

	// Balanced neutral photo stays identity.
	var balanced RawDevelopStats
	for range 1000 {
		balanced.Add(0.18, 0.18, 0.18)
	}
	if got := ComputeAutoRawRecipe(balanced); !got.IsIdentity() {
		t.Fatalf("balanced neutral photo auto = %+v, want identity", got)
	}
}

func TestRawSensorArgs(t *testing.T) {
	emuPreview := rawSensorArgs("dcraw_emu", "/tmp/a.nef", rawSensorDecodeOptions{
		HalfSize:          true,
		AutoWB:            false,
		RebuildHighlights: false,
	})
	joined := strings.Join(emuPreview, " ")
	for _, want := range []string{"-4", "-w", "-H 2", "-o 1", "-h", "-Z -", "/tmp/a.nef"} {
		if !strings.Contains(joined, want) {
			t.Errorf("dcraw_emu preview args %q missing %q", joined, want)
		}
	}

	dcrawExport := rawSensorArgs("dcraw", "/tmp/a.cr3", rawSensorDecodeOptions{
		HalfSize:          false,
		AutoWB:            true,
		RebuildHighlights: true,
	})
	joined = strings.Join(dcrawExport, " ")
	for _, want := range []string{"-4", "-a", "-H 5", "-o 1", "-q 3", "-c", "/tmp/a.cr3"} {
		if !strings.Contains(joined, want) {
			t.Errorf("dcraw export args %q missing %q", joined, want)
		}
	}
}

func TestPPMStream_16BitAndBudget(t *testing.T) {
	// Valid 2×1 16-bit big-endian PPM with a header comment.
	var buf bytes.Buffer
	buf.WriteString("P6\n# synthetic linear sensor\n2 1\n65535\n")
	for _, sample := range []uint16{0, 32768, 65535, 16384, 49152, 65535} {
		_ = binary.Write(&buf, binary.BigEndian, sample)
	}
	ppm, err := newPPMStream(&buf)
	if err != nil {
		t.Fatalf("newPPMStream: %v", err)
	}
	row := make([]float64, 6)
	if err := ppm.ReadLinearRow(row); err != nil {
		t.Fatalf("ReadLinearRow: %v", err)
	}
	if row[0] != 0 || math.Abs(row[1]-32768.0/65535.0) > 1e-6 || math.Abs(row[2]-1.0) > 1e-6 {
		t.Fatalf("unexpected row values: %v", row)
	}

	// Oversized header exceeding MaxDecodePixels is refused immediately
	// without allocating pixel memory.
	bomb := bytes.NewBufferString("P6\n10000 10000\n65535\n")
	if _, err := newPPMStream(bomb); !errors.Is(err, ErrImageTooLarge) {
		t.Fatalf("oversized PPM = %v, want ErrImageTooLarge", err)
	}
}

func makeSynthetic16BitPPM(w, h int) []byte {
	var buf bytes.Buffer
	fmt.Fprintf(&buf, "P6\n%d %d\n65535\n", w, h)
	for y := range h {
		for x := range w {
			var r, g, b uint16
			switch {
			case y < h/3:
				// Dark neutral band.
				r, g, b = 4500, 4500, 4500
			case y < 2*h/3:
				// Midtone slightly cool band.
				r, g, b = 10000, 12000, 16000
			default:
				// Bright highlight band approaching saturation.
				val := uint16(58000 + (x*7000)/max(w, 1))
				r, g, b = val, val, val
			}
			_ = binary.Write(&buf, binary.BigEndian, r)
			_ = binary.Write(&buf, binary.BigEndian, g)
			_ = binary.Write(&buf, binary.BigEndian, b)
		}
	}
	return buf.Bytes()
}

func TestDevelopRaw_SensorStreamPreviewAutoExportAndBudget(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("shell script fake decoder is POSIX-only")
	}
	dir := t.TempDir()
	binDir := filepath.Join(dir, "bin")
	if err := os.MkdirAll(binDir, 0o755); err != nil {
		t.Fatal(err)
	}

	ppmPath := filepath.Join(dir, "sensor.ppm")
	if err := os.WriteFile(ppmPath, makeSynthetic16BitPPM(48, 36), 0o600); err != nil {
		t.Fatal(err)
	}
	bombPath := filepath.Join(dir, "bomb.ppm")
	if err := os.WriteFile(bombPath, []byte("P6\n10000 10000\n65535\n"), 0o600); err != nil {
		t.Fatal(err)
	}

	// Fake dcraw_emu streams sensor.ppm for normal files and bomb.ppm for *bomb*.
	script := fmt.Sprintf("#!/bin/sh\nfor arg in \"$@\"; do\n  case \"$arg\" in\n    *bomb*) /bin/cat %q; exit 0 ;;\n  esac\ndone\n/bin/cat %q\n", bombPath, ppmPath)
	if err := os.WriteFile(filepath.Join(binDir, "dcraw_emu"), []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", binDir)

	filesDir := filepath.Join(dir, "files")
	if err := os.MkdirAll(filesDir, 0o755); err != nil {
		t.Fatal(err)
	}
	rawBytes := []byte("synthetic raw payload")
	rawSHA := sha256.Sum256(rawBytes)
	if err := os.WriteFile(filepath.Join(filesDir, "shot.nef"), rawBytes, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(filesDir, "bomb.nef"), rawBytes, 0o600); err != nil {
		t.Fatal(err)
	}

	fsys := mustLocalVFS(t, filesDir)
	ctx := context.Background()

	// 1. Preview at neutral vs +1 EV exposure.
	var baseBuf, brightBuf bytes.Buffer
	resBase, err := DevelopRawPreview(DevelopRawPreviewParams{
		Ctx: ctx, FS: fsys, RelPath: "shot.nef", MaxSide: 32, Dest: &baseBuf,
	})
	if err != nil {
		t.Fatalf("DevelopRawPreview base: %v", err)
	}
	if resBase.Source != RawDevelopSourceSensor || resBase.Width != 32 || resBase.Height != 24 {
		t.Fatalf("unexpected base preview result: %+v", resBase)
	}

	resBright, err := DevelopRawPreview(DevelopRawPreviewParams{
		Ctx: ctx, FS: fsys, RelPath: "shot.nef", MaxSide: 32,
		Recipe: RawDevelopRecipe{Exposure: 1.0, Warmth: 0.5, Highlights: 0.6},
		Dest:   &brightBuf,
	})
	if err != nil {
		t.Fatalf("DevelopRawPreview bright: %v", err)
	}
	if resBright.Source != RawDevelopSourceSensor {
		t.Fatalf("source = %q, want sensor", resBright.Source)
	}

	baseMean := meanLumaJPEG(t, baseBuf.Bytes())
	brightMean := meanLumaJPEG(t, brightBuf.Bytes())
	if brightMean <= baseMean {
		t.Fatalf("exposure +1 EV did not brighten preview: base=%.1f bright=%.1f", baseMean, brightMean)
	}

	// 2. Auto develop analyzes sensor stream and returns a valid recipe.
	autoRes, err := AutoRawDevelop(AutoRawDevelopParams{Ctx: ctx, FS: fsys, RelPath: "shot.nef"})
	if err != nil {
		t.Fatalf("AutoRawDevelop: %v", err)
	}
	if autoRes.Source != RawDevelopSourceSensor {
		t.Fatalf("auto source = %q, want sensor", autoRes.Source)
	}
	if err := autoRes.Recipe.Validate(); err != nil {
		t.Fatalf("auto recipe invalid: %v", err)
	}
	if autoRes.Recipe.Highlights <= 0 {
		t.Fatalf("expected auto highlight recovery > 0 on bright band, got %+v", autoRes.Recipe)
	}

	// 3. Full-size streaming export writes "<name> (edited).jpg" without
	// touching the original RAW file.
	store := NewEditStore()
	expRes, err := DevelopRawExport(DevelopRawExportParams{
		Ctx: ctx, FS: fsys, Store: store, RelPath: "shot.nef",
		Recipe: RawDevelopRecipe{Exposure: 0.5, Warmth: 0.3, Highlights: 0.5},
	})
	if err != nil {
		t.Fatalf("DevelopRawExport: %v", err)
	}
	if expRes.Source != RawDevelopSourceSensor || expRes.Path != "shot (edited).jpg" {
		t.Fatalf("unexpected export result: %+v", expRes)
	}
	exportedBytes, err := os.ReadFile(filepath.Join(filesDir, expRes.Path))
	if err != nil {
		t.Fatalf("read exported copy: %v", err)
	}
	expImg, err := jpeg.Decode(bytes.NewReader(exportedBytes))
	if err != nil {
		t.Fatalf("decode exported JPEG: %v", err)
	}
	if expImg.Bounds() != image.Rect(0, 0, 48, 36) {
		t.Fatalf("exported bounds = %v, want 48x36", expImg.Bounds())
	}
	afterRaw, _ := os.ReadFile(filepath.Join(filesDir, "shot.nef"))
	if sha256.Sum256(afterRaw) != rawSHA {
		t.Fatal("DevelopRawExport modified the original RAW file")
	}

	// 4. Decode budget refusal is authoritative and never falls back.
	var bombBuf bytes.Buffer
	if _, err := DevelopRawPreview(DevelopRawPreviewParams{
		Ctx: ctx, FS: fsys, RelPath: "bomb.nef", Dest: &bombBuf,
	}); !errors.Is(err, ErrImageTooLarge) {
		t.Fatalf("bomb preview = %v, want ErrImageTooLarge", err)
	}
}

func TestEditStore_RawDevelopRecipe(t *testing.T) {
	dir := t.TempDir()
	fsys := mustLocalVFS(t, dir)
	ctx := context.Background()
	store := NewEditStore()

	rawContent := []byte("camera raw bytes")
	rawSHA := sha256.Sum256(rawContent)
	if err := os.WriteFile(filepath.Join(dir, "portrait.cr3"), rawContent, 0o600); err != nil {
		t.Fatal(err)
	}

	// Initially no recipe.
	state, err := store.ReadRawDevelop(ctx, fsys, "portrait.cr3")
	if err != nil || state.HasRecipe {
		t.Fatalf("initial ReadRawDevelop = (%+v, %v), want empty", state, err)
	}

	// Save a non-destructive recipe.
	want := RawDevelopRecipe{Exposure: 0.75, Warmth: 0.25, Highlights: 0.6}
	saved, err := store.WriteRawDevelop(ctx, fsys, nil, "", "portrait.cr3", want)
	if err != nil || !saved.HasRecipe || saved.Recipe != want {
		t.Fatalf("WriteRawDevelop = (%+v, %v), want %+v", saved, err, want)
	}

	// Original RAW is untouched and not duplicated into .quark-originals.
	gotRaw, _ := os.ReadFile(filepath.Join(dir, "portrait.cr3"))
	if sha256.Sum256(gotRaw) != rawSHA {
		t.Fatal("WriteRawDevelop modified the RAW file")
	}
	if _, err := os.Stat(filepath.Join(dir, OriginalPath("portrait.cr3"))); !os.IsNotExist(err) {
		t.Fatalf("RAW file should not be duplicated in .quark-originals, stat err = %v", err)
	}
	if _, err := os.Stat(filepath.Join(dir, InstructionsPath("portrait.cr3"))); err != nil {
		t.Fatalf("recipe sidecar missing: %v", err)
	}

	// Read back.
	got, err := store.ReadRawDevelop(ctx, fsys, "portrait.cr3")
	if err != nil || !got.HasRecipe || got.Recipe != want {
		t.Fatalf("ReadRawDevelop = (%+v, %v), want %+v", got, err, want)
	}

	// Follow moves the companion-only recipe when the RAW file moves.
	if err := fsys.Move(ctx, "portrait.cr3", "moved.cr3"); err != nil {
		t.Fatal(err)
	}
	moved, err := store.Follow(FollowParams{Ctx: ctx, FS: fsys, OldPath: "portrait.cr3", NewPath: "moved.cr3"})
	if err != nil || !moved.Moved {
		t.Fatalf("Follow = (%+v, %v), want moved", moved, err)
	}
	gotMoved, err := store.ReadRawDevelop(ctx, fsys, "moved.cr3")
	if err != nil || !gotMoved.HasRecipe || gotMoved.Recipe != want {
		t.Fatalf("ReadRawDevelop after move = (%+v, %v), want %+v", gotMoved, err, want)
	}

	// Sweep preserves recipe while moved.cr3 exists, and removes it once gone.
	swept, err := store.Sweep(SweepParams{Ctx: ctx, FS: fsys, Dir: ""})
	if err != nil || len(swept.Removed) != 0 {
		t.Fatalf("Sweep while RAW exists = (%+v, %v), want nothing removed", swept, err)
	}

	// Clearing with an identity recipe removes the sidecar cleanly.
	cleared, err := store.WriteRawDevelop(ctx, fsys, nil, "", "moved.cr3", RawDevelopRecipe{})
	if err != nil || cleared.HasRecipe {
		t.Fatalf("clear recipe = (%+v, %v), want empty", cleared, err)
	}
	if _, err := os.Stat(filepath.Join(dir, InstructionsPath("moved.cr3"))); !os.IsNotExist(err) {
		t.Fatalf("expected recipe sidecar deleted after reset, stat err = %v", err)
	}
}

func TestEditStore_RawDevelopInstructionsOriginalAndRevert(t *testing.T) {
	dir := t.TempDir()
	fsys := mustLocalVFS(t, dir)
	ctx := context.Background()
	store := NewEditStore()

	rawContent := []byte("camera raw bytes")
	rawSHA := sha256.Sum256(rawContent)
	if err := os.WriteFile(filepath.Join(dir, "portrait.cr3"), rawContent, 0o600); err != nil {
		t.Fatal(err)
	}

	want := RawDevelopRecipe{Exposure: 1.0, Warmth: 0.2, Highlights: 0.4}
	if _, err := store.WriteRawDevelop(ctx, fsys, nil, "", "portrait.cr3", want); err != nil {
		t.Fatalf("WriteRawDevelop: %v", err)
	}

	kept, err := store.Instructions(InstructionsParams{Ctx: ctx, FS: fsys, Path: "portrait.cr3"})
	if err != nil {
		t.Fatalf("Instructions: %v", err)
	}
	if kept.Instructions == nil || kept.Instructions.RawDevelop == nil || *kept.Instructions.RawDevelop != want {
		t.Fatalf("Instructions = %+v, want RawDevelop %+v", kept, want)
	}
	if kept.Original != "portrait.cr3" {
		t.Fatalf("Instructions.Original = %q, want portrait.cr3", kept.Original)
	}

	orig, err := Original(OriginalParams{Ctx: ctx, FS: fsys, Path: "portrait.cr3"})
	if err != nil || orig.Path != "portrait.cr3" || orig.Size != int64(len(rawContent)) {
		t.Fatalf("Original = (%+v, %v), want portrait.cr3 (%d bytes)", orig, err, len(rawContent))
	}

	if err := store.Revert(RevertParams{Ctx: ctx, FS: fsys, Path: "portrait.cr3"}); err != nil {
		t.Fatalf("Revert: %v", err)
	}
	afterRevert, err := store.Instructions(InstructionsParams{Ctx: ctx, FS: fsys, Path: "portrait.cr3"})
	if err != nil || afterRevert.Instructions != nil {
		t.Fatalf("Instructions after Revert = (%+v, %v), want empty", afterRevert, err)
	}
	gotRaw, _ := os.ReadFile(filepath.Join(dir, "portrait.cr3"))
	if sha256.Sum256(gotRaw) != rawSHA {
		t.Fatal("Revert modified the RAW file")
	}
}

func TestGenerateRawThumbnail_AppliesSavedRecipe(t *testing.T) {
	t.Setenv("PATH", t.TempDir())
	mid := image.NewRGBA(image.Rect(0, 0, 32, 24))
	for y := range 24 {
		for x := range 32 {
			mid.SetRGBA(x, y, color.RGBA{R: 80, G: 85, B: 90, A: 255})
		}
	}
	var jpgBuf bytes.Buffer
	if err := jpeg.Encode(&jpgBuf, mid, &jpeg.Options{Quality: 95}); err != nil {
		t.Fatal(err)
	}
	jpg := jpgBuf.Bytes()
	f := newTIFFFile(binary.LittleEndian, "II*\x00")
	off := f.put(jpg)
	rawBytes := f.setIFD0(f.ifd(0, append(jpegAt(off, jpg), orientationEntry(1))...))

	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "sample.dng"), rawBytes, 0o600); err != nil {
		t.Fatal(err)
	}
	fsys := mustLocalVFS(t, dir)
	ctx := context.Background()

	baseThumb, err := GenerateRawThumbnail(GenerateRawThumbnailParams{
		Ctx: ctx, FS: fsys, RelPath: "sample.dng", Width: 24, Height: 24,
	})
	if err != nil {
		t.Fatalf("baseline GenerateRawThumbnail: %v", err)
	}

	store := NewEditStore()
	if _, err := store.WriteRawDevelop(ctx, fsys, nil, "", "sample.dng", RawDevelopRecipe{Exposure: 1.2}); err != nil {
		t.Fatalf("WriteRawDevelop: %v", err)
	}

	brightThumb, err := GenerateRawThumbnail(GenerateRawThumbnailParams{
		Ctx: ctx, FS: fsys, RelPath: "sample.dng", Width: 24, Height: 24,
	})
	if err != nil {
		t.Fatalf("developed GenerateRawThumbnail: %v", err)
	}
	if meanLumaImage(brightThumb.Thumbnail) <= meanLumaImage(baseThumb.Thumbnail)+10 {
		t.Fatalf("saved RAW recipe did not brighten thumbnail: base=%.1f bright=%.1f",
			meanLumaImage(baseThumb.Thumbnail), meanLumaImage(brightThumb.Thumbnail))
	}

	brightPreview, err := GenerateRawThumbnail(GenerateRawThumbnailParams{
		Ctx: ctx, FS: fsys, RelPath: "sample.dng", Width: PreviewLongEdge, Height: 0,
	})
	if err != nil {
		t.Fatalf("developed preview GenerateRawThumbnail: %v", err)
	}
	basePreview, err := DecodeRaw(DecodeRawParams{Ctx: ctx, FS: fsys, RelPath: "sample.dng"})
	if err != nil {
		t.Fatal(err)
	}
	if meanLumaImage(brightPreview.Thumbnail) <= meanLumaImage(basePreview.Upright())+10 {
		t.Fatalf("saved RAW recipe did not brighten preview: base=%.1f bright=%.1f",
			meanLumaImage(basePreview.Upright()), meanLumaImage(brightPreview.Thumbnail))
	}
}

func meanLumaImage(img image.Image) float64 {
	b := img.Bounds()
	var sum float64
	for y := b.Min.Y; y < b.Max.Y; y++ {
		for x := b.Min.X; x < b.Max.X; x++ {
			r, g, bl, _ := img.At(x, y).RGBA()
			sum += 0.2126*float64(r>>8) + 0.7152*float64(g>>8) + 0.0722*float64(bl>>8)
		}
	}
	return sum / float64(b.Dx()*b.Dy())
}

func TestRawDevelop_EmbeddedFallbackAndCorpusSamples(t *testing.T) {
	// 1. Always test the pure-Go embedded preview fallback on a synthetic
	// TIFF-RAW built from the committed corpus JPEG (works even without dcraw_emu).
	t.Run("embedded-preview-fallback", func(t *testing.T) {
		t.Setenv("PATH", t.TempDir()) // no external dcraw_emu/dcraw
		jpg := tinyJPEG(t, 32, 24)
		f := newTIFFFile(binary.LittleEndian, "II*\x00")
		off := f.put(jpg)
		rawBytes := f.setIFD0(f.ifd(0, append(jpegAt(off, jpg), orientationEntry(1))...))

		dir := t.TempDir()
		if err := os.WriteFile(filepath.Join(dir, "sample.dng"), rawBytes, 0o600); err != nil {
			t.Fatal(err)
		}
		fsys := mustLocalVFS(t, dir)
		ctx := context.Background()

		var preview bytes.Buffer
		res, err := DevelopRawPreview(DevelopRawPreviewParams{
			Ctx: ctx, FS: fsys, RelPath: "sample.dng", MaxSide: 32,
			Recipe: RawDevelopRecipe{Exposure: 0.5, Warmth: 0.4, Highlights: 0.5},
			Dest:   &preview,
		})
		if err != nil {
			t.Fatalf("embedded fallback preview: %v", err)
		}
		if res.Source != RawDevelopSourcePreview || res.Width != 32 || res.Height != 24 {
			t.Fatalf("unexpected fallback preview: %+v", res)
		}

		store := NewEditStore()
		exp, err := DevelopRawExport(DevelopRawExportParams{
			Ctx: ctx, FS: fsys, Store: store, RelPath: "sample.dng",
			Recipe: RawDevelopRecipe{Exposure: 0.25},
		})
		if err != nil {
			t.Fatalf("embedded fallback export: %v", err)
		}
		if exp.Source != RawDevelopSourcePreview || exp.Path != "sample (edited).jpg" {
			t.Fatalf("unexpected fallback export: %+v", exp)
		}
	})

	// 2. When the real RAW camera samples are fetched under
	// internal/photos/testdata/formats/raw/, develop each real sample!
	t.Run("corpus-raw-samples", func(t *testing.T) {
		rawDir := filepath.Join(formatCorpusDir, "raw")
		entries, err := os.ReadDir(rawDir)
		if errors.Is(err, os.ErrNotExist) || len(entries) == 0 {
			t.Skip("RAW camera corpus samples not fetched (run 'make setup/raw-samples')")
		}
		if err != nil {
			t.Fatalf("read %s: %v", rawDir, err)
		}
		fsys := mustLocalVFS(t, rawDir)
		ctx := context.Background()
		_, _, hasSensorDecoder := FindRawSensorDecoder()
		developed := 0
		for _, entry := range entries {
			if entry.IsDir() || !IsRawFile(entry.Name()) {
				continue
			}
			// One goroutine develops a sample, so under -race the quickest one is
			// enough. All of them take minutes there (#5795).
			if raceEnabled && entry.Name() != "google-pixel-4-xl.dng" {
				continue
			}
			t.Run(entry.Name(), func(t *testing.T) {
				var baseOut, brightOut bytes.Buffer
				baseRes, err := DevelopRawPreview(DevelopRawPreviewParams{
					Ctx: ctx, FS: fsys, RelPath: entry.Name(), MaxSide: 320, Dest: &baseOut,
				})
				if !hasSensorDecoder && errors.Is(err, errNoRawConverter) {
					// Some camera RAW samples carry uncompressed or proprietary
					// thumbnails rather than a JPEG preview RawPreview extracts;
					// they require dcraw_emu or dcraw for sensor development.
					t.Skipf("%s has no embedded JPEG preview and no dcraw_emu/dcraw on PATH", entry.Name())
				}
				if err != nil {
					t.Fatalf("DevelopRawPreview(%s): %v", entry.Name(), err)
				}
				developed++
				if baseRes.Width <= 0 || baseRes.Height <= 0 || max(baseRes.Width, baseRes.Height) > 320 {
					t.Fatalf("invalid preview bounds %+v", baseRes)
				}
				if _, err := DevelopRawPreview(DevelopRawPreviewParams{
					Ctx: ctx, FS: fsys, RelPath: entry.Name(), MaxSide: 320,
					Recipe: RawDevelopRecipe{Exposure: 1.0, Warmth: 0.4, Highlights: 0.5},
					Dest:   &brightOut,
				}); err != nil {
					t.Fatalf("DevelopRawPreview(%s, edited): %v", entry.Name(), err)
				}
				if meanLumaJPEG(t, brightOut.Bytes()) <= meanLumaJPEG(t, baseOut.Bytes()) {
					t.Errorf("exposure +1 EV did not brighten %s", entry.Name())
				}
				autoRes, err := AutoRawDevelop(AutoRawDevelopParams{Ctx: ctx, FS: fsys, RelPath: entry.Name()})
				if err != nil {
					t.Fatalf("AutoRawDevelop(%s): %v", entry.Name(), err)
				}
				if err := autoRes.Recipe.Validate(); err != nil {
					t.Fatalf("AutoRawDevelop(%s) invalid recipe: %v", entry.Name(), err)
				}
			})
		}
		if developed == 0 {
			t.Fatal("expected at least one real RAW corpus sample to develop")
		}
	})
}

func meanLumaJPEG(t *testing.T, data []byte) float64 {
	t.Helper()
	img, err := jpeg.Decode(bytes.NewReader(data))
	if err != nil {
		t.Fatalf("decode JPEG: %v", err)
	}
	b := img.Bounds()
	var sum float64
	for y := b.Min.Y; y < b.Max.Y; y++ {
		for x := b.Min.X; x < b.Max.X; x++ {
			r, g, bl, _ := img.At(x, y).RGBA()
			sum += 0.2126*float64(r>>8) + 0.7152*float64(g>>8) + 0.0722*float64(bl>>8)
		}
	}
	return sum / float64(b.Dx()*b.Dy())
}
