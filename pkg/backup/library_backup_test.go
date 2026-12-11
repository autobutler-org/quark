package backup

// cspell:ignore Kinkaku

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
	_ "modernc.org/sqlite"
)

// addFavoritesAlbums gives every account the empty system Favorites album it
// starts with.
func addFavoritesAlbums(t *testing.T, d *sql.DB) {
	t.Helper()
	chatExec(t, d, `
		INSERT INTO photo_albums (name, smart_type, user_id)
		SELECT 'Favorites', 'favorites', id FROM users
		WHERE id NOT IN (SELECT user_id FROM photo_albums WHERE smart_type = 'favorites')`)
}

// seedLibrary fills a fresh database with alice, bob and carol, and a library
// for the first two. alice has Trips with Japan inside it, photos in both on
// built-in storage and on the drive USB-OLD, two favorites, settings, and a
// phone that copied both of those photos, and a tag on a photo in each place.
// bob has one album, one favorite, a tag, and a phone that has not copied
// anything. carol has only her Favorites album.
func seedLibrary(t *testing.T, d *sql.DB) {
	t.Helper()
	const at = "2026-01-02 03:04:05"
	addChatUsers(t, d, "alice", "bob", "carol")
	addFavoritesAlbums(t, d)

	album := func(owner, name string, parent any) {
		chatExec(t, d, `
			INSERT INTO photo_albums (name, parent_id, created_at, updated_at, user_id)
			SELECT ?, (SELECT id FROM photo_albums WHERE name = ?), ?, ?, id FROM users WHERE username = ?`,
			name, parent, at, at, owner)
	}
	item := func(albumName, owner, serial, relPath string) {
		chatExec(t, d, `
			INSERT INTO photo_album_items (album_id, device_serial, rel_path, added_at)
			SELECT a.id, ?, ?, ? FROM photo_albums AS a JOIN users AS u ON u.id = a.user_id
			WHERE a.name = ? AND u.username = ?`, serial, relPath, at, albumName, owner)
	}
	favorite := func(owner, serial, relPath string) {
		chatExec(t, d, `
			INSERT INTO photo_favorites (user_id, device_serial, rel_path, created_at)
			SELECT id, ?, ?, ? FROM users WHERE username = ?`, serial, relPath, at, owner)
		// As favoritesutil.ToggleFavorite does.
		item("Favorites", owner, serial, relPath)
	}
	mark := func(owner, serial, relPath, state string) {
		chatExec(t, d, `
			INSERT INTO photo_visibility (user_id, device_serial, rel_path, state, created_at)
			SELECT id, ?, ?, ?, ? FROM users WHERE username = ?`, serial, relPath, state, at, owner)
	}
	tag := func(owner, name, serial string, relPaths ...string) {
		chatExec(t, d, `
			INSERT INTO photo_tags (user_id, name, name_key, created_at)
			SELECT id, ?, lower(?), ? FROM users WHERE username = ?`, name, name, at, owner)
		for _, relPath := range relPaths {
			chatExec(t, d, `
				INSERT INTO photo_tag_items (tag_id, device_serial, rel_path, added_at)
				SELECT t.id, ?, ?, ? FROM photo_tags AS t JOIN users AS u ON u.id = t.user_id
				WHERE t.name = ? AND u.username = ?`, serial, relPath, at, name, owner)
		}
	}

	album("alice", "Trips", nil)
	album("alice", "Japan", "Trips")
	chatExec(t, d, `
		UPDATE photo_albums SET auto_add = '{"from":"2026-01-01"}', auto_add_paused = 0
		WHERE name = 'Trips' AND user_id = (SELECT id FROM users WHERE username = 'alice')`)
	item("Trips", "alice", "", "photos/beach.jpg")
	chatExec(t, d, `
		UPDATE photo_album_items SET auto_added = 1
		WHERE rel_path = 'photos/beach.jpg'
		  AND album_id = (SELECT a.id FROM photo_albums AS a JOIN users AS u ON u.id = a.user_id WHERE a.name = 'Trips' AND u.username = 'alice')`)
	item("Japan", "alice", "", "photos/kyoto.jpg")
	item("Japan", "alice", "USB-OLD", "camera/fuji.jpg")
	// Japan's cover and custom order (#4194).
	japan := `(SELECT id FROM photo_albums WHERE name = 'Japan')`
	chatExec(t, d, `
		UPDATE photo_albums SET cover_item_id = (
		    SELECT id FROM photo_album_items WHERE rel_path = 'photos/kyoto.jpg' AND album_id = `+japan+`)
		WHERE name = 'Japan'`)
	chatExec(t, d, `UPDATE photo_album_items SET sort_position = 0 WHERE rel_path = 'camera/fuji.jpg' AND album_id = `+japan)
	chatExec(t, d, `UPDATE photo_album_items SET sort_position = 1 WHERE rel_path = 'photos/kyoto.jpg' AND album_id = `+japan)
	favorite("alice", "", "photos/kyoto.jpg")
	favorite("alice", "USB-OLD", "camera/fuji.jpg")
	mark("alice", "", "photos/receipt.jpg", "archived")
	mark("alice", "USB-OLD", "camera/fuji.jpg", "private")
	// Captions are the photo's, not an account's (#4176).
	chatExec(t, d, `
		INSERT INTO photo_captions (device_serial, rel_path, caption, updated_at)
		VALUES ('', 'photos/kyoto.jpg', 'Kinkaku-ji in the snow', ?), ('USB-OLD', 'camera/fuji.jpg', 'Grandma''s 90th', ?)`, at, at)
	// A collection started from a preset, with a photo taken out of it
	// (#3570).
	chatExec(t, d, `
		INSERT INTO photo_albums (name, smart_type, rules, created_at, updated_at, user_id)
		SELECT 'Screenshots', 'screenshots', '{"match":"any","folderNames":["Screenshots"]}', ?, ?, id FROM users WHERE username = 'alice'`,
		at, at)
	chatExec(t, d, `
		INSERT INTO photo_album_exclusions (album_id, device_serial, rel_path, created_at)
		SELECT id, 'USB-OLD', 'Screenshots/bank.png', ? FROM photo_albums WHERE name = 'Screenshots'`, at)
	tag("alice", "Receipts", "", "photos/receipt.jpg", "photos/kyoto.jpg")
	tag("alice", "Japan", "USB-OLD", "camera/fuji.jpg")
	chatExec(t, d, `INSERT INTO user_settings (user_id, settings) SELECT id, '{"themeColor":"#112233"}' FROM users WHERE username = 'alice'`)

	album("bob", "Garden", nil)
	chatExec(t, d, `
		UPDATE photo_albums SET auto_add = '{"folders":[{"serial":"","path":"photos"}]}', auto_add_paused = 1
		WHERE name = 'Garden' AND user_id = (SELECT id FROM users WHERE username = 'bob')`)
	item("Garden", "bob", "", "photos/rose.jpg")
	favorite("bob", "", "photos/rose.jpg")
	mark("bob", "", "photos/rose.jpg", "archived")
	mark("bob", "", "photos/rose.jpg", "private")
	tag("bob", "Garden", "", "photos/rose.jpg")
	chatExec(t, d, `INSERT INTO user_settings (user_id, settings) SELECT id, '{"themeMode":"dark"}' FROM users WHERE username = 'bob'`)

	device := func(owner, clientID, platform string, counted bool) {
		if counted {
			chatExec(t, d, `
				INSERT INTO photo_backup_devices (user_id, client_id, platform, library_count, library_newest_at, library_checked_at, last_upload_at, created_at)
				SELECT id, ?, ?, 2, ?, ?, ?, ? FROM users WHERE username = ?`,
				clientID, platform, at, at, at, at, owner)
			return
		}
		chatExec(t, d, `
			INSERT INTO photo_backup_devices (user_id, client_id, platform, created_at)
			SELECT id, ?, ?, ? FROM users WHERE username = ?`,
			clientID, platform, at, owner)
	}
	upload := func(owner, clientID, serial, relPath string) {
		chatExec(t, d, `
			INSERT INTO photo_backup_uploads (backup_device_id, device_serial, rel_path)
			SELECT d.id, ?, ? FROM photo_backup_devices AS d
			JOIN users AS u ON u.id = d.user_id
			WHERE u.username = ? AND d.client_id = ?`,
			serial, relPath, owner, clientID)
	}
	device("alice", "alice-phone", "ios", true)
	upload("alice", "alice-phone", "", "photos/kyoto.jpg")
	upload("alice", "alice-phone", "USB-OLD", "camera/fuji.jpg")
	device("bob", "bob-phone", "android", false)
}

// dumpLibrary reads the library by username and album name, not by id, so two
// Quarks that numbered their accounts differently dump the same.
func dumpLibrary(t *testing.T, d *sql.DB) map[string][]string {
	t.Helper()
	return map[string][]string{
		"photo_albums": queryRows(t, d, `
			SELECT u.username, a.name, p.name, a.smart_type, a.rules, a.auto_add, a.auto_add_paused, a.created_at,
			    c.rel_path
			FROM photo_albums AS a JOIN users AS u ON u.id = a.user_id
			LEFT JOIN photo_albums AS p ON p.id = a.parent_id
			LEFT JOIN photo_album_items AS c ON c.id = a.cover_item_id ORDER BY 1, 2`),
		"photo_album_items": queryRows(t, d, `
			SELECT u.username, a.name, i.device_serial, i.rel_path, i.added_at, i.auto_added, i.sort_position
			FROM photo_album_items AS i JOIN photo_albums AS a ON a.id = i.album_id
			JOIN users AS u ON u.id = a.user_id ORDER BY 1, 2, 3, 4`),
		"photo_album_exclusions": queryRows(t, d, `
			SELECT u.username, a.name, e.device_serial, e.rel_path, e.created_at
			FROM photo_album_exclusions AS e JOIN photo_albums AS a ON a.id = e.album_id
			JOIN users AS u ON u.id = a.user_id ORDER BY 1, 2, 3, 4`),
		"photo_favorites": queryRows(t, d, `
			SELECT u.username, f.device_serial, f.rel_path, f.created_at
			FROM photo_favorites AS f JOIN users AS u ON u.id = f.user_id ORDER BY 1, 2, 3`),
		"photo_visibility": queryRows(t, d, `
			SELECT u.username, v.device_serial, v.rel_path, v.state, v.created_at
			FROM photo_visibility AS v JOIN users AS u ON u.id = v.user_id ORDER BY 1, 2, 3, 4`),
		"photo_tags": queryRows(t, d, `
			SELECT u.username, t.name, t.name_key, t.created_at
			FROM photo_tags AS t JOIN users AS u ON u.id = t.user_id ORDER BY 1, 2`),
		"photo_tag_items": queryRows(t, d, `
			SELECT u.username, t.name, i.device_serial, i.rel_path, i.added_at
			FROM photo_tag_items AS i JOIN photo_tags AS t ON t.id = i.tag_id
			JOIN users AS u ON u.id = t.user_id ORDER BY 1, 2, 3, 4`),
		"photo_captions": queryRows(t, d, `
			SELECT device_serial, rel_path, caption, updated_at FROM photo_captions ORDER BY 1, 2`),
		"user_settings": queryRows(t, d, `
			SELECT u.username, s.settings
			FROM user_settings AS s JOIN users AS u ON u.id = s.user_id ORDER BY 1`),
		"photo_backup_devices": queryRows(t, d, `
			SELECT u.username, d.client_id, d.platform, d.library_count, d.library_newest_at, d.library_checked_at, d.last_upload_at, d.created_at
			FROM photo_backup_devices AS d JOIN users AS u ON u.id = d.user_id ORDER BY 1, 2`),
		"photo_backup_uploads": queryRows(t, d, `
			SELECT u.username, d.client_id, up.device_serial, up.rel_path
			FROM photo_backup_uploads AS up
			JOIN photo_backup_devices AS d ON d.id = up.backup_device_id
			JOIN users AS u ON u.id = d.user_id ORDER BY 1, 2, 3, 4`),
	}
}

func exportLibrary(t *testing.T, d *sql.DB) string {
	t.Helper()
	dir := t.TempDir()
	if _, err := ExportLibrary(context.Background(), d, dir); err != nil {
		t.Fatalf("ExportLibrary: %v", err)
	}
	return dir
}

// The issue's acceptance test (#4214): a restore onto an empty Quark brings
// back albums, sub-albums, items, favorites, archive and private marks
// (#3499), tags (#3567) and settings for the accounts of
// the same username, whatever ids the new install gave them.
func TestLibraryBackup_RoundTrip(t *testing.T) {
	source := dbtest.NewDB(t).Db
	seedLibrary(t, source)
	want := dumpLibrary(t, source)
	dir := exportLibrary(t, source)
	backupPath := filepath.Join(dir, backupLibraryFilename)
	sumBefore := fileChecksum(t, backupPath)

	// The new install: the accounts in another order, the Favorites album
	// each starts with, and a theme bob chose before the restore.
	live := dbtest.NewDB(t).Db
	addChatUsers(t, live, "carol", "bob", "alice")
	addFavoritesAlbums(t, live)
	chatExec(t, live, `INSERT INTO user_settings (user_id, settings) SELECT id, '{"themeMode":"light"}' FROM users WHERE username = 'bob'`)

	result, err := ImportLibrary(context.Background(), live, dir)
	if err != nil {
		t.Fatalf("ImportLibrary: %v", err)
	}
	if want := (LibraryImportResult{Albums: 4, AlbumItems: 7, Favorites: 3, Settings: 2}); !reflect.DeepEqual(result, want) {
		t.Errorf("result = %+v, want %+v", result, want)
	}

	got := dumpLibrary(t, live)
	for _, table := range libraryBackupTables {
		if len(want[table]) == 0 {
			t.Errorf("%s: the seed left it empty, so the round trip proves nothing about it", table)
		}
		if !slices.Equal(got[table], want[table]) {
			t.Errorf("%s after restore\n got %v\nwant %v", table, got[table], want[table])
		}
	}
	// Japan is still inside Trips, and each account has one Favorites album.
	assertRows(t, live, `
		SELECT a.name, p.name FROM photo_albums AS a JOIN photo_albums AS p ON p.id = a.parent_id`, `["Japan" "Trips"]`)
	assertRows(t, live, `SELECT COUNT(*) FROM photo_albums WHERE smart_type = 'favorites'`, "[3]")

	if fileChecksum(t, backupPath) != sumBefore {
		t.Error("the restore changed the backup file")
	}
}

// An account the backup names that is not here is left out and named. One
// that is here and not in the backup keeps its settings.
func TestImportLibrary_FollowsAccountsByName(t *testing.T) {
	source := dbtest.NewDB(t).Db
	seedLibrary(t, source)
	dir := exportLibrary(t, source)

	live := dbtest.NewDB(t).Db
	addChatUsers(t, live, "dave", "alice")
	addFavoritesAlbums(t, live)
	chatExec(t, live, `INSERT INTO user_settings (user_id, settings) SELECT id, '{"themeMode":"dark"}' FROM users WHERE username = 'dave'`)

	result, err := ImportLibrary(context.Background(), live, dir)
	if err != nil {
		t.Fatalf("ImportLibrary: %v", err)
	}
	if want := (LibraryImportResult{Albums: 3, AlbumItems: 5, Favorites: 2, Settings: 1,
		UnmatchedUsers: []string{"bob", "carol"}}); !reflect.DeepEqual(result, want) {
		t.Errorf("result = %+v, want %+v", result, want)
	}
	assertRows(t, live, `
		SELECT DISTINCT u.username FROM photo_albums AS a JOIN users AS u ON u.id = a.user_id`, `["alice"]`)
	assertRows(t, live, `
		SELECT u.username, s.settings FROM user_settings AS s JOIN users AS u ON u.id = s.user_id ORDER BY 1`,
		`["alice" "{\"themeColor\":\"#112233\"}"]`, `["dave" "{\"themeMode\":\"dark\"}"]`)
}

func TestImportLibrary_RefusesALibraryWithData(t *testing.T) {
	source := dbtest.NewDB(t).Db
	seedLibrary(t, source)
	dir := exportLibrary(t, source)

	cases := map[string]string{
		"an album of its own":        `INSERT INTO photo_albums (name, user_id) VALUES ('Mine', 1)`,
		"a collection from a preset": `INSERT INTO photo_albums (name, smart_type, rules, user_id) VALUES ('Screenshots', 'screenshots', '{}', 1)`,
		"a favorite":                 `INSERT INTO photo_favorites (user_id, rel_path) VALUES (1, 'photos/mine.jpg')`,
		"a private photo":            `INSERT INTO photo_visibility (user_id, rel_path, state) VALUES (1, 'photos/mine.jpg', 'private')`,
		"a tag":                      `INSERT INTO photo_tags (user_id, name, name_key) VALUES (1, 'Mine', 'mine')`,
		"a caption":                  `INSERT INTO photo_captions (rel_path, caption) VALUES ('photos/mine.jpg', 'Mine')`,
	}
	for name, occupy := range cases {
		t.Run(name, func(t *testing.T) {
			live := dbtest.NewDB(t).Db
			addChatUsers(t, live, "alice", "bob", "carol")
			addFavoritesAlbums(t, live)
			chatExec(t, live, occupy)
			before := dumpLibrary(t, live)

			_, err := ImportLibrary(context.Background(), live, dir)
			if !errors.Is(err, ErrLibraryNotEmpty) {
				t.Fatalf("ImportLibrary = %v, want ErrLibraryNotEmpty", err)
			}
			if after := dumpLibrary(t, live); !reflect.DeepEqual(after, before) {
				t.Errorf("a refused restore changed the live library\n got %v\nwant %v", after, before)
			}
		})
	}
}

func TestImportLibrary_RefusesUnknownVersion(t *testing.T) {
	source := dbtest.NewDB(t).Db
	seedLibrary(t, source)
	dir := exportLibrary(t, source)

	backupDB, err := sql.Open("sqlite", db.DSN(filepath.Join(dir, backupLibraryFilename)))
	if err != nil {
		t.Fatal(err)
	}
	chatExec(t, backupDB, fmt.Sprintf(`PRAGMA user_version = %d`, db.LibraryBackupVersion+1))
	backupDB.Close()

	live := dbtest.NewDB(t).Db
	addChatUsers(t, live, "alice", "bob", "carol")
	addFavoritesAlbums(t, live)
	before := dumpLibrary(t, live)

	if _, err := ImportLibrary(context.Background(), live, dir); !errors.Is(err, ErrLibraryBackupVersion) {
		t.Fatalf("ImportLibrary = %v, want ErrLibraryBackupVersion", err)
	}
	if after := dumpLibrary(t, live); !reflect.DeepEqual(after, before) {
		t.Errorf("a refused restore changed the live library\n got %v\nwant %v", after, before)
	}
}

// ExportLibrary copies with SELECT * and ImportLibrary names the live
// columns, so both are wrong the day a migration changes a library table and
// the backup schema does not follow.
func TestLibraryBackupSchema_MatchesLiveTables(t *testing.T) {
	live := dbtest.NewDB(t).Db
	backupDB, err := sql.Open("sqlite", db.DSN(filepath.Join(t.TempDir(), "schema.db")))
	if err != nil {
		t.Fatal(err)
	}
	defer backupDB.Close()
	chatExec(t, backupDB, db.LibraryBackupSchemaDDL)

	for _, table := range libraryBackupTables {
		query := "SELECT cid, name FROM pragma_table_info('" + table + "') ORDER BY cid"
		want := queryRows(t, live, query)
		if len(want) == 0 {
			t.Errorf("%s is not a live table", table)
		}
		if got := queryRows(t, backupDB, query); !slices.Equal(got, want) {
			t.Errorf("%s columns: backup schema has %v, the migrations have %v;"+
				" update LibraryBackupSchemaDDL, LibraryBackupVersion and libraryRestoreSteps", table, got, want)
		}
	}
}

// A run writes library_backup.db with its MAC, and the manifest covers both.
func TestSnapshotBackup_ExportsLibraryWithItsMAC(t *testing.T) {
	database := dbtest.NewDB(t)
	seedLibrary(t, database.Db)
	target := makeTarget(t)

	if err := SnapshotBackup(context.Background(), SnapshotBackupParams{
		TargetDeviceSerial: "TARGET",
		Job:                newJob("TARGET"),
		LiveDB:             database.Db,
		Queries:            database.Queries,
	}, nil, target.VFS); err != nil {
		t.Fatalf("SnapshotBackup: %v", err)
	}

	dir := runHostDir(t, target)
	manifest, err := ReadManifest(context.Background(), target, runDir(onlyRun(t, target).Folder))
	if err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{backupLibraryFilename, backupLibraryFilename + bindingSuffix} {
		if _, err := os.Stat(filepath.Join(dir, name)); err != nil {
			t.Errorf("the run has no %s: %v", name, err)
		}
		if _, ok := manifest.Files[name]; !ok {
			t.Errorf("the manifest does not cover %s: %v", name, manifest.Files)
		}
	}
	if err := libraryBackup.checkBinding(context.Background(), database.Queries, dir); err != nil {
		t.Errorf("the MAC beside %s does not bind it to this Quark: %v", backupLibraryFilename, err)
	}

	live := dbtest.NewDB(t).Db
	addChatUsers(t, live, "alice", "bob", "carol")
	result, err := ImportLibrary(context.Background(), live, dir)
	if err != nil {
		t.Fatalf("ImportLibrary: %v", err)
	}
	if result.Albums != 4 || result.Favorites != 3 {
		t.Errorf("restored %+v from the snapshot, want 4 albums and 3 favorites", result)
	}
}

func TestMovedSerials(t *testing.T) {
	run := []ManifestDrive{
		{Folder: "Built-in storage", Serial: "", Name: "Built-in storage"},
		{Folder: "Photos (USB USB-OLD)", Serial: "USB-OLD", Name: "Photos"},
		{Folder: "Music (USB USB-HERE)", Serial: "USB-HERE", Name: "Music"},
	}
	cases := map[string]struct {
		attached map[string]string
		want     map[string]string
	}{
		"the drive is back under another serial": {
			map[string]string{"": "Built-in storage", "USB-NEW": "Photos", "USB-HERE": "Music"},
			map[string]string{"USB-OLD": "USB-NEW"},
		},
		"the drive is attached as it was": {
			map[string]string{"": "Built-in storage", "USB-OLD": "Photos", "USB-OTHER": "Photos"},
			map[string]string{},
		},
		"the drive is away": {
			map[string]string{"": "Built-in storage", "USB-NEW": "Holiday"},
			map[string]string{},
		},
		"two attached drives share its name": {
			map[string]string{"": "Built-in storage", "USB-A": "Photos", "USB-B": "Photos"},
			map[string]string{},
		},
		"the only drive of its name is one the run already knows": {
			map[string]string{"": "Built-in storage", "USB-HERE": "Photos"},
			map[string]string{},
		},
	}
	for name, c := range cases {
		if got := movedSerials(run, c.attached); !maps.Equal(got, c.want) {
			t.Errorf("%s: movedSerials = %v, want %v", name, got, c.want)
		}
	}

	twins := []ManifestDrive{{Serial: "USB-1", Name: "Photos"}, {Serial: "USB-2", Name: "Photos"}}
	if got := movedSerials(twins, map[string]string{"USB-NEW": "Photos"}); len(got) != 0 {
		t.Errorf("two drives of one name that are both away: movedSerials = %v, want none", got)
	}
}

// Rows follow a drive to the serial it is attached under now. Rows naming a
// drive that is not attached are kept as they are, and counted.
func TestImportLibrary_FollowsADriveToItsNewSerial(t *testing.T) {
	source := dbtest.NewDB(t).Db
	seedLibrary(t, source)
	dir := exportLibrary(t, source)
	restore := func(drives libraryDrives) (*sql.DB, LibraryImportResult) {
		t.Helper()
		live := dbtest.NewDB(t).Db
		addChatUsers(t, live, "alice", "bob", "carol")
		result, err := importLibrary(context.Background(), live, dir, drives)
		if err != nil {
			t.Fatalf("importLibrary: %v", err)
		}
		return live, result
	}

	live, result := restore(libraryDrives{moved: map[string]string{"USB-OLD": "USB-NEW"}, attached: []string{"", "USB-NEW"}})
	if result.UnattachedDriveItems != 0 {
		t.Errorf("UnattachedDriveItems = %d with the drive attached, want 0", result.UnattachedDriveItems)
	}
	assertRows(t, live, `SELECT DISTINCT device_serial FROM photo_favorites ORDER BY 1`, `[""]`, `["USB-NEW"]`)
	assertRows(t, live, `SELECT DISTINCT device_serial FROM photo_album_items ORDER BY 1`, `[""]`, `["USB-NEW"]`)
	// A private photo on the drive comes back private on its new serial (#3499).
	assertRows(t, live, `SELECT device_serial, state FROM photo_visibility WHERE rel_path = 'camera/fuji.jpg'`, `["USB-NEW" "private"]`)
	// So does a tag on it (#3567).
	assertRows(t, live, `SELECT device_serial FROM photo_tag_items WHERE rel_path = 'camera/fuji.jpg'`, `["USB-NEW"]`)
	// And its caption (#4176).
	assertRows(t, live, `SELECT device_serial, caption FROM photo_captions WHERE rel_path = 'camera/fuji.jpg'`, `["USB-NEW" "Grandma's 90th"]`)

	// alice's favorite on the drive, the same photo in Japan and Favorites,
	// her private mark on it, her tag on it, and its caption.
	live, result = restore(libraryDrives{attached: []string{""}})
	if result.UnattachedDriveItems != 6 {
		t.Errorf("UnattachedDriveItems = %d with the drive away, want 6", result.UnattachedDriveItems)
	}
	assertRows(t, live, `SELECT COUNT(*) FROM photo_favorites WHERE device_serial = 'USB-OLD'`, "[1]")
	assertRows(t, live, `SELECT COUNT(*) FROM photo_album_items WHERE device_serial = 'USB-OLD'`, "[2]")
}

// RestoreLibrary reads the backup from the drive a snapshot wrote it to, and
// checks the drive as RestoreChat does. A refusal leaves the library as it was.
func TestRestoreLibrary_ReadsTheBackupDrive(t *testing.T) {
	ctx := context.Background()
	source := dbtest.NewDB(t)
	seedLibrary(t, source.Db)
	want := dumpLibrary(t, source.Db)
	target := makeTarget(t)
	if err := SnapshotBackup(ctx, SnapshotBackupParams{
		TargetDeviceSerial: "BACKUP-1",
		Job:                newJob("BACKUP-1"),
		LiveDB:             source.Db,
		Queries:            source.Queries,
	}, nil, target.VFS); err != nil {
		t.Fatalf("SnapshotBackup: %v", err)
	}
	reg := memNamespaces(t, map[string]vfs.VFS{"": vfstest.NewMemVFS(vfs.FilesNamespace("")), "BACKUP-1": target.VFS})

	live := dbtest.NewDB(t)
	addChatUsers(t, live.Db, "alice", "bob", "carol")
	addFavoritesAlbums(t, live.Db)
	shareSaltSecret(t, source.Queries, live.Queries)
	params := RestoreLibraryParams{RestoreVaultParams: RestoreVaultParams{
		Ctx: ctx, LiveDB: live.Db, Queries: live.Queries, Registry: reg, DeviceSerial: "BACKUP-1",
	}}

	if _, err := RestoreLibrary(params); !errors.Is(err, ErrLibraryRestoreRoleRequired) {
		t.Errorf("RestoreLibrary from a drive with no role = %v, want ErrLibraryRestoreRoleRequired", err)
	}
	assertRows(t, live.Db, `SELECT COUNT(*) FROM photo_albums WHERE smart_type IS NULL`, "[0]")
	chatExec(t, live.Db, `INSERT INTO device_roles (device_serial, role) VALUES ('BACKUP-1', 'snapshot-backup')`)

	result, err := RestoreLibrary(params)
	if err != nil {
		t.Fatalf("RestoreLibrary: %v", err)
	}
	// USB-OLD is not attached: alice's five rows on it, her private mark and
	// her tag among them, and the caption of the photo, are kept and counted.
	if want := (LibraryImportResult{Albums: 4, AlbumItems: 7, Favorites: 3, Settings: 2, UnattachedDriveItems: 6,
		Run: onlyRun(t, target.VFS).Folder}); !reflect.DeepEqual(result, want) {
		t.Errorf("result = %+v, want %+v", result, want)
	}
	if got := dumpLibrary(t, live.Db); !reflect.DeepEqual(got, want) {
		t.Errorf("library after restore\n got %v\nwant %v", got, want)
	}
}
