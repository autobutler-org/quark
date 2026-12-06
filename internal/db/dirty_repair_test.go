package db

import (
	"database/sql"
	"os"
	"path/filepath"
	"testing"

	"github.com/golang-migrate/migrate/v4"
	"github.com/golang-migrate/migrate/v4/database/sqlite"
	_ "modernc.org/sqlite"
)

func TestInterpretDirtyProbe(t *testing.T) {
	const ddl = "CREATE TABLE photo_backup_devices (id INTEGER PRIMARY KEY);"
	const writes = ddl + "\nINSERT INTO photo_backup_devices (id) VALUES (1);"

	applied := errString("table photo_backup_devices already exists")
	column := errString("duplicate column name: motion_video_bytes")
	other := errString("no such table: settings")

	if got := interpretDirtyProbe(ddl, nil); got != dirtyRewind {
		t.Errorf("clean replay of a migration that does not write rows = %v, want rewind", got)
	}
	if got := interpretDirtyProbe(writes, nil); got != dirtyLeave {
		t.Errorf("clean replay of a migration that writes rows = %v, want leave", got)
	}
	if got := interpretDirtyProbe(writes, applied); got != dirtyClear {
		t.Errorf("already applied, even when the file writes rows = %v, want clear", got)
	}
	if got := interpretDirtyProbe(ddl, column); got != dirtyClear {
		t.Errorf("duplicate column = %v, want clear", got)
	}
	if got := interpretDirtyProbe(ddl, other); got != dirtyLeave {
		t.Errorf("unrecognized error = %v, want leave", got)
	}
}

type errString string

func (e errString) Error() string { return string(e) }

func TestMigrationWritesRowsIgnoresTriggersAndClauses(t *testing.T) {
	for _, tc := range []struct {
		name string
		sql  string
		want bool
	}{
		{"create table", "CREATE TABLE t (id INTEGER);", false},
		{"insert", "INSERT INTO t (id) VALUES (1);", true},
		{"on delete", "CREATE TABLE t (user_id INTEGER REFERENCES users (id) ON DELETE CASCADE);", false},
		{"trigger", "CREATE TRIGGER tr AFTER DELETE ON t BEGIN\n    DELETE FROM other WHERE id = OLD.id;\nEND;", false},
		{"trigger then update", "CREATE TRIGGER tr AFTER INSERT ON t BEGIN\n    DELETE FROM other;\nEND;\nUPDATE t SET id = 1;", true},
		{"comment", "-- UPDATE t SET id = 1;\nCREATE TABLE t (id INTEGER);", false},
		{"function body", "CREATE FUNCTION f() RETURNS void AS $$\nBEGIN\n    DELETE FROM t;\nEND;\n$$ LANGUAGE plpgsql;", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := migrationWritesRows(tc.sql); got != tc.want {
				t.Errorf("migrationWritesRows = %v, want %v", got, tc.want)
			}
		})
	}
}

func TestProbeMigrationRollsBack(t *testing.T) {
	conn, _ := openSchemaTestDBAt(t)
	probeErr, err := probeMigration(conn, `CREATE TABLE probe_should_not_land (id INTEGER);`)
	if err != nil || probeErr != nil {
		t.Fatalf("probe: %v, %v", err, probeErr)
	}
	if hasTable(t, conn, "probe_should_not_land") {
		t.Fatal("the replay committed; it has to roll back")
	}
}

// A dirty stamp one past what is applied, on a migration that only adds
// tables, is the other half of the bookkeeping gap: the flag committed and
// the body did not. Startup moves the stamp back and applies the migration.
func TestInitSchemaReappliesADirtyMigrationThatDidNotLand(t *testing.T) {
	conn, _ := openSchemaTestDBAt(t)
	// 059 only creates tables, so a clean replay means it never landed.
	migrateSQLiteTo(t, conn, 58)
	stampSchemaVersion(t, conn, 59, true)

	if err := initSchema(&DatabaseSqlc{Db: conn}); err != nil {
		t.Fatalf("initSchema: %v", err)
	}
	version, dirty := readSchemaVersion(t, conn)
	if want := latestSchemaVersion(t); version != want || dirty {
		t.Errorf("schema version = %d dirty %v, want %d clean", version, dirty, want)
	}
	if !hasTable(t, conn, "photo_backup_devices") || !hasTable(t, conn, "photo_backup_uploads") {
		t.Error("migration 059 did not land on the replay")
	}
}

// 049 changes rows and does not create an object that would already exist, so
// a clean replay does not say whether those rows were updated before. Startup
// refuses and leaves the stamp dirty.
func TestInitSchemaRefusesADirtyRowChangeItCannotPlace(t *testing.T) {
	conn, path := openSchemaTestDBAt(t)
	migrateSQLiteTo(t, conn, 48)
	stampSchemaVersion(t, conn, 49, true)
	before := readFile(t, path)

	err := initSchema(&DatabaseSqlc{Db: conn})

	assertRefused(t, err, path, before, "schema version 49", "dirty")
	version, dirty := readSchemaVersion(t, conn)
	if version != 49 || !dirty {
		t.Errorf("schema version = %d dirty %v, want 49 dirty", version, dirty)
	}
}

// QUARK_DIRTY_DB is a copy of a database that startup refused. The public
// instance's file is version 59 with the flag set and migration 059's tables
// already there. The test copies it, so the file passed in is not modified.
func TestInitSchemaRepairsDirtyDatabaseCopy(t *testing.T) {
	src := os.Getenv("QUARK_DIRTY_DB")
	if src == "" {
		t.Skip("set QUARK_DIRTY_DB to a copy of a dirty quark.db")
	}
	raw, err := os.ReadFile(src)
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	path := filepath.Join(dir, "quark.db")
	if err := os.WriteFile(path, raw, 0o600); err != nil {
		t.Fatal(err)
	}
	conn, err := sql.Open("sqlite", DSN(path))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close() })

	var usersBefore int
	if err := conn.QueryRow(`SELECT COUNT(*) FROM users`).Scan(&usersBefore); err != nil {
		t.Fatal(err)
	}
	versionBefore, dirtyBefore := readSchemaVersion(t, conn)
	if !dirtyBefore {
		t.Fatalf("schema version %d is not dirty", versionBefore)
	}

	if err := initSchema(&DatabaseSqlc{Db: conn}); err != nil {
		t.Fatalf("initSchema: %v", err)
	}
	version, dirty := readSchemaVersion(t, conn)
	if dirty {
		t.Fatalf("schema version %d is still dirty", version)
	}
	if version < versionBefore {
		t.Errorf("schema version = %d, want at least %d", version, versionBefore)
	}
	var usersAfter int
	if err := conn.QueryRow(`SELECT COUNT(*) FROM users`).Scan(&usersAfter); err != nil {
		t.Fatal(err)
	}
	if usersAfter != usersBefore {
		t.Errorf("users = %d, want %d", usersAfter, usersBefore)
	}
	if !hasTable(t, conn, "photo_backup_devices") {
		t.Error("photo_backup_devices is missing")
	}
}

func migrateSQLiteTo(t *testing.T, conn *sql.DB, version uint) {
	t.Helper()
	migrations, err := newMigrationSource()
	if err != nil {
		t.Fatal(err)
	}
	driver, err := sqlite.WithInstance(conn, &sqlite.Config{})
	if err != nil {
		t.Fatal(err)
	}
	m, err := migrate.NewWithInstance("iofs", migrations, "sqlite", driver)
	if err != nil {
		t.Fatal(err)
	}
	// Close would close conn. The driver is left open with it.
	if err := m.Migrate(version); err != nil {
		t.Fatalf("migrate to %d: %v", version, err)
	}
}
