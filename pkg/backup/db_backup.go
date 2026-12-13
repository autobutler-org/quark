package backup

import (
	"context"
	"crypto/hkdf"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/vault"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

const (
	// backupSQLiteFilename is the canonical full SQLite database dump created
	// with VACUUM INTO and stored inside a restic snapshot.
	backupSQLiteFilename = "quark_backup.db"

	// bindingSuffix follows a database dump filename to name the file holding
	// its hex HMAC-SHA256 binding under [bindingKey].
	bindingSuffix = ".mac"

	// bindingKeyInfo domain-separates the backup binding key from every other
	// use of the install's auth salt secret.
	bindingKeyInfo = "quark snapshot backup binding v1"

	// maxRestoredCiphertextBytes bounds a restored vault item's ciphertext.
	maxRestoredCiphertextBytes = vault.MaxItemRequestBytes
)

// Restore errors returned to HTTP handlers.
var (
	// ErrBackupNotFromThisQuark reports a database dump this Quark did not
	// write, or one modified since it was written.
	ErrBackupNotFromThisQuark = errors.New("this Quark did not write this backup file, so nothing was restored")

	// Chat restore errors.
	ErrChatNotEmpty            = errors.New("chat already has channels or messages")
	ErrChatBackupVersion       = errors.New("chat backup was written by a different version of Quark")
	ErrChatRestoreRoleRequired = errors.New("chat is restored only from a drive with the snapshot-backup role")

	// Vault restore errors.
	ErrVaultNotEmpty       = errors.New("a vault already has items")
	ErrVaultBackupVersion  = errors.New("vault backup was written by a different version of Quark")
	ErrVaultAccountMissing = errors.New("the backup has a vault for an account this Quark does not have; " +
		"add an account with the same username, letter for letter, and restore again")
	ErrVaultKeyExists = errors.New("an account the backup has a vault for already has a vault on this Quark, " +
		"and a restore never replaces one; that account can delete its empty vault, then restore again")
	ErrVaultBackupInvalid       = errors.New("the backup holds a vault key or item this Quark does not accept")
	ErrVaultRestoreRoleRequired = errors.New("a vault is restored only from a drive with the snapshot-backup role")

	// Library restore errors.
	ErrLibraryNotEmpty            = errors.New("an account already has albums or favorites")
	ErrLibraryBackupVersion       = errors.New("albums and favorites backup was written by a different version of Quark")
	ErrLibraryRestoreRoleRequired = errors.New("albums and favorites are restored only from a drive with the snapshot-backup role")
)

var (
	chatTables = []string{
		"chat_servers",
		"chat_channels",
		"chat_channel_members",
		"chat_channel_pseudonyms",
		"chat_channel_joins",
		"user_chat_keys",
		"chat_channel_keys",
		"chat_key_grants",
		"chat_channel_events",
		"chat_messages",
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
		"photo_favorites",
		"photo_visibility",
		"photo_tags",
		"photo_tag_items",
		"photo_captions",
		"user_settings",
		"photo_backup_devices",
		"photo_backup_uploads",
	}
)

// ExportDatabaseDump writes a canonical full database dump into targetDir
// (VACUUM INTO quark_backup.db on SQLite, or custom-format pg_dump
// postgres_backup.dump on PostgreSQL) and returns the dump filename.
func ExportDatabaseDump(ctx context.Context, liveDB *sql.DB, targetDir string) (string, error) {
	return exportDatabaseDump(ctx, liveDB, targetDir, nil)
}

func exportDatabaseDump(ctx context.Context, liveDB *sql.DB, targetDir string, key []byte) (string, error) {
	if db.BackendOf(liveDB) == db.Postgres {
		if _, err := exportPostgresDump(ctx, liveDB, targetDir, backupPostgresFilename, nil, key); err != nil {
			return "", fmt.Errorf("export %s: %w", backupPostgresFilename, err)
		}
		return backupPostgresFilename, nil
	}
	dumpPath := filepath.Join(targetDir, backupSQLiteFilename)
	if err := db.DumpSQLite(ctx, liveDB, dumpPath); err != nil {
		return "", fmt.Errorf("export %s: %w", backupSQLiteFilename, err)
	}
	if err := writeFileBinding(key, backupSQLiteFilename, dumpPath, targetDir); err != nil {
		return "", err
	}
	return backupSQLiteFilename, nil
}

// ImportChat restores chat tables from a canonical database dump in backupDir
// into liveDB.
func ImportChat(ctx context.Context, liveDB *sql.DB, backupDir string) (ChatImportResult, error) {
	if db.BackendOf(liveDB) == db.Postgres {
		counts, err := restorePostgresTables(ctx, liveDB, backupDir, postgresSubsystem{
			tables:      chatTables,
			occupiedSQL: `SELECT EXISTS (SELECT 1 FROM chat_messages) OR EXISTS (SELECT 1 FROM chat_channels WHERE is_default = 0)`,
			errOccupied: ErrChatNotEmpty,
			clearSQL:    `DELETE FROM chat_servers`,
		})
		if err != nil {
			return ChatImportResult{}, err
		}
		return ChatImportResult{
			Channels: int(counts["chat_channels"]),
			Messages: int(counts["chat_messages"]),
		}, nil
	}
	res, err := db.RestoreChatFromSQLiteDump(ctx, liveDB, db.RestoreSQLiteChatParams{
		DumpPath:    filepath.Join(backupDir, backupSQLiteFilename),
		ErrNotEmpty: ErrChatNotEmpty,
	})
	if err != nil {
		return ChatImportResult{}, err
	}
	return ChatImportResult{
		Channels:       res.Channels,
		Messages:       res.Messages,
		UnmatchedUsers: res.UnmatchedUsers,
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

// ImportVault restores vault_keys and vault_items from a canonical database
// dump in backupDir into liveDB.
func ImportVault(ctx context.Context, liveDB *sql.DB, backupDir string) (VaultImportResult, error) {
	if db.BackendOf(liveDB) == db.Postgres {
		counts, err := restorePostgresTables(ctx, liveDB, backupDir, postgresSubsystem{
			tables:      vaultTables,
			occupiedSQL: `SELECT EXISTS (SELECT 1 FROM vault_items)`,
			errOccupied: ErrVaultNotEmpty,
		})
		if err != nil {
			return VaultImportResult{}, err
		}
		names, ids, err := listRestoredPostgresVaultAccounts(ctx, liveDB)
		if err != nil {
			return VaultImportResult{}, err
		}
		return VaultImportResult{
			Accounts:         int(counts["vault_keys"]),
			Items:            int(counts["vault_items"]),
			RestoredAccounts: names,
			RestoredUserIDs:  ids,
		}, nil
	}
	res, err := db.RestoreVaultFromSQLiteDump(ctx, liveDB, db.RestoreSQLiteVaultParams{
		DumpPath:           filepath.Join(backupDir, backupSQLiteFilename),
		MaxCiphertextBytes: maxRestoredCiphertextBytes,
		ValidateKey: func(r db.SQLiteVaultKeyRow) error {
			return vault.ValidateKey(vault.Key{
				WrappedByPassword: r.WrappedByPassword,
				SaltPw:            r.SaltPw,
				WrappedByPhrase:   r.WrappedByPhrase,
				SaltRp:            r.SaltRp,
				KdfParams:         json.RawMessage(r.KdfParams),
			})
		},
		ValidateItem: func(r db.SQLiteVaultItemRow) error {
			return vault.ValidateItem(vault.ItemFields{
				Ciphertext:    r.Ciphertext,
				Nonce:         r.Nonce,
				FormatVersion: r.FormatVersion,
			})
		},
		ErrNotEmpty:       ErrVaultNotEmpty,
		ErrAccountMissing: ErrVaultAccountMissing,
		ErrKeyExists:      ErrVaultKeyExists,
		ErrInvalid:        ErrVaultBackupInvalid,
	})
	if err != nil {
		return VaultImportResult{}, err
	}
	return VaultImportResult{
		Accounts:               res.Accounts,
		Items:                  res.Items,
		UnmatchedUsers:         res.UnmatchedUsers,
		BackupPasswordAccounts: res.BackupPasswordAccounts,
		RestoredAccounts:       res.RestoredAccounts,
		RestoredUserIDs:        res.RestoredUserIDs,
	}, nil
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

// ImportLibrary restores albums, favorites, visibility marks, tags, and user
// settings from a canonical database dump in backupDir into liveDB.
func ImportLibrary(ctx context.Context, liveDB *sql.DB, backupDir string) (LibraryImportResult, error) {
	return importLibraryWithDrives(ctx, liveDB, backupDir, nil, nil)
}

func importLibraryWithDrives(ctx context.Context, liveDB *sql.DB, backupDir string, movedSerials map[string]string, attachedSerials []string) (LibraryImportResult, error) {
	if db.BackendOf(liveDB) == db.Postgres {
		counts, err := restorePostgresTables(ctx, liveDB, backupDir, postgresSubsystem{
			tables: libraryTables,
			occupiedSQL: `SELECT EXISTS (SELECT 1 FROM photo_albums WHERE smart_type IS NULL OR rules IS NOT NULL)
				OR EXISTS (SELECT 1 FROM photo_favorites)
				OR EXISTS (SELECT 1 FROM photo_visibility)
				OR EXISTS (SELECT 1 FROM photo_tags)
				OR EXISTS (SELECT 1 FROM photo_captions)`,
			errOccupied: ErrLibraryNotEmpty,
			clearSQL:    `DELETE FROM photo_albums`,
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
			Albums:     albums,
			AlbumItems: int(counts["photo_album_items"]),
			Favorites:  int(counts["photo_favorites"]),
			Settings:   int(counts["user_settings"]),
		}, nil
	}
	res, err := db.RestoreLibraryFromSQLiteDump(ctx, liveDB, db.RestoreSQLiteLibraryParams{
		DumpPath:        filepath.Join(backupDir, backupSQLiteFilename),
		MovedSerials:    movedSerials,
		AttachedSerials: attachedSerials,
		ErrNotEmpty:     ErrLibraryNotEmpty,
	})
	if err != nil {
		return LibraryImportResult{}, err
	}
	return LibraryImportResult{
		Albums:               res.Albums,
		AlbumItems:           res.AlbumItems,
		Favorites:            res.Favorites,
		Settings:             res.Settings,
		UnattachedDriveItems: res.UnattachedDriveItems,
		UnmatchedUsers:       res.UnmatchedUsers,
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

	names := driveNames(params.Storage)
	attached := map[string]string{}
	var attachedSerials []string
	for serial := range vfs.FilesNamespaces(params.Registry) {
		attached[serial] = names[serial]
		attachedSerials = append(attachedSerials, serial)
	}
	moved := movedSerials(run.Drives, attached)

	result, err := importLibraryWithDrives(params.Ctx, params.LiveDB, dir, moved, attachedSerials)
	if err != nil {
		return LibraryImportResult{}, err
	}
	result.Run = run.Folder
	return result, nil
}

// movedSerials maps the serial of each drive a run was taken from to the
// serial that drive is attached under now, when its name matches uniquely.
func movedSerials(drives []ManifestDrive, attached map[string]string) map[string]string {
	known := make(map[string]bool, len(drives))
	away := make(map[string]int)
	for _, d := range drives {
		known[d.Serial] = true
		if _, here := attached[d.Serial]; !here {
			away[d.Name]++
		}
	}
	moved := map[string]string{}
	for _, d := range drives {
		if _, here := attached[d.Serial]; here || d.Name == "" || away[d.Name] != 1 {
			continue
		}
		var candidates []string
		for serial, name := range attached {
			if serial != "" && name == d.Name && !known[serial] {
				candidates = append(candidates, serial)
			}
		}
		if len(candidates) == 1 {
			moved[d.Serial] = candidates[0]
		}
	}
	return moved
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

	dbFile, err := currentResticRunner().RestoreDB(params.Ctx, drive, run, tmpDir)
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

// stageDatabaseDump creates a temp directory, writes the canonical database
// dump (and its binding MAC when queries is non-nil), and returns the dir,
// filename, and cleanup function.
func stageDatabaseDump(ctx context.Context, liveDB *sql.DB, queries db.Querier) (dir, filename string, cleanup func(), err error) {
	var key []byte
	if queries != nil {
		if key, err = bindingKey(ctx, queries); err != nil {
			return "", "", nil, err
		}
	}
	tmpDir, err := os.MkdirTemp("", "quark-db-dump-")
	if err != nil {
		return "", "", nil, err
	}
	cleanup = func() { _ = os.RemoveAll(tmpDir) }
	filename, err = exportDatabaseDump(ctx, liveDB, tmpDir, key)
	if err != nil {
		cleanup()
		return "", "", nil, err
	}
	return tmpDir, filename, cleanup, nil
}
