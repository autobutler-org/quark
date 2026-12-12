package photos_test

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"image"
	"image/jpeg"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// putKeyFrame sends a rendered frame of the Live Photo at rel as its key
// photo, at offsetMs into its clip.
func (h photoHarness) putKeyFrame(t *testing.T, rel, offsetMs string, frame []byte) *httptest.ResponseRecorder {
	t.Helper()
	var body bytes.Buffer
	mw := multipart.NewWriter(&body)
	part, err := mw.CreateFormFile("frame", "frame.jpg")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := part.Write(frame); err != nil {
		t.Fatal(err)
	}
	if err := mw.Close(); err != nil {
		t.Fatal(err)
	}
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPut, "/api/v0/photos/key-frame?relPath="+rel+"&offsetMs="+offsetMs, &body)
	req.Header.Set("Content-Type", mw.FormDataContentType())
	h.engine.ServeHTTP(w, req)
	return w
}

// keyFrameOf is the key photo GET /photos/metadata reports for rel, nil for
// the camera's still.
func (h photoHarness) keyFrameOf(t *testing.T, rel string) map[string]any {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v0/photos/metadata?relPath="+rel, "")
	if w.Code != http.StatusOK {
		t.Fatalf("metadata = %d %s", w.Code, w.Body.String())
	}
	var meta struct {
		KeyFrame map[string]any `json:"keyFrame"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &meta); err != nil {
		t.Fatal(err)
	}
	return meta.KeyFrame
}

func frameJPEG(t *testing.T) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, image.NewRGBA(image.Rect(0, 0, 48, 36)), nil); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// TestKeyFrame_Routes: a writer's key photo is everyone's, a reader picks
// one for themselves and can keep the camera's still, and the listing names
// the caller's key photo for the thumbnail version (#4159).
func TestKeyFrame_Routes(t *testing.T) {
	h := newPhotoHarness(t)
	const live = "shared/IMG_0001.JPG"
	h.writeJPEG(t, live)
	if err := os.WriteFile(filepath.Join(h.filesDir, "shared", "IMG_0001.MOV"), []byte("clip"), 0o644); err != nil {
		t.Fatal(err)
	}
	reader, err := h.database.Queries.CreateUser(context.Background(), db.CreateUserParams{
		Username: "ann", PasswordHash: "h", RecoveryPhraseHash: "r",
	})
	if err != nil {
		t.Fatal(err)
	}
	asOwner := func() { *h.principal = accessutil.Principal{UserID: h.userID, IsAdmin: true} }
	asReader := func() { *h.principal = accessutil.Principal{UserID: reader.ID} }

	asOwner()
	if got := h.keyFrameOf(t, live); got != nil {
		t.Fatalf("keyFrame before any choice = %v", got)
	}
	if w := h.putKeyFrame(t, live, "-5", frameJPEG(t)); w.Code != http.StatusBadRequest {
		t.Errorf("negative offset = %d, want 400", w.Code)
	}
	if w := h.putKeyFrame(t, live, "900", []byte("not a jpeg")); w.Code != http.StatusBadRequest {
		t.Errorf("not a JPEG = %d, want 400", w.Code)
	}
	w := h.putKeyFrame(t, live, "900", frameJPEG(t))
	if w.Code != http.StatusOK {
		t.Fatalf("save = %d %s", w.Code, w.Body.String())
	}
	var saved map[string]any
	if err := json.Unmarshal(w.Body.Bytes(), &saved); err != nil {
		t.Fatal(err)
	}
	if saved["offsetMs"] != 900.0 || saved["shared"] != true || saved["mine"] != true {
		t.Errorf("saved = %v, want the owner's shared frame at 900", saved)
	}

	// The listing names the key photo, for the thumbnail version.
	lw := h.do(http.MethodGet, "/api/v0/photos?includeVideos=true", "")
	var page photos.PaginatedPhotosResponse
	if err := json.Unmarshal(lw.Body.Bytes(), &page); err != nil {
		t.Fatalf("list = %d %s", lw.Code, lw.Body.String())
	}
	found := false
	for _, p := range page.Photos {
		if p.RelPath == live {
			found = true
			if p.KeyFrameVersion != saved["version"] {
				t.Errorf("listed keyFrameVersion = %q, want %v", p.KeyFrameVersion, saved["version"])
			}
		} else if p.KeyFrameVersion != "" {
			t.Errorf("%s lists a key photo it does not have", p.RelPath)
		}
	}
	if !found {
		t.Fatalf("the Live Photo is not listed: %s", lw.Body.String())
	}

	// A reader sees the owner's frame, and cannot reach a photo it may not read.
	asReader()
	if w := h.putKeyFrame(t, live, "100", frameJPEG(t)); w.Code != http.StatusNotFound {
		t.Errorf("save without access = %d, want 404", w.Code)
	}
	if err := h.database.Queries.SetUserPathAccess(context.Background(), db.SetUserPathAccessParams{
		RelPath: "shared",
		UserID:  sql.NullInt64{Int64: reader.ID, Valid: true},
		Level:   accessutil.Read.String(),
	}); err != nil {
		t.Fatal(err)
	}
	if got := h.keyFrameOf(t, live); got["offsetMs"] != 900.0 || got["mine"] != false {
		t.Errorf("reader sees %v, want the owner's frame", got)
	}

	// The reader's own pick is theirs alone.
	if w := h.putKeyFrame(t, live, "300", frameJPEG(t)); w.Code != http.StatusOK {
		t.Fatalf("reader save = %d %s", w.Code, w.Body.String())
	}
	if got := h.keyFrameOf(t, live); got["offsetMs"] != 300.0 || got["shared"] != false {
		t.Errorf("reader sees %v, want their own frame at 300", got)
	}
	// Reset to original keeps the still for the reader alone.
	if w := h.do(http.MethodDelete, "/api/v0/photos/key-frame?relPath="+live, ""); w.Code != http.StatusOK {
		t.Fatalf("reader reset = %d %s", w.Code, w.Body.String())
	}
	if got := h.keyFrameOf(t, live); got != nil {
		t.Errorf("reader sees %v after a reset, want the still", got)
	}
	asOwner()
	if got := h.keyFrameOf(t, live); got["offsetMs"] != 900.0 {
		t.Errorf("owner sees %v after the reader's reset, want their frame", got)
	}

	// The owner's reset is everyone's.
	if w := h.do(http.MethodDelete, "/api/v0/photos/key-frame?relPath="+live, ""); w.Code != http.StatusOK {
		t.Fatalf("owner reset = %d %s", w.Code, w.Body.String())
	}
	if got := h.keyFrameOf(t, live); got != nil {
		t.Errorf("owner sees %v after a reset", got)
	}
}
