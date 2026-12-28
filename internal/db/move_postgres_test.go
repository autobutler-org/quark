package db_test

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
)

// sqliteTestDSN builds a SQLite connection string for migrator test fixtures.
func sqliteTestDSN(path string) string {
	const params = "_time_format=datetime&_timezone=UTC&_foreign_keys=on&_pragma=busy_timeout(5000)"
	sep := "?"
	if strings.Contains(path, "?") {
		sep = "&"
	}
	return path + sep + params
}

// sqliteFileForMove returns a SQLite database with a representative Quark
// SQLite schema and seed statements applied, closed, and the path to its file.
func sqliteFileForMove(t *testing.T, seed ...string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "quark.db")
	sqlDB, err := sql.Open("sqlite", sqliteTestDSN(path))
	if err != nil {
		t.Fatal(err)
	}
	fixtureDDL := []string{
		`CREATE TABLE schema_migrations (version INTEGER NOT NULL, dirty BOOLEAN NOT NULL)`,
		`INSERT INTO schema_migrations (version, dirty) VALUES (69, 0)`,
		`CREATE TABLE install (
			id INTEGER PRIMARY KEY CHECK (id = 1),
			install_id TEXT NOT NULL
		)`,
		`INSERT INTO install (id, install_id) VALUES (1, '0123456789abcdef0123456789abcdef')`,
		`CREATE TABLE users (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			username TEXT NOT NULL UNIQUE,
			password_hash TEXT NOT NULL DEFAULT '',
			recovery_phrase_hash TEXT NOT NULL DEFAULT '',
			auth_key_hash TEXT NOT NULL DEFAULT '',
			is_admin INTEGER NOT NULL DEFAULT 0,
			status TEXT NOT NULL DEFAULT 'active',
			created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		)`,
		`CREATE TABLE sessions (
			token TEXT PRIMARY KEY,
			user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
			created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
			expires_at DATETIME NOT NULL,
			last_used_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		)`,
		`CREATE TABLE groups (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			name TEXT NOT NULL UNIQUE,
			builtin INTEGER NOT NULL DEFAULT 0,
			created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		)`,
		`INSERT INTO groups (name, builtin) VALUES ('everyone', 1)`,
		`CREATE TABLE group_members (
			group_id INTEGER NOT NULL REFERENCES groups(id) ON DELETE CASCADE,
			user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
			PRIMARY KEY (group_id, user_id)
		)`,
		`CREATE TABLE path_access (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			device_serial TEXT NOT NULL DEFAULT '',
			rel_path TEXT NOT NULL,
			user_id INTEGER REFERENCES users(id) ON DELETE CASCADE,
			group_id INTEGER REFERENCES groups(id) ON DELETE CASCADE,
			level TEXT NOT NULL,
			created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		)`,
		`CREATE TABLE vault_keys (
			user_id INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
			wrapped_by_password BLOB NOT NULL,
			salt_pw BLOB NOT NULL,
			wrapped_by_phrase BLOB,
			salt_rp BLOB,
			kdf_params TEXT NOT NULL,
			updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		)`,
		`CREATE TABLE vault_items (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
			ciphertext BLOB NOT NULL,
			nonce BLOB NOT NULL,
			format_version INTEGER NOT NULL DEFAULT 1,
			created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
			updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		)`,
		`CREATE TABLE chat_servers (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			name TEXT NOT NULL,
			created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		)`,
		`INSERT INTO chat_servers (name) VALUES ('Household')`,
		`CREATE TABLE chat_channels (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			server_id INTEGER NOT NULL REFERENCES chat_servers(id) ON DELETE CASCADE,
			name TEXT NOT NULL,
			is_default INTEGER NOT NULL DEFAULT 0,
			created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		)`,
		`INSERT INTO chat_channels (server_id, name, is_default) SELECT id, 'general', 1 FROM chat_servers LIMIT 1`,
		`CREATE TABLE chat_channel_keys (
			channel_id INTEGER NOT NULL REFERENCES chat_channels(id) ON DELETE CASCADE,
			version INTEGER NOT NULL,
			created_by INTEGER REFERENCES users(id) ON DELETE SET NULL,
			created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
			PRIMARY KEY (channel_id, version)
		)`,
		`CREATE TABLE chat_messages (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			channel_id INTEGER NOT NULL REFERENCES chat_channels(id) ON DELETE CASCADE,
			author_id INTEGER REFERENCES users(id) ON DELETE SET NULL,
			key_version INTEGER NOT NULL,
			ciphertext BLOB NOT NULL,
			nonce BLOB NOT NULL,
			created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		)`,
		`CREATE TABLE calendars (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			name TEXT NOT NULL,
			is_default INTEGER NOT NULL DEFAULT 0,
			created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		)`,
		`INSERT INTO calendars (name, is_default) VALUES ('Household', 1)`,
		`CREATE TABLE calendar_events (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			calendar_id INTEGER NOT NULL REFERENCES calendars(id) ON DELETE CASCADE,
			title TEXT NOT NULL,
			starts_at TEXT NOT NULL,
			ends_at TEXT NOT NULL,
			created_by INTEGER REFERENCES users(id) ON DELETE SET NULL,
			created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
			updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		)`,
		`CREATE TABLE feeds (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
			url TEXT NOT NULL,
			title TEXT NOT NULL DEFAULT '',
			name TEXT NOT NULL DEFAULT '',
			created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		)`,
		`CREATE TABLE feed_entries (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			feed_id INTEGER NOT NULL REFERENCES feeds(id) ON DELETE CASCADE,
			guid TEXT NOT NULL,
			title TEXT NOT NULL DEFAULT '',
			content TEXT NOT NULL DEFAULT '',
			created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		)`,
		`CREATE TABLE photo_albums (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			name TEXT NOT NULL,
			parent_id INTEGER REFERENCES photo_albums(id) ON DELETE CASCADE,
			user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
			created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
			updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		)`,
		`CREATE TABLE photo_album_items (
			album_id INTEGER NOT NULL REFERENCES photo_albums(id) ON DELETE CASCADE,
			device_serial TEXT NOT NULL DEFAULT '',
			rel_path TEXT NOT NULL,
			added_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
			PRIMARY KEY (album_id, device_serial, rel_path)
		)`,
		`CREATE TABLE photo_hashes (
			device_serial TEXT NOT NULL DEFAULT '',
			rel_path TEXT NOT NULL,
			taken_checked BOOLEAN NOT NULL DEFAULT 0,
			latitude REAL,
			longitude REAL,
			PRIMARY KEY (device_serial, rel_path)
		)`,
		`CREATE TABLE music_tracks (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			serial TEXT NOT NULL DEFAULT '',
			rel_path TEXT NOT NULL,
			size INTEGER NOT NULL,
			mtime INTEGER NOT NULL,
			scanner_version INTEGER NOT NULL,
			title TEXT NOT NULL DEFAULT '',
			artist TEXT NOT NULL DEFAULT '',
			album_artist TEXT NOT NULL DEFAULT '',
			album TEXT NOT NULL DEFAULT '',
			album_key TEXT NOT NULL DEFAULT '',
			genre TEXT NOT NULL DEFAULT '',
			UNIQUE (serial, rel_path)
		)`,
		`CREATE TABLE jobs (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			kind TEXT NOT NULL,
			name TEXT NOT NULL,
			status TEXT NOT NULL DEFAULT 'pending',
			params TEXT NOT NULL DEFAULT '{}',
			user_id INTEGER REFERENCES users(id) ON DELETE SET NULL,
			created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		)`,
		`CREATE TABLE settings (
			key TEXT PRIMARY KEY,
			value TEXT NOT NULL,
			updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		)`,
		`CREATE TABLE user_settings (
			user_id INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
			settings TEXT NOT NULL DEFAULT '{}',
			updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		)`,
		`CREATE TABLE device_names (
			device_serial TEXT PRIMARY KEY,
			display_name TEXT NOT NULL,
			updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		)`,
		`CREATE TABLE device_roles (
			device_serial TEXT PRIMARY KEY,
			role TEXT NOT NULL,
			updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		)`,
		`CREATE TABLE connected_devices (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			ip_address TEXT NOT NULL,
			user_agent TEXT NOT NULL,
			request_count INTEGER NOT NULL DEFAULT 1,
			first_seen DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
			last_seen DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		)`,
		`CREATE TABLE file_content (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			serial TEXT NOT NULL DEFAULT '',
			rel_path TEXT NOT NULL,
			extracted TEXT NOT NULL,
			updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
			UNIQUE (serial, rel_path)
		)`,
	}
	for _, stmt := range fixtureDDL {
		if _, err := sqlDB.Exec(stmt); err != nil {
			sqlDB.Close()
			t.Fatalf("fixture DDL %s: %v", stmt, err)
		}
	}
	for _, statement := range seed {
		if _, err := sqlDB.Exec(statement); err != nil {
			sqlDB.Close()
			t.Fatalf("%s: %v", statement, err)
		}
	}
	if err := sqlDB.Close(); err != nil {
		t.Fatal(err)
	}
	return path
}

// populatedMultiUserSeed exercises every major domain table: accounts, auth
// keys, sessions, groups, path access, vault ciphertext, chat, calendars,
// feeds, photos, albums, music, jobs, settings, device metadata, and derived
// search tables.
var populatedMultiUserSeed = []string{
	`INSERT INTO users (id, username, password_hash, recovery_phrase_hash, auth_key_hash, is_admin, created_at)
		VALUES (7, 'ada', 'p', 'r', 'ak-ada', 1, '2026-01-02 03:04:05')`,
	`INSERT INTO users (id, username, password_hash, recovery_phrase_hash, auth_key_hash, is_admin, created_at)
		VALUES (8, 'grace', 'p2', 'r2', 'ak-grace', 0, '2026-01-03 04:05:06')`,
	`INSERT INTO sessions (token, user_id, expires_at) VALUES ('tok-ada', 7, '2026-12-31 23:59:59')`,
	`INSERT INTO sessions (token, user_id, expires_at) VALUES ('tok-grace', 8, '2026-12-31 23:59:59')`,
	`INSERT INTO groups (id, name, builtin) VALUES (10, 'family', 0)`,
	`INSERT INTO group_members (group_id, user_id) SELECT id, 7 FROM groups WHERE name = 'everyone'`,
	`INSERT INTO group_members (group_id, user_id) VALUES (10, 7), (10, 8)`,
	`INSERT INTO path_access (device_serial, rel_path, user_id, level) VALUES ('', 'docs/ada', 7, 'owner')`,
	`INSERT INTO path_access (device_serial, rel_path, group_id, level) VALUES ('', 'shared', 10, 'write')`,
	`INSERT INTO vault_keys (user_id, wrapped_by_password, salt_pw, wrapped_by_phrase, salt_rp, kdf_params)
		VALUES (7, x'00ff10', x'01', x'', x'02', '{"alg":"argon2id"}')`,
	`INSERT INTO vault_items (id, user_id, ciphertext, nonce, format_version)
		VALUES (11, 7, x'deadbeef', x'0102030405060708090a0b0c', 1)`,
	`INSERT INTO chat_channel_keys (channel_id, version, created_by)
		SELECT id, 1, 7 FROM chat_channels WHERE is_default = 1`,
	`INSERT INTO chat_messages (id, channel_id, author_id, key_version, ciphertext, nonce)
		SELECT 20, id, 7, 1, x'cafebabe', x'1112131415161718191a1b1c' FROM chat_channels WHERE is_default = 1`,
	`INSERT INTO calendar_events (id, calendar_id, title, starts_at, ends_at, created_by)
		SELECT 30, id, 'Dentist', '2026-06-01T14:00:00Z', '2026-06-01T15:00:00Z', 7 FROM calendars WHERE is_default = 1`,
	`INSERT INTO feeds (id, user_id, url, title, name)
		VALUES (40, 7, 'https://example.com/rss.xml', 'Example Feed', 'Example')`,
	`INSERT INTO feed_entries (id, feed_id, guid, title, content)
		VALUES (41, 40, 'entry-1', 'Hello World', 'Body text')`,
	`INSERT INTO photo_albums (id, name, user_id) VALUES (5, 'trips', 7)`,
	`INSERT INTO photo_albums (id, name, parent_id, user_id) VALUES (3, 'paris', 5, 7)`,
	`INSERT INTO photo_album_items (album_id, device_serial, rel_path) VALUES (3, '', 'photos/eiffel.jpg')`,
	`INSERT INTO photo_hashes (device_serial, rel_path, taken_checked) VALUES ('', 'photos/eiffel.jpg', 1)`,
	`INSERT INTO music_tracks (id, serial, rel_path, size, mtime, scanner_version, title, artist, album_artist, album, album_key, genre)
		VALUES (50, '', 'music/kind-of-blue.flac', 4096, 1700000000, 1, 'So What', 'Miles Davis', 'Miles Davis', 'Kind of Blue', 'kind of blue', 'Jazz')`,
	`INSERT INTO jobs (id, kind, name, status, params, user_id)
		VALUES (60, 'thumbnail', 'thumb-eiffel', 'completed', '{}', 7)`,
	`INSERT INTO settings (key, value) VALUES ('themeColor', '"#336699"')`,
	`INSERT INTO user_settings (user_id, settings) VALUES (7, '{"compact":true}')`,
	`INSERT INTO device_names (device_serial, display_name) VALUES ('USB-001', 'Vault Drive')`,
	`INSERT INTO device_roles (device_serial, role) VALUES ('USB-001', 'default-storage')`,
	`INSERT INTO connected_devices (ip_address, user_agent, request_count) VALUES ('192.168.1.42', 'QuarkApp/1.0', 5)`,
	`INSERT INTO file_content (serial, rel_path, extracted) VALUES ('', 'docs/ada/readme.txt', 'hello world')`,
}

// vfsMetadataDDL is vfs_metadata as SQLite migration 007 created it, before
// migration 069 dropped it.
const vfsMetadataDDL = `CREATE TABLE vfs_metadata (
	id INTEGER PRIMARY KEY AUTOINCREMENT,
	namespace TEXT NOT NULL,
	path TEXT NOT NULL,
	key TEXT NOT NULL,
	value TEXT NOT NULL,
	updated_at DATETIME NOT NULL DEFAULT (datetime('now')),
	UNIQUE (namespace, path, key)
)`

// playbackStates lists every playback_state row as user:serial:path:position:
// duration:watched@updated_at, in key order.
func playbackStates(t *testing.T, sqlDB *sql.DB) []string {
	t.Helper()
	rows, err := sqlDB.Query(`SELECT user_id, device_serial, rel_path, position_ms, duration_ms, watched, updated_at
		FROM playback_state ORDER BY user_id, device_serial, rel_path`)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	got := []string{}
	for rows.Next() {
		var userID, position, duration int64
		var serial, relPath string
		var watched bool
		var updatedAt time.Time
		if err := rows.Scan(&userID, &serial, &relPath, &position, &duration, &watched, &updatedAt); err != nil {
			t.Fatal(err)
		}
		got = append(got, fmt.Sprintf("%d:%s:%s:%d:%d:%t@%s", userID, serial, relPath, position, duration, watched,
			updatedAt.UTC().Format(time.DateTime)))
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	return got
}

// legacySQLiteFile creates an older-schema SQLite database missing newer tables
// (such as music_tracks, feeds, photo_tags, install) and missing newer columns
// added by later migrations (such as users.recovery_phrase_words,
// photo_albums.rules, photo_albums.auto_add_paused, photo_hashes.projection).
func legacySQLiteFile(t *testing.T, dir string) string {
	t.Helper()
	path := filepath.Join(dir, db.SQLiteDBFilename)
	sqlDB, err := sql.Open("sqlite", sqliteTestDSN(path))
	if err != nil {
		t.Fatal(err)
	}
	defer sqlDB.Close()

	stmts := []string{
		`CREATE TABLE schema_migrations (version INTEGER NOT NULL, dirty BOOLEAN NOT NULL)`,
		`INSERT INTO schema_migrations (version, dirty) VALUES (32, 0)`,
		`CREATE TABLE users (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			username TEXT NOT NULL UNIQUE,
			password_hash TEXT NOT NULL,
			recovery_phrase_hash TEXT NOT NULL,
			is_admin INTEGER NOT NULL DEFAULT 0,
			created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		)`,
		`CREATE TABLE sessions (
			token TEXT PRIMARY KEY,
			user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
			created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
			expires_at DATETIME NOT NULL
		)`,
		`CREATE TABLE photo_albums (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			name TEXT NOT NULL,
			parent_id INTEGER REFERENCES photo_albums(id) ON DELETE CASCADE,
			user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
			created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		)`,
		`CREATE TABLE photo_hashes (
			device_serial TEXT NOT NULL DEFAULT '',
			rel_path TEXT NOT NULL,
			taken_checked BOOLEAN NOT NULL DEFAULT 0,
			PRIMARY KEY (device_serial, rel_path)
		)`,
		// Dropped by migration 069, which moves the video playback positions
		// in it to playback_state first; nothing else in it is copied.
		vfsMetadataDDL,
		`INSERT INTO users (id, username, password_hash, recovery_phrase_hash, is_admin, created_at)
			VALUES (4, 'legacy_ada', 'p', 'r', 1, '2025-05-01 10:20:30')`,
		`INSERT INTO users (id, username, password_hash, recovery_phrase_hash) VALUES (5, 'legacy_bob', 'p', 'r')`,
		`INSERT INTO sessions (token, user_id, expires_at) VALUES ('legacy-tok', 4, '2026-12-31 00:00:00')`,
		`INSERT INTO photo_albums (id, name, user_id) VALUES (9, 'old-trips', 4)`,
		`INSERT INTO photo_hashes (device_serial, rel_path, taken_checked) VALUES ('', 'legacy.jpg', 1)`,
		`INSERT INTO vfs_metadata (namespace, path, key, value) VALUES ('files', 'a.mp4', 'extra', 'ignored')`,
		`INSERT INTO vfs_metadata (namespace, path, key, value, updated_at)
			VALUES ('files', 'movies/a.mp4', 'playback.4', '{"positionMs":61000,"durationMs":5400000,"watched":false}', '2025-06-01 12:00:00')`,
		`INSERT INTO vfs_metadata (namespace, path, key, value, updated_at)
			VALUES ('files:USB-001', 'b.mp4', 'playback.5', '{"positionMs":20,"durationMs":20,"watched":true}', '2025-06-02 08:30:00')`,
		// Neither a numeric account nor JSON, so migration 069 leaves both behind.
		`INSERT INTO vfs_metadata (namespace, path, key, value) VALUES ('files', 'c.mp4', 'playback.x', '{"positionMs":1}')`,
		`INSERT INTO vfs_metadata (namespace, path, key, value) VALUES ('files', 'd.mp4', 'playback.4', 'not json')`,
	}
	for _, stmt := range stmts {
		if _, err := sqlDB.Exec(stmt); err != nil {
			t.Fatalf("%s: %v", stmt, err)
		}
	}
	if err := sqlDB.Close(); err != nil {
		t.Fatal(err)
	}
	return path
}

// fileState is what MoveToPostgres must leave alone: the bytes and the mtime.
func fileState(t *testing.T, path string) ([]byte, time.Time) {
	t.Helper()
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	contents, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return contents, info.ModTime()
}

func requireUnchanged(t *testing.T, path string, contents []byte, modTime time.Time) {
	t.Helper()
	gotContents, gotModTime := fileState(t, path)
	if !bytes.Equal(gotContents, contents) || !gotModTime.Equal(modTime) {
		t.Fatalf("MoveToPostgres changed %s", path)
	}
}

func TestMoveToPostgres_RefusesAMissingFile(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "quark.db")
	_, err := db.MoveToPostgres(context.Background(), db.MoveToPostgresParams{SQLitePath: path, PostgresURL: "postgres://x"})
	if err == nil || !strings.Contains(err.Error(), "--sqlite") {
		t.Fatalf("MoveToPostgres on a missing file = %v, want an error naming --sqlite", err)
	}
	if _, statErr := os.Stat(path); !os.IsNotExist(statErr) {
		t.Fatalf("MoveToPostgres created %s", path)
	}
}

func TestMoveToPostgres_RefusesDirtyAndInvalidSQLite(t *testing.T) {
	t.Parallel()
	dirtyPath := sqliteFileForMove(t, `UPDATE schema_migrations SET dirty = 1`)
	contents, modTime := fileState(t, dirtyPath)
	_, err := db.MoveToPostgres(context.Background(), db.MoveToPostgresParams{SQLitePath: dirtyPath, PostgresURL: "postgres://x"})
	if err == nil || !strings.Contains(err.Error(), "dirty") {
		t.Fatalf("MoveToPostgres on dirty SQLite = %v, want a refusal naming dirty", err)
	}
	requireUnchanged(t, dirtyPath, contents, modTime)

	garbagePath := filepath.Join(t.TempDir(), "quark.db")
	if err := os.WriteFile(garbagePath, []byte("not-sqlite"), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := db.MoveToPostgres(context.Background(), db.MoveToPostgresParams{SQLitePath: garbagePath, PostgresURL: "postgres://x"}); err == nil ||
		!strings.Contains(err.Error(), "not a valid SQLite") {
		t.Fatalf("MoveToPostgres on invalid file = %v, want invalid SQLite error", err)
	}
}

// TestPopulatedAndLegacyFixturesAreValidSQLite validates that the SQLite
// fixtures used by the PostgreSQL end-to-end tests stay valid even on runs
// without a live PostgreSQL server.
func TestPopulatedAndLegacyFixturesAreValidSQLite(t *testing.T) {
	t.Parallel()
	popPath := sqliteFileForMove(t, populatedMultiUserSeed...)
	if _, err := os.Stat(popPath); err != nil {
		t.Fatal(err)
	}
	legPath := legacySQLiteFile(t, t.TempDir())
	if _, err := os.Stat(legPath); err != nil {
		t.Fatal(err)
	}
}

func TestMoveToPostgres_CopiesEveryRow(t *testing.T) {
	t.Parallel()
	databaseURL := dbtest.PostgresURL(t)
	path := sqliteFileForMove(t,
		`INSERT INTO users (id, username, password_hash, recovery_phrase_hash, is_admin, created_at)
			VALUES (7, 'ada', 'p', 'r', 1, '2026-01-02 03:04:05')`,
		`INSERT INTO sessions (token, user_id, expires_at) VALUES ('t1', 7, '2026-12-31 23:59:59')`,
		`INSERT INTO photo_albums (id, name, user_id) VALUES (5, 'trips', 7)`,
		// A child whose id is lower than its parent's.
		`INSERT INTO photo_albums (id, name, parent_id, user_id) VALUES (3, 'paris', 5, 7)`,
		`INSERT INTO vault_keys (user_id, wrapped_by_password, salt_pw, kdf_params) VALUES (7, x'00ff10', x'01', '{}')`,
		// An empty NOT NULL blob and an empty nullable one, which the driver scans as nil slices.
		`INSERT INTO users (id, username, password_hash, recovery_phrase_hash) VALUES (8, 'eve', 'p', 'r')`,
		`INSERT INTO vault_keys (user_id, wrapped_by_password, salt_pw, wrapped_by_phrase, salt_rp, kdf_params)
			VALUES (8, x'', x'01', x'', x'01', '{}')`,
		`INSERT INTO photo_hashes (device_serial, rel_path, taken_checked) VALUES ('', 'a.jpg', 1)`,
		`INSERT INTO group_members (group_id, user_id) SELECT id, 7 FROM groups WHERE name = 'everyone'`,
		`INSERT INTO file_content (serial, rel_path, extracted) VALUES ('', 'a.txt', 'hello')`,
	)
	contents, modTime := fileState(t, path)
	result, err := db.MoveToPostgres(context.Background(), db.MoveToPostgresParams{SQLitePath: path, PostgresURL: databaseURL})
	if err != nil {
		t.Fatalf("MoveToPostgres: %v", err)
	}
	requireUnchanged(t, path, contents, modTime)

	counts := map[string]int64{}
	checksums := map[string]string{}
	for _, table := range result.Tables {
		counts[table.Table] = table.Rows
		checksums[table.Table] = table.Checksum
		if !table.Rebuilt && !table.Skipped && !table.Backfilled && len(table.Checksum) != 64 {
			t.Errorf("%s: expected 64-char SHA-256 checksum, got %q", table.Table, table.Checksum)
		}
		if table.Rebuilt && table.Checksum != "" {
			t.Errorf("%s: rebuilt table should have empty checksum, got %q", table.Table, table.Checksum)
		}
	}
	for table, want := range map[string]int64{
		"users": 2, "sessions": 1, "photo_albums": 2, "vault_keys": 2, "photo_hashes": 1,
		"group_members": 1, "groups": 1, "install": 1, "file_content": 0,
	} {
		if counts[table] != want {
			t.Errorf("%s: moved %d rows, want %d", table, counts[table], want)
		}
	}
	if checksums["users"] == "" || checksums["vault_keys"] == "" {
		t.Fatalf("missing checksums for copied tables: users=%q vault_keys=%q", checksums["users"], checksums["vault_keys"])
	}

	target, err := db.ConnectToPostgres(databaseURL)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { target.Db.Close() })

	var createdAt time.Time
	var isAdmin int64
	if err := target.Db.QueryRow(`SELECT created_at, is_admin FROM users WHERE id = 7`).Scan(&createdAt, &isAdmin); err != nil {
		t.Fatal(err)
	}
	if want := time.Date(2026, 1, 2, 3, 4, 5, 0, time.UTC); !createdAt.Equal(want) || isAdmin != 1 {
		t.Errorf("users row = %v, %d; want %v, 1", createdAt, isAdmin, want)
	}
	var wrapped []byte
	if err := target.Db.QueryRow(`SELECT wrapped_by_password FROM vault_keys WHERE user_id = 7`).Scan(&wrapped); err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(wrapped, []byte{0x00, 0xff, 0x10}) {
		t.Errorf("vault_keys.wrapped_by_password = %x, want 00ff10", wrapped)
	}
	var emptyPassword, emptyPhrase []byte
	if err := target.Db.QueryRow(`SELECT wrapped_by_password, wrapped_by_phrase FROM vault_keys WHERE user_id = 8`).
		Scan(&emptyPassword, &emptyPhrase); err != nil {
		t.Fatal(err)
	}
	if emptyPassword == nil || len(emptyPassword) != 0 || emptyPhrase == nil || len(emptyPhrase) != 0 {
		t.Errorf("empty blobs read back as %#v, %#v; want empty bytea, not NULL", emptyPassword, emptyPhrase)
	}
	// The source has migration 061's location columns, so its photos were
	// read for their position already and stay checked (#5124).
	var takenChecked bool
	if err := target.Db.QueryRow(`SELECT taken_checked FROM photo_hashes`).Scan(&takenChecked); err != nil || !takenChecked {
		t.Errorf("photo_hashes.taken_checked = %v, %v; want true", takenChecked, err)
	}
	for _, table := range result.Tables {
		if table.Table == "photo_hashes" && len(table.Upgraded) != 0 {
			t.Errorf("photo_hashes = %+v, want copied without an upgrade", table)
		}
	}

	sqliteDB, err := sql.Open("sqlite", sqliteTestDSN("file:"+path+"?mode=ro"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { sqliteDB.Close() })
	var sqliteInstall, postgresInstall string
	if err := sqliteDB.QueryRow(`SELECT install_id FROM install`).Scan(&sqliteInstall); err != nil {
		t.Fatal(err)
	}
	if err := target.Db.QueryRow(`SELECT install_id FROM install`).Scan(&postgresInstall); err != nil {
		t.Fatal(err)
	}
	if sqliteInstall != postgresInstall {
		t.Errorf("install id = %q on PostgreSQL, want SQLite's %q", postgresInstall, sqliteInstall)
	}

	// The identity sequence is past the copied ids, so the next insert works.
	var nextID int64
	if err := target.Db.QueryRow(
		`INSERT INTO users (username, password_hash, recovery_phrase_hash) VALUES ('bob', 'p', 'r') RETURNING id`,
	).Scan(&nextID); err != nil || nextID <= 8 {
		t.Fatalf("insert after the move = %d, %v; want an id past 8", nextID, err)
	}

	// The database is in use now, so a second run is refused and changes nothing.
	if _, err := db.MoveToPostgres(context.Background(), db.MoveToPostgresParams{SQLitePath: path, PostgresURL: databaseURL}); err == nil ||
		!strings.Contains(err.Error(), "already has") {
		t.Fatalf("second MoveToPostgres = %v, want a refusal", err)
	}
	var users int64
	if err := target.Db.QueryRow(`SELECT COUNT(*) FROM users`).Scan(&users); err != nil || users != 3 {
		t.Fatalf("users after the refused run = %d, %v; want 3", users, err)
	}
}

func TestMoveToPostgres_MigratesLegacySQLiteSchema(t *testing.T) {
	t.Parallel()
	databaseURL := dbtest.PostgresURL(t)
	dataDir := t.TempDir()
	path := legacySQLiteFile(t, dataDir)
	origBytes, _ := fileState(t, path)

	res, err := db.AutoMigrateSQLiteToPostgres(context.Background(), db.AutoMigrateParams{
		DataDir:     dataDir,
		PostgresURL: databaseURL,
	})
	if err != nil {
		t.Fatalf("AutoMigrateSQLiteToPostgres on legacy schema: %v", err)
	}
	if res.Action != db.AutoMigrateCompleted {
		t.Fatalf("Action = %q, want %q", res.Action, db.AutoMigrateCompleted)
	}
	backupBytes, err := os.ReadFile(res.ArchivedPath)
	if err != nil || !bytes.Equal(backupBytes, origBytes) {
		t.Fatalf("archived legacy quark.db does not match original: err=%v", err)
	}

	pg, err := db.ConnectToPostgres(databaseURL)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { pg.Db.Close() })

	// Newer columns omitted from the legacy SQLite table must receive PostgreSQL defaults.
	var username string
	var recoveryWords int64
	if err := pg.Db.QueryRow(`SELECT username, recovery_phrase_words FROM users WHERE id = 4`).Scan(&username, &recoveryWords); err != nil {
		t.Fatal(err)
	}
	if username != "legacy_ada" || recoveryWords != 0 {
		t.Errorf("legacy user = (%q, %d), want ('legacy_ada', 0)", username, recoveryWords)
	}

	var autoAddPaused bool
	if err := pg.Db.QueryRow(`SELECT auto_add_paused FROM photo_albums WHERE id = 9`).Scan(&autoAddPaused); err != nil {
		t.Fatal(err)
	}
	if autoAddPaused {
		t.Error("expected photo_albums.auto_add_paused default false")
	}

	// Unreferenced seed tables absent from legacy SQLite (like install) must retain their seeded row.
	var installCount int64
	if err := pg.Db.QueryRow(`SELECT COUNT(*) FROM install`).Scan(&installCount); err != nil || installCount != 1 {
		t.Errorf("install seed count = %d, %v; want 1", installCount, err)
	}

	// A SQLite file from before migration 080 has no user_app_grants, and the
	// migration's backfill ran before any account arrived, so the move grants
	// every app to every account itself (#5122). Migration 088's backfill of
	// calendar_link_keys is the same shape.
	var grants, grantedUsers int64
	if err := pg.Db.QueryRow(`SELECT COUNT(*), COUNT(DISTINCT user_id) FROM user_app_grants`).Scan(&grants, &grantedUsers); err != nil {
		t.Fatal(err)
	}
	if want := int64(2 * len(db.AppsGrantedOnUpgrade)); grants != want || grantedUsers != 2 {
		t.Errorf("user_app_grants = %d rows over %d users, want %d over 2", grants, grantedUsers, want)
	}
	var linkKeys int64
	if err := pg.Db.QueryRow(`SELECT COUNT(*) FROM calendar_link_keys WHERE selector IS NULL`).Scan(&linkKeys); err != nil || linkKeys != 2 {
		t.Errorf("calendar_link_keys = %d, %v; want 2 rows without a key", linkKeys, err)
	}
	for _, table := range res.Receipt.Tables {
		if table.Table == "user_app_grants" && (!table.Backfilled || table.Skipped || table.Rows != grants) {
			t.Errorf("receipt for user_app_grants = %+v, want backfilled with %d rows", table, grants)
		}
	}
	// Every account holds every app, the default until one is set, so every
	// account follows it (#5132).
	var customized int64
	if err := pg.Db.QueryRow(`SELECT COUNT(*) FROM users WHERE apps_customized`).Scan(&customized); err != nil || customized != 0 {
		t.Errorf("customized accounts = %d, %v; want 0", customized, err)
	}

	// A SQLite file from before migration 061 has no location columns, and
	// the migration's reset of taken_checked ran before any photo arrived,
	// so the move resets it itself and the photo is read for its position
	// (#5124).
	var takenChecked bool
	if err := pg.Db.QueryRow(`SELECT taken_checked FROM photo_hashes WHERE rel_path = 'legacy.jpg'`).Scan(&takenChecked); err != nil || takenChecked {
		t.Errorf("photo_hashes.taken_checked = %v, %v; want false", takenChecked, err)
	}

	// A SQLite file from before migration 069 keeps video playback positions
	// in vfs_metadata, which PostgreSQL does not have, so the move reads them
	// from the source as the migration does (#5125).
	if got, want := playbackStates(t, pg.Db), []string{
		"4::movies/a.mp4:61000:5400000:false@2025-06-01 12:00:00",
		"5:USB-001:b.mp4:20:20:true@2025-06-02 08:30:00",
	}; !slices.Equal(got, want) {
		t.Errorf("playback_state = %v, want %v", got, want)
	}
	for _, table := range res.Receipt.Tables {
		if table.Table == "playback_state" && (!table.Backfilled || table.Skipped || table.Rows != 2) {
			t.Errorf("receipt for playback_state = %+v, want backfilled with 2 rows", table)
		}
		if table.Table == "photo_hashes" && (!slices.Equal(table.Upgraded, []string{"061_photo_location"}) || len(table.Checksum) != 64) {
			t.Errorf("receipt for photo_hashes = %+v, want copied, verified and upgraded by 061_photo_location", table)
		}
	}
}

// TestMoveToPostgres_KeepsAppGrantsFromSQLite copies a source that has
// user_app_grants as it is, an account an admin left with none included
// (#5122).
func TestMoveToPostgres_KeepsAppGrantsFromSQLite(t *testing.T) {
	t.Parallel()
	databaseURL := dbtest.PostgresURL(t)
	path := sqliteFileForMove(t,
		`CREATE TABLE user_app_grants (
			user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
			app_id TEXT NOT NULL,
			PRIMARY KEY (user_id, app_id)
		)`,
		`INSERT INTO users (id, username, password_hash, recovery_phrase_hash, is_admin) VALUES (7, 'ada', 'p', 'r', 1)`,
		`INSERT INTO users (id, username, password_hash, recovery_phrase_hash) VALUES (8, 'eve', 'p', 'r')`,
		`INSERT INTO user_app_grants (user_id, app_id) VALUES (7, 'files')`,
	)
	result, err := db.MoveToPostgres(context.Background(), db.MoveToPostgresParams{SQLitePath: path, PostgresURL: databaseURL})
	if err != nil {
		t.Fatalf("MoveToPostgres: %v", err)
	}
	pg, err := db.ConnectToPostgres(databaseURL)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { pg.Db.Close() })

	rows, err := pg.Db.Query(`SELECT user_id, app_id FROM user_app_grants ORDER BY user_id, app_id`)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var got []string
	for rows.Next() {
		var userID int64
		var appID string
		if err := rows.Scan(&userID, &appID); err != nil {
			t.Fatal(err)
		}
		got = append(got, fmt.Sprintf("%d:%s", userID, appID))
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	if want := []string{"7:feeds", "7:files", "7:music", "7:videos"}; !slices.Equal(got, want) {
		t.Errorf("user_app_grants = %v, want %v", got, want)
	}
	for _, table := range result.Tables {
		if table.Table == "user_app_grants" && (table.Backfilled || table.Skipped || len(table.Checksum) != 64 ||
			!slices.Equal(table.Upgraded, []string{"104_user_apps_customized", "126_grant_music_videos_feeds"})) {
			t.Errorf("user_app_grants = %+v, want copied, verified and upgraded by 104 and 112", table)
		}
	}
	// Neither holds every app, so both keep their own rather than follow the
	// default (#5132).
	var customized int64
	if err := pg.Db.QueryRow(`SELECT COUNT(*) FROM users WHERE apps_customized`).Scan(&customized); err != nil || customized != 2 {
		t.Errorf("customized accounts = %d, %v; want 2", customized, err)
	}
}

// TestMoveToPostgres_KeepsPlaybackStateFromSQLite copies a source that has
// playback_state as it is, and reads nothing from a vfs_metadata left beside
// it (#5125).
func TestMoveToPostgres_KeepsPlaybackStateFromSQLite(t *testing.T) {
	t.Parallel()
	databaseURL := dbtest.PostgresURL(t)
	path := sqliteFileForMove(t,
		`CREATE TABLE playback_state (
			user_id INTEGER NOT NULL,
			device_serial TEXT NOT NULL DEFAULT '',
			rel_path TEXT NOT NULL,
			position_ms INTEGER NOT NULL DEFAULT 0,
			duration_ms INTEGER NOT NULL DEFAULT 0,
			watched BOOLEAN NOT NULL DEFAULT 0,
			updated_at DATETIME NOT NULL DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')),
			PRIMARY KEY (user_id, device_serial, rel_path)
		)`,
		vfsMetadataDDL,
		`INSERT INTO playback_state (user_id, device_serial, rel_path, position_ms, duration_ms, watched, updated_at)
			VALUES (7, '', 'movies/a.mp4', 1000, 2000, 0, '2026-03-04 05:06:07')`,
		`INSERT INTO vfs_metadata (namespace, path, key, value)
			VALUES ('files', 'movies/b.mp4', 'playback.7', '{"positionMs":5,"durationMs":9,"watched":false}')`,
	)
	result, err := db.MoveToPostgres(context.Background(), db.MoveToPostgresParams{SQLitePath: path, PostgresURL: databaseURL})
	if err != nil {
		t.Fatalf("MoveToPostgres: %v", err)
	}
	pg, err := db.ConnectToPostgres(databaseURL)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { pg.Db.Close() })

	if got, want := playbackStates(t, pg.Db), []string{"7::movies/a.mp4:1000:2000:false@2026-03-04 05:06:07"}; !slices.Equal(got, want) {
		t.Errorf("playback_state = %v, want %v", got, want)
	}
	for _, table := range result.Tables {
		if table.Table == "playback_state" && (table.Backfilled || table.Skipped || len(table.Checksum) != 64) {
			t.Errorf("playback_state = %+v, want copied and verified", table)
		}
	}
}

// TestMoveToPostgres_AddsChatPermissionsAnOlderSQLiteFileLacks moves sources
// from before migration 047, between 047 and 049, and after both (#5126).
// Each adds a permission bit to the chat permission sets that exist when it
// runs, and adds no column a source could lack, so the move reads the
// source's schema_migrations version: SQLite's migrations 047 and 049 are the
// PostgreSQL ones, added under the same numbers in the same commits.
func TestMoveToPostgres_AddsChatPermissionsAnOlderSQLiteFileLacks(t *testing.T) {
	t.Parallel()
	// Account 7 is a Member before 047 (read, send, react), 8 a Moderator
	// before 047 (239 without attach_files), 9 can only read, 10 holds all of
	// Moderator's bits before 049, and 11 can send but not attach.
	before := map[int64]int64{7: 7, 8: 111, 9: 1, 10: 239, 11: 3}
	for _, tc := range []struct {
		version  int64
		want     map[int64]int64
		upgraded []string
	}{
		{46, map[int64]int64{7: 7 | 128, 8: 111 | 128 | 256, 9: 1, 10: 239 | 256, 11: 3 | 128},
			[]string{"047_chat_attachments", "049_chat_mention_everyone"}},
		// After 047, a set that can send without attaching was left that way
		// on purpose.
		{48, map[int64]int64{7: 7, 8: 111, 9: 1, 10: 239 | 256, 11: 3}, []string{"049_chat_mention_everyone"}},
		{69, before, nil},
	} {
		t.Run(fmt.Sprint(tc.version), func(t *testing.T) {
			databaseURL := dbtest.PostgresURL(t)
			seed := []string{
				fmt.Sprintf(`UPDATE schema_migrations SET version = %d`, tc.version),
				`CREATE TABLE chat_channel_members (
					id INTEGER PRIMARY KEY AUTOINCREMENT,
					channel_id INTEGER NOT NULL REFERENCES chat_channels (id) ON DELETE CASCADE,
					user_id INTEGER REFERENCES users (id) ON DELETE CASCADE,
					group_id INTEGER REFERENCES groups (id) ON DELETE CASCADE,
					permissions INTEGER NOT NULL CHECK (permissions > 0),
					CHECK ((user_id IS NULL) <> (group_id IS NULL))
				)`,
			}
			for userID, perms := range before {
				seed = append(seed,
					fmt.Sprintf(`INSERT INTO users (id, username, password_hash, recovery_phrase_hash) VALUES (%d, 'u%d', 'p', 'r')`, userID, userID),
					fmt.Sprintf(`INSERT INTO chat_channel_members (channel_id, user_id, permissions)
						SELECT id, %d, %d FROM chat_channels WHERE is_default = 1`, userID, perms))
			}
			result, err := db.MoveToPostgres(context.Background(), db.MoveToPostgresParams{
				SQLitePath: sqliteFileForMove(t, seed...), PostgresURL: databaseURL,
			})
			if err != nil {
				t.Fatalf("MoveToPostgres: %v", err)
			}
			pg, err := db.ConnectToPostgres(databaseURL)
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { pg.Db.Close() })

			rows, err := pg.Db.Query(`SELECT user_id, permissions FROM chat_channel_members`)
			if err != nil {
				t.Fatal(err)
			}
			defer rows.Close()
			got := map[int64]int64{}
			for rows.Next() {
				var userID, perms int64
				if err := rows.Scan(&userID, &perms); err != nil {
					t.Fatal(err)
				}
				got[userID] = perms
			}
			if err := rows.Err(); err != nil {
				t.Fatal(err)
			}
			for userID, want := range tc.want {
				if got[userID] != want {
					t.Errorf("account %d: permissions = %d, want %d", userID, got[userID], want)
				}
			}
			for _, table := range result.Tables {
				if table.Table == "chat_channel_members" && (!slices.Equal(table.Upgraded, tc.upgraded) || len(table.Checksum) != 64) {
					t.Errorf("chat_channel_members = %+v, want copied, verified and upgraded by %v", table, tc.upgraded)
				}
			}
		})
	}
}

func TestAutoMigrateSQLiteToPostgres_EndToEndPopulatedMultiUserAndSearch(t *testing.T) {
	t.Parallel()
	databaseURL := dbtest.PostgresURL(t)
	ctx := context.Background()

	srcPath := sqliteFileForMove(t, populatedMultiUserSeed...)
	dataDir := t.TempDir()
	sqlitePath := filepath.Join(dataDir, db.SQLiteDBFilename)
	origBytes, err := os.ReadFile(srcPath)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(sqlitePath, origBytes, 0600); err != nil {
		t.Fatal(err)
	}

	res, err := db.AutoMigrateSQLiteToPostgres(ctx, db.AutoMigrateParams{
		DataDir:     dataDir,
		PostgresURL: databaseURL,
	})
	if err != nil {
		t.Fatalf("AutoMigrateSQLiteToPostgres: %v", err)
	}
	if res.Action != db.AutoMigrateCompleted {
		t.Fatalf("Action = %q, want %q", res.Action, db.AutoMigrateCompleted)
	}
	if _, err := os.Stat(sqlitePath); !os.IsNotExist(err) {
		t.Fatal("expected quark.db to be archived after migration")
	}
	archivedBytes, err := os.ReadFile(filepath.Join(dataDir, db.SQLiteBackupFilename))
	if err != nil || !bytes.Equal(archivedBytes, origBytes) {
		t.Fatalf("archived quark.db mismatch: err=%v", err)
	}

	receiptBytes, err := os.ReadFile(filepath.Join(dataDir, db.SQLiteReceiptFilename))
	if err != nil {
		t.Fatalf("read sidecar receipt: %v", err)
	}
	var receipt db.SQLiteMigrationReceipt
	if err := json.Unmarshal(receiptBytes, &receipt); err != nil {
		t.Fatalf("unmarshal sidecar receipt: %v", err)
	}
	if receipt.TotalRows == 0 || receipt.SourceFingerprint == "" {
		t.Fatalf("invalid receipt: %+v", receipt)
	}

	// Second boot must be a no-op.
	res2, err := db.AutoMigrateSQLiteToPostgres(ctx, db.AutoMigrateParams{
		DataDir:     dataDir,
		PostgresURL: databaseURL,
	})
	if err != nil || res2.Action != db.AutoMigrateNoOp {
		t.Fatalf("second boot = %+v, %v; want AutoMigrateNoOp", res2, err)
	}

	pg, err := db.ConnectToPostgres(databaseURL)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { pg.Db.Close() })

	// Verify music full-text search works immediately on PostgreSQL after migration.
	matches, err := db.SearchMusicTracks(ctx, pg.Db, db.SearchMusicParams{Query: "Miles Davis", Limit: 10})
	if err != nil {
		t.Fatalf("SearchMusicTracks on migrated PostgreSQL: %v", err)
	}
	if len(matches) != 1 || matches[0].Track.Title != "So What" {
		t.Fatalf("SearchMusicTracks = %+v, want 1 match for 'So What'", matches)
	}

	// Verify every settings row (including sqliteMigrationReceipt) is valid JSON so settingsutil.Load succeeds.
	rows, err := pg.Queries.ListSettings(ctx)
	if err != nil {
		t.Fatalf("ListSettings: %v", err)
	}
	rawSettings := map[string]json.RawMessage{}
	for _, r := range rows {
		rawSettings[r.Key] = json.RawMessage(r.Value)
	}
	if _, err := json.Marshal(rawSettings); err != nil {
		t.Fatalf("settings table contains invalid JSON after migration: %v", err)
	}
	if _, ok := rawSettings[db.SQLiteMigrationReceiptSettingKey]; !ok {
		t.Fatalf("missing %s row in PostgreSQL settings", db.SQLiteMigrationReceiptSettingKey)
	}
	if string(rawSettings["themeColor"]) != `"#336699"` {
		t.Fatalf("themeColor setting = %s, want \"#336699\"", string(rawSettings["themeColor"]))
	}
}

func TestAutoMigrateSQLiteToPostgres_RealPostgresCrashAfterCommitRecovery(t *testing.T) {
	t.Parallel()
	databaseURL := dbtest.PostgresURL(t)
	ctx := context.Background()

	srcPath := sqliteFileForMove(t,
		`INSERT INTO users (id, username, password_hash, recovery_phrase_hash, is_admin) VALUES (7, 'ada', 'p', 'r', 1)`,
	)
	dataDir := t.TempDir()
	sqlitePath := filepath.Join(dataDir, db.SQLiteDBFilename)
	origBytes, err := os.ReadFile(srcPath)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(sqlitePath, origBytes, 0600); err != nil {
		t.Fatal(err)
	}

	// Simulate crash right after PostgreSQL COMMIT (data + receipt committed,
	// but sidecar receipt and quark.db archive rename never ran).
	if _, err := db.MoveToPostgres(ctx, db.MoveToPostgresParams{
		SQLitePath:    sqlitePath,
		PostgresURL:   databaseURL,
		RecordReceipt: true,
	}); err != nil {
		t.Fatalf("initial MoveToPostgres: %v", err)
	}

	// Next boot must detect the matching receipt in PostgreSQL and finish
	// archiving quark.db without failing on "already has 1 account(s)".
	res, err := db.AutoMigrateSQLiteToPostgres(ctx, db.AutoMigrateParams{
		DataDir:     dataDir,
		PostgresURL: databaseURL,
	})
	if err != nil {
		t.Fatalf("recovery AutoMigrateSQLiteToPostgres: %v", err)
	}
	if res.Action != db.AutoMigrateRecoveredArchive {
		t.Fatalf("Action = %q, want %q", res.Action, db.AutoMigrateRecoveredArchive)
	}
	if _, err := os.Stat(sqlitePath); !os.IsNotExist(err) {
		t.Fatal("expected quark.db to be archived on recovery boot")
	}
	backupBytes, err := os.ReadFile(filepath.Join(dataDir, db.SQLiteBackupFilename))
	if err != nil || !bytes.Equal(backupBytes, origBytes) {
		t.Fatalf("archived quark.db mismatch on recovery: err=%v", err)
	}
	if _, err := os.Stat(filepath.Join(dataDir, db.SQLiteReceiptFilename)); err != nil {
		t.Fatalf("expected sidecar receipt on recovery: %v", err)
	}

	pg, err := db.ConnectToPostgres(databaseURL)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { pg.Db.Close() })
	var users int64
	if err := pg.Db.QueryRow(`SELECT COUNT(*) FROM users`).Scan(&users); err != nil || users != 1 {
		t.Fatalf("users after recovery = %d, %v; want 1", users, err)
	}
}

func TestMoveToPostgres_RefusesAnAccountBeforeMigrating(t *testing.T) {
	t.Parallel()
	databaseURL := dbtest.PostgresURL(t)
	target, err := db.ConnectToPostgres(databaseURL)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { target.Db.Close() })
	// An install that is in use and behind this build's migrations.
	if _, err := target.Db.Exec(`INSERT INTO users (username, password_hash, recovery_phrase_hash) VALUES ('ada', 'p', 'r')`); err != nil {
		t.Fatal(err)
	}
	if _, err := target.Db.Exec(`DELETE FROM quark_migrations WHERE version = (SELECT MAX(version) FROM quark_migrations)`); err != nil {
		t.Fatal(err)
	}
	var version int64
	if err := target.Db.QueryRow(`SELECT MAX(version) FROM quark_migrations`).Scan(&version); err != nil {
		t.Fatal(err)
	}

	path := sqliteFileForMove(t)
	if _, err := db.MoveToPostgres(context.Background(), db.MoveToPostgresParams{SQLitePath: path, PostgresURL: databaseURL}); err == nil ||
		!strings.Contains(err.Error(), "already has 1 account") {
		t.Fatalf("MoveToPostgres = %v, want a refusal naming the account", err)
	}
	var gotVersion, users int64
	if err := target.Db.QueryRow(`SELECT MAX(version) FROM quark_migrations`).Scan(&gotVersion); err != nil {
		t.Fatal(err)
	}
	if gotVersion != version {
		t.Errorf("quark_migrations max version after the refusal = %d, want %d", gotVersion, version)
	}
	if err := target.Db.QueryRow(`SELECT COUNT(*) FROM users`).Scan(&users); err != nil || users != 1 {
		t.Errorf("users after the refusal = %d, %v; want 1", users, err)
	}
}

// TestMoveToPostgres_SimulatedPreCommitAndChecksumRollback verifies real
// PostgreSQL transaction rollback when either verification detects a mismatch
// or an interruption occurs immediately before COMMIT.
func TestMoveToPostgres_SimulatedPreCommitAndChecksumRollback(t *testing.T) {
	t.Parallel()
	databaseURL := dbtest.PostgresURL(t)
	ctx := context.Background()

	sqlitePath := sqliteFileForMove(t,
		`INSERT INTO users (id, username, password_hash, recovery_phrase_hash, is_admin) VALUES (7, 'ada', 'p', 'r', 1)`,
	)

	// 1. Corrupt a row in PostgreSQL right before checksum verification:
	//    verification must fail and roll back everything.
	_, err := db.MoveToPostgresWithHooks(ctx, db.MoveToPostgresParams{
		SQLitePath:    sqlitePath,
		PostgresURL:   databaseURL,
		RecordReceipt: true,
	}, db.MoveTestHooks{
		BeforeVerify: func(ctx context.Context, conn *sql.Conn, table string) error {
			if table == "users" {
				_, err := conn.ExecContext(ctx, `UPDATE users SET username = 'corrupted' WHERE id = 7`)
				return err
			}
			return nil
		},
	})
	if err == nil || !strings.Contains(err.Error(), "checksum mismatch") {
		t.Fatalf("corrupted copy = %v, want checksum mismatch error", err)
	}

	pg, err := db.ConnectToPostgres(databaseURL)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { pg.Db.Close() })
	var users int64
	if err := pg.Db.QueryRow(`SELECT COUNT(*) FROM users`).Scan(&users); err != nil || users != 0 {
		t.Fatalf("users after checksum-mismatch rollback = %d, %v; want 0", users, err)
	}
	if receipt, err := db.ReadPostgresMigrationReceiptForTest(ctx, databaseURL); err != nil || receipt != nil {
		t.Fatalf("receipt after rollback = %+v, %v; want nil", receipt, err)
	}

	// 2. Simulate an abrupt interruption right before COMMIT: everything
	//    (including the receipt row) must roll back so a subsequent retry succeeds.
	sentinel := errors.New("simulated power cut before commit")
	_, err = db.MoveToPostgresWithHooks(ctx, db.MoveToPostgresParams{
		SQLitePath:    sqlitePath,
		PostgresURL:   databaseURL,
		RecordReceipt: true,
	}, db.MoveTestHooks{
		BeforeCommit: func(context.Context, *sql.Conn) error {
			return sentinel
		},
	})
	if !errors.Is(err, sentinel) {
		t.Fatalf("pre-commit failure = %v, want sentinel", err)
	}
	if err := pg.Db.QueryRow(`SELECT COUNT(*) FROM users`).Scan(&users); err != nil || users != 0 {
		t.Fatalf("users after pre-commit rollback = %d, %v; want 0", users, err)
	}
	if receipt, err := db.ReadPostgresMigrationReceiptForTest(ctx, databaseURL); err != nil || receipt != nil {
		t.Fatalf("receipt after pre-commit rollback = %+v, %v; want nil", receipt, err)
	}

	// 3. Clean retry succeeds and commits both data and receipt.
	res, err := db.MoveToPostgres(ctx, db.MoveToPostgresParams{
		SQLitePath:    sqlitePath,
		PostgresURL:   databaseURL,
		RecordReceipt: true,
	})
	if err != nil {
		t.Fatalf("retry MoveToPostgres: %v", err)
	}
	if res.Receipt == nil || res.Receipt.SourceFingerprint == "" {
		t.Fatalf("expected committed receipt, got %+v", res.Receipt)
	}
	if err := pg.Db.QueryRow(`SELECT COUNT(*) FROM users`).Scan(&users); err != nil || users != 1 {
		t.Fatalf("users after retry = %d, %v; want 1", users, err)
	}
}
