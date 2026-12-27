package albums_test

import (
	"context"
	"database/sql"
	"errors"
	"net/http"
	"reflect"
	"strconv"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/albums"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// cover reads the album's cover path from the album list, "" for none.
func (f *pointerFixture) cover(album int64) string {
	f.t.Helper()
	var albums []albums.AlbumJSON
	if code := f.do(http.MethodGet, "/api/v1/albums", "", &albums); code != http.StatusOK {
		f.t.Fatalf("list albums = %d, want 200", code)
	}
	for _, a := range albums {
		if a.ID == album {
			if a.Cover == nil {
				return ""
			}
			return a.Cover.RelPath
		}
	}
	f.t.Fatalf("album %d is not listed", album)
	return ""
}

// TestAlbumCover: an album's cover is the photo added last until one is
// chosen, the chosen one everywhere the album is shown after, the same photo
// when it moves, and the default again when it is deleted (#4194).
func TestAlbumCover(t *testing.T) {
	f := newPointerFixture(t, "a.jpg", "b.jpg", "c.jpg", "outside.jpg")
	album := f.album("trip", 0)
	for _, p := range []string{"a.jpg", "b.jpg", "c.jpg"} {
		f.add(album, p)
	}
	if got := f.cover(album); got != "c.jpg" {
		t.Fatalf("default cover = %q, want c.jpg, the photo added last", got)
	}

	var chosen albums.AlbumJSON
	if code := f.do(http.MethodPut, albumPath(album)+"/cover", photoBody("a.jpg"), &chosen); code != http.StatusOK {
		t.Fatalf("choose a cover = %d, want 200", code)
	}
	if chosen.Cover == nil || chosen.Cover.RelPath != "a.jpg" {
		t.Fatalf("the album answered = %+v, want cover a.jpg", chosen.Cover)
	}
	if got := f.cover(album); got != "a.jpg" {
		t.Fatalf("listed cover = %q, want a.jpg", got)
	}
	var one albums.AlbumJSON
	f.do(http.MethodGet, albumPath(album), "", &one)
	if one.Cover == nil || one.Cover.RelPath != "a.jpg" {
		t.Fatalf("GET album cover = %+v, want a.jpg", one.Cover)
	}

	if code := f.do(http.MethodPut, albumPath(album)+"/cover", photoBody("outside.jpg"), nil); code != http.StatusBadRequest {
		t.Errorf("a photo the album does not hold as cover = %d, want 400", code)
	}
	if code := f.do(http.MethodPut, albumPath(9999)+"/cover", photoBody("a.jpg"), nil); code != http.StatusNotFound {
		t.Errorf("a missing album = %d, want 404", code)
	}
	other := testkit.CreateUser(t, f.database, "other")
	saved := *f.principal
	*f.principal = accessutil.Principal{UserID: other.ID}
	if code := f.do(http.MethodPut, albumPath(album)+"/cover", photoBody("a.jpg"), nil); code != http.StatusNotFound {
		t.Errorf("another account's album = %d, want 404", code)
	}
	*f.principal = saved
	// handlers.go checks loadAlbum before calling SetCover, so call SetCover directly to keep its wrong-user branch covered.
	if _, err := albums.SetCover(context.Background(), albums.SetCoverParams{
		Queries: f.database.Queries, Access: fullAccess(t), UserID: other.ID, AlbumID: album, DeviceSerial: "", RelPath: "a.jpg",
	}); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("SetCover on another account's album: error = %v, want sql.ErrNoRows", err)
	}
	favorites := f.favorite("a.jpg")
	if code := f.do(http.MethodPut, albumPath(favorites)+"/cover", photoBody("a.jpg"), nil); code != http.StatusForbidden {
		t.Errorf("a cover for Favorites = %d, want 403", code)
	}

	f.move("a.jpg", "moved.jpg")
	if got := f.cover(album); got != "moved.jpg" {
		t.Errorf("cover after the photo moved = %q, want moved.jpg", got)
	}
	f.deleteFiles("moved.jpg")
	if got := f.cover(album); got != "c.jpg" {
		t.Errorf("cover after the photo was deleted = %q, want c.jpg", got)
	}
}

// TestAlbumCustomOrder: a photo dragged to the front stays there, another
// sort ignores the order and switching back restores it, and a photo added
// later goes at the end (#4194).
func TestAlbumCustomOrder(t *testing.T) {
	f := newPointerFixture(t, "a.jpg", "b.jpg", "c.jpg", "d.jpg")
	album := f.album("trip", 0)
	for _, p := range []string{"a.jpg", "b.jpg", "c.jpg"} {
		f.add(album, p)
	}
	var listed []albums.AlbumItemJSON
	if code := f.do(http.MethodGet, albumPath(album)+"/items?sort=custom", "", &listed); code != http.StatusOK {
		t.Fatalf("list in custom order = %d, want 200", code)
	}
	ids := map[string]int64{}
	for _, item := range listed {
		ids[item.RelPath] = item.ID
	}
	order := func(paths ...string) string {
		parts := make([]string, len(paths))
		for i, p := range paths {
			parts[i] = strconv.FormatInt(ids[p], 10)
		}
		return `{"itemIds":[` + strings.Join(parts, ",") + `]}`
	}

	if code := f.do(http.MethodPut, albumPath(album)+"/order", order("c.jpg", "a.jpg", "b.jpg"), nil); code != http.StatusNoContent {
		t.Fatalf("reorder = %d, want 204", code)
	}
	if got, want := f.items(album, "?sort=custom"), []string{"c.jpg", "a.jpg", "b.jpg"}; !reflect.DeepEqual(got, want) {
		t.Errorf("custom order = %v, want %v", got, want)
	}
	if got, want := f.items(album, "?sort=name&order=asc"), []string{"a.jpg", "b.jpg", "c.jpg"}; !reflect.DeepEqual(got, want) {
		t.Errorf("by name = %v, want %v: another sort ignores the custom order", got, want)
	}
	if got := f.items(album, "?sort=custom"); got[0] != "c.jpg" {
		t.Errorf("back in custom order = %v, want c.jpg first", got)
	}

	f.add(album, "d.jpg")
	if got, want := f.items(album, "?sort=custom"), []string{"c.jpg", "a.jpg", "b.jpg", "d.jpg"}; !reflect.DeepEqual(got, want) {
		t.Errorf("after an add = %v, want %v", got, want)
	}

	if code := f.do(http.MethodPut, albumPath(album)+"/order", `{"itemIds":[9999]}`, nil); code != http.StatusBadRequest {
		t.Errorf("an item not in the album = %d, want 400", code)
	}
	// Only b and c are named: they trade places and the rest stay put.
	if code := f.do(http.MethodPut, albumPath(album)+"/order", order("b.jpg", "c.jpg"), nil); code != http.StatusNoContent {
		t.Fatalf("partial reorder = %d, want 204", code)
	}
	if got, want := f.items(album, "?sort=custom"), []string{"b.jpg", "a.jpg", "c.jpg", "d.jpg"}; !reflect.DeepEqual(got, want) {
		t.Errorf("after a partial reorder = %v, want %v", got, want)
	}
	if code := f.do(http.MethodPut, albumPath(album)+"/order", order("a.jpg", "a.jpg"), nil); code != http.StatusBadRequest {
		t.Errorf("an item named twice = %d, want 400", code)
	}
	if code := f.do(http.MethodPut, albumPath(album)+"/order", `{}`, nil); code != http.StatusBadRequest {
		t.Errorf("no item ids = %d, want 400", code)
	}
	favorites := f.favorite("a.jpg")
	if code := f.do(http.MethodPut, albumPath(favorites)+"/order", order("a.jpg"), nil); code != http.StatusForbidden {
		t.Errorf("reordering Favorites = %d, want 403", code)
	}
}
