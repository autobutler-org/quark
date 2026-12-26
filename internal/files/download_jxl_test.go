package files_test

import (
	"image/jpeg"
	"net/http"
	"os"
	"path/filepath"
	"testing"
)

// oversizeJXLHeader is a minimal bare JPEG XL codestream header claiming
// 5000x5000 (25 MP), over photos.MaxJXLDecodePixels (24 MP).
func oversizeJXLHeader() []byte {
	var bits uint64
	pos := uint(0)
	put := func(v uint64, n uint) {
		bits |= v << pos
		pos += n
	}
	put(0, 1)
	put(2, 2)
	put(4999, 18)
	put(1, 3)
	put(1, 1)
	put(1, 1)
	out := []byte{0xFF, 0x0A}
	for n := (pos + 7) / 8; n > 0; n-- {
		out = append(out, byte(bits))
		bits >>= 8
	}
	return out
}

// TestDownloadFile_JXL verifies a JPEG XL photo converts to an upright JPEG
// via ?format=jpeg, and one over the 24 MP decode cap is refused with 422
// before pixel decoding so the client can fall back to the original (#4653).
func TestDownloadFile_JXL(t *testing.T) {
	corpusDir := filepath.Join("..", "photos", "testdata", "formats", "jxl")
	upright, err := os.ReadFile(filepath.Join(corpusDir, "photo.jxl"))
	if err != nil {
		t.Fatal(err)
	}
	rotated, err := os.ReadFile(filepath.Join(corpusDir, "orientation-6.jxl"))
	if err != nil {
		t.Fatal(err)
	}

	engine, dir := uploadTargets[0].engine(t)
	for name, data := range map[string][]byte{
		"photo.jxl":         upright,
		"orientation-6.jxl": rotated,
		"huge.jxl":          oversizeJXLHeader(),
	} {
		if err := os.WriteFile(filepath.Join(dir, name), data, 0o644); err != nil {
			t.Fatal(err)
		}
	}

	for _, name := range []string{"photo.jxl", "orientation-6.jxl"} {
		w := doRequest(engine, http.MethodGet, "/api/v1/files/download?filePath="+name+"&format=jpeg", nil, "")
		if w.Code != http.StatusOK || w.Header().Get("Content-Type") != "image/jpeg" {
			t.Fatalf("%s: got %d %q: %s", name, w.Code, w.Header().Get("Content-Type"), w.Body.String())
		}
		cfg, err := jpeg.DecodeConfig(w.Body)
		if err != nil || cfg.Width != 320 || cfg.Height != 212 {
			t.Errorf("%s: got %dx%d (%v), want 320x212 upright JPEG", name, cfg.Width, cfg.Height, err)
		}
	}

	w := doRequest(engine, http.MethodGet, "/api/v1/files/download?filePath=huge.jxl&format=jpeg", nil, "")
	if w.Code != http.StatusUnprocessableEntity {
		t.Errorf("huge.jxl: got %d, want 422: %s", w.Code, w.Body.String())
	}
}
