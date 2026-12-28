package db_test

import (
	"context"
	"database/sql"
	"errors"
	"reflect"
	"sort"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
)

func TestDeleteAlbum_CascadesItems(t *testing.T) {
	t.Parallel()
	q := dbtest.NewDB(t).Queries
	ctx := context.Background()

	user, err := q.CreateUser(ctx, db.CreateUserParams{
		Username: "founder", PasswordHash: "h", RecoveryPhraseHash: "r",
	})
	if err != nil {
		t.Fatalf("CreateUser: %v", err)
	}
	album, err := q.CreateAlbum(ctx, db.CreateAlbumParams{UserID: user.ID, Name: "Cascade"})
	if err != nil {
		t.Fatalf("CreateAlbum: %v", err)
	}
	for _, relPath := range []string{"a.jpg", "b.jpg"} {
		if _, err := q.AddPhotoToAlbum(ctx, db.AddPhotoToAlbumParams{AlbumID: album.ID, RelPath: relPath}); err != nil {
			t.Fatalf("AddPhotoToAlbum(%q): %v", relPath, err)
		}
	}

	if err := q.DeleteAlbum(ctx, db.DeleteAlbumParams{ID: album.ID, UserID: user.ID}); err != nil {
		t.Fatalf("DeleteAlbum: %v", err)
	}
	items, err := q.ListAlbumItems(ctx, album.ID)
	if err != nil {
		t.Fatalf("ListAlbumItems: %v", err)
	}
	if len(items) != 0 {
		t.Errorf("expected 0 items after cascade delete, got %d", len(items))
	}
}

// jobNames lists the names of the jobs returned, sorted.
func jobNames(jobs []db.Job) []string {
	names := []string{}
	for _, job := range jobs {
		names = append(names, job.Name)
	}
	sort.Strings(names)
	return names
}

// ListJobs and ListUserJobs filter by an IN-list sqlc expands at call time.
// Preparing them proves nothing about what the expansion binds: a parameter
// beside the slice can end up bound to one of the kinds (sqlc-dev/sqlc#2452),
// and an empty slice takes a different path (sqlc-dev/sqlc#3327). So this
// runs them, with a kind that is a prefix of another to catch a filter that
// matches by anything looser than equality.
func TestListJobsFiltersByKindAndUser(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	q := dbtest.NewDB(t).Queries
	users := map[string]sql.NullInt64{}
	for _, name := range []string{"ann", "bob"} {
		user, err := q.CreateUser(ctx, db.CreateUserParams{Username: name, PasswordHash: "h", RecoveryPhraseHash: "r"})
		if err != nil {
			t.Fatal(err)
		}
		users[name] = sql.NullInt64{Int64: user.ID, Valid: true}
		for _, kind := range []string{"scan", "scan.deep", "backup"} {
			if _, err := q.CreateJob(ctx, db.CreateJobParams{Kind: kind, Name: name + ":" + kind, UserID: users[name]}); err != nil {
				t.Fatal(err)
			}
		}
	}

	for _, tc := range []struct {
		user  string
		kinds []string
		want  []string
	}{
		{"ann", []string{"scan", "backup"}, []string{"ann:backup", "ann:scan"}},
		{"bob", []string{"scan", "backup"}, []string{"bob:backup", "bob:scan"}},
		{"ann", []string{"scan"}, []string{"ann:scan"}},
		{"ann", []string{"scan.deep", "scan", "backup"}, []string{"ann:backup", "ann:scan", "ann:scan.deep"}},
		{"ann", []string{"sca", "nope"}, []string{}},
		{"ann", []string{}, []string{}},
		{"ann", nil, []string{}},
	} {
		jobs, err := q.ListUserJobs(ctx, db.ListUserJobsParams{UserID: users[tc.user], Kinds: db.MarshalStringList(tc.kinds)})
		if err != nil {
			t.Fatalf("ListUserJobs(%s, %q): %v", tc.user, tc.kinds, err)
		}
		if got := jobNames(jobs); !reflect.DeepEqual(got, tc.want) {
			t.Errorf("ListUserJobs(%s, %q) = %v, want %v", tc.user, tc.kinds, got, tc.want)
		}
	}

	for _, tc := range []struct {
		kinds []string
		want  []string
	}{
		{[]string{"scan", "backup"}, []string{"ann:backup", "ann:scan", "bob:backup", "bob:scan"}},
		{[]string{"scan"}, []string{"ann:scan", "bob:scan"}},
		{[]string{}, []string{}},
	} {
		jobs, err := q.ListJobs(ctx, db.MarshalStringList(tc.kinds))
		if err != nil {
			t.Fatalf("ListJobs(%q): %v", tc.kinds, err)
		}
		if got := jobNames(jobs); !reflect.DeepEqual(got, tc.want) {
			t.Errorf("ListJobs(%q) = %v, want %v", tc.kinds, got, tc.want)
		}
	}
}

func TestMusicLibrarySchema(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	ctx := context.Background()
	conn := database.Db

	for _, index := range []string{
		"idx_music_tracks_album",
		"idx_music_tracks_artist",
		"idx_music_tracks_genre",
		"idx_music_tracks_search_vector",
	} {
		var n int
		if err := conn.QueryRow(
			`SELECT COUNT(*) FROM pg_indexes WHERE schemaname = current_schema() AND indexname = $1`, index,
		).Scan(&n); err != nil {
			t.Fatal(err)
		}
		if n != 1 {
			t.Errorf("index %s missing", index)
		}
	}

	if _, err := conn.ExecContext(ctx, `INSERT INTO music_tracks (serial, rel_path, size, mtime, scanner_version) VALUES ('', 'bare.mp3', 1, 2, 3)`); err != nil {
		t.Fatal(err)
	}
	var title, cover string
	var exact int64
	var trackNo sql.NullInt64
	if err := conn.QueryRowContext(ctx, `SELECT title, duration_exact, track_no, cover_source FROM music_tracks WHERE rel_path = 'bare.mp3'`).Scan(&title, &exact, &trackNo, &cover); err != nil {
		t.Fatal(err)
	}
	if title != "" || cover != "" || exact != 1 || trackNo.Valid {
		t.Fatalf("defaults: title %q cover %q exact %d track %v", title, cover, exact, trackNo)
	}
	if _, err := conn.ExecContext(ctx, `INSERT INTO music_tracks (serial, rel_path, size, mtime, scanner_version) VALUES ('', 'bare.mp3', 1, 2, 3)`); err == nil {
		t.Fatal("a second row for the same file was accepted")
	}
}

func TestMusicTrackSearchFollowsWrites(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	ctx := context.Background()
	q := database.Queries

	put := func(rel, title, artist string) {
		t.Helper()
		_, err := q.UpsertMusicTrack(ctx, db.UpsertMusicTrackParams{
			Serial: "", RelPath: rel, Size: 1, Mtime: 1, ScannerVersion: 1,
			Title: title, Artist: artist, AlbumArtist: artist, Album: "Blue", AlbumKey: "key",
			DurationExact: 1,
		})
		if err != nil {
			t.Fatal(err)
		}
	}
	match := func(query string) []string {
		t.Helper()
		hits, err := db.SearchMusicTracks(ctx, database.Db, db.SearchMusicParams{Query: query, Limit: 20})
		if err != nil {
			t.Fatal(err)
		}
		got := make([]string, 0, len(hits))
		for _, h := range hits {
			got = append(got, h.Track.RelPath)
		}
		return got
	}

	put("music/a.flac", "Café", "Nina")
	if got, want := match("cafe"), []string{"music/a.flac"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("search cafe = %v, want %v", got, want)
	}
	if got, want := match("artist : nina"), []string{"music/a.flac"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("search artist = %v, want %v", got, want)
	}
	if got := match("artist : sam"); len(got) != 0 {
		t.Fatalf("search sam = %v, want none", got)
	}

	put("music/a.flac", "Café", "Sam")
	if got := match("nina"); len(got) != 0 {
		t.Fatalf("after the artist change search nina = %v", got)
	}
	if got, want := match("sam"), []string{"music/a.flac"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("after the artist change search sam = %v, want %v", got, want)
	}

	if err := q.MoveMusicTracks(ctx, db.MoveMusicTracksParams{OldRelPath: "music/a.flac", NewRelPath: "moved/a.flac"}); err != nil {
		t.Fatal(err)
	}
	if got, want := match("cafe"), []string{"moved/a.flac"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("after the move search cafe = %v, want %v", got, want)
	}

	if err := q.DeleteMusicTracksUnder(ctx, db.DeleteMusicTracksUnderParams{RelPath: "moved/a.flac"}); err != nil {
		t.Fatal(err)
	}
	if got := match("cafe"); len(got) != 0 {
		t.Fatalf("after the delete search cafe = %v", got)
	}
	if _, err := q.GetMusicTrackScanState(ctx, db.GetMusicTrackScanStateParams{RelPath: "moved/a.flac"}); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("deleted track still has a scan state: %v", err)
	}
}

// TestSQLStampsMilliseconds checks that rows stamped by SQL keep
// millisecond-or-better UTC timestamps so two rows written within one second
// sort in write order (#3170).
func TestSQLStampsMilliseconds(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	ctx := context.Background()

	stamps := make([]time.Time, 0, 2)
	for _, serial := range []string{"first", "second"} {
		if err := database.Queries.UpsertDeviceName(ctx, db.UpsertDeviceNameParams{DeviceSerial: serial, DisplayName: "disk"}); err != nil {
			t.Fatalf("UpsertDeviceName(%s): %v", serial, err)
		}
		var stamp time.Time
		if err := database.Db.QueryRow(`SELECT updated_at FROM device_names WHERE device_serial = $1`, serial).Scan(&stamp); err != nil {
			t.Fatalf("read %s: %v", serial, err)
		}
		if stamp.Location() != time.UTC {
			t.Errorf("%s stamped in %v, want UTC", serial, stamp.Location())
		}
		stamps = append(stamps, stamp)
		time.Sleep(2 * time.Millisecond)
	}
	if !stamps[0].Before(stamps[1]) {
		t.Errorf("first row stamped %v, not before the second's %v", stamps[0], stamps[1])
	}
}

// TestVaultQueriesStayInsideTheAccount checks every per-account vault query
// (#3458) finds, changes and deletes only the rows of the user_id it is given,
// and that a vault key is set up once and then only re-wrapped.
func TestVaultQueriesStayInsideTheAccount(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	q := database.Queries
	ctx := context.Background()
	var alice, bob int64
	for name, id := range map[string]*int64{"alice": &alice, "bob": &bob} {
		if err := database.Db.QueryRow(`INSERT INTO users (username, password_hash, recovery_phrase_hash) VALUES ($1, '', '') RETURNING id`, name).Scan(id); err != nil {
			t.Fatal(err)
		}
	}

	key := db.CreateVaultKeyParams{UserID: alice, WrappedByPassword: []byte("pw"), SaltPw: []byte("salt"), KdfParams: "{}"}
	if _, err := q.CreateVaultKey(ctx, key); err != nil {
		t.Fatal(err)
	}
	if _, err := q.CreateVaultKey(ctx, key); !sqlutil.IsUniqueConstraintErr(err) {
		t.Fatalf("second CreateVaultKey = %v, want a unique violation", err)
	}
	if _, err := q.GetVaultKey(ctx, bob); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("bob's GetVaultKey = %v, want no rows", err)
	}
	rewrap := db.UpdateVaultKeyParams{
		UserID: bob, WrappedByPassword: []byte("pw2"), SaltPw: []byte("salt"),
		WrappedByPhrase: []byte("rp"), SaltRp: []byte("salt"), KdfParams: "{}",
	}
	if n, err := q.UpdateVaultKey(ctx, rewrap); err != nil || n != 0 {
		t.Fatalf("UpdateVaultKey for an account with no vault = %d, %v", n, err)
	}
	rewrap.UserID = alice
	if n, err := q.UpdateVaultKey(ctx, rewrap); err != nil || n != 1 {
		t.Fatalf("UpdateVaultKey = %d, %v", n, err)
	}
	got, err := q.GetVaultKey(ctx, alice)
	if err != nil || string(got.WrappedByPassword) != "pw2" || string(got.WrappedByPhrase) != "rp" {
		t.Fatalf("GetVaultKey after re-wrap = %+v, %v", got, err)
	}

	item, err := q.CreateVaultItem(ctx, db.CreateVaultItemParams{UserID: alice, Ciphertext: []byte("c"), Nonce: []byte("n"), FormatVersion: 1})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := q.GetVaultItem(ctx, db.GetVaultItemParams{ID: item.ID, UserID: bob}); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("bob's GetVaultItem = %v, want no rows", err)
	}
	if _, err := q.UpdateVaultItem(ctx, db.UpdateVaultItemParams{ID: item.ID, UserID: bob, Ciphertext: []byte("x"), Nonce: []byte("x"), FormatVersion: 1}); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("bob's UpdateVaultItem = %v, want no rows", err)
	}
	if n, err := q.DeleteVaultItem(ctx, db.DeleteVaultItemParams{ID: item.ID, UserID: bob}); err != nil || n != 0 {
		t.Fatalf("bob's DeleteVaultItem = %d, %v", n, err)
	}
	if items, err := q.ListVaultItems(ctx, bob); err != nil || len(items) != 0 {
		t.Fatalf("bob's ListVaultItems = %v, %v", items, err)
	}
	if err := q.DeleteVaultItems(ctx, bob); err != nil {
		t.Fatal(err)
	}

	updated, err := q.UpdateVaultItem(ctx, db.UpdateVaultItemParams{ID: item.ID, UserID: alice, Ciphertext: []byte("c2"), Nonce: []byte("n2"), FormatVersion: 2})
	if err != nil || string(updated.Ciphertext) != "c2" || updated.FormatVersion != 2 {
		t.Fatalf("UpdateVaultItem = %+v, %v", updated, err)
	}
	if items, err := q.ListVaultItems(ctx, alice); err != nil || len(items) != 1 {
		t.Fatalf("ListVaultItems = %v, %v", items, err)
	}
	if n, err := q.DeleteVaultItem(ctx, db.DeleteVaultItemParams{ID: item.ID, UserID: alice}); err != nil || n != 1 {
		t.Fatalf("DeleteVaultItem = %d, %v", n, err)
	}
}
