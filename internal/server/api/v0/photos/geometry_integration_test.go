package v0_photos_test

import (
	"bytes"
	"encoding/json"
	"image"
	"image/jpeg"
	"net/http"
	"os"
	"path/filepath"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// saveGeometry posts a geometry edit and returns the response and the path
// it reports.
func (h photoHarness) saveGeometry(t *testing.T, body map[string]any) (int, string) {
	t.Helper()
	raw, err := json.Marshal(body)
	if err != nil {
		t.Fatal(err)
	}
	w := h.do(http.MethodPost, "/api/v0/photos/edit/geometry", string(raw))
	var resp struct {
		RelPath string `json:"relPath"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &resp)
	return w.Code, resp.RelPath
}

func (h photoHarness) imageSize(t *testing.T, rel string) image.Point {
	t.Helper()
	f, err := os.Open(filepath.Join(h.filesDir, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	cfg, err := jpeg.DecodeConfig(f)
	if err != nil {
		t.Fatal(err)
	}
	return image.Pt(cfg.Width, cfg.Height)
}

// The Quark renders a geometry edit and finishes it the way every edit
// finishes: Save keeps the original for Revert, which restores its SHA-256,
// and Save as copy leaves the original alone.
func TestPhotoGeometry_SaveCopyAndRevert(t *testing.T) {
	h := newPhotoHarness(t)
	const rel = "shared/a.jpg"
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}
	original := h.fileSHA(t, rel)

	code, copyPath := h.saveGeometry(t, map[string]any{
		"relPath": rel, "mode": "copy",
		"geometry": map[string]any{"distortion": 1, "cropToClean": true},
	})
	if code != http.StatusOK || copyPath != "shared/a (edited).jpg" {
		t.Fatalf("save as copy = %d at %q", code, copyPath)
	}
	if h.fileSHA(t, rel) != original {
		t.Fatal("Save as copy changed the original")
	}
	if size := h.imageSize(t, copyPath); size.X >= 8 && size.Y >= 8 {
		t.Errorf("the cropped copy is %v, no smaller than the 8x8 photo", size)
	}
	if got := h.level(t, copyPath); got != accessutil.Owner.String() {
		t.Errorf("the copy's owner row = %q, want owner", got)
	}

	code, saved := h.saveGeometry(t, map[string]any{
		"relPath": rel, "mode": "replace",
		"geometry": map[string]any{
			"corners": []map[string]float64{{"x": 0.1, "y": 0}, {"x": 0.9, "y": 0.1}, {"x": 1, "y": 1}, {"x": 0, "y": 0.9}},
		},
	})
	if code != http.StatusOK || saved != rel {
		t.Fatalf("save = %d at %q", code, saved)
	}
	if h.fileSHA(t, rel) == original {
		t.Fatal("the photo does not hold the edit after Save")
	}
	if h.metadata(t, rel).OriginalPath == "" {
		t.Fatal("Save kept no original")
	}
	if w := h.do(http.MethodPost, "/api/v0/photos/edit/revert", `{"relPath":"`+rel+`"}`); w.Code != http.StatusOK {
		t.Fatalf("revert = %d %s", w.Code, w.Body.String())
	}
	if h.fileSHA(t, rel) != original {
		t.Error("the reverted photo's SHA-256 differs from the original's")
	}
}

func TestPhotoGeometry_Refusals(t *testing.T) {
	h := newPhotoHarness(t)
	lens := map[string]any{"distortion": 0.5}
	if err := os.WriteFile(filepath.Join(h.filesDir, "shared", "IMG.heic"), []byte("\x00\x00\x00\x18ftyp\x00heic"), 0o644); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name string
		body map[string]any
		want int
	}{
		{"no mode", map[string]any{"relPath": "shared/a.jpg"}, http.StatusBadRequest},
		{"an unknown mode", map[string]any{"relPath": "shared/a.jpg", "mode": "overwrite"}, http.StatusBadRequest},
		{"a slider past its end", map[string]any{
			"relPath": "shared/a.jpg", "mode": "replace", "geometry": map[string]any{"vertical": 3},
		}, http.StatusBadRequest},
		{"three corners", map[string]any{
			"relPath": "shared/a.jpg", "mode": "replace",
			"geometry": map[string]any{"corners": []map[string]float64{{"x": 0, "y": 0}, {"x": 1, "y": 0}, {"x": 1, "y": 1}}},
		}, http.StatusBadRequest},
		{"nothing to apply", map[string]any{
			"relPath": "shared/a.jpg", "mode": "replace", "geometry": map[string]any{"cropToClean": true},
		}, http.StatusBadRequest},
		{"a missing photo", map[string]any{
			"relPath": "shared/gone.jpg", "mode": "replace", "geometry": lens,
		}, http.StatusNotFound},
		{"a HEIC", map[string]any{"relPath": "shared/IMG.heic", "mode": "copy", "geometry": lens}, http.StatusUnsupportedMediaType},
	} {
		if code, _ := h.saveGeometry(t, tc.body); code != tc.want {
			t.Errorf("%s = %d, want %d", tc.name, code, tc.want)
		}
	}

	h.grant(t, "shared", accessutil.Read)
	*h.principal = accessutil.Principal{UserID: h.userID}
	before := h.fileSHA(t, "shared/a.jpg")
	if code, _ := h.saveGeometry(t, map[string]any{"relPath": "shared/a.jpg", "mode": "replace", "geometry": lens}); code != http.StatusForbidden {
		t.Errorf("save over a read-only photo = %d, want 403", code)
	}
	if code, _ := h.saveGeometry(t, map[string]any{"relPath": "private/c.jpg", "mode": "copy", "geometry": lens}); code != http.StatusNotFound {
		t.Errorf("copy of a photo I cannot see = %d, want 404", code)
	}
	if h.fileSHA(t, "shared/a.jpg") != before {
		t.Error("a refused edit changed the photo")
	}
	if w := h.do(http.MethodPost, "/api/v0/photos/edit/geometry/preview", `{"relPath":"private/c.jpg"}`); w.Code != http.StatusNotFound {
		t.Errorf("preview of a photo I cannot see = %d, want 404", w.Code)
	}
	if w := h.do(http.MethodPost, "/api/v0/photos/edit/geometry/preview", `{"relPath":"shared/a.jpg","geometry":{"vignette":-2}}`); w.Code != http.StatusBadRequest {
		t.Errorf("preview of a slider past its end = %d, want 400", w.Code)
	}
}

// The preview is the save's mapping drawn small: an upright JPEG, cropped
// as the save would be.
func TestPhotoGeometry_Preview(t *testing.T) {
	h := newPhotoHarness(t)
	for _, tc := range []struct {
		name     string
		body     string
		wantSide int
	}{
		{"as it is", `{"relPath":"shared/a.jpg","maxSide":4}`, 4},
		{"cropped", `{"relPath":"shared/a.jpg","geometry":{"distortion":1,"cropToClean":true}}`, 7},
	} {
		w := h.do(http.MethodPost, "/api/v0/photos/edit/geometry/preview", tc.body)
		if w.Code != http.StatusOK || w.Header().Get("Content-Type") != "image/jpeg" {
			t.Fatalf("%s: preview = %d %q %s", tc.name, w.Code, w.Header().Get("Content-Type"), w.Body.String())
		}
		cfg, err := jpeg.DecodeConfig(bytes.NewReader(w.Body.Bytes()))
		if err != nil {
			t.Fatal(err)
		}
		if cfg.Width > tc.wantSide || cfg.Height > tc.wantSide {
			t.Errorf("%s: preview is %dx%d, want at most %d a side", tc.name, cfg.Width, cfg.Height, tc.wantSide)
		}
	}
}
