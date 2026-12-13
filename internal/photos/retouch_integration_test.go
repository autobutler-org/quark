package photos_test

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"image"
	"image/color"
	"image/jpeg"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// writeStripes writes a JPEG of black and white stripes three pixels wide,
// the stand-in for a house number a person wants hidden.
func (h photoHarness) writeStripes(t *testing.T, rel string) {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, 160, 120))
	for y := range 120 {
		for x := range 160 {
			v := uint8(0)
			if (x/3)%2 == 0 {
				v = 255
			}
			img.SetRGBA(x, y, color.RGBA{R: v, G: v, B: v, A: 255})
		}
	}
	var b bytes.Buffer
	if err := jpeg.Encode(&b, img, &jpeg.Options{Quality: 95}); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(h.filesDir, filepath.FromSlash(rel)), b.Bytes(), 0o644); err != nil {
		t.Fatal(err)
	}
}

// stripeContrast is how far apart the darkest and lightest pixels are in
// the middle of a JPEG: about 255 for the stripes, near 0 once redacted.
func stripeContrast(t *testing.T, data []byte) int {
	t.Helper()
	img, err := jpeg.Decode(bytes.NewReader(data))
	if err != nil {
		t.Fatal(err)
	}
	lo, hi := 255, 0
	for y := 50; y < 70; y++ {
		for x := 60; x < 100; x++ {
			r, _, _, _ := img.At(x, y).RGBA()
			lo, hi = min(lo, int(r>>8)), max(hi, int(r>>8))
		}
	}
	return hi - lo
}

func (h photoHarness) retouch(rel, mode, effect string) (*httptest.ResponseRecorder, string) {
	body, _ := json.Marshal(map[string]any{
		"relPath": rel,
		"mode":    mode,
		"retouch": map[string]any{"regions": []map[string]any{{
			"effect": effect, "shape": "rectangle", "strength": 0,
			"points": []map[string]float64{{"x": 0.3, "y": 0.35}, {"x": 0.7, "y": 0.65}},
		}}},
	})
	w := h.do(http.MethodPost, "/api/v0/photos/edit/retouch", string(body))
	var res struct {
		RelPath string `json:"relPath"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &res)
	return w, res.RelPath
}

// get fetches path and fails the test unless it answers 200.
func (h photoHarness) get(t *testing.T, path string) []byte {
	t.Helper()
	w := h.do(http.MethodGet, path, "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET %s = %d %s", path, w.Code, w.Body.String())
	}
	return w.Body.Bytes()
}

// download is the photo's bytes as Download gives them.
func (h photoHarness) download(t *testing.T, rel string) []byte {
	t.Helper()
	return h.get(t, "/api/v0/files/download?filePath="+url.QueryEscape(rel))
}

// preview is the photo as the viewer first shows it: the uncropped thumbnail,
// which for a photo this small is the photo's own size, so stripeContrast
// reads the same pixels in it.
func (h photoHarness) preview(t *testing.T, rel string) []byte {
	t.Helper()
	return h.get(t, "/api/v0/thumbnails/"+rel+"?size=preview")
}

// The ticket's acceptance criterion over HTTP: after Save, the photo is
// redacted in the viewer, in its download and for an account it is shared
// with, its original is still kept apart, and Revert restores bytes whose
// SHA-256 equals the original's.
func TestPhotoRetouch_SaveRedactsThenRevertRestores(t *testing.T) {
	for _, effect := range []string{"blur", "pixelate"} {
		t.Run(effect, func(t *testing.T) {
			h := newPhotoHarness(t)
			const rel = "shared/sign.jpg"
			h.writeStripes(t, rel)
			h.grant(t, "shared", accessutil.Write)
			owner := accessutil.Principal{UserID: h.userID}
			*h.principal = owner
			original := h.fileSHA(t, rel)
			// Viewed once before the edit, so a cached preview of the
			// unedited photo would be served after it.
			if c := stripeContrast(t, h.preview(t, rel)); c < 200 {
				t.Fatalf("the preview before the edit shows no stripes: contrast %d", c)
			}

			w, saved := h.retouch(rel, "replace", effect)
			if w.Code != http.StatusOK || saved != rel {
				t.Fatalf("retouch = %d %s, path %q", w.Code, w.Body.String(), saved)
			}
			dl := h.download(t, rel)
			if c := stripeContrast(t, dl); c > 24 {
				t.Fatalf("the downloaded photo still shows the stripes: contrast %d", c)
			}
			sum := sha256.Sum256(dl)
			if hex.EncodeToString(sum[:]) != h.fileSHA(t, rel) {
				t.Fatal("the download is not the saved photo")
			}
			if c := stripeContrast(t, h.preview(t, rel)); c > 24 {
				t.Fatalf("the viewer's preview still shows the stripes: contrast %d", c)
			}
			if h.metadata(t, rel).OriginalPath == "" {
				t.Fatal("the original was not kept")
			}

			// Sharing gives another account the same file (JN-PH-016).
			friend, err := h.database.Queries.CreateUser(context.Background(), db.CreateUserParams{
				Username: "friend", PasswordHash: "h", RecoveryPhraseHash: "r",
			})
			if err != nil {
				t.Fatal(err)
			}
			if err := h.database.Queries.SetUserPathAccess(context.Background(), db.SetUserPathAccessParams{
				RelPath: rel, UserID: sql.NullInt64{Int64: friend.ID, Valid: true}, Level: accessutil.Read.String(),
			}); err != nil {
				t.Fatal(err)
			}
			*h.principal = accessutil.Principal{UserID: friend.ID}
			if c := stripeContrast(t, h.download(t, rel)); c > 24 {
				t.Fatalf("the shared account's download still shows the stripes: contrast %d", c)
			}
			if c := stripeContrast(t, h.preview(t, rel)); c > 24 {
				t.Fatalf("the shared account's preview still shows the stripes: contrast %d", c)
			}
			*h.principal = owner

			if w := h.do(http.MethodPost, "/api/v0/photos/edit/revert", `{"relPath":"`+rel+`"}`); w.Code != http.StatusOK {
				t.Fatalf("revert = %d %s", w.Code, w.Body.String())
			}
			if h.fileSHA(t, rel) != original {
				t.Fatal("the reverted photo's SHA-256 differs from the original's")
			}
			if c := stripeContrast(t, h.preview(t, rel)); c < 200 {
				t.Fatalf("the preview after revert still shows the redaction: contrast %d", c)
			}
		})
	}
}

func TestPhotoRetouch_SaveAsCopy(t *testing.T) {
	h := newPhotoHarness(t)
	const rel = "shared/sign.jpg"
	h.writeStripes(t, rel)
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}
	original := h.fileSHA(t, rel)

	w, saved := h.retouch(rel, "copy", "pixelate")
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
	if c := stripeContrast(t, data); c > 24 {
		t.Fatalf("the copy still shows the stripes: contrast %d", c)
	}
}

// A clone or a heal stroke carries its brush and offset through the
// request: a hard dab whose source is three pixels to the right paints the
// black stripe beside a white one over it. The rings around the dab and its
// source hold nearly the same stripes, so a heal's color shift is small and
// the stripe stays black.
func TestPhotoRetouch_BrushStrokeSavesAsCopy(t *testing.T) {
	for _, effect := range []string{"clone", "heal"} {
		t.Run(effect, func(t *testing.T) {
			h := newPhotoHarness(t)
			const rel = "shared/sign.jpg"
			h.writeStripes(t, rel)
			h.grant(t, "shared", accessutil.Write)
			*h.principal = accessutil.Principal{UserID: h.userID}

			body, _ := json.Marshal(map[string]any{
				"relPath": rel,
				"mode":    "copy",
				"retouch": map[string]any{"regions": []map[string]any{{
					"effect": effect, "shape": "stroke",
					"points": []map[string]float64{{"x": 79.5 / 160, "y": 0.5}},
					"brush":  map[string]float64{"size": 0.1, "hardness": 1, "opacity": 1},
					"offset": map[string]float64{"x": 3.0 / 160, "y": 0},
				}}},
			})
			w := h.do(http.MethodPost, "/api/v0/photos/edit/retouch", string(body))
			var res struct {
				RelPath string `json:"relPath"`
			}
			if err := json.Unmarshal(w.Body.Bytes(), &res); err != nil || w.Code != http.StatusOK {
				t.Fatalf("%s = %d %s", effect, w.Code, w.Body.String())
			}
			data, err := os.ReadFile(filepath.Join(h.filesDir, filepath.FromSlash(res.RelPath)))
			if err != nil {
				t.Fatal(err)
			}
			img, err := jpeg.Decode(bytes.NewReader(data))
			if err != nil {
				t.Fatal(err)
			}
			if r, _, _, _ := img.At(79, 60).RGBA(); r>>8 > 64 {
				t.Fatalf("the white stripe under the brush = %d, want the black one copied over it", r>>8)
			}
			if r, _, _, _ := img.At(79, 20).RGBA(); r>>8 < 192 {
				t.Fatalf("the white stripe past the brush = %d, want it kept", r>>8)
			}
		})
	}
}

func TestPhotoRetouch_Refusals(t *testing.T) {
	h := newPhotoHarness(t)
	h.writeStripes(t, "shared/sign.jpg")
	h.writeStripes(t, "private/sign.jpg")
	if err := os.WriteFile(filepath.Join(h.filesDir, "shared", "a.heic"), []byte("not decodable"), 0o644); err != nil {
		t.Fatal(err)
	}
	h.grant(t, "shared", accessutil.Read)
	*h.principal = accessutil.Principal{UserID: h.userID}

	if w, _ := h.retouch("shared/sign.jpg", "replace", "blur"); w.Code != http.StatusForbidden {
		t.Errorf("a read-only save = %d, want 403", w.Code)
	}
	if w, _ := h.retouch("private/sign.jpg", "copy", "blur"); w.Code != http.StatusNotFound {
		t.Errorf("an unreadable photo = %d, want 404", w.Code)
	}
	h.grant(t, "shared", accessutil.Write)
	if w, _ := h.retouch("shared/sign.jpg", "replace", "sharpen"); w.Code != http.StatusBadRequest {
		t.Errorf("an unknown effect = %d, want 400", w.Code)
	}
	if w, _ := h.retouch("shared/sign.jpg", "replace", "redEye"); w.Code != http.StatusBadRequest {
		t.Errorf("red eye in a rectangle = %d, want 400", w.Code)
	}
	if w, _ := h.retouch("shared/sign.jpg", "replace", "clone"); w.Code != http.StatusBadRequest {
		t.Errorf("a clone in a rectangle with no brush = %d, want 400", w.Code)
	}
	if w, _ := h.retouch("shared/sign.jpg", "replace", "heal"); w.Code != http.StatusBadRequest {
		t.Errorf("a heal in a rectangle with no brush = %d, want 400", w.Code)
	}
	if w, _ := h.retouch("shared/sign.jpg", "move", "blur"); w.Code != http.StatusBadRequest {
		t.Errorf("an unknown mode = %d, want 400", w.Code)
	}
	if w, _ := h.retouch("shared/a.heic", "copy", "blur"); w.Code != http.StatusUnsupportedMediaType {
		t.Errorf("an undecodable photo = %d, want 415", w.Code)
	}
	if w, _ := h.retouch("shared/none.jpg", "replace", "blur"); w.Code != http.StatusNotFound {
		t.Errorf("a missing photo = %d, want 404", w.Code)
	}
}

func TestPhotoRetouch_OversizedBodyIs413(t *testing.T) {
	h := newPhotoHarness(t)
	h.writeStripes(t, "shared/sign.jpg")
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}

	oversized := `{"relPath":"shared/sign.jpg","mode":"copy","pad":"` + strings.Repeat("x", 8<<20) + `"}`
	w := h.do(http.MethodPost, "/api/v0/photos/edit/retouch", oversized)
	if w.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("oversized body = %d %s, want 413", w.Code, w.Body.String())
	}
}
