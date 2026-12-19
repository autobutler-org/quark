package db

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

const (
	// SQLiteDBFilename is the legacy SQLite database file in the data directory.
	SQLiteDBFilename = "quark.db"
	// SQLiteBackupFilename is where quark.db is archived untouched after a
	// verified PostgreSQL migration commits.
	SQLiteBackupFilename = "quark.db.pre-postgres.bak"
	// SQLiteReceiptFilename is the JSON sidecar receipt written alongside the
	// archived SQLite backup.
	SQLiteReceiptFilename = "quark.db.migrated.json"
	// SQLiteMigrationReceiptSettingKey is the settings table key holding the
	// JSON receipt committed inside the PostgreSQL migration transaction.
	SQLiteMigrationReceiptSettingKey = "sqliteMigrationReceipt"

	migrationReceiptVersion = 1
)

// SQLiteMigrationReceipt records a completed, checksum-verified migration from
// SQLite to PostgreSQL. It is stored both inside PostgreSQL's settings table
// (atomically in the migration transaction) and as a JSON sidecar file at
// <dataDir>/quark.db.migrated.json.
type SQLiteMigrationReceipt struct {
	Version           int                 `json:"version"`
	MigratedAt        time.Time           `json:"migratedAt"`
	SourcePath        string              `json:"sourcePath"`
	SourceFingerprint string              `json:"sourceFingerprint"`
	ArchivedPath      string              `json:"archivedPath,omitempty"`
	TotalRows         int64               `json:"totalRows"`
	Tables            []MovedTableReceipt `json:"tables"`
}

// MovedTableReceipt is the per-table entry inside SQLiteMigrationReceipt.
type MovedTableReceipt struct {
	Table    string `json:"table"`
	Rows     int64  `json:"rows"`
	Checksum string `json:"checksum,omitempty"`
	Rebuilt  bool   `json:"rebuilt,omitempty"`
	Skipped  bool   `json:"skipped,omitempty"`
	// Backfilled is MovedTable.Backfilled.
	Backfilled bool `json:"backfilled,omitempty"`
	// Upgraded is MovedTable.Upgraded.
	Upgraded []string `json:"upgraded,omitempty"`
}

// AutoMigrateAction describes what AutoMigrateSQLiteToPostgres did on startup.
type AutoMigrateAction string

const (
	// AutoMigrateNoOp means no unmigrated quark.db was found in the data directory.
	AutoMigrateNoOp AutoMigrateAction = "noop"
	// AutoMigrateCompleted means quark.db was migrated to PostgreSQL, verified,
	// recorded, and archived.
	AutoMigrateCompleted AutoMigrateAction = "completed"
	// AutoMigrateRecoveredArchive means PostgreSQL already held a committed
	// migration receipt matching quark.db's fingerprint (for example after a
	// power cut between COMMIT and file rename), so quark.db was archived and
	// the local sidecar receipt was written without re-copying rows.
	AutoMigrateRecoveredArchive AutoMigrateAction = "recovered_archive"
)

// AutoMigrateParams configures pre-serve SQLite-to-PostgreSQL auto-migration.
type AutoMigrateParams struct {
	// DataDir is the Quark data directory that holds quark.db when upgrading
	// from SQLite.
	DataDir string
	// PostgresURL is the target PostgreSQL connection URL. It carries a
	// password, so it is never logged or included in errors.
	PostgresURL string
}

// AutoMigrateResult reports the outcome of AutoMigrateSQLiteToPostgres.
type AutoMigrateResult struct {
	Action       AutoMigrateAction
	Receipt      *SQLiteMigrationReceipt
	ReceiptPath  string
	ArchivedPath string
	Elapsed      time.Duration
}

// Summary formats a concise operator-facing log line for a non-noop migration.
func (r AutoMigrateResult) Summary() string {
	switch r.Action {
	case AutoMigrateCompleted:
		var rows int64
		var verified int
		if r.Receipt != nil {
			rows = r.Receipt.TotalRows
			for _, t := range r.Receipt.Tables {
				if !t.Rebuilt && !t.Skipped && !t.Backfilled {
					verified++
				}
			}
		}
		return fmt.Sprintf(
			"Migrated SQLite database to PostgreSQL (%d rows across %d verified tables in %s); archived original to %s and wrote receipt to %s",
			rows, verified, r.Elapsed.Round(time.Millisecond), r.ArchivedPath, r.ReceiptPath,
		)
	case AutoMigrateRecoveredArchive:
		return fmt.Sprintf(
			"Detected already-committed PostgreSQL migration matching quark.db; archived original to %s and wrote receipt to %s",
			r.ArchivedPath, r.ReceiptPath,
		)
	default:
		return "No SQLite database to migrate"
	}
}

// autoMigrateOps abstracts the PostgreSQL operations so the crash-recovery
// state machine can be unit-tested without a live PostgreSQL server.
type autoMigrateOps struct {
	readReceipt func(ctx context.Context, postgresURL string) (*SQLiteMigrationReceipt, error)
	move        func(ctx context.Context, params MoveToPostgresParams) (MoveToPostgresResult, error)
}

func defaultAutoMigrateOps() autoMigrateOps {
	return autoMigrateOps{
		readReceipt: readPostgresMigrationReceipt,
		move:        MoveToPostgres,
	}
}

// AutoMigrateSQLiteToPostgres runs the zero-touch, idempotent, crash-safe
// SQLite-to-PostgreSQL upgrade before the server opens its main database pool.
//
// If no quark.db exists in DataDir, it returns AutoMigrateNoOp immediately with
// zero database connections. Otherwise it fingerprints quark.db read-only and
// checks PostgreSQL for an already-committed receipt:
//
//   - If PostgreSQL already holds a receipt with the same source fingerprint
//     (e.g. power was cut after COMMIT but before archiving quark.db, or an
//     operator ran `quark move-to-postgres` earlier), it writes the sidecar
//     receipt and archives quark.db without re-copying or failing.
//   - If PostgreSQL holds a receipt with a different fingerprint, it refuses
//     without modifying either database or quark.db.
//   - If no receipt exists, it runs MoveToPostgres with checksum verification
//     and transactional receipt recording, then writes quark.db.migrated.json
//     and renames quark.db (and any -wal/-shm sidecars) to
//     quark.db.pre-postgres.bak.
func AutoMigrateSQLiteToPostgres(ctx context.Context, params AutoMigrateParams) (AutoMigrateResult, error) {
	return autoMigrateSQLiteToPostgres(ctx, params, defaultAutoMigrateOps())
}

func autoMigrateSQLiteToPostgres(ctx context.Context, params AutoMigrateParams, ops autoMigrateOps) (AutoMigrateResult, error) {
	start := time.Now()
	if strings.TrimSpace(params.DataDir) == "" {
		return AutoMigrateResult{}, errors.New("auto-migration requires a data directory")
	}
	if strings.TrimSpace(params.PostgresURL) == "" {
		return AutoMigrateResult{}, fmt.Errorf("auto-migration requires %s", DatabaseURLEnv)
	}

	sqlitePath := filepath.Join(params.DataDir, SQLiteDBFilename)
	if _, err := os.Stat(sqlitePath); errors.Is(err, os.ErrNotExist) {
		return AutoMigrateResult{Action: AutoMigrateNoOp, Elapsed: time.Since(start)}, nil
	} else if err != nil {
		return AutoMigrateResult{}, fmt.Errorf("failed to inspect %s: %w", sqlitePath, err)
	}

	fingerprint, err := fingerprintSQLite(sqlitePath)
	if err != nil {
		return AutoMigrateResult{}, err
	}

	backupPath := filepath.Join(params.DataDir, SQLiteBackupFilename)
	receiptPath := filepath.Join(params.DataDir, SQLiteReceiptFilename)

	existing, err := ops.readReceipt(ctx, params.PostgresURL)
	if err != nil {
		return AutoMigrateResult{}, err
	}
	if existing != nil {
		if existing.SourceFingerprint != fingerprint {
			return AutoMigrateResult{}, fmt.Errorf(
				"PostgreSQL already recorded a migration from a different SQLite database (committed %s, found %s at %s). "+
					"Nothing was changed; inspect %s before removing or archiving it manually",
				shortHash(existing.SourceFingerprint), shortHash(fingerprint), sqlitePath, sqlitePath,
			)
		}
		archivedPath := nextAvailableArchivePath(backupPath)
		recovered := *existing
		recovered.ArchivedPath = archivedPath
		if err := writeMigrationReceiptFile(receiptPath, recovered); err != nil {
			return AutoMigrateResult{}, err
		}
		if err := archiveSQLiteFiles(sqlitePath, archivedPath); err != nil {
			return AutoMigrateResult{}, err
		}
		return AutoMigrateResult{
			Action:       AutoMigrateRecoveredArchive,
			Receipt:      &recovered,
			ReceiptPath:  receiptPath,
			ArchivedPath: archivedPath,
			Elapsed:      time.Since(start),
		}, nil
	}

	archivedPath := nextAvailableArchivePath(backupPath)
	moved, err := ops.move(ctx, MoveToPostgresParams{
		SQLitePath:        sqlitePath,
		PostgresURL:       params.PostgresURL,
		RecordReceipt:     true,
		SourceFingerprint: fingerprint,
		ArchivedPath:      archivedPath,
	})
	if err != nil {
		return AutoMigrateResult{}, err
	}

	receipt := moved.Receipt
	if receipt == nil {
		built := buildMigrationReceipt(sqlitePath, fingerprint, archivedPath, moved.Tables, time.Now().UTC())
		receipt = &built
	} else {
		copied := *receipt
		copied.ArchivedPath = archivedPath
		receipt = &copied
	}

	if err := writeMigrationReceiptFile(receiptPath, *receipt); err != nil {
		return AutoMigrateResult{}, err
	}
	if err := archiveSQLiteFiles(sqlitePath, archivedPath); err != nil {
		return AutoMigrateResult{}, err
	}

	return AutoMigrateResult{
		Action:       AutoMigrateCompleted,
		Receipt:      receipt,
		ReceiptPath:  receiptPath,
		ArchivedPath: archivedPath,
		Elapsed:      time.Since(start),
	}, nil
}

// readPostgresMigrationReceipt inspects PostgreSQL's settings table for an
// already-committed SQLiteMigrationReceipt. An empty database (no settings
// table yet) or a database without a receipt returns (nil, nil).
func readPostgresMigrationReceipt(ctx context.Context, postgresURL string) (*SQLiteMigrationReceipt, error) {
	config, err := pgx.ParseConfig(postgresURL)
	if err != nil {
		return nil, fmt.Errorf("not a PostgreSQL connection URL: %w", err)
	}
	config.RuntimeParams["timezone"] = "UTC"
	pool := openPostgresPool(*config)
	defer pool.Close()
	return migrationReceiptIn(ctx, pool)
}

// migrationReceiptIn is readPostgresMigrationReceipt over an open pool or
// transaction.
func migrationReceiptIn(ctx context.Context, pool interface {
	QueryRowContext(ctx context.Context, query string, args ...any) *sql.Row
}) (*SQLiteMigrationReceipt, error) {
	var hasSettings bool
	if err := pool.QueryRowContext(ctx,
		`SELECT to_regclass(quote_ident(current_schema()) || '.settings') IS NOT NULL`,
	).Scan(&hasSettings); err != nil {
		return nil, fmt.Errorf("failed to check PostgreSQL migration receipt: %w", err)
	}
	if !hasSettings {
		return nil, nil
	}

	var raw string
	err := pool.QueryRowContext(ctx, `SELECT value FROM settings WHERE key = $1`, SQLiteMigrationReceiptSettingKey).Scan(&raw)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("failed to read PostgreSQL migration receipt: %w", err)
	}

	var receipt SQLiteMigrationReceipt
	if err := json.Unmarshal([]byte(raw), &receipt); err != nil {
		return nil, fmt.Errorf("failed to parse PostgreSQL migration receipt: %w", err)
	}
	if receipt.SourceFingerprint == "" {
		return nil, errors.New("PostgreSQL migration receipt is missing sourceFingerprint")
	}
	return &receipt, nil
}

// RepairSkippedAppGrants grants every app in AppsGrantedOnUpgrade to every
// account when PostgreSQL holds a migration receipt listing user_app_grants as
// skipped and no account holds any grant: an install that moved from SQLite
// before the move learned to backfill the table (#5122, #5127), and no admin
// has set the default apps since (#5132). Otherwise it changes nothing. Every
// app is the default until one is set, and every account it grants follows
// it: migration 104 marked these accounts customized for holding no app, and
// on a schema that predates 104 the migration finds every app held. It
// returns how many grants it added. Once it has run, grants exist, so later
// starts do nothing.
func RepairSkippedAppGrants(ctx context.Context, postgresURL string) (int64, error) {
	config, err := pgx.ParseConfig(postgresURL)
	if err != nil {
		return 0, fmt.Errorf("not a PostgreSQL connection URL: %w", err)
	}
	config.RuntimeParams["timezone"] = "UTC"
	pool := openPostgresPool(*config)
	defer pool.Close()

	tx, err := pool.BeginTx(ctx, nil)
	if err != nil {
		return 0, fmt.Errorf("failed to start the app grant repair: %w", err)
	}
	defer func() { _ = tx.Rollback() }()

	receipt, err := migrationReceiptIn(ctx, tx)
	if err != nil || receipt == nil {
		return 0, err
	}
	if !slices.ContainsFunc(receipt.Tables, func(t MovedTableReceipt) bool {
		return t.Table == "user_app_grants" && t.Skipped
	}) {
		return 0, nil
	}
	// The table exists, so the lock every writer of the grants takes keeps
	// the check below true until this commits (#5132).
	if err := New(tx).LockAppGrants(ctx); err != nil {
		return 0, fmt.Errorf("failed to lock app grants: %w", err)
	}
	// Once an admin has set the default apps, no grant at all can be what
	// they chose (#5132): an empty default.
	var held bool
	if err := tx.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM user_app_grants)
		OR EXISTS (SELECT 1 FROM settings WHERE key = $1)`, DefaultAppsSettingKey).Scan(&held); err != nil {
		return 0, fmt.Errorf("failed to check app grants: %w", err)
	}
	if held {
		return 0, nil
	}
	// Serve runs this before the migrations, so on the first start after
	// upgrading the schema may predate 104 and users.apps_customized. Then
	// there is nothing to clear: 104 counts the nine grants added below and
	// has every account follow the default.
	var hasCustomized bool
	if err := tx.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM information_schema.columns
		WHERE table_schema = current_schema() AND table_name = 'users' AND column_name = 'apps_customized')`).Scan(&hasCustomized); err != nil {
		return 0, fmt.Errorf("failed to check for users.apps_customized: %w", err)
	}
	if hasCustomized {
		if _, err := tx.ExecContext(ctx, `UPDATE users SET apps_customized = FALSE`); err != nil {
			return 0, fmt.Errorf("failed to have every account follow the default apps: %w", err)
		}
	}
	backfill := missingTableBackfills["user_app_grants"]
	result, err := tx.ExecContext(ctx, backfill.query, backfill.args...)
	if err != nil {
		return 0, fmt.Errorf("failed to grant every app to every account: %w", err)
	}
	granted, err := result.RowsAffected()
	if err != nil {
		return 0, fmt.Errorf("failed to count app grants: %w", err)
	}
	if err := tx.Commit(); err != nil {
		return 0, fmt.Errorf("failed to commit the app grant repair: %w", err)
	}
	return granted, nil
}

func buildMigrationReceipt(sourcePath, fingerprint, archivedPath string, tables []MovedTable, migratedAt time.Time) SQLiteMigrationReceipt {
	var totalRows int64
	entries := make([]MovedTableReceipt, 0, len(tables))
	for _, t := range tables {
		if !t.Rebuilt && !t.Skipped && !t.Backfilled {
			totalRows += t.Rows
		}
		entries = append(entries, MovedTableReceipt(t))
	}
	return SQLiteMigrationReceipt{
		Version:           migrationReceiptVersion,
		MigratedAt:        migratedAt.UTC(),
		SourcePath:        sourcePath,
		SourceFingerprint: fingerprint,
		ArchivedPath:      archivedPath,
		TotalRows:         totalRows,
		Tables:            entries,
	}
}

// writeMigrationReceiptFile writes receipt as formatted JSON atomically via a
// temporary file in the same directory, synced before rename.
func writeMigrationReceiptFile(path string, receipt SQLiteMigrationReceipt) error {
	encoded, err := json.MarshalIndent(receipt, "", "  ")
	if err != nil {
		return fmt.Errorf("failed to marshal migration receipt: %w", err)
	}
	encoded = append(encoded, '\n')

	dir := filepath.Dir(path)
	tmp, err := os.CreateTemp(dir, ".quark.db.migrated.*.tmp")
	if err != nil {
		return fmt.Errorf("failed to create temporary receipt file in %s: %w", dir, err)
	}
	tmpPath := tmp.Name()
	cleanupTmp := true
	defer func() {
		if cleanupTmp {
			_ = os.Remove(tmpPath)
		}
	}()

	if _, err := tmp.Write(encoded); err != nil {
		_ = tmp.Close()
		return fmt.Errorf("failed to write migration receipt: %w", err)
	}
	if err := tmp.Sync(); err != nil {
		_ = tmp.Close()
		return fmt.Errorf("failed to sync migration receipt: %w", err)
	}
	if err := tmp.Chmod(0600); err != nil {
		_ = tmp.Close()
		return fmt.Errorf("failed to set permissions on migration receipt: %w", err)
	}
	if err := tmp.Close(); err != nil {
		return fmt.Errorf("failed to close migration receipt: %w", err)
	}
	if err := os.Rename(tmpPath, path); err != nil {
		return fmt.Errorf("failed to install migration receipt %s: %w", path, err)
	}
	cleanupTmp = false
	syncDir(dir)
	return nil
}

// nextAvailableArchivePath returns backupPath unless it already exists on disk,
// in which case it appends a UTC timestamp (and counter if needed) so an older
// rollback backup is never overwritten.
func nextAvailableArchivePath(backupPath string) string {
	if _, err := os.Stat(backupPath); errors.Is(err, os.ErrNotExist) {
		return backupPath
	}
	base := strings.TrimSuffix(backupPath, ".bak")
	stamp := time.Now().UTC().Format("20060102T150405Z")
	candidate := fmt.Sprintf("%s.%s.bak", base, stamp)
	for i := 1; ; i++ {
		if _, err := os.Stat(candidate); errors.Is(err, os.ErrNotExist) {
			return candidate
		}
		candidate = fmt.Sprintf("%s.%s.%d.bak", base, stamp, i)
	}
}

// archiveSQLiteFiles atomically renames sqlitePath to archivedPath along with
// any -wal and -shm sidecar files so the rollback backup stays complete and no
// orphaned SQLite files remain in the data directory.
func archiveSQLiteFiles(sqlitePath, archivedPath string) error {
	if err := os.Rename(sqlitePath, archivedPath); err != nil {
		return fmt.Errorf("failed to archive %s to %s: %w", sqlitePath, archivedPath, err)
	}
	for _, suffix := range []string{"-wal", "-shm"} {
		src := sqlitePath + suffix
		if !fileExists(src) {
			continue
		}
		if err := os.Rename(src, archivedPath+suffix); err != nil && !errors.Is(err, os.ErrNotExist) {
			return fmt.Errorf("failed to archive %s to %s: %w", src, archivedPath+suffix, err)
		}
	}
	syncDir(filepath.Dir(sqlitePath))
	return nil
}

// syncDir flushes directory metadata after a rename on platforms that support
// fsync on directories; errors are ignored because some filesystems do not.
func syncDir(dir string) {
	d, err := os.Open(dir)
	if err != nil {
		return
	}
	_ = d.Sync()
	_ = d.Close()
}

func shortHash(h string) string {
	if len(h) <= 12 {
		return h
	}
	return h[:12]
}
