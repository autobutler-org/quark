package db

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/stdlib"
	// Registers the "sqlite" driver strictly for the one-shot read-only
	// SQLite-to-PostgreSQL migrator (#4608, #4609).
	_ "modernc.org/sqlite"
)

// MoveToPostgresParams names the two databases MoveToPostgres copies between.
type MoveToPostgresParams struct {
	// SQLitePath is the install's quark.db. It is opened read-only and never
	// modified on disk.
	SQLitePath string
	// PostgresURL is the database to fill. It carries a password, so it is
	// never logged or put in an error.
	PostgresURL string
	// RecordReceipt writes a SQLiteMigrationReceipt JSON row into PostgreSQL's
	// settings table inside the migration transaction, right before commit.
	RecordReceipt bool
	// SourceFingerprint overrides the computed SHA-256 fingerprint of SQLitePath
	// when RecordReceipt is true. When empty, MoveToPostgres computes it from
	// SQLitePath (and any -wal sidecar).
	SourceFingerprint string
	// ArchivedPath records where SQLitePath will be archived, for the receipt.
	ArchivedPath string
}

// MovedTable is one table MoveToPostgres processed and its verified state.
type MovedTable struct {
	Table string
	Rows  int64
	// Checksum is the deterministic SHA-256 hex digest over the table's
	// canonically serialized sorted rows, verified identical between SQLite
	// and PostgreSQL before commit. Empty for Rebuilt and Skipped tables.
	Checksum string
	// Rebuilt marks a table that was left empty because the server fills it
	// again from the files on disk; see rebuiltTables.
	Rebuilt bool
	// Skipped marks a PostgreSQL table that did not exist in a legacy SQLite
	// database and was therefore not copied from SQLite.
	Skipped bool
	// Backfilled marks a table that did not exist in a legacy SQLite database
	// and that the move filled from the copied rows, or from a table only the
	// SQLite database has, as the migration that created it fills it on an
	// upgrade; see missingTableBackfills. Rows is what it filled.
	Backfilled bool
	// Upgraded names the migrations whose update of existing rows the move
	// repeated on this table's copied rows, because the SQLite database
	// predates them; see copiedRowUpdates. Checksum verifies the copy
	// before those updates.
	Upgraded []string
}

// AppsGrantedOnUpgrade are the app ids migrations 080_user_app_grants and
// 126_grant_music_videos_feeds leave an account holding every app with. internal/db cannot import authutil,
// which imports it, so authutil's tests hold its list equal to this one.
var AppsGrantedOnUpgrade = []string{"files", "photos", "music", "videos", "calendar", "docs", "sheets", "slides", "books", "chat", "vault", "feeds"}

// DefaultAppsSettingKey is the settings row holding the Quark-wide default
// apps as a JSON array (#5132). Without it the default is every app, which is
// what the user_app_grants backfill below grants, so every moved account
// follows the default (users.apps_customized starts false).
const DefaultAppsSettingKey = "default_apps"

// missingTableBackfills repeat, for a table a legacy SQLite database does not
// have, the backfill the migration creating it runs over the rows that exist
// then. The move runs the migrations on an empty database and copies the rows
// afterward, so without this they arrive after their backfill and, for
// user_app_grants, with no apps at all (#5122). Each runs once its table's
// turn comes, after users, which it references.
//
// A backfill with a sourceQuery reads a table only the SQLite database has:
// sourceQuery runs on the SQLite database when it has sourceTable, and query
// runs once per row it returns, with that row's values, converted to the
// PostgreSQL types in sourceTypes, as its arguments. Without sourceTable the
// table is left as the migrations made it.
var missingTableBackfills = map[string]tableBackfill{
	// 080_user_app_grants, less pending requests, which hold no grant until
	// approval gives them the default (#5163). users.status is in the 032
	// baseline, so every schema this runs on has it.
	"user_app_grants": {
		query: `INSERT INTO user_app_grants (user_id, app_id)
			SELECT u.id, a.app_id FROM users AS u CROSS JOIN unnest($1::text[]) AS a(app_id)
			WHERE u.status <> 'pending'
			ON CONFLICT DO NOTHING`,
		args: []any{AppsGrantedOnUpgrade},
	},
	// 088_calendar_link_keys.
	"calendar_link_keys": {query: `INSERT INTO calendar_link_keys (user_id) SELECT id FROM users ON CONFLICT DO NOTHING`},
	// 069_playback_state, as SQLite ran it: video playback positions move out
	// of vfs_metadata, which PostgreSQL does not have (#5125).
	"playback_state": {
		query: `INSERT INTO playback_state (user_id, device_serial, rel_path, position_ms, duration_ms, watched, updated_at)
			VALUES ($1, $2, $3, $4, $5, $6, $7)
			ON CONFLICT (user_id, device_serial, rel_path) DO NOTHING`,
		sourceTable: "vfs_metadata",
		sourceQuery: `SELECT
				CAST(SUBSTR(key, 10) AS INTEGER),
				CASE
					WHEN namespace = 'files' THEN ''
					WHEN namespace LIKE 'files:%' THEN SUBSTR(namespace, 7)
					ELSE namespace
				END,
				path,
				COALESCE(CAST(json_extract(value, '$.positionMs') AS INTEGER), 0),
				COALESCE(CAST(json_extract(value, '$.durationMs') AS INTEGER), 0),
				CASE WHEN json_extract(value, '$.watched') IN (1, 'true', '1') THEN 1 ELSE 0 END,
				updated_at
			FROM vfs_metadata
			WHERE key LIKE 'playback.%'
				AND LENGTH(key) > 9
				AND SUBSTR(key, 10) NOT GLOB '*[^0-9]*'
				AND json_valid(value)`,
		sourceTypes: []string{"bigint", "text", "text", "bigint", "bigint", "boolean", "timestamp with time zone"},
	},
}

// copiedRowUpdates repeat, for a table a legacy SQLite database has, the
// update a migration it predates runs over the rows that exist then. The move
// runs the migrations on an empty database and copies the rows afterward, so
// without this they arrive after the update and keep what the older schema
// meant. Each runs after its table is copied and verified, in this order,
// which is the migrations' order.
//
// The source predates an update's migration when its table lacks column, or,
// for a migration that adds no column, when its schema_migrations records a
// version below version. SQLite's migrations carried the same numbers as
// PostgreSQL's for the same changes until SQLite was dropped at 075.
var copiedRowUpdates = []struct {
	table, migration, query string
	column                  string
	version                 int64
}{
	// Every photo is read again for its position (#5124).
	{table: "photo_hashes", migration: "061_photo_location", column: "latitude",
		query: `UPDATE photo_hashes SET taken_checked = FALSE`},
	// attach_files joins the Member preset, and mention_everyone the
	// Moderator and Owner presets (#5126).
	{table: "chat_channel_members", migration: "047_chat_attachments", version: 47,
		query: `UPDATE chat_channel_members SET permissions = permissions | 128 WHERE permissions & 2 = 2`},
	{table: "chat_channel_members", migration: "049_chat_mention_everyone", version: 49,
		query: `UPDATE chat_channel_members SET permissions = permissions | 256 WHERE permissions & 239 = 239`},
	// An account copied without every app keeps its grants as its own rather
	// than following the default (#5132). The column is on users, which no
	// SQLite database has it on; it runs here, once the grants it reads are
	// copied, and the check on user_app_grants, which never has the column
	// either, always passes.
	{table: "user_app_grants", migration: "104_user_apps_customized", column: "apps_customized",
		query: `UPDATE users SET apps_customized = TRUE
			WHERE (SELECT COUNT(*) FROM user_app_grants AS g WHERE g.user_id = users.id
				AND g.app_id IN ('files', 'photos', 'calendar', 'docs', 'sheets', 'slides', 'books', 'chat', 'vault')) < 9`},
	// Music, Videos and Feeds follow the apps that used to show them (#5325).
	// No SQLite database has the migration, so like the one above it names a
	// column user_app_grants never has, and always runs.
	{table: "user_app_grants", migration: "126_grant_music_videos_feeds", column: "apps_customized",
		query: `INSERT INTO user_app_grants (user_id, app_id)
			SELECT user_id, 'music' FROM user_app_grants WHERE app_id = 'files'
			UNION SELECT user_id, 'videos' FROM user_app_grants WHERE app_id IN ('files', 'photos')
			UNION SELECT user_id, 'feeds' FROM user_app_grants
			ON CONFLICT DO NOTHING`},
}

// tableBackfill is one of missingTableBackfills.
type tableBackfill struct {
	query       string
	args        []any
	sourceTable string
	sourceQuery string
	sourceTypes []string
}

// MoveToPostgresResult reports what MoveToPostgres copied and verified.
type MoveToPostgresResult struct {
	// Tables is every table in the PostgreSQL schema, in dependency order.
	Tables []MovedTable
	// Receipt is populated when MoveToPostgresParams.RecordReceipt is true.
	Receipt *SQLiteMigrationReceipt
	Elapsed time.Duration
}

// rebuiltTables are derived data that MoveToPostgres leaves empty rather than
// copies. file_content is the text extracted from every document for content
// search, and the server's content extractor (contentExtractor in
// internal/server/ingestion.go) extracts it again from the files themselves
// as the startup scan walks each device, so copying it would only carry over
// what the index looked like on SQLite. Its search_vector on PostgreSQL is a
// generated column, which copyTable never writes, and SQLite's FTS5 tables
// over it and over music_tracks are not in the PostgreSQL schema at all.
// file_index is the filename index, which the server's startup reconcile
// (indexutil.FileIndex.Build) walks again from every device.
var rebuiltTables = []string{"file_content", "file_index"}

// RebuiltTables names the derived tables a copy of the database leaves
// empty, because the server fills them again from the files.
func RebuiltTables() []string { return slices.Clone(rebuiltTables) }

// searchIndexTables are PostgreSQL tables whose full-text or trigram indexes
// are explicitly reindexed at the end of a migration so search works on first
// boot with fresh GIN index structures and planner statistics.
var searchIndexTables = []string{"music_tracks", "file_content", "file_index"}

// moveTimeLayouts are the forms a SQLite DATETIME may hold as text: its own
// datetime('now') form, which _time_format=datetime writes too, and the forms
// a value written before #1650 or by hand may be in.
var moveTimeLayouts = []string{
	"2006-01-02 15:04:05",
	"2006-01-02 15:04:05.999999999",
	"2006-01-02 15:04:05.999999999-07:00",
	"2006-01-02 15:04:05.999999999 -0700 MST",
	time.RFC3339Nano,
	"2006-01-02T15:04:05",
	"2006-01-02",
}

// sqliteHeaderMagic is the 16-byte header at the start of every SQLite 3 file.
var sqliteHeaderMagic = []byte("SQLite format 3\x00")

const (
	sqliteHeaderMinLen       = 100
	sqliteHeaderWriteVersion = 18
	sqliteHeaderReadVersion  = 19
	sqliteWALFormatVersion   = 2
)

// columnSpec describes one non-generated PostgreSQL column.
type columnSpec struct {
	name     string
	dataType string
}

// moveTestHooks lets internal tests inject failures at deterministic points
// inside a real PostgreSQL migration transaction. Production passes a zero value.
type moveTestHooks struct {
	beforeVerify func(ctx context.Context, conn *sql.Conn, table string) error
	beforeCommit func(ctx context.Context, conn *sql.Conn) error
}

// MoveToPostgres copies every row of the SQLite database at SQLitePath into
// the PostgreSQL database at PostgresURL, which it migrates first, and verifies
// both row counts and deterministic SHA-256 table checksums before committing.
//
// The SQLite file is read strictly read-only and never changed on disk (when
// WAL mode or a -wal sidecar is present, the source files are copied to a
// private temporary directory before opening so uncheckpointed WAL transactions
// are recovered without touching the original files). Legacy SQLite schemas are
// handled dynamically by intersecting SQLite's tables and columns with the
// target PostgreSQL schema, letting PostgreSQL defaults and NULLs fill columns
// added in newer migrations.
//
// The copy into PostgreSQL is one transaction: a failed, mismatched, or
// interrupted run leaves no rows behind, and running it again is safe. A
// PostgreSQL database that already has an account in it is refused, so a second
// run after a successful one cannot overwrite what the server has written since.
//
// The SQL here is built from table and column names read from the catalog at
// run time, and COPY, TRUNCATE, REINDEX, and ANALYZE are outside what sqlc
// expresses.
func MoveToPostgres(ctx context.Context, params MoveToPostgresParams) (MoveToPostgresResult, error) {
	return moveToPostgres(ctx, params, moveTestHooks{})
}

func moveToPostgres(ctx context.Context, params MoveToPostgresParams, hooks moveTestHooks) (MoveToPostgresResult, error) {
	start := time.Now()

	sourceFingerprint := params.SourceFingerprint
	if params.RecordReceipt && sourceFingerprint == "" {
		var err error
		sourceFingerprint, err = fingerprintSQLite(params.SQLitePath)
		if err != nil {
			return MoveToPostgresResult{}, err
		}
	}

	source, cleanup, err := openSQLiteSnapshot(params.SQLitePath)
	if err != nil {
		return MoveToPostgresResult{}, err
	}
	defer cleanup()

	// One read transaction, so every table, schema introspection, count, and
	// checksum comes from the same consistent snapshot of the SQLite file.
	sourceTx, err := source.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return MoveToPostgresResult{}, fmt.Errorf("failed to read %s: %w", params.SQLitePath, err)
	}
	defer func() { _ = sourceTx.Rollback() }()

	sourceTables, err := validateSQLiteSource(ctx, sourceTx, params.SQLitePath)
	if err != nil {
		return MoveToPostgresResult{}, err
	}

	config, err := pgx.ParseConfig(params.PostgresURL)
	if err != nil {
		// pgx blanks the password in what it quotes back.
		return MoveToPostgresResult{}, fmt.Errorf("not a PostgreSQL connection URL: %w", err)
	}
	config.RuntimeParams["timezone"] = "UTC"
	target := openPostgresPool(*config)
	defer target.Close()
	// Before the migrations, which would otherwise upgrade a database in use,
	// or mark it dirty, before the move refused it.
	if err := refuseAccounts(ctx, target); err != nil {
		return MoveToPostgresResult{}, err
	}
	if err := migratePostgres(*config); err != nil {
		return MoveToPostgresResult{}, err
	}

	conn, err := target.Conn(ctx)
	if err != nil {
		return MoveToPostgresResult{}, fmt.Errorf("failed to connect to PostgreSQL: %w", err)
	}
	defer conn.Close()
	if _, err := conn.ExecContext(ctx, `BEGIN`); err != nil {
		return MoveToPostgresResult{}, fmt.Errorf("failed to begin the copy: %w", err)
	}
	committed := false
	defer func() {
		if !committed {
			// Not ctx: an interrupted run must still roll back.
			_, _ = conn.ExecContext(context.WithoutCancel(ctx), `ROLLBACK`)
		}
	}()

	tables, err := copyTables(ctx, sourceTx, sourceTables, conn, hooks)
	if err != nil {
		return MoveToPostgresResult{}, err
	}

	var receipt *SQLiteMigrationReceipt
	if params.RecordReceipt {
		built := buildMigrationReceipt(params.SQLitePath, sourceFingerprint, params.ArchivedPath, tables, time.Now().UTC())
		if err := writePostgresMigrationReceipt(ctx, conn, built); err != nil {
			return MoveToPostgresResult{}, err
		}
		receipt = &built
	}

	if hooks.beforeCommit != nil {
		if err := hooks.beforeCommit(ctx, conn); err != nil {
			return MoveToPostgresResult{}, err
		}
	}

	if _, err := conn.ExecContext(ctx, `COMMIT`); err != nil {
		return MoveToPostgresResult{}, fmt.Errorf("failed to commit the copy: %w", err)
	}
	committed = true
	return MoveToPostgresResult{
		Tables:  tables,
		Receipt: receipt,
		Elapsed: time.Since(start),
	}, nil
}

// sqliteMigratorDSN appends the per-connection read parameters needed by the
// one-shot SQLite-to-PostgreSQL migrator.
func sqliteMigratorDSN(path string) string {
	const params = "_time_format=datetime&_timezone=UTC&_foreign_keys=on&_pragma=busy_timeout(5000)"
	sep := "?"
	if strings.Contains(path, "?") {
		sep = "&"
	}
	return path + sep + params
}

// openSQLiteSnapshot opens the SQLite database at path strictly without
// mutating path, any -wal/-shm sidecars, or the parent directory.
//
// When the database uses WAL mode or has -wal/-shm sidecars, opening directly
// with mode=ro would either create a -shm file in the source directory or miss
// uncheckpointed WAL transactions (under immutable=1). Copying the database and
// its sidecars into a private temporary directory lets SQLite recover every
// committed WAL frame cleanly while leaving the original files byte-for-byte
// untouched.
func openSQLiteSnapshot(path string) (*sql.DB, func(), error) {
	info, err := os.Stat(path)
	if err != nil {
		return nil, nil, fmt.Errorf("no SQLite database at %s (%w). Pass the install's quark.db with --sqlite, and run "+
			"as the user the service runs as (quark on a device), whose data directory holds it", path, err)
	}
	if info.IsDir() {
		return nil, nil, fmt.Errorf("%s is a directory, not a SQLite database", path)
	}

	isWAL, err := inspectSQLiteHeader(path)
	if err != nil {
		return nil, nil, err
	}
	hasWAL := fileExists(path + "-wal")
	hasSHM := fileExists(path + "-shm")

	if isWAL || hasWAL || hasSHM {
		tempDir, err := os.MkdirTemp("", "quark-sqlite-snapshot-*")
		if err != nil {
			return nil, nil, fmt.Errorf("failed to create temporary directory for SQLite snapshot: %w", err)
		}
		tempPath := filepath.Join(tempDir, "quark.db")
		if err := copyFileContents(path, tempPath); err != nil {
			_ = os.RemoveAll(tempDir)
			return nil, nil, fmt.Errorf("failed to snapshot %s: %w", path, err)
		}
		for _, suffix := range []string{"-wal", "-shm"} {
			if fileExists(path + suffix) {
				if err := copyFileContents(path+suffix, tempPath+suffix); err != nil {
					_ = os.RemoveAll(tempDir)
					return nil, nil, fmt.Errorf("failed to snapshot %s%s: %w", path, suffix, err)
				}
			}
		}
		sqlDB, err := sql.Open("sqlite", sqliteMigratorDSN(tempPath))
		if err != nil {
			_ = os.RemoveAll(tempDir)
			return nil, nil, fmt.Errorf("failed to open snapshot of %s: %w", path, err)
		}
		cleanup := func() {
			_ = sqlDB.Close()
			_ = os.RemoveAll(tempDir)
		}
		return sqlDB, cleanup, nil
	}

	sqlDB, err := sql.Open("sqlite", sqliteMigratorDSN(sqliteFileURI(path, "mode=ro")))
	if err != nil {
		return nil, nil, fmt.Errorf("failed to open %s: %w", path, err)
	}
	return sqlDB, func() { _ = sqlDB.Close() }, nil
}

// inspectSQLiteHeader validates that path starts with a SQLite 3 file header
// and reports whether its format version bytes indicate WAL journal mode.
func inspectSQLiteHeader(path string) (isWAL bool, err error) {
	f, err := os.Open(path)
	if err != nil {
		return false, fmt.Errorf("failed to open %s: %w", path, err)
	}
	defer f.Close()

	var header [sqliteHeaderMinLen]byte
	n, err := io.ReadFull(f, header[:])
	if err != nil || n < sqliteHeaderMinLen {
		return false, fmt.Errorf("%s is not a valid SQLite 3 database (file is empty or truncated)", path)
	}
	if !bytes.Equal(header[:len(sqliteHeaderMagic)], sqliteHeaderMagic) {
		return false, fmt.Errorf("%s is not a valid SQLite 3 database", path)
	}
	isWAL = header[sqliteHeaderWriteVersion] == sqliteWALFormatVersion ||
		header[sqliteHeaderReadVersion] == sqliteWALFormatVersion
	return isWAL, nil
}

func sqliteFileURI(path, query string) string {
	escaped := strings.ReplaceAll(filepath.ToSlash(path), "?", "%3f")
	escaped = strings.ReplaceAll(escaped, "#", "%23")
	return "file:" + escaped + "?" + query
}

func fileExists(path string) bool {
	info, err := os.Stat(path)
	return err == nil && !info.IsDir()
}

func copyFileContents(src, dst string) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()

	out, err := os.OpenFile(dst, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0600)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		_ = out.Close()
		return err
	}
	return out.Close()
}

// fingerprintSQLite computes a deterministic SHA-256 hex digest over the raw
// bytes of path (and path+"-wal" when present), without opening SQLite or
// modifying any file on disk.
func fingerprintSQLite(path string) (string, error) {
	h := sha256.New()
	if err := hashFileInto(h, "db", path); err != nil {
		return "", err
	}
	walPath := path + "-wal"
	if fileExists(walPath) {
		if err := hashFileInto(h, "wal", walPath); err != nil {
			return "", err
		}
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

func hashFileInto(h io.Writer, tag, path string) error {
	f, err := os.Open(path)
	if err != nil {
		return fmt.Errorf("failed to read %s: %w", path, err)
	}
	defer f.Close()

	info, err := f.Stat()
	if err != nil {
		return fmt.Errorf("failed to stat %s: %w", path, err)
	}
	var lenBuf [8]byte
	binary.BigEndian.PutUint64(lenBuf[:], uint64(info.Size()))
	_, _ = h.Write([]byte(tag))
	_, _ = h.Write([]byte{0})
	_, _ = h.Write(lenBuf[:])
	if _, err := io.Copy(h, f); err != nil {
		return fmt.Errorf("failed to hash %s: %w", path, err)
	}
	return nil
}

// validateSQLiteSource introspects sqlite_master to confirm path is a Quark
// SQLite database and is not marked dirty in schema_migrations. It does not
// require the SQLite schema to be at the newest migration version: legacy
// schemas are migrated dynamically by column intersection.
func validateSQLiteSource(ctx context.Context, source *sql.Tx, path string) (map[string]bool, error) {
	tables, hasSchemaMigrations, err := sqliteSourceTables(ctx, source)
	if err != nil {
		return nil, fmt.Errorf("failed to inspect %s: %w", path, err)
	}
	if hasSchemaMigrations {
		var version int64
		var dirty bool
		err := source.QueryRowContext(ctx, `SELECT version, dirty FROM schema_migrations LIMIT 1`).Scan(&version, &dirty)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return nil, fmt.Errorf("failed to read schema_migrations from %s: %w", path, err)
		}
		if err == nil && dirty {
			return nil, fmt.Errorf("%s is marked dirty at SQLite migration %d; resolve the SQLite schema before migrating to PostgreSQL", path, version)
		}
	}
	if !tables["users"] {
		return nil, fmt.Errorf("%s does not look like a Quark database (missing users table)", path)
	}
	return tables, nil
}

// sqliteSourceTables discovers user tables in a SQLite database via
// sqlite_master, returning the set of table names (excluding sqlite_* internal
// tables and schema_migrations) and whether schema_migrations is present.
func sqliteSourceTables(ctx context.Context, source interface {
	QueryContext(ctx context.Context, query string, args ...any) (*sql.Rows, error)
}) (map[string]bool, bool, error) {
	rows, err := source.QueryContext(ctx, `
		SELECT name FROM sqlite_master
		WHERE type = 'table' AND name NOT LIKE 'sqlite\_%' ESCAPE '\'
		ORDER BY name`)
	if err != nil {
		return nil, false, err
	}
	names, err := scanStrings(rows)
	if err != nil {
		return nil, false, err
	}
	tables := make(map[string]bool, len(names))
	hasSchemaMigrations := false
	for _, name := range names {
		if name == "schema_migrations" {
			hasSchemaMigrations = true
			continue
		}
		tables[name] = true
	}
	return tables, hasSchemaMigrations, nil
}

// sqliteTableColumns returns the set of column names declared on table in
// SQLite, introspected via pragma_table_info.
func sqliteTableColumns(ctx context.Context, source interface {
	QueryContext(ctx context.Context, query string, args ...any) (*sql.Rows, error)
}, table string) (map[string]bool, error) {
	rows, err := source.QueryContext(ctx, `SELECT name FROM pragma_table_info(?) ORDER BY cid`, table)
	if err != nil {
		return nil, err
	}
	names, err := scanStrings(rows)
	if err != nil {
		return nil, err
	}
	cols := make(map[string]bool, len(names))
	for _, name := range names {
		cols[name] = true
	}
	return cols, nil
}

// intersectColumns keeps only the PostgreSQL columns that also exist in the
// source SQLite table, preserving PostgreSQL's ordinal order. Columns present
// only in PostgreSQL are omitted from COPY so PostgreSQL fills them with their
// declared DEFAULT or NULL.
func intersectColumns(pgCols []columnSpec, sqliteCols map[string]bool) []columnSpec {
	shared := make([]columnSpec, 0, len(pgCols))
	for _, col := range pgCols {
		if sqliteCols[col.name] {
			shared = append(shared, col)
		}
	}
	return shared
}

// copyTables empties the tables to be replaced on conn (inside a transaction),
// copies each table present in source in foreign-key order, resets identity
// sequences, verifies row counts and deterministic SHA-256 checksums before
// commit, and rebuilds PostgreSQL search indexes and planner statistics.
func copyTables(ctx context.Context, source *sql.Tx, sourceTables map[string]bool, conn *sql.Conn, hooks moveTestHooks) ([]MovedTable, error) {
	if err := refuseAccounts(ctx, conn); err != nil {
		return nil, err
	}

	tables, references, err := postgresTablesAndRefs(ctx, conn)
	if err != nil {
		return nil, err
	}
	pgTableSet := make(map[string]bool, len(tables))
	for _, t := range tables {
		pgTableSet[t] = true
	}

	toTruncate := computeTruncateTables(tables, references, sourceTables)
	if len(toTruncate) > 0 {
		quoted := make([]string, len(toTruncate))
		for i, table := range toTruncate {
			quoted[i] = pgx.Identifier{table}.Sanitize()
		}
		// The migrations seed rows (the install id, the everyone group, the
		// default calendar and chat channel); when SQLite has those tables,
		// SQLite's own rows replace them. Tables absent from a legacy SQLite
		// schema that are not referenced by truncated tables keep their seeds.
		if _, err := conn.ExecContext(ctx, `TRUNCATE `+strings.Join(quoted, ", ")+` RESTART IDENTITY`); err != nil {
			return nil, fmt.Errorf("failed to empty the PostgreSQL tables: %w", err)
		}
	}

	moved := make([]MovedTable, 0, len(tables))
	copiedTables := make([]string, 0, len(tables))
	for _, table := range tables {
		rebuilt := slices.Contains(rebuiltTables, table)
		if rebuilt {
			var got int64
			if err := conn.QueryRowContext(ctx, `SELECT COUNT(*) FROM `+pgx.Identifier{table}.Sanitize()).Scan(&got); err != nil {
				return nil, fmt.Errorf("failed to count %s in PostgreSQL: %w", table, err)
			}
			if got != 0 {
				return nil, fmt.Errorf("%s should be empty for rebuild, but has %d rows in PostgreSQL; nothing was committed", table, got)
			}
			moved = append(moved, MovedTable{Table: table, Rows: 0, Rebuilt: true})
			continue
		}

		if !sourceTables[table] {
			backfill, backfilled := missingTableBackfills[table]
			backfilled = backfilled && (backfill.sourceTable == "" || sourceTables[backfill.sourceTable])
			switch {
			case backfilled && backfill.sourceQuery != "":
				if err := backfillFromSource(ctx, source, conn, table, backfill); err != nil {
					return nil, err
				}
			case backfilled:
				if _, err := conn.ExecContext(ctx, backfill.query, backfill.args...); err != nil {
					return nil, fmt.Errorf("failed to fill %s for the copied accounts: %w", table, err)
				}
			}
			var got int64
			if err := conn.QueryRowContext(ctx, `SELECT COUNT(*) FROM `+pgx.Identifier{table}.Sanitize()).Scan(&got); err != nil {
				return nil, fmt.Errorf("failed to count %s in PostgreSQL: %w", table, err)
			}
			moved = append(moved, MovedTable{Table: table, Rows: got, Skipped: !backfilled, Backfilled: backfilled})
			continue
		}

		copiedCols, sourceCount, sourceChecksum, err := copyTable(ctx, source, conn, table)
		if err != nil {
			return nil, err
		}
		if err := advanceIdentities(ctx, conn, table); err != nil {
			return nil, fmt.Errorf("failed to move the id sequence of %s past its rows: %w", table, err)
		}

		var sqliteCount int64
		if err := source.QueryRowContext(ctx, `SELECT COUNT(*) FROM `+pgx.Identifier{table}.Sanitize()).Scan(&sqliteCount); err != nil {
			return nil, fmt.Errorf("failed to count %s in SQLite: %w", table, err)
		}
		if sqliteCount != sourceCount {
			return nil, fmt.Errorf("%s has %d rows in SQLite but %d were streamed; nothing was committed", table, sqliteCount, sourceCount)
		}

		if hooks.beforeVerify != nil {
			if err := hooks.beforeVerify(ctx, conn, table); err != nil {
				return nil, err
			}
		}

		targetCount, targetChecksum, err := verifyTableInPostgres(ctx, conn, table, copiedCols)
		if err != nil {
			return nil, err
		}
		if targetCount != sqliteCount {
			return nil, fmt.Errorf("%s has %d rows in SQLite but %d in PostgreSQL after the copy; nothing was committed",
				table, sqliteCount, targetCount)
		}
		if targetChecksum != sourceChecksum {
			return nil, fmt.Errorf("%s checksum mismatch after copy (SQLite %s != PostgreSQL %s); nothing was committed",
				table, sourceChecksum, targetChecksum)
		}

		upgraded, err := upgradeCopiedRows(ctx, source, conn, table)
		if err != nil {
			return nil, err
		}

		moved = append(moved, MovedTable{
			Table:    table,
			Rows:     targetCount,
			Checksum: targetChecksum,
			Upgraded: upgraded,
		})
		copiedTables = append(copiedTables, table)
	}

	if err := rebuildPostgresSearchIndexes(ctx, conn, pgTableSet, copiedTables); err != nil {
		return nil, err
	}

	return moved, nil
}

// backfillFromSource streams backfill.sourceQuery's rows out of SQLite, one row
// in memory at a time, and runs backfill.query on conn with each, converted to
// backfill.sourceTypes.
func backfillFromSource(ctx context.Context, source *sql.Tx, conn *sql.Conn, table string, backfill tableBackfill) error {
	types := backfill.sourceTypes
	rows, err := source.QueryContext(ctx, backfill.sourceQuery)
	if err != nil {
		return fmt.Errorf("failed to read what fills %s from SQLite: %w", table, err)
	}
	defer rows.Close()
	values := make([]any, len(types))
	pointers := make([]any, len(types))
	for i := range values {
		pointers[i] = &values[i]
	}
	for rows.Next() {
		if err := rows.Scan(pointers...); err != nil {
			return fmt.Errorf("failed to read what fills %s from SQLite: %w", table, err)
		}
		args := make([]any, len(values))
		for i, value := range values {
			if args[i], err = convertForPostgres(value, types[i]); err != nil {
				return fmt.Errorf("fill %s: %w", table, err)
			}
		}
		if _, err := conn.ExecContext(ctx, backfill.query, args...); err != nil {
			return fmt.Errorf("failed to fill %s from SQLite: %w", table, err)
		}
	}
	if err := rows.Err(); err != nil {
		return fmt.Errorf("failed to read what fills %s from SQLite: %w", table, err)
	}
	return nil
}

// upgradeCopiedRows runs each of table's copiedRowUpdates whose migration the
// SQLite database predates, and returns the migrations it repeated.
func upgradeCopiedRows(ctx context.Context, source *sql.Tx, conn *sql.Conn, table string) ([]string, error) {
	var upgraded []string
	for _, update := range copiedRowUpdates {
		if update.table != table {
			continue
		}
		var predates bool
		if update.column != "" {
			sqliteCols, err := sqliteTableColumns(ctx, source, table)
			if err != nil {
				return nil, fmt.Errorf("failed to read SQLite columns of %s: %w", table, err)
			}
			predates = !sqliteCols[update.column]
		} else {
			version, err := sqliteSchemaVersion(ctx, source)
			if err != nil {
				return nil, fmt.Errorf("failed to read the SQLite schema version: %w", err)
			}
			predates = version > 0 && version < update.version
		}
		if !predates {
			continue
		}
		if _, err := conn.ExecContext(ctx, update.query); err != nil {
			return nil, fmt.Errorf("failed to update %s as %s does: %w", table, update.migration, err)
		}
		upgraded = append(upgraded, update.migration)
	}
	return upgraded, nil
}

// sqliteSchemaVersion returns the migration version schema_migrations records
// in the SQLite database, or 0 when it records none.
func sqliteSchemaVersion(ctx context.Context, source *sql.Tx) (int64, error) {
	_, hasSchemaMigrations, err := sqliteSourceTables(ctx, source)
	if err != nil || !hasSchemaMigrations {
		return 0, err
	}
	var version int64
	err = source.QueryRowContext(ctx, `SELECT version FROM schema_migrations LIMIT 1`).Scan(&version)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, nil
	}
	return version, err
}

// computeTruncateTables returns every table in pgTables that must be truncated
// before copying: every table present in SQLite, every rebuiltTable, plus the
// transitive closure of tables that reference any table in that set via a
// foreign key. Tables absent from a legacy SQLite schema that are unaffected
// by those foreign keys keep their PostgreSQL migration seed rows.
func computeTruncateTables(pgTables []string, references map[string][]string, sourceTables map[string]bool) []string {
	truncateSet := make(map[string]bool, len(pgTables))
	for _, table := range pgTables {
		if sourceTables[table] || slices.Contains(rebuiltTables, table) {
			truncateSet[table] = true
		}
	}
	changed := true
	for changed {
		changed = false
		for _, table := range pgTables {
			if truncateSet[table] {
				continue
			}
			for _, ref := range references[table] {
				if truncateSet[ref] {
					truncateSet[table] = true
					changed = true
					break
				}
			}
		}
	}
	out := make([]string, 0, len(truncateSet))
	for _, table := range pgTables {
		if truncateSet[table] {
			out = append(out, table)
		}
	}
	return out
}

// rebuildPostgresSearchIndexes reindexes PostgreSQL's full-text and trigram
// search tables and refreshes planner statistics inside the migration
// transaction so search works on first boot.
func rebuildPostgresSearchIndexes(ctx context.Context, conn *sql.Conn, pgTableSet map[string]bool, copiedTables []string) error {
	for _, table := range searchIndexTables {
		if !pgTableSet[table] {
			continue
		}
		if _, err := conn.ExecContext(ctx, `REINDEX TABLE `+pgx.Identifier{table}.Sanitize()); err != nil {
			return fmt.Errorf("failed to rebuild search indexes on %s: %w", table, err)
		}
	}
	analyzed := make(map[string]bool, len(copiedTables)+len(searchIndexTables))
	for _, table := range copiedTables {
		if analyzed[table] {
			continue
		}
		analyzed[table] = true
		if _, err := conn.ExecContext(ctx, `ANALYZE `+pgx.Identifier{table}.Sanitize()); err != nil {
			return fmt.Errorf("failed to analyze %s: %w", table, err)
		}
	}
	for _, table := range searchIndexTables {
		if !pgTableSet[table] || analyzed[table] {
			continue
		}
		analyzed[table] = true
		if _, err := conn.ExecContext(ctx, `ANALYZE `+pgx.Identifier{table}.Sanitize()); err != nil {
			return fmt.Errorf("failed to analyze %s: %w", table, err)
		}
	}
	return nil
}

// refuseAccounts returns an error when the PostgreSQL database has a users
// table with a row in it, so it is in use. A database without the table, an
// empty one, is fine.
func refuseAccounts(ctx context.Context, target interface {
	QueryRowContext(ctx context.Context, query string, args ...any) *sql.Row
}) error {
	var hasUsers bool
	var accounts int64
	err := target.QueryRowContext(ctx,
		`SELECT to_regclass(quote_ident(current_schema()) || '.users') IS NOT NULL`).Scan(&hasUsers)
	if err == nil && hasUsers {
		err = target.QueryRowContext(ctx, `SELECT COUNT(*) FROM users`).Scan(&accounts)
	}
	if err != nil {
		return fmt.Errorf("failed to look for accounts in the PostgreSQL database (%w). Check the URL, and "+
			"that the database is running and reachable from here", err)
	}
	if accounts > 0 {
		return fmt.Errorf("the PostgreSQL database already has %d account(s), so it is in use, perhaps by an "+
			"earlier move that finished. Nothing was changed. Point the move at an empty database", accounts)
	}
	return nil
}

// postgresTablesAndRefs lists the schema's tables, migration bookkeeping tables
// aside, each after every table it references, along with the foreign-key map.
func postgresTablesAndRefs(ctx context.Context, conn *sql.Conn) ([]string, map[string][]string, error) {
	rows, err := conn.QueryContext(ctx, `
		SELECT table_name FROM information_schema.tables
		WHERE table_schema = current_schema() AND table_type = 'BASE TABLE'
			AND table_name NOT IN ('schema_migrations', 'quark_migrations')`)
	if err != nil {
		return nil, nil, fmt.Errorf("failed to list the PostgreSQL tables: %w", err)
	}
	tables, err := scanStrings(rows)
	if err != nil {
		return nil, nil, fmt.Errorf("failed to list the PostgreSQL tables: %w", err)
	}

	rows, err = conn.QueryContext(ctx, `
		SELECT DISTINCT referencing.relname, referenced.relname
		FROM pg_constraint c
		JOIN pg_class referencing ON referencing.oid = c.conrelid
		JOIN pg_class referenced ON referenced.oid = c.confrelid
		JOIN pg_namespace n ON n.oid = c.connamespace
		WHERE c.contype = 'f' AND n.nspname = current_schema()`)
	if err != nil {
		return nil, nil, fmt.Errorf("failed to read the PostgreSQL foreign keys: %w", err)
	}
	references := map[string][]string{}
	for rows.Next() {
		var from, to string
		if err := rows.Scan(&from, &to); err != nil {
			rows.Close()
			return nil, nil, err
		}
		references[from] = append(references[from], to)
	}
	if err := errors.Join(rows.Err(), rows.Close()); err != nil {
		return nil, nil, fmt.Errorf("failed to read the PostgreSQL foreign keys: %w", err)
	}
	ordered, err := dependencyOrder(tables, references)
	if err != nil {
		return nil, nil, err
	}
	return ordered, references, nil
}

// dependencyOrder sorts tables so each comes after every table it references,
// alphabetically among those free to go next. A table referencing itself
// (an album's parent album) is no constraint on the order: its rows arrive in
// one COPY, and PostgreSQL checks a foreign key at the end of the statement.
func dependencyOrder(tables []string, references map[string][]string) ([]string, error) {
	remaining := slices.Sorted(slices.Values(tables))
	ordered := make([]string, 0, len(tables))
	for len(remaining) > 0 {
		next := slices.IndexFunc(remaining, func(table string) bool {
			for _, referenced := range references[table] {
				if referenced != table && slices.Contains(remaining, referenced) {
					return false
				}
			}
			return true
		})
		if next < 0 {
			return nil, fmt.Errorf("the foreign keys among %s form a cycle, so no copy order satisfies them",
				strings.Join(remaining, ", "))
		}
		ordered = append(ordered, remaining[next])
		remaining = slices.Delete(remaining, next, next+1)
	}
	return ordered, nil
}

// copyTable streams table's rows out of SQLite and into PostgreSQL with COPY,
// one row in memory at a time, intersecting PostgreSQL's non-generated columns
// with SQLite's declared columns so legacy schemas migrate cleanly. It returns
// the copied column specs, row count, and deterministic SHA-256 checksum over
// the streamed canonical rows.
func copyTable(ctx context.Context, source *sql.Tx, conn *sql.Conn, table string) ([]columnSpec, int64, string, error) {
	rows, err := conn.QueryContext(ctx, `
		SELECT column_name, data_type FROM information_schema.columns
		WHERE table_schema = current_schema() AND table_name = $1 AND is_generated = 'NEVER'
		ORDER BY ordinal_position`, table)
	if err != nil {
		return nil, 0, "", fmt.Errorf("failed to read the columns of %s: %w", table, err)
	}
	var pgCols []columnSpec
	for rows.Next() {
		var col columnSpec
		if err := rows.Scan(&col.name, &col.dataType); err != nil {
			rows.Close()
			return nil, 0, "", err
		}
		pgCols = append(pgCols, col)
	}
	if err := errors.Join(rows.Err(), rows.Close()); err != nil {
		return nil, 0, "", fmt.Errorf("failed to read the columns of %s: %w", table, err)
	}

	sqliteCols, err := sqliteTableColumns(ctx, source, table)
	if err != nil {
		return nil, 0, "", fmt.Errorf("failed to read SQLite columns of %s: %w", table, err)
	}
	cols := intersectColumns(pgCols, sqliteCols)
	if len(cols) == 0 {
		return nil, 0, "", fmt.Errorf("table %s has no columns in common between SQLite and PostgreSQL", table)
	}

	columnNames := make([]string, len(cols))
	quoted := make([]string, len(cols))
	for i, col := range cols {
		columnNames[i] = col.name
		quoted[i] = pgx.Identifier{col.name}.Sanitize()
	}

	sourceRows, err := source.QueryContext(ctx,
		`SELECT `+strings.Join(quoted, ", ")+` FROM `+pgx.Identifier{table}.Sanitize())
	if err != nil {
		return nil, 0, "", fmt.Errorf("failed to read %s from SQLite: %w", table, err)
	}
	defer sourceRows.Close()

	hasher := newTableChecksumBuilder(table, cols)
	values := make([]any, len(cols))
	pointers := make([]any, len(cols))
	for i := range values {
		pointers[i] = &values[i]
	}
	next := func() ([]any, error) {
		if !sourceRows.Next() {
			return nil, sourceRows.Err()
		}
		if err := sourceRows.Scan(pointers...); err != nil {
			return nil, err
		}
		row := make([]any, len(values))
		for i, value := range values {
			converted, err := convertForPostgres(value, cols[i].dataType)
			if err != nil {
				return nil, fmt.Errorf("%s.%s: %w", table, cols[i].name, err)
			}
			row[i] = converted
		}
		if err := hasher.AddRow(row); err != nil {
			return nil, fmt.Errorf("hash %s: %w", table, err)
		}
		return row, nil
	}
	err = conn.Raw(func(driverConn any) error {
		_, copyErr := driverConn.(*stdlib.Conn).Conn().CopyFrom(ctx, pgx.Identifier{table}, columnNames, pgx.CopyFromFunc(next))
		if copyErr != nil {
			return fmt.Errorf("failed to copy %s: %w", table, copyErr)
		}
		return nil
	})
	if err != nil {
		return nil, 0, "", err
	}
	return cols, hasher.Count(), hasher.Sum(), nil
}

// verifyTableInPostgres reads back the copied columns of table from PostgreSQL
// inside the active transaction and computes the deterministic row count and
// SHA-256 table checksum using the same canonical encoder used for SQLite.
func verifyTableInPostgres(ctx context.Context, conn *sql.Conn, table string, cols []columnSpec) (int64, string, error) {
	quoted := make([]string, len(cols))
	for i, col := range cols {
		quoted[i] = pgx.Identifier{col.name}.Sanitize()
	}
	rows, err := conn.QueryContext(ctx,
		`SELECT `+strings.Join(quoted, ", ")+` FROM `+pgx.Identifier{table}.Sanitize())
	if err != nil {
		return 0, "", fmt.Errorf("failed to verify %s in PostgreSQL: %w", table, err)
	}
	defer rows.Close()

	hasher := newTableChecksumBuilder(table, cols)
	values := make([]any, len(cols))
	pointers := make([]any, len(cols))
	for i := range values {
		pointers[i] = &values[i]
	}
	row := make([]any, len(cols))
	for rows.Next() {
		if err := rows.Scan(pointers...); err != nil {
			return 0, "", fmt.Errorf("failed to scan %s during PostgreSQL verification: %w", table, err)
		}
		for i, value := range values {
			converted, err := convertForPostgres(value, cols[i].dataType)
			if err != nil {
				return 0, "", fmt.Errorf("verify %s.%s: %w", table, cols[i].name, err)
			}
			row[i] = converted
		}
		if err := hasher.AddRow(row); err != nil {
			return 0, "", fmt.Errorf("hash %s in PostgreSQL: %w", table, err)
		}
	}
	if err := rows.Err(); err != nil {
		return 0, "", fmt.Errorf("failed to verify %s in PostgreSQL: %w", table, err)
	}
	return hasher.Count(), hasher.Sum(), nil
}

// tableChecksumBuilder computes a deterministic, scan-order-independent SHA-256
// checksum over a table's canonically serialized rows.
type tableChecksumBuilder struct {
	table     string
	cols      []columnSpec
	rowHashes [][sha256.Size]byte
	buf       bytes.Buffer
}

func newTableChecksumBuilder(table string, cols []columnSpec) *tableChecksumBuilder {
	return &tableChecksumBuilder{
		table: table,
		cols:  cols,
	}
}

func (b *tableChecksumBuilder) AddRow(values []any) error {
	if len(values) != len(b.cols) {
		return fmt.Errorf("row has %d values, want %d", len(values), len(b.cols))
	}
	b.buf.Reset()
	for i, val := range values {
		if err := encodeCanonicalValue(&b.buf, val, b.cols[i].dataType); err != nil {
			return fmt.Errorf("column %s: %w", b.cols[i].name, err)
		}
	}
	b.rowHashes = append(b.rowHashes, sha256.Sum256(b.buf.Bytes()))
	return nil
}

func (b *tableChecksumBuilder) Count() int64 {
	return int64(len(b.rowHashes))
}

func (b *tableChecksumBuilder) Sum() string {
	hashes := slices.Clone(b.rowHashes)
	slices.SortFunc(hashes, func(a, c [sha256.Size]byte) int {
		return bytes.Compare(a[:], c[:])
	})

	h := sha256.New()
	writeLengthPrefixed(h, "quark-table-checksum-v1")
	writeLengthPrefixed(h, b.table)
	writeUint64(h, uint64(len(b.cols)))
	for _, col := range b.cols {
		writeLengthPrefixed(h, col.name)
		writeLengthPrefixed(h, col.dataType)
	}
	writeUint64(h, uint64(len(hashes)))
	for i := range hashes {
		_, _ = h.Write(hashes[i][:])
	}
	return hex.EncodeToString(h.Sum(nil))
}

func writeUint64(w io.Writer, n uint64) {
	var buf [8]byte
	binary.BigEndian.PutUint64(buf[:], n)
	_, _ = w.Write(buf[:])
}

func writeLengthPrefixed(w io.Writer, s string) {
	writeUint64(w, uint64(len(s)))
	_, _ = io.WriteString(w, s)
}

// encodeCanonicalValue writes a type-tagged, unambiguous binary encoding of a
// normalized value (produced by convertForPostgres) into buf so SQLite and
// PostgreSQL produce byte-for-byte identical row hashes.
func encodeCanonicalValue(buf *bytes.Buffer, value any, dataType string) error {
	if value == nil {
		buf.WriteByte('N')
		return nil
	}
	switch dataType {
	case "timestamp with time zone":
		t, ok := value.(time.Time)
		if !ok {
			return fmt.Errorf("expected time.Time, got %T", value)
		}
		formatted := t.UTC().Truncate(time.Microsecond).Format("2006-01-02T15:04:05.000000Z07:00")
		buf.WriteByte('T')
		writeLengthPrefixed(buf, formatted)
		return nil
	case "boolean":
		b, ok := value.(bool)
		if !ok {
			return fmt.Errorf("expected bool, got %T", value)
		}
		buf.WriteByte('B')
		if b {
			buf.WriteByte(1)
		} else {
			buf.WriteByte(0)
		}
		return nil
	case "bigint":
		n, ok := value.(int64)
		if !ok {
			return fmt.Errorf("expected int64, got %T", value)
		}
		buf.WriteByte('I')
		writeUint64(buf, uint64(n))
		return nil
	case "double precision":
		f, ok := value.(float64)
		if !ok {
			return fmt.Errorf("expected float64, got %T", value)
		}
		if f == 0 {
			// Canonicalize -0.0 and +0.0 identically.
			f = 0
		}
		var bits uint64
		if math.IsNaN(f) {
			bits = math.Float64bits(math.NaN())
		} else {
			bits = math.Float64bits(f)
		}
		buf.WriteByte('F')
		writeUint64(buf, bits)
		return nil
	case "bytea":
		b, ok := value.([]byte)
		if !ok {
			return fmt.Errorf("expected []byte, got %T", value)
		}
		buf.WriteByte('X')
		writeUint64(buf, uint64(len(b)))
		buf.Write(b)
		return nil
	case "text":
		s, ok := value.(string)
		if !ok {
			return fmt.Errorf("expected string, got %T", value)
		}
		buf.WriteByte('S')
		writeLengthPrefixed(buf, s)
		return nil
	default:
		return fmt.Errorf("unsupported column type %q", dataType)
	}
}

// writePostgresMigrationReceipt persists receipt as a JSON row in PostgreSQL's
// settings table inside the active migration transaction.
func writePostgresMigrationReceipt(ctx context.Context, conn *sql.Conn, receipt SQLiteMigrationReceipt) error {
	encoded, err := json.Marshal(receipt)
	if err != nil {
		return fmt.Errorf("failed to marshal migration receipt: %w", err)
	}
	if _, err := conn.ExecContext(ctx,
		`INSERT INTO settings (key, value) VALUES ($1, $2) ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value`,
		SQLiteMigrationReceiptSettingKey, string(encoded),
	); err != nil {
		return fmt.Errorf("failed to record migration receipt in PostgreSQL settings: %w", err)
	}
	return nil
}

// convertForPostgres turns a value read from SQLite (or PostgreSQL during
// verification) into what a PostgreSQL column of dataType (information_schema's
// name for it) takes. SQLite stores any value in any column, and the driver
// hands back what was stored: a DATETIME as a time.Time or as text, a flag as
// an integer. Timestamps are normalized to UTC microsecond precision to match
// PostgreSQL TIMESTAMPTZ storage.
func convertForPostgres(value any, dataType string) (any, error) {
	if value == nil {
		return nil, nil
	}
	switch dataType {
	case "timestamp with time zone":
		switch v := value.(type) {
		case time.Time:
			return v.UTC().Truncate(time.Microsecond), nil
		case string:
			for _, layout := range moveTimeLayouts {
				if t, err := time.ParseInLocation(layout, v, time.UTC); err == nil {
					return t.UTC().Truncate(time.Microsecond), nil
				}
			}
			return nil, fmt.Errorf("%q is not a time SQLite writes", v)
		}
	case "boolean":
		switch v := value.(type) {
		case bool:
			return v, nil
		case int64:
			return v != 0, nil
		}
	case "bigint":
		switch v := value.(type) {
		case int64:
			return v, nil
		case int32:
			return int64(v), nil
		}
	case "double precision":
		switch v := value.(type) {
		case float64:
			return v, nil
		case float32:
			return float64(v), nil
		case int64:
			return float64(v), nil
		}
	case "bytea":
		switch v := value.(type) {
		case []byte:
			// The driver scans an empty BLOB as a nil slice, which pgx's COPY
			// writes as NULL. A SQL NULL never gets here: it is a nil value.
			if v == nil {
				return []byte{}, nil
			}
			return v, nil
		case string:
			return []byte(v), nil
		}
	case "text":
		switch v := value.(type) {
		case string:
			return v, nil
		case []byte:
			return string(v), nil
		case int64:
			return strconv.FormatInt(v, 10), nil
		case float64:
			return strconv.FormatFloat(v, 'g', -1, 64), nil
		}
	}
	return nil, fmt.Errorf("cannot store a %T (%v) in a %s column", value, value, dataType)
}

// scanStrings reads one text column from every row and closes rows.
func scanStrings(rows *sql.Rows) ([]string, error) {
	values := []string{}
	for rows.Next() {
		var value string
		if err := rows.Scan(&value); err != nil {
			rows.Close()
			return nil, err
		}
		values = append(values, value)
	}
	return values, errors.Join(rows.Err(), rows.Close())
}
