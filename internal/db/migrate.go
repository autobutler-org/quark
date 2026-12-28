package db

import (
	"context"
	"database/sql"
	"embed"
	"errors"
	"fmt"
	"hash/fnv"
	"io/fs"
	"log/slog"
	"regexp"
	"slices"
	"strconv"
)

//go:embed migrations
var migrationsFS embed.FS

// migration holds the up and down SQL for one numbered PostgreSQL migration.
type migration struct {
	Version int64
	Name    string
	UpSQL   string
	DownSQL string
}

var migrationFilePattern = regexp.MustCompile(`^([0-9]+)_([a-z0-9_]+)\.(up|down)\.sql$`)

// embeddedMigrations loads and validates the migrations embedded in this build.
func embeddedMigrations() ([]migration, error) {
	return loadMigrations(migrationsFS, "migrations")
}

// MigrationsDigest identifies the embedded migrations by their content. dbtest
// names its template database after it.
func MigrationsDigest() (string, error) {
	migrations, err := embeddedMigrations()
	if err != nil {
		return "", err
	}
	digest := fnv.New64a()
	for _, m := range migrations {
		_, _ = fmt.Fprintf(digest, "%d %s\n%s\n", m.Version, m.Name, m.UpSQL)
	}
	return strconv.FormatUint(digest.Sum64(), 16), nil
}

// loadMigrations reads all NNN_name.(up|down).sql files in dir from fsys,
// validates that every version has an up migration and consistent naming, and
// returns them sorted in ascending version order.
func loadMigrations(fsys fs.FS, dir string) ([]migration, error) {
	entries, err := fs.ReadDir(fsys, dir)
	if err != nil {
		return nil, fmt.Errorf("read migrations directory %s: %w", dir, err)
	}

	byVersion := make(map[int64]*migration)
	for _, entry := range entries {
		if entry.IsDir() {
			continue
		}
		matches := migrationFilePattern.FindStringSubmatch(entry.Name())
		if matches == nil {
			return nil, fmt.Errorf("migration file %q does not match NNN_name.(up|down).sql", entry.Name())
		}
		version, err := strconv.ParseInt(matches[1], 10, 64)
		if err != nil {
			return nil, fmt.Errorf("parse version in %q: %w", entry.Name(), err)
		}
		name, dirKind := matches[2], matches[3]

		body, err := fs.ReadFile(fsys, dir+"/"+entry.Name())
		if err != nil {
			return nil, fmt.Errorf("read migration %q: %w", entry.Name(), err)
		}

		m, ok := byVersion[version]
		if !ok {
			m = &migration{Version: version, Name: name}
			byVersion[version] = m
		} else if m.Name != name {
			return nil, fmt.Errorf("duplicate migration version %d (%q and %q)", version, m.Name, name)
		}

		if dirKind == "up" {
			m.UpSQL = string(body)
		} else {
			m.DownSQL = string(body)
		}
	}

	if len(byVersion) == 0 {
		return nil, fmt.Errorf("no migrations found in %s", dir)
	}

	versions := make([]int64, 0, len(byVersion))
	for v := range byVersion {
		versions = append(versions, v)
	}
	slices.Sort(versions)

	out := make([]migration, 0, len(versions))
	for _, v := range versions {
		m := byVersion[v]
		if m.UpSQL == "" {
			return nil, fmt.Errorf("migration %03d_%s is missing its .up.sql file", m.Version, m.Name)
		}
		out = append(out, *m)
	}
	return out, nil
}

// advisoryLockKey derives a deterministic 64-bit PostgreSQL advisory lock key
// scoped to database and schema so concurrent startups serialize cleanly.
func advisoryLockKey(database, schema string) int64 {
	h := fnv.New64a()
	_, _ = h.Write([]byte("quark_migrations:"))
	_, _ = h.Write([]byte(database))
	_, _ = h.Write([]byte{0})
	_, _ = h.Write([]byte(schema))
	return int64(h.Sum64())
}

// migrationRow and migrationRows abstract *sql.Row / *sql.Rows for unit tests.
type migrationRow interface {
	Scan(dest ...any) error
}

type migrationRows interface {
	Next() bool
	Scan(dest ...any) error
	Err() error
	Close() error
}

type migrationTx interface {
	ExecContext(ctx context.Context, query string, args ...any) (sql.Result, error)
	Commit() error
	Rollback() error
}

type migrationConn interface {
	QueryRowContext(ctx context.Context, query string, args ...any) migrationRow
	QueryContext(ctx context.Context, query string, args ...any) (migrationRows, error)
	ExecContext(ctx context.Context, query string, args ...any) (sql.Result, error)
	BeginTx(ctx context.Context, opts *sql.TxOptions) (migrationTx, error)
}

type sqlMigrationConn struct {
	conn *sql.Conn
}

func (c sqlMigrationConn) QueryRowContext(ctx context.Context, query string, args ...any) migrationRow {
	return c.conn.QueryRowContext(ctx, query, args...)
}

func (c sqlMigrationConn) QueryContext(ctx context.Context, query string, args ...any) (migrationRows, error) {
	return c.conn.QueryContext(ctx, query, args...)
}

func (c sqlMigrationConn) ExecContext(ctx context.Context, query string, args ...any) (sql.Result, error) {
	return c.conn.ExecContext(ctx, query, args...)
}

func (c sqlMigrationConn) BeginTx(ctx context.Context, opts *sql.TxOptions) (migrationTx, error) {
	return c.conn.BeginTx(ctx, opts)
}

// runMigrations acquires a PostgreSQL session advisory lock on sqlDB, bridges
// any pre-existing golang-migrate schema_migrations table, and applies every
// unapplied migration in ascending version order, each inside its own
// transaction so a failed migration rolls back cleanly with no dirty state.
func runMigrations(ctx context.Context, sqlDB *sql.DB, databaseName, target string, migrations []migration) error {
	conn, err := sqlDB.Conn(ctx)
	if err != nil {
		return fmt.Errorf("acquire connection for migrations on %s: %w", target, err)
	}
	defer conn.Close()
	return runMigrationsOnConn(ctx, sqlMigrationConn{conn: conn}, databaseName, target, migrations)
}

func runMigrationsOnConn(ctx context.Context, conn migrationConn, databaseName, target string, migrations []migration) (err error) {
	if len(migrations) == 0 {
		return errors.New("no migrations to apply")
	}

	var schema string
	if err := conn.QueryRowContext(ctx, `SELECT current_schema()`).Scan(&schema); err != nil {
		return fmt.Errorf("read current schema on %s: %w", target, err)
	}

	lockKey := advisoryLockKey(databaseName, schema)
	if _, err := conn.ExecContext(ctx, `SELECT pg_advisory_lock($1)`, lockKey); err != nil {
		return fmt.Errorf("acquire migration advisory lock on %s: %w", target, err)
	}
	defer func() {
		_, unlockErr := conn.ExecContext(context.WithoutCancel(ctx), `SELECT pg_advisory_unlock($1)`, lockKey)
		if unlockErr != nil && err == nil {
			err = fmt.Errorf("release migration advisory lock on %s: %w", target, unlockErr)
		}
	}()

	var hasQuarkMigrations, hasLegacyMigrations, hasAnyTable bool
	if err := conn.QueryRowContext(ctx, `
		SELECT
			to_regclass(quote_ident(current_schema()) || '.quark_migrations') IS NOT NULL,
			to_regclass(quote_ident(current_schema()) || '.schema_migrations') IS NOT NULL,
			EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = current_schema())`,
	).Scan(&hasQuarkMigrations, &hasLegacyMigrations, &hasAnyTable); err != nil {
		return fmt.Errorf("failed to inspect the PostgreSQL database at %s: %w", target, err)
	}
	if !hasQuarkMigrations && !hasLegacyMigrations && hasAnyTable {
		return fmt.Errorf(
			"the PostgreSQL database %q at %s already has tables but no quark_migrations table, so it was not "+
				"made by Quark. Nothing was changed. Point %s at an empty database, or at an empty schema with "+
				"?search_path=<schema>",
			databaseName, target, DatabaseURLEnv)
	}

	latestVersion := migrations[len(migrations)-1].Version

	// Check legacy golang-migrate schema_migrations before creating quark_migrations
	// so a dirty legacy database is refused without touching anything, and a newer
	// legacy database is served as-is without creating a partial quark_migrations table.
	var legacyVersion int64
	if hasLegacyMigrations {
		var dirty bool
		scanErr := conn.QueryRowContext(ctx, `SELECT version, dirty FROM schema_migrations LIMIT 1`).Scan(&legacyVersion, &dirty)
		if scanErr != nil && !errors.Is(scanErr, sql.ErrNoRows) {
			return fmt.Errorf("read legacy schema_migrations on %s: %w", target, scanErr)
		}
		if scanErr == nil {
			if dirty {
				return fmt.Errorf(
					"the PostgreSQL database %q at %s is marked dirty at legacy migration %d: an earlier start "+
						"failed partway through it. Nothing was changed. Restore the database from a backup, or "+
						"resolve migration %d by hand and set schema_migrations dirty = false",
					databaseName, target, legacyVersion, legacyVersion)
			}
			if legacyVersion > latestVersion {
				slog.Warn("database schema is newer than this build; serving without migrating",
					"database", databaseName, "target", target,
					"schema_version", legacyVersion, "binary_version", latestVersion)
				return nil
			}
		}
	}

	if _, err := conn.ExecContext(ctx, `
		CREATE TABLE IF NOT EXISTS quark_migrations (
			version BIGINT PRIMARY KEY,
			applied_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
		)`,
	); err != nil {
		return fmt.Errorf("create quark_migrations table on %s: %w", target, err)
	}

	if hasLegacyMigrations && legacyVersion > 0 {
		tx, err := conn.BeginTx(ctx, nil)
		if err != nil {
			return fmt.Errorf("begin legacy migration bridge on %s: %w", target, err)
		}
		defer tx.Rollback()
		for _, m := range migrations {
			if m.Version > legacyVersion {
				break
			}
			if _, err := tx.ExecContext(ctx,
				`INSERT INTO quark_migrations (version) VALUES ($1) ON CONFLICT DO NOTHING`, m.Version,
			); err != nil {
				return fmt.Errorf("record legacy migration %d on %s: %w", m.Version, target, err)
			}
		}
		if err := tx.Commit(); err != nil {
			return fmt.Errorf("commit legacy migration bridge on %s: %w", target, err)
		}
	}

	applied, maxApplied, err := readAppliedMigrations(ctx, conn)
	if err != nil {
		return fmt.Errorf("read quark_migrations on %s: %w", target, err)
	}
	if maxApplied > latestVersion {
		// Rolling upgrades and rollbacks run release N against a schema already
		// migrated by release N+1 (#2970). Compatible schema changes let this
		// build serve safely without touching or resetting the database.
		slog.Warn("database schema is newer than this build; serving without migrating",
			"database", databaseName, "target", target,
			"schema_version", maxApplied, "binary_version", latestVersion)
		return nil
	}

	for _, m := range migrations {
		if applied[m.Version] {
			continue
		}
		tx, err := conn.BeginTx(ctx, nil)
		if err != nil {
			return fmt.Errorf("begin migration %03d_%s on %s: %w", m.Version, m.Name, target, err)
		}
		if _, err := tx.ExecContext(ctx, m.UpSQL); err != nil {
			_ = tx.Rollback()
			return fmt.Errorf("apply migration %03d_%s on %s (rolled back cleanly): %w", m.Version, m.Name, target, err)
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO quark_migrations (version) VALUES ($1)`, m.Version); err != nil {
			_ = tx.Rollback()
			return fmt.Errorf("record migration %03d_%s on %s (rolled back cleanly): %w", m.Version, m.Name, target, err)
		}
		if err := tx.Commit(); err != nil {
			_ = tx.Rollback()
			return fmt.Errorf("commit migration %03d_%s on %s: %w", m.Version, m.Name, target, err)
		}
	}
	return nil
}

func readAppliedMigrations(ctx context.Context, conn migrationConn) (map[int64]bool, int64, error) {
	rows, err := conn.QueryContext(ctx, `SELECT version FROM quark_migrations ORDER BY version`)
	if err != nil {
		return nil, 0, err
	}
	applied := make(map[int64]bool)
	var maxVersion int64
	for rows.Next() {
		var v int64
		if err := rows.Scan(&v); err != nil {
			_ = rows.Close()
			return nil, 0, err
		}
		applied[v] = true
		if v > maxVersion {
			maxVersion = v
		}
	}
	if err := errors.Join(rows.Err(), rows.Close()); err != nil {
		return nil, 0, err
	}
	return applied, maxVersion, nil
}
