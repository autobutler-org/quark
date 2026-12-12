package albums_test

import (
	"database/sql"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/albums"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// albumTagFixture is bob, who reads shared/ only, with an ordinary album
// holding every photo and a collection of every JPEG, his own tags and
// favorites on photos inside and outside shared/, and alice's tag beside his.
type albumTagFixture struct {
	*pointerFixture
	album, collection    int64
	summer, garden, hers int64
}

func newAlbumTagFixture(t *testing.T) albumTagFixture {
	t.Helper()
	files := []string{"shared/a.jpg", "shared/sub/b.jpg", "private/c.jpg", "shared/d.jpg", "shared/e.jpg"}
	f := albumTagFixture{pointerFixture: newPointerFixture(t, files...)}
	q := f.database.Queries
	user := func(name string) int64 {
		t.Helper()
		created, err := q.CreateUser(f.ctx, db.CreateUserParams{Username: name, PasswordHash: "h", RecoveryPhraseHash: "r"})
		if err != nil {
			t.Fatal(err)
		}
		return created.ID
	}
	bob, alice := user("bob"), user("alice")
	if err := q.SetUserPathAccess(f.ctx, db.SetUserPathAccessParams{
		RelPath: "shared", UserID: sql.NullInt64{Int64: bob, Valid: true}, Level: accessutil.Read.String(),
	}); err != nil {
		t.Fatal(err)
	}
	created, err := albums.CreateAlbum(f.ctx, albums.CreateAlbumParams{UserID: bob, Queries: q, Name: "trip"})
	if err != nil {
		t.Fatal(err)
	}
	f.album = created.Album.ID
	for _, p := range files {
		if _, err := q.AddPhotoToAlbum(f.ctx, db.AddPhotoToAlbumParams{AlbumID: f.album, RelPath: p}); err != nil {
			t.Fatal(err)
		}
	}
	tag := func(userID int64, name string, paths ...string) int64 {
		t.Helper()
		created, err := q.CreatePhotoTag(f.ctx, db.CreatePhotoTagParams{UserID: userID, Name: name, NameKey: strings.ToLower(name)})
		if err != nil {
			t.Fatal(err)
		}
		for _, p := range paths {
			if err := q.AddPhotoTagItem(f.ctx, db.AddPhotoTagItemParams{TagID: created.ID, RelPath: p}); err != nil {
				t.Fatal(err)
			}
		}
		return created.ID
	}
	// private/c.jpg carries bob's tag and is his favorite, but he cannot read it.
	f.summer = tag(bob, "Summer", "shared/a.jpg", "shared/sub/b.jpg", "private/c.jpg", "shared/d.jpg")
	f.garden = tag(bob, "Garden", "shared/a.jpg", "shared/sub/b.jpg")
	f.hers = tag(alice, "Hers", "shared/a.jpg", "shared/e.jpg")
	for _, fav := range []db.AddFavoriteParams{
		{UserID: bob, RelPath: "shared/sub/b.jpg"},
		{UserID: bob, RelPath: "private/c.jpg"},
		{UserID: alice, RelPath: "shared/e.jpg"},
	} {
		if err := q.AddFavorite(f.ctx, fav); err != nil {
			t.Fatal(err)
		}
	}
	*f.principal = accessutil.Principal{UserID: bob}
	var collection albums.AlbumJSON
	if code := f.do(http.MethodPost, "/api/v0/albums", `{"name":"Jpegs","rules":{"fileTypes":["jpg"]}}`, &collection); code != http.StatusCreated {
		t.Fatalf("create collection = %d, want 201", code)
	}
	f.collection = collection.ID
	return f
}

func albumTagQuery(ids ...int64) string {
	parts := make([]string, 0, len(ids))
	for _, id := range ids {
		parts = append(parts, "tag="+strconv.FormatInt(id, 10))
	}
	return strings.Join(parts, "&")
}

// TestListAlbumItems_TagAndFavoriteFilters: on an ordinary album and on a
// collection, each filter keeps only the caller's own matches among the items
// they can read, under every sort and order, in the order the unfiltered
// listing has them (#4551).
func TestListAlbumItems_TagAndFavoriteFilters(t *testing.T) {
	f := newAlbumTagFixture(t)
	cases := []struct {
		name   string
		filter string
		want   []string
	}{
		{"tag", albumTagQuery(f.summer), []string{"shared/a.jpg", "shared/sub/b.jpg", "shared/d.jpg"}},
		{"two tags", albumTagQuery(f.summer, f.garden), []string{"shared/a.jpg", "shared/sub/b.jpg"}},
		{"favorite", "favorite=true", []string{"shared/sub/b.jpg"}},
		{"q and a tag", "q=D.JPG&" + albumTagQuery(f.summer), []string{"shared/d.jpg"}},
		{"q alone", "q=E.JPG", []string{"shared/e.jpg"}},
		// q matches the caller's own tags as well as names (#4176); another
		// account's tag never matches.
		{"q matching an own tag", "q=gard", []string{"shared/a.jpg", "shared/sub/b.jpg"}},
		{"q matching another account's tag", "q=hers", []string{}},
		{"tag and favorite", albumTagQuery(f.garden) + "&favorite=true", []string{"shared/sub/b.jpg"}},
	}
	for _, album := range []int64{f.album, f.collection} {
		for _, sort := range []string{"added", "taken", "name"} {
			for _, order := range []string{"asc", "desc"} {
				base := "?sort=" + sort + "&order=" + order
				all := f.items(album, base)
				if len(all) != 4 {
					t.Fatalf("album %d unfiltered = %v, want the 4 readable photos", album, all)
				}
				for _, tc := range cases {
					got := f.items(album, base+"&"+tc.filter)
					want := slices.DeleteFunc(slices.Clone(all), func(p string) bool { return !slices.Contains(tc.want, p) })
					if !slices.Equal(got, want) {
						t.Errorf("album %d, %s under %s: got %v, want %v", album, tc.name, base, got, want)
					}
				}
			}
		}
	}
}

// TestListAlbumItems_TagFilterRefusals: a tag id that is not the caller's, or
// not an id at all, is a 404 on both kinds of album.
func TestListAlbumItems_TagFilterRefusals(t *testing.T) {
	f := newAlbumTagFixture(t)
	for _, album := range []int64{f.album, f.collection} {
		for _, query := range []string{albumTagQuery(f.hers), albumTagQuery(f.summer, f.hers), albumTagQuery(999999), "tag=abc"} {
			if code := f.do(http.MethodGet, albumPath(album)+"/items?"+query, "", nil); code != http.StatusNotFound {
				t.Errorf("album %d items?%s = %d, want 404", album, query, code)
			}
		}
	}
}
