package backup

import (
	"context"
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"testing"

	"github.com/autobutler-org/quark/internal/testkit"
)

// Against the real restic binary: a drive given a Backup Key slot opens with
// only those words, from a repository nothing can write to, and its files
// and database dump stream out without a lock or a temp copy.
func TestExecResticReader_ReadsAReadOnlyRepositoryWithRestic(t *testing.T) {
	t.Parallel()
	bin := testkit.LookTool(t, "restic", "make setup/test-tools")
	if bin == "" {
		t.Skip("restic not on PATH; skipping the real-binary Backup Key test")
	}
	ctx := context.Background()
	srcDir, dumpDir, chatDir := t.TempDir(), t.TempDir(), t.TempDir()
	writeTestFile(t, chatDir, "7/abcd", "ciphertext")
	writeTestFile(t, srcDir, "a.txt", "hello")
	writeTestFile(t, srcDir, "sub/b c.txt", "world!")
	writeTestFile(t, dumpDir, backupPostgresFilename, "dump")
	writeTestFile(t, dumpDir, backupPostgresFilename+bindingSuffix, "mac")
	src := SourceDevice{Name: builtInFolder, Files: localFS(t, srcDir)}

	target := makeTarget(t)
	dataDir := t.TempDir()
	r := &ExecResticRunner{Binary: bin, DataDir: dataDir}
	res, err := r.Backup(ctx, target.VFS, ResticBackupRequest{
		RunFolder: "2026-12-19 10.00", Sources: []SourceDevice{src}, DBDumpDir: dumpDir, DBFile: backupPostgresFilename,
		ChatAttachmentsDir: chatDir,
	})
	if err != nil {
		t.Fatalf("Backup: %v", err)
	}
	if err := enrollBackupKey(ctx, r, target.VFS, res.Run.CompletedAt); err != nil {
		t.Fatalf("enrollBackupKey: %v", err)
	}
	if kind, desc := classifyBackupDrive(ctx, target.VFS); kind != DriveRestorable || desc == nil || !desc.HasBackupKey {
		t.Fatalf("classifyBackupDrive = %q, %+v; want a restorable drive naming its slot", kind, desc)
	}
	// A second backup adds no second slot.
	if err := enrollBackupKey(ctx, r, target.VFS, res.Run.CompletedAt); err != nil {
		t.Fatal(err)
	}
	if keys, _ := os.ReadDir(filepath.Join(target.FilesDir, filepath.FromSlash(ResticRepoDir), "keys")); len(keys) != 2 {
		t.Fatalf("the repository has %d key slots, want 2", len(keys))
	}

	// The old Quark is gone: only the words are left, and the drive is read-only.
	key, err := readBackupKey(dataDir)
	if err != nil {
		t.Fatal(err)
	}
	repo := filepath.Join(target.FilesDir, filepath.FromSlash(ResticRepoDir))
	lockDown := func(mode fs.FileMode, fileMode fs.FileMode) {
		_ = filepath.WalkDir(repo, func(p string, d fs.DirEntry, _ error) error {
			if d.IsDir() {
				return os.Chmod(p, mode)
			}
			return os.Chmod(p, fileMode)
		})
	}
	lockDown(0o500, 0o400)
	t.Cleanup(func() { lockDown(0o700, 0o600) })

	newDataDir := t.TempDir()
	passwordFile, remove, err := backupKeyPasswordFile(newDataDir, key)
	if err != nil {
		t.Fatal(err)
	}
	defer remove()
	replacement := &ExecResticRunner{Binary: bin, DataDir: newDataDir}
	reader := replacement.ReadOnly(passwordFile)

	runs, err := reader.Snapshots(ctx, target.VFS)
	if err != nil || len(runs) != 1 {
		t.Fatalf("Snapshots with the Backup Key = %v, %v", runs, err)
	}
	run := runs[0]

	wrongFile, removeWrong, err := backupKeyPasswordFile(newDataDir, make([]byte, backupKeyBytes))
	if err != nil {
		t.Fatal(err)
	}
	defer removeWrong()
	if _, err := replacement.ReadOnly(wrongFile).Snapshots(ctx, target.VFS); !errors.Is(err, ErrDriveRestoreWrongKey) {
		t.Errorf("Snapshots with other words = %v, want ErrDriveRestoreWrongKey", err)
	}
	// The replacement's own new key is not the old Quark's.
	if _, err := replacement.Snapshots(ctx, target.VFS); !errors.Is(err, ErrForeignBackupDrive) {
		t.Errorf("Snapshots with the replacement's own key = %v, want ErrForeignBackupDrive", err)
	}

	dest := t.TempDir()
	dbFile, err := reader.DumpDB(ctx, target.VFS, run, dest)
	if err != nil || readRestored(t, dest, dbFile) != "dump" || readRestored(t, dest, dbFile+bindingSuffix) != "mac" {
		t.Errorf("DumpDB = %q, %v; want the dump and its binding", dbFile, err)
	}
	sizes, err := reader.FolderSizes(ctx, target.VFS, run)
	if err != nil || sizes[builtInFolder] != 11 || sizes[chatAttachmentsFolder] != 10 {
		t.Errorf("FolderSizes = %v, %v; want 11 bytes of built-in storage and 10 of chat attachments", sizes, err)
	}
	attachments := map[string]string{}
	err = reader.StreamChatAttachments(ctx, target.VFS, run, func(entry DriveRestoreEntry) error {
		if entry.IsDir {
			return nil
		}
		raw, err := io.ReadAll(entry.Content)
		attachments[entry.Path] = string(raw)
		return err
	})
	if err != nil || attachments["7/abcd"] != "ciphertext" || len(attachments) != 1 {
		t.Errorf("StreamChatAttachments = %v, %v", attachments, err)
	}
	got := map[string]string{}
	err = reader.StreamFolder(ctx, target.VFS, run, builtInFolder, func(entry DriveRestoreEntry) error {
		if entry.IsDir {
			got[entry.Path] = "<dir>"
			return nil
		}
		raw, err := io.ReadAll(entry.Content)
		got[entry.Path] = string(raw)
		return err
	})
	if err != nil || got["a.txt"] != "hello" || got["sub/b c.txt"] != "world!" || got["sub"] != "<dir>" || len(got) != 3 {
		t.Errorf("StreamFolder = %v, %v", got, err)
	}
	if locks, _ := os.ReadDir(filepath.Join(repo, "locks")); len(locks) != 0 {
		t.Errorf("reading left %d lock(s) on the drive", len(locks))
	}
}
