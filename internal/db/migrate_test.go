package db

import (
	"context"
	"database/sql"
	"errors"
	"slices"
	"strings"
	"testing"
	"testing/fstest"
)

func TestLoadMigrations_EmbeddedSet(t *testing.T) {
	t.Parallel()
	migs, err := embeddedMigrations()
	if err != nil {
		t.Fatalf("embeddedMigrations: %v", err)
	}
	if len(migs) == 0 {
		t.Fatal("expected at least one embedded migration")
	}
	if migs[0].Version != 32 {
		t.Errorf("first embedded migration = %d, want 32", migs[0].Version)
	}
	for i := 1; i < len(migs); i++ {
		if migs[i].Version != migs[i-1].Version+1 {
			t.Errorf("non-contiguous embedded migrations: %d followed by %d", migs[i-1].Version, migs[i].Version)
		}
		if strings.TrimSpace(migs[i].UpSQL) == "" {
			t.Errorf("migration %d has empty UpSQL", migs[i].Version)
		}
	}
}

func TestLoadMigrations_Validation(t *testing.T) {
	t.Parallel()
	t.Run("sorts ascending and pairs up and down", func(t *testing.T) {
		fsys := fstest.MapFS{
			"migrations/034_third.up.sql":      {Data: []byte("SELECT 34;")},
			"migrations/032_baseline.up.sql":   {Data: []byte("SELECT 32;")},
			"migrations/032_baseline.down.sql": {Data: []byte("DROP TABLE t;")},
			"migrations/033_second.up.sql":     {Data: []byte("SELECT 33;")},
		}
		migs, err := loadMigrations(fsys, "migrations")
		if err != nil {
			t.Fatalf("loadMigrations: %v", err)
		}
		if len(migs) != 3 || migs[0].Version != 32 || migs[1].Version != 33 || migs[2].Version != 34 {
			t.Fatalf("versions = %+v, want 32, 33, 34", migs)
		}
		if migs[0].DownSQL != "DROP TABLE t;" {
			t.Errorf("DownSQL = %q, want DROP TABLE t;", migs[0].DownSQL)
		}
	})

	t.Run("rejects duplicate version with different names", func(t *testing.T) {
		fsys := fstest.MapFS{
			"migrations/032_a.up.sql": {Data: []byte("SELECT 1;")},
			"migrations/032_b.up.sql": {Data: []byte("SELECT 2;")},
		}
		if _, err := loadMigrations(fsys, "migrations"); err == nil || !strings.Contains(err.Error(), "duplicate") {
			t.Fatalf("got err = %v, want duplicate error", err)
		}
	})

	t.Run("rejects down without up", func(t *testing.T) {
		fsys := fstest.MapFS{
			"migrations/032_orphan.down.sql": {Data: []byte("DROP TABLE t;")},
		}
		if _, err := loadMigrations(fsys, "migrations"); err == nil || !strings.Contains(err.Error(), "missing its .up.sql") {
			t.Fatalf("got err = %v, want missing .up.sql error", err)
		}
	})

	t.Run("rejects invalid filename", func(t *testing.T) {
		fsys := fstest.MapFS{
			"migrations/notes.txt": {Data: []byte("hi")},
		}
		if _, err := loadMigrations(fsys, "migrations"); err == nil || !strings.Contains(err.Error(), "does not match") {
			t.Fatalf("got err = %v, want filename mismatch error", err)
		}
	})
}

func TestAdvisoryLockKey_DeterministicAndScoped(t *testing.T) {
	t.Parallel()
	a1 := advisoryLockKey("quark", "public")
	a2 := advisoryLockKey("quark", "public")
	b := advisoryLockKey("quark", "other_schema")
	c := advisoryLockKey("other_db", "public")
	if a1 != a2 {
		t.Fatalf("advisoryLockKey not deterministic: %d != %d", a1, a2)
	}
	if a1 == b || a1 == c || b == c {
		t.Fatalf("expected distinct keys across db/schema, got %d, %d, %d", a1, b, c)
	}
}

// --- Fake migrationConn for pure-Go unit tests of runMigrationsOnConn ---

type fakeRow struct {
	vals []any
	err  error
}

func (r fakeRow) Scan(dest ...any) error {
	if r.err != nil {
		return r.err
	}
	for i := range dest {
		switch d := dest[i].(type) {
		case *string:
			*d = r.vals[i].(string)
		case *bool:
			*d = r.vals[i].(bool)
		case *int64:
			*d = r.vals[i].(int64)
		default:
			panic("unsupported scan dest in fakeRow")
		}
	}
	return nil
}

type fakeVersionRows struct {
	versions []int64
	idx      int
}

func (r *fakeVersionRows) Next() bool {
	if r.idx >= len(r.versions) {
		return false
	}
	r.idx++
	return true
}

func (r *fakeVersionRows) Scan(dest ...any) error {
	*(dest[0].(*int64)) = r.versions[r.idx-1]
	return nil
}

func (r *fakeVersionRows) Err() error   { return nil }
func (r *fakeVersionRows) Close() error { return nil }

type fakeMigTx struct {
	conn       *fakeMigrationConn
	stagedSQL  []string
	stagedVers []int64
	committed  bool
	rolledBack bool
}

func (tx *fakeMigTx) ExecContext(_ context.Context, query string, args ...any) (sql.Result, error) {
	if tx.conn.failSQL != "" && strings.Contains(query, tx.conn.failSQL) {
		return nil, errors.New("injected SQL failure")
	}
	if strings.Contains(query, "INSERT INTO quark_migrations") {
		tx.stagedVers = append(tx.stagedVers, args[0].(int64))
		return nil, nil
	}
	tx.stagedSQL = append(tx.stagedSQL, query)
	return nil, nil
}

func (tx *fakeMigTx) Commit() error {
	tx.committed = true
	tx.conn.executedSQL = append(tx.conn.executedSQL, tx.stagedSQL...)
	for _, v := range tx.stagedVers {
		if !slices.Contains(tx.conn.appliedVersions, v) {
			tx.conn.appliedVersions = append(tx.conn.appliedVersions, v)
		}
	}
	slices.Sort(tx.conn.appliedVersions)
	tx.conn.txCommitted++
	return nil
}

func (tx *fakeMigTx) Rollback() error {
	if !tx.committed {
		tx.rolledBack = true
		tx.conn.txRolledBack++
	}
	return nil
}

type fakeMigrationConn struct {
	schema              string
	hasQuarkMigrations  bool
	hasLegacyMigrations bool
	hasAnyTable         bool
	legacyVersion       int64
	legacyDirty         bool
	appliedVersions     []int64
	failSQL             string

	locked       bool
	unlocked     bool
	executedSQL  []string
	txCommitted  int
	txRolledBack int
}

func (c *fakeMigrationConn) QueryRowContext(_ context.Context, query string, _ ...any) migrationRow {
	switch {
	case strings.Contains(query, "SELECT current_schema()"):
		return fakeRow{vals: []any{c.schema}}
	case strings.Contains(query, "information_schema.tables"):
		return fakeRow{vals: []any{c.hasQuarkMigrations, c.hasLegacyMigrations, c.hasAnyTable}}
	case strings.Contains(query, "FROM schema_migrations"):
		if !c.hasLegacyMigrations {
			return fakeRow{err: sql.ErrNoRows}
		}
		return fakeRow{vals: []any{c.legacyVersion, c.legacyDirty}}
	default:
		return fakeRow{err: errors.New("unexpected query: " + query)}
	}
}

func (c *fakeMigrationConn) QueryContext(_ context.Context, query string, _ ...any) (migrationRows, error) {
	if strings.Contains(query, "FROM quark_migrations") {
		cp := slices.Clone(c.appliedVersions)
		return &fakeVersionRows{versions: cp}, nil
	}
	return nil, errors.New("unexpected query: " + query)
}

func (c *fakeMigrationConn) ExecContext(_ context.Context, query string, _ ...any) (sql.Result, error) {
	switch {
	case strings.Contains(query, "pg_advisory_lock"):
		c.locked = true
	case strings.Contains(query, "pg_advisory_unlock"):
		c.unlocked = true
	case strings.Contains(query, "CREATE TABLE IF NOT EXISTS quark_migrations"):
		c.hasQuarkMigrations = true
	}
	return nil, nil
}

func (c *fakeMigrationConn) BeginTx(_ context.Context, _ *sql.TxOptions) (migrationTx, error) {
	return &fakeMigTx{conn: c}, nil
}

func TestMigrateRunner_FreshAndIdempotent(t *testing.T) {
	t.Parallel()
	migs := []migration{
		{Version: 32, Name: "baseline", UpSQL: "CREATE TABLE a (id BIGINT);"},
		{Version: 33, Name: "second", UpSQL: "CREATE TABLE b (id BIGINT);"},
	}
	conn := &fakeMigrationConn{schema: "public"}

	if err := runMigrationsOnConn(context.Background(), conn, "quark", "127.0.0.1:5432", migs); err != nil {
		t.Fatalf("first run: %v", err)
	}
	if !conn.locked || !conn.unlocked {
		t.Errorf("advisory lock lifecycle: locked=%v unlocked=%v", conn.locked, conn.unlocked)
	}
	if !slices.Equal(conn.appliedVersions, []int64{32, 33}) {
		t.Errorf("appliedVersions = %v, want [32 33]", conn.appliedVersions)
	}
	if conn.txCommitted != 2 {
		t.Errorf("txCommitted = %d, want 2 (one tx per migration)", conn.txCommitted)
	}

	// Second run is a clean no-op.
	conn.locked, conn.unlocked = false, false
	conn.executedSQL = nil
	if err := runMigrationsOnConn(context.Background(), conn, "quark", "127.0.0.1:5432", migs); err != nil {
		t.Fatalf("second run: %v", err)
	}
	if len(conn.executedSQL) != 0 || conn.txCommitted != 2 {
		t.Errorf("second run executed SQL %v (txCommitted=%d), want no-op", conn.executedSQL, conn.txCommitted)
	}
	if !conn.locked || !conn.unlocked {
		t.Errorf("second run advisory lock lifecycle: locked=%v unlocked=%v", conn.locked, conn.unlocked)
	}
}

func TestMigrateRunner_FailedMigrationRollsBackCleanly(t *testing.T) {
	t.Parallel()
	migs := []migration{
		{Version: 32, Name: "baseline", UpSQL: "CREATE TABLE a (id BIGINT);"},
		{Version: 33, Name: "broken", UpSQL: "BROKEN SQL;"},
		{Version: 34, Name: "third", UpSQL: "CREATE TABLE c (id BIGINT);"},
	}
	conn := &fakeMigrationConn{schema: "public", failSQL: "BROKEN SQL"}

	err := runMigrationsOnConn(context.Background(), conn, "quark", "127.0.0.1:5432", migs)
	if err == nil || !strings.Contains(err.Error(), "033_broken") {
		t.Fatalf("err = %v, want failure naming 033_broken", err)
	}
	if !conn.unlocked {
		t.Error("advisory lock was not released after migration failure")
	}
	if !slices.Equal(conn.appliedVersions, []int64{32}) {
		t.Errorf("appliedVersions = %v, want [32] only", conn.appliedVersions)
	}
	if conn.txRolledBack != 1 {
		t.Errorf("txRolledBack = %d, want 1", conn.txRolledBack)
	}
}

func TestMigrateRunner_BridgesLegacySchemaMigrations(t *testing.T) {
	t.Parallel()
	migs := []migration{
		{Version: 32, Name: "baseline", UpSQL: "CREATE TABLE a (id BIGINT);"},
		{Version: 33, Name: "second", UpSQL: "CREATE TABLE b (id BIGINT);"},
		{Version: 34, Name: "third", UpSQL: "CREATE TABLE c (id BIGINT);"},
	}
	conn := &fakeMigrationConn{
		schema:              "public",
		hasLegacyMigrations: true,
		hasAnyTable:         true,
		legacyVersion:       33,
		legacyDirty:         false,
	}

	if err := runMigrationsOnConn(context.Background(), conn, "quark", "127.0.0.1:5432", migs); err != nil {
		t.Fatalf("bridge run: %v", err)
	}
	if !slices.Equal(conn.appliedVersions, []int64{32, 33, 34}) {
		t.Errorf("appliedVersions = %v, want [32 33 34]", conn.appliedVersions)
	}
	// Only migration 34's SQL should have executed; 32 and 33 were bridged.
	if !slices.Equal(conn.executedSQL, []string{"CREATE TABLE c (id BIGINT);"}) {
		t.Errorf("executedSQL = %v, want only migration 34", conn.executedSQL)
	}
}

func TestMigrateRunner_Refusals(t *testing.T) {
	t.Parallel()
	migs := []migration{
		{Version: 32, Name: "baseline", UpSQL: "SELECT 1;"},
		{Version: 33, Name: "second", UpSQL: "SELECT 2;"},
	}

	t.Run("unmanaged database with existing tables", func(t *testing.T) {
		conn := &fakeMigrationConn{schema: "public", hasAnyTable: true}
		err := runMigrationsOnConn(context.Background(), conn, "quark", "127.0.0.1:5432", migs)
		if err == nil || !strings.Contains(err.Error(), "already has tables") {
			t.Fatalf("err = %v, want unmanaged database refusal", err)
		}
		if conn.hasQuarkMigrations {
			t.Error("refusal created quark_migrations table")
		}
		if !conn.unlocked {
			t.Error("advisory lock was not released")
		}
	})

	t.Run("dirty legacy schema_migrations", func(t *testing.T) {
		conn := &fakeMigrationConn{
			schema:              "public",
			hasLegacyMigrations: true,
			hasAnyTable:         true,
			legacyVersion:       33,
			legacyDirty:         true,
		}
		err := runMigrationsOnConn(context.Background(), conn, "quark", "127.0.0.1:5432", migs)
		if err == nil || !strings.Contains(err.Error(), "marked dirty at legacy migration 33") {
			t.Fatalf("err = %v, want dirty legacy refusal", err)
		}
		if conn.hasQuarkMigrations {
			t.Error("refusal created quark_migrations table")
		}
	})

	t.Run("allows newer legacy schema_migrations version without modifying schema", func(t *testing.T) {
		conn := &fakeMigrationConn{
			schema:              "public",
			hasLegacyMigrations: true,
			hasAnyTable:         true,
			legacyVersion:       9999,
		}
		if err := runMigrationsOnConn(context.Background(), conn, "quark", "127.0.0.1:5432", migs); err != nil {
			t.Fatalf("unexpected error for newer legacy schema: %v", err)
		}
		if conn.hasQuarkMigrations {
			t.Error("newer legacy schema created quark_migrations table")
		}
		if len(conn.executedSQL) != 0 || conn.txCommitted != 0 {
			t.Errorf("executed SQL %v (txCommitted=%d), want no-op", conn.executedSQL, conn.txCommitted)
		}
		if !conn.locked || !conn.unlocked {
			t.Errorf("advisory lock lifecycle: locked=%v unlocked=%v", conn.locked, conn.unlocked)
		}
	})

	t.Run("allows newer quark_migrations version without modifying schema", func(t *testing.T) {
		conn := &fakeMigrationConn{
			schema:             "public",
			hasQuarkMigrations: true,
			hasAnyTable:        true,
			appliedVersions:    []int64{32, 33, 34},
		}
		if err := runMigrationsOnConn(context.Background(), conn, "quark", "127.0.0.1:5432", migs); err != nil {
			t.Fatalf("unexpected error for newer quark_migrations schema: %v", err)
		}
		if len(conn.executedSQL) != 0 || conn.txCommitted != 0 {
			t.Errorf("executed SQL %v (txCommitted=%d), want no-op", conn.executedSQL, conn.txCommitted)
		}
		if !slices.Equal(conn.appliedVersions, []int64{32, 33, 34}) {
			t.Errorf("appliedVersions = %v, want [32 33 34] untouched", conn.appliedVersions)
		}
		if !conn.locked || !conn.unlocked {
			t.Errorf("advisory lock lifecycle: locked=%v unlocked=%v", conn.locked, conn.unlocked)
		}
	})
}
