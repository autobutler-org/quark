package backup

import (
	"context"
	"errors"
	"slices"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func TestExportDatabaseDump_ChatVaultLibraryRoundTrip(t *testing.T) {
	ctx := context.Background()
	src := dbtest.NewDB(t)
	addTestUsers(t, src.Db, "alice", "bob", "carol")

	// Seed vault for alice and bob (carol has no vault).
	seedTestVault(t, src.Db,
		testVaultOwner{"alice", randomBytes(t, 32), []string{"secret-1", "secret-2"}},
		testVaultOwner{"bob", randomBytes(t, 32), []string{"secret-3"}},
	)

	// Seed chat channel, key version, and message.
	if _, err := src.Db.Exec(`INSERT INTO chat_channels (server_id, name, topic, created_by)
		SELECT 1, 'design', 'specs', id FROM users WHERE username = 'alice'`); err != nil {
		t.Fatal(err)
	}
	if _, err := src.Db.Exec(`INSERT INTO chat_channel_keys (channel_id, version, created_by)
		SELECT c.id, 1, u.id FROM chat_channels AS c, users AS u
		WHERE c.name = 'design' AND u.username = 'alice'`); err != nil {
		t.Fatal(err)
	}
	if _, err := src.Db.Exec(`INSERT INTO chat_messages (channel_id, author_id, key_version, ciphertext, nonce)
		SELECT c.id, u.id, 1, x'cafe', x'babe' FROM chat_channels AS c, users AS u
		WHERE c.name = 'design' AND u.username = 'carol'`); err != nil {
		t.Fatal(err)
	}

	// Seed library album, favorite, and user settings.
	if _, err := src.Db.Exec(`INSERT INTO photo_albums (name, user_id)
		SELECT 'Hiking', id FROM users WHERE username = 'alice'`); err != nil {
		t.Fatal(err)
	}
	if _, err := src.Db.Exec(`INSERT INTO photo_favorites (user_id, device_serial, rel_path)
		SELECT id, 'OLD-SERIAL', 'img/trail.jpg' FROM users WHERE username = 'alice'`); err != nil {
		t.Fatal(err)
	}
	if _, err := src.Db.Exec(`INSERT INTO user_settings (user_id, settings)
		SELECT id, '{"themeColor":"#abcdef"}' FROM users WHERE username = 'alice'`); err != nil {
		t.Fatal(err)
	}

	dumpDir := t.TempDir()
	dbFile, err := ExportDatabaseDump(ctx, src.Db, dumpDir)
	if err != nil || dbFile != backupSQLiteFilename {
		t.Fatalf("ExportDatabaseDump = %q, %v; want %q", dbFile, err, backupSQLiteFilename)
	}

	// Restore into a fresh DB where bob and alice have swapped user IDs and carol is absent.
	live := dbtest.NewDB(t)
	addTestUsers(t, live.Db, "bob", "alice")

	vaultRes, err := ImportVault(ctx, live.Db, dumpDir)
	if err != nil {
		t.Fatalf("ImportVault: %v", err)
	}
	if vaultRes.Accounts != 2 || vaultRes.Items != 3 || !slices.Equal(vaultRes.UnmatchedUsers, []string{"carol"}) {
		t.Errorf("ImportVault = %+v", vaultRes)
	}
	if _, err := ImportVault(ctx, live.Db, dumpDir); !errors.Is(err, ErrVaultNotEmpty) {
		t.Errorf("second ImportVault = %v, want ErrVaultNotEmpty", err)
	}

	chatRes, err := ImportChat(ctx, live.Db, dumpDir)
	if err != nil {
		t.Fatalf("ImportChat: %v", err)
	}
	if chatRes.Channels != 2 || chatRes.Messages != 1 || !slices.Equal(chatRes.UnmatchedUsers, []string{"carol"}) {
		t.Errorf("ImportChat = %+v", chatRes)
	}
	if _, err := ImportChat(ctx, live.Db, dumpDir); !errors.Is(err, ErrChatNotEmpty) {
		t.Errorf("second ImportChat = %v, want ErrChatNotEmpty", err)
	}

	libRes, err := importLibraryWithDrives(ctx, live.Db, dumpDir,
		map[string]string{"OLD-SERIAL": "NEW-SERIAL"},
		[]string{"", "NEW-SERIAL"})
	if err != nil {
		t.Fatalf("importLibraryWithDrives: %v", err)
	}
	if libRes.Albums != 1 || libRes.Favorites != 1 || libRes.Settings != 1 || libRes.UnattachedDriveItems != 0 {
		t.Errorf("importLibraryWithDrives = %+v", libRes)
	}
	var gotSerial string
	if err := live.Db.QueryRow(`SELECT device_serial FROM photo_favorites`).Scan(&gotSerial); err != nil || gotSerial != "NEW-SERIAL" {
		t.Errorf("remapped favorite serial = %q (%v), want NEW-SERIAL", gotSerial, err)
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
