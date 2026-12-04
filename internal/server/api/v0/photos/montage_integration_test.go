package v0_photos_test

import (
	"encoding/json"
	"image"
	"image/gif"
	"image/jpeg"
	"net/http"
	"os"
	"path/filepath"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

type montageBody struct {
	Serial  string `json:"serial"`
	RelPath string `json:"relPath"`
	Skipped []struct {
		RelPath string `json:"relPath"`
	} `json:"skipped"`
}

func (h photoHarness) decodeFile(t *testing.T, rel string, decode func(*os.File) error) {
	t.Helper()
	f, err := os.Open(filepath.Join(h.filesDir, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if err := decode(f); err != nil {
		t.Fatal(err)
	}
}

const collageBody = `{
	"tiles": [
		{"relPath": "shared/a.jpg", "rect": {"x": 0, "y": 0, "w": 0.5, "h": 1}},
		{"relPath": "shared/sub/b.jpg", "rect": {"x": 0.5, "y": 0, "w": 0.5, "h": 1}, "crop": {"x": 0, "y": 0, "w": 1, "h": 1}}
	],
	"width": 320, "height": 160, "border": 8, "borderColor": "#102030"
}`

// A collage needs read on every photo and write on the folder it goes in;
// it lands beside the first photo, owned by the caller, at the size asked.
func TestCreateCollage_AccessAndResult(t *testing.T) {
	h := newPhotoHarness(t)
	*h.principal = accessutil.Principal{UserID: h.userID}

	if w := h.do(http.MethodPost, "/api/v0/photos/collage", collageBody); w.Code != http.StatusNotFound {
		t.Errorf("no access = %d, want 404: %s", w.Code, w.Body.String())
	}
	h.grant(t, "shared", accessutil.Read)
	if w := h.do(http.MethodPost, "/api/v0/photos/collage", collageBody); w.Code != http.StatusForbidden {
		t.Errorf("read only = %d, want 403: %s", w.Code, w.Body.String())
	}
	h.grant(t, "shared", accessutil.Write)
	before := h.fileSHA(t, "shared/a.jpg")
	w := h.do(http.MethodPost, "/api/v0/photos/collage", collageBody)
	if w.Code != http.StatusOK {
		t.Fatalf("collage = %d %s", w.Code, w.Body.String())
	}
	var body montageBody
	if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	if body.RelPath != "shared/a collage.jpg" || len(body.Skipped) != 0 {
		t.Fatalf("response = %+v", body)
	}
	h.decodeFile(t, body.RelPath, func(f *os.File) error {
		cfg, err := jpeg.DecodeConfig(f)
		if err == nil && (cfg.Width != 320 || cfg.Height != 160) {
			t.Errorf("collage is %d × %d, want 320 × 160", cfg.Width, cfg.Height)
		}
		return err
	})
	if h.fileSHA(t, "shared/a.jpg") != before {
		t.Error("the source photo changed")
	}
	// The caller owns the new file, so they can see it.
	if w := h.do(http.MethodGet, "/api/v0/photos/metadata?relPath=shared/a%20collage.jpg", ""); w.Code != http.StatusOK {
		t.Errorf("metadata of the collage = %d", w.Code)
	}

	if w := h.do(http.MethodPost, "/api/v0/photos/collage", `{"tiles":[{"relPath":"shared/a.jpg","rect":{"x":0,"y":0,"w":1,"h":1}}],"width":10,"height":10}`); w.Code != http.StatusBadRequest {
		t.Errorf("one tile = %d, want 400", w.Code)
	}
}

func TestCreateAnimation_Bounce(t *testing.T) {
	h := newPhotoHarness(t)
	w := h.do(http.MethodPost, "/api/v0/photos/animation", `{
		"photos": [{"relPath": "shared/a.jpg"}, {"relPath": "shared/sub/b.jpg"}, {"relPath": "private/c.jpg"}],
		"frameDelayMs": 250, "bounce": true, "destDir": "private"
	}`)
	if w.Code != http.StatusOK {
		t.Fatalf("animation = %d %s", w.Code, w.Body.String())
	}
	var body montageBody
	if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	if body.RelPath != "private/a animation.gif" {
		t.Fatalf("path = %q", body.RelPath)
	}
	h.decodeFile(t, body.RelPath, func(f *os.File) error {
		anim, err := gif.DecodeAll(f)
		if err != nil {
			return err
		}
		if len(anim.Image) != 4 || anim.Delay[0] != 25 {
			t.Errorf("%d frames at %d cs, want 4 at 25", len(anim.Image), anim.Delay[0])
		}
		if b := anim.Image[0].Bounds(); b != image.Rect(0, 0, 8, 8) {
			t.Errorf("frame = %v, want the photos' 8 × 8", b)
		}
		return nil
	})

	if w := h.do(http.MethodPost, "/api/v0/photos/animation", `{"photos":[{"relPath":"shared/a.jpg"},{"relPath":"nope.jpg"}],"frameDelayMs":100}`); w.Code != http.StatusNotFound {
		t.Errorf("missing photo = %d, want 404: %s", w.Code, w.Body.String())
	}
}
