package albums_test

import (
	"net/http"
	"slices"
	"testing"

	"github.com/autobutler-org/quark/internal/albums"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// TestToDoCollection walks the To-Do collection (#978) through the API: made
// once a photo reaches the account by an automatic import and never before,
// holding only that account's imports inside its review window, refusing a
// rename, move, delete or conversion, and letting the account take a photo
// out and change the window.
func TestToDoCollection(t *testing.T) {
	f := newPointerFixture(t, "Backup/a.jpg", "Backup/b.jpg", "Backup/old.jpg", "Mine/hand.jpg", "Theirs/c.jpg")
	other := testkit.CreateUser(t, f.database, "neighbor")
	owner := *f.principal

	toDo := func() *albums.AlbumJSON {
		t.Helper()
		var listed []albums.AlbumJSON
		if code := f.do(http.MethodGet, "/api/v1/albums", "", &listed); code != http.StatusOK {
			t.Fatalf("list albums = %d, want 200", code)
		}
		for i, a := range listed {
			if a.SmartType != nil && *a.SmartType == albums.PresetToDo {
				return &listed[i]
			}
		}
		return nil
	}
	if got := toDo(); got != nil {
		t.Fatalf("an account with no import has a To-Do: %+v", got)
	}

	imported := func(userID int64, p string) {
		t.Helper()
		if err := f.database.Queries.AddPhotoImport(f.ctx, db.AddPhotoImportParams{UserID: userID, RelPath: p}); err != nil {
			t.Fatalf("record %s as imported: %v", p, err)
		}
	}
	for _, p := range []string{"Backup/a.jpg", "Backup/b.jpg", "Backup/old.jpg"} {
		imported(f.owner, p)
	}
	imported(other.ID, "Theirs/c.jpg")
	// The table has no query that backdates an arrival, and only a test needs
	// one: this is the photo that has been waiting longer than the window.
	if _, err := f.database.Db.ExecContext(f.ctx,
		`UPDATE photo_imports SET imported_at = now() - interval '40 days' WHERE rel_path = 'Backup/old.jpg'`); err != nil {
		t.Fatal(err)
	}

	album := toDo()
	if album == nil {
		t.Fatal("no To-Do after a photo was imported")
	}
	if album.Name != "To-Do" || album.Rules == nil || album.Rules.Imported == nil || album.Rules.Imported.Days != albums.DefaultReviewDays {
		t.Fatalf("To-Do = %+v, want a To-Do collection with a %d-day window", album, albums.DefaultReviewDays)
	}
	id := album.ID
	members := func() []string {
		t.Helper()
		got := f.items(id, "?sort=name&order=asc")
		slices.Sort(got)
		return got
	}
	// Not the photo uploaded by hand, not the other account's import, and not
	// the one past the window.
	if got, want := members(), []string{"Backup/a.jpg", "Backup/b.jpg"}; !slices.Equal(got, want) {
		t.Fatalf("members = %v, want %v", got, want)
	}
	if album.ItemCount != 2 {
		t.Errorf("itemCount = %d, want 2", album.ItemCount)
	}
	if again := toDo(); again == nil || again.ID != id {
		t.Errorf("listing again made a second To-Do: %+v", again)
	}

	for _, c := range []struct{ method, path, body string }{
		{http.MethodPatch, "/rename", `{"name":"Inbox"}`},
		{http.MethodPatch, "/move", `{"parentId":null}`},
		{http.MethodPost, "/convert", ""},
		{http.MethodDelete, "", ""},
	} {
		if code := f.do(c.method, albumPath(id)+c.path, c.body, nil); code != http.StatusForbidden {
			t.Errorf("%s %s on To-Do = %d, want 403", c.method, c.path, code)
		}
	}

	// Done with a photo: take it out.
	if code := f.do(http.MethodDelete, albumPath(id)+"/items", photoBody("Backup/a.jpg"), nil); code != http.StatusNoContent {
		t.Fatalf("take a photo out = %d, want 204", code)
	}
	if got, want := members(), []string{"Backup/b.jpg"}; !slices.Equal(got, want) {
		t.Errorf("after taking one out, members = %v, want %v", got, want)
	}

	// A longer window brings back the photo that had aged out.
	var updated albums.AlbumJSON
	if code := f.do(http.MethodPut, albumPath(id)+"/rules", `{"imported":{"days":60}}`, &updated); code != http.StatusOK {
		t.Fatalf("a 60-day window = %d, want 200", code)
	}
	if got, want := members(), []string{"Backup/b.jpg", "Backup/old.jpg"}; !slices.Equal(got, want) {
		t.Errorf("with a 60-day window, members = %v, want %v", got, want)
	}
	if code := f.do(http.MethodPut, albumPath(id)+"/rules", `{"imported":{"days":-1}}`, nil); code != http.StatusBadRequest {
		t.Errorf("a negative window = %d, want 400", code)
	}

	// The other account has its own To-Do, holding only its own import, and
	// cannot reach this one.
	f.principal = &accessutil.Principal{UserID: other.ID, IsAdmin: true}
	theirs := toDo()
	if theirs == nil || theirs.ID == id {
		t.Fatalf("other account's To-Do = %+v, want one of its own", theirs)
	}
	if got := f.items(theirs.ID, ""); !slices.Equal(got, []string{"Theirs/c.jpg"}) {
		t.Errorf("other account's To-Do = %v, want only its own import", got)
	}
	if code := f.do(http.MethodGet, albumPath(id)+"/items", "", nil); code != http.StatusNotFound {
		t.Errorf("reading another account's To-Do = %d, want 404", code)
	}
	f.principal = &owner
}

// TestToDoNameTaken makes the To-Do collection for an account that already
// has an album called To-Do: the album keeps its name, and the collection
// takes the next one.
func TestToDoNameTaken(t *testing.T) {
	f := newPointerFixture(t, "Backup/a.jpg")
	mine := f.album("To-Do", 0)
	made, err := albums.EnsureToDo(f.ctx, f.database.Queries, f.owner)
	if err != nil {
		t.Fatalf("EnsureToDo: %v", err)
	}
	if made.ID == mine || made.Name != "To-Do (2)" || !albums.IsToDo(made) {
		t.Errorf("To-Do = %+v, want a To-Do collection called To-Do (2)", made)
	}
	again, err := albums.EnsureToDo(f.ctx, f.database.Queries, f.owner)
	if err != nil || again.ID != made.ID {
		t.Errorf("EnsureToDo again = %+v, %v, want album %d", again, err, made.ID)
	}
}
