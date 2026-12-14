package photos_test

import (
	"bytes"
	"encoding/json"
	"image"
	"image/jpeg"
	"net/http"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// adjustBody is a request to POST /photos/edit/adjust or its preview.
func adjustBody(t *testing.T, fields map[string]any) string {
	t.Helper()
	b, err := json.Marshal(fields)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// meanGray is the average of a decoded image's red channel, which for the
// harness's gray photos is its brightness.
func meanGray(t *testing.T, data []byte) (float64, image.Rectangle) {
	t.Helper()
	img, err := jpeg.Decode(bytes.NewReader(data))
	if err != nil {
		t.Fatal(err)
	}
	b := img.Bounds()
	sum := 0.0
	for y := b.Min.Y; y < b.Max.Y; y++ {
		for x := b.Min.X; x < b.Max.X; x++ {
			r, _, _, _ := img.At(x, y).RGBA()
			sum += float64(r >> 8)
		}
	}
	return sum / float64(b.Dx()*b.Dy()), b
}

// Preview draws the adjustment, Save writes it over the photo, Revert
// restores the original's SHA-256, and Save as copy leaves it alone.
func TestPhotoAdjust_PreviewSaveRevertAndCopy(t *testing.T) {
	h := newPhotoHarness(t)
	const rel = "shared/a.jpg"
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}
	original := h.fileSHA(t, rel)
	lift := map[string]any{"blacks": 1}

	w := h.do(http.MethodPost, "/api/v0/photos/edit/adjust/preview", adjustBody(t, map[string]any{
		"relPath": rel, "maxSide": 4, "adjustments": lift,
	}))
	if w.Code != http.StatusOK || w.Header().Get("Content-Type") != "image/jpeg" {
		t.Fatalf("preview = %d %q %s", w.Code, w.Header().Get("Content-Type"), w.Body.String())
	}
	// The harness's photo is black; blacks 1 lifts it to 38.
	if gray, bounds := meanGray(t, w.Body.Bytes()); gray < 33 || gray > 43 || bounds.Dx() != 4 {
		t.Fatalf("preview is %v at gray %.1f, want 4 wide at about 38", bounds, gray)
	}
	// A curve that starts at 0.5 makes black mid gray.
	w = h.do(http.MethodPost, "/api/v0/photos/edit/adjust/preview", adjustBody(t, map[string]any{
		"relPath": rel, "maxSide": 4, "adjustments": map[string]any{
			"curves": map[string]any{"rgb": []map[string]float64{{"x": 0, "y": 0.5}, {"x": 1, "y": 1}}},
		},
	}))
	if gray, _ := meanGray(t, w.Body.Bytes()); w.Code != http.StatusOK || gray < 123 || gray > 133 {
		t.Fatalf("curve preview = %d at gray %.1f, want about 128", w.Code, gray)
	}

	w = h.do(http.MethodPost, "/api/v0/photos/edit/adjust", adjustBody(t, map[string]any{
		"relPath": rel, "mode": "copy", "adjustments": lift,
	}))
	var saved struct {
		RelPath string `json:"relPath"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &saved)
	if w.Code != http.StatusOK || saved.RelPath != "shared/a (edited).jpg" {
		t.Fatalf("save as copy = %d %s", w.Code, w.Body.String())
	}
	if h.fileSHA(t, rel) != original {
		t.Fatal("Save as copy changed the original's SHA-256")
	}
	if got := h.level(t, saved.RelPath); got != accessutil.Owner.String() {
		t.Errorf("the copy's owner row = %q, want owner", got)
	}

	w = h.do(http.MethodPost, "/api/v0/photos/edit/adjust", adjustBody(t, map[string]any{
		"relPath": rel, "mode": "replace", "adjustments": lift,
	}))
	if w.Code != http.StatusOK {
		t.Fatalf("save = %d %s", w.Code, w.Body.String())
	}
	if h.fileSHA(t, rel) == original {
		t.Fatal("Save did not change the photo")
	}
	meta := h.metadata(t, rel)
	if meta.OriginalPath == "" {
		t.Fatal("Save kept no original")
	}
	// The save recorded what it rendered, for Copy edits after a reload
	// (#4656). The copy saved earlier recorded nothing.
	if meta.EditAdjustments == nil || meta.EditAdjustments.Blacks != 1 {
		t.Fatalf("editAdjustments after the save = %+v, want blacks 1", meta.EditAdjustments)
	}
	if got := h.metadata(t, saved.RelPath).EditAdjustments; got != nil {
		t.Errorf("the copy reports editAdjustments %+v", got)
	}
	if w := h.do(http.MethodPost, "/api/v0/photos/edit/revert", `{"relPath":"`+rel+`"}`); w.Code != http.StatusOK {
		t.Fatalf("revert = %d %s", w.Code, w.Body.String())
	}
	if h.fileSHA(t, rel) != original {
		t.Fatal("the reverted photo's SHA-256 differs from the original's")
	}
	if got := h.metadata(t, rel).EditAdjustments; got != nil {
		t.Errorf("editAdjustments after the revert = %+v, want none", got)
	}
}

// seventeenPoints is a curve of one point more than the Quark takes.
func seventeenPoints() []map[string]float64 {
	pts := make([]map[string]float64, 17)
	for i := range pts {
		pts[i] = map[string]float64{"x": float64(i) / 16, "y": float64(i) / 16}
	}
	return pts
}

func TestPhotoAdjust_Refusals(t *testing.T) {
	h := newPhotoHarness(t)
	for _, tc := range []struct {
		name, path string
		body       map[string]any
		want       int
	}{
		{"nothing to apply", "/api/v0/photos/edit/adjust", map[string]any{"relPath": "shared/a.jpg", "mode": "replace"}, http.StatusBadRequest},
		{"out of range", "/api/v0/photos/edit/adjust", map[string]any{"relPath": "shared/a.jpg", "mode": "replace", "adjustments": map[string]any{"tint": 2}}, http.StatusBadRequest},
		{"no mode", "/api/v0/photos/edit/adjust", map[string]any{"relPath": "shared/a.jpg", "adjustments": map[string]any{"tint": 1}}, http.StatusBadRequest},
		{"missing photo", "/api/v0/photos/edit/adjust", map[string]any{"relPath": "shared/none.jpg", "mode": "replace", "adjustments": map[string]any{"tint": 1}}, http.StatusNotFound},
		{"preview out of range", "/api/v0/photos/edit/adjust/preview", map[string]any{"relPath": "shared/a.jpg", "adjustments": map[string]any{"shadows": -3}}, http.StatusBadRequest},
		{"preview of a folder", "/api/v0/photos/edit/adjust/preview", map[string]any{"relPath": "shared"}, http.StatusNotFound},
		{"black above white", "/api/v0/photos/edit/adjust/preview", map[string]any{"relPath": "shared/a.jpg", "adjustments": map[string]any{
			"levels": map[string]any{"red": map[string]any{"black": 0.8, "white": 0.2, "gamma": 1}},
		}}, http.StatusBadRequest},
		{"curve x not rising", "/api/v0/photos/edit/adjust", map[string]any{"relPath": "shared/a.jpg", "mode": "copy", "adjustments": map[string]any{
			"curves": map[string]any{"rgb": []map[string]float64{{"x": 0, "y": 0}, {"x": 0.6, "y": 0.5}, {"x": 0.4, "y": 0.7}, {"x": 1, "y": 1}}},
		}}, http.StatusBadRequest},
		{"curve of 17 points", "/api/v0/photos/edit/adjust/preview", map[string]any{"relPath": "shared/a.jpg", "adjustments": map[string]any{
			"curves": map[string]any{"blue": seventeenPoints()},
		}}, http.StatusBadRequest},
		{"color band out of range", "/api/v0/photos/edit/adjust", map[string]any{"relPath": "shared/a.jpg", "mode": "copy", "adjustments": map[string]any{
			"hsl": map[string]any{"aqua": map[string]any{"hue": 0, "saturation": 1.5, "luminance": 0}},
		}}, http.StatusBadRequest},
		{"sharpening below 0", "/api/v0/photos/edit/adjust/preview", map[string]any{"relPath": "shared/a.jpg", "adjustments": map[string]any{"sharpenAmount": -0.5}}, http.StatusBadRequest},
		{"detail and effects", "/api/v0/photos/edit/adjust/preview", map[string]any{"relPath": "shared/a.jpg", "adjustments": map[string]any{
			"sharpenAmount": 0.5, "noiseLuminance": 0.5, "noiseColor": 0.5, "clarity": -0.3, "vignetteAmount": -0.4, "grainAmount": 0.2,
		}}, http.StatusOK},
	} {
		if w := h.do(http.MethodPost, tc.path, adjustBody(t, tc.body)); w.Code != tc.want {
			t.Errorf("%s = %d %s, want %d", tc.name, w.Code, w.Body.String(), tc.want)
		}
	}

	// A non-admin with read only: the preview is theirs, a save over the
	// photo is not, and a photo outside their grants does not exist.
	h.grant(t, "shared", accessutil.Read)
	*h.principal = accessutil.Principal{UserID: h.userID}
	tint := map[string]any{"tint": 1}
	if w := h.do(http.MethodPost, "/api/v0/photos/edit/adjust/preview", adjustBody(t, map[string]any{"relPath": "shared/a.jpg", "adjustments": tint})); w.Code != http.StatusOK {
		t.Errorf("read-only preview = %d, want 200", w.Code)
	}
	if w := h.do(http.MethodPost, "/api/v0/photos/edit/adjust", adjustBody(t, map[string]any{"relPath": "shared/a.jpg", "mode": "replace", "adjustments": tint})); w.Code != http.StatusForbidden {
		t.Errorf("read-only save = %d, want 403", w.Code)
	}
	for _, path := range []string{"/api/v0/photos/edit/adjust/preview", "/api/v0/photos/edit/adjust"} {
		if w := h.do(http.MethodPost, path, adjustBody(t, map[string]any{"relPath": "private/c.jpg", "mode": "copy", "adjustments": tint})); w.Code != http.StatusNotFound {
			t.Errorf("%s on a photo outside the grants = %d, want 404", path, w.Code)
		}
	}
}
