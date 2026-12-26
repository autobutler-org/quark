package storage_test

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/backup"
)

// libraryQuark is vaultQuark's Quark, with alice and bob, holding a library:
// alice's Trips album with Japan inside it and a photo in each, a favorite
// of hers that is also in her Favorites album, and her settings.
func libraryQuark(t *testing.T) *db.DatabaseSqlc {
	t.Helper()
	database := vaultQuark(t, map[string]bool{"alice": false, "bob": false})
	exec(t, database, `INSERT INTO photo_albums (name, smart_type, user_id) SELECT 'Favorites', 'favorites', id FROM users`)
	exec(t, database, `INSERT INTO photo_albums (name, user_id) SELECT 'Trips', id FROM users WHERE username = 'alice'`)
	exec(t, database, `INSERT INTO photo_albums (name, parent_id, user_id)
		SELECT 'Japan', a.id, a.user_id FROM photo_albums AS a WHERE a.name = 'Trips'`)
	for album, relPath := range map[string]string{"Trips": "photos/beach.jpg", "Japan": "photos/kyoto.jpg"} {
		exec(t, database, `INSERT INTO photo_album_items (album_id, device_serial, rel_path)
			SELECT id, '', $1 FROM photo_albums WHERE name = $2`, relPath, album)
	}
	exec(t, database, `INSERT INTO photo_favorites (user_id, device_serial, rel_path)
		SELECT id, 'USB-AWAY', 'camera/fuji.jpg' FROM users WHERE username = 'alice'`)
	exec(t, database, `INSERT INTO photo_album_items (album_id, device_serial, rel_path)
		SELECT a.id, 'USB-AWAY', 'camera/fuji.jpg' FROM photo_albums AS a JOIN users AS u ON u.id = a.user_id
		WHERE a.smart_type = 'favorites' AND u.username = 'alice'`)
	exec(t, database, `INSERT INTO user_settings (user_id, settings)
		SELECT id, '{"themeColor":"#112233"}' FROM users WHERE username = 'alice'`)
	return database
}

// dumpLibraryState is every album, album item, favorite and account setting
// in database, one string per row.
func dumpLibraryState(t *testing.T, database *db.DatabaseSqlc) []string {
	t.Helper()
	var out []string
	for _, query := range []string{
		`SELECT id, name, COALESCE(parent_id, 0), COALESCE(smart_type, ''), user_id FROM photo_albums ORDER BY id`,
		`SELECT album_id, device_serial, rel_path FROM photo_album_items ORDER BY 1, 2, 3`,
		`SELECT user_id, device_serial, rel_path FROM photo_favorites ORDER BY 1, 2, 3`,
		`SELECT user_id, settings FROM user_settings ORDER BY 1`,
	} {
		rows, err := database.Db.Query(query)
		if err != nil {
			t.Fatalf("%s: %v", query, err)
		}
		cols, _ := rows.Columns()
		for rows.Next() {
			vals := make([]string, len(cols))
			targets := make([]any, len(cols))
			for i := range vals {
				targets[i] = &vals[i]
			}
			if err := rows.Scan(targets...); err != nil {
				t.Fatal(err)
			}
			out = append(out, strings.Join(vals, "|"))
		}
		if err := rows.Close(); err != nil {
			t.Fatal(err)
		}
	}
	return out
}

// restoreLibraryBody restores the library from the request body as the admin.
func restoreLibraryBody(engine restoreEngine, body string) *httptest.ResponseRecorder {
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/api/v1/storage/devices/snapshot-backup/restore-library",
		strings.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	engine.ServeHTTP(w, req)
	return w
}

// restoreLibrary restores the library from serial's drive as the admin,
// re-confirmed.
func restoreLibrary(engine restoreEngine, serial string) *httptest.ResponseRecorder {
	return restoreLibraryBody(engine, `{"deviceSerial":"`+serial+`","password":"`+dbtest.AuthKey(adminPassword)+`"}`)
}

// wipeLibrary empties the library the way a new install's database finds it:
// each account's empty Favorites album and nothing else.
func wipeLibrary(t *testing.T, database *db.DatabaseSqlc) {
	t.Helper()
	exec(t, database, `DELETE FROM photo_albums`)
	exec(t, database, `DELETE FROM photo_favorites`)
	exec(t, database, `DELETE FROM user_settings`)
	exec(t, database, `INSERT INTO photo_albums (name, smart_type, user_id) SELECT 'Favorites', 'favorites', id FROM users`)
}

// The issue's acceptance test (#4214): make albums, favorites and settings,
// back up, wipe them, restore through the route, and the same rows come back.
func TestRestoreSnapshotLibrary_RoundTrip(t *testing.T) {
	driveDir := t.TempDir()
	live := libraryQuark(t)
	want := dumpLibraryState(t, live)
	snapshot(t, live, driveDir)
	wipeLibrary(t, live)
	if got := dumpLibraryState(t, live); slices.Equal(got, want) {
		t.Fatal("the wipe left the library as it was, so the restore proves nothing")
	}

	engine := newRestoreEngine(t, live, driveDir)
	w := restoreLibrary(engine, backupSerial)
	if w.Code != http.StatusOK {
		t.Fatalf("restore = %d %s, want 200", w.Code, w.Body.String())
	}
	var result backup.LibraryImportResult
	if err := json.Unmarshal(w.Body.Bytes(), &result); err != nil {
		t.Fatal(err)
	}
	if result.Albums != 2 || result.AlbumItems != 3 || result.Favorites != 1 || result.Settings != 1 ||
		len(result.UnmatchedUsers) != 0 || result.Run == "" {
		t.Errorf("result = %+v, want 2 albums, 3 items, 1 favorite, 1 account's settings, nobody unmatched, and the run", result)
	}
	if got := dumpLibraryState(t, live); !slices.Equal(got, want) {
		t.Errorf("library after restore\n got %q\nwant %q", got, want)
	}

	// A second restore finds the library full, and changes nothing.
	if w := restoreLibrary(newRestoreEngine(t, live, driveDir), backupSerial); w.Code != http.StatusConflict {
		t.Errorf("second restore = %d %s, want 409", w.Code, w.Body.String())
	}
	if got := dumpLibraryState(t, live); !slices.Equal(got, want) {
		t.Errorf("a refused restore changed the library\n got %q\nwant %q", got, want)
	}
}

func TestRestoreSnapshotLibrary_Refusals(t *testing.T) {
	driveDir := t.TempDir()
	source := libraryQuark(t)
	snapshot(t, source, driveDir)
	noRun := t.TempDir()
	body := func(serial, password string) string {
		return `{"deviceSerial":"` + serial + `","password":"` + password + `"}`
	}
	for _, tc := range []struct {
		name, dir, body string
		// setup, when set, changes live before the restore.
		setup    func(t *testing.T, live *db.DatabaseSqlc)
		want     int
		wantBody string
	}{
		{name: "another Quark's snapshot", dir: driveDir, body: body(backupSerial, dbtest.AuthKey(adminPassword)),
			want: http.StatusBadRequest, wantBody: "did not write"},
		{name: "drive not attached", dir: driveDir, body: body("GONE", dbtest.AuthKey(adminPassword)),
			want: http.StatusNotFound},
		{name: "drive holds no run", dir: noRun, body: body(backupSerial, dbtest.AuthKey(adminPassword)),
			want: http.StatusNotFound, wantBody: "holds no snapshot"},
		{name: "drive without the snapshot-backup role", dir: driveDir, body: body(backupSerial, dbtest.AuthKey(adminPassword)),
			want: http.StatusBadRequest, wantBody: "snapshot-backup role",
			setup: func(t *testing.T, live *db.DatabaseSqlc) {
				exec(t, live, `UPDATE device_roles SET role = 'unassigned' WHERE device_serial = $1`, backupSerial)
			}},
		{name: "wrong password", dir: driveDir, body: body(backupSerial, dbtest.AuthKey("not-the-password")),
			want: http.StatusForbidden},
		{name: "raw password", dir: driveDir, body: body(backupSerial, adminPassword),
			want: http.StatusUpgradeRequired},
		{name: "body over 1 KiB", dir: driveDir, body: body(backupSerial, strings.Repeat("a", 2<<10)),
			want: http.StatusRequestEntityTooLarge},
	} {
		t.Run(tc.name, func(t *testing.T) {
			// A Quark of its own, so its secret is not the snapshot's.
			live := vaultQuark(t, map[string]bool{"alice": false, "bob": false})
			if tc.setup != nil {
				tc.setup(t, live)
			}
			before := dumpLibraryState(t, live)
			w := restoreLibraryBody(newRestoreEngine(t, live, tc.dir), tc.body)
			if w.Code != tc.want || !strings.Contains(w.Body.String(), tc.wantBody) {
				t.Errorf("restore = %d %s, want %d naming %q", w.Code, w.Body.String(), tc.want, tc.wantBody)
			}
			if strings.Contains(w.Body.String(), tc.dir) {
				t.Errorf("restore answer %s shows the drive's host path %s", w.Body.String(), tc.dir)
			}
			if after := dumpLibraryState(t, live); !slices.Equal(after, before) {
				t.Errorf("a refused restore changed the library\n got %q\nwant %q", after, before)
			}
		})
	}
}

// A backup whose user ids name other accounts here is a 409 that changes
// nothing (#5150): bob was renamed mallory since the backup, so bob's id is
// another person's.
func TestRestoreSnapshotLibrary_RefusesMismatchedAccounts(t *testing.T) {
	driveDir := t.TempDir()
	live := libraryQuark(t)
	snapshot(t, live, driveDir)
	wipeLibrary(t, live)
	exec(t, live, `UPDATE users SET username = 'mallory' WHERE username = 'bob'`)
	before := dumpLibraryState(t, live)

	w := restoreLibrary(newRestoreEngine(t, live, driveDir), backupSerial)
	if w.Code != http.StatusConflict || !strings.Contains(w.Body.String(), "bob") {
		t.Errorf("restore = %d %s, want 409 naming bob", w.Code, w.Body.String())
	}
	if after := dumpLibraryState(t, live); !slices.Equal(after, before) {
		t.Errorf("a refused restore changed the library\n got %q\nwant %q", after, before)
	}
}
