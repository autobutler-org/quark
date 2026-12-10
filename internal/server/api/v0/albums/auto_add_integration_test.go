package v0_albums_test

import (
	"database/sql"
	"net/http"
	"slices"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	v0_albums "github.com/autobutler-org/quark/internal/server/api/v0/albums"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// TestAutoAdd walks an album that fills itself (#3568) through the API: a
// rule fills it at once and marks what it added, a photo taken out is listed
// as taken out and stays out, and removing the rule keeps the photos. A
// collection cannot carry a rule, and a bad rule is refused.
func TestAutoAdd(t *testing.T) {
	f := newPointerFixture(t, "DCIM/garden/a.jpg", "DCIM/garden/b.jpg", "DCIM/kitchen/c.jpg")
	// The sweep runs as the album's owner, as their account stands.
	if err := f.database.Queries.SetUserPathAccess(f.ctx, db.SetUserPathAccessParams{
		RelPath: "DCIM", UserID: sql.NullInt64{Int64: f.owner, Valid: true}, Level: accessutil.Read.String(),
	}); err != nil {
		t.Fatal(err)
	}
	id := f.album("Garden", 0)
	f.add(id, "DCIM/garden/b.jpg")

	if code := f.do(http.MethodPut, albumPath(id)+"/auto-add", `{}`, nil); code != http.StatusBadRequest {
		t.Errorf("an empty rule = %d, want 400", code)
	}
	var album v0_albums.AlbumJSON
	if code := f.do(http.MethodPut, albumPath(id)+"/auto-add", `{"folders":[{"serial":"","path":"DCIM/garden"}]}`, &album); code != http.StatusOK {
		t.Fatalf("set the rule = %d, want 200", code)
	}
	if album.AutoAdd == nil || len(album.AutoAdd.Folders) != 1 || album.AutoAddPaused || album.ItemCount != 2 {
		t.Fatalf("album = %+v, want the rule shown and two photos", album)
	}
	autoAdded := func() []string {
		t.Helper()
		var list []v0_albums.AlbumItemJSON
		if code := f.do(http.MethodGet, albumPath(id)+"/items", "", &list); code != http.StatusOK {
			t.Fatalf("list = %d", code)
		}
		var out []string
		for _, item := range list {
			if item.AutoAdded {
				out = append(out, item.RelPath)
			}
		}
		return out
	}
	if got := autoAdded(); !slices.Equal(got, []string{"DCIM/garden/a.jpg"}) {
		t.Errorf("auto-added = %v, want only a.jpg; b.jpg was picked by hand", got)
	}

	// Taking it out lists it as taken out, and setting the rule again does
	// not put it back.
	if code := f.do(http.MethodDelete, albumPath(id)+"/items", photoBody("DCIM/garden/a.jpg"), nil); code != http.StatusNoContent {
		t.Fatalf("take a photo out = %d, want 204", code)
	}
	var excluded []v0_albums.AlbumExclusionJSON
	if code := f.do(http.MethodGet, albumPath(id)+"/exclusions", "", &excluded); code != http.StatusOK ||
		len(excluded) != 1 || excluded[0].RelPath != "DCIM/garden/a.jpg" {
		t.Errorf("exclusions = %d %+v, want a.jpg", code, excluded)
	}
	var paused v0_albums.AlbumJSON
	if code := f.do(http.MethodPut, albumPath(id)+"/auto-add", `{"folders":[{"path":"DCIM"}],"paused":true}`, &paused); code != http.StatusOK || !paused.AutoAddPaused {
		t.Fatalf("pause = %d %+v", code, paused)
	}
	if got := f.items(id, ""); !slices.Equal(got, []string{"DCIM/garden/b.jpg"}) {
		t.Errorf("a paused rule changed the album: %v", got)
	}
	if code := f.do(http.MethodPut, albumPath(id)+"/auto-add", `{"folders":[{"path":"DCIM"}]}`, nil); code != http.StatusOK {
		t.Fatal(code)
	}
	if got := autoAdded(); !slices.Equal(got, []string{"DCIM/kitchen/c.jpg"}) {
		t.Errorf("auto-added after widening = %v, want only c.jpg", got)
	}

	// Putting it back lets the rule add it again, at once.
	if code := f.do(http.MethodDelete, albumPath(id)+"/exclusions", photoBody("DCIM/garden/a.jpg"), nil); code != http.StatusNoContent {
		t.Fatal(code)
	}
	if got := autoAdded(); !slices.Equal(got, []string{"DCIM/garden/a.jpg", "DCIM/kitchen/c.jpg"}) {
		t.Errorf("auto-added after putting a.jpg back = %v", got)
	}
	var removed v0_albums.AlbumJSON
	if code := f.do(http.MethodDelete, albumPath(id)+"/auto-add", "", &removed); code != http.StatusOK || removed.AutoAdd != nil || removed.AutoAddPaused {
		t.Fatalf("remove the rule = %d %+v", code, removed)
	}
	if removed.ItemCount != 3 {
		t.Errorf("after removing the rule, itemCount = %d, want 3", removed.ItemCount)
	}
	if code := f.do(http.MethodGet, albumPath(id)+"/exclusions", "", nil); code != http.StatusNotFound {
		t.Errorf("exclusions of an album without a rule = %d, want 404", code)
	}

	var screenshots v0_albums.AlbumJSON
	if code := f.do(http.MethodPost, "/api/v0/albums", `{"preset":"screenshots"}`, &screenshots); code != http.StatusCreated {
		t.Fatal(code)
	}
	if code := f.do(http.MethodPut, albumPath(screenshots.ID)+"/auto-add", `{"from":"2024-01-01"}`, nil); code != http.StatusNotFound {
		t.Errorf("a rule on a collection = %d, want 404", code)
	}
}

// TestAutoAdd_ManualReAddClearsExclusion checks that adding an excluded photo
// back by hand removes its exclusion and that POST /albums/{id}/items reports
// AutoAdded accurately.
func TestAutoAdd_ManualReAddClearsExclusion(t *testing.T) {
	f := newPointerFixture(t, "DCIM/garden/a.jpg", "DCIM/garden/b.jpg")
	if err := f.database.Queries.SetUserPathAccess(f.ctx, db.SetUserPathAccessParams{
		RelPath: "DCIM", UserID: sql.NullInt64{Int64: f.owner, Valid: true}, Level: accessutil.Read.String(),
	}); err != nil {
		t.Fatal(err)
	}
	id := f.album("Garden", 0)
	if code := f.do(http.MethodPut, albumPath(id)+"/auto-add", `{"folders":[{"serial":"","path":"DCIM/garden"}]}`, nil); code != http.StatusOK {
		t.Fatalf("set rule = %d, want 200", code)
	}

	// Re-adding a photo already put in by the rule reports autoAdded: true.
	var existing v0_albums.AlbumItemJSON
	if code := f.do(http.MethodPost, albumPath(id)+"/items", photoBody("DCIM/garden/b.jpg"), &existing); code != http.StatusOK {
		t.Fatalf("re-add auto-added item = %d, want 200", code)
	}
	if !existing.AutoAdded {
		t.Errorf("re-adding auto-added item: AutoAdded = false, want true")
	}

	// Remove a.jpg (creating an exclusion), then add it back by hand.
	if code := f.do(http.MethodDelete, albumPath(id)+"/items", photoBody("DCIM/garden/a.jpg"), nil); code != http.StatusNoContent {
		t.Fatalf("remove = %d, want 204", code)
	}
	var excluded []v0_albums.AlbumExclusionJSON
	if code := f.do(http.MethodGet, albumPath(id)+"/exclusions", "", &excluded); code != http.StatusOK || len(excluded) != 1 {
		t.Fatalf("exclusions after remove = %d %+v, want 1 entry", code, excluded)
	}

	var added v0_albums.AlbumItemJSON
	if code := f.do(http.MethodPost, albumPath(id)+"/items", photoBody("DCIM/garden/a.jpg"), &added); code != http.StatusCreated {
		t.Fatalf("manual re-add = %d, want 201", code)
	}
	if added.AutoAdded {
		t.Errorf("manual re-add: AutoAdded = true, want false")
	}
	if code := f.do(http.MethodGet, albumPath(id)+"/exclusions", "", &excluded); code != http.StatusOK || len(excluded) != 0 {
		t.Errorf("exclusions after manual re-add = %d %+v, want empty", code, excluded)
	}
}

// TestAutoAdd_RemoveWithLeadingSlash checks that DELETE and POST /albums/{id}/items
// canonicalize relPath so a leading slash still removes the stored item and
// matches exclusions.
func TestAutoAdd_RemoveWithLeadingSlash(t *testing.T) {
	f := newPointerFixture(t, "DCIM/garden/a.jpg")
	if err := f.database.Queries.SetUserPathAccess(f.ctx, db.SetUserPathAccessParams{
		RelPath: "DCIM", UserID: sql.NullInt64{Int64: f.owner, Valid: true}, Level: accessutil.Read.String(),
	}); err != nil {
		t.Fatal(err)
	}
	id := f.album("Garden", 0)
	if code := f.do(http.MethodPut, albumPath(id)+"/auto-add", `{"folders":[{"serial":"","path":"DCIM/garden"}]}`, nil); code != http.StatusOK {
		t.Fatalf("set rule = %d, want 200", code)
	}

	if code := f.do(http.MethodDelete, albumPath(id)+"/items", photoBody("/DCIM/garden/a.jpg"), nil); code != http.StatusNoContent {
		t.Fatalf("remove with leading slash = %d, want 204", code)
	}
	if got := f.items(id, ""); len(got) != 0 {
		t.Errorf("items after removing /DCIM/garden/a.jpg = %v, want empty", got)
	}
	var excluded []v0_albums.AlbumExclusionJSON
	if code := f.do(http.MethodGet, albumPath(id)+"/exclusions", "", &excluded); code != http.StatusOK ||
		len(excluded) != 1 || excluded[0].RelPath != "DCIM/garden/a.jpg" {
		t.Errorf("exclusions = %d %+v, want DCIM/garden/a.jpg", code, excluded)
	}

	var added v0_albums.AlbumItemJSON
	if code := f.do(http.MethodPost, albumPath(id)+"/items", photoBody("/DCIM/garden/a.jpg"), &added); code != http.StatusCreated {
		t.Fatalf("add with leading slash = %d, want 201", code)
	}
	if added.RelPath != "DCIM/garden/a.jpg" {
		t.Errorf("added.RelPath = %q, want DCIM/garden/a.jpg", added.RelPath)
	}
	if code := f.do(http.MethodGet, albumPath(id)+"/exclusions", "", &excluded); code != http.StatusOK || len(excluded) != 0 {
		t.Errorf("exclusions after re-add with leading slash = %d %+v, want empty", code, excluded)
	}
}

// TestAutoAdd_Tags sets a rule of tags alone (#4568): it fills the album with
// the photos the owner tagged, at once, and shows the tags it was given.
func TestAutoAdd_Tags(t *testing.T) {
	f := newPointerFixture(t, "DCIM/a.jpg", "DCIM/b.jpg")
	if err := f.database.Queries.SetUserPathAccess(f.ctx, db.SetUserPathAccessParams{
		RelPath: "DCIM", UserID: sql.NullInt64{Int64: f.owner, Valid: true}, Level: accessutil.Read.String(),
	}); err != nil {
		t.Fatal(err)
	}
	tag, err := f.database.Queries.CreatePhotoTag(f.ctx, db.CreatePhotoTagParams{UserID: f.owner, Name: "Garden", NameKey: "garden"})
	if err != nil {
		t.Fatal(err)
	}
	if err := f.database.Queries.AddPhotoTagItem(f.ctx, db.AddPhotoTagItemParams{TagID: tag.ID, RelPath: "DCIM/a.jpg"}); err != nil {
		t.Fatal(err)
	}
	id := f.album("Garden", 0)

	if code := f.do(http.MethodPut, albumPath(id)+"/auto-add", `{"tags":["  "]}`, nil); code != http.StatusBadRequest {
		t.Errorf("a blank tag = %d, want 400", code)
	}
	var album v0_albums.AlbumJSON
	if code := f.do(http.MethodPut, albumPath(id)+"/auto-add", `{"tags":["garden"]}`, &album); code != http.StatusOK {
		t.Fatalf("set the rule = %d, want 200", code)
	}
	if album.AutoAdd == nil || !slices.Equal(album.AutoAdd.Tags, []string{"garden"}) {
		t.Fatalf("album = %+v, want the tag rule shown", album)
	}
	if got := f.items(id, ""); !slices.Equal(got, []string{"DCIM/a.jpg"}) {
		t.Errorf("items = %v, want only the tagged a.jpg", got)
	}
}
