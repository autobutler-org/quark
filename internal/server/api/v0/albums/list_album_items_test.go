package v0_albums_test

import (
	"context"
	"encoding/json"
	"net/http"
	"strconv"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	v0_albums "github.com/autobutler-org/quark/internal/server/api/v0/albums"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/albumutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
)

// TestListAlbumItems_SortByNameAscending verifies GET /albums/:id/items
// accepts sort=name&order=asc and orders the response accordingly (#2509).
func TestListAlbumItems_SortByNameAscending(t *testing.T) {
	store := testkit.NewSystemStorage(t)
	database := dbtest.NewDB(t)
	ctx := context.Background()
	q := database.Queries
	user := testkit.CreateUser(t, database, "bob")
	album, err := albumutil.CreateAlbum(ctx, albumutil.CreateAlbumParams{UserID: user.ID, Queries: q, Name: "Trip"})
	if err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"charlie.jpg", "alpha.jpg", "bravo.jpg"} {
		if _, err := q.AddPhotoToAlbum(ctx, db.AddPhotoToAlbumParams{AlbumID: album.Album.ID, RelPath: name}); err != nil {
			t.Fatal(err)
		}
	}

	deps := deputil.NewDependencies().
		WithStorageService(store.Service).
		WithDatabase(database)
	engine := testkit.NewTestEngine(
		testkit.WithDeps(deps),
		testkit.WithPrincipal(accessutil.Principal{UserID: user.ID, IsAdmin: true}),
		testkit.WithRouter(v0_albums.NewRouter()),
	)

	path := "/api/v0/albums/" + strconv.FormatInt(album.Album.ID, 10) + "/items?sort=name&order=asc"
	w := testkit.DoGet(engine, path)
	if w.Code != http.StatusOK {
		t.Fatalf("GET %s returned %d: %s", path, w.Code, w.Body.String())
	}

	var items []v0_albums.AlbumItemJSON
	if err := json.Unmarshal(w.Body.Bytes(), &items); err != nil {
		t.Fatalf("decode: %v", err)
	}
	want := []string{"alpha.jpg", "bravo.jpg", "charlie.jpg"}
	if len(items) != len(want) {
		t.Fatalf("got %d items, want %d", len(items), len(want))
	}
	for i, name := range want {
		if items[i].RelPath != name {
			t.Fatalf("item[%d] = %q, want %q", i, items[i].RelPath, name)
		}
	}
}
