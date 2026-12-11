package backup

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

const backupPostgresFilename = "postgres_backup.dump"

var (
	// ErrPostgresToolsNotFound reports that pg_dump or pg_restore is not
	// installed on PATH.
	ErrPostgresToolsNotFound = errors.New("PostgreSQL client tools (pg_dump/pg_restore) not found on PATH")
	// ErrPostgresRestoreRoleRequired reports a drive that does not have the
	// snapshot-backup role.
	ErrPostgresRestoreRoleRequired = errors.New("a PostgreSQL backup is restored only from a drive with the snapshot-backup role")
)

type pgCommandRunner struct {
	lookPath func(name string) (string, error)
	run      func(ctx context.Context, name string, args []string, env []string) ([]byte, error)
	connInfo func(ctx context.Context, sqlDB *sql.DB) (db.PostgresConnInfo, error)
}

var pgRunner = pgCommandRunner{
	lookPath: exec.LookPath,
	run: func(ctx context.Context, name string, args []string, env []string) ([]byte, error) {
		cmd := exec.CommandContext(ctx, name, args...)
		cmd.Env = append(os.Environ(), env...)
		return cmd.CombinedOutput()
	},
	connInfo: db.PostgresConnectionInfo,
}

// ExportPostgres writes a custom-format pg_dump of liveDB to
// postgres_backup.dump in targetDir and returns its path (#4606). A failed
// export leaves any previous backup intact.
func ExportPostgres(ctx context.Context, liveDB *sql.DB, targetDir string) (string, error) {
	return exportPostgresDump(ctx, liveDB, targetDir, backupPostgresFilename, nil, nil)
}

// ImportPostgres restores postgres_backup.dump from backupDir into liveDB
// using pg_restore in a single transaction (#4606).
func ImportPostgres(ctx context.Context, liveDB *sql.DB, backupDir string) error {
	return importPostgresDump(ctx, liveDB, filepath.Join(backupDir, backupPostgresFilename), nil)
}

// RestorePostgres restores the full PostgreSQL backup a snapshot wrote to the
// drive params.DeviceSerial names, from params.Run or the newest complete run.
func RestorePostgres(params RestorePostgresParams) (PostgresImportResult, error) {
	drive, err := fileutil.FilesVFS(params.Registry, params.DeviceSerial)
	if err != nil {
		return PostgresImportResult{}, err
	}
	role, err := params.Queries.GetDeviceRole(params.Ctx, params.DeviceSerial)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && role != "snapshot-backup") {
		return PostgresImportResult{}, ErrPostgresRestoreRoleRequired
	}
	if err != nil {
		return PostgresImportResult{}, fmt.Errorf("read the drive's role: %w", err)
	}
	run, err := resolveRun(params.Ctx, drive, params.Run)
	if err != nil {
		return PostgresImportResult{}, err
	}
	dir, err := hostDir(params.Ctx, drive, runDir(run.Folder))
	if err != nil {
		return PostgresImportResult{}, err
	}
	if err := checkFileBinding(params.Ctx, params.Queries, dir, backupPostgresFilename); err != nil {
		return PostgresImportResult{}, err
	}
	if err := ImportPostgres(params.Ctx, params.LiveDB, dir); err != nil {
		return PostgresImportResult{}, err
	}
	return PostgresImportResult{Run: run.Folder}, nil
}

// pgDumpArgs builds the argument list for pg_dump. Password is never placed in
// arguments; callers supply it via pgCommandEnv.
func pgDumpArgs(info db.PostgresConnInfo, outPath string, tables []string) []string {
	args := []string{"--format=custom", "--no-owner", "--no-acl"}
	args = appendPGConnArgs(args, info)
	if len(tables) > 0 {
		args = append(args, "--data-only")
		for _, table := range tables {
			if info.Schema != "" {
				args = append(args, "--table="+info.Schema+"."+table)
			} else {
				args = append(args, "--table="+table)
			}
		}
	} else if info.Schema != "" {
		args = append(args, "--schema="+info.Schema)
	}
	return append(args, "--file="+outPath)
}

// pgRestoreArgs builds the argument list for pg_restore. Password is never
// placed in arguments; callers supply it via pgCommandEnv.
func pgRestoreArgs(info db.PostgresConnInfo, dumpPath string, tables []string) []string {
	args := []string{"--no-owner", "--no-acl", "--single-transaction", "--exit-on-error"}
	args = appendPGConnArgs(args, info)
	if info.Schema != "" {
		args = append(args, "--schema="+info.Schema)
	}
	if len(tables) > 0 {
		args = append(args, "--data-only")
		for _, table := range tables {
			args = append(args, "--table="+table)
		}
	} else {
		args = append(args, "--clean", "--if-exists")
	}
	return append(args, dumpPath)
}

func appendPGConnArgs(args []string, info db.PostgresConnInfo) []string {
	if info.Host != "" {
		args = append(args, "--host="+info.Host)
	}
	if info.Port > 0 {
		args = append(args, "--port="+strconv.Itoa(int(info.Port)))
	}
	if info.User != "" {
		args = append(args, "--username="+info.User)
	}
	if info.Database != "" {
		args = append(args, "--dbname="+info.Database)
	}
	return args
}

func pgCommandEnv(info db.PostgresConnInfo) []string {
	var env []string
	if info.Password != "" {
		env = append(env, "PGPASSWORD="+info.Password)
	}
	if info.SSLMode != "" {
		env = append(env, "PGSSLMODE="+info.SSLMode)
	}
	return env
}

// exportPostgresDump runs pg_dump to a temp file in targetDir, flushes it,
// writes its binding MAC when key is non-nil, and atomically renames it to
// filename.
func exportPostgresDump(ctx context.Context, liveDB *sql.DB, targetDir, filename string, tables []string, key []byte) (string, error) {
	pgDumpBin, err := pgRunner.lookPath("pg_dump")
	if err != nil {
		return "", fmt.Errorf("%w: install postgresql-client so pg_dump is available: %v", ErrPostgresToolsNotFound, err)
	}
	info, err := pgRunner.connInfo(ctx, liveDB)
	if err != nil {
		return "", err
	}

	dumpPath := filepath.Join(targetDir, filename)
	tmpPath := filepath.Join(targetDir, storageutil.WriteTempPrefix+rand.Text()+"-"+filename)
	defer os.Remove(tmpPath)

	args := pgDumpArgs(info, tmpPath, tables)
	if output, err := pgRunner.run(ctx, pgDumpBin, args, pgCommandEnv(info)); err != nil {
		msg := strings.TrimSpace(string(output))
		if msg != "" {
			return "", fmt.Errorf("pg_dump %s failed: %s (%w)", filename, msg, err)
		}
		return "", fmt.Errorf("pg_dump %s failed: %w", filename, err)
	}

	if err := storageutil.SyncFile(tmpPath); err != nil {
		return "", fmt.Errorf("flush %s: %w", filename, err)
	}
	if err := writeFileBinding(key, filename, tmpPath, targetDir); err != nil {
		return "", err
	}
	if err := os.Rename(tmpPath, dumpPath); err != nil {
		return "", fmt.Errorf("replace %s: %w", filename, err)
	}
	if err := storageutil.SyncDir(targetDir); err != nil {
		return "", fmt.Errorf("flush %s directory: %w", filename, err)
	}
	return dumpPath, nil
}

// importPostgresDump runs pg_restore on dumpPath against liveDB.
func importPostgresDump(ctx context.Context, liveDB *sql.DB, dumpPath string, tables []string) error {
	filename := filepath.Base(dumpPath)
	if _, err := os.Stat(dumpPath); err != nil {
		if pathErr, ok := errors.AsType[*fs.PathError](err); ok {
			err = pathErr.Err
		}
		if errors.Is(err, fs.ErrNotExist) {
			return fmt.Errorf("%s not found on device: %w", filename, fs.ErrNotExist)
		}
		return fmt.Errorf("read %s on device: %w", filename, err)
	}
	pgRestoreBin, err := pgRunner.lookPath("pg_restore")
	if err != nil {
		return fmt.Errorf("%w: install postgresql-client so pg_restore is available: %v", ErrPostgresToolsNotFound, err)
	}
	info, err := pgRunner.connInfo(ctx, liveDB)
	if err != nil {
		return err
	}

	args := pgRestoreArgs(info, dumpPath, tables)
	if output, err := pgRunner.run(ctx, pgRestoreBin, args, pgCommandEnv(info)); err != nil {
		msg := strings.TrimSpace(string(output))
		if msg != "" {
			return fmt.Errorf("pg_restore %s failed: %s (%w)", filename, msg, err)
		}
		return fmt.Errorf("pg_restore %s failed: %w", filename, err)
	}
	return nil
}

// pgFilename is b's PostgreSQL custom-format dump file name (e.g.
// chat_backup.dump).
func (b tableBackup) pgFilename() string {
	return b.schema() + ".dump"
}

// resolvePostgresDump returns the dump file in backupDir for b: b's own dump
// if present, otherwise the full snapshot dump postgres_backup.dump.
func (b tableBackup) resolvePostgresDump(backupDir string) (filename, path string, err error) {
	candidates := []string{b.pgFilename(), backupPostgresFilename}
	for _, name := range candidates {
		candidate := filepath.Join(backupDir, name)
		if _, statErr := os.Stat(candidate); statErr == nil {
			return name, candidate, nil
		} else if !errors.Is(statErr, fs.ErrNotExist) {
			if pathErr, ok := errors.AsType[*fs.PathError](statErr); ok {
				statErr = pathErr.Err
			}
			return "", "", fmt.Errorf("read %s on device: %w", name, statErr)
		}
	}
	return "", "", fmt.Errorf("%s not found on device: %w", b.pgFilename(), fs.ErrNotExist)
}

// restorePostgres restores b's tables into a PostgreSQL liveDB from either b's
// own dump or the full snapshot dump in backupDir.
func (b tableBackup) restorePostgres(ctx context.Context, liveDB *sql.DB, backupDir string) (map[string]int64, []string, restoreReport, error) {
	_, dumpPath, err := b.resolvePostgresDump(backupDir)
	if err != nil {
		return nil, nil, restoreReport{}, err
	}
	if _, err := pgRunner.lookPath("pg_restore"); err != nil {
		return nil, nil, restoreReport{}, fmt.Errorf("%w: install postgresql-client so pg_restore is available: %v", ErrPostgresToolsNotFound, err)
	}

	pgOccupied := strings.ReplaceAll(b.occupied, "main.", "")
	var occupied bool
	if err := liveDB.QueryRowContext(ctx, pgOccupied).Scan(&occupied); err != nil {
		return nil, nil, restoreReport{}, fmt.Errorf("check live tables for %s: %w", b.pgFilename(), err)
	}
	if occupied {
		return nil, nil, restoreReport{}, b.errOccupied
	}

	if b.pgClear != "" {
		if _, err := liveDB.ExecContext(ctx, b.pgClear); err != nil {
			return nil, nil, restoreReport{}, fmt.Errorf("clear seeded tables for %s: %w", b.pgFilename(), err)
		}
	}

	if err := importPostgresDump(ctx, liveDB, dumpPath, b.tables); err != nil {
		return nil, nil, restoreReport{}, err
	}
	if err := db.AdvancePostgresIdentities(ctx, liveDB, b.tables); err != nil {
		return nil, nil, restoreReport{}, err
	}

	counts := make(map[string]int64, len(b.tables))
	for _, table := range b.tables {
		var n int64
		if err := liveDB.QueryRowContext(ctx, `SELECT COUNT(*) FROM "`+table+`"`).Scan(&n); err != nil {
			return nil, nil, restoreReport{}, fmt.Errorf("count restored %s: %w", table, err)
		}
		counts[table] = n
	}

	var report restoreReport
	if b.pgSettle != nil {
		if report, err = b.pgSettle(ctx, liveDB); err != nil {
			return nil, nil, restoreReport{}, err
		}
	}
	return counts, nil, report, nil
}

// fileMACFor computes the HMAC-SHA256 binding over filename, a NUL byte, and
// the file's bytes at path.
func fileMACFor(key []byte, filename, path string) ([]byte, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	mac := hmac.New(sha256.New, key)
	mac.Write([]byte(filename + "\x00"))
	if _, err := io.Copy(mac, f); err != nil {
		return nil, err
	}
	return mac.Sum(nil), nil
}

// writeFileBinding writes the MAC of filePath (bound under filename) into
// targetDir atomically, or removes any existing binding when key is nil.
func writeFileBinding(key []byte, filename, filePath, targetDir string) error {
	macPath := filepath.Join(targetDir, filename+bindingSuffix)
	if key == nil {
		if err := os.Remove(macPath); err != nil && !errors.Is(err, fs.ErrNotExist) {
			return fmt.Errorf("remove the old %s binding: %w", filename, err)
		}
		return nil
	}
	sum, err := fileMACFor(key, filename, filePath)
	if err != nil {
		return fmt.Errorf("bind %s: %w", filename, err)
	}
	tmpPath := filepath.Join(targetDir, storageutil.WriteTempPrefix+rand.Text()+"-"+filename+bindingSuffix)
	defer os.Remove(tmpPath)
	if err := os.WriteFile(tmpPath, []byte(hex.EncodeToString(sum)), 0o600); err != nil {
		return fmt.Errorf("bind %s: %w", filename, err)
	}
	if err := storageutil.SyncFile(tmpPath); err != nil {
		return fmt.Errorf("flush the %s binding: %w", filename, err)
	}
	if err := os.Rename(tmpPath, macPath); err != nil {
		return fmt.Errorf("replace the %s binding: %w", filename, err)
	}
	return nil
}

// checkFileBinding verifies the binding MAC of filename in backupDir using
// this Quark's binding key. A missing file is left to the restore to report.
func checkFileBinding(ctx context.Context, queries db.Querier, backupDir, filename string) error {
	filePath := filepath.Join(backupDir, filename)
	if _, err := os.Stat(filePath); errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	key, err := bindingKey(ctx, queries)
	if err != nil {
		return err
	}
	return checkFileBindingWithKey(backupDir, filename, key)
}

func checkFileBindingWithKey(backupDir, filename string, key []byte) error {
	filePath := filepath.Join(backupDir, filename)
	want, err := readBinding(filepath.Join(backupDir, filename+bindingSuffix))
	if errors.Is(err, fs.ErrNotExist) {
		return fmt.Errorf("%w: %s has no binding, and this Quark binds every snapshot it writes",
			ErrBackupNotFromThisQuark, filename)
	}
	if err != nil {
		return fmt.Errorf("read the %s binding on device: %w", filename, err)
	}
	got, err := fileMACFor(key, filename, filePath)
	if err != nil {
		return fmt.Errorf("check the %s binding on device: %w", filename, err)
	}
	if !hmac.Equal(got, want) {
		return fmt.Errorf("%w: %s was written by another Quark, or changed after the snapshot wrote it",
			ErrBackupNotFromThisQuark, filename)
	}
	return nil
}
