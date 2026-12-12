package thumbnails_test

import (
	"bytes"
	"context"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"os"
	"path/filepath"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
)

// solidJPEG is a w×h JPEG of one color.
func solidJPEG(t *testing.T, w, h int, c color.Color) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			img.Set(x, y, c)
		}
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, &jpeg.Options{Quality: 95}); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// centerIsRed decodes a served JPEG and reports whether its middle pixel is
// red rather than the still's white.
func centerIsRed(t *testing.T, body []byte) bool {
	t.Helper()
	img, err := jpeg.Decode(bytes.NewReader(body))
	if err != nil {
		t.Fatalf("not a JPEG: %v", err)
	}
	b := img.Bounds()
	r, g, _, _ := img.At(b.Min.X+b.Dx()/2, b.Min.Y+b.Dy()/2).RGBA()
	return r > 0xc000 && g < 0x4000
}

// TestGetThumbnail_KeyFrame: a Live Photo given a key photo shows that frame
// in every size, the preview included, and its version names the choice, so
// a thumbnail cached as immutable before the choice is revalidated (#4159).
func TestGetThumbnail_KeyFrame(t *testing.T) {
	engine, dir, database := newThumbnailEngine(t, true)
	path := filepath.Join(dir, "IMG_1.jpg")
	if err := os.WriteFile(path, solidJPEG(t, 64, 48, color.White), 0o644); err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	mtime := info.ModTime().Unix()
	url := func(size, v string) string {
		return fmt.Sprintf("/api/v0/thumbnails/IMG_1.jpg?size=%s&v=%s", size, v)
	}
	still := fmt.Sprintf("%d.0", mtime)

	w := get(engine, url("sm", still))
	if w.Code != 200 || centerIsRed(t, w.Body.Bytes()) {
		t.Fatalf("before a key photo: %d, want the white still", w.Code)
	}

	owner, err := database.Queries.CreateUser(context.Background(), db.CreateUserParams{Username: "owner", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	saved, err := photos.SaveKeyFrame(photos.SaveKeyFrameParams{
		Ctx: context.Background(), DB: database.Db, UserID: owner.ID, RelPath: "IMG_1.jpg",
		OffsetMs: 800, Shared: true, Image: bytes.NewReader(solidJPEG(t, 64, 48, color.RGBA{R: 255, A: 255})),
	})
	if err != nil {
		t.Fatal(err)
	}
	keyed := photos.Version(info.ModTime(), 0, saved.Version)

	for _, size := range []string{"sm", "lg", "preview"} {
		w := get(engine, url(size, keyed))
		if w.Code != 200 {
			t.Fatalf("%s: %d %s", size, w.Code, w.Body.String())
		}
		if !centerIsRed(t, w.Body.Bytes()) {
			t.Errorf("%s: shows the still, want the key photo", size)
		}
		if got := w.Header().Get("Cache-Control"); got != photos.Immutable {
			t.Errorf("%s with the key photo's version: Cache-Control = %q, want immutable", size, got)
		}
	}
	if got := get(engine, url("sm", still)).Header().Get("Cache-Control"); got != "no-cache" {
		t.Errorf("the still's version after a key photo: Cache-Control = %q, want no-cache", got)
	}

	// Reset to original puts the still back.
	if err := photos.ResetKeyFrame(photos.ResetKeyFrameParams{
		Ctx: context.Background(), DB: database.Db, UserID: owner.ID, RelPath: "IMG_1.jpg", Shared: true,
	}); err != nil {
		t.Fatal(err)
	}
	w = get(engine, url("sm", still))
	if centerIsRed(t, w.Body.Bytes()) {
		t.Error("after a reset: shows the key photo, want the still")
	}
	if got := w.Header().Get("Cache-Control"); got != photos.Immutable {
		t.Errorf("the still's version after a reset: Cache-Control = %q, want immutable", got)
	}
}
