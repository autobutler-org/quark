package v0_albums_test

import (
	"net/http"
	"slices"
	"strconv"
	"testing"

	v0_albums "github.com/autobutler-org/quark/internal/server/api/v0/albums"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
)

// TestCollections walks a rule-based collection (#3570) through the API:
// started from a preset, listed and counted from the library, refusing
// photos put in by hand, taking one out and putting it back, new rules, and
// converted into an ordinary album. No file is copied, moved or deleted.
func TestCollections(t *testing.T) {
	files := []string{"DCIM/Screenshots/a.png", "Pictures/Screenshot_1.png", "DCIM/Camera/c.jpg", "Scans/r.jpg"}
	f := newPointerFixture(t, files...)

	var screenshots v0_albums.AlbumJSON
	if code := f.do(http.MethodPost, "/api/v0/albums", `{"preset":"screenshots"}`, &screenshots); code != http.StatusCreated {
		t.Fatalf("start the Screenshots preset = %d, want 201", code)
	}
	if screenshots.Name != "Screenshots" || screenshots.Rules == nil || screenshots.SmartType == nil || *screenshots.SmartType != "screenshots" {
		t.Fatalf("preset = %+v, want a Screenshots collection showing its rules", screenshots)
	}
	if screenshots.ItemCount != 2 {
		t.Errorf("itemCount = %d, want 2", screenshots.ItemCount)
	}
	var again v0_albums.AlbumJSON
	if code := f.do(http.MethodPost, "/api/v0/albums", `{"preset":"screenshots"}`, &again); code != http.StatusOK || again.ID != screenshots.ID {
		t.Errorf("starting it again = %d (album %d), want 200 and album %d", code, again.ID, screenshots.ID)
	}
	id := screenshots.ID
	members := func() []string {
		t.Helper()
		got := f.items(id, "?sort=name&order=asc")
		slices.Sort(got)
		return got
	}
	if got, want := members(), []string{"DCIM/Screenshots/a.png", "Pictures/Screenshot_1.png"}; !slices.Equal(got, want) {
		t.Fatalf("members = %v, want %v", got, want)
	}
	if got := f.counts()[id]; got != 2 {
		t.Errorf("album list counts %d, want 2", got)
	}

	// Its rules choose what it holds: no photo and no sub-album by hand.
	if code := f.do(http.MethodPost, albumPath(id)+"/items", photoBody("DCIM/Camera/c.jpg"), nil); code != http.StatusForbidden {
		t.Errorf("adding a photo by hand = %d, want 403", code)
	}
	if code := f.do(http.MethodPost, "/api/v0/albums", `{"name":"Inner","parentId":`+strconv.FormatInt(id, 10)+`}`, nil); code != http.StatusForbidden {
		t.Errorf("a sub-album = %d, want 403", code)
	}
	var ordinary v0_albums.AlbumJSON
	if code := f.do(http.MethodPost, "/api/v0/albums", `{"name":"Trips"}`, &ordinary); code != http.StatusCreated {
		t.Fatalf("create ordinary album = %d, want 201", code)
	}
	if code := f.do(http.MethodPatch, albumPath(ordinary.ID)+"/move", `{"parentId":`+strconv.FormatInt(id, 10)+`}`, nil); code != http.StatusForbidden {
		t.Errorf("moving an album under a collection = %d, want 403", code)
	}
	// It is the account's own to rename.
	if code := f.do(http.MethodPatch, albumPath(id)+"/rename", `{"name":"Screens"}`, nil); code != http.StatusOK {
		t.Errorf("rename = %d, want 200", code)
	}

	// Take one out, see it listed as taken out, and put it back.
	if code := f.do(http.MethodDelete, albumPath(id)+"/items", photoBody("Pictures/Screenshot_1.png"), nil); code != http.StatusNoContent {
		t.Fatalf("take a photo out = %d, want 204", code)
	}
	if got, want := members(), []string{"DCIM/Screenshots/a.png"}; !slices.Equal(got, want) {
		t.Errorf("after taking one out, members = %v, want %v", got, want)
	}
	var excluded []v0_albums.AlbumExclusionJSON
	if code := f.do(http.MethodGet, albumPath(id)+"/exclusions", "", &excluded); code != http.StatusOK ||
		len(excluded) != 1 || excluded[0].RelPath != "Pictures/Screenshot_1.png" {
		t.Errorf("exclusions = %d %+v, want the one taken out", code, excluded)
	}
	if code := f.do(http.MethodDelete, albumPath(id)+"/exclusions", photoBody("Pictures/Screenshot_1.png"), nil); code != http.StatusNoContent {
		t.Errorf("put it back = %d, want 204", code)
	}
	if got := members(); len(got) != 2 {
		t.Errorf("after putting it back, members = %v, want both", got)
	}

	// New rules.
	if code := f.do(http.MethodPut, albumPath(id)+"/rules", `{}`, nil); code != http.StatusBadRequest {
		t.Errorf("rules with no rule = %d, want 400", code)
	}
	var updated v0_albums.AlbumJSON
	if code := f.do(http.MethodPut, albumPath(id)+"/rules", `{"fileTypes":["jpg"]}`, &updated); code != http.StatusOK {
		t.Fatalf("new rules = %d, want 200", code)
	}
	if updated.ItemCount != 2 || !slices.Equal(updated.Rules.FileTypes, []string{"jpg"}) {
		t.Errorf("after new rules: %+v, want the two JPEGs", updated)
	}

	// Convert: the members are pinned, and it is an ordinary album.
	var converted v0_albums.AlbumJSON
	if code := f.do(http.MethodPost, albumPath(id)+"/convert", "", &converted); code != http.StatusOK {
		t.Fatalf("convert = %d, want 200", code)
	}
	if converted.Rules != nil || converted.SmartType != nil || converted.ItemCount != 2 {
		t.Errorf("converted = %+v, want an ordinary album of 2", converted)
	}
	if got, want := members(), []string{"DCIM/Camera/c.jpg", "Scans/r.jpg"}; !slices.Equal(got, want) {
		t.Errorf("pinned = %v, want %v", got, want)
	}
	f.write("Later/new.jpg", "new")
	if got := members(); len(got) != 2 {
		t.Errorf("a JPEG added after converting joined the album: %v", got)
	}
	f.add(id, "DCIM/Screenshots/a.png")
	for _, path := range []string{"/rules", "/exclusions", "/convert"} {
		method := map[string]string{"/rules": http.MethodPut, "/exclusions": http.MethodGet, "/convert": http.MethodPost}[path]
		if code := f.do(method, albumPath(id)+path, `{"favorites":true}`, nil); code != http.StatusNotFound {
			t.Errorf("%s %s on an ordinary album = %d, want 404", method, path, code)
		}
	}

	for _, p := range files {
		if f.read(p) != p {
			t.Errorf("%s changed", p)
		}
	}
}

// TestCreateCollection_Refusals covers what a new collection's request can
// get wrong.
func TestCreateCollection_Refusals(t *testing.T) {
	f := newPointerFixture(t)
	for body, want := range map[string]int{
		`{"preset":"faces"}`:                                                   http.StatusBadRequest,
		`{"name":"Empty","rules":{}}`:                                          http.StatusBadRequest,
		`{"rules":{"favorites":true}}`:                                         http.StatusBadRequest,
		`{"name":"a/b","rules":{"favorites":true}}`:                            http.StatusBadRequest,
		`{"name":"Favorites","rules":{"favorites":true}}`:                      http.StatusConflict,
		`{"name":"Starred","rules":{"favorites":true}}`:                        http.StatusCreated,
		`{"name":"Old","rules":{"dates":{"field":"taken","to":"2000-01-01"}}}`: http.StatusCreated,
	} {
		if code := f.do(http.MethodPost, "/api/v0/albums", body, nil); code != want {
			t.Errorf("POST %s = %d, want %d", body, code, want)
		}
	}
}

// TestListAlbumExclusions_HidesPrivateAndArchived ensures GET
// /albums/{id}/exclusions does not leak private or archived photo paths.
func TestListAlbumExclusions_HidesPrivateAndArchived(t *testing.T) {
	f := newPointerFixture(t,
		"DCIM/Screenshots/visible.png",
		"DCIM/Screenshots/secret.png",
		"DCIM/Screenshots/archived.png",
	)
	var screenshots v0_albums.AlbumJSON
	if code := f.do(http.MethodPost, "/api/v0/albums", `{"preset":"screenshots"}`, &screenshots); code != http.StatusCreated {
		t.Fatalf("start Screenshots preset = %d, want 201", code)
	}
	for _, p := range []string{
		"DCIM/Screenshots/visible.png",
		"DCIM/Screenshots/secret.png",
		"DCIM/Screenshots/archived.png",
	} {
		if code := f.do(http.MethodDelete, albumPath(screenshots.ID)+"/items", photoBody(p), nil); code != http.StatusNoContent {
			t.Fatalf("exclude %s = %d, want 204", p, code)
		}
	}
	if _, err := visibilityutil.MarkPhotos(visibilityutil.MarkPhotosParams{
		Ctx: f.ctx, Queries: f.database.Queries, UserID: f.owner,
		State: visibilityutil.StatePrivate, Marked: true,
		Photos: []visibilityutil.Photo{{RelPath: "DCIM/Screenshots/secret.png"}},
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := visibilityutil.MarkPhotos(visibilityutil.MarkPhotosParams{
		Ctx: f.ctx, Queries: f.database.Queries, UserID: f.owner,
		State: visibilityutil.StateArchived, Marked: true,
		Photos: []visibilityutil.Photo{{RelPath: "DCIM/Screenshots/archived.png"}},
	}); err != nil {
		t.Fatal(err)
	}

	var excluded []v0_albums.AlbumExclusionJSON
	if code := f.do(http.MethodGet, albumPath(screenshots.ID)+"/exclusions", "", &excluded); code != http.StatusOK {
		t.Fatalf("GET exclusions = %d, want 200", code)
	}
	if len(excluded) != 1 || excluded[0].RelPath != "DCIM/Screenshots/visible.png" {
		t.Errorf("exclusions = %+v, want only DCIM/Screenshots/visible.png", excluded)
	}
}
