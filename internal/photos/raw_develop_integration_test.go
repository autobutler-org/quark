package photos_test

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"image"
	"image/color"
	"image/jpeg"
	"net/http"
	"os"
	"path/filepath"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// makeTestRawDNG builds a minimal valid TIFF-based DNG carrying a real
// embedded JPEG preview so HTTP handler tests run without external tools.
func makeTestRawDNG(t *testing.T, w, h int, fill color.RGBA) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			img.SetRGBA(x, y, fill)
		}
	}
	var jpg bytes.Buffer
	if err := jpeg.Encode(&jpg, img, &jpeg.Options{Quality: 95}); err != nil {
		t.Fatal(err)
	}
	jpgBytes := jpg.Bytes()

	// Little-endian TIFF header + IFD0 pointing at the embedded JPEG preview.
	var out []byte
	out = append(out, 'I', 'I', '*', 0, 8, 0, 0, 0)
	// IFD0 at offset 8: 3 entries (Orientation=1, JPEGInterchangeFormat, JPEGInterchangeFormatLength).
	// Entry block size = 2 + 3*12 + 4 = 42 bytes -> JPEG starts at offset 50.
	jpegOffset := uint32(50)
	out = binary.LittleEndian.AppendUint16(out, 3)
	// Tag 0x0112 Orientation = 1 (SHORT)
	out = binary.LittleEndian.AppendUint16(out, 0x0112)
	out = binary.LittleEndian.AppendUint16(out, 3)
	out = binary.LittleEndian.AppendUint32(out, 1)
	out = binary.LittleEndian.AppendUint16(out, 1)
	out = append(out, 0, 0)
	// Tag 0x0201 JPEGInterchangeFormat (LONG)
	out = binary.LittleEndian.AppendUint16(out, 0x0201)
	out = binary.LittleEndian.AppendUint16(out, 4)
	out = binary.LittleEndian.AppendUint32(out, 1)
	out = binary.LittleEndian.AppendUint32(out, jpegOffset)
	// Tag 0x0202 JPEGInterchangeFormatLength (LONG)
	out = binary.LittleEndian.AppendUint16(out, 0x0202)
	out = binary.LittleEndian.AppendUint16(out, 4)
	out = binary.LittleEndian.AppendUint32(out, 1)
	out = binary.LittleEndian.AppendUint32(out, uint32(len(jpgBytes)))
	// Next IFD = 0
	out = binary.LittleEndian.AppendUint32(out, 0)
	out = append(out, jpgBytes...)
	return out
}

func TestPhotoRawDevelop_HTTPFlow(t *testing.T) {
	t.Setenv("PATH", t.TempDir()) // deterministic embedded-preview path
	h := newPhotoHarness(t)
	const rel = "shared/raw_shot.dng"
	if err := os.WriteFile(filepath.Join(h.filesDir, rel), makeTestRawDNG(t, 24, 16, color.RGBA{R: 110, G: 115, B: 120, A: 255}), 0o600); err != nil {
		t.Fatal(err)
	}
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}
	originalSHA := h.fileSHA(t, rel)

	// 1. Non-RAW JPEG is refused with 422.
	w := h.do(http.MethodGet, "/api/v1/photos/edit/raw-develop?relPath=shared/a.jpg", "")
	if w.Code != http.StatusUnprocessableEntity {
		t.Fatalf("GET non-RAW = %d %s, want 422", w.Code, w.Body.String())
	}

	// 2. GET initial state returns empty recipe.
	w = h.do(http.MethodGet, "/api/v1/photos/edit/raw-develop?relPath="+rel, "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET raw-develop = %d %s", w.Code, w.Body.String())
	}
	var state struct {
		HasRecipe bool   `json:"hasRecipe"`
		Decoder   string `json:"decoder"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &state); err != nil {
		t.Fatal(err)
	}
	if state.HasRecipe || state.Decoder == "" {
		t.Fatalf("unexpected initial state: %+v", state)
	}

	// 3. PUT invalid recipe returns 400.
	w = h.do(http.MethodPut, "/api/v1/photos/edit/raw-develop", adjustBody(t, map[string]any{
		"relPath": rel,
		"recipe":  map[string]any{"exposure": 5.0},
	}))
	if w.Code != http.StatusBadRequest {
		t.Fatalf("PUT invalid recipe = %d %s, want 400", w.Code, w.Body.String())
	}

	// 4. PUT valid recipe stores it without modifying the original RAW.
	recipe := map[string]any{"exposure": 0.75, "warmth": 0.3, "highlights": 0.5}
	w = h.do(http.MethodPut, "/api/v1/photos/edit/raw-develop", adjustBody(t, map[string]any{
		"relPath": rel,
		"recipe":  recipe,
	}))
	if w.Code != http.StatusOK {
		t.Fatalf("PUT raw-develop = %d %s", w.Code, w.Body.String())
	}
	if h.fileSHA(t, rel) != originalSHA {
		t.Fatal("PUT raw-develop modified the original RAW file")
	}

	// 5. GET now returns the saved recipe.
	w = h.do(http.MethodGet, "/api/v1/photos/edit/raw-develop?relPath="+rel, "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET after PUT = %d %s", w.Code, w.Body.String())
	}
	var savedState struct {
		HasRecipe bool `json:"hasRecipe"`
		Recipe    struct {
			Exposure   float64 `json:"exposure"`
			Warmth     float64 `json:"warmth"`
			Highlights float64 `json:"highlights"`
		} `json:"recipe"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &savedState); err != nil {
		t.Fatal(err)
	}
	if !savedState.HasRecipe || savedState.Recipe.Exposure != 0.75 || savedState.Recipe.Warmth != 0.3 || savedState.Recipe.Highlights != 0.5 {
		t.Fatalf("unexpected saved state: %+v", savedState)
	}

	// 6. POST preview returns JPEG bytes reflecting exposure increase.
	wBase := h.do(http.MethodPost, "/api/v1/photos/edit/raw-develop/preview", adjustBody(t, map[string]any{
		"relPath": rel, "maxSide": 24, "recipe": map[string]any{},
	}))
	if wBase.Code != http.StatusOK || wBase.Header().Get("Content-Type") != "image/jpeg" {
		t.Fatalf("POST preview base = %d %q %s", wBase.Code, wBase.Header().Get("Content-Type"), wBase.Body.String())
	}
	wBright := h.do(http.MethodPost, "/api/v1/photos/edit/raw-develop/preview", adjustBody(t, map[string]any{
		"relPath": rel, "maxSide": 24, "recipe": recipe,
	}))
	if wBright.Code != http.StatusOK {
		t.Fatalf("POST preview bright = %d %s", wBright.Code, wBright.Body.String())
	}
	gBase, _ := meanGray(t, wBase.Body.Bytes())
	gBright, _ := meanGray(t, wBright.Body.Bytes())
	if gBright <= gBase {
		t.Fatalf("preview did not brighten with exposure +0.75: base=%.1f bright=%.1f", gBase, gBright)
	}

	// 7. POST auto returns a valid recipe.
	w = h.do(http.MethodPost, "/api/v1/photos/edit/raw-develop/auto", adjustBody(t, map[string]any{
		"relPath": rel,
	}))
	if w.Code != http.StatusOK {
		t.Fatalf("POST auto = %d %s", w.Code, w.Body.String())
	}

	// 8. POST export saves a new JPEG copy, records owner, and keeps RAW untouched.
	w = h.do(http.MethodPost, "/api/v1/photos/edit/raw-develop/export", adjustBody(t, map[string]any{
		"relPath": rel,
		"recipe":  recipe,
	}))
	if w.Code != http.StatusOK {
		t.Fatalf("POST export = %d %s", w.Code, w.Body.String())
	}
	var exported struct {
		RelPath string `json:"relPath"`
		Source  string `json:"source"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &exported); err != nil {
		t.Fatal(err)
	}
	if exported.RelPath != "shared/raw_shot (edited).jpg" {
		t.Fatalf("exported relPath = %q, want shared/raw_shot (edited).jpg", exported.RelPath)
	}
	if h.fileSHA(t, rel) != originalSHA {
		t.Fatal("POST export modified the original RAW file")
	}
	if got := h.level(t, exported.RelPath); got != accessutil.Owner.String() {
		t.Errorf("exported copy owner = %q, want owner", got)
	}
}
