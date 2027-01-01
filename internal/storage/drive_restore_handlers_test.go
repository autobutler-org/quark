package storage_test

import (
	"context"
	"encoding/json"
	"net/http"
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
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
	"github.com/gin-gonic/gin"
)

// replacementQuark is a Quark with no account, a backup drive an old Quark
// wrote plugged into it, and the routes it restores through.
type replacementQuark struct {
	*gin.Engine
	database   *db.DatabaseSqlc
	deps       storage.Deps
	builtInDir string
	// serial is the backup drive's.
	serial string
	// key is the old Quark's Backup Key.
	key string
}

// newReplacementQuark backs an old Quark, its admin and one file, up onto a
// drive and plugs the drive into a Quark that has never been set up.
func newReplacementQuark(t *testing.T) *replacementQuark {
	t.Helper()
	ctx := context.Background()
	driveDir, sourceDir, builtInDir := t.TempDir(), t.TempDir(), t.TempDir()
	if err := os.WriteFile(filepath.Join(sourceDir, "will.txt"), []byte("the will"), 0o644); err != nil {
		t.Fatal(err)
	}
	local := func(dir, serial string) vfs.VFS {
		fsys, err := vfstest.NewLocalVFS(dir, vfs.FilesNamespace(serial))
		if err != nil {
			t.Fatal(err)
		}
		return fsys
	}

	old := vaultQuark(t, nil)
	exec(t, old, `UPDATE users SET is_admin = 1 WHERE username = 'admin'`)
	if _, err := settingsutil.AuthSaltSecretIn(ctx, old.Queries); err != nil {
		t.Fatal(err)
	}
	err := backup.SnapshotBackup(ctx, backup.SnapshotBackupParams{
		TargetDeviceSerial: backupSerial(t), Job: &backup.BackupJob{ID: "old"}, LiveDB: old.Db, Queries: old.Queries,
	}, []backup.SourceDevice{{Name: "Built-in storage", Files: local(sourceDir, "")}}, local(driveDir, backupSerial(t)))
	if err != nil {
		t.Fatalf("SnapshotBackup: %v", err)
	}
	words, err := backup.BackupKeyWords(fakeRestic.DataDir())
	if err != nil {
		t.Fatal(err)
	}

	url := dbtest.MigratedURL(t)
	database, err := db.ConnectToPostgres(url)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { database.Db.Close() })
	reg := vfs.NewRegistry()
	for serial, dir := range map[string]string{"": builtInDir, backupSerial(t): driveDir} {
		if err := reg.Register(vfs.Namespace{ID: vfs.FilesNamespace(serial)}, local(dir, serial)); err != nil {
			t.Fatal(err)
		}
	}
	deps := storage.Deps{
		Database: database, DBConfig: db.Config{PostgresURL: url}, VFSRegistry: reg, DataDir: t.TempDir(),
		JobQueue: jobutil.NewQueue(jobutil.NewQueueParams{Database: database}),
	}
	return &replacementQuark{
		Engine:   testkit.NewTestEngine(testkit.WithRouter(storage.NewDriveRestoreRouter(deps))),
		database: database, deps: deps, builtInDir: builtInDir, serial: backupSerial(t), key: strings.Join(words, " "),
	}
}

// decodeBody reads a JSON object, or nothing from a body that is not one.
func decodeBody(body string) map[string]any {
	var out map[string]any
	_ = json.Unmarshal([]byte(body), &out)
	return out
}

func (q *replacementQuark) post(route, key string) (int, map[string]any) {
	w := testkit.DoJSON(q.Engine, http.MethodPost, "/api/v1/setup/backup-drives/"+route,
		map[string]any{"serial": q.serial, "backupKey": key})
	return w.Code, decodeBody(w.Body.String())
}

func (q *replacementQuark) accounts(t *testing.T) int64 {
	t.Helper()
	n, err := q.database.Queries.CountUsers(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	return n
}

// The whole first-boot flow over HTTP: the drive is found, the key opens it,
// the restore brings the accounts back, and the copy job brings the files.
func TestDriveRestore_RestoresOverHTTP(t *testing.T) {
	t.Parallel()
	q := newReplacementQuark(t)

	list := testkit.DoGet(q.Engine, "/api/v1/setup/backup-drives")
	if list.Code != http.StatusOK || !strings.Contains(list.Body.String(), `"kind":"restorable"`) ||
		!strings.Contains(list.Body.String(), backupSerial(t)) {
		t.Fatalf("list = %d %s, want the restorable drive", list.Code, list.Body.String())
	}

	code, summary := q.post("inspect", q.key)
	if code != http.StatusOK || summary["accounts"] != float64(1) {
		t.Fatalf("inspect = %d %v, want 200 with the old Quark's one account", code, summary)
	}
	if q.accounts(t) != 0 {
		t.Fatal("inspecting a drive made an account")
	}

	code, started := q.post("restore", q.key)
	if code != http.StatusAccepted || started["jobId"] == "" {
		t.Fatalf("restore = %d %v, want 202 with the copy's job", code, started)
	}
	if q.accounts(t) != 1 {
		t.Fatalf("the restore left %d accounts, want the old Quark's one", q.accounts(t))
	}

	admin, err := q.database.Queries.GetUserByUsername(context.Background(), "admin")
	if err != nil {
		t.Fatal(err)
	}
	signedIn := testkit.NewTestEngine(
		testkit.WithUser(admin.ID, "admin"),
		testkit.WithPrincipal(accessutil.Principal{UserID: admin.ID, IsAdmin: true}),
		testkit.WithRouter(storage.NewRouter(q.deps), storage.NewAdminRouter(q.deps)),
	)
	status := testkit.DoGet(signedIn, "/api/v1/storage/drive-restore")
	if got := decodeBody(status.Body.String()); status.Code != http.StatusOK || got["restored"] != true || got["phase"] != "copying" {
		t.Fatalf("status = %d %s, want a restore that is copying", status.Code, status.Body.String())
	}
	early := testkit.DoJSON(signedIn, http.MethodPost, "/api/v1/storage/drive-restore/dismiss", nil)
	if early.Code != http.StatusConflict {
		t.Errorf("dismiss while copying = %d, want 409", early.Code)
	}

	var params string
	if err := q.database.Db.QueryRow(`SELECT params FROM jobs WHERE kind = $1`, backup.DriveRestoreKind).Scan(&params); err != nil {
		t.Fatalf("the restore queued no job: %v", err)
	}
	handler := backup.NewDriveRestoreHandler(backup.NewDriveRestoreHandlerParams{
		Database: q.database, Registry: q.deps.VFSRegistry, DataDir: q.deps.DataDir,
	})
	if err := handler.Run(context.Background(), []byte(params), func(float64) {}); err != nil {
		t.Fatalf("copy job: %v", err)
	}
	if raw, err := os.ReadFile(filepath.Join(q.builtInDir, "will.txt")); err != nil || string(raw) != "the will" {
		t.Errorf("restored file = %q, %v", raw, err)
	}
	status = testkit.DoGet(signedIn, "/api/v1/storage/drive-restore")
	if got := decodeBody(status.Body.String()); got["phase"] != "done" || got["filesRestored"] != float64(1) {
		t.Errorf("status after the copy = %s, want done with one file", status.Body.String())
	}

	// The restored admin can read the same Backup Key back, with a password.
	shown := testkit.DoJSON(signedIn, http.MethodPost, "/api/v1/storage/backup-key",
		map[string]any{"password": dbtest.AuthKey(adminPassword)})
	words, _ := decodeBody(shown.Body.String())["words"].([]any)
	spoken := make([]string, len(words))
	for i, w := range words {
		spoken[i], _ = w.(string)
	}
	if shown.Code != http.StatusOK || strings.Join(spoken, " ") != q.key {
		t.Errorf("backup key = %d with %d words, want the key the drive was restored with", shown.Code, len(words))
	}
	wrong := testkit.DoJSON(signedIn, http.MethodPost, "/api/v1/storage/backup-key",
		map[string]any{"password": dbtest.AuthKey("not-it")})
	if wrong.Code != http.StatusForbidden || strings.Contains(wrong.Body.String(), "words") {
		t.Errorf("backup key with a wrong password = %d %s, want 403 and no words", wrong.Code, wrong.Body.String())
	}

	if done := testkit.DoJSON(signedIn, http.MethodPost, "/api/v1/storage/drive-restore/dismiss", nil); done.Code != http.StatusOK {
		t.Errorf("dismiss = %d %s", done.Code, done.Body.String())
	}
	status = testkit.DoGet(signedIn, "/api/v1/storage/drive-restore")
	if got := decodeBody(status.Body.String()); got["restored"] != false {
		t.Errorf("status after dismiss = %s, want no restore", status.Body.String())
	}

	// A Quark with accounts refuses all three first-boot routes.
	if again := testkit.DoGet(q.Engine, "/api/v1/setup/backup-drives"); again.Code != http.StatusConflict {
		t.Errorf("list once set up = %d, want 409", again.Code)
	}
	for _, route := range []string{"inspect", "restore"} {
		if code, body := q.post(route, q.key); code != http.StatusConflict || body["code"] != backup.RefusalAlreadySetUp {
			t.Errorf("%s once set up = %d %v, want 409 already_set_up", route, code, body)
		}
	}
}

// Each refusal reaches the app as a status, a code and plain words, and
// leaves the Quark without an account.
func TestDriveRestore_RefusalsOverHTTP(t *testing.T) {
	t.Parallel()
	q := newReplacementQuark(t)
	another := strings.Fields(q.key)
	slices.Reverse(another)

	cases := []struct {
		name, key, code string
		status          int
	}{
		{"words that are no key", "one two three", backup.RefusalInvalidKey, http.StatusBadRequest},
		{"another Quark's key", strings.Join(another, " "), backup.RefusalWrongKey, http.StatusUnauthorized},
	}
	for _, tc := range cases {
		for _, route := range []string{"inspect", "restore"} {
			code, body := q.post(route, tc.key)
			message, _ := body["error"].(string)
			if code != tc.status || body["code"] != tc.code || message == "" {
				t.Errorf("%s with %s = %d %v, want %d %s with a message", route, tc.name, code, body, tc.status, tc.code)
			}
		}
	}
	w := testkit.DoJSON(q.Engine, http.MethodPost, "/api/v1/setup/backup-drives/inspect",
		map[string]any{"serial": "NOT-PLUGGED-IN", "backupKey": q.key})
	if body := decodeBody(w.Body.String()); w.Code != http.StatusNotFound || body["code"] != backup.RefusalDriveNotFound {
		t.Errorf("inspect of a drive that is not there = %d %v, want 404 drive_not_found", w.Code, body)
	}
	if q.accounts(t) != 0 {
		t.Errorf("refused restores left %d accounts", q.accounts(t))
	}
}

// Confirming the Backup Key records confirmation, publishes an event, and
// ticks off the post-restore checklist's backup-key step; checklist items can
// be toggled, dismissed while incomplete, reopened, and permanently dismissed
// once every item is done (#6086).
func TestDriveRestore_ChecklistAndBackupKeyConfirmationOverHTTP(t *testing.T) {
	t.Parallel()
	q := newReplacementQuark(t)
	bus, sub := testkit.NewEventBus(t)
	q.deps.EventBus = bus

	if code, _ := q.post("restore", q.key); code != http.StatusAccepted {
		t.Fatalf("restore = %d, want 202", code)
	}
	admin, err := q.database.Queries.GetUserByUsername(context.Background(), "admin")
	if err != nil {
		t.Fatal(err)
	}
	signedIn := testkit.NewTestEngine(
		testkit.WithUser(admin.ID, "admin"),
		testkit.WithPrincipal(accessutil.Principal{UserID: admin.ID, IsAdmin: true}),
		testkit.WithRouter(storage.NewRouter(q.deps), storage.NewAdminRouter(q.deps)),
	)

	// Checklist updates are refused while files are still copying.
	early := testkit.DoJSON(signedIn, http.MethodPut, "/api/v1/storage/drive-restore/checklist",
		map[string]any{"item": backup.ChecklistItemBackups, "done": true})
	if early.Code != http.StatusConflict {
		t.Fatalf("checklist while copying = %d, want 409", early.Code)
	}

	var params string
	if err := q.database.Db.QueryRow(`SELECT params FROM jobs WHERE kind = $1`, backup.DriveRestoreKind).Scan(&params); err != nil {
		t.Fatal(err)
	}
	handler := backup.NewDriveRestoreHandler(backup.NewDriveRestoreHandlerParams{
		Database: q.database, Registry: q.deps.VFSRegistry, DataDir: q.deps.DataDir,
	})
	if err := handler.Run(context.Background(), []byte(params), func(float64) {}); err != nil {
		t.Fatal(err)
	}

	// Unknown item is rejected with 400.
	bad := testkit.DoJSON(signedIn, http.MethodPut, "/api/v1/storage/drive-restore/checklist",
		map[string]any{"item": "unknown", "done": true})
	if bad.Code != http.StatusBadRequest {
		t.Errorf("unknown checklist item = %d, want 400", bad.Code)
	}

	// Confirming the Backup Key publishes backup_key_confirmed and ticks off backup-key.
	confirmed := testkit.DoJSON(signedIn, http.MethodPost, "/api/v1/storage/backup-key/confirm", nil)
	if confirmed.Code != http.StatusOK || decodeBody(confirmed.Body.String())["confirmed"] != true {
		t.Fatalf("confirm backup key = %d %s", confirmed.Code, confirmed.Body.String())
	}
	select {
	case evt := <-sub:
		if evt.Kind != eventbus.EventBackupKeyConfirmed {
			t.Errorf("event = %q, want %q", evt.Kind, eventbus.EventBackupKeyConfirmed)
		}
	default:
		t.Error("expected EventBackupKeyConfirmed to be published")
	}

	status := decodeBody(testkit.DoGet(signedIn, "/api/v1/storage/drive-restore").Body.String())
	if done, _ := status["checklistDone"].([]any); len(done) != 1 || done[0] != backup.ChecklistItemBackupKey {
		t.Fatalf("checklistDone after confirm = %v, want [%s]", done, backup.ChecklistItemBackupKey)
	}

	// Dismissing while items remain sets checklistDismissed so Storage can reopen it.
	dismissed := testkit.DoJSON(signedIn, http.MethodPost, "/api/v1/storage/drive-restore/dismiss", nil)
	if body := decodeBody(dismissed.Body.String()); dismissed.Code != http.StatusOK || body["restored"] != false || body["checklistDismissed"] != true {
		t.Fatalf("dismiss with remaining items = %d %s", dismissed.Code, dismissed.Body.String())
	}

	reopened := testkit.DoJSON(signedIn, http.MethodPost, "/api/v1/storage/drive-restore/reopen", nil)
	if body := decodeBody(reopened.Body.String()); reopened.Code != http.StatusOK || body["restored"] != true || body["checklistDismissed"] != nil {
		t.Fatalf("reopen = %d %s", reopened.Code, reopened.Body.String())
	}

	// Tick the remaining items and dismiss: checklistDismissed stays false and reopen is refused.
	for _, item := range []string{backup.ChecklistItemBackups, backup.ChecklistItemSignIn, backup.ChecklistItemRemoteAccess} {
		w := testkit.DoJSON(signedIn, http.MethodPut, "/api/v1/storage/drive-restore/checklist",
			map[string]any{"item": item, "done": true})
		if w.Code != http.StatusOK {
			t.Fatalf("tick %s = %d %s", item, w.Code, w.Body.String())
		}
	}
	finalDismiss := testkit.DoJSON(signedIn, http.MethodPost, "/api/v1/storage/drive-restore/dismiss", nil)
	if body := decodeBody(finalDismiss.Body.String()); finalDismiss.Code != http.StatusOK || body["restored"] != false || body["checklistDismissed"] == true {
		t.Fatalf("final dismiss = %d %s", finalDismiss.Code, finalDismiss.Body.String())
	}
	if cantReopen := testkit.DoJSON(signedIn, http.MethodPost, "/api/v1/storage/drive-restore/reopen", nil); cantReopen.Code != http.StatusConflict {
		t.Errorf("reopen after all items done = %d, want 409", cantReopen.Code)
	}
}
