package photos_test

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"image"
	"image/jpeg"
	"image/png"
	"io"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

const keyFramePhoto = "camera/IMG_0001.HEIC"

// keyFrameJPEG is a frame as a client sends it.
func keyFrameJPEG(t *testing.T, w, h int) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, image.NewRGBA(image.Rect(0, 0, w, h)), nil); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// keyFrameUsers makes an owner, who can write the photo, and a viewer, who
// can only read it.
func keyFrameUsers(t *testing.T, database *db.DatabaseSqlc) (owner, viewer int64) {
	t.Helper()
	ids := make([]int64, 2)
	for i, name := range []string{"owner", "viewer"} {
		u, err := database.Queries.CreateUser(context.Background(), db.CreateUserParams{Username: name, PasswordHash: "h", RecoveryPhraseHash: "r"})
		if err != nil {
			t.Fatal(err)
		}
		ids[i] = u.ID
	}
	return ids[0], ids[1]
}

func saveKeyFrame(t *testing.T, database *db.DatabaseSqlc, user int64, offsetMs int64, shared bool) photos.KeyFrame {
	t.Helper()
	got, err := photos.SaveKeyFrame(photos.SaveKeyFrameParams{
		Ctx: context.Background(), DB: database.Db, UserID: user, Serial: "", RelPath: keyFramePhoto,
		OffsetMs: offsetMs, Shared: shared, Image: bytes.NewReader(keyFrameJPEG(t, 64, 48)),
	})
	if err != nil {
		t.Fatalf("SaveKeyFrame: %v", err)
	}
	return got
}

// seenKeyFrame is the key photo user sees, and whether there is one.
type seenKeyFrameResult struct {
	Found    bool
	KeyFrame photos.KeyFrame
}

func seenKeyFrame(t *testing.T, database *db.DatabaseSqlc, user int64) seenKeyFrameResult {
	t.Helper()
	got, found, err := photos.GetKeyFrame(photos.GetKeyFrameParams{
		Ctx: context.Background(), Queries: database.Queries, UserID: user, Serial: "", RelPath: keyFramePhoto,
	})
	if err != nil {
		t.Fatalf("GetKeyFrame: %v", err)
	}
	return seenKeyFrameResult{Found: found, KeyFrame: got}
}

func resetKeyFrame(t *testing.T, database *db.DatabaseSqlc, user int64, shared bool) {
	t.Helper()
	if err := photos.ResetKeyFrame(photos.ResetKeyFrameParams{
		Ctx: context.Background(), DB: database.Db, UserID: user, Serial: "", RelPath: keyFramePhoto, Shared: shared,
	}); err != nil {
		t.Fatalf("ResetKeyFrame: %v", err)
	}
}

// The owner's choice is what everyone sees, until a viewer picks one of
// their own; a viewer's choice is never seen by anyone else (#4159).
func TestKeyFrame_SharedAndOwnChoices(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	owner, viewer := keyFrameUsers(t, database)

	if seenKeyFrame(t, database, viewer).Found {
		t.Fatal("a photo nobody chose a frame for shows a key photo")
	}

	saved := saveKeyFrame(t, database, owner, 1200, true)
	if !saved.Shared || !saved.Mine || saved.OffsetMs != 1200 || !saved.HasImage || saved.Version == "" {
		t.Fatalf("saved = %+v", saved)
	}
	got := seenKeyFrame(t, database, viewer)
	if !got.Found || got.KeyFrame.OffsetMs != 1200 || got.KeyFrame.Mine {
		t.Fatalf("viewer sees %+v, want the owner's frame at 1200", got)
	}

	saveKeyFrame(t, database, viewer, 400, false)
	if got := seenKeyFrame(t, database, viewer); got.KeyFrame.OffsetMs != 400 || !got.KeyFrame.Mine {
		t.Errorf("viewer sees %+v, want their own frame at 400", got)
	}
	if got := seenKeyFrame(t, database, owner); got.KeyFrame.OffsetMs != 1200 {
		t.Errorf("owner sees %+v, want their own frame at 1200", got)
	}

	// A new shared choice changes the version, so thumbnail URLs move.
	again := saveKeyFrame(t, database, owner, 1500, true)
	if again.Version == saved.Version {
		t.Error("a new choice kept the old version")
	}
}

// Reset to original by a writer puts everyone who has no choice of their own
// back on the camera's still; a viewer's reset keeps the still for them even
// while the shared frame stands.
func TestKeyFrame_Reset(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	owner, viewer := keyFrameUsers(t, database)

	saveKeyFrame(t, database, owner, 1200, true)
	resetKeyFrame(t, database, viewer, false)
	if seenKeyFrame(t, database, viewer).Found {
		t.Error("the viewer reset to the still and still sees the shared frame")
	}
	if !seenKeyFrame(t, database, owner).Found {
		t.Error("the viewer's reset dropped the owner's frame")
	}

	// The viewer chose the still; picking a frame again replaces that.
	saveKeyFrame(t, database, viewer, 300, false)
	if got := seenKeyFrame(t, database, viewer); got.KeyFrame.OffsetMs != 300 {
		t.Errorf("viewer sees %+v, want 300", got)
	}
	resetKeyFrame(t, database, viewer, false)

	resetKeyFrame(t, database, owner, true)
	if seenKeyFrame(t, database, owner).Found {
		t.Error("the owner reset and still sees a frame")
	}

	// With no shared frame left, a viewer's reset leaves no row behind.
	other := saveKeyFrame(t, database, viewer, 100, false)
	resetKeyFrame(t, database, viewer, false)
	if seenKeyFrame(t, database, viewer).Found {
		t.Errorf("viewer still sees %+v after a reset", other)
	}
}

// The frame a thumbnail is cut from comes back as it was sent.
func TestKeyFrame_OpenImage(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	owner, _ := keyFrameUsers(t, database)
	saved := saveKeyFrame(t, database, owner, 0, true)
	opened, err := photos.OpenKeyFrameImage(context.Background(), database.Queries, saved.ID)
	if err != nil {
		t.Fatal(err)
	}
	data, err := io.ReadAll(opened)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(data, keyFrameJPEG(t, 64, 48)) {
		t.Error("the stored frame is not the one sent")
	}
}

func TestKeyFrame_RefusesWhatIsNotAFrame(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	owner, _ := keyFrameUsers(t, database)
	var pngBuf bytes.Buffer
	if err := png.Encode(&pngBuf, image.NewRGBA(image.Rect(0, 0, 8, 8))); err != nil {
		t.Fatal(err)
	}
	cases := map[string]struct {
		offset int64
		image  io.Reader
	}{
		"a negative offset": {-1, bytes.NewReader(keyFrameJPEG(t, 8, 8))},
		"no image":          {0, nil},
		"not an image":      {0, strings.NewReader("not a jpeg")},
		"a PNG":             {0, &pngBuf},
		"too wide":          {0, bytes.NewReader(keyFrameJPEG(t, photos.MaxKeyFrameEdge+1, 8))},
		"too large":         {0, io.MultiReader(bytes.NewReader(keyFrameJPEG(t, 8, 8)), bytes.NewReader(make([]byte, photos.MaxKeyFrameBytes)))},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			_, err := photos.SaveKeyFrame(photos.SaveKeyFrameParams{
				Ctx: context.Background(), DB: database.Db, UserID: owner, RelPath: keyFramePhoto,
				OffsetMs: tc.offset, Shared: true, Image: tc.image,
			})
			if !errors.Is(err, photos.ErrInvalidKeyFrame) {
				t.Errorf("err = %v, want ErrInvalidKeyFrame", err)
			}
		})
	}
	if seenKeyFrame(t, database, owner).Found {
		t.Error("a refused frame was saved")
	}
}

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
	req := httptest.NewRequest(http.MethodPut, "/api/v1/photos/key-frame?relPath="+rel+"&offsetMs="+offsetMs, &body)
	req.Header.Set("Content-Type", mw.FormDataContentType())
	h.engine.ServeHTTP(w, req)
	return w
}

// keyFrameOf is the key photo GET /photos/metadata reports for rel, nil for
// the camera's still.
func (h photoHarness) keyFrameOf(t *testing.T, rel string) map[string]any {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v1/photos/metadata?relPath="+rel, "")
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
	lw := h.do(http.MethodGet, "/api/v1/photos?includeVideos=true", "")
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
	if w := h.do(http.MethodDelete, "/api/v1/photos/key-frame?relPath="+live, ""); w.Code != http.StatusOK {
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
	if w := h.do(http.MethodDelete, "/api/v1/photos/key-frame?relPath="+live, ""); w.Code != http.StatusOK {
		t.Fatalf("owner reset = %d %s", w.Code, w.Body.String())
	}
	if got := h.keyFrameOf(t, live); got != nil {
		t.Errorf("owner sees %v after a reset", got)
	}
}
