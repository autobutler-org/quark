package backup

import (
	"bytes"
	"context"
	"crypto/rand"
	"database/sql"
	"errors"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func TestExportDatabaseDump_ChatVaultLibraryRoundTrip(t *testing.T) {
	ctx := context.Background()
	// Disabling triggers needs a superuser, which the appliance role is not,
	// and it switches off the foreign keys (#5150).
	realRunner := pgRunner
	checked := realRunner
	checked.run = func(ctx context.Context, name string, args, env []string) ([]byte, error) {
		if slices.Contains(args, "--disable-triggers") {
			t.Errorf("%s ran with --disable-triggers: %v", name, args)
		}
		return realRunner.run(ctx, name, args, env)
	}
	withMockPGRunner(t, checked)
	live := dbtest.NewDB(t)
	addTestUsers(t, live.Db, "alice", "bob", "carol")

	// Seed vault for alice and bob (carol has no vault).
	seedTestVault(t, live.Db,
		testVaultOwner{"alice", randomBytes(t, 32), []string{"secret-1", "secret-2"}},
		testVaultOwner{"bob", randomBytes(t, 32), []string{"secret-3"}},
	)

	// Seed household area, chat channel, key version, and message.
	if _, err := live.Db.Exec(`INSERT INTO chat_channel_areas (server_id, name, position) VALUES (1, 'Projects', 0)`); err != nil {
		t.Fatal(err)
	}
	if _, err := live.Db.Exec(`INSERT INTO chat_channels (server_id, name, topic, created_by, area_id, area_position)
		SELECT 1, 'design', 'specs', u.id, a.id, 1 FROM users AS u, chat_channel_areas AS a
		WHERE u.username = 'alice' AND a.name = 'Projects'`); err != nil {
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
	if _, err := live.Db.Exec(`INSERT INTO chat_channel_resources (channel_id, added_by, key_version, ciphertext, nonce)
		SELECT c.id, u.id, 1, '\xbeef'::bytea, '\x010203'::bytea FROM chat_channels AS c, users AS u
		WHERE c.name = 'design' AND u.username = 'alice'`); err != nil {
		t.Fatal(err)
	}
	if _, err := live.Db.Exec(`INSERT INTO chat_system_notices (channel_id, category, dedupe_key, summary)
		SELECT c.id, 'backup', 'backup_completed', 'Snapshot backup completed.' FROM chat_channels AS c
		WHERE c.name = 'design'`); err != nil {
		t.Fatal(err)
	}

	// Seed a label in it, and carol's nickname, which a chat restore leaves be.
	if _, err := live.Db.Exec(`INSERT INTO chat_channel_labels (channel_id, user_id, label)
		SELECT c.id, u.id, 'Treasurer' FROM chat_channels AS c, users AS u
		WHERE c.name = 'design' AND u.username = 'carol'`); err != nil {
		t.Fatal(err)
	}
	if _, err := live.Db.Exec(`INSERT INTO chat_nicknames (user_id, nickname, name_key)
		SELECT id, 'Caz', 'caz' FROM users WHERE username = 'carol'`); err != nil {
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

	if _, err := live.Db.Exec(`DELETE FROM chat_channels WHERE is_default = 0; DELETE FROM chat_channel_areas; DELETE FROM chat_messages;`); err != nil {
		t.Fatal(err)
	}
	chatRes, err := ImportChat(ctx, live.Db, dumpDir)
	if err != nil {
		t.Fatalf("ImportChat: %v", err)
	}
	if chatRes.Channels != 2 || chatRes.Messages != 1 || len(chatRes.UnmatchedUsers) != 0 {
		t.Errorf("ImportChat = %+v", chatRes)
	}
	if areas, grouped := countTableRows(t, live.Db, "chat_channel_areas WHERE name = 'Projects'"), countTableRows(t, live.Db, "chat_channels WHERE name = 'design' AND area_id IS NOT NULL"); areas != 1 || grouped != 1 {
		t.Errorf("after ImportChat there are %d areas and %d grouped channels, want 1 of each", areas, grouped)
	}
	if labels, nicknames, resources, notices := countTableRows(t, live.Db, "chat_channel_labels WHERE label = 'Treasurer'"),
		countTableRows(t, live.Db, "chat_nicknames"),
		countTableRows(t, live.Db, "chat_channel_resources"),
		countTableRows(t, live.Db, "chat_system_notices"); labels != 1 || nicknames != 1 || resources != 1 || notices != 1 {
		t.Errorf("after ImportChat there are %d labels, %d nicknames, %d resources, and %d notices; want 1 of each", labels, nicknames, resources, notices)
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
	if libRes.Albums != 1 || libRes.Favorites != 1 || libRes.Settings != 1 || len(libRes.UnmatchedUsers) != 0 {
		t.Errorf("ImportLibrary = %+v", libRes)
	}
	if _, err := ImportLibrary(ctx, live.Db, dumpDir); !errors.Is(err, ErrLibraryNotEmpty) {
		t.Errorf("second ImportLibrary = %v, want ErrLibraryNotEmpty", err)
	}
}

func TestChatTables_ForeignKeyDependencyOrder(t *testing.T) {
	live := dbtest.NewDB(t)
	if !slices.Contains(chatTables, "chat_channel_areas") {
		t.Fatalf("chatTables missing chat_channel_areas: %v", chatTables)
	}
	pos := make(map[string]int, len(chatTables))
	for i, tbl := range chatTables {
		pos[tbl] = i
	}
	rows, err := live.Db.Query(`
		SELECT tc.table_name, ccu.table_name
		FROM information_schema.table_constraints AS tc
		JOIN information_schema.constraint_column_usage AS ccu
		  ON ccu.constraint_schema = tc.constraint_schema
		 AND ccu.constraint_name = tc.constraint_name
		WHERE tc.constraint_type = 'FOREIGN KEY'
		  AND tc.table_schema = current_schema()
	`)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	for rows.Next() {
		var child, parent string
		if err := rows.Scan(&child, &parent); err != nil {
			t.Fatal(err)
		}
		childIdx, childInChat := pos[child]
		parentIdx, parentInChat := pos[parent]
		if childInChat && parentInChat && parent != child && parentIdx > childIdx {
			t.Errorf("chatTables places %s (index %d) before FK parent %s (index %d)", child, childIdx, parent, parentIdx)
		}
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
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

// seedChatAndLibrary gives owner a channel with a key, a message, a
// reaction and a chat key, and an album, a favorite and settings.
func seedChatAndLibrary(t *testing.T, sqlDB *sql.DB, owner, channel string) {
	t.Helper()
	for _, stmt := range []string{
		`INSERT INTO chat_channels (server_id, name, created_by) SELECT 1, $2, id FROM users WHERE username = $1`,
		`INSERT INTO chat_channel_keys (channel_id, version, created_by)
			SELECT c.id, 1, u.id FROM chat_channels AS c, users AS u WHERE c.name = $2 AND u.username = $1`,
		`INSERT INTO chat_messages (channel_id, author_id, key_version, ciphertext, nonce)
			SELECT c.id, u.id, 1, '\xcafe'::bytea, '\xbabe'::bytea FROM chat_channels AS c, users AS u
			WHERE c.name = $2 AND u.username = $1`,
		`INSERT INTO chat_reactions (message_id, user_id, key_version, ciphertext)
			SELECT m.id, u.id, 1, '\x01'::bytea FROM chat_messages AS m JOIN chat_channels AS c ON c.id = m.channel_id, users AS u
			WHERE c.name = $2 AND u.username = $1`,
		`INSERT INTO user_chat_keys (user_id, box_public_key, sign_public_key, wrapped_by_password, salt_pw, kdf_params)
			SELECT id, '\x01'::bytea, '\x02'::bytea, '\x03'::bytea, '\x04'::bytea, $2 FROM users WHERE username = $1`,
		`INSERT INTO photo_albums (name, user_id) SELECT $2, id FROM users WHERE username = $1`,
		`INSERT INTO photo_favorites (user_id, device_serial, rel_path) SELECT id, 'DRIVE-1', $2 FROM users WHERE username = $1`,
		`INSERT INTO user_settings (user_id, settings) SELECT id, $2 FROM users WHERE username = $1`,
	} {
		if _, err := sqlDB.Exec(stmt, owner, channel); err != nil {
			t.Fatalf("seed %s: %v\n%s", owner, err, stmt)
		}
	}
}

func queryString(t *testing.T, sqlDB *sql.DB, query string, args ...any) string {
	t.Helper()
	var s sql.NullString
	if err := sqlDB.QueryRow(query, args...).Scan(&s); err != nil {
		t.Fatalf("%s: %v", query, err)
	}
	return s.String
}

// A backup whose user ids name other accounts here is refused, changing
// nothing: restoring it would hand one person's rows to another (#5150).
func TestImportChatLibrary_RefusesMismatchedAccounts(t *testing.T) {
	ctx := context.Background()
	src := dbtest.NewDB(t)
	addTestUsers(t, src.Db, "alice", "bob")
	seedChatAndLibrary(t, src.Db, "bob", "bob-room")
	dumpDir := exportDatabaseForTest(t, src.Db)

	// Recreated in the other order: bob is id 1 here, alice id 2.
	live := dbtest.NewDB(t)
	addTestUsers(t, live.Db, "bob", "alice")
	if _, err := live.Db.Exec(`INSERT INTO user_settings (user_id, settings) SELECT id, 'live' FROM users WHERE username = 'alice'`); err != nil {
		t.Fatal(err)
	}
	channelsBefore := countTableRows(t, live.Db, "chat_channels")

	if _, err := ImportChat(ctx, live.Db, dumpDir); !errors.Is(err, ErrBackupAccountMismatch) {
		t.Errorf("ImportChat = %v, want ErrBackupAccountMismatch", err)
	}
	if _, err := ImportLibrary(ctx, live.Db, dumpDir); !errors.Is(err, ErrBackupAccountMismatch) {
		t.Errorf("ImportLibrary = %v, want ErrBackupAccountMismatch", err)
	}
	if got := countTableRows(t, live.Db, "chat_channels"); got != channelsBefore {
		t.Errorf("chat_channels = %d, want %d", got, channelsBefore)
	}
	for _, table := range []string{"chat_messages", "user_chat_keys", "photo_favorites"} {
		if got := countTableRows(t, live.Db, table); got != 0 {
			t.Errorf("%s = %d, want 0", table, got)
		}
	}
	if got := queryString(t, live.Db, `SELECT settings FROM user_settings`); got != "live" {
		t.Errorf("alice's settings = %q, want live", got)
	}
}

// The rows of an account deleted since the backup are left out, as deleting
// the account here would have left them, and its username is reported
// (#5150).
func TestImportChatLibrary_SkipsDeletedAccount(t *testing.T) {
	ctx := context.Background()
	src := dbtest.NewDB(t)
	addTestUsers(t, src.Db, "alice", "ghost")
	seedChatAndLibrary(t, src.Db, "alice", "alice-room")
	seedChatAndLibrary(t, src.Db, "ghost", "ghost-room")
	dumpDir := exportDatabaseForTest(t, src.Db)

	live := dbtest.NewDB(t)
	addTestUsers(t, live.Db, "alice")

	chatRes, err := ImportChat(ctx, live.Db, dumpDir)
	if err != nil {
		t.Fatalf("ImportChat: %v", err)
	}
	if !slices.Equal(chatRes.UnmatchedUsers, []string{"ghost"}) || chatRes.Messages != 2 {
		t.Errorf("ImportChat = %+v, want 2 messages and UnmatchedUsers [ghost]", chatRes)
	}
	if got := queryString(t, live.Db, `SELECT created_by::text FROM chat_channels WHERE name = 'ghost-room'`); got != "" {
		t.Errorf("ghost-room created_by = %q, want NULL", got)
	}
	if got := countTableRows(t, live.Db, "chat_messages WHERE author_id IS NULL"); got != 1 {
		t.Errorf("messages with no author = %d, want 1", got)
	}
	for _, table := range []string{"chat_reactions", "user_chat_keys"} {
		if got := countTableRows(t, live.Db, table); got != 1 {
			t.Errorf("%s = %d, want alice's 1", table, got)
		}
	}

	libRes, err := ImportLibrary(ctx, live.Db, dumpDir)
	if err != nil {
		t.Fatalf("ImportLibrary: %v", err)
	}
	if !slices.Equal(libRes.UnmatchedUsers, []string{"ghost"}) || libRes.Albums != 1 || libRes.Favorites != 1 || libRes.Settings != 1 {
		t.Errorf("ImportLibrary = %+v, want alice's album, favorite and settings and UnmatchedUsers [ghost]", libRes)
	}
	if got := countTableRows(t, live.Db, "photo_albums WHERE user_id NOT IN (SELECT id FROM users)"); got != 0 {
		t.Errorf("orphan albums = %d, want 0", got)
	}
}

// Settings and a chat key an account made here since the backup give way
// to the backup's. A phone backup device here keeps its uploads, which are
// newer than the backup's, and a live row whose id the backup also uses is
// kept (#5150).
func TestImportChatLibrary_ReplacesCollidingAccountRows(t *testing.T) {
	ctx := context.Background()
	src := dbtest.NewDB(t)
	addTestUsers(t, src.Db, "alice", "bob")
	seedChatAndLibrary(t, src.Db, "alice", "backup")
	if _, err := src.Db.Exec(`
		INSERT INTO photo_backup_devices (user_id, client_id, platform) SELECT id, 'phone', 'ios' FROM users WHERE username = 'alice';
		INSERT INTO photo_backup_uploads (backup_device_id, device_serial, rel_path) SELECT id, '', 'a.jpg' FROM photo_backup_devices;
		INSERT INTO photo_imports (user_id, device_serial, rel_path) SELECT id, '', 'a.jpg' FROM users WHERE username = 'alice'`); err != nil {
		t.Fatal(err)
	}
	dumpDir := exportDatabaseForTest(t, src.Db)

	live := dbtest.NewDB(t)
	addTestUsers(t, live.Db, "alice", "bob")
	if _, err := live.Db.Exec(`
		INSERT INTO user_settings (user_id, settings) SELECT id, 'live' FROM users WHERE username = 'alice';
		INSERT INTO user_chat_keys (user_id, box_public_key, sign_public_key, wrapped_by_password, salt_pw, kdf_params)
			SELECT id, '\x09'::bytea, '\x09'::bytea, '\x09'::bytea, '\x09'::bytea, 'live' FROM users WHERE username = 'alice';
		INSERT INTO photo_backup_devices (user_id, client_id, platform) SELECT id, 'tablet', 'android' FROM users WHERE username = 'bob';
		INSERT INTO photo_backup_uploads (backup_device_id, device_serial, rel_path) SELECT id, '', 'b.jpg' FROM photo_backup_devices;
		INSERT INTO photo_backup_devices (user_id, client_id, platform) SELECT id, 'phone', 'ios' FROM users WHERE username = 'alice';
		INSERT INTO photo_backup_uploads (backup_device_id, device_serial, rel_path) SELECT id, '', 'c.jpg' FROM photo_backup_devices WHERE client_id = 'phone';
		INSERT INTO photo_imports (user_id, device_serial, rel_path) SELECT id, '', 'b.jpg' FROM users WHERE username = 'bob'`); err != nil {
		t.Fatal(err)
	}

	if _, err := ImportChat(ctx, live.Db, dumpDir); err != nil {
		t.Fatalf("ImportChat: %v", err)
	}
	if got := queryString(t, live.Db, `SELECT kdf_params FROM user_chat_keys`); got != "backup" {
		t.Errorf("alice's chat key = %q, want the backup's", got)
	}
	if _, err := ImportLibrary(ctx, live.Db, dumpDir); err != nil {
		t.Fatalf("ImportLibrary: %v", err)
	}
	if got := queryString(t, live.Db, `SELECT settings FROM user_settings`); got != "backup" {
		t.Errorf("alice's settings = %q, want the backup's", got)
	}
	for _, c := range []struct{ owner, client, upload string }{{"alice", "phone", "c.jpg"}, {"bob", "tablet", "b.jpg"}} {
		got := queryString(t, live.Db, `SELECT p.rel_path FROM photo_backup_uploads AS p
			JOIN photo_backup_devices AS d ON d.id = p.backup_device_id JOIN users AS u ON u.id = d.user_id
			WHERE u.username = $1 AND d.client_id = $2`, c.owner, c.client)
		if got != c.upload {
			t.Errorf("%s's %s upload = %q, want %q", c.owner, c.client, got, c.upload)
		}
	}
	if got := countTableRows(t, live.Db, "photo_imports"); got != 2 {
		t.Errorf("photo_imports = %d, want alice's and bob's", got)
	}
}

// UnattachedDriveItems counts the restored favorites, album items and
// visibility marks whose drive is not attached (#5150).
func TestRestoreLibrary_CountsUnattachedDriveItems(t *testing.T) {
	ctx := context.Background()
	live := dbtest.NewDB(t)
	addTestUsers(t, live.Db, "alice")
	if _, err := live.Db.Exec(`
		INSERT INTO photo_albums (name, user_id) SELECT 'Trip', id FROM users WHERE username = 'alice';
		INSERT INTO photo_album_items (album_id, device_serial, rel_path) SELECT id, 'GONE', 'a.jpg' FROM photo_albums WHERE name = 'Trip';
		INSERT INTO photo_favorites (user_id, device_serial, rel_path) SELECT id, '', 'b.jpg' FROM users;
		INSERT INTO photo_favorites (user_id, device_serial, rel_path) SELECT id, 'USB-A', 'c.jpg' FROM users;
		INSERT INTO photo_visibility (user_id, device_serial, rel_path, state) SELECT id, 'GONE', 'd.jpg', 'archived' FROM users`); err != nil {
		t.Fatal(err)
	}
	drive := vfstest.NewMemVFS(vfs.FilesNamespace("BK"))
	if err := SnapshotBackup(ctx, SnapshotBackupParams{
		TargetDeviceSerial: "BK", Job: newJob("BK"), LiveDB: live.Db, Queries: live.Queries,
	}, nil, drive); err != nil {
		t.Fatalf("SnapshotBackup: %v", err)
	}
	if _, err := live.Db.Exec(`DELETE FROM photo_albums; DELETE FROM photo_favorites; DELETE FROM photo_visibility`); err != nil {
		t.Fatal(err)
	}
	setRole(t, live, "BK", "snapshot-backup")

	var devices drivesDetector
	for _, serial := range []string{"", "USB-A"} {
		mountPoint := t.TempDir()
		if err := os.MkdirAll(filepath.Join(mountPoint, "quark", "data", "files"), 0o755); err != nil {
			t.Fatal(err)
		}
		device := storageutil.Device{Name: "Internal", MountPoint: mountPoint, IsInternal: true}
		if serial != "" {
			device = storageutil.Device{Name: serial, MountPoint: mountPoint, UsbInfo: serialUsb{serial: serial}}
		}
		devices = append(devices, device)
	}
	res, err := RestoreLibrary(RestoreLibraryParams{
		RestoreVaultParams: RestoreVaultParams{
			Ctx: ctx, LiveDB: live.Db, Queries: live.Queries, DeviceSerial: "BK",
			Registry: memNamespaces(t, map[string]vfs.VFS{"": vfstest.NewMemVFS(vfs.FilesNamespace("")), "BK": drive}),
		},
		Storage: storageutil.NewStorageService(devices),
	})
	if err != nil {
		t.Fatalf("RestoreLibrary: %v", err)
	}
	if res.UnattachedDriveItems != 2 {
		t.Errorf("UnattachedDriveItems = %d, want 2 (the album item and the mark on GONE)", res.UnattachedDriveItems)
	}
}

// Each half of an account mismatch refuses the restore on its own: an
// account here under the backup's username with another id, and one with
// the backup's id under another username (#5150).
func TestImportChatLibrary_RefusesEachAccountMismatch(t *testing.T) {
	ctx := context.Background()
	src := dbtest.NewDB(t)
	addTestUsers(t, src.Db, "alice")
	seedChatAndLibrary(t, src.Db, "alice", "alice-room")
	dumpDir := exportDatabaseForTest(t, src.Db)

	for name, setup := range map[string]string{
		// alice is id 2 here, and no account has id 1.
		"different id, same username": `DELETE FROM users WHERE username = 'temp'`,
		// id 1 is alicia here.
		"same id, renamed": `DELETE FROM users WHERE username = 'temp'; UPDATE users SET username = 'alicia' WHERE username = 'alice'`,
	} {
		t.Run(name, func(t *testing.T) {
			live := dbtest.NewDB(t)
			if name == "same id, renamed" {
				addTestUsers(t, live.Db, "alice", "temp")
			} else {
				addTestUsers(t, live.Db, "temp", "alice")
			}
			if _, err := live.Db.Exec(setup); err != nil {
				t.Fatal(err)
			}
			_, err := ImportChat(ctx, live.Db, dumpDir)
			if !errors.Is(err, ErrBackupAccountMismatch) {
				t.Fatalf("ImportChat = %v, want ErrBackupAccountMismatch", err)
			}
			if !strings.Contains(err.Error(), "alice") {
				t.Errorf("ImportChat error %q does not name alice", err)
			}
			if _, err := ImportLibrary(ctx, live.Db, dumpDir); !errors.Is(err, ErrBackupAccountMismatch) {
				t.Errorf("ImportLibrary = %v, want ErrBackupAccountMismatch", err)
			}
			for _, table := range []string{"chat_messages", "photo_favorites"} {
				if got := countTableRows(t, live.Db, table); got != 0 {
					t.Errorf("%s = %d, want 0", table, got)
				}
			}
		})
	}
}

// An account still waiting for approval is not the backup's account even
// with its id and username: approving it would hand it someone's data. A
// disabled account is a real account, and its rows come back (#5150).
func TestImportChatLibrary_PendingAccountRefusedDisabledRestored(t *testing.T) {
	ctx := context.Background()
	src := dbtest.NewDB(t)
	addTestUsers(t, src.Db, "alice")
	seedChatAndLibrary(t, src.Db, "alice", "alice-room")
	dumpDir := exportDatabaseForTest(t, src.Db)

	pending := dbtest.NewDB(t)
	addTestUsers(t, pending.Db, "alice")
	if _, err := pending.Db.Exec(`UPDATE users SET status = 'pending'`); err != nil {
		t.Fatal(err)
	}
	_, err := ImportChat(ctx, pending.Db, dumpDir)
	if !errors.Is(err, ErrBackupAccountMismatch) {
		t.Fatalf("ImportChat onto a pending alice = %v, want ErrBackupAccountMismatch", err)
	}
	if !strings.Contains(err.Error(), "alice") || !strings.Contains(err.Error(), "approval") {
		t.Errorf("ImportChat error %q does not say alice is waiting for approval", err)
	}
	if _, err := ImportLibrary(ctx, pending.Db, dumpDir); !errors.Is(err, ErrBackupAccountMismatch) {
		t.Errorf("ImportLibrary onto a pending alice = %v, want ErrBackupAccountMismatch", err)
	}
	if got := countTableRows(t, pending.Db, "photo_favorites"); got != 0 {
		t.Errorf("photo_favorites = %d, want 0", got)
	}

	disabled := dbtest.NewDB(t)
	addTestUsers(t, disabled.Db, "alice")
	if _, err := disabled.Db.Exec(`UPDATE users SET status = 'disabled'`); err != nil {
		t.Fatal(err)
	}
	if res, err := ImportChat(ctx, disabled.Db, dumpDir); err != nil || res.Messages != 1 {
		t.Errorf("ImportChat onto a disabled alice = %+v, %v; want 1 message", res, err)
	}
	if res, err := ImportLibrary(ctx, disabled.Db, dumpDir); err != nil || res.Favorites != 1 {
		t.Errorf("ImportLibrary onto a disabled alice = %+v, %v; want 1 favorite", res, err)
	}
}

// seedGroupChannel adds groups in order and a channel shared with the
// groups in shared.
func seedGroupChannel(t *testing.T, sqlDB *sql.DB, groups []string, channel string, shared ...string) {
	t.Helper()
	for _, g := range groups {
		if _, err := sqlDB.Exec(`INSERT INTO groups (name) VALUES ($1)`, g); err != nil {
			t.Fatal(err)
		}
	}
	if channel == "" {
		return
	}
	if _, err := sqlDB.Exec(`INSERT INTO chat_channels (server_id, name) VALUES (1, $1)`, channel); err != nil {
		t.Fatal(err)
	}
	for _, g := range shared {
		if _, err := sqlDB.Exec(`INSERT INTO chat_channel_members (channel_id, group_id, permissions)
			SELECT c.id, g.id, 1 FROM chat_channels AS c, groups AS g WHERE c.name = $1 AND g.name = $2`, channel, g); err != nil {
			t.Fatal(err)
		}
	}
}

// A channel shared with a group goes back only onto that group: groups
// made again in another order refuse the restore, a group this Quark does
// not have loses its membership, and a group no restored row names does
// not matter (#5150).
func TestImportChat_MatchesGroups(t *testing.T) {
	ctx := context.Background()
	src := dbtest.NewDB(t)
	addTestUsers(t, src.Db, "alice")
	seedGroupChannel(t, src.Db, []string{"family", "work", "gone"}, "secret", "family", "gone")
	dumpDir := exportDatabaseForTest(t, src.Db)

	swapped := dbtest.NewDB(t)
	addTestUsers(t, swapped.Db, "alice")
	seedGroupChannel(t, swapped.Db, []string{"work", "family"}, "")
	_, err := ImportChat(ctx, swapped.Db, dumpDir)
	if !errors.Is(err, ErrBackupGroupMismatch) {
		t.Fatalf("ImportChat with groups made in another order = %v, want ErrBackupGroupMismatch", err)
	}
	if !strings.Contains(err.Error(), "family") {
		t.Errorf("ImportChat error %q does not name family", err)
	}
	if got := countTableRows(t, swapped.Db, "chat_channels WHERE name = 'secret'"); got != 0 {
		t.Errorf("secret restored %d times, want 0", got)
	}

	// family has its id here; work's id belongs to another group, but no
	// channel is shared with work; gone is not here.
	matched := dbtest.NewDB(t)
	addTestUsers(t, matched.Db, "alice")
	seedGroupChannel(t, matched.Db, []string{"family", "office"}, "")
	if _, err := ImportChat(ctx, matched.Db, dumpDir); err != nil {
		t.Fatalf("ImportChat: %v", err)
	}
	if got := queryString(t, matched.Db, `SELECT string_agg(g.name, ',') FROM chat_channel_members AS m
		JOIN groups AS g ON g.id = m.group_id JOIN chat_channels AS c ON c.id = m.channel_id WHERE c.name = 'secret'`); got != "family" {
		t.Errorf("secret shared with %q, want family", got)
	}
}

// A key grant to an account deleted since the backup comes back with no
// recipient, as deleting the account here would have left it (#5150).
func TestImportChat_GrantOfDeletedAccountLosesRecipient(t *testing.T) {
	ctx := context.Background()
	src := dbtest.NewDB(t)
	addTestUsers(t, src.Db, "alice", "ghost")
	seedChatAndLibrary(t, src.Db, "alice", "alice-room")
	if _, err := src.Db.Exec(`INSERT INTO chat_key_grants (channel_id, version, user_id, sealed_key, granted_by, granter_sign_key, signature)
		SELECT k.channel_id, k.version, g.id, '\x01'::bytea, a.id, '\x02'::bytea, '\x03'::bytea
		FROM chat_channel_keys AS k, users AS g, users AS a WHERE g.username = 'ghost' AND a.username = 'alice'`); err != nil {
		t.Fatal(err)
	}
	dumpDir := exportDatabaseForTest(t, src.Db)

	live := dbtest.NewDB(t)
	addTestUsers(t, live.Db, "alice")
	if _, err := ImportChat(ctx, live.Db, dumpDir); err != nil {
		t.Fatalf("ImportChat: %v", err)
	}
	if got := countTableRows(t, live.Db, "chat_key_grants WHERE user_id IS NULL AND granted_by IS NOT NULL"); got != 1 {
		t.Errorf("grants with no recipient and alice as granter = %d, want 1", got)
	}
}

// restoreStagingSchemas lists the staging schemas restores make.
func restoreStagingSchemas(t *testing.T, sqlDB *sql.DB) []string {
	t.Helper()
	rows, err := sqlDB.Query(`SELECT nspname FROM pg_namespace WHERE nspname LIKE 'quark\_restore\_%' OR nspname LIKE 'quark\_vault\_restore\_%'`)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var names []string
	for rows.Next() {
		var n string
		if err := rows.Scan(&n); err != nil {
			t.Fatal(err)
		}
		names = append(names, n)
	}
	return names
}

// A restore whose stream fails drops its staging schema, which holds
// password hashes and chat rows (#5150).
func TestImportChat_FailedStreamDropsStagingSchema(t *testing.T) {
	ctx := context.Background()
	live := dbtest.NewDB(t)
	addTestUsers(t, live.Db, "alice")
	dumpDir := exportDatabaseForTest(t, live.Db)

	var staged []string
	failing := pgRunner
	failing.runStdin = func(context.Context, string, []string, []string, io.Reader) ([]byte, error) {
		// Restores are serialized, so the only staging schema is this one.
		staged = restoreStagingSchemas(t, live.Db)
		return nil, errors.New("psql died")
	}
	withMockPGRunner(t, failing)

	if _, err := ImportChat(ctx, live.Db, dumpDir); err == nil {
		t.Fatal("ImportChat succeeded; want the stream failure")
	}
	if len(staged) != 1 {
		t.Fatalf("staging schemas during the restore = %v, want one", staged)
	}
	if got := countTableRows(t, live.Db, "pg_namespace WHERE nspname = '"+staged[0]+"'"); got != 0 {
		t.Errorf("staging schema %s left behind", staged[0])
	}
}

// A restore drops the staging schemas a crashed restore left behind, chat,
// library or vault, and no other schema (#5150).
func TestImportChat_SweepsLeftoverStagingSchemas(t *testing.T) {
	ctx := context.Background()
	live := dbtest.NewDB(t)
	addTestUsers(t, live.Db, "alice")
	dumpDir := exportDatabaseForTest(t, live.Db)

	suffix := strings.ToLower(rand.Text())
	leftovers := []string{"quark_restore_" + suffix, "quark_vault_restore_" + suffix}
	keep := "quark_restore" + suffix
	for _, s := range append(leftovers, keep) {
		if _, err := live.Db.Exec(`CREATE SCHEMA ` + quotePGIdent(s)); err != nil {
			t.Fatal(err)
		}
	}
	t.Cleanup(func() { _, _ = live.Db.Exec(`DROP SCHEMA IF EXISTS ` + quotePGIdent(keep)) })

	if _, err := ImportChat(ctx, live.Db, dumpDir); err != nil {
		t.Fatalf("ImportChat: %v", err)
	}
	for _, s := range leftovers {
		if got := countTableRows(t, live.Db, "pg_namespace WHERE nspname = '"+s+"'"); got != 0 {
			t.Errorf("leftover schema %s was not dropped", s)
		}
	}
	if got := countTableRows(t, live.Db, "pg_namespace WHERE nspname = '"+keep+"'"); got != 1 {
		t.Errorf("schema %s was dropped; only staging schemas are", keep)
	}
}

// A restore asked for while another holds the staged-restore lock waits
// without keeping a pool connection, so the running one is never starved of
// the connections it still needs.
func TestImportChat_WaitsForAnotherRestoreWithoutAConnection(t *testing.T) {
	live := dbtest.NewDB(t)
	addTestUsers(t, live.Db, "alice")
	dumpDir := exportDatabaseForTest(t, live.Db)

	unlock, err := lockStagedRestore(context.Background(), live.Db)
	if err != nil {
		t.Fatalf("lockStagedRestore: %v", err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	waited := make(chan error, 1)
	go func() {
		_, err := ImportChat(ctx, live.Db, dumpDir)
		waited <- err
	}()

	// The holder keeps one connection. A waiter that blocks inside the lock
	// call keeps a second one for as long as it waits.
	fewest := live.Db.Stats().InUse + 1
	for range 20 {
		time.Sleep(50 * time.Millisecond)
		fewest = min(fewest, live.Db.Stats().InUse)
	}
	if fewest != 1 {
		t.Errorf("connections in use while a restore waits never fell below %d, want 1 (the lock holder)", fewest)
	}
	if err := <-waited; !errors.Is(err, context.DeadlineExceeded) {
		t.Errorf("ImportChat while a restore runs = %v, want it to wait until its deadline", err)
	}
	unlock()
	if _, err := ImportChat(context.Background(), live.Db, dumpDir); err != nil {
		t.Errorf("ImportChat after the other restore finished: %v", err)
	}
}

// importBlockedBy runs restore while a write, not yet committed, is in
// flight, commits the write once the restore waits on it, and returns the
// restore's error.
func importBlockedBy(t *testing.T, live *sql.DB, write string, restore func() error) error {
	t.Helper()
	tx, err := live.Begin()
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback()
	var pid int
	if err := tx.QueryRow(`SELECT pg_backend_pid()`).Scan(&pid); err != nil {
		t.Fatal(err)
	}
	if _, err := tx.Exec(write); err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() { done <- restore() }()
	for deadline := time.Now().Add(30 * time.Second); ; time.Sleep(20 * time.Millisecond) {
		select {
		case err := <-done:
			t.Fatalf("restore ended with %v before the write in flight did", err)
		default:
		}
		var blocked bool
		if err := live.QueryRow(`SELECT EXISTS (SELECT 1 FROM pg_stat_activity
			WHERE $1 = ANY(pg_blocking_pids(pid)))`, pid).Scan(&blocked); err != nil {
			t.Fatal(err)
		}
		if blocked {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("restore never waited on the write in flight")
		}
	}
	if err := tx.Commit(); err != nil {
		t.Fatal(err)
	}
	return <-done
}

// A write in flight when a restore makes its checks is waited for and then
// seen by them: a renamed account receives nothing, and a chat message or
// vault item sent meanwhile refuses the restore and survives it (#5182).
func TestImport_ChecksSeeWritesInFlight(t *testing.T) {
	ctx := context.Background()
	src := dbtest.NewDB(t)
	addTestUsers(t, src.Db, "alice", "carol")
	seedChatAndLibrary(t, src.Db, "alice", "alice-room")
	seedTestVault(t, src.Db, testVaultOwner{"alice", randomBytes(t, 32), []string{"alice-secret"}})
	dumpDir := exportDatabaseForTest(t, src.Db)

	const rename = `UPDATE users SET username = 'mallory' WHERE username = 'alice'`
	importChat := func(live *sql.DB) error { _, err := ImportChat(ctx, live, dumpDir); return err }
	importLibrary := func(live *sql.DB) error { _, err := ImportLibrary(ctx, live, dumpDir); return err }
	importVault := func(live *sql.DB) error { _, err := ImportVault(ctx, live, dumpDir); return err }
	for _, tc := range []struct {
		name, write string
		restore     func(*sql.DB) error
		want        error
		// table holds rows rows afterwards.
		table string
		rows  int
	}{
		{"chat, account renamed", rename, importChat, ErrBackupAccountMismatch, "chat_messages", 0},
		{"library, account renamed", rename, importLibrary, ErrBackupAccountMismatch, "photo_favorites", 0},
		{"vault, account renamed", rename, importVault, ErrVaultAccountMissing, "vault_keys WHERE user_id IN (SELECT id FROM users WHERE username = 'mallory')", 0},
		{"chat, message sent", `INSERT INTO chat_messages (channel_id, author_id, key_version, ciphertext, nonce)
			SELECT c.id, u.id, 1, '\x01'::bytea, '\x02'::bytea FROM chat_channels AS c, users AS u WHERE u.username = 'carol'`,
			importChat, ErrChatNotEmpty, "chat_messages", 1},
		{"vault, item saved", `INSERT INTO vault_items (user_id, ciphertext, nonce, format_version)
			SELECT id, '\x01'::bytea, '\x02'::bytea, 1 FROM users WHERE username = 'carol'`,
			importVault, ErrVaultNotEmpty, "vault_items", 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			live := dbtest.NewDB(t)
			addTestUsers(t, live.Db, "alice", "carol")
			seedTestVault(t, live.Db, testVaultOwner{"carol", randomBytes(t, 32), nil})
			if _, err := live.Db.Exec(`INSERT INTO chat_channel_keys (channel_id, version) SELECT id, 1 FROM chat_channels`); err != nil {
				t.Fatal(err)
			}
			err := importBlockedBy(t, live.Db, tc.write, func() error { return tc.restore(live.Db) })
			if !errors.Is(err, tc.want) {
				t.Errorf("restore = %v, want %v", err, tc.want)
			}
			if got := countTableRows(t, live.Db, tc.table); got != tc.rows {
				t.Errorf("%s = %d, want %d", tc.table, got, tc.rows)
			}
		})
	}
}

// A leftover staging schema another role owns, from another Quark on the
// database, does not stop a restore, and this role's own leftovers still go
// (#5182).
func TestLockStagedRestore_SkipsAnotherRolesLeftover(t *testing.T) {
	admin := dbtest.NewDB(t)
	suffix := strings.ToLower(rand.Text())
	role := "quark_test_role_" + suffix
	foreign, own := "quark_restore_a"+suffix, "quark_restore_b"+suffix
	for _, stmt := range []string{
		`CREATE ROLE ` + role,
		`CREATE SCHEMA ` + foreign,
		`CREATE SCHEMA ` + own + ` AUTHORIZATION ` + role,
	} {
		if _, err := admin.Db.Exec(stmt); err != nil {
			t.Fatal(err)
		}
	}
	t.Cleanup(func() {
		for _, stmt := range []string{
			`DROP SCHEMA IF EXISTS ` + foreign + ` CASCADE`, `DROP SCHEMA IF EXISTS ` + own + ` CASCADE`, `DROP ROLE ` + role,
		} {
			if _, err := admin.Db.Exec(stmt); err != nil {
				t.Error(err)
			}
		}
	})

	u, err := url.Parse(dbtest.PostgresURL(t))
	if err != nil {
		t.Fatal(err)
	}
	q := u.Query()
	q.Set("role", role)
	u.RawQuery = q.Encode()
	asRole, err := sql.Open("pgx", u.String())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { asRole.Close() })

	unlock, err := lockStagedRestore(context.Background(), asRole)
	if err != nil {
		t.Fatalf("lockStagedRestore = %v, want the other role's schema skipped", err)
	}
	unlock()
	if got := countTableRows(t, admin.Db, "pg_namespace WHERE nspname = '"+own+"'"); got != 0 {
		t.Errorf("the role's own leftover %s was not dropped", own)
	}
}

// A refusal names a few accounts and counts the rest (#5182).
func TestNameList(t *testing.T) {
	for want, names := range map[string][]string{
		"a":                        {"a"},
		"a and b":                  {"a", "b"},
		"a, b, c, d and e":         {"a", "b", "c", "d", "e"},
		"a, b, c, d, e and 2 more": {"a", "b", "c", "d", "e", "f", "g"},
	} {
		if got := nameList(names); got != want {
			t.Errorf("nameList(%v) = %q, want %q", names, got, want)
		}
	}
}

// A restore brings back the computers an account had, and one that reported
// here since keeps its newer report (#5579).
func TestImportLibrary_ComputerBackups(t *testing.T) {
	ctx := context.Background()
	const add = `INSERT INTO computer_backups (user_id, client_id, name, backup_enabled, target_serial, files_backed_up,
			files_left, files_failed, files_deleted_on_quark, folders, folders_missing, folders_unreadable, reported_at, created_at)
		SELECT id, $1, $2, TRUE, '', 1, 0, 0, 0, 1, 0, 0, NOW(), NOW() FROM users WHERE username = 'alice'`
	put := func(database *sql.DB, clientID, name string) {
		t.Helper()
		if _, err := database.Exec(add, clientID, name); err != nil {
			t.Fatal(err)
		}
	}
	src := dbtest.NewDB(t)
	addTestUsers(t, src.Db, "alice")
	put(src.Db, "computer-1", "old report")
	put(src.Db, "computer-2", "only in the backup")
	dumpDir := exportDatabaseForTest(t, src.Db)

	live := dbtest.NewDB(t)
	addTestUsers(t, live.Db, "alice")
	put(live.Db, "computer-1", "new report")
	if _, err := ImportLibrary(ctx, live.Db, dumpDir); err != nil {
		t.Fatalf("ImportLibrary: %v", err)
	}
	if got := queryString(t, live.Db, `SELECT string_agg(name, ', ' ORDER BY client_id) FROM computer_backups`); got != "new report, only in the backup" {
		t.Errorf("computers after the restore = %q", got)
	}
}
