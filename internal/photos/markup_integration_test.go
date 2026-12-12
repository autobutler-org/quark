package photos_test

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"image/jpeg"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// markup draws a red pen line across the middle of the photo at rel.
func (h photoHarness) drawMarkup(rel, mode, tool string) (*httptest.ResponseRecorder, string) {
	body, _ := json.Marshal(map[string]any{
		"relPath": rel,
		"mode":    mode,
		"markup": map[string]any{"marks": []map[string]any{{
			"tool": tool, "width": 0.05,
			"color":  map[string]int{"r": 255, "g": 0, "b": 0},
			"points": []map[string]float64{{"x": 0.1, "y": 0.5}, {"x": 0.9, "y": 0.5}},
		}}},
	})
	w := h.do(http.MethodPost, "/api/v0/photos/edit/markup", string(body))
	var res struct {
		RelPath string `json:"relPath"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &res)
	return w, res.RelPath
}

// redAt reports whether the JPEG's pixel at (x, y) is clearly red.
func markupRedAt(t *testing.T, data []byte, x, y int) bool {
	t.Helper()
	img, err := jpeg.Decode(bytes.NewReader(data))
	if err != nil {
		t.Fatal(err)
	}
	r, g, b, _ := img.At(x, y).RGBA()
	return r>>8 > 200 && g>>8 < 60 && b>>8 < 60
}

// The ticket's acceptance criteria over HTTP: after Save the photo and its
// download carry the markup, its original is kept apart, and Revert restores
// bytes whose SHA-256 equals the original's.
func TestPhotoMarkup_SaveDrawsThenRevertRestores(t *testing.T) {
	h := newPhotoHarness(t)
	const rel = "shared/sign.jpg"
	h.writeStripes(t, rel)
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}
	original := h.fileSHA(t, rel)

	w, saved := h.drawMarkup(rel, "replace", "pen")
	if w.Code != http.StatusOK || saved != rel {
		t.Fatalf("markup = %d %s, path %q", w.Code, w.Body.String(), saved)
	}
	dl := h.do(http.MethodGet, "/api/v0/files/download?filePath="+url.QueryEscape(rel), "")
	if dl.Code != http.StatusOK {
		t.Fatalf("download = %d", dl.Code)
	}
	if !markupRedAt(t, dl.Body.Bytes(), 80, 60) {
		t.Fatal("the downloaded photo does not show the pen line")
	}
	sum := sha256.Sum256(dl.Body.Bytes())
	if hex.EncodeToString(sum[:]) != h.fileSHA(t, rel) {
		t.Fatal("the download is not the saved photo")
	}
	if h.metadata(t, rel).OriginalPath == "" {
		t.Fatal("the original was not kept")
	}

	if w := h.do(http.MethodPost, "/api/v0/photos/edit/revert", `{"relPath":"`+rel+`"}`); w.Code != http.StatusOK {
		t.Fatalf("revert = %d %s", w.Code, w.Body.String())
	}
	if h.fileSHA(t, rel) != original {
		t.Fatal("the reverted photo's SHA-256 differs from the original's")
	}
}

// Save as copy writes a flattened photo with the markup baked in and leaves
// the original byte for byte as it was.
func TestPhotoMarkup_SaveAsCopy(t *testing.T) {
	h := newPhotoHarness(t)
	const rel = "shared/sign.jpg"
	h.writeStripes(t, rel)
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}
	original := h.fileSHA(t, rel)

	w, saved := h.drawMarkup(rel, "copy", "arrow")
	if w.Code != http.StatusOK || saved != "shared/sign (edited).jpg" {
		t.Fatalf("copy = %d %s, path %q", w.Code, w.Body.String(), saved)
	}
	if h.fileSHA(t, rel) != original {
		t.Fatal("Save as copy changed the photo")
	}
	data, err := os.ReadFile(filepath.Join(h.filesDir, filepath.FromSlash(saved)))
	if err != nil {
		t.Fatal(err)
	}
	if !markupRedAt(t, data, 80, 60) {
		t.Fatal("the copy does not show the arrow")
	}
}

func TestPhotoMarkup_Refusals(t *testing.T) {
	h := newPhotoHarness(t)
	h.writeStripes(t, "shared/sign.jpg")
	h.writeStripes(t, "private/sign.jpg")
	if err := os.WriteFile(filepath.Join(h.filesDir, "shared", "a.heic"), []byte("not decodable"), 0o644); err != nil {
		t.Fatal(err)
	}
	h.grant(t, "shared", accessutil.Read)
	*h.principal = accessutil.Principal{UserID: h.userID}

	if w, _ := h.drawMarkup("shared/sign.jpg", "replace", "pen"); w.Code != http.StatusForbidden {
		t.Errorf("a read-only save = %d, want 403", w.Code)
	}
	if w, _ := h.drawMarkup("private/sign.jpg", "copy", "pen"); w.Code != http.StatusNotFound {
		t.Errorf("an unreadable photo = %d, want 404", w.Code)
	}
	h.grant(t, "shared", accessutil.Write)
	if w, _ := h.drawMarkup("shared/sign.jpg", "replace", "spray"); w.Code != http.StatusBadRequest {
		t.Errorf("an unknown tool = %d, want 400", w.Code)
	}
	if w, _ := h.drawMarkup("shared/sign.jpg", "move", "pen"); w.Code != http.StatusBadRequest {
		t.Errorf("an unknown mode = %d, want 400", w.Code)
	}
	if w, _ := h.drawMarkup("shared/a.heic", "copy", "pen"); w.Code != http.StatusUnsupportedMediaType {
		t.Errorf("an undecodable photo = %d, want 415", w.Code)
	}
	if w, _ := h.drawMarkup("shared/none.jpg", "replace", "pen"); w.Code != http.StatusNotFound {
		t.Errorf("a missing photo = %d, want 404", w.Code)
	}
}

func TestPhotoMarkup_OversizedBodyIs413(t *testing.T) {
	h := newPhotoHarness(t)
	h.writeStripes(t, "shared/sign.jpg")
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}

	body := `{"relPath":"shared/sign.jpg","mode":"copy","markup":{"marks":[{"tool":"pen","width":0.01,"points":[` +
		strings.Repeat(`{"x":0.5,"y":0.5},`, 1<<20) + `{"x":0.5,"y":0.5}]}]}}`
	if w := h.do(http.MethodPost, "/api/v0/photos/edit/markup", body); w.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("an oversized body = %d, want 413", w.Code)
	}
}
