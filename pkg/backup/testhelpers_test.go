package backup

import (
	"context"
	"crypto/rand"
	"database/sql"
	"io"
	"os"
	"path"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// testDrive is a serial starting with name that no other test uses. The lock
// of a drive and the folder its database dump is staged in go by the serial,
// so tests that run side by side need drives of their own. A test inside
// another gets the drive of the outer one.
//
// A test is parallel unless it shares something else: it replaces pgRunner or
// the restic runner, sets an environment variable, copies to the off-site
// bucket, whose serial is always [OffsiteSerial], or puts files in the fake
// runner's data directory. Go runs those before the parallel ones.
func testDrive(t testing.TB, name string) string {
	test, _, _ := strings.Cut(t.Name(), "/")
	return name + "-" + test
}

func targetSerial(t testing.TB) string { return testDrive(t, "USB-TARGET") }

func otherSerial(t testing.TB) string { return testDrive(t, "USB-OTHER") }

var testFakeRestic = NewFakeResticRunner()

func TestMain(m *testing.M) {
	restore := SetResticRunner(testFakeRestic)
	// Made here, so that no test reads the file while another writes it.
	if _, err := EnsureBackupKey(testFakeRestic.dataDir()); err != nil {
		panic(err)
	}
	code := m.Run()
	restore()
	os.Exit(code)
}

type drivesDetector []storageutil.Device

func (d drivesDetector) DetectDevices() ([]storageutil.Device, error) {
	return d, nil
}

type serialUsb struct {
	storageutil.UsbDevice
	serial string
}

func (u serialUsb) GetSerial() string { return u.serial }

// holdDrive takes a drive's lock, as anything using its repository does, and
// returns its release.
func holdDrive(t *testing.T, serial string) func() {
	t.Helper()
	unlock, ok := tryLockDrive(serial)
	if !ok {
		t.Fatalf("drive %s is already locked", serial)
	}
	return unlock
}

func localFS(t *testing.T, dir string) vfs.VFS {
	t.Helper()
	fsys, err := vfstest.NewLocalVFS(dir, vfs.FilesNamespace(""))
	if err != nil {
		t.Fatal(err)
	}
	return fsys
}

func localNamespaces(t *testing.T, dirs map[string]string) vfs.Registry {
	t.Helper()
	reg := vfs.NewRegistry()
	for serial, dir := range dirs {
		fsys, err := vfstest.NewLocalVFS(dir, vfs.FilesNamespace(serial))
		if err != nil {
			t.Fatal(err)
		}
		if err := reg.Register(vfs.Namespace{ID: vfs.FilesNamespace(serial)}, fsys); err != nil {
			t.Fatal(err)
		}
	}
	return reg
}

func writeTestFile(t *testing.T, root, rel, content string) {
	t.Helper()
	full := filepath.Join(root, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(full, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
}

// putRun seeds a complete fake restic snapshot on fsys, or a stray partial
// folder when folder starts with ".".
func putRun(t *testing.T, fsys vfs.VFS, folder string, completedAt time.Time, drives []ManifestDrive, files map[string]string) Run {
	t.Helper()
	ctx := context.Background()
	if strings.HasPrefix(folder, ".") {
		dir := path.Join(BackupsDir, folder)
		if err := fsys.MkdirAll(ctx, dir); err != nil {
			t.Fatal(err)
		}
		for p, content := range files {
			putFile(t, fsys, path.Join(dir, p), content)
		}
		return Run{}
	}
	run, err := testFakeRestic.SeedRun(ctx, fsys, SeedRunParams{
		Folder:      folder,
		CompletedAt: completedAt,
		Drives:      drives,
		Files:       files,
	})
	if err != nil {
		t.Fatal(err)
	}
	return run
}

func assertSnapshotFile(t *testing.T, target vfs.VFS, run Run, rel, want string) {
	t.Helper()
	f, err := target.Open(context.Background(), path.Join(fakeDataDir, run.SnapshotID, rel))
	if err != nil {
		t.Fatalf("open snapshot file %s: %v", rel, err)
	}
	defer f.Close()
	got, err := io.ReadAll(f)
	if err != nil {
		t.Fatal(err)
	}
	if string(got) != want {
		t.Errorf("snapshot file %s = %q, want %q", rel, got, want)
	}
}

func addTestUsers(t *testing.T, sqlDB *sql.DB, usernames ...string) {
	t.Helper()
	for _, u := range usernames {
		if _, err := sqlDB.Exec(`INSERT INTO users (username, password_hash, recovery_phrase_hash, auth_salt) VALUES ($1, 'h', 'r', $2)`,
			u, "c2FsdC1vZi0"+u); err != nil {
			t.Fatalf("insert user %s: %v", u, err)
		}
	}
}

type testVaultOwner struct {
	username string
	wrapped  []byte
	items    []string
}

func seedTestVault(t *testing.T, sqlDB *sql.DB, owners ...testVaultOwner) {
	t.Helper()
	const validKdf = `{"alg":"argon2id13","opsLimit":3,"memLimit":67108864}`
	saltPw := []byte{0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff}
	for _, o := range owners {
		if _, err := sqlDB.Exec(`INSERT INTO vault_keys (user_id, wrapped_by_password, salt_pw, kdf_params)
			SELECT id, $1, $2, $3 FROM users WHERE username = $4`, o.wrapped, saltPw, validKdf, o.username); err != nil {
			t.Fatalf("insert vault_keys for %s: %v", o.username, err)
		}
		for _, item := range o.items {
			if _, err := sqlDB.Exec(`INSERT INTO vault_items (user_id, ciphertext, nonce, format_version)
				SELECT id, $1, '\xbb'::bytea, 1 FROM users WHERE username = $2`, []byte(item), o.username); err != nil {
				t.Fatalf("insert vault_items for %s: %v", o.username, err)
			}
		}
	}
}

func randomBytes(t *testing.T, n int) []byte {
	t.Helper()
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		t.Fatal(err)
	}
	return b
}

func shareSaltSecret(t *testing.T, from, to db.Querier) {
	t.Helper()
	ctx := context.Background()
	secret, err := settingsutil.AuthSaltSecretIn(ctx, from)
	if err != nil {
		t.Fatal(err)
	}
	val, err := from.GetSetting(ctx, "authSaltSecret")
	if err != nil {
		t.Fatalf("read authSaltSecret (%d bytes): %v", len(secret), err)
	}
	if err := to.SetSetting(ctx, db.SetSettingParams{Key: "authSaltSecret", Value: val}); err != nil {
		t.Fatal(err)
	}
}
