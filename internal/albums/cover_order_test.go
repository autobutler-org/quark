package albums_test

import (
	"context"
	"database/sql"
	"errors"
	"slices"
	"testing"

	"github.com/autobutler-org/quark/internal/albums"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
)

// newAlbumWith returns a database, an account's album holding names in the
// order they were added, and their item ids by name.
func newAlbumWith(t *testing.T, names ...string) (*db.DatabaseSqlc, db.PhotoAlbum, map[string]int64) {
	t.Helper()
	ctx := context.Background()
	database := dbtest.NewDB(t)
	user, err := database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "founder", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	album := create(t, database.Queries, user.ID, "Trips", sql.NullInt64{})
	ids := map[string]int64{}
	for _, name := range names {
		ids[name] = add(t, database.Queries, album.ID, name)
	}
	return database, album, ids
}

func add(t *testing.T, q db.Querier, albumID int64, name string) int64 {
	t.Helper()
	item, err := q.AddPhotoToAlbum(context.Background(), db.AddPhotoToAlbumParams{AlbumID: albumID, DeviceSerial: "dev", RelPath: name})
	if err != nil {
		t.Fatalf("AddPhotoToAlbum(%q): %v", name, err)
	}
	return item.ID
}

func listCustom(t *testing.T, q db.Querier, albumID int64) []string {
	t.Helper()
	result, err := albums.ListItems(context.Background(), albums.ListItemsParams{
		Queries: q, Access: fullAccess(t), AlbumID: albumID, Sort: albums.SortCustom, Order: photos.OrderDesc,
	})
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, item := range result.Items {
		names = append(names, item.RelPath)
	}
	return names
}

func coverOf(t *testing.T, q db.Querier, album db.PhotoAlbum) string {
	t.Helper()
	album, err := q.GetAlbum(context.Background(), db.GetAlbumParams{ID: album.ID, UserID: album.UserID.Int64})
	if err != nil {
		t.Fatal(err)
	}
	_, cover, err := albums.CountItems(context.Background(), albums.CountItemsParams{
		Queries: q, Access: fullAccess(t), AlbumID: album.ID, CoverItemID: album.CoverItemID,
	})
	if err != nil {
		t.Fatal(err)
	}
	if cover == nil {
		return ""
	}
	return cover.RelPath
}

// TestCover: the photo added last is the cover until one is chosen, a chosen
// one is the cover while the album holds it, and taking it out falls back to
// the default (#4194).
func TestCover(t *testing.T) {
	database, album, _ := newAlbumWith(t, "a.jpg", "b.jpg", "c.jpg")
	q := database.Queries
	ctx := context.Background()
	if got := coverOf(t, q, album); got != "c.jpg" {
		t.Fatalf("default cover = %q, want c.jpg", got)
	}

	set := func(name string) error {
		_, err := albums.SetCover(ctx, albums.SetCoverParams{
			Queries: q, Access: fullAccess(t), UserID: album.UserID.Int64, AlbumID: album.ID, DeviceSerial: "dev", RelPath: name,
		})
		return err
	}
	if err := set("a.jpg"); err != nil {
		t.Fatal(err)
	}
	if got := coverOf(t, q, album); got != "a.jpg" {
		t.Fatalf("chosen cover = %q, want a.jpg", got)
	}
	if err := set("elsewhere.jpg"); !errors.Is(err, albums.ErrNotInAlbum) {
		t.Fatalf("a photo not in the album as cover: error = %v, want ErrNotInAlbum", err)
	}
	if _, err := albums.SetCover(ctx, albums.SetCoverParams{
		Queries: q, Access: fullAccess(t), UserID: album.UserID.Int64 + 1, AlbumID: album.ID, DeviceSerial: "dev", RelPath: "a.jpg",
	}); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("another account's album: error = %v, want sql.ErrNoRows", err)
	}

	// A moved cover follows the photo.
	if err := q.MoveAlbumItems(ctx, db.MoveAlbumItemsParams{OldDeviceSerial: "dev", OldRelPath: "a.jpg", NewDeviceSerial: "dev", NewRelPath: "moved.jpg"}); err != nil {
		t.Fatal(err)
	}
	if got := coverOf(t, q, album); got != "moved.jpg" {
		t.Fatalf("cover after a move = %q, want moved.jpg", got)
	}
	// A deleted cover falls back to the default.
	if err := q.DeletePhotoFromAllAlbums(ctx, db.DeletePhotoFromAllAlbumsParams{DeviceSerial: "dev", RelPath: "moved.jpg"}); err != nil {
		t.Fatal(err)
	}
	if got := coverOf(t, q, album); got != "c.jpg" {
		t.Fatalf("cover after the chosen one was deleted = %q, want c.jpg", got)
	}
}

// TestReorder: a custom order sticks, other sorts ignore it, a photo added
// later goes at the end, and an item the request leaves out keeps its place
// (#4194).
func TestReorder(t *testing.T) {
	database, album, ids := newAlbumWith(t, "a.jpg", "b.jpg", "c.jpg", "d.jpg")
	q := database.Queries
	ctx := context.Background()
	if got := listCustom(t, q, album.ID); !slices.Equal(got, []string{"a.jpg", "b.jpg", "c.jpg", "d.jpg"}) {
		t.Fatalf("custom order before any reorder = %v, want the order added", got)
	}

	reorder := func(names ...string) error {
		var itemIDs []int64
		for _, name := range names {
			itemIDs = append(itemIDs, ids[name])
		}
		return albums.Reorder(ctx, albums.ReorderParams{
			Database: database, Access: fullAccess(t), AlbumID: album.ID, ItemIDs: itemIDs,
		})
	}
	if err := reorder("d.jpg", "a.jpg", "b.jpg", "c.jpg"); err != nil {
		t.Fatal(err)
	}
	if got := listCustom(t, q, album.ID); !slices.Equal(got, []string{"d.jpg", "a.jpg", "b.jpg", "c.jpg"}) {
		t.Fatalf("custom order = %v, want d a b c", got)
	}

	named, err := albums.ListItems(ctx, albums.ListItemsParams{
		Queries: q, Access: fullAccess(t), AlbumID: album.ID, Sort: photos.SortName, Order: photos.OrderAsc,
	})
	if err != nil {
		t.Fatal(err)
	}
	if named.Items[0].RelPath != "a.jpg" {
		t.Fatalf("name sort starts with %q, want a.jpg: other sorts ignore the custom order", named.Items[0].RelPath)
	}

	ids["e.jpg"] = add(t, q, album.ID, "e.jpg")
	if got := listCustom(t, q, album.ID); !slices.Equal(got, []string{"d.jpg", "a.jpg", "b.jpg", "c.jpg", "e.jpg"}) {
		t.Fatalf("custom order after an add = %v, want e.jpg at the end", got)
	}

	// Only c and a are named: they swap the places they held, and the rest
	// stay put.
	if err := reorder("c.jpg", "a.jpg"); err != nil {
		t.Fatal(err)
	}
	if got := listCustom(t, q, album.ID); !slices.Equal(got, []string{"d.jpg", "c.jpg", "b.jpg", "a.jpg", "e.jpg"}) {
		t.Fatalf("custom order after a partial reorder = %v, want d c b a e", got)
	}

	if err := reorder("a.jpg", "a.jpg"); !errors.Is(err, albums.ErrNotInAlbum) {
		t.Fatalf("an item named twice: error = %v, want ErrNotInAlbum", err)
	}
	if err := albums.Reorder(ctx, albums.ReorderParams{
		Database: database, Access: fullAccess(t), AlbumID: album.ID, ItemIDs: []int64{9999},
	}); !errors.Is(err, albums.ErrNotInAlbum) {
		t.Fatalf("an item not in the album: error = %v, want ErrNotInAlbum", err)
	}
}
