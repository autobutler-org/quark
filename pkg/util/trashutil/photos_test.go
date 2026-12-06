package trashutil_test

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/trashutil"
)

// TestListPhotosFindsImagesInTrashedFolders: Recently deleted is the trash's
// images (#4180). A trashed photo is listed under its own trash name, a
// trashed folder's photos under the folder's, with the path inside it and
// where each goes back to, and a document in either is left out.
func TestListPhotosFindsImagesInTrashedFolders(t *testing.T) {
	f := newFixture(t)
	for _, p := range []string{"beach.jpg", "trip/a.png", "trip/day2/b.HEIC", "trip/notes.txt"} {
		full := filepath.Join(f.usbDir, p)
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte("x"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := trashutil.Trash(trashutil.TrashParams{
		Device: f.device("A"), Paths: []string{"beach.jpg", "trip", "docs/a.txt"},
	}); err != nil {
		t.Fatal(err)
	}
	listed, err := trashutil.List(trashutil.ListParams{Device: f.device("A")})
	if err != nil {
		t.Fatal(err)
	}

	result, err := trashutil.ListPhotos(trashutil.ListPhotosParams{Device: f.device("A"), Items: listed.Items})
	if err != nil {
		t.Fatal(err)
	}
	got := map[string]trashutil.TrashPhoto{}
	for _, photo := range result.Photos {
		got[photo.OriginalPath] = photo
	}
	if len(got) != 3 {
		t.Fatalf("listed %+v, want beach.jpg, trip/a.png and trip/day2/b.HEIC", result.Photos)
	}
	beach, inside := got["beach.jpg"], got["trip/day2/b.HEIC"]
	if beach.Path != "" || beach.Name != "beach.jpg" || beach.TrashName == "" {
		t.Errorf("beach.jpg = %+v, want the trashed item itself", beach)
	}
	if inside.Path != "day2/b.HEIC" || inside.Name != "b.HEIC" || inside.TrashName != got["trip/a.png"].TrashName {
		t.Errorf("trip/day2/b.HEIC = %+v, want a path inside the trashed folder", inside)
	}
	if inside.ExpiresAt.IsZero() || inside.TrashedAt.IsZero() {
		t.Errorf("trip/day2/b.HEIC = %+v, want the folder's trash and expiry dates", inside)
	}
}
