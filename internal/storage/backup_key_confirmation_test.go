package storage_test

import (
	"context"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/storage"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// Exercises Backup Key confirmation, GET /storage/protection fields, and the
// post-restore checklist endpoints directly against PostgreSQL without needing
// pg_dump (#6086).
func TestBackupKeyConfirmationAndRestoreChecklistHTTP(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := dbtest.NewDB(t)
	admin := testkit.CreateUser(t, database, "admin")
	dataDir := t.TempDir()
	bus, sub := testkit.NewEventBus(t)

	// Seed a snapshot-backup drive with a completed run in the run cache.
	if err := database.Queries.UpsertDeviceRole(ctx, db.UpsertDeviceRoleParams{
		DeviceSerial: "BK-CONFIRM", Role: "snapshot-backup",
	}); err != nil {
		t.Fatal(err)
	}
	drive := vfstest.NewMemVFS(vfs.FilesNamespace("BK-CONFIRM"))
	if _, err := fakeRestic.SeedRun(ctx, drive, backup.SeedRunParams{
		Folder:      "2026-10-01 09.00",
		CompletedAt: time.Now().Add(-time.Hour),
		Drives:      []backup.ManifestDrive{{Folder: "Built-in storage"}},
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := backup.RefreshRunCache(ctx, database.Queries, "BK-CONFIRM", drive); err != nil {
		t.Fatal(err)
	}

	// Seed a finished DriveRestoreState in settings.
	finished := time.Now().UTC()
	rawState, err := json.Marshal(backup.DriveRestoreState{
		BackupSerial: "BK-CONFIRM",
		DriveName:    "Backup A",
		Run:          "2026-10-01 09.00",
		BackupAt:     finished.Add(-time.Hour),
		StartedAt:    finished.Add(-time.Minute),
		FinishedAt:   &finished,
		FilesCopied:  7,
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := database.Queries.SetSetting(ctx, db.SetSettingParams{
		Key: "driveRestore", Value: string(rawState),
	}); err != nil {
		t.Fatal(err)
	}

	reg := vfs.NewRegistry()
	if err := reg.Register(vfs.Namespace{ID: vfs.FilesNamespace("BK-CONFIRM")}, drive); err != nil {
		t.Fatal(err)
	}
	deps := storage.Deps{
		Database:    database,
		EventBus:    bus,
		Storage:     storageutil.NewStorageService(testkit.StaticDetector{}),
		VFSRegistry: reg,
		DataDir:     dataDir,
	}
	engine := testkit.NewTestEngine(
		testkit.WithUser(admin.ID, "admin"),
		testkit.WithPrincipal(accessutil.Principal{UserID: admin.ID, IsAdmin: true}),
		testkit.WithRouter(storage.NewRouter(deps), storage.NewAdminRouter(deps)),
	)

	// Protection status reports unconfirmed Backup Key while backup exists.
	prot := testkit.DoGet(engine, "/api/v1/storage/protection")
	if prot.Code != http.StatusOK {
		t.Fatalf("GET /storage/protection = %d %s", prot.Code, prot.Body.String())
	}
	protBody := decodeBody(prot.Body.String())
	if protBody["backupKeyConfirmed"] != false || protBody["backupKeyNeedsConfirmation"] != true {
		t.Fatalf("protection before confirm = %v", protBody)
	}

	// Confirm Backup Key: publishes event, flips protection flags, ticks backup-key checklist item.
	confirm := testkit.DoJSON(engine, http.MethodPost, "/api/v1/storage/backup-key/confirm", nil)
	if confirm.Code != http.StatusOK || decodeBody(confirm.Body.String())["confirmed"] != true {
		t.Fatalf("POST /storage/backup-key/confirm = %d %s", confirm.Code, confirm.Body.String())
	}
	select {
	case evt := <-sub:
		if evt.Kind != eventbus.EventBackupKeyConfirmed {
			t.Errorf("event kind = %q, want %q", evt.Kind, eventbus.EventBackupKeyConfirmed)
		}
	default:
		t.Error("expected EventBackupKeyConfirmed")
	}

	protBody = decodeBody(testkit.DoGet(engine, "/api/v1/storage/protection").Body.String())
	if protBody["backupKeyConfirmed"] != true || protBody["backupKeyNeedsConfirmation"] != false {
		t.Fatalf("protection after confirm = %v", protBody)
	}

	// Restore status reflects backup-key ticked off.
	status := decodeBody(testkit.DoGet(engine, "/api/v1/storage/drive-restore").Body.String())
	if done, _ := status["checklistDone"].([]any); len(done) != 1 || done[0] != backup.ChecklistItemBackupKey {
		t.Fatalf("checklistDone = %v, want [backup-key]", done)
	}

	// Unknown checklist item returns 400.
	if bad := testkit.DoJSON(engine, http.MethodPut, "/api/v1/storage/drive-restore/checklist",
		map[string]any{"item": "nope", "done": true}); bad.Code != http.StatusBadRequest {
		t.Errorf("unknown checklist item = %d, want 400", bad.Code)
	}

	// Dismiss while items remain sets checklistDismissed so Storage can reopen.
	dismissed := testkit.DoJSON(engine, http.MethodPost, "/api/v1/storage/drive-restore/dismiss", nil)
	if body := decodeBody(dismissed.Body.String()); dismissed.Code != http.StatusOK || body["restored"] != false || body["checklistDismissed"] != true {
		t.Fatalf("dismiss with remaining items = %d %s", dismissed.Code, dismissed.Body.String())
	}
	reopened := testkit.DoJSON(engine, http.MethodPost, "/api/v1/storage/drive-restore/reopen", nil)
	if body := decodeBody(reopened.Body.String()); reopened.Code != http.StatusOK || body["restored"] != true {
		t.Fatalf("reopen = %d %s", reopened.Code, reopened.Body.String())
	}

	// Tick remaining items and dismiss: checklistDismissed is false and reopen returns 409.
	for _, item := range []string{backup.ChecklistItemBackups, backup.ChecklistItemSignIn, backup.ChecklistItemRemoteAccess} {
		w := testkit.DoJSON(engine, http.MethodPut, "/api/v1/storage/drive-restore/checklist",
			map[string]any{"item": item, "done": true})
		if w.Code != http.StatusOK {
			t.Fatalf("tick %s = %d %s", item, w.Code, w.Body.String())
		}
	}
	finalDismiss := testkit.DoJSON(engine, http.MethodPost, "/api/v1/storage/drive-restore/dismiss", nil)
	if body := decodeBody(finalDismiss.Body.String()); finalDismiss.Code != http.StatusOK || body["restored"] != false || body["checklistDismissed"] == true {
		t.Fatalf("final dismiss = %d %s", finalDismiss.Code, finalDismiss.Body.String())
	}
	if cantReopen := testkit.DoJSON(engine, http.MethodPost, "/api/v1/storage/drive-restore/reopen", nil); cantReopen.Code != http.StatusConflict {
		t.Errorf("reopen when all done = %d, want 409", cantReopen.Code)
	}

	// Rotating the Backup Key file on disk clears backupKeyConfirmed automatically.
	rotated := make([]byte, 16)
	for i := range rotated {
		rotated[i] = byte(i + 99)
	}
	if err := os.WriteFile(filepath.Join(dataDir, "backup-recovery.key"), rotated, 0o600); err != nil {
		t.Fatal(err)
	}
	protBody = decodeBody(testkit.DoGet(engine, "/api/v1/storage/protection").Body.String())
	if protBody["backupKeyConfirmed"] != false || protBody["backupKeyNeedsConfirmation"] != true {
		t.Fatalf("protection after key rotation = %v", protBody)
	}
}
