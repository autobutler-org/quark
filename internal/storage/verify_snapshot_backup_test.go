package storage_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/storage"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
	"github.com/gin-gonic/gin"
)

var fakeRestic = backup.NewFakeResticRunner()

// TestMain points the data directory at a temporary one, so that a test which
// reaches it never touches this computer's Quark, and makes the fake's Backup
// Key before any test runs, so that none reads the file while another writes it.
func TestMain(m *testing.M) {
	dir, err := os.MkdirTemp("", "quark-storage-test-")
	if err != nil {
		panic(err)
	}
	if err := os.Setenv(storageutil.DataDirEnvVar, dir); err != nil {
		panic(err)
	}
	if err := storageutil.SetupFilesDir(); err != nil {
		panic(err)
	}
	if _, err := backup.EnsureBackupKey(fakeRestic.DataDir()); err != nil {
		panic(err)
	}
	restore := backup.SetResticRunner(fakeRestic)
	code := m.Run()
	restore()
	_ = os.RemoveAll(dir)
	os.Exit(code)
}

// backupSerial is the backup drive of the test t belongs to. A drive's lock is
// shared by the whole process, so each test has a drive of its own.
func backupSerial(t testing.TB) string {
	test, _, _ := strings.Cut(t.Name(), "/")
	return "BACKUP-" + test
}

// newVerifyEngine serves the admin storage routes over a registry holding the
// internal drive and, when attached, the backup drive.
func newVerifyEngine(t *testing.T, backupDrive vfs.VFS) *gin.Engine {
	t.Helper()
	reg := vfs.NewRegistry()
	namespaces := map[string]vfs.VFS{"": vfstest.NewMemVFS(vfs.FilesNamespace(""))}
	if backupDrive != nil {
		namespaces[backupSerial(t)] = backupDrive
	}
	for serial, fsys := range namespaces {
		if err := reg.Register(vfs.Namespace{ID: vfs.FilesNamespace(serial)}, fsys); err != nil {
			t.Fatal(err)
		}
	}
	return testkit.NewTestEngine(
		testkit.WithRouter(storage.NewAdminRouter(storage.Deps{VFSRegistry: reg, DataDir: t.TempDir()})),
	)
}

// testRun is the run the tests put on a backup drive.
const testRun = "2026-11-07 21.57"

// putRun seeds a complete snapshot named folder on fsys, or a stray partial
// directory when folder starts with ".".
func putRun(t *testing.T, fsys vfs.VFS, folder string, drives []backup.ManifestDrive, files map[string]string) {
	t.Helper()
	ctx := context.Background()
	if strings.HasPrefix(folder, ".") {
		dir := path.Join(backup.BackupsDir, folder)
		if err := fsys.MkdirAll(ctx, dir); err != nil {
			t.Fatal(err)
		}
		for p, content := range files {
			full := path.Join(dir, p)
			if err := fsys.MkdirAll(ctx, path.Dir(full)); err != nil {
				t.Fatal(err)
			}
			if err := fsys.Write(ctx, full, strings.NewReader(content), vfs.WriteOptions{}); err != nil {
				t.Fatal(err)
			}
		}
		return
	}
	if _, err := fakeRestic.SeedRun(ctx, fsys, backup.SeedRunParams{
		Folder:      folder,
		CompletedAt: time.Now(),
		Drives:      drives,
		Files:       files,
	}); err != nil {
		t.Fatal(err)
	}
}

func verify(engine *gin.Engine, serial string) *httptest.ResponseRecorder {
	return verifyBody(engine, `{"deviceSerial":"`+serial+`","full":true}`)
}

func verifyBody(engine *gin.Engine, body string) *httptest.ResponseRecorder {
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/api/v1/storage/devices/snapshot-backup/verify",
		strings.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	engine.ServeHTTP(w, req)
	return w
}

// The backup is read through the device's namespace, from the newest run
// unless the body names one.
func TestVerifySnapshotBackup_ReadsTheDeviceNamespace(t *testing.T) {
	t.Parallel()
	drive := vfstest.NewMemVFS(vfs.FilesNamespace(backupSerial(t)))
	putRun(t, drive, testRun, nil, map[string]string{"Built-in storage/a.txt": "aaa"})
	engine := newVerifyEngine(t, drive)

	w := verify(engine, backupSerial(t))
	if w.Code != http.StatusOK {
		t.Fatalf("verify = %d %s, want 200", w.Code, w.Body.String())
	}
	var result backup.VerifyResult
	if err := json.Unmarshal(w.Body.Bytes(), &result); err != nil {
		t.Fatal(err)
	}
	if result.OK != 1 || result.Run != testRun {
		t.Errorf("verify = %s, want 1 OK in run %s", w.Body.String(), testRun)
	}

	body := `{"deviceSerial":"` + backupSerial(t) + `","run":"` + testRun + `"}`
	if w := verifyBody(engine, body); w.Code != http.StatusOK {
		t.Errorf("verify of run %s = %d %s, want 200", testRun, w.Code, w.Body.String())
	}
	for _, run := range []string{"nope", "../" + testRun, "." + testRun + ".partial"} {
		body := `{"deviceSerial":"` + backupSerial(t) + `","run":"` + run + `"}`
		if w := verifyBody(engine, body); w.Code != http.StatusNotFound {
			t.Errorf("verify of run %q = %d %s, want 404", run, w.Code, w.Body.String())
		}
	}
}

// A drive that is not plugged in has no namespace: 404, never the internal
// drive's tree.
func TestVerifySnapshotBackup_UnattachedDeviceIsNotFound(t *testing.T) {
	t.Parallel()
	if w := verify(newVerifyEngine(t, nil), backupSerial(t)); w.Code != http.StatusNotFound {
		t.Errorf("verify on an unplugged drive = %d %s, want 404", w.Code, w.Body.String())
	}
}

// A drive with no manifest has nothing to verify against: 400, as before.
func TestVerifySnapshotBackup_NoManifestIsBadRequest(t *testing.T) {
	t.Parallel()
	drive := vfstest.NewMemVFS(vfs.FilesNamespace(backupSerial(t)))
	w := verify(newVerifyEngine(t, drive), backupSerial(t))
	if w.Code != http.StatusBadRequest {
		t.Errorf("verify without a manifest = %d %s, want 400", w.Code, w.Body.String())
	}
	body := w.Body.String()
	if strings.Contains(body, "vfs: not found") || !strings.Contains(body, "back up onto this drive") {
		t.Errorf("verify without a manifest body = %s, want it to say back up onto this drive and not the vfs error", body)
	}
}

// Built-in storage is the drive with serial "": it reaches the verify, which
// finds no manifest there.
func TestVerifySnapshotBackup_BuiltInStorage(t *testing.T) {
	t.Parallel()
	w := verify(newVerifyEngine(t, nil), "")
	if w.Code != http.StatusBadRequest || !strings.Contains(w.Body.String(), "back up onto this drive") {
		t.Errorf("verify on built-in storage = %d %s, want 400 saying back up onto this drive", w.Code, w.Body.String())
	}
}
