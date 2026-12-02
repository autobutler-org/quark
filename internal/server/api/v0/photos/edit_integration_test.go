package v0_photos_test

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	v0_photos "github.com/autobutler-org/quark/internal/server/api/v0/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// editedJPEG is a rendered edit: a JPEG that differs from the harness's.
func editedJPEG(t *testing.T) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, 8, 8))
	img.Set(3, 3, color.RGBA{R: 200, A: 255})
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, nil); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func (h photoHarness) fileSHA(t *testing.T, rel string) string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(h.filesDir, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatal(err)
	}
	sum := sha256.Sum256(b)
	return hex.EncodeToString(sum[:])
}

// saveEdit posts a rendered edit and returns the response and the path it
// reports.
func (h photoHarness) saveEdit(rel, mode, destDir string, content []byte) (*httptest.ResponseRecorder, string) {
	q := url.Values{"relPath": {rel}, "mode": {mode}}
	if destDir != "" {
		q.Set("destDir", destDir)
	}
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/api/v0/photos/edit?"+q.Encode(), bytes.NewReader(content))
	req.Header.Set("Content-Type", "application/octet-stream")
	h.engine.ServeHTTP(w, req)
	var body struct {
		RelPath string `json:"relPath"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &body)
	return w, body.RelPath
}

func (h photoHarness) metadata(t *testing.T, rel string) v0_photos.PhotoMetadataJSON {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v0/photos/metadata?relPath="+url.QueryEscape(rel), "")
	var meta v0_photos.PhotoMetadataJSON
	if err := json.Unmarshal(w.Body.Bytes(), &meta); err != nil || w.Code != http.StatusOK {
		t.Fatalf("metadata %s = %d %s: %v", rel, w.Code, w.Body.String(), err)
	}
	return meta
}

// The ticket's acceptance criteria, over HTTP as a non-admin who owns the
// folder: Save shows the edit and Revert restores the original's SHA-256, the
// original downloads meanwhile, and album membership and the favorite survive
// both.
func TestPhotoEdit_SaveThenRevert(t *testing.T) {
	h := newPhotoHarness(t)
	ctx := context.Background()
	const rel = "shared/a.jpg"
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}

	if err := h.database.Queries.AddFavorite(ctx, db.AddFavoriteParams{UserID: h.userID, RelPath: rel}); err != nil {
		t.Fatal(err)
	}
	album, err := h.database.Queries.CreateAlbum(ctx, db.CreateAlbumParams{Name: "Trip", UserID: h.userID})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := h.database.Queries.AddPhotoToAlbum(ctx, db.AddPhotoToAlbumParams{AlbumID: album.ID, RelPath: rel}); err != nil {
		t.Fatal(err)
	}
	kept := func(when string) {
		t.Helper()
		meta := h.metadata(t, rel)
		if !meta.IsFavorite {
			t.Errorf("%s: the photo lost its favorite", when)
		}
		if len(meta.Albums) != 1 || meta.Albums[0].ID != album.ID {
			t.Errorf("%s: albums = %+v, want the one album", when, meta.Albums)
		}
	}

	original := h.fileSHA(t, rel)
	if got := h.metadata(t, rel).OriginalPath; got != "" {
		t.Fatalf("an unedited photo reports an original at %q", got)
	}
	edit := editedJPEG(t)
	w, saved := h.saveEdit(rel, "replace", "", edit)
	if w.Code != http.StatusOK || saved != rel {
		t.Fatalf("save = %d %s, path %q", w.Code, w.Body.String(), saved)
	}
	editSum := sha256.Sum256(edit)
	if h.fileSHA(t, rel) != hex.EncodeToString(editSum[:]) {
		t.Fatal("the photo does not hold the edit after Save")
	}
	kept("after Save")

	// The original is out of sight, and still downloads.
	originalPath := h.metadata(t, rel).OriginalPath
	if want := "shared/" + storageutil.OriginalsDirName + "/a.jpg"; originalPath != want {
		t.Fatalf("originalPath = %q, want %q", originalPath, want)
	}
	if _, total := h.total(t); total != 2 {
		t.Errorf("the library lists %d photos, want the two shared ones and no kept original", total)
	}
	dl := h.do(http.MethodGet, "/api/v0/files/download?filePath="+url.QueryEscape(originalPath), "")
	dlSum := sha256.Sum256(dl.Body.Bytes())
	if dl.Code != http.StatusOK || hex.EncodeToString(dlSum[:]) != original {
		t.Fatalf("download original = %d, and its SHA-256 matches the original: %t", dl.Code, hex.EncodeToString(dlSum[:]) == original)
	}

	if w := h.do(http.MethodPost, "/api/v0/photos/edit/revert", `{"relPath":"`+rel+`"}`); w.Code != http.StatusOK {
		t.Fatalf("revert = %d %s", w.Code, w.Body.String())
	}
	if h.fileSHA(t, rel) != original {
		t.Fatal("the reverted photo's SHA-256 differs from the original's")
	}
	if got := h.metadata(t, rel).OriginalPath; got != "" {
		t.Errorf("a reverted photo still reports an original at %q", got)
	}
	kept("after Revert")
	if w := h.do(http.MethodPost, "/api/v0/photos/edit/revert", `{"relPath":"`+rel+`"}`); w.Code != http.StatusConflict {
		t.Errorf("a second revert = %d, want 409", w.Code)
	}
}

// Save as copy: the original's SHA-256 is unchanged, a new file holds the
// edit, and the copy is in no album.
func TestPhotoEdit_SaveAsCopy(t *testing.T) {
	h := newPhotoHarness(t)
	const rel = "shared/a.jpg"
	h.grant(t, "shared", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}
	original := h.fileSHA(t, rel)
	edit := editedJPEG(t)
	editSum := sha256.Sum256(edit)

	w, copyPath := h.saveEdit(rel, "copy", "", edit)
	if w.Code != http.StatusOK || copyPath != "shared/a (edited).jpg" {
		t.Fatalf("save as copy = %d %s, path %q", w.Code, w.Body.String(), copyPath)
	}
	if _, second := h.saveEdit(rel, "copy", "", edit); second != "shared/a (edited) (1).jpg" {
		t.Errorf("a second copy landed at %q", second)
	}
	if _, picked := h.saveEdit(rel, "copy", "shared/sub", edit); picked != "shared/sub/a (edited).jpg" {
		t.Errorf("a copy to a picked folder landed at %q", picked)
	}
	if h.fileSHA(t, copyPath) != hex.EncodeToString(editSum[:]) {
		t.Error("the copy does not hold the edit")
	}
	if h.fileSHA(t, rel) != original {
		t.Error("Save as copy changed the original's SHA-256")
	}
	meta := h.metadata(t, copyPath)
	if meta.OriginalPath != "" || len(meta.Albums) != 0 || meta.IsFavorite {
		t.Errorf("the copy carries state of its own: %+v", meta)
	}
	if got := h.level(t, copyPath); got != accessutil.Owner.String() {
		t.Errorf("the copy's owner row = %q, want owner", got)
	}
}

func TestPhotoEdit_Refusals(t *testing.T) {
	h := newPhotoHarness(t)
	edit := editedJPEG(t)
	var pngEdit bytes.Buffer
	if err := png.Encode(&pngEdit, image.NewRGBA(image.Rect(0, 0, 4, 4))); err != nil {
		t.Fatal(err)
	}

	// As an admin: what the content and the request can get wrong.
	for _, tc := range []struct {
		name, rel, mode string
		content         []byte
		want            int
	}{
		{"no mode", "shared/a.jpg", "", edit, http.StatusBadRequest},
		{"an unknown mode", "shared/a.jpg", "overwrite", edit, http.StatusBadRequest},
		{"a png over a jpeg", "shared/a.jpg", "replace", pngEdit.Bytes(), http.StatusUnprocessableEntity},
		{"not an image", "shared/a.jpg", "replace", []byte("hello"), http.StatusUnsupportedMediaType},
		{"not an image, as a copy", "shared/a.jpg", "copy", []byte("hello"), http.StatusUnsupportedMediaType},
		{"a missing photo", "shared/gone.jpg", "replace", edit, http.StatusNotFound},
		{"a kept original", "shared/" + storageutil.OriginalsDirName + "/a.jpg", "replace", edit, http.StatusBadRequest},
	} {
		if w, _ := h.saveEdit(tc.rel, tc.mode, "", tc.content); w.Code != tc.want {
			t.Errorf("%s = %d, want %d: %s", tc.name, w.Code, tc.want, w.Body.String())
		}
	}
	if w, p := h.saveEdit("shared/a.jpg", "copy", "", pngEdit.Bytes()); w.Code != http.StatusOK || p != "shared/a (edited).png" {
		t.Errorf("a png copy of a jpeg = %d at %q, want 200 at shared/a (edited).png", w.Code, p)
	}

	// As someone who may only read the folder.
	h.grant(t, "shared", accessutil.Read)
	h.grant(t, "mine", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}
	before := h.fileSHA(t, "shared/a.jpg")
	if w, _ := h.saveEdit("shared/a.jpg", "replace", "", edit); w.Code != http.StatusForbidden {
		t.Errorf("save over a read-only photo = %d, want 403", w.Code)
	}
	if w, _ := h.saveEdit("shared/a.jpg", "copy", "", edit); w.Code != http.StatusForbidden {
		t.Errorf("copy beside a read-only photo = %d, want 403", w.Code)
	}
	if w, p := h.saveEdit("shared/a.jpg", "copy", "mine", edit); w.Code != http.StatusOK || p != "mine/a (edited).jpg" {
		t.Errorf("copy of a read-only photo into my folder = %d at %q", w.Code, p)
	}
	if w, _ := h.saveEdit("private/c.jpg", "replace", "", edit); w.Code != http.StatusNotFound {
		t.Errorf("save over a photo I cannot see = %d, want 404", w.Code)
	}
	if w := h.do(http.MethodPost, "/api/v0/photos/edit/revert", `{"relPath":"shared/a.jpg"}`); w.Code != http.StatusForbidden {
		t.Errorf("revert of a read-only photo = %d, want 403", w.Code)
	}
	if h.fileSHA(t, "shared/a.jpg") != before {
		t.Error("a refused edit changed the photo")
	}
}
