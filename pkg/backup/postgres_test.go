package backup

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"path/filepath"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
)

// postgresDatabase is an empty, migrated PostgreSQL database of the test's
// own, opened the way the server opens one.
func postgresDatabase(t *testing.T) *db.DatabaseSqlc {
	t.Helper()
	database, err := db.ConnectToPostgres(dbtest.PostgresURL(t))
	if err != nil {
		t.Fatalf("ConnectToPostgres: %v", err)
	}
	t.Cleanup(func() { database.Db.Close() })
	return database
}

// TestExportAndImportPostgresRoundTrip dumps a PostgreSQL database with
// pg_dump, mutates the live rows, restores with pg_restore, and verifies the
// original state is back.
func TestExportAndImportPostgresRoundTrip(t *testing.T) {
	database := postgresDatabase(t)
	ctx := context.Background()
	dir := t.TempDir()

	if _, err := database.Queries.CreateUser(ctx, db.CreateUserParams{
		Username: "ada", PasswordHash: "h", RecoveryPhraseHash: "r",
	}); err != nil {
		t.Fatalf("CreateUser: %v", err)
	}

	dumpPath, err := ExportPostgres(ctx, database.Db, dir)
	if err != nil {
		t.Fatalf("ExportPostgres: %v", err)
	}
	if info, err := os.Stat(dumpPath); err != nil || info.Size() == 0 {
		t.Fatalf("expected non-empty dump at %s: %v", dumpPath, err)
	}

	if _, err := database.Queries.CreateUser(ctx, db.CreateUserParams{
		Username: "ephemeral", PasswordHash: "h", RecoveryPhraseHash: "r",
	}); err != nil {
		t.Fatalf("CreateUser ephemeral: %v", err)
	}

	if err := ImportPostgres(ctx, database.Db, dir); err != nil {
		t.Fatalf("ImportPostgres: %v", err)
	}

	if _, err := database.Queries.GetUserByUsername(ctx, "ada"); err != nil {
		t.Errorf("expected ada after restore: %v", err)
	}
	if _, err := database.Queries.GetUserByUsername(ctx, "ephemeral"); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("expected ephemeral gone after restore, got err=%v", err)
	}
}

// TestTableBackupsOnPostgresRoundTrip verifies ExportVault/ImportVault,
// ExportChat/ImportChat, and ExportLibrary/ImportLibrary work on PostgreSQL
// via pg_dump/pg_restore and enforce emptiness checks before restoring.
func TestTableBackupsOnPostgresRoundTrip(t *testing.T) {
	database := postgresDatabase(t)
	ctx := context.Background()

	user, err := database.Queries.CreateUser(ctx, db.CreateUserParams{
		Username: "ada", PasswordHash: "h", RecoveryPhraseHash: "r",
	})
	if err != nil {
		t.Fatalf("CreateUser: %v", err)
	}

	// Vault round-trip.
	vaultDir := t.TempDir()
	if _, err := database.Queries.CreateVaultKey(ctx, db.CreateVaultKeyParams{
		UserID: user.ID, WrappedByPassword: []byte("wp"), SaltPw: []byte("sp"), KdfParams: `{"m":64}`,
	}); err != nil {
		t.Fatalf("CreateVaultKey: %v", err)
	}
	if _, err := database.Queries.CreateVaultItem(ctx, db.CreateVaultItemParams{
		UserID: user.ID, Ciphertext: []byte("ct"), Nonce: []byte("nn"), FormatVersion: 1,
	}); err != nil {
		t.Fatalf("CreateVaultItem: %v", err)
	}
	if _, err := ExportVault(ctx, database.Db, vaultDir); err != nil {
		t.Fatalf("ExportVault: %v", err)
	}
	if _, err := ImportVault(ctx, database.Db, vaultDir); !errors.Is(err, ErrVaultNotEmpty) {
		t.Errorf("ImportVault into non-empty vault = %v, want ErrVaultNotEmpty", err)
	}
	if _, err := database.Db.ExecContext(ctx, `DELETE FROM vault_items; DELETE FROM vault_keys;`); err != nil {
		t.Fatal(err)
	}
	vaultRes, err := ImportVault(ctx, database.Db, vaultDir)
	if err != nil {
		t.Fatalf("ImportVault: %v", err)
	}
	if vaultRes.Accounts != 1 || vaultRes.Items != 1 {
		t.Errorf("ImportVault = %+v, want 1 account and 1 item", vaultRes)
	}

	// Library round-trip.
	libDir := t.TempDir()
	if _, err := database.Queries.CreateAlbum(ctx, db.CreateAlbumParams{
		Name: "Summer", UserID: user.ID,
	}); err != nil {
		t.Fatalf("CreateAlbum: %v", err)
	}
	if _, err := ExportLibrary(ctx, database.Db, libDir); err != nil {
		t.Fatalf("ExportLibrary: %v", err)
	}
	if _, err := ImportLibrary(ctx, database.Db, libDir); !errors.Is(err, ErrLibraryNotEmpty) {
		t.Errorf("ImportLibrary into non-empty library = %v, want ErrLibraryNotEmpty", err)
	}
	if _, err := database.Db.ExecContext(ctx, `DELETE FROM photo_albums;`); err != nil {
		t.Fatal(err)
	}
	libRes, err := ImportLibrary(ctx, database.Db, libDir)
	if err != nil {
		t.Fatalf("ImportLibrary: %v", err)
	}
	if libRes.Albums != 1 {
		t.Errorf("ImportLibrary = %+v, want 1 album", libRes)
	}

	// Chat round-trip.
	chatDir := t.TempDir()
	if _, err := database.Queries.CreateChatChannel(ctx, db.CreateChatChannelParams{
		Name: "random", CreatedBy: sql.NullInt64{Int64: user.ID, Valid: true},
	}); err != nil {
		t.Fatalf("CreateChatChannel: %v", err)
	}
	if _, err := ExportChat(ctx, database.Db, chatDir); err != nil {
		t.Fatalf("ExportChat: %v", err)
	}
	if _, err := ImportChat(ctx, database.Db, chatDir); !errors.Is(err, ErrChatNotEmpty) {
		t.Errorf("ImportChat into non-empty chat = %v, want ErrChatNotEmpty", err)
	}
	if _, err := database.Db.ExecContext(ctx, `DELETE FROM chat_channels WHERE is_default = 0;`); err != nil {
		t.Fatal(err)
	}
	chatRes, err := ImportChat(ctx, database.Db, chatDir)
	if err != nil {
		t.Fatalf("ImportChat: %v", err)
	}
	if chatRes.Channels < 2 {
		t.Errorf("ImportChat = %+v, want at least 2 channels", chatRes)
	}

	for backend, d := range map[string]*db.DatabaseSqlc{"PostgreSQL": database, "SQLite": dbtest.NewDB(t)} {
		if _, err := StartSnapshotBackup(StartSnapshotBackupParams{
			Ctx: ctx, Queries: d.Queries, TargetDeviceSerial: "SER1",
		}); !errors.Is(err, ErrTargetRoleRequired) {
			t.Errorf("StartSnapshotBackup on %s = %v, want ErrTargetRoleRequired", backend, err)
		}
	}
}

// TestSnapshotBackupOnPostgresIncludesDatabaseDump verifies a snapshot on a
// PostgreSQL-backed Quark writes postgres_backup.dump beside the files,
// records it in the integrity manifest, and does not write SQLite table files.
func TestSnapshotBackupOnPostgresIncludesDatabaseDump(t *testing.T) {
	database := postgresDatabase(t)
	src := makeSource(t, "Drive A", "SERIAL-A", map[string]string{"a.txt": "a", backupChatFilename: "mine"})
	target := makeTarget(t)

	if err := SnapshotBackup(context.Background(), SnapshotBackupParams{
		TargetDeviceSerial: "TARGET",
		Job:                newJob("TARGET"),
		LiveDB:             database.Db,
	}, []SourceDevice{src}, target.VFS); err != nil {
		t.Fatalf("SnapshotBackup: %v", err)
	}

	dir := runHostDir(t, target)
	if info, err := os.Stat(filepath.Join(dir, backupPostgresFilename)); err != nil || info.Size() == 0 {
		t.Fatalf("expected non-empty %s in snapshot run: %v", backupPostgresFilename, err)
	}
	for _, name := range []string{backupChatFilename, backupVaultFilename, backupLibraryFilename} {
		if _, err := os.Stat(filepath.Join(dir, name)); !os.IsNotExist(err) {
			t.Errorf("the snapshot wrote SQLite file %s (%v)", name, err)
		}
	}
	manifest, err := ReadManifest(context.Background(), target, runDir(onlyRun(t, target).Folder))
	if err != nil {
		t.Fatal(err)
	}
	if _, ok := manifest.Files[backupPostgresFilename]; !ok {
		t.Errorf("the manifest does not cover %s: %v", backupPostgresFilename, manifest.Files)
	}
	if len(manifest.Files) != 3 {
		t.Errorf("the manifest covers %v, want the two source files plus %s", manifest.Files, backupPostgresFilename)
	}
	if _, err := os.Stat(filepath.Join(dir, driveDirName(src.Name, src.Serial), backupChatFilename)); err != nil {
		t.Errorf("the device directory's %s is gone: %v", backupChatFilename, err)
	}
}
