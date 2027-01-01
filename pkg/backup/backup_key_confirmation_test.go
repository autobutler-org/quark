package backup

import (
	"context"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func TestBackupKeyConfirmation_LifecycleAndRotation(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	queries := dbtest.NewDB(t).Queries
	dataDir := t.TempDir()

	// Before any backup or confirmation.
	confirmed, err := IsBackupKeyConfirmed(ctx, queries, dataDir)
	if err != nil || confirmed {
		t.Fatalf("IsBackupKeyConfirmed before confirm = %v, %v; want false", confirmed, err)
	}
	needs, err := NeedsBackupKeyConfirmation(ctx, queries, dataDir)
	if err != nil || needs {
		t.Fatalf("NeedsBackupKeyConfirmation without backup = %v, %v; want false", needs, err)
	}

	// Seed a completed backup run so LastSnapshot is non-zero.
	if err := queries.UpsertDeviceRole(ctx, db.UpsertDeviceRoleParams{DeviceSerial: "BK1", Role: "snapshot-backup"}); err != nil {
		t.Fatal(err)
	}
	drive := vfstest.NewMemVFS(vfs.FilesNamespace("BK1"))
	if _, err := testFakeRestic.SeedRun(ctx, drive, SeedRunParams{
		Folder:      "2026-10-01 09.00",
		CompletedAt: time.Now().Add(-time.Hour),
		Drives:      []ManifestDrive{{Folder: builtInFolder}},
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := RefreshRunCache(ctx, queries, "BK1", drive); err != nil {
		t.Fatal(err)
	}

	needs, err = NeedsBackupKeyConfirmation(ctx, queries, dataDir)
	if err != nil || !needs {
		t.Fatalf("NeedsBackupKeyConfirmation after backup = %v, %v; want true", needs, err)
	}

	// Confirm the Backup Key and ensure the words themselves are never stored.
	words, err := BackupKeyWords(dataDir)
	if err != nil {
		t.Fatal(err)
	}
	confirmation, err := ConfirmBackupKey(ctx, queries, dataDir)
	if err != nil || confirmation.ConfirmedAt.IsZero() || confirmation.KeyFingerprint == "" {
		t.Fatalf("ConfirmBackupKey = %+v, %v", confirmation, err)
	}
	rawSetting, err := queries.GetSetting(ctx, backupKeyConfirmedSettingKey)
	if err != nil {
		t.Fatal(err)
	}
	for _, w := range words {
		if strings.Contains(rawSetting, w) {
			t.Fatalf("settings row leaked backup key word %q: %s", w, rawSetting)
		}
	}

	confirmed, err = IsBackupKeyConfirmed(ctx, queries, dataDir)
	if err != nil || !confirmed {
		t.Fatalf("IsBackupKeyConfirmed after confirm = %v, %v; want true", confirmed, err)
	}
	needs, err = NeedsBackupKeyConfirmation(ctx, queries, dataDir)
	if err != nil || needs {
		t.Fatalf("NeedsBackupKeyConfirmation after confirm = %v, %v; want false", needs, err)
	}

	// Rotating the Backup Key file invalidates confirmation automatically.
	rotated := make([]byte, backupKeyBytes)
	for i := range rotated {
		rotated[i] = byte(i + 42)
	}
	if err := os.WriteFile(filepath.Join(dataDir, backupKeyFile), rotated, 0o600); err != nil {
		t.Fatal(err)
	}
	confirmed, err = IsBackupKeyConfirmed(ctx, queries, dataDir)
	if err != nil || confirmed {
		t.Fatalf("IsBackupKeyConfirmed after key rotation = %v, %v; want false", confirmed, err)
	}
	needs, err = NeedsBackupKeyConfirmation(ctx, queries, dataDir)
	if err != nil || !needs {
		t.Fatalf("NeedsBackupKeyConfirmation after key rotation = %v, %v; want true", needs, err)
	}

	// Re-confirming against the rotated key works, and ClearBackupKeyConfirmation clears it.
	if _, err := ConfirmBackupKey(ctx, queries, dataDir); err != nil {
		t.Fatal(err)
	}
	if err := ClearBackupKeyConfirmation(ctx, queries); err != nil {
		t.Fatal(err)
	}
	confirmed, err = IsBackupKeyConfirmed(ctx, queries, dataDir)
	if err != nil || confirmed {
		t.Fatalf("IsBackupKeyConfirmed after clear = %v, %v; want false", confirmed, err)
	}
}

func TestDriveRestoreChecklist_ToggleReopenAndBackupKeySync(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	queries := dbtest.NewDB(t).Queries
	now := time.Now().UTC()
	initial := DriveRestoreState{
		BackupSerial: "BK1",
		DriveName:    "Backup A",
		Run:          "2026-10-01 09.00",
		BackupAt:     now.Add(-time.Hour),
		StartedAt:    now.Add(-time.Minute),
		FinishedAt:   &now,
		FilesCopied:  5,
	}
	if err := writeDriveRestoreState(ctx, queries, initial); err != nil {
		t.Fatal(err)
	}

	if _, err := SetDriveRestoreChecklistItem(ctx, queries, initial, "bogus", true); err == nil {
		t.Fatal("expected error for unknown checklist item")
	}

	state, err := SetDriveRestoreChecklistItem(ctx, queries, initial, ChecklistItemBackups, true)
	if err != nil || !slices.Equal(state.ChecklistDone, []string{ChecklistItemBackups}) {
		t.Fatalf("after ticking backups = %+v, %v", state.ChecklistDone, err)
	}
	if state.AllChecklistDone() {
		t.Fatal("AllChecklistDone should be false with 1 of 4 done")
	}

	if err := DismissDriveRestore(ctx, queries, state); err != nil {
		t.Fatal(err)
	}
	read, err := ReadDriveRestoreState(ctx, queries)
	if err != nil || !read.Dismissed {
		t.Fatalf("read after dismiss = %+v, %v", read, err)
	}
	reopened, err := ReopenDriveRestore(ctx, queries, *read)
	if err != nil || reopened.Dismissed {
		t.Fatalf("reopened = %+v, %v", reopened, err)
	}

	if err := MarkRestoreBackupKeyDone(ctx, queries); err != nil {
		t.Fatal(err)
	}
	read, err = ReadDriveRestoreState(ctx, queries)
	if err != nil || !slices.Contains(read.ChecklistDone, ChecklistItemBackupKey) {
		t.Fatalf("after MarkRestoreBackupKeyDone = %+v, %v", read, err)
	}

	for _, item := range []string{ChecklistItemSignIn, ChecklistItemRemoteAccess} {
		reopened, err = SetDriveRestoreChecklistItem(ctx, queries, *read, item, true)
		if err != nil {
			t.Fatal(err)
		}
		read = &reopened
	}
	if !read.AllChecklistDone() {
		t.Fatalf("AllChecklistDone = false with %v", read.ChecklistDone)
	}
}
