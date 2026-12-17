package vfs

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

func TestHostMove_RenamesIntoANewFolder(t *testing.T) {
	filesDir := t.TempDir()
	seedTree(t, filesDir, "source.txt")

	if err := hostMove(filesDir, "source.txt", "new/path/dest.txt"); err != nil {
		t.Fatalf("hostMove: %v", err)
	}
	if _, err := os.Stat(filepath.Join(filesDir, "source.txt")); !os.IsNotExist(err) {
		t.Error("want the source gone")
	}
	if _, err := os.Stat(filepath.Join(filesDir, "new", "path", "dest.txt")); err != nil {
		t.Errorf("want the destination: %v", err)
	}
}

func TestHostMove_MissingSourceFails(t *testing.T) {
	if err := hostMove(t.TempDir(), "nonexistent/old.txt", "new/file.txt"); err == nil {
		t.Error("want an error for a missing source")
	}
}

func TestHostMove_RefusesAnEscape(t *testing.T) {
	filesDir := t.TempDir()
	seedTree(t, filesDir, "a.txt")
	if err := hostMove(filesDir, "a.txt", "../out.txt"); err == nil {
		t.Error("want an error for a destination outside the files directory")
	}
	if err := hostMove(filesDir, "../a.txt", "b.txt"); err == nil {
		t.Error("want an error for a source outside the files directory")
	}
}

func TestHostMkdirAll_CreatesTheFolderAndParents(t *testing.T) {
	filesDir := t.TempDir()
	if err := hostMkdirAll(filesDir, "a/b/new-folder/"); err != nil {
		t.Fatalf("hostMkdirAll: %v", err)
	}
	if info, err := os.Stat(filepath.Join(filesDir, "a", "b", "new-folder")); err != nil || !info.IsDir() {
		t.Errorf("want the folder: %v", err)
	}
	if err := hostMkdirAll(filesDir, "../escape"); err == nil {
		t.Error("want an error for a folder outside the files directory")
	}
}

func TestHostMove_CrossDeviceUsesAtomicWriteAndRemovesSource(t *testing.T) {
	filesDir := t.TempDir()
	payload := bytes.Repeat([]byte("cross-device-payload-"), 1024)
	srcPath := filepath.Join(filesDir, "source.bin")
	if err := os.WriteFile(srcPath, payload, 0o644); err != nil {
		t.Fatal(err)
	}

	origRename := renameForMove
	renameForMove = func(oldPath, newPath string) error {
		return &os.LinkError{Op: "rename", Old: oldPath, New: newPath, Err: syscall.EXDEV}
	}
	t.Cleanup(func() { renameForMove = origRename })

	if err := hostMove(filesDir, "source.bin", "nested/dest.bin"); err != nil {
		t.Fatalf("hostMove across devices: %v", err)
	}
	if _, err := os.Stat(srcPath); !os.IsNotExist(err) {
		t.Error("source still exists after cross-device move")
	}
	got, err := os.ReadFile(filepath.Join(filesDir, "nested", "dest.bin"))
	if err != nil {
		t.Fatalf("read dest: %v", err)
	}
	if !bytes.Equal(got, payload) {
		t.Fatalf("dest content mismatch: got %d bytes, want %d", len(got), len(payload))
	}
	entries, err := os.ReadDir(filepath.Join(filesDir, "nested"))
	if err != nil {
		t.Fatal(err)
	}
	for _, e := range entries {
		if strings.HasPrefix(e.Name(), storageutil.WriteTempPrefix) {
			t.Errorf("leftover atomic write temp: %s", e.Name())
		}
	}
}

func TestHostMove_CrossDeviceFailureLeavesSourceAndExistingDestIntact(t *testing.T) {
	filesDir := t.TempDir()
	srcPath := filepath.Join(filesDir, "source.bin")
	if err := os.WriteFile(srcPath, []byte("new-content"), 0o644); err != nil {
		t.Fatal(err)
	}
	// Make destination target a non-empty directory so atomic rename over it fails.
	dstDir := filepath.Join(filesDir, "occupied")
	if err := os.MkdirAll(filepath.Join(dstDir, "child"), 0o755); err != nil {
		t.Fatal(err)
	}

	origRename := renameForMove
	renameForMove = func(oldPath, newPath string) error {
		return &os.LinkError{Op: "rename", Old: oldPath, New: newPath, Err: syscall.EXDEV}
	}
	t.Cleanup(func() { renameForMove = origRename })

	if err := hostMove(filesDir, "source.bin", "occupied"); err == nil {
		t.Fatal("expected error moving file onto non-empty directory")
	}
	got, err := os.ReadFile(srcPath)
	if err != nil || string(got) != "new-content" {
		t.Errorf("source damaged after failed cross-device move: %q, %v", got, err)
	}
}
