package backup

import (
	"bytes"
	"context"
	"database/sql"
	"errors"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func TestExportDatabaseDump_ChatVaultLibraryRoundTrip(t *testing.T) {
	ctx := context.Background()
	live := dbtest.NewDB(t)
	addTestUsers(t, live.Db, "alice", "bob", "carol")

	// Seed vault for alice and bob (carol has no vault).
	seedTestVault(t, live.Db,
		testVaultOwner{"alice", randomBytes(t, 32), []string{"secret-1", "secret-2"}},
		testVaultOwner{"bob", randomBytes(t, 32), []string{"secret-3"}},
	)

	// Seed chat channel, key version, and message.
	if _, err := live.Db.Exec(`INSERT INTO chat_channels (server_id, name, topic, created_by)
		SELECT 1, 'design', 'specs', id FROM users WHERE username = 'alice'`); err != nil {
		t.Fatal(err)
	}
	if _, err := live.Db.Exec(`INSERT INTO chat_channel_keys (channel_id, version, created_by)
		SELECT c.id, 1, u.id FROM chat_channels AS c, users AS u
		WHERE c.name = 'design' AND u.username = 'alice'`); err != nil {
		t.Fatal(err)
	}
	if _, err := live.Db.Exec(`INSERT INTO chat_messages (channel_id, author_id, key_version, ciphertext, nonce)
		SELECT c.id, u.id, 1, '\xcafe'::bytea, '\xbabe'::bytea FROM chat_channels AS c, users AS u
		WHERE c.name = 'design' AND u.username = 'carol'`); err != nil {
		t.Fatal(err)
	}

	// Seed library album, favorite, and user settings.
	if _, err := live.Db.Exec(`INSERT INTO photo_albums (name, user_id)
		SELECT 'Hiking', id FROM users WHERE username = 'alice'`); err != nil {
		t.Fatal(err)
	}
	if _, err := live.Db.Exec(`INSERT INTO photo_favorites (user_id, device_serial, rel_path)
		SELECT id, 'DRIVE-1', 'img/trail.jpg' FROM users WHERE username = 'alice'`); err != nil {
		t.Fatal(err)
	}
	if _, err := live.Db.Exec(`INSERT INTO user_settings (user_id, settings)
		SELECT id, '{"themeColor":"#abcdef"}' FROM users WHERE username = 'alice'`); err != nil {
		t.Fatal(err)
	}

	dumpDir := t.TempDir()
	dbFile, err := ExportDatabaseDump(ctx, live.Db, dumpDir)
	if err != nil || dbFile != backupPostgresFilename {
		t.Fatalf("ExportDatabaseDump = %q, %v; want %q", dbFile, err, backupPostgresFilename)
	}

	// Clear vault, chat, and library tables and restore each from the dump.
	if _, err := live.Db.Exec(`DELETE FROM vault_items; DELETE FROM vault_keys;`); err != nil {
		t.Fatal(err)
	}
	vaultRes, err := ImportVault(ctx, live.Db, dumpDir)
	if err != nil {
		t.Fatalf("ImportVault: %v", err)
	}
	if vaultRes.Accounts != 2 || vaultRes.Items != 3 {
		t.Errorf("ImportVault = %+v", vaultRes)
	}
	if _, err := ImportVault(ctx, live.Db, dumpDir); !errors.Is(err, ErrVaultNotEmpty) {
		t.Errorf("second ImportVault = %v, want ErrVaultNotEmpty", err)
	}

	if _, err := live.Db.Exec(`DELETE FROM chat_channels WHERE is_default = 0; DELETE FROM chat_messages;`); err != nil {
		t.Fatal(err)
	}
	chatRes, err := ImportChat(ctx, live.Db, dumpDir)
	if err != nil {
		t.Fatalf("ImportChat: %v", err)
	}
	if chatRes.Channels != 2 || chatRes.Messages != 1 {
		t.Errorf("ImportChat = %+v", chatRes)
	}
	if _, err := ImportChat(ctx, live.Db, dumpDir); !errors.Is(err, ErrChatNotEmpty) {
		t.Errorf("second ImportChat = %v, want ErrChatNotEmpty", err)
	}

	if _, err := live.Db.Exec(`DELETE FROM photo_albums; DELETE FROM photo_favorites; DELETE FROM user_settings;`); err != nil {
		t.Fatal(err)
	}
	libRes, err := ImportLibrary(ctx, live.Db, dumpDir)
	if err != nil {
		t.Fatalf("ImportLibrary: %v", err)
	}
	if libRes.Albums != 1 || libRes.Favorites != 1 || libRes.Settings != 1 {
		t.Errorf("ImportLibrary = %+v", libRes)
	}
	if _, err := ImportLibrary(ctx, live.Db, dumpDir); !errors.Is(err, ErrLibraryNotEmpty) {
		t.Errorf("second ImportLibrary = %v, want ErrLibraryNotEmpty", err)
	}
}

func TestRestoreChatVaultLibrary_RefusesAnotherQuarkBinding(t *testing.T) {
	ctx := context.Background()
	src := dbtest.NewDB(t)
	addTestUsers(t, src.Db, "alice")
	seedTestVault(t, src.Db, testVaultOwner{"alice", randomBytes(t, 32), []string{"a"}})

	drive := vfstest.NewMemVFS(vfs.FilesNamespace("BK"))
	if err := SnapshotBackup(ctx, SnapshotBackupParams{
		TargetDeviceSerial: "BK",
		Job:                newJob("BK"),
		LiveDB:             src.Db,
		Queries:            src.Queries,
	}, nil, drive); err != nil {
		t.Fatalf("SnapshotBackup: %v", err)
	}

	other := dbtest.NewDB(t)
	addTestUsers(t, other.Db, "alice")
	setRole(t, other, "BK", "snapshot-backup")
	reg := memNamespaces(t, map[string]vfs.VFS{"": vfstest.NewMemVFS(vfs.FilesNamespace("")), "BK": drive})

	params := RestoreVaultParams{Ctx: ctx, LiveDB: other.Db, Queries: other.Queries, Registry: reg, DeviceSerial: "BK"}
	if _, err := RestoreVault(params); !errors.Is(err, ErrBackupNotFromThisQuark) {
		t.Errorf("RestoreVault from another Quark = %v, want ErrBackupNotFromThisQuark", err)
	}
	if _, err := RestoreChat(params); !errors.Is(err, ErrBackupNotFromThisQuark) {
		t.Errorf("RestoreChat from another Quark = %v, want ErrBackupNotFromThisQuark", err)
	}
	if _, err := RestoreLibrary(RestoreLibraryParams{RestoreVaultParams: params}); !errors.Is(err, ErrBackupNotFromThisQuark) {
		t.Errorf("RestoreLibrary from another Quark = %v, want ErrBackupNotFromThisQuark", err)
	}
}

func exportDatabaseForTest(t *testing.T, sqlDB *sql.DB) string {
	t.Helper()
	dir := t.TempDir()
	if _, err := ExportDatabaseDump(context.Background(), sqlDB, dir); err != nil {
		t.Fatalf("ExportDatabaseDump: %v", err)
	}
	return dir
}

func countTableRows(t *testing.T, sqlDB *sql.DB, table string) int {
	t.Helper()
	var n int
	if err := sqlDB.QueryRow(`SELECT COUNT(*) FROM ` + table).Scan(&n); err != nil {
		t.Fatalf("count %s: %v", table, err)
	}
	return n
}

func TestImportVault_RefusesItemsWithoutKeyWhenAccountHasLiveKey(t *testing.T) {
	ctx := context.Background()
	src := dbtest.NewDB(t)
	addTestUsers(t, src.Db, "alice", "bob")
	seedTestVault(t, src.Db,
		testVaultOwner{"alice", randomBytes(t, 32), []string{"alice-secret"}},
		testVaultOwner{"bob", randomBytes(t, 32), []string{"bob-item"}},
	)
	if _, err := src.Db.Exec(`DELETE FROM vault_keys WHERE user_id = (SELECT id FROM users WHERE username = 'bob')`); err != nil {
		t.Fatal(err)
	}
	dumpDir := exportDatabaseForTest(t, src.Db)

	live := dbtest.NewDB(t)
	addTestUsers(t, live.Db, "alice", "bob")
	bobLiveWrapped := []byte("bob-live-wrapped-key-32-bytes!!!")
	seedTestVault(t, live.Db, testVaultOwner{"bob", bobLiveWrapped, nil})

	_, err := ImportVault(ctx, live.Db, dumpDir)
	if !errors.Is(err, ErrVaultKeyExists) || !strings.Contains(err.Error(), "bob") {
		t.Fatalf("ImportVault = %v, want ErrVaultKeyExists naming bob", err)
	}
	if got := countTableRows(t, live.Db, "vault_items"); got != 0 {
		t.Errorf("live vault_items = %d, want 0", got)
	}
	if got := countTableRows(t, live.Db, "vault_keys"); got != 1 {
		t.Errorf("live vault_keys = %d, want 1 (alice not written)", got)
	}
	var wrapped []byte
	if err := live.Db.QueryRow(`SELECT wrapped_by_password FROM vault_keys WHERE user_id = (SELECT id FROM users WHERE username = 'bob')`).Scan(&wrapped); err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(wrapped, bobLiveWrapped) {
		t.Errorf("bob live key mutated to %x, want %x", wrapped, bobLiveWrapped)
	}
}

func TestImportVault_RefusesKeyWhenAccountAlreadyHasLiveKey(t *testing.T) {
	ctx := context.Background()
	src := dbtest.NewDB(t)
	addTestUsers(t, src.Db, "bob")
	seedTestVault(t, src.Db, testVaultOwner{"bob", randomBytes(t, 32), []string{"bob-item"}})
	dumpDir := exportDatabaseForTest(t, src.Db)

	live := dbtest.NewDB(t)
	addTestUsers(t, live.Db, "bob")
	seedTestVault(t, live.Db, testVaultOwner{"bob", []byte("existing"), nil})

	_, err := ImportVault(ctx, live.Db, dumpDir)
	if !errors.Is(err, ErrVaultKeyExists) || !strings.Contains(err.Error(), "bob") {
		t.Fatalf("ImportVault = %v, want ErrVaultKeyExists naming bob", err)
	}
	if got := countTableRows(t, live.Db, "vault_items"); got != 0 {
		t.Errorf("live vault_items = %d, want 0", got)
	}
}

func TestImportVault_RefusesItemsWithoutKeyInBackup(t *testing.T) {
	ctx := context.Background()
	src := dbtest.NewDB(t)
	addTestUsers(t, src.Db, "bob")
	seedTestVault(t, src.Db, testVaultOwner{"bob", randomBytes(t, 32), []string{"orphan"}})
	if _, err := src.Db.Exec(`DELETE FROM vault_keys WHERE user_id = (SELECT id FROM users WHERE username = 'bob')`); err != nil {
		t.Fatal(err)
	}
	dumpDir := exportDatabaseForTest(t, src.Db)

	live := dbtest.NewDB(t)
	addTestUsers(t, live.Db, "bob")

	_, err := ImportVault(ctx, live.Db, dumpDir)
	if !errors.Is(err, ErrVaultBackupInvalid) || !strings.Contains(err.Error(), "bob") {
		t.Fatalf("ImportVault = %v, want ErrVaultBackupInvalid naming bob", err)
	}
	if got := countTableRows(t, live.Db, "vault_items"); got != 0 {
		t.Errorf("live vault_items = %d, want 0", got)
	}
}

// A backed-up key or item the app would refuse is refused on restore too,
// naming its account, and nothing is written (#5151).
func TestImportVault_RefusesMalformedKeyAndItem(t *testing.T) {
	ctx := context.Background()
	src := dbtest.NewDB(t)
	addTestUsers(t, src.Db, "alice", "bob", "carol")
	seedTestVault(t, src.Db,
		testVaultOwner{"alice", randomBytes(t, 32), []string{"alice-secret"}},
		testVaultOwner{"bob", randomBytes(t, 32), []string{"bob-good", "bob-bad"}},
		testVaultOwner{"carol", randomBytes(t, 32), []string{"carol-secret"}},
	)
	if _, err := src.Db.Exec(`UPDATE vault_items SET format_version = 0 WHERE ciphertext = 'bob-bad'::bytea`); err != nil {
		t.Fatal(err)
	}
	if _, err := src.Db.Exec(`UPDATE vault_keys SET kdf_params = '{"alg":"none"}' WHERE user_id = (SELECT id FROM users WHERE username = 'carol')`); err != nil {
		t.Fatal(err)
	}
	dumpDir := exportDatabaseForTest(t, src.Db)

	live := dbtest.NewDB(t)
	addTestUsers(t, live.Db, "alice", "bob", "carol")

	_, err := ImportVault(ctx, live.Db, dumpDir)
	if !errors.Is(err, ErrVaultBackupInvalid) || !strings.Contains(err.Error(), "(bob, carol)") {
		t.Fatalf("ImportVault = %v, want ErrVaultBackupInvalid naming bob and carol only", err)
	}
	for _, table := range []string{"vault_keys", "vault_items"} {
		if got := countTableRows(t, live.Db, table); got != 0 {
			t.Errorf("live %s = %d, want 0", table, got)
		}
	}
}

func TestImportVault_RefusesMissingAccount(t *testing.T) {
	ctx := context.Background()

	t.Run("key and items for missing account", func(t *testing.T) {
		src := dbtest.NewDB(t)
		addTestUsers(t, src.Db, "alice", "ghost")
		seedTestVault(t, src.Db,
			testVaultOwner{"alice", randomBytes(t, 32), []string{"a"}},
			testVaultOwner{"ghost", randomBytes(t, 32), []string{"g"}},
		)
		dumpDir := exportDatabaseForTest(t, src.Db)

		live := dbtest.NewDB(t)
		addTestUsers(t, live.Db, "alice")

		_, err := ImportVault(ctx, live.Db, dumpDir)
		if !errors.Is(err, ErrVaultAccountMissing) || !strings.Contains(err.Error(), "ghost") {
			t.Fatalf("ImportVault = %v, want ErrVaultAccountMissing naming ghost", err)
		}
		if got := countTableRows(t, live.Db, "vault_keys"); got != 0 {
			t.Errorf("live vault_keys = %d, want 0", got)
		}
		if got := countTableRows(t, live.Db, "vault_items"); got != 0 {
			t.Errorf("live vault_items = %d, want 0", got)
		}
	})

	t.Run("items only for missing account", func(t *testing.T) {
		src := dbtest.NewDB(t)
		addTestUsers(t, src.Db, "ghost")
		seedTestVault(t, src.Db, testVaultOwner{"ghost", randomBytes(t, 32), []string{"g"}})
		if _, err := src.Db.Exec(`DELETE FROM vault_keys WHERE user_id = (SELECT id FROM users WHERE username = 'ghost')`); err != nil {
			t.Fatal(err)
		}
		dumpDir := exportDatabaseForTest(t, src.Db)

		live := dbtest.NewDB(t)
		addTestUsers(t, live.Db, "alice")

		_, err := ImportVault(ctx, live.Db, dumpDir)
		if !errors.Is(err, ErrVaultBackupInvalid) || !strings.Contains(err.Error(), "ghost") {
			t.Fatalf("ImportVault = %v, want ErrVaultBackupInvalid naming ghost", err)
		}
		if got := countTableRows(t, live.Db, "vault_items"); got != 0 {
			t.Errorf("live vault_items = %d, want 0", got)
		}
	})
}

func TestImportVault_PreservesUnrelatedLiveKeyAndReportsOnlyRestoredAccounts(t *testing.T) {
	ctx := context.Background()
	src := dbtest.NewDB(t)
	addTestUsers(t, src.Db, "alice")
	seedTestVault(t, src.Db, testVaultOwner{"alice", randomBytes(t, 32), []string{"alice-secret"}})
	dumpDir := exportDatabaseForTest(t, src.Db)

	live := dbtest.NewDB(t)
	// Seed carol before alice so user IDs also differ from backup.
	addTestUsers(t, live.Db, "carol", "alice")
	carolKey := []byte("carol-unrelated-live-key")
	seedTestVault(t, live.Db, testVaultOwner{"carol", carolKey, nil})

	res, err := ImportVault(ctx, live.Db, dumpDir)
	if err != nil {
		t.Fatalf("ImportVault: %v", err)
	}
	if res.Accounts != 1 || res.Items != 1 || !slices.Equal(res.RestoredAccounts, []string{"alice"}) {
		t.Errorf("res = %+v, want 1 account, 1 item, RestoredAccounts=[alice]", res)
	}
	var gotCarolKey []byte
	if err := live.Db.QueryRow(`SELECT wrapped_by_password FROM vault_keys WHERE user_id = (SELECT id FROM users WHERE username = 'carol')`).Scan(&gotCarolKey); err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(gotCarolKey, carolKey) {
		t.Errorf("carol live key = %x, want %x", gotCarolKey, carolKey)
	}
}

// A restore that fails partway leaves the chat and library that were there
// (#5133): the clear and the restore commit together or not at all.
func TestImportChatLibrary_FailedRestoreKeepsExistingRows(t *testing.T) {
	ctx := context.Background()
	live := dbtest.NewDB(t)
	addTestUsers(t, live.Db, "alice")
	if _, err := live.Db.Exec(`INSERT INTO chat_channels (server_id, name, created_by)
		SELECT 1, 'design', id FROM users WHERE username = 'alice'`); err != nil {
		t.Fatal(err)
	}
	if _, err := live.Db.Exec(`INSERT INTO chat_channel_keys (channel_id, version, created_by)
		SELECT c.id, 1, u.id FROM chat_channels AS c, users AS u
		WHERE c.name = 'design' AND u.username = 'alice'`); err != nil {
		t.Fatal(err)
	}
	if _, err := live.Db.Exec(`INSERT INTO chat_messages (channel_id, author_id, key_version, ciphertext, nonce)
		SELECT c.id, u.id, 1, '\xcafe'::bytea, '\xbabe'::bytea FROM chat_channels AS c, users AS u
		WHERE c.name = 'design' AND u.username = 'alice'`); err != nil {
		t.Fatal(err)
	}
	if _, err := live.Db.Exec(`INSERT INTO photo_favorites (user_id, device_serial, rel_path)
		SELECT id, 'DRIVE-1', 'img/trail.jpg' FROM users WHERE username = 'alice'`); err != nil {
		t.Fatal(err)
	}
	dumpDir := t.TempDir()
	if _, err := ExportDatabaseDump(ctx, live.Db, dumpDir); err != nil {
		t.Fatalf("ExportDatabaseDump: %v", err)
	}

	// Empty the subsystems so the restores pass their occupied checks, keep a
	// smart album the library clear deletes, then add constraints the dumped rows break so each restore fails after its
	// clear.
	if _, err := live.Db.Exec(`
		DELETE FROM chat_messages; DELETE FROM chat_channels WHERE is_default = 0;
		DELETE FROM photo_favorites;
		INSERT INTO photo_albums (name, user_id, smart_type)
			SELECT 'Recent', id, 'recent' FROM users WHERE username = 'alice';
		ALTER TABLE chat_messages ADD CONSTRAINT test_reject CHECK (false) NOT VALID;
		ALTER TABLE photo_favorites ADD CONSTRAINT test_reject CHECK (false) NOT VALID;`); err != nil {
		t.Fatal(err)
	}
	count := func(query string) int {
		t.Helper()
		var n int
		if err := live.Db.QueryRow(query).Scan(&n); err != nil {
			t.Fatal(err)
		}
		return n
	}
	const chatQuery = `SELECT COUNT(*) FROM chat_servers JOIN chat_channels ON chat_channels.server_id = chat_servers.id`
	const albumQuery = `SELECT COUNT(*) FROM photo_albums`
	chatBefore, albumsBefore := count(chatQuery), count(albumQuery)
	if chatBefore == 0 || albumsBefore == 0 {
		t.Fatalf("seeded chat channels = %d, albums = %d; want both nonzero", chatBefore, albumsBefore)
	}

	if _, err := ImportChat(ctx, live.Db, dumpDir); err == nil {
		t.Fatal("ImportChat succeeded; want the constraint to fail it")
	}
	if got := count(chatQuery); got != chatBefore {
		t.Errorf("chat channels after failed restore = %d, want %d", got, chatBefore)
	}
	if _, err := ImportLibrary(ctx, live.Db, dumpDir); err == nil {
		t.Fatal("ImportLibrary succeeded; want the constraint to fail it")
	}
	if got := count(albumQuery); got != albumsBefore {
		t.Errorf("albums after failed restore = %d, want %d", got, albumsBefore)
	}
}
