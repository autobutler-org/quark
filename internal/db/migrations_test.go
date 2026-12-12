package db

import (
	"database/sql"
	"fmt"
	"path/filepath"
	"regexp"
	"strings"
	"testing"

	"github.com/golang-migrate/migrate/v4"
	"github.com/golang-migrate/migrate/v4/database/sqlite"
	_ "modernc.org/sqlite"
)

// uniqueAlbumNamesVersion is 008_unique_album_names, the migration that repairs
// existing album names and adds idx_photo_albums_sibling_name.
const uniqueAlbumNamesVersion = 8

// TestUniqueAlbumNamesMigration seeds the album shapes a real device can hold
// before 008 and checks the migration repairs every one of them instead of
// failing on the index, which would leave the database dirty.
func TestUniqueAlbumNamesMigration(t *testing.T) {
	path := filepath.Join(t.TempDir(), "quark.db")
	conn, err := sql.Open("sqlite", DSN(path))
	if err != nil {
		t.Fatalf("open: %v", err)
	}
	defer conn.Close()

	migrationSource, err := newMigrationSource()
	if err != nil {
		t.Fatalf("source: %v", err)
	}
	driver, err := sqlite.WithInstance(conn, &sqlite.Config{})
	if err != nil {
		t.Fatalf("driver: %v", err)
	}
	m, err := migrate.NewWithInstance("iofs", migrationSource, "sqlite", driver)
	if err != nil {
		t.Fatalf("migrate: %v", err)
	}
	if err := m.Migrate(uniqueAlbumNamesVersion - 1); err != nil {
		t.Fatalf("migrate to %d: %v", uniqueAlbumNamesVersion-1, err)
	}

	if _, err := conn.Exec(`
INSERT INTO photo_albums (id, name, parent_id, smart_type) VALUES
	(1,  'Trips',       NULL, NULL),        -- oldest root Trips keeps its name
	(2,  'Trips',       NULL, NULL),        -- second root Trips
	(3,  'Parent',      NULL, NULL),
	(4,  'trips',       3,    NULL),        -- oldest in its group; other parent than 1
	(5,  'Trips',       3,    NULL),        -- case-only clash with 4
	(6,  'Japan',       1,    NULL),        -- same name, different parents: untouched
	(7,  'Japan',       3,    NULL),
	(8,  'Cats/Dogs',   3,    NULL),        -- slash replaced, no clash
	(9,  'Summer-2024', NULL, NULL),
	(10, 'Summer/2024', NULL, NULL),        -- slash replacement clashes with 9
	(11, 'favorites',   NULL, NULL),        -- user album holding the system name
	(12, 'Beach',       NULL, NULL),
	(13, 'Beach',       NULL, NULL),
	(14, 'Beach (13)',  NULL, NULL),        -- already holds 13's first candidate
	(15, 'Favorites',   3,    NULL),        -- nested Favorites is not reserved
	(16, 'Favorites',   NULL, 'favorites'); -- the system album keeps its name
`); err != nil {
		t.Fatalf("seed: %v", err)
	}

	// Stop at 008: 014 gives albums an owner and deletes them when there is none.
	if err := m.Migrate(uniqueAlbumNamesVersion); err != nil {
		t.Fatalf("migrate to %d: %v", uniqueAlbumNamesVersion, err)
	}

	want := map[int64]string{
		1:  "Trips",
		2:  "Trips (2)",
		3:  "Parent",
		4:  "trips",
		5:  "Trips (5)",
		6:  "Japan",
		7:  "Japan",
		8:  "Cats-Dogs",
		9:  "Summer-2024",
		10: "Summer-2024 (10)",
		11: "favorites (11)",
		12: "Beach",
		13: "Beach (13.1)",
		14: "Beach (13)",
		15: "Favorites",
		16: "Favorites",
	}
	rows, err := conn.Query(`SELECT id, name FROM photo_albums`)
	if err != nil {
		t.Fatalf("list albums: %v", err)
	}
	defer rows.Close()
	got := map[int64]string{}
	for rows.Next() {
		var id int64
		var name string
		if err := rows.Scan(&id, &name); err != nil {
			t.Fatalf("scan: %v", err)
		}
		got[id] = name
	}
	if err := rows.Err(); err != nil {
		t.Fatalf("rows: %v", err)
	}
	for id, name := range want {
		if got[id] != name {
			t.Errorf("album %d = %q, want %q", id, got[id], name)
		}
	}

	// The index now refuses a root clash that differs only in case.
	_, err = conn.Exec(`INSERT INTO photo_albums (name) VALUES ('TRIPS')`)
	if err == nil || !strings.Contains(err.Error(), "UNIQUE constraint failed") {
		t.Errorf("inserting a root TRIPS = %v, want a unique constraint failure", err)
	}
}

// The embedded migration set must apply cleanly to an empty database and leave
// the schema the rest of the codebase queries. It deliberately asserts on
// tables and columns rather than on a version number: the set is regrouped by
// subject area rather than appended to, so the version is an implementation
// detail and pinning it only breaks the next regrouping (#1758).
func TestMigrationsApplyCleanly(t *testing.T) {
	path := filepath.Join(t.TempDir(), "quark.db")
	conn, err := sql.Open("sqlite", DSN(path))
	if err != nil {
		t.Fatalf("open: %v", err)
	}
	defer conn.Close()

	database := &DatabaseSqlc{Db: conn}
	if err := initSchema(database); err != nil {
		t.Fatalf("migrate: %v", err)
	}

	var version int
	var dirty bool
	if err := conn.QueryRow(`SELECT version, dirty FROM schema_migrations`).Scan(&version, &dirty); err != nil {
		t.Fatalf("read schema_migrations: %v", err)
	}
	if dirty {
		t.Fatal("migrations left the database dirty")
	}

	tables := []string{
		"users", "sessions",
		"device_names", "device_roles",
		"connected_devices",
		"photo_albums", "photo_album_items", "photo_rotations", "photo_favorites", "photo_hashes", "photo_visibility",
		"photo_album_exclusions",
		"photo_tags", "photo_tag_items", "photo_key_frames",
		"vault_keys", "vault_items",
		"file_content", "file_content_fts",
		"file_index", "file_index_fts",
		"music_tracks", "music_tracks_fts",
		"playback_state",
		"groups", "group_members", "path_access",
		"calendars", "calendar_events",
	}
	for _, table := range tables {
		var count int
		if err := conn.QueryRow(
			`SELECT COUNT(*) FROM sqlite_master WHERE name = ?`, table,
		).Scan(&count); err != nil {
			t.Fatalf("look up %s: %v", table, err)
		}
		if count != 1 {
			t.Errorf("table %s missing after migration", table)
		}
	}

	for _, dropped := range []string{"vfs_db_entries", "vfs_metadata"} {
		var droppedCount int
		if err := conn.QueryRow(
			`SELECT COUNT(*) FROM sqlite_master WHERE name = ?`, dropped,
		).Scan(&droppedCount); err != nil {
			t.Fatalf("look up %s: %v", dropped, err)
		}
		if droppedCount != 0 {
			t.Errorf("table %s still exists after migration", dropped)
		}
	}

	columns := map[string][]string{
		"users":            {"is_admin", "status"},
		"sessions":         {"last_used_at"},
		"photo_hashes":     {"dhash", "content_hash"},
		"photo_albums":     {"user_id", "rules"},
		"photo_favorites":  {"user_id"},
		"photo_visibility": {"user_id", "state"},
		"calendar_events":  {"created_by", "repeat_until"},
	}
	for table, names := range columns {
		for _, name := range names {
			var count int
			if err := conn.QueryRow(
				`SELECT COUNT(*) FROM pragma_table_info(?) WHERE name = ?`, table, name,
			).Scan(&count); err != nil {
				t.Fatalf("inspect %s: %v", table, err)
			}
			if count != 1 {
				t.Errorf("%s.%s missing after migration", table, name)
			}
		}
	}

	// The one calendar every account shares is seeded by the migration, not by
	// the app (#1144).
	var calendars int
	if err := conn.QueryRow(`SELECT COUNT(*) FROM calendars WHERE is_default = 1 AND name = 'Personal'`).Scan(&calendars); err != nil {
		t.Fatalf("count calendars: %v", err)
	}
	if calendars != 1 {
		t.Errorf("default calendar rows = %d, want 1", calendars)
	}
}

// userStatusVersion is 011_user_status, the migration that adds users.status.
const userStatusVersion = 11

// TestUserStatusMigration checks an account that existed before 011 comes out
// active, the column refuses a status it does not know, and the migration
// rolls back cleanly.
func TestUserStatusMigration(t *testing.T) {
	conn, err := sql.Open("sqlite", DSN(filepath.Join(t.TempDir(), "quark.db")))
	if err != nil {
		t.Fatalf("open: %v", err)
	}
	defer conn.Close()
	migrationSource, err := newMigrationSource()
	if err != nil {
		t.Fatalf("source: %v", err)
	}
	driver, err := sqlite.WithInstance(conn, &sqlite.Config{})
	if err != nil {
		t.Fatalf("driver: %v", err)
	}
	m, err := migrate.NewWithInstance("iofs", migrationSource, "sqlite", driver)
	if err != nil {
		t.Fatalf("migrate: %v", err)
	}
	if err := m.Migrate(userStatusVersion - 1); err != nil {
		t.Fatalf("migrate to %d: %v", userStatusVersion-1, err)
	}
	if _, err := conn.Exec(`INSERT INTO users (username, password_hash, recovery_phrase_hash) VALUES ('founder', 'h', 'r')`); err != nil {
		t.Fatalf("seed: %v", err)
	}

	if err := m.Migrate(userStatusVersion); err != nil {
		t.Fatalf("migrate to %d: %v", userStatusVersion, err)
	}
	var status string
	if err := conn.QueryRow(`SELECT status FROM users WHERE username = 'founder'`).Scan(&status); err != nil {
		t.Fatalf("read status: %v", err)
	}
	if status != "active" {
		t.Errorf("existing account status = %q, want active", status)
	}
	if _, err := conn.Exec(`UPDATE users SET status = 'banned' WHERE username = 'founder'`); err == nil {
		t.Error("status accepted a value outside pending, active and disabled")
	}

	if err := m.Migrate(userStatusVersion - 1); err != nil {
		t.Fatalf("roll back to %d: %v", userStatusVersion-1, err)
	}
	var columns int
	if err := conn.QueryRow(`SELECT COUNT(*) FROM pragma_table_info('users') WHERE name = 'status'`).Scan(&columns); err != nil {
		t.Fatalf("inspect users: %v", err)
	}
	if columns != 0 {
		t.Error("users.status survived the down migration")
	}
}

// groupNameNocaseVersion is 012_group_name_nocase, the migration that makes
// group names unique ignoring case (#1910).
const groupNameNocaseVersion = 12

// TestGroupNameNocaseMigration checks two groups can't differ only by case
// once 012 runs, that the everyone group and its grants survive it, and that
// the migration rolls back cleanly.
func TestGroupNameNocaseMigration(t *testing.T) {
	conn, err := sql.Open("sqlite", DSN(filepath.Join(t.TempDir(), "quark.db")))
	if err != nil {
		t.Fatalf("open: %v", err)
	}
	defer conn.Close()
	migrationSource, err := newMigrationSource()
	if err != nil {
		t.Fatalf("source: %v", err)
	}
	driver, err := sqlite.WithInstance(conn, &sqlite.Config{})
	if err != nil {
		t.Fatalf("driver: %v", err)
	}
	m, err := migrate.NewWithInstance("iofs", migrationSource, "sqlite", driver)
	if err != nil {
		t.Fatalf("migrate: %v", err)
	}
	if err := m.Migrate(groupNameNocaseVersion - 1); err != nil {
		t.Fatalf("migrate to %d: %v", groupNameNocaseVersion-1, err)
	}
	if _, err := conn.Exec(`INSERT INTO path_access (rel_path, group_id, level) SELECT 'shared', id, 'read' FROM groups WHERE name = 'everyone'`); err != nil {
		t.Fatalf("seed grant: %v", err)
	}

	if err := m.Migrate(groupNameNocaseVersion); err != nil {
		t.Fatalf("migrate to %d: %v", groupNameNocaseVersion, err)
	}
	var grants int
	if err := conn.QueryRow(`SELECT COUNT(*) FROM path_access`).Scan(&grants); err != nil {
		t.Fatalf("count grants: %v", err)
	}
	if grants != 1 {
		t.Errorf("grants after migration = %d, want the everyone grant kept", grants)
	}
	if _, err := conn.Exec(`INSERT INTO groups (name) VALUES ('Family')`); err != nil {
		t.Fatalf("insert Family: %v", err)
	}
	if _, err := conn.Exec(`INSERT INTO groups (name) VALUES ('family')`); err == nil {
		t.Error("inserted family next to Family")
	}
	if _, err := conn.Exec(`INSERT INTO groups (name) VALUES ('EVERYONE')`); err == nil {
		t.Error("inserted EVERYONE next to everyone")
	}

	if err := m.Migrate(groupNameNocaseVersion - 1); err != nil {
		t.Fatalf("roll back to %d: %v", groupNameNocaseVersion-1, err)
	}
	if _, err := conn.Exec(`INSERT INTO groups (name) VALUES ('family')`); err != nil {
		t.Errorf("family still refused after the down migration: %v", err)
	}
}

// migrateTo opens a database and applies migrations up to version.
func migrateTo(t *testing.T, version uint) (*sql.DB, *migrate.Migrate) {
	t.Helper()
	conn, err := sql.Open("sqlite", DSN(filepath.Join(t.TempDir(), "quark.db")))
	if err != nil {
		t.Fatalf("open: %v", err)
	}
	t.Cleanup(func() { conn.Close() })
	migrationSource, err := newMigrationSource()
	if err != nil {
		t.Fatalf("source: %v", err)
	}
	driver, err := sqlite.WithInstance(conn, &sqlite.Config{})
	if err != nil {
		t.Fatalf("driver: %v", err)
	}
	m, err := migrate.NewWithInstance("iofs", migrationSource, "sqlite", driver)
	if err != nil {
		t.Fatalf("migrate: %v", err)
	}
	if err := m.Migrate(version); err != nil {
		t.Fatalf("migrate to %d: %v", version, err)
	}
	return conn, m
}

// count runs a COUNT query.
func count(t *testing.T, conn *sql.DB, query string, args ...any) int {
	t.Helper()
	var n int
	if err := conn.QueryRow(query, args...).Scan(&n); err != nil {
		t.Fatalf("%s: %v", query, err)
	}
	return n
}

// jobOwnerVersion is 013_job_owner, the migration that records who queued a
// job (#1979).
const jobOwnerVersion = 13

// TestJobOwnerMigration leaves existing jobs with no owner, deletes an
// account's jobs with it, and rolls back and forward again keeping every row.
func TestJobOwnerMigration(t *testing.T) {
	conn, m := migrateTo(t, jobOwnerVersion-1)
	if _, err := conn.Exec(`
INSERT INTO users (id, username, password_hash, recovery_phrase_hash) VALUES (1, 'bob', 'h', 'r'), (2, 'carol', 'h', 'r');
INSERT INTO jobs (id, kind, name, status, params, lane, error) VALUES
	(1, 'video-transcode', 'old', 'failed', '{"relPath":"a.mkv"}', 'encode', 'boom'),
	(2, 'video-transcode', 'older', 'completed', '{}', 'copy', '');
`); err != nil {
		t.Fatalf("seed: %v", err)
	}

	if err := m.Migrate(jobOwnerVersion); err != nil {
		t.Fatalf("migrate to %d: %v", jobOwnerVersion, err)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM jobs WHERE user_id IS NULL`); n != 2 {
		t.Errorf("existing jobs with no owner = %d, want 2", n)
	}
	if _, err := conn.Exec(`INSERT INTO jobs (kind, name, user_id) VALUES ('video-transcode', 'nobody', 99)`); err == nil {
		t.Error("a job owned by a missing account was accepted")
	}
	if _, err := conn.Exec(`
INSERT INTO jobs (id, kind, name, user_id) VALUES (3, 'video-transcode', 'bob''s', 1), (4, 'video-transcode', 'carol''s', 2);
DELETE FROM users WHERE id = 1;`); err != nil {
		t.Fatalf("delete account: %v", err)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM jobs WHERE id = 3`); n != 0 {
		t.Error("a deleted account's job was kept")
	}

	// Down, up, and down and up once more.
	for range 2 {
		if err := m.Migrate(jobOwnerVersion - 1); err != nil {
			t.Fatalf("roll back to %d: %v", jobOwnerVersion-1, err)
		}
		if n := count(t, conn, `SELECT COUNT(*) FROM jobs WHERE id IN (1, 2, 4)`); n != 3 {
			t.Errorf("jobs after the down migration = %d, want 3", n)
		}
		if n := count(t, conn, `SELECT COUNT(*) FROM jobs WHERE id = 1 AND status = 'failed' AND error = 'boom' AND lane = 'encode'`); n != 1 {
			t.Error("the down migration changed a job's columns")
		}
		if n := count(t, conn, `SELECT COUNT(*) FROM pragma_table_info('jobs') WHERE name = 'user_id'`); n != 0 {
			t.Error("jobs.user_id is still there after the down migration")
		}
		if n := count(t, conn, `SELECT COUNT(*) FROM sqlite_master WHERE type = 'index' AND name = 'idx_jobs_status_id'`); n != 1 {
			t.Error("idx_jobs_status_id is missing after the down migration")
		}
		if err := m.Migrate(jobOwnerVersion); err != nil {
			t.Fatalf("migrate to %d again: %v", jobOwnerVersion, err)
		}
		if n := count(t, conn, `SELECT COUNT(*) FROM jobs WHERE user_id IS NULL`); n != 3 {
			t.Errorf("jobs after migrating up again = %d, want 3 with no owner", n)
		}
	}
	if _, err := conn.Exec(`INSERT INTO jobs (kind, name) VALUES ('video-transcode', 'new')`); err != nil {
		t.Fatalf("insert after the round trip: %v", err)
	}
	if n := count(t, conn, `SELECT MAX(id) FROM jobs`); n != 5 {
		t.Errorf("new job id = %d, want 5: the rebuild must not reuse ids", n)
	}
}

// perUserPhotosVersion is 014_per_user_photos, the migration that gives
// favorites and albums an owner (#1912).
const perUserPhotosVersion = 14

// TestPerUserPhotosMigration gives existing favorites and albums to the oldest
// admin, lets two accounts then hold the same album name, and rolls back to
// the oldest admin's rows.
func TestPerUserPhotosMigration(t *testing.T) {
	conn, m := migrateTo(t, perUserPhotosVersion-1)
	if _, err := conn.Exec(`
INSERT INTO users (id, username, password_hash, recovery_phrase_hash, created_at, is_admin) VALUES
	(1, 'member',  'h', 'r', '2024-01-01 00:00:00', 0), -- oldest, but not an admin
	(2, 'late',    'h', 'r', '2024-03-01 00:00:00', 1),
	(3, 'founder', 'h', 'r', '2024-02-01 00:00:00', 1), -- oldest admin
	(4, 'tie',     'h', 'r', '2024-02-01 00:00:00', 1); -- same time, higher id
INSERT INTO photo_albums (id, name, parent_id, smart_type) VALUES
	(1, 'Favorites', NULL, 'favorites'),
	(2, 'Trips',     NULL, NULL),
	(3, 'Japan',     2,    NULL);
INSERT INTO photo_album_items (album_id, device_serial, rel_path) VALUES (1, '', 'a.jpg'), (3, '', 'b.jpg');
INSERT INTO photo_favorites (device_serial, rel_path) VALUES ('', 'a.jpg'), ('USB', 'c.jpg');
`); err != nil {
		t.Fatalf("seed: %v", err)
	}

	if err := m.Migrate(perUserPhotosVersion); err != nil {
		t.Fatalf("migrate to %d: %v", perUserPhotosVersion, err)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM photo_albums WHERE user_id = 3`); n != 3 {
		t.Errorf("albums owned by the oldest admin = %d, want 3", n)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM photo_album_items`); n != 2 {
		t.Errorf("album items after migration = %d, want both kept", n)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM photo_favorites WHERE user_id = 3`); n != 2 {
		t.Errorf("favorites owned by the oldest admin = %d, want 2", n)
	}

	// Another account can hold its own Favorites album, root Trips and the
	// same favorite; the same account still cannot hold two.
	for _, stmt := range []string{
		`INSERT INTO photo_albums (id, name, smart_type, user_id) VALUES (4, 'Favorites', 'favorites', 1)`,
		`INSERT INTO photo_albums (id, name, user_id) VALUES (5, 'trips', 1)`,
		`INSERT INTO photo_favorites (user_id, device_serial, rel_path) VALUES (1, '', 'a.jpg')`,
	} {
		if _, err := conn.Exec(stmt); err != nil {
			t.Errorf("%s: %v", stmt, err)
		}
	}
	for _, stmt := range []string{
		`INSERT INTO photo_albums (name, smart_type, user_id) VALUES ('Favorites 2', 'favorites', 3)`,
		`INSERT INTO photo_albums (name, user_id) VALUES ('TRIPS', 3)`,
		`INSERT INTO photo_favorites (user_id, device_serial, rel_path) VALUES (3, '', 'a.jpg')`,
		`INSERT INTO photo_favorites (user_id, rel_path) VALUES (99, 'x.jpg')`,
	} {
		if _, err := conn.Exec(stmt); err == nil {
			t.Errorf("%s: accepted, want a constraint failure", stmt)
		}
	}

	// Deleting an account deletes its favorites and albums.
	if _, err := conn.Exec(`INSERT INTO users (id, username, password_hash, recovery_phrase_hash) VALUES (5, 'gone', 'h', 'r');
INSERT INTO photo_albums (name, user_id) VALUES ('Gone', 5);
INSERT INTO photo_favorites (user_id, rel_path) VALUES (5, 'g.jpg');
DELETE FROM users WHERE id = 5;`); err != nil {
		t.Fatalf("delete account: %v", err)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM photo_albums WHERE name = 'Gone'`) +
		count(t, conn, `SELECT COUNT(*) FROM photo_favorites WHERE rel_path = 'g.jpg'`); n != 0 {
		t.Errorf("rows left after deleting their account = %d, want 0", n)
	}

	if err := m.Migrate(perUserPhotosVersion - 1); err != nil {
		t.Fatalf("roll back to %d: %v", perUserPhotosVersion-1, err)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM photo_albums`); n != 3 {
		t.Errorf("albums after the down migration = %d, want the oldest admin's 3", n)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM photo_favorites`); n != 2 {
		t.Errorf("favorites after the down migration = %d, want 2 with the duplicate folded", n)
	}
	if _, err := conn.Exec(`INSERT INTO photo_albums (name) VALUES ('TRIPS')`); err == nil {
		t.Error("a second root TRIPS was accepted after the down migration")
	}
}

// TestPerUserPhotosMigrationWithoutAdmin deletes favorites and albums nobody
// can own instead of failing.
func TestPerUserPhotosMigrationWithoutAdmin(t *testing.T) {
	conn, m := migrateTo(t, perUserPhotosVersion-1)
	if _, err := conn.Exec(`
INSERT INTO photo_albums (id, name, parent_id) VALUES (1, 'Trips', NULL), (2, 'Japan', 1);
INSERT INTO photo_album_items (album_id, device_serial, rel_path) VALUES (2, '', 'b.jpg');
INSERT INTO photo_favorites (rel_path) VALUES ('a.jpg');
`); err != nil {
		t.Fatalf("seed: %v", err)
	}

	if err := m.Migrate(perUserPhotosVersion); err != nil {
		t.Fatalf("migrate to %d: %v", perUserPhotosVersion, err)
	}
	for _, table := range []string{"photo_albums", "photo_album_items", "photo_favorites"} {
		if n := count(t, conn, `SELECT COUNT(*) FROM `+table); n != 0 {
			t.Errorf("%s rows with no admin = %d, want 0", table, n)
		}
	}
	if err := m.Migrate(perUserPhotosVersion - 1); err != nil {
		t.Fatalf("roll back to %d: %v", perUserPhotosVersion-1, err)
	}
}

// calendarEventOwnerVersion is 022_calendar_event_owner, which records who
// created each calendar event (#2544).
const calendarEventOwnerVersion = 22

// TestCalendarEventOwnerMigration checks events from before 022 keep no owner,
// a deleted account's events stay with their owner cleared, and the rebuild
// on the way down keeps every event.
func TestCalendarEventOwnerMigration(t *testing.T) {
	conn, m := migrateTo(t, calendarEventOwnerVersion-1)
	if _, err := conn.Exec(`
INSERT INTO users (id, username, password_hash, recovery_phrase_hash) VALUES (1, 'maya', 'h', 'r');
INSERT INTO calendar_events (id, calendar_id, title, starts_at, ends_at) VALUES
	(1, 1, 'Old', '2026-09-01T09:00:00Z', '2026-09-01T10:00:00Z');
`); err != nil {
		t.Fatalf("seed: %v", err)
	}

	if err := m.Migrate(calendarEventOwnerVersion); err != nil {
		t.Fatalf("migrate to %d: %v", calendarEventOwnerVersion, err)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM calendar_events WHERE created_by IS NULL`); n != 1 {
		t.Errorf("events with no owner after migration = %d, want the old one", n)
	}
	if _, err := conn.Exec(`INSERT INTO calendar_events (id, calendar_id, title, starts_at, ends_at, created_by) VALUES
	(2, 1, 'Mine', '2026-09-02T09:00:00Z', '2026-09-02T10:00:00Z', 1)`); err != nil {
		t.Fatalf("insert an owned event: %v", err)
	}
	if _, err := conn.Exec(`DELETE FROM users WHERE id = 1`); err != nil {
		t.Fatalf("delete the owner: %v", err)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM calendar_events WHERE created_by IS NULL`); n != 2 {
		t.Errorf("events with no owner after deleting it = %d, want both kept", n)
	}

	if err := m.Migrate(calendarEventOwnerVersion - 1); err != nil {
		t.Fatalf("migrate down: %v", err)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM calendar_events`); n != 2 {
		t.Errorf("events after the down migration = %d, want 2", n)
	}
}

// calendarEventChecksVersion is 025_calendar_event_checks, which bounds an
// event's color and reminder in the schema as well as the app (#2536).
const calendarEventChecksVersion = 25

// TestCalendarEventChecksMigration clamps the colors and reminders already
// stored out of range, refuses new ones, and rolls back keeping every event,
// its owner and both indexes.
func TestCalendarEventChecksMigration(t *testing.T) {
	conn, m := migrateTo(t, calendarEventChecksVersion-1)
	if _, err := conn.Exec(`
INSERT INTO users (id, username, password_hash, recovery_phrase_hash) VALUES (1, 'maya', 'h', 'r');
INSERT INTO calendar_events (id, calendar_id, title, starts_at, ends_at, all_day, reminder_minutes, color_index, created_by) VALUES
	(1, 1, 'Fine',          '2026-09-01T09:00:00Z', '2026-09-01T10:00:00Z', 0, 30,     2,   1),
	(2, 1, 'Low color',     '2026-09-01T09:00:00Z', '2026-09-01T10:00:00Z', 0, NULL,   -1,  NULL),
	(3, 1, 'High color',    '2026-09-01T09:00:00Z', '2026-09-01T10:00:00Z', 0, NULL,   99,  NULL),
	(4, 1, 'Late timed',    '2026-09-01T09:00:00Z', '2026-09-01T10:00:00Z', 0, -1,     0,   NULL),
	(5, 1, 'Early',         '2026-09-01T09:00:00Z', '2026-09-01T10:00:00Z', 0, 999999, 0,   NULL),
	(6, 1, 'Late all day',  '2026-09-01T00:00:00Z', '2026-09-02T00:00:00Z', 1, -1440,  0,   NULL),
	(7, 1, '9 AM on day',   '2026-09-01T00:00:00Z', '2026-09-02T00:00:00Z', 1, -540,   5,   NULL),
	(8, 1, 'Fractional',    '2026-09-01T09:00:00Z', '2026-09-01T10:00:00Z', 0, 30.7,   2.5, NULL);
`); err != nil {
		t.Fatalf("seed: %v", err)
	}

	if err := m.Migrate(calendarEventChecksVersion); err != nil {
		t.Fatalf("migrate to %d: %v", calendarEventChecksVersion, err)
	}
	want := map[int64][2]any{
		1: {int64(2), int64(30)},
		2: {int64(0), nil},
		3: {int64(5), nil},
		4: {int64(0), int64(0)},
		5: {int64(0), int64(7 * 24 * 60)},
		6: {int64(0), int64(-1439)},
		7: {int64(5), int64(-540)},
		8: {int64(2), int64(30)},
	}
	for id, w := range want {
		var color, reminder any
		if err := conn.QueryRow(`SELECT color_index, reminder_minutes FROM calendar_events WHERE id = ?`, id).Scan(&color, &reminder); err != nil {
			t.Fatalf("read event %d: %v", id, err)
		}
		if color != w[0] || reminder != w[1] {
			t.Errorf("event %d color, reminder = %v (%T), %v (%T), want %v, %v", id, color, color, reminder, reminder, w[0], w[1])
		}
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM calendar_events WHERE id = 1 AND created_by = 1 AND title = 'Fine'`); n != 1 {
		t.Error("the rebuild lost an event's owner or title")
	}

	insert := `INSERT INTO calendar_events (calendar_id, title, starts_at, ends_at, all_day, reminder_minutes, color_index) VALUES (1, 'x', 'a', 'b', ?, ?, ?)`
	for _, ok := range [][3]any{
		{0, nil, 0}, {0, 0, 5}, {0, 7 * 24 * 60, 3}, {1, -1439, 1}, {1, 7 * 24 * 60, 0},
	} {
		if _, err := conn.Exec(insert, ok[0], ok[1], ok[2]); err != nil {
			t.Errorf("all day %v, reminder %v, color %v refused: %v", ok[0], ok[1], ok[2], err)
		}
	}
	for _, bad := range [][3]any{
		{0, nil, -1}, {0, nil, 6}, {0, nil, 2.5}, {0, nil, "red"},
		{0, -1, 0}, {0, 7*24*60 + 1, 0}, {1, -1440, 0}, {0, 30.5, 0}, {0, "soon", 0},
	} {
		if _, err := conn.Exec(insert, bad[0], bad[1], bad[2]); err == nil || !strings.Contains(err.Error(), "CHECK constraint failed") {
			t.Errorf("all day %v, reminder %v, color %v = %v, want a check failure", bad[0], bad[1], bad[2], err)
		}
	}
	if _, err := conn.Exec(`UPDATE calendar_events SET all_day = 0 WHERE id = 7`); err == nil {
		t.Error("an all-day reminder after midnight survived the event becoming timed")
	}

	if err := m.Migrate(calendarEventChecksVersion - 1); err != nil {
		t.Fatalf("migrate down: %v", err)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM calendar_events`); n != 13 {
		t.Errorf("events after the down migration = %d, want 13", n)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM calendar_events WHERE id = 1 AND created_by = 1`); n != 1 {
		t.Error("the down migration lost an event's owner")
	}
	for _, index := range []string{"idx_calendar_events_start", "idx_calendar_events_created_by"} {
		if n := count(t, conn, `SELECT COUNT(*) FROM sqlite_master WHERE type = 'index' AND name = ?`, index); n != 1 {
			t.Errorf("%s missing after the down migration", index)
		}
	}
	if _, err := conn.Exec(insert, 0, nil, 99); err != nil {
		t.Errorf("color 99 still refused after the down migration: %v", err)
	}
	// Up again clamps what the down migration let in.
	if err := m.Migrate(calendarEventChecksVersion); err != nil {
		t.Fatalf("migrate up again: %v", err)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM calendar_events WHERE color_index NOT BETWEEN 0 AND 5`); n != 0 {
		t.Errorf("colors out of range after migrating up again = %d", n)
	}
	for _, index := range []string{"idx_calendar_events_start", "idx_calendar_events_created_by"} {
		if n := count(t, conn, `SELECT COUNT(*) FROM sqlite_master WHERE type = 'index' AND name = ?`, index); n != 1 {
			t.Errorf("%s missing after the up migration", index)
		}
	}
}

// chatMessageNonceVersion is 026_chat_message_nonce, which stores each
// message's nonce and refuses a second one under the same channel and key
// version (#2487).
const chatMessageNonceVersion = 26

// TestChatMessageNonceMigration seeds replays already stored before 026 and
// checks the migration keeps the first of each and tombstones the rest, takes
// their reactions with them, refuses a new replay, and rolls back.
func TestChatMessageNonceMigration(t *testing.T) {
	conn, m := migrateTo(t, chatMessageNonceVersion-1)
	nonce := strings.Repeat("n", 24)
	if _, err := conn.Exec(`
INSERT INTO users (id, username, password_hash, recovery_phrase_hash) VALUES (1, 'maya', 'h', 'r');
INSERT INTO chat_channels (id, server_id, name) VALUES (100, (SELECT id FROM chat_servers LIMIT 1), 'room');
INSERT INTO chat_channel_keys (channel_id, version) VALUES (100, 1), (100, 2);
INSERT INTO chat_messages (id, channel_id, author_id, key_version, ciphertext, deleted_at) VALUES
	(1, 100, 1, 1, CAST(? || 'first' AS BLOB), NULL),
	(2, 100, 1, 1, CAST(? || 'first' AS BLOB), NULL),
	(3, 100, 1, 1, CAST(? || 'other body' AS BLOB), NULL),
	(4, 100, 1, 2, CAST(? || 'first' AS BLOB), NULL),
	(5, 100, 1, 1, CAST('another nonce entirely..' || 'x' AS BLOB), NULL),
	(6, 100, 1, 1, NULL, '2026-09-01 00:00:00'),
	(7, 100, 1, 1, NULL, '2026-09-01 00:00:00');
INSERT INTO chat_reactions (message_id, user_id, key_version, ciphertext) VALUES (1, 1, 1, X'00'), (2, 1, 1, X'00');
`, nonce, nonce, nonce, nonce); err != nil {
		t.Fatalf("seed: %v", err)
	}

	if err := m.Migrate(chatMessageNonceVersion); err != nil {
		t.Fatalf("migrate to %d: %v", chatMessageNonceVersion, err)
	}
	for id, live := range map[int]bool{1: true, 2: false, 3: false, 4: true, 5: true, 6: false, 7: false} {
		if n := count(t, conn, `SELECT COUNT(*) FROM chat_messages WHERE id = ? AND ciphertext IS NOT NULL AND deleted_at IS NULL`, id); (n == 1) != live {
			t.Errorf("message %d live = %v, want %v", id, n == 1, live)
		}
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM chat_messages`); n != 7 {
		t.Errorf("messages = %d, want every row kept for paging", n)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM chat_messages WHERE id IN (1, 4) AND nonce = CAST(? AS BLOB)`, nonce); n != 2 {
		t.Errorf("messages with their nonce recorded = %d, want 2", n)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM chat_reactions`); n != 1 {
		t.Errorf("reactions = %d, want only the kept message's", n)
	}
	if _, err := conn.Exec(`INSERT INTO chat_messages (channel_id, author_id, key_version, ciphertext, nonce)
		VALUES (100, 1, 1, CAST(? || 'replay' AS BLOB), CAST(? AS BLOB))`, nonce, nonce); err == nil || !strings.Contains(err.Error(), "UNIQUE constraint failed") {
		t.Errorf("a replayed nonce = %v, want a unique failure", err)
	}

	if err := m.Migrate(chatMessageNonceVersion - 1); err != nil {
		t.Fatalf("migrate down: %v", err)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM chat_messages`); n != 7 {
		t.Errorf("messages after the down migration = %d, want 7", n)
	}
	if err := m.Migrate(chatMessageNonceVersion); err != nil {
		t.Fatalf("migrate up again: %v", err)
	}
}

// calendarRepeatUntilVersion is 027_calendar_repeat_until, which gives a
// repeating event an optional last date (#2524).
const calendarRepeatUntilVersion = 27

// TestCalendarRepeatUntilMigration checks events from before 027 keep
// repeating forever, a new one can end on a date, a one-off event or a time
// that is not a date is refused, and the rollback keeps every event and the
// checks 025 added.
func TestCalendarRepeatUntilMigration(t *testing.T) {
	conn, m := migrateTo(t, calendarRepeatUntilVersion-1)
	if _, err := conn.Exec(`
INSERT INTO calendar_events (id, calendar_id, title, starts_at, ends_at, repeat, color_index) VALUES
	(1, 1, 'Walk',  '2026-09-01T07:00:00Z', '2026-09-01T07:30:00Z', 'daily', 3),
	(2, 1, 'Dentist', '2026-09-02T09:00:00Z', '2026-09-02T10:00:00Z', 'none', 0);
`); err != nil {
		t.Fatalf("seed: %v", err)
	}

	if err := m.Migrate(calendarRepeatUntilVersion); err != nil {
		t.Fatalf("migrate to %d: %v", calendarRepeatUntilVersion, err)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM calendar_events WHERE repeat_until IS NULL`); n != 2 {
		t.Errorf("events with no end = %d, want both kept repeating forever", n)
	}
	if _, err := conn.Exec(`UPDATE calendar_events SET repeat_until = '2026-12-31T00:00:00Z' WHERE id = 1`); err != nil {
		t.Errorf("a series ending on a date refused: %v", err)
	}
	for name, stmt := range map[string]string{
		"a one-off event":  `UPDATE calendar_events SET repeat_until = '2026-12-31T00:00:00Z' WHERE id = 2`,
		"a time of day":    `UPDATE calendar_events SET repeat_until = '2026-12-31T09:00:00Z' WHERE id = 1`,
		"not a date":       `UPDATE calendar_events SET repeat_until = 'soon' WHERE id = 1`,
		"025's color rule": `UPDATE calendar_events SET color_index = 9 WHERE id = 1`,
	} {
		if _, err := conn.Exec(stmt); err == nil || !strings.Contains(err.Error(), "CHECK constraint failed") {
			t.Errorf("%s = %v, want a check failure", name, err)
		}
	}

	if err := m.Migrate(calendarRepeatUntilVersion - 1); err != nil {
		t.Fatalf("migrate down: %v", err)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM calendar_events WHERE id = 1 AND repeat = 'daily' AND color_index = 3`); n != 1 {
		t.Error("the down migration lost an event")
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM pragma_table_info('calendar_events') WHERE name = 'repeat_until'`); n != 0 {
		t.Error("repeat_until still present after the down migration")
	}
	if _, err := conn.Exec(`UPDATE calendar_events SET color_index = 9 WHERE id = 1`); err == nil {
		t.Error("the down migration dropped 025's color check")
	}
	if err := m.Migrate(calendarRepeatUntilVersion); err != nil {
		t.Fatalf("migrate up again: %v", err)
	}
}

// backupJobsVersion is 030_backup_jobs, which makes a snapshot backup a job
// with one pending or running backup per target (#3084).
const backupJobsVersion = 30

// TestBackupJobsMigration checks jobs from before 030 survive it both ways,
// and that the per-target lock holds only while a backup is unfinished.
func TestBackupJobsMigration(t *testing.T) {
	conn, m := migrateTo(t, backupJobsVersion-1)
	if _, err := conn.Exec(`INSERT INTO jobs (id, kind, name, params) VALUES (1, 'video-transcode', 'Convert', '{"serial":"S1"}')`); err != nil {
		t.Fatalf("seed: %v", err)
	}

	if err := m.Migrate(backupJobsVersion); err != nil {
		t.Fatalf("migrate to %d: %v", backupJobsVersion, err)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM jobs WHERE id = 1 AND detail = '{}'`); n != 1 {
		t.Error("the job from before 030 has no empty detail")
	}
	const backup = `INSERT INTO jobs (kind, name, params, status) VALUES ('snapshot-backup', 'Snapshot backup', ?, ?)`
	for _, row := range []struct {
		target, status string
		refused        bool
	}{
		{"USB-1", "pending", false},
		{"USB-1", "running", true},
		{"USB-1", "pending", true},
		{"USB-2", "pending", false},
		{"USB-1", "completed", false},
		{"USB-1", "failed", false},
	} {
		_, err := conn.Exec(backup, `{"targetDeviceSerial":"`+row.target+`"}`, row.status)
		if refused := err != nil && strings.Contains(err.Error(), "UNIQUE constraint failed"); refused != row.refused {
			t.Errorf("a %s backup onto %s = %v, want refused %v", row.status, row.target, err, row.refused)
		}
	}
	// Another kind's jobs are not the lock's business.
	if _, err := conn.Exec(`INSERT INTO jobs (kind, name, params) VALUES ('video-transcode', 'Convert', '{"targetDeviceSerial":"USB-1"}')`); err != nil {
		t.Errorf("a job of another kind was held to the backup lock: %v", err)
	}

	if err := m.Migrate(backupJobsVersion - 1); err != nil {
		t.Fatalf("migrate down: %v", err)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM jobs WHERE id = 1 AND params = '{"serial":"S1"}'`); n != 1 {
		t.Error("the down migration lost a job")
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM pragma_table_info('jobs') WHERE name = 'detail'`); n != 0 {
		t.Error("detail still present after the down migration")
	}
	if err := m.Migrate(backupJobsVersion); err != nil {
		t.Fatalf("migrate up again: %v", err)
	}
}

// dropChatFeatureFlagVersion is 033_drop_chat_feature_flag, which deletes the
// retired chat flag so an install that had it off turns chat on (#2577).
const dropChatFeatureFlagVersion = 33

// TestDropChatFeatureFlagMigration deletes a stored featureFlags.chat row and
// leaves every other flag. The down migration cannot put the choice back.
func TestDropChatFeatureFlagMigration(t *testing.T) {
	conn, m := migrateTo(t, dropChatFeatureFlagVersion-1)
	if _, err := conn.Exec(`
INSERT INTO settings (key, value) VALUES
	('featureFlags.chat', 'false'),
	('featureFlags.calendar', 'false'),
	('remoteAccessEnabled', 'true');
`); err != nil {
		t.Fatalf("seed: %v", err)
	}

	if err := m.Migrate(dropChatFeatureFlagVersion); err != nil {
		t.Fatalf("migrate to %d: %v", dropChatFeatureFlagVersion, err)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM settings WHERE key = 'featureFlags.chat'`); n != 0 {
		t.Errorf("featureFlags.chat rows = %d, want the disabled flag deleted so chat is on", n)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM settings WHERE key = 'featureFlags.calendar' AND value = 'false'`); n != 1 {
		t.Error("the calendar flag was changed")
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM settings WHERE key = 'remoteAccessEnabled' AND value = 'true'`); n != 1 {
		t.Error("another setting was changed")
	}

	if err := m.Migrate(dropChatFeatureFlagVersion - 1); err != nil {
		t.Fatalf("migrate down: %v", err)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM settings WHERE key = 'featureFlags.chat'`); n != 0 {
		t.Error("the down migration put the chat flag back")
	}
	if err := m.Migrate(dropChatFeatureFlagVersion); err != nil {
		t.Fatalf("migrate up again: %v", err)
	}
}

// dropCalendarFeatureFlagVersion is 034_drop_calendar_feature_flag, which
// deletes the retired calendar flag so an install that had it off turns the
// calendar on (#2610).
const dropCalendarFeatureFlagVersion = 34

// TestDropCalendarFeatureFlagMigration deletes a stored featureFlags.calendar
// row and leaves every other flag. The down migration cannot put the choice back.
func TestDropCalendarFeatureFlagMigration(t *testing.T) {
	conn, m := migrateTo(t, dropCalendarFeatureFlagVersion-1)
	if _, err := conn.Exec(`
INSERT INTO settings (key, value) VALUES
	('featureFlags.calendar', 'false'),
	('featureFlags.slides', 'true'),
	('remoteAccessEnabled', 'true');
`); err != nil {
		t.Fatalf("seed: %v", err)
	}

	if err := m.Migrate(dropCalendarFeatureFlagVersion); err != nil {
		t.Fatalf("migrate to %d: %v", dropCalendarFeatureFlagVersion, err)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM settings WHERE key = 'featureFlags.calendar'`); n != 0 {
		t.Errorf("featureFlags.calendar rows = %d, want the disabled flag deleted so the calendar is on", n)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM settings WHERE key = 'featureFlags.slides' AND value = 'true'`); n != 1 {
		t.Error("the slides flag was changed")
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM settings WHERE key = 'remoteAccessEnabled' AND value = 'true'`); n != 1 {
		t.Error("another setting was changed")
	}

	if err := m.Migrate(dropCalendarFeatureFlagVersion - 1); err != nil {
		t.Fatalf("migrate down: %v", err)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM settings WHERE key = 'featureFlags.calendar'`); n != 0 {
		t.Error("the down migration put the calendar flag back")
	}
	if err := m.Migrate(dropCalendarFeatureFlagVersion); err != nil {
		t.Fatalf("migrate up again: %v", err)
	}
}

// dropSlidesFeatureFlagVersion is 035_drop_slides_feature_flag, which deletes
// the retired slides flag so an install that had it off turns slides on
// (#2869).
const dropSlidesFeatureFlagVersion = 35

// TestDropSlidesFeatureFlagMigration deletes a stored featureFlags.slides row
// and leaves every other setting. The down migration cannot put the choice back.
func TestDropSlidesFeatureFlagMigration(t *testing.T) {
	conn, m := migrateTo(t, dropSlidesFeatureFlagVersion-1)
	if _, err := conn.Exec(`
INSERT INTO settings (key, value) VALUES
	('featureFlags.slides', 'false'),
	('remoteAccessEnabled', 'true');
`); err != nil {
		t.Fatalf("seed: %v", err)
	}

	if err := m.Migrate(dropSlidesFeatureFlagVersion); err != nil {
		t.Fatalf("migrate to %d: %v", dropSlidesFeatureFlagVersion, err)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM settings WHERE key = 'featureFlags.slides'`); n != 0 {
		t.Errorf("featureFlags.slides rows = %d, want the disabled flag deleted so slides is on", n)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM settings WHERE key = 'remoteAccessEnabled' AND value = 'true'`); n != 1 {
		t.Error("another setting was changed")
	}

	if err := m.Migrate(dropSlidesFeatureFlagVersion - 1); err != nil {
		t.Fatalf("migrate down: %v", err)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM settings WHERE key = 'featureFlags.slides'`); n != 0 {
		t.Error("the down migration put the slides flag back")
	}
	if err := m.Migrate(dropSlidesFeatureFlagVersion); err != nil {
		t.Fatalf("migrate up again: %v", err)
	}
}

// millisecondTimestampsVersion is 044_millisecond_timestamps, the migration
// that makes column defaults stamp milliseconds (#3170).
const millisecondTimestampsVersion = 44

// TestMillisecondTimestampsMigration checks every DATETIME default stamps
// milliseconds after 044, on the connection that ran it and on one opened
// before it, that the edited schema passes SQLite's integrity check, and that
// the migration rolls back to second-precision defaults and forward again.
func TestMillisecondTimestampsMigration(t *testing.T) {
	conn, m := migrateTo(t, millisecondTimestampsVersion-1)

	// A second handle on the same file, its schema read before the migration.
	path := ""
	if err := conn.QueryRow(`SELECT file FROM pragma_database_list WHERE name = 'main'`).Scan(&path); err != nil {
		t.Fatalf("database path: %v", err)
	}
	other, err := sql.Open("sqlite", DSN(path))
	if err != nil {
		t.Fatalf("open: %v", err)
	}
	t.Cleanup(func() { other.Close() })
	other.SetMaxOpenConns(1)
	if count(t, other, `SELECT COUNT(*) FROM device_names`) != 0 {
		t.Fatal("device_names not empty")
	}

	defaults := func(spelling string) int {
		return count(t, conn, `SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND instr(sql, ?) > 0`, spelling)
	}
	const seconds = `DEFAULT (datetime('now'))`
	const millis = `DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now'))`
	tables := defaults(seconds)
	if tables == 0 {
		t.Fatal("no table carries a datetime('now') default before 044")
	}

	if err := m.Migrate(millisecondTimestampsVersion); err != nil {
		t.Fatalf("migrate to %d: %v", millisecondTimestampsVersion, err)
	}
	if n := defaults(seconds); n != 0 {
		t.Errorf("%d tables still default to datetime('now')", n)
	}
	if n := defaults(millis); n != tables {
		t.Errorf("%d tables default to milliseconds, want %d", n, tables)
	}
	var check string
	if err := conn.QueryRow(`PRAGMA integrity_check`).Scan(&check); err != nil || check != "ok" {
		t.Fatalf("integrity_check = %q, %v", check, err)
	}

	for i, db := range []*sql.DB{conn, other} {
		serial := fmt.Sprintf("serial-%d", i)
		if _, err := db.Exec(`INSERT INTO device_names (device_serial, display_name) VALUES (?, 'disk')`, serial); err != nil {
			t.Fatalf("insert %s: %v", serial, err)
		}
		var stamp string
		if err := db.QueryRow(`SELECT CAST(updated_at AS TEXT) FROM device_names WHERE device_serial = ?`, serial).Scan(&stamp); err != nil {
			t.Fatalf("read %s: %v", serial, err)
		}
		if !regexp.MustCompile(`^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d{3}$`).MatchString(stamp) {
			t.Errorf("connection %d stamped %q, want milliseconds", i, stamp)
		}
	}

	if err := m.Migrate(millisecondTimestampsVersion - 1); err != nil {
		t.Fatalf("roll back: %v", err)
	}
	if n := defaults(seconds); n != tables {
		t.Errorf("%d tables default to datetime('now') after rollback, want %d", n, tables)
	}
	if err := m.Migrate(millisecondTimestampsVersion); err != nil {
		t.Fatalf("migrate forward again: %v", err)
	}
	if n := defaults(millis); n != tables {
		t.Errorf("%d tables default to milliseconds after migrating again, want %d", n, tables)
	}
}

// chatMentionEveryoneVersion is 049_chat_mention_everyone, which gives
// mention_everyone (256) to every Moderator and Owner row (#4293).
const chatMentionEveryoneVersion = 49

// TestChatMentionEveryoneMigration checks the rows holding every Moderator
// bit (239) gain mention_everyone, a Member row and a custom set short of a
// Moderator bit do not, and the rollback takes the bit away again.
func TestChatMentionEveryoneMigration(t *testing.T) {
	conn, m := migrateTo(t, chatMentionEveryoneVersion-1)
	if _, err := conn.Exec(`
INSERT INTO users (id, username, password_hash, recovery_phrase_hash) VALUES (1, 'maya', 'h', 'r'), (2, 'ben', 'h', 'r'), (3, 'ida', 'h', 'r'), (4, 'tom', 'h', 'r');
INSERT INTO chat_channels (id, server_id, name) VALUES (100, (SELECT id FROM chat_servers LIMIT 1), 'room');
INSERT INTO chat_channel_members (channel_id, user_id, permissions) VALUES (100, 1, 255), (100, 2, 239), (100, 3, 135), (100, 4, 231);
`); err != nil {
		t.Fatalf("seed: %v", err)
	}

	if err := m.Migrate(chatMentionEveryoneVersion); err != nil {
		t.Fatalf("migrate to %d: %v", chatMentionEveryoneVersion, err)
	}
	want := map[int]int{1: 511, 2: 495, 3: 135, 4: 231}
	for user, perms := range want {
		if n := count(t, conn, `SELECT COUNT(*) FROM chat_channel_members WHERE user_id = ? AND permissions = ?`, user, perms); n != 1 {
			t.Errorf("user %d's permissions are not %d", user, perms)
		}
	}

	if err := m.Migrate(chatMentionEveryoneVersion - 1); err != nil {
		t.Fatalf("migrate down: %v", err)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM chat_channel_members WHERE permissions & 256 = 256`); n != 0 {
		t.Errorf("%d rows keep mention_everyone after the down migration", n)
	}
}

const playbackStateVersion = 69

// TestPlaybackStateMigration checks that 069_playback_state copies playback.*
// rows from vfs_metadata into playback_state (mapping files -> "" and
// files:<serial> -> <serial>), skips non-playback keys, and drops vfs_metadata.
func TestPlaybackStateMigration(t *testing.T) {
	conn, m := migrateTo(t, playbackStateVersion-1)
	if _, err := conn.Exec(`
INSERT INTO vfs_metadata (namespace, path, key, value, updated_at) VALUES
  ('files', 'videos/a.mp4', 'playback.7', '{"positionMs":12000,"durationMs":60000,"watched":false}', '2026-01-02 03:04:05'),
  ('files:USB-1', 'movies/b.mp4', 'playback.42', '{"positionMs":0,"durationMs":90000,"watched":true}', '2026-01-03 04:05:06'),
  ('files', 'videos/a.mp4', 'other.key', '{"foo":"bar"}', '2026-01-02 03:04:05'),
  ('files', 'videos/a.mp4', 'playback.invalid', '{"positionMs":1}', '2026-01-02 03:04:05');
`); err != nil {
		t.Fatalf("seed vfs_metadata: %v", err)
	}

	if err := m.Migrate(playbackStateVersion); err != nil {
		t.Fatalf("migrate to %d: %v", playbackStateVersion, err)
	}

	if n := count(t, conn, `SELECT COUNT(*) FROM playback_state`); n != 2 {
		t.Fatalf("playback_state row count = %d, want 2", n)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM playback_state WHERE user_id = 7 AND device_serial = '' AND rel_path = 'videos/a.mp4' AND position_ms = 12000 AND duration_ms = 60000 AND watched = 0`); n != 1 {
		t.Error("internal drive playback row did not migrate as expected")
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM playback_state WHERE user_id = 42 AND device_serial = 'USB-1' AND rel_path = 'movies/b.mp4' AND position_ms = 0 AND duration_ms = 90000 AND watched = 1`); n != 1 {
		t.Error("USB drive playback row did not migrate as expected")
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM sqlite_master WHERE name = 'vfs_metadata'`); n != 0 {
		t.Error("vfs_metadata still exists after migration")
	}

	if err := m.Migrate(playbackStateVersion - 1); err != nil {
		t.Fatalf("migrate down: %v", err)
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM sqlite_master WHERE name = 'playback_state'`); n != 0 {
		t.Error("playback_state still exists after down migration")
	}
	if n := count(t, conn, `SELECT COUNT(*) FROM sqlite_master WHERE name = 'vfs_metadata'`); n != 1 {
		t.Error("vfs_metadata missing after down migration")
	}
}
