package backup

import (
	"context"
	"crypto/hkdf"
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
	"path/filepath"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

const (
	// bindingSuffix follows a database dump filename to name the file holding
	// its hex HMAC-SHA256 binding under [bindingKey].
	bindingSuffix = ".mac"

	// bindingKeyInfo domain-separates the backup binding key from every other
	// use of the install's auth salt secret.
	bindingKeyInfo = "quark snapshot backup binding v1"
)

// Restore errors returned to HTTP handlers.
var (
	// ErrBackupNotFromThisQuark reports a database dump this Quark did not
	// write, or one modified since it was written.
	ErrBackupNotFromThisQuark = errors.New("this Quark did not write this backup file, so nothing was restored")

	// ErrBackupAccountMismatch reports a chat or library backup whose
	// accounts are not this Quark's: an account here has the id of a
	// different account in the backup, or the username of one with another
	// id, or is still waiting for approval (#5150). It is wrapped with the
	// accounts it names.
	ErrBackupAccountMismatch = errors.New("nothing was restored, because a backup goes back only onto the accounts it was taken from")
	// ErrBackupGroupMismatch reports a chat backup with a channel shared
	// with a group whose id or name another group has here. It is wrapped
	// with the groups it names.
	ErrBackupGroupMismatch = errors.New("nothing was restored, because a backup shares channels only with the groups it was taken from")

	// Chat restore errors.
	ErrChatNotEmpty            = errors.New("chat already has channels or messages")
	ErrChatRestoreRoleRequired = errors.New("chat is restored only from a drive with the snapshot-backup role")

	// Vault restore errors.
	ErrVaultNotEmpty       = errors.New("a vault already has items")
	ErrVaultAccountMissing = errors.New("the backup has a vault for an account this Quark does not have; " +
		"add an account with the same username, letter for letter, and restore again")
	ErrVaultKeyExists = errors.New("an account the backup has a vault for already has a vault on this Quark, " +
		"and a restore never replaces one; that account can delete its empty vault, then restore again")
	ErrVaultBackupInvalid       = errors.New("the backup holds a vault key or item this Quark does not accept")
	ErrVaultRestoreRoleRequired = errors.New("a vault is restored only from a drive with the snapshot-backup role")

	// Library restore errors.
	ErrLibraryNotEmpty            = errors.New("an account already has albums or favorites")
	ErrLibraryRestoreRoleRequired = errors.New("albums and favorites are restored only from a drive with the snapshot-backup role")
)

var (
	chatTables = []string{
		"chat_servers",
		"chat_channel_areas",
		"chat_channels",
		"chat_channel_members",
		"chat_channel_pseudonyms",
		"chat_channel_labels",
		"chat_channel_joins",
		"user_chat_keys",
		"chat_channel_keys",
		"chat_key_grants",
		"chat_channel_events",
		"chat_messages",
		"chat_pinned_messages",
		"chat_channel_resources",
		"chat_system_notices",
		"chat_reactions",
		"chat_polls",
		"chat_poll_answers",
		"chat_attachments",
	}

	vaultTables = []string{
		"vault_keys",
		"vault_items",
	}

	libraryTables = []string{
		"photo_albums",
		"photo_album_items",
		"photo_album_exclusions",
		"photo_album_shares",
		"photo_comments",
		"photo_comment_reactions",
		"photo_comment_reads",
		"photo_favorites",
		"photo_visibility",
		"photo_tags",
		"photo_tag_items",
		"photo_captions",
		"photo_key_frames",
		"user_settings",
		"photo_backup_devices",
		"photo_backup_uploads",
		"photo_imports",
		"computer_backups",
	}
)

// ExportDatabaseDump writes a canonical full custom-format pg_dump
// (postgres_backup.dump) into targetDir and returns its filename.
func ExportDatabaseDump(ctx context.Context, liveDB *sql.DB, targetDir string) (string, error) {
	return exportDatabaseDump(ctx, liveDB, targetDir, nil)
}

func exportDatabaseDump(ctx context.Context, liveDB *sql.DB, targetDir string, key []byte) (string, error) {
	if _, err := exportPostgresDump(ctx, liveDB, targetDir, backupPostgresFilename, nil, key); err != nil {
		return "", fmt.Errorf("export %s: %w", backupPostgresFilename, err)
	}
	return backupPostgresFilename, nil
}

// ImportChat restores chat tables from postgres_backup.dump in backupDir into
// liveDB, onto the accounts the backup was taken from (#5150).
func ImportChat(ctx context.Context, liveDB *sql.DB, backupDir string) (ChatImportResult, error) {
	res, err := restorePostgresTables(ctx, liveDB, backupDir, postgresSubsystem{
		tables:      chatTables,
		occupiedSQL: `SELECT EXISTS (SELECT 1 FROM chat_messages) OR EXISTS (SELECT 1 FROM chat_channels WHERE is_default = 0)`,
		errOccupied: ErrChatNotEmpty,
		clearTable:  "chat_servers",
		replaceKeys: map[string][]string{"user_chat_keys": {"user_id"}},
	})
	if err != nil {
		return ChatImportResult{}, err
	}
	return ChatImportResult{
		Channels:       int(res.counts["chat_channels"]),
		Messages:       int(res.counts["chat_messages"]),
		UnmatchedUsers: res.unmatched,
	}, nil
}

// RestoreChat restores chat tables from the canonical DB dump stored in a
// restic snapshot on params.DeviceSerial.
func RestoreChat(params RestoreChatParams) (ChatImportResult, error) {
	run, dir, cleanup, err := extractBoundDBFromDrive(params, ErrChatRestoreRoleRequired)
	if err != nil {
		return ChatImportResult{}, err
	}
	defer cleanup()
	result, err := ImportChat(params.Ctx, params.LiveDB, dir)
	if err != nil {
		return ChatImportResult{}, err
	}
	result.Run = run.Folder
	return result, nil
}

// ImportVault restores vault_keys and vault_items from postgres_backup.dump in
// backupDir into liveDB.
func ImportVault(ctx context.Context, liveDB *sql.DB, backupDir string) (VaultImportResult, error) {
	return importPostgresVault(ctx, liveDB, backupDir)
}

// RestoreVault restores vault tables from the canonical DB dump stored in a
// restic snapshot on params.DeviceSerial.
func RestoreVault(params RestoreVaultParams) (VaultImportResult, error) {
	run, dir, cleanup, err := extractBoundDBFromDrive(params, ErrVaultRestoreRoleRequired)
	if err != nil {
		return VaultImportResult{}, err
	}
	defer cleanup()
	result, err := ImportVault(params.Ctx, params.LiveDB, dir)
	if err != nil {
		return VaultImportResult{}, err
	}
	result.Run = run.Folder
	return result, nil
}

// ImportLibrary restores albums, favorites, visibility marks, tags, captions,
// key photos (#4159) and user settings from postgres_backup.dump in backupDir
// into liveDB, onto the accounts the backup was taken from (#5150).
func ImportLibrary(ctx context.Context, liveDB *sql.DB, backupDir string) (LibraryImportResult, error) {
	res, err := restorePostgresTables(ctx, liveDB, backupDir, postgresSubsystem{
		tables: libraryTables,
		occupiedSQL: `SELECT EXISTS (SELECT 1 FROM photo_albums WHERE smart_type IS NULL OR rules IS NOT NULL)
			OR EXISTS (SELECT 1 FROM photo_favorites)
			OR EXISTS (SELECT 1 FROM photo_visibility)
			OR EXISTS (SELECT 1 FROM photo_tags)
			OR EXISTS (SELECT 1 FROM photo_captions)
			OR EXISTS (SELECT 1 FROM photo_key_frames)`,
		errOccupied: ErrLibraryNotEmpty,
		clearTable:  "photo_albums",
		replaceKeys: map[string][]string{
			"user_settings": {"user_id"},
			"photo_imports": {"user_id", "device_serial", "rel_path"},
		},
		// A phone that backed up here since keeps the uploads it recorded,
		// so it does not send them again. A computer that reported here since
		// said something newer than the backup's.
		keepKeys: map[string][]string{
			"photo_backup_devices": {"user_id", "client_id"},
			"computer_backups":     {"user_id", "client_id"},
		},
	})
	if err != nil {
		return LibraryImportResult{}, err
	}
	var albums int
	if err := liveDB.QueryRowContext(ctx,
		`SELECT COUNT(*) FROM photo_albums WHERE smart_type IS NULL OR rules IS NOT NULL`).Scan(&albums); err != nil {
		return LibraryImportResult{}, fmt.Errorf("count restored albums: %w", err)
	}
	return LibraryImportResult{
		Albums:         albums,
		AlbumItems:     int(res.counts["photo_album_items"]),
		Favorites:      int(res.counts["photo_favorites"]),
		Settings:       int(res.counts["user_settings"]),
		UnmatchedUsers: res.unmatched,
	}, nil
}

// RestoreLibrary restores library tables from the canonical DB dump stored in
// a restic snapshot on params.DeviceSerial.
func RestoreLibrary(params RestoreLibraryParams) (LibraryImportResult, error) {
	run, dir, cleanup, err := extractBoundDBFromDrive(params.RestoreVaultParams, ErrLibraryRestoreRoleRequired)
	if err != nil {
		return LibraryImportResult{}, err
	}
	defer cleanup()

	result, err := ImportLibrary(params.Ctx, params.LiveDB, dir)
	if err != nil {
		return LibraryImportResult{}, err
	}
	result.Run = run.Folder
	result.UnattachedDriveItems = countUnattachedDriveItems(params.Ctx, params.LiveDB, params.Storage)
	return result, nil
}

// countUnattachedDriveItems counts the favorites, album items and
// visibility marks naming a drive that is not attached. The restore has
// just written every such row, the occupied check having found none. It is
// 0 when storage is nil or its drives cannot be listed: the restore is
// committed, and the count only informs.
func countUnattachedDriveItems(ctx context.Context, liveDB *sql.DB, storage *storageutil.StorageService) int {
	if storage == nil {
		return 0
	}
	roots, err := storage.GetManagedRoots()
	if err != nil {
		return 0
	}
	attached := []string{""}
	for _, d := range roots {
		if d.UsbInfo != nil {
			attached = append(attached, d.UsbInfo.GetSerial())
		}
	}
	var n int
	if err := liveDB.QueryRowContext(ctx, `
		SELECT (SELECT COUNT(*) FROM photo_favorites WHERE device_serial <> ALL($1))
			+ (SELECT COUNT(*) FROM photo_album_items WHERE device_serial <> ALL($1))
			+ (SELECT COUNT(*) FROM photo_visibility WHERE device_serial <> ALL($1))`, attached).Scan(&n); err != nil {
		return 0
	}
	return n
}

// extractBoundDBFromDrive validates the backup drive role, resolves the target
// snapshot run, extracts its canonical DB dump into a temp directory, and
// verifies this Quark's HMAC binding.
func extractBoundDBFromDrive(params RestoreVaultParams, errRole error) (Run, string, func(), error) {
	drive, err := files.FilesVFS(params.Registry, params.DeviceSerial)
	if err != nil {
		return Run{}, "", nil, err
	}
	role, err := params.Queries.GetDeviceRole(params.Ctx, params.DeviceSerial)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && role != "snapshot-backup") {
		return Run{}, "", nil, errRole
	}
	if err != nil {
		return Run{}, "", nil, fmt.Errorf("read the drive's role: %w", err)
	}
	run, err := resolveRun(params.Ctx, drive, params.Run)
	if err != nil {
		return Run{}, "", nil, err
	}
	tmpDir, err := os.MkdirTemp("", "quark-db-restore-")
	if err != nil {
		return Run{}, "", nil, err
	}
	cleanup := func() { _ = os.RemoveAll(tmpDir) }

	// Under the drive's lock, as everything that locks the repository is.
	unlock, ok := tryLockDrive(params.DeviceSerial)
	if !ok {
		cleanup()
		return Run{}, "", nil, fmt.Errorf("%w: a backup, check, delete or restore is using it", ErrDriveBusy)
	}
	dbFile, err := currentResticRunner().RestoreDB(params.Ctx, drive, run, tmpDir)
	unlock()
	if err != nil {
		cleanup()
		return Run{}, "", nil, err
	}
	if err := checkFileBinding(params.Ctx, params.Queries, tmpDir, dbFile); err != nil {
		cleanup()
		return Run{}, "", nil, err
	}
	return run, tmpDir, cleanup, nil
}

// --- Per-Quark HMAC-SHA256 binding helpers ---

func bindingKey(ctx context.Context, queries db.Querier) ([]byte, error) {
	secret, err := settingsutil.AuthSaltSecretIn(ctx, queries)
	if err != nil {
		return nil, fmt.Errorf("read the backup binding key: %w", err)
	}
	return hkdf.Key(sha256.New, secret, nil, bindingKeyInfo, sha256.Size)
}

func fileMACFor(key []byte, filename, filePath string) ([]byte, error) {
	f, err := os.Open(filePath)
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

func readBinding(filePath string) ([]byte, error) {
	f, err := os.Open(filePath)
	if err != nil {
		if pathErr, ok := errors.AsType[*fs.PathError](err); ok {
			err = pathErr.Err
		}
		return nil, err
	}
	defer f.Close()
	encoded, err := io.ReadAll(io.LimitReader(f, 2*sha256.Size+1))
	if err != nil {
		return nil, err
	}
	sum, _ := hex.DecodeString(string(encoded))
	return sum, nil
}

// dbDumpStagingDir is the folder in the Quark's data directory dataDir
// where a backup onto serial stages its database dump. It is the same for
// every backup onto that drive, so restic sees the same paths each time and
// finds the previous snapshot to compare files against (#5152). Being in the
// data directory, no other user can make it first and no other Quark with a
// data directory of its own shares it. Only the backup holding the drive's
// lock uses it.
func dbDumpStagingDir(dataDir, serial string) string {
	name := "quark-db-dump"
	if serial != "" {
		name += "-" + sanitizeName(serial)
	}
	return filepath.Join(dataDir, name)
}

// stageDatabaseDump writes the canonical database dump (and its binding MAC
// when queries is non-nil) into dir, which must not be in use, and returns
// the filename and a cleanup that removes dir. What a crashed backup left in
// dir is removed first. dir is created afresh with os.Mkdir, so a folder
// someone else made there fails the backup rather than receiving the dump.
func stageDatabaseDump(ctx context.Context, liveDB *sql.DB, queries db.Querier, dir string) (filename string, cleanup func(), err error) {
	var key []byte
	if queries != nil {
		if key, err = bindingKey(ctx, queries); err != nil {
			return "", nil, err
		}
	}
	if err := os.RemoveAll(dir); err != nil {
		return "", nil, fmt.Errorf("clear the database dump folder: %w", err)
	}
	if err := os.MkdirAll(filepath.Dir(dir), 0o700); err != nil {
		return "", nil, fmt.Errorf("create the data directory: %w", err)
	}
	if err := os.Mkdir(dir, 0o700); err != nil {
		return "", nil, fmt.Errorf("create the database dump folder: %w", err)
	}
	cleanup = func() { _ = os.RemoveAll(dir) }
	filename, err = exportDatabaseDump(ctx, liveDB, dir, key)
	if err != nil {
		cleanup()
		return "", nil, err
	}
	return filename, cleanup, nil
}
