package storage_test

import (
	"context"
	"crypto/hkdf"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io/fs"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/storage"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
	"github.com/gin-gonic/gin"
)

// validKdfParams is a cost vaultutil.ValidateKey accepts.
const validKdfParams = `{"alg":"argon2id13","opsLimit":3,"memLimit":67108864}`

// vaultQuark is a Quark's database holding the accounts named, each with a
// vault key and one item where its value is true, beside an admin who signs in
// with adminPassword and the backup drive's snapshot-backup role.
func vaultQuark(t *testing.T, vaults map[string]bool) *db.DatabaseSqlc {
	t.Helper()
	database := dbtest.NewDB(t)
	hash, err := authutil.HashKey(dbtest.AuthKey(adminPassword))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := database.Queries.CreateUser(context.Background(),
		db.CreateUserParams{Username: "admin", AuthKeyHash: hash, RecoveryPhraseHash: "r"}); err != nil {
		t.Fatal(err)
	}
	if err := database.Queries.UpsertDeviceRole(context.Background(),
		db.UpsertDeviceRoleParams{DeviceSerial: backupSerial(t), Role: "snapshot-backup"}); err != nil {
		t.Fatal(err)
	}
	for username, withVault := range vaults {
		exec(t, database, `INSERT INTO users (username, password_hash, recovery_phrase_hash, auth_salt) VALUES ($1, 'x', 'x', $2)`,
			username, "c2FsdC1vZi0"+username)
		if !withVault {
			continue
		}
		saltPw := []byte{0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff}
		exec(t, database, `INSERT INTO vault_keys (user_id, wrapped_by_password, salt_pw, kdf_params)
			SELECT id, $1, $2, $3 FROM users WHERE username = $4`, []byte{0x01, 0x02}, saltPw, validKdfParams, username)
		exec(t, database, `INSERT INTO vault_items (user_id, ciphertext, nonce, format_version)
			SELECT id, '\xaa'::bytea, '\xbb'::bytea, 1 FROM users WHERE username = $1`, username)
	}
	return database
}

func exec(t *testing.T, database *db.DatabaseSqlc, query string, args ...any) {
	t.Helper()
	if _, err := database.Db.Exec(query, args...); err != nil {
		t.Fatalf("%s: %v", query, err)
	}
}

const adminPassword = "admin-password"

// restoreEngine is the admin storage routes and the vault_changed events they
// publish.
type restoreEngine struct {
	*gin.Engine
	events <-chan eventbus.Event
}

// heard drains the user ids vault_changed has been published to so far.
func (e restoreEngine) heard() []int64 {
	var out []int64
	for {
		select {
		case evt := <-e.events:
			if data, ok := evt.Data.(eventbus.VaultChanged); ok && evt.Kind == eventbus.EventVaultChanged {
				out = append(out, data.UserID)
			}
		default:
			return out
		}
	}
}

// newRestoreEngine serves the admin storage routes over live and a backup
// drive, a directory on disk, under backupSerial, to live's admin.
func newRestoreEngine(t *testing.T, live *db.DatabaseSqlc, driveDir string) restoreEngine {
	t.Helper()
	admin, err := live.Queries.GetUserByUsername(context.Background(), "admin")
	if err != nil {
		t.Fatal(err)
	}
	drive, err := vfstest.NewLocalVFS(driveDir, vfs.FilesNamespace(backupSerial(t)))
	if err != nil {
		t.Fatal(err)
	}
	reg := vfs.NewRegistry()
	for serial, fsys := range map[string]vfs.VFS{"": vfstest.NewMemVFS(vfs.FilesNamespace("")), backupSerial(t): drive} {
		if err := reg.Register(vfs.Namespace{ID: vfs.FilesNamespace(serial)}, fsys); err != nil {
			t.Fatal(err)
		}
	}
	bus, events := testkit.NewEventBus(t)

	engine := testkit.NewTestEngine(
		testkit.WithUser(admin.ID, "admin"),
		testkit.WithPrincipal(accessutil.Principal{UserID: admin.ID, IsAdmin: true}),
		testkit.WithRouter(storage.NewAdminRouter(storage.Deps{
			Database:    live,
			EventBus:    bus,
			VFSRegistry: reg,
			DataDir:     t.TempDir(),
		})),
	)
	return restoreEngine{Engine: engine, events: events}
}

// exportRun writes source's canonical database dump into a run on driveDir,
// with no binding; [bindRun] adds one.
func exportRun(t *testing.T, source *db.DatabaseSqlc, driveDir string) backup.Run {
	t.Helper()
	ctx := context.Background()
	drive, err := vfstest.NewLocalVFS(driveDir, vfs.FilesNamespace(backupSerial(t)))
	if err != nil {
		t.Fatal(err)
	}
	stageDir := t.TempDir()
	dbFile, err := backup.ExportDatabaseDump(ctx, source.Db, stageDir)
	if err != nil {
		t.Fatal(err)
	}
	run, err := fakeRestic.SeedRun(ctx, drive, backup.SeedRunParams{
		Folder:    testRun,
		DBDumpDir: stageDir,
		DBFile:    dbFile,
	})
	if err != nil {
		t.Fatal(err)
	}
	return run
}

// bindRun binds the canonical DB dump in the test run on driveDir to live, as
// live's own snapshot would have. A drive with no DB dump is left alone.
func bindRun(t *testing.T, live *db.DatabaseSqlc, driveDir string) {
	t.Helper()
	ctx := context.Background()
	drive, err := vfstest.NewLocalVFS(driveDir, vfs.FilesNamespace(backupSerial(t)))
	if err != nil {
		t.Fatal(err)
	}
	runs, err := backup.ListRuns(ctx, drive)
	if err != nil || len(runs) == 0 || runs[0].DBFile == "" {
		return
	}
	run := runs[0]
	dbDir := filepath.Join(driveDir, filepath.FromSlash(backup.ResticRepoDir), "db", run.SnapshotID)
	data, err := os.ReadFile(filepath.Join(dbDir, run.DBFile))
	if errors.Is(err, fs.ErrNotExist) {
		return
	}
	if err != nil {
		t.Fatal(err)
	}
	secret, err := settingsutil.AuthSaltSecretIn(ctx, live.Queries)
	if err != nil {
		t.Fatal(err)
	}
	key, err := hkdf.Key(sha256.New, secret, nil, "quark snapshot backup binding v1", sha256.Size)
	if err != nil {
		t.Fatal(err)
	}
	mac := hmac.New(sha256.New, key)
	mac.Write(append([]byte(run.DBFile+"\x00"), data...))
	if err := os.WriteFile(filepath.Join(dbDir, run.DBFile+".mac"), []byte(hex.EncodeToString(mac.Sum(nil))), 0o600); err != nil {
		t.Fatal(err)
	}
}

// restoreVault restores from serial's drive as the admin, re-confirmed.
func restoreVault(engine restoreEngine, serial string) *httptest.ResponseRecorder {
	return restoreVaultBody(engine, `{"deviceSerial":"`+serial+`","password":"`+dbtest.AuthKey(adminPassword)+`"}`)
}

func restoreVaultBody(engine restoreEngine, body string) *httptest.ResponseRecorder {
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/api/v1/storage/devices/snapshot-backup/restore-vault",
		strings.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	engine.ServeHTTP(w, req)
	return w
}

// A snapshot's vault backup comes back through the route after wiping the
// vault tables (#3614), notifying each restored account's sessions and refusing
// a second restore while vault items exist.
func TestRestoreSnapshotVault_RoundTrip(t *testing.T) {
	t.Parallel()
	driveDir := t.TempDir()
	live := vaultQuark(t, map[string]bool{"alice": true, "bob": true, "carol": false})
	exportRun(t, live, driveDir)
	bindRun(t, live, driveDir)

	exec(t, live, `DELETE FROM vault_items`)
	exec(t, live, `DELETE FROM vault_keys`)

	engine := newRestoreEngine(t, live, driveDir)
	w := restoreVault(engine, backupSerial(t))
	if w.Code != http.StatusOK {
		t.Fatalf("restore = %d %s, want 200", w.Code, w.Body.String())
	}
	var result backup.VaultImportResult
	if err := json.Unmarshal(w.Body.Bytes(), &result); err != nil {
		t.Fatal(err)
	}
	if result.Accounts != 2 || result.Items != 2 || result.Run != testRun ||
		strings.Join(result.RestoredAccounts, ",") != "alice,bob" {
		t.Errorf("result = %+v, want 2 accounts, 2 items, alice and bob restored from run %s", result, testRun)
	}

	// Each restored account's sessions are told, and nobody else's.
	var alice, bob int64
	if err := live.Db.QueryRow(`SELECT (SELECT id FROM users WHERE username = 'alice'), (SELECT id FROM users WHERE username = 'bob')`).
		Scan(&alice, &bob); err != nil {
		t.Fatal(err)
	}
	if heard := engine.heard(); !slices.Equal(heard, []int64{alice, bob}) {
		t.Errorf("vault_changed went to %v, want alice %d and bob %d", heard, alice, bob)
	}

	// A second restore finds the vaults full.
	if w := restoreVault(newRestoreEngine(t, live, driveDir), backupSerial(t)); w.Code != http.StatusConflict {
		t.Errorf("second restore = %d %s, want 409", w.Code, w.Body.String())
	}
}

func TestRestoreSnapshotVault_Refusals(t *testing.T) {
	t.Parallel()
	driveDir := t.TempDir()
	source := vaultQuark(t, map[string]bool{"carol": true})
	exportRun(t, source, driveDir)

	// A drive with a run that holds no vault backup, and one with no run.
	emptyRun := t.TempDir()
	emptyDrive, err := vfstest.NewLocalVFS(emptyRun, vfs.FilesNamespace(backupSerial(t)))
	if err != nil {
		t.Fatal(err)
	}
	putRun(t, emptyDrive, testRun, nil, nil)
	noRun := t.TempDir()
	withPassword := func(serial, password string) string {
		return `{"deviceSerial":"` + serial + `","password":"` + password + `"}`
	}
	for _, tc := range []struct {
		name, dir, body string
		live            map[string]bool
		// setup, when set, changes live before the restore.
		setup    func(t *testing.T, live *db.DatabaseSqlc)
		want     int
		wantBody string
		// wantKeys is the vault keys live must still hold afterwards.
		wantKeys int
	}{
		{name: "drive not attached", dir: driveDir, body: withPassword("GONE", dbtest.AuthKey(adminPassword)),
			live: map[string]bool{"carol": false}, want: http.StatusNotFound},
		{name: "run holds no vault backup", dir: emptyRun, body: withPassword(backupSerial(t), dbtest.AuthKey(adminPassword)),
			live: map[string]bool{"carol": false}, want: http.StatusNotFound, wantBody: "not found on device"},
		{name: "drive holds no run", dir: noRun, body: withPassword(backupSerial(t), dbtest.AuthKey(adminPassword)),
			live: map[string]bool{"carol": false}, want: http.StatusNotFound, wantBody: "holds no snapshot"},
		{name: "no such run", dir: driveDir,
			body: `{"deviceSerial":"` + backupSerial(t) + `","run":"../` + testRun + `","password":"` + dbtest.AuthKey(adminPassword) + `"}`,
			live: map[string]bool{"carol": false}, want: http.StatusNotFound, wantBody: "no complete backup of that name"},
		{name: "built-in storage without the role", dir: driveDir, body: withPassword("", dbtest.AuthKey(adminPassword)),
			live: map[string]bool{"carol": false}, want: http.StatusBadRequest},
		{name: "no password", dir: driveDir, body: `{"deviceSerial":"` + backupSerial(t) + `"}`,
			live: map[string]bool{"carol": false}, want: http.StatusForbidden},
		{name: "wrong password", dir: driveDir, body: withPassword(backupSerial(t), dbtest.AuthKey("not-the-password")),
			live: map[string]bool{"carol": false}, want: http.StatusForbidden},
		{name: "raw password", dir: driveDir, body: withPassword(backupSerial(t), "admin-password"),
			live: map[string]bool{"carol": false}, want: http.StatusUpgradeRequired},
		{name: "body over 1 KiB", dir: driveDir, body: withPassword(backupSerial(t), strings.Repeat("a", 2<<10)),
			live: map[string]bool{"carol": false}, want: http.StatusRequestEntityTooLarge},
		{name: "drive without the snapshot-backup role", dir: driveDir, body: withPassword(backupSerial(t), dbtest.AuthKey(adminPassword)),
			live: map[string]bool{"carol": false}, want: http.StatusBadRequest, wantBody: "snapshot-backup role",
			setup: func(t *testing.T, live *db.DatabaseSqlc) {
				exec(t, live, `UPDATE device_roles SET role = 'unassigned' WHERE device_serial = $1`, backupSerial(t))
			}},
		{name: "vault already has items", dir: driveDir, body: withPassword(backupSerial(t), dbtest.AuthKey(adminPassword)),
			live: map[string]bool{"carol": true}, want: http.StatusConflict, wantBody: "already has items", wantKeys: 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			live := vaultQuark(t, tc.live)
			if tc.setup != nil {
				tc.setup(t, live)
			}
			bindRun(t, live, tc.dir)
			engine := newRestoreEngine(t, live, tc.dir)
			w := restoreVaultBody(engine, tc.body)
			if w.Code != tc.want || !strings.Contains(w.Body.String(), tc.wantBody) {
				t.Errorf("restore = %d %s, want %d naming %q", w.Code, w.Body.String(), tc.want, tc.wantBody)
			}
			// The 404 for a missing file never shows where the drive is mounted.
			if strings.Contains(w.Body.String(), tc.dir) {
				t.Errorf("restore answer %s shows the drive's host path %s", w.Body.String(), tc.dir)
			}
			var keys int
			if err := live.Db.QueryRow(`SELECT COUNT(*) FROM vault_keys`).Scan(&keys); err != nil || keys != tc.wantKeys {
				t.Errorf("a refused restore left %d vault keys, want %d (%v)", keys, tc.wantKeys, err)
			}
			if tc.wantKeys > 0 {
				var wrapped []byte
				if err := live.Db.QueryRow(`SELECT wrapped_by_password FROM vault_keys`).Scan(&wrapped); err != nil || string(wrapped) != "\x01\x02" {
					t.Errorf("a refused restore replaced the account's own key with %x (%v)", wrapped, err)
				}
			}
			if heard := engine.heard(); len(heard) != 0 {
				t.Errorf("a refused restore published vault_changed to %v", heard)
			}
		})
	}
}

// Another Quark's snapshot is refused as one this Quark did not write
// (#4010), and nothing changes.
func TestRestoreSnapshotVault_RefusesAnotherQuarksSnapshot(t *testing.T) {
	t.Parallel()
	driveDir := t.TempDir()
	source := vaultQuark(t, map[string]bool{"carol": true})
	target, err := vfstest.NewLocalVFS(driveDir, vfs.FilesNamespace(backupSerial(t)))
	if err != nil {
		t.Fatal(err)
	}
	if err := backup.SnapshotBackup(context.Background(), backup.SnapshotBackupParams{
		TargetDeviceSerial: backupSerial(t),
		Job:                &backup.BackupJob{ID: "bind"},
		LiveDB:             source.Db,
		Queries:            source.Queries,
	}, nil, target); err != nil {
		t.Fatal(err)
	}

	live := vaultQuark(t, map[string]bool{"carol": false})
	w := restoreVault(newRestoreEngine(t, live, driveDir), backupSerial(t))
	if w.Code != http.StatusBadRequest || !strings.Contains(w.Body.String(), "did not write") {
		t.Errorf("restore = %d %s, want 400 saying this Quark did not write it", w.Code, w.Body.String())
	}
	var keys int
	if err := live.Db.QueryRow(`SELECT COUNT(*) FROM vault_keys`).Scan(&keys); err != nil || keys != 0 {
		t.Errorf("a refused restore left %d vault keys (%v)", keys, err)
	}
}

// A vault backup with no binding is refused on a Quark that has never written
// a snapshot to the drive, as a new install has not (quark-project#267), and
// nothing changes.
func TestRestoreSnapshotVault_RefusesAnUnboundFile(t *testing.T) {
	t.Parallel()
	driveDir := t.TempDir()
	exportRun(t, vaultQuark(t, map[string]bool{"carol": true}), driveDir)

	live := vaultQuark(t, map[string]bool{"carol": false})
	w := restoreVault(newRestoreEngine(t, live, driveDir), backupSerial(t))
	if w.Code != http.StatusBadRequest || !strings.Contains(w.Body.String(), "did not write") {
		t.Errorf("restore = %d %s, want 400 saying this Quark did not write it", w.Code, w.Body.String())
	}
	var keys int
	if err := live.Db.QueryRow(`SELECT COUNT(*) FROM vault_keys`).Scan(&keys); err != nil || keys != 0 {
		t.Errorf("a refused restore left %d vault keys (%v)", keys, err)
	}
}

func TestRestoreSnapshotVault_RefusesItemsWithoutBackupKey(t *testing.T) {
	t.Parallel()
	driveDir := t.TempDir()
	source := vaultQuark(t, map[string]bool{"bob": true})
	exec(t, source, `DELETE FROM vault_keys WHERE user_id = (SELECT id FROM users WHERE username = 'bob')`)
	exportRun(t, source, driveDir)

	t.Run("conflict when account already has a live vault key", func(t *testing.T) {
		live := vaultQuark(t, map[string]bool{"bob": true})
		exec(t, live, `DELETE FROM vault_items`)
		bindRun(t, live, driveDir)

		engine := newRestoreEngine(t, live, driveDir)
		w := restoreVault(engine, backupSerial(t))
		if w.Code != http.StatusConflict || !strings.Contains(w.Body.String(), "bob") {
			t.Errorf("restore = %d %s, want 409 naming bob", w.Code, w.Body.String())
		}
		var items int
		if err := live.Db.QueryRow(`SELECT COUNT(*) FROM vault_items`).Scan(&items); err != nil || items != 0 {
			t.Errorf("live vault_items = %d, want 0 (%v)", items, err)
		}
		if heard := engine.heard(); len(heard) != 0 {
			t.Errorf("refused restore published vault_changed to %v", heard)
		}
	})

	t.Run("bad request when account has no live vault key", func(t *testing.T) {
		live := vaultQuark(t, map[string]bool{"bob": false})
		bindRun(t, live, driveDir)

		engine := newRestoreEngine(t, live, driveDir)
		w := restoreVault(engine, backupSerial(t))
		if w.Code != http.StatusBadRequest || !strings.Contains(w.Body.String(), "bob") {
			t.Errorf("restore = %d %s, want 400 naming bob", w.Code, w.Body.String())
		}
		var items int
		if err := live.Db.QueryRow(`SELECT COUNT(*) FROM vault_items`).Scan(&items); err != nil || items != 0 {
			t.Errorf("live vault_items = %d, want 0 (%v)", items, err)
		}
		if heard := engine.heard(); len(heard) != 0 {
			t.Errorf("refused restore published vault_changed to %v", heard)
		}
	})
}
