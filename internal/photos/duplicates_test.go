package photos_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"reflect"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/favorites"
	"github.com/autobutler-org/quark/internal/photos"
)

type hashRow struct{ serial, path, dhash, content string }

func seedHashes(t *testing.T, q db.Querier, rows []hashRow) {
	t.Helper()
	for _, row := range rows {
		if err := q.UpsertPhotoHash(context.Background(), db.UpsertPhotoHashParams{
			DeviceSerial: row.serial,
			RelPath:      row.path,
			Dhash:        sql.NullString{String: row.dhash, Valid: row.dhash != ""},
			ContentHash:  sql.NullString{String: row.content, Valid: row.content != ""},
		}); err != nil {
			t.Fatal(err)
		}
	}
}

// listGroups flattens the groups to "kind: serial|path, ..." in the order
// they came back, which is itself under test.
func listGroups(t *testing.T, params photos.ListDuplicatesParams) []string {
	t.Helper()
	result, err := photos.ListDuplicates(params)
	if err != nil {
		t.Fatal(err)
	}
	var out []string
	for _, g := range result {
		s := g.Kind + ":"
		for _, p := range g.Photos {
			s += " " + p.DeviceSerial + "|" + p.RelPath
		}
		out = append(out, s)
	}
	return out
}

// TestListDuplicates_EachPhotoOnce: identical files share a dHash, so they used
// to come back twice, once as an exact group and again inside a near group
// (#1666). Each photo is now in one group, exact only when every copy shares a
// content hash, and the order is stable.
func TestListDuplicates_EachPhotoOnce(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	seedHashes(t, database.Queries, []hashRow{
		// Two identical files and a near copy: one near group.
		{"", "z/a.jpg", "00000000000000ff", "h1"},
		{"", "a/a copy.jpg", "00000000000000ff", "h1"},
		{"", "m/a edited.jpg", "00000000000000fe", "h9"},
		// Two identical files alone: one exact group.
		{"USB", "b.jpg", "ffff000000000000", "h2"},
		{"", "b.jpg", "ffff000000000000", "h2"},
		// Identical files with no dHash: an exact group from the content pass.
		{"", "raw/c.cr2", "", "h3"},
		{"", "raw/c copy.cr2", "", "h3"},
		// Nothing like anything else.
		{"", "lonely.jpg", "f0f0f0f0f0f0f0f0", "h4"},
	})

	params := photos.ListDuplicatesParams{
		Ctx: context.Background(), Queries: database.Queries, Threshold: 4, Access: systemAccess(t),
	}
	want := []string{
		"exact: |b.jpg USB|b.jpg",
		"exact: |raw/c copy.cr2 |raw/c.cr2",
		"near: |a/a copy.jpg |m/a edited.jpg |z/a.jpg",
	}
	for i := range 3 {
		if got := listGroups(t, params); !reflect.DeepEqual(got, want) {
			t.Fatalf("run %d: groups = %q, want %q", i, got, want)
		}
	}
}

// TestListDuplicates_LowSignalHashes: a dHash that is nearly all one bit
// says little about its photo, so two of them group only when closer than
// the threshold by the share of signal they have (#3520). At 10, a pair with
// 16 signal bits between them groups at 5 apart and not at 6, whichever bit
// is the common one, and a pair with 32 or more gets the whole threshold.
func TestListDuplicates_LowSignalHashes(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	seedHashes(t, database.Queries, []hashRow{
		// 8 signal bits each, 6 apart.
		{"", "far/a.jpg", "00000000000000ff", "h1"},
		{"", "far/b.jpg", "0000000000000ff8", "h2"},
		// The same pair with every bit flipped.
		{"", "far-ones/a.jpg", "ffffffffffffff00", "h3"},
		{"", "far-ones/b.jpg", "fffffffffffff007", "h4"},
		// 8 and 7 signal bits, 5 apart: 15 of 32 is a threshold of 4.
		{"", "edge/a.jpg", "0000ff0000000000", "h5"},
		{"", "edge/b.jpg", "0003f80000000000", "h6"},
		// 8 signal bits each, 4 apart.
		{"", "close/a.jpg", "00ff000000000000", "h7"},
		{"", "close/b.jpg", "03fc000000000000", "h8"},
		// No signal at all: only an equal hash matches.
		{"", "flat/a.jpg", "0000000000000000", "h9"},
		{"", "flat/b.jpg", "0000000000000000", "h10"},
		{"", "flat/speck.jpg", "0000000100000000", "h11"},
		// 16 signal bits each, 10 apart: the whole threshold.
		{"", "full/a.jpg", "00000000ffff0000", "h12"},
		{"", "full/b.jpg", "00000007fff80000", "h13"},
	})
	params := photos.ListDuplicatesParams{
		Ctx: context.Background(), Queries: database.Queries, Threshold: 10, Access: systemAccess(t),
	}
	want := []string{
		"near: |flat/a.jpg |flat/b.jpg",
		"near: |close/a.jpg |close/b.jpg",
		"near: |full/a.jpg |full/b.jpg",
	}
	if got := listGroups(t, params); !reflect.DeepEqual(got, want) {
		t.Fatalf("groups = %q, want %q", got, want)
	}
}

// TestListDuplicates_Order: exact groups come first, then near groups by their
// largest pairwise dHash distance, lowest first, whatever their paths say. A
// tie falls back to the first photo. The distance is pairwise, not from the
// seed: a/1 is 2 from each of the others, which are 4 apart.
func TestListDuplicates_Order(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	seedHashes(t, database.Queries, []hashRow{
		{"", "a/1.jpg", "0f0f0f0f00000000", "a1"},
		{"", "a/2.jpg", "0f0f0f0f00000003", "a2"},
		{"", "a/3.jpg", "0f0f0f0f0000000c", "a3"},
		{"", "b/1.jpg", "ff00ff0000000000", "b1"},
		{"", "b/2.jpg", "ff00ff0000000001", "b2"},
		{"", "c/1.jpg", "00ff00ff00000000", "c1"},
		{"", "c/2.jpg", "00ff00ff00000001", "c2"},
		{"", "d/1.jpg", "f0f0f0f000000000", "d1"},
		{"", "d/2.jpg", "f0f0f0f000000007", "d2"},
		{"", "z/1.jpg", "f0f0f0f0f0f0f0f0", "z"},
		{"", "z/2.jpg", "f0f0f0f0f0f0f0f0", "z"},
		{"", "raw/1.cr2", "", "r"},
		{"", "raw/2.cr2", "", "r"},
	})

	result, err := photos.ListDuplicates(photos.ListDuplicatesParams{
		Ctx: context.Background(), Queries: database.Queries, Threshold: 4, Access: systemAccess(t),
	})
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, g := range result {
		got = append(got, fmt.Sprintf("%s %d %s", g.Kind, g.MaxDistance, g.Photos[0].RelPath))
	}
	want := []string{
		"exact 0 raw/1.cr2",
		"exact 0 z/1.jpg",
		"near 1 b/1.jpg",
		"near 1 c/1.jpg",
		"near 3 d/1.jpg",
		"near 4 a/1.jpg",
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("groups = %q, want %q", got, want)
	}
	raw, err := json.Marshal(result[len(result)-1])
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(raw), `"maxDistance":4`) {
		t.Errorf("group JSON = %s, want a maxDistance of 4", raw)
	}
}

// TestListDuplicates_LeavesOutWhatIsGone: a trashed photo is not offered, and a
// photo no longer on disk is left out and forgotten, so it does not come back.
func TestListDuplicates_LeavesOutWhatIsGone(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	q := database.Queries
	seedHashes(t, q, []hashRow{
		{"", "a.jpg", "0000000000000000", "h1"},
		{"", "b.jpg", "0000000000000000", "h1"},
		{"", "gone.jpg", "0000000000000000", "h1"},
		{"", ".trash/c.jpg", "0000000000000000", "h1"},
	})
	var asked []string
	params := photos.ListDuplicatesParams{
		Ctx: context.Background(), Queries: q, Threshold: 4, Access: systemAccess(t),
		Exists: func(serial, relPath string) bool {
			asked = append(asked, relPath)
			return relPath != "gone.jpg"
		},
	}

	if got, want := listGroups(t, params), []string{"exact: |a.jpg |b.jpg"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("groups = %q, want %q", got, want)
	}
	rows, err := q.ListNearDuplicates(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	for _, r := range rows {
		if r.RelPath == "gone.jpg" {
			t.Error("the missing photo's hashes are still stored")
		}
	}
	for _, p := range asked {
		if p == ".trash/c.jpg" {
			t.Error("a trashed photo was checked on disk instead of skipped")
		}
	}
}

// TestListDuplicates_MarksTheCallersRows: each copy says whether the caller
// favorited it and which of the caller's own albums hold it, so the delete
// confirmation can say what moves to the copy kept (#4185). The Favorites
// album is the favorite, not an album, and another account's rows are not the
// caller's to see.
func TestListDuplicates_MarksTheCallersRows(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	q := database.Queries
	access := userAccess(t, database, "shared")
	caller := access.Principal().UserID
	other, err := q.CreateUser(ctx, db.CreateUserParams{Username: "carol", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	seedHashes(t, q, []hashRow{
		{"", "shared/a.jpg", "00000000000000ff", "h1"},
		{"", "shared/b.jpg", "00000000000000ff", "h1"},
	})
	if _, err := favorites.ToggleFavorite(ctx, q, caller, "", "shared/b.jpg"); err != nil {
		t.Fatal(err)
	}
	if _, err := favorites.ToggleFavorite(ctx, q, other.ID, "", "shared/a.jpg"); err != nil {
		t.Fatal(err)
	}
	trips, err := q.CreateAlbum(ctx, db.CreateAlbumParams{Name: "Trips", UserID: caller})
	if err != nil {
		t.Fatal(err)
	}
	theirs, err := q.CreateAlbum(ctx, db.CreateAlbumParams{Name: "Theirs", UserID: other.ID})
	if err != nil {
		t.Fatal(err)
	}
	for _, item := range []db.AddPhotoToAlbumParams{
		{AlbumID: trips.ID, RelPath: "shared/b.jpg"},
		{AlbumID: theirs.ID, RelPath: "shared/a.jpg"},
	} {
		if _, err := q.AddPhotoToAlbum(ctx, item); err != nil {
			t.Fatal(err)
		}
	}

	result, err := photos.ListDuplicates(photos.ListDuplicatesParams{
		Ctx: ctx, Queries: q, Threshold: 4, Access: access,
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(result) != 1 {
		t.Fatalf("groups = %+v, want one", result)
	}
	var got []string
	for _, p := range result[0].Photos {
		got = append(got, fmt.Sprintf("%s favorite=%v albums=%v", p.RelPath, p.Favorite, p.AlbumIDs))
	}
	want := []string{
		"shared/a.jpg favorite=false albums=[]",
		fmt.Sprintf("shared/b.jpg favorite=true albums=[%d]", trips.ID),
	}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("photos = %q, want %q", got, want)
	}
}

// TestListDuplicates_SkipsBackups ignores backup runs when storing hashes,
// listing duplicate groups, and matching known content hashes (#4372).
func TestListDuplicates_SkipsBackups(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := dbtest.NewDB(t)
	q := database.Queries

	backupPath := "backups/2026-11-09 06.38/Quark/copy.jpg"
	content, err := photos.StorePhotoHashes(photos.StorePhotoHashesParams{
		Ctx:     ctx,
		Queries: q,
		RelPath: backupPath,
		DHash:   "00000000000000ff",
		Source:  strings.NewReader("image bytes"),
	})
	if err != nil || content != "" {
		t.Fatalf("StorePhotoHashes(backup) = %q, %v; want empty no-op", content, err)
	}

	const h = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
	seedHashes(t, q, []hashRow{
		{"", backupPath, "00000000000000ff", h},
		{"", "a.jpg", "00000000000000ff", h},
		{"", "photos/backups/b.jpg", "00000000000000ff", h},
	})

	var asked []string
	params := photos.ListDuplicatesParams{
		Ctx: ctx, Queries: q, Threshold: 4, Access: systemAccess(t),
		Exists: func(serial, relPath string) bool {
			asked = append(asked, relPath)
			return true
		},
	}
	if got, want := listGroups(t, params), []string{"exact: |a.jpg |photos/backups/b.jpg"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("groups = %q, want %q", got, want)
	}
	for _, p := range asked {
		if p == backupPath {
			t.Errorf("backup copy %q was checked on disk instead of skipped", p)
		}
	}

	found, ok, err := photos.FindByContentHash(photos.FindByContentHashParams{
		Ctx: ctx, Queries: q, Hash: h, Access: systemAccess(t),
	})
	if err != nil || !ok {
		t.Fatalf("FindByContentHash = %+v, %v, %v", found, ok, err)
	}
	if found.RelPath == backupPath {
		t.Errorf("FindByContentHash returned backup copy %q", found.RelPath)
	}
}
