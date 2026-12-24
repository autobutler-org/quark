package storageutil

import (
	"context"
	"os"
	"path/filepath"
	"testing"
)

// roPartition records how it was mounted.
type roPartition struct {
	stubPartition
	calls *[]string
}

func (p roPartition) MountReadOnly(context.Context) (string, error) {
	*p.calls = append(*p.calls, "ro")
	return p.mountPath, nil
}

func (p roPartition) Mount(ctx context.Context) (string, error) {
	*p.calls = append(*p.calls, "rw")
	return p.stubPartition.Mount(ctx)
}

func (p roPartition) Unmount(context.Context) error {
	*p.calls = append(*p.calls, "unmount")
	return nil
}

func TestAutoMountDeviceForRestore_BackupDriveStaysReadOnlyAndUntouched(t *testing.T) {
	mountDir := t.TempDir()
	repo := filepath.Join(mountDir, "quark", "data", "files", BackupsDir, "restic")
	if err := os.MkdirAll(repo, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(repo, "config"), []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	var calls []string
	dev := stubUsbDevice{serial: "BK-1", partition: roPartition{stubPartition{mountPath: mountDir}, &calls}}

	res, err := AutoMountDeviceForRestore(dev)
	if err != nil || res == nil || res.MountTargetPath != mountDir {
		t.Fatalf("AutoMountDeviceForRestore = %+v, %v", res, err)
	}
	if len(calls) != 1 || calls[0] != "ro" {
		t.Errorf("mount calls = %v, want one read-only mount and nothing else", calls)
	}
}

func TestAutoMountDeviceForRestore_OrdinaryDriveIsRemountedForWriting(t *testing.T) {
	mountDir := t.TempDir()
	var calls []string
	dev := stubUsbDevice{serial: "USB-1", partition: roPartition{stubPartition{mountPath: mountDir}, &calls}}

	if _, err := AutoMountDeviceForRestore(dev); err != nil {
		t.Fatalf("AutoMountDeviceForRestore: %v", err)
	}
	if got := filepath.Join(calls...); got != filepath.Join("ro", "unmount", "rw") {
		t.Errorf("mount calls = %v, want read-only, unmount, then the ordinary mount", calls)
	}
	if _, err := os.Stat(filepath.Join(mountDir, "quark", "data", "files")); err != nil {
		t.Errorf("the ordinary drive got no files directory: %v", err)
	}
}

func TestHoldsQuarkBackup_LegacyFolderBackup(t *testing.T) {
	mountDir := t.TempDir()
	if HoldsQuarkBackup(mountDir) {
		t.Fatal("an empty drive holds no backup")
	}
	run := filepath.Join(mountDir, "quark", "data", "files", BackupsDir, "2026-01-02 03.04")
	if err := os.MkdirAll(run, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(run, "backup_manifest.json"), []byte("{}"), 0o600); err != nil {
		t.Fatal(err)
	}
	if !HoldsQuarkBackup(mountDir) {
		t.Error("a drive with a legacy folder backup was not recognized")
	}
}
