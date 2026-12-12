package photos_test

import (
	"bytes"
	"context"
	"errors"
	"image"
	"image/jpeg"
	"image/png"
	"io"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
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
