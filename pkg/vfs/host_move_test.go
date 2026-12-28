package vfs

import (
	"bytes"
	"errors"
	"os"
	"path/filepath"
	"slices"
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

// entryNames lists the names a folder really holds, which a Stat on a disk that
// ignores case does not tell.
func entryNames(t *testing.T, dir string) []string {
	t.Helper()
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatalf("ReadDir: %v", err)
	}
	names := make([]string, 0, len(entries))
	for _, entry := range entries {
		names = append(names, entry.Name())
	}
	return names
}

func TestHostMove_RenamesOnlyTheCase(t *testing.T) {
	filesDir := t.TempDir()
	seedTree(t, filesDir, "projects/notes.txt")

	if err := hostMove(filesDir, "projects/notes.txt", "projects/Notes.txt"); err != nil {
		t.Fatalf("hostMove file: %v", err)
	}
	if err := hostMove(filesDir, "projects", "Projects"); err != nil {
		t.Fatalf("hostMove folder: %v", err)
	}
	if got := entryNames(t, filesDir); !slices.Equal(got, []string{"Projects"}) {
		t.Errorf("folder names = %v, want [Projects]", got)
	}
	if got := entryNames(t, filepath.Join(filesDir, "Projects")); !slices.Equal(got, []string{"Notes.txt"}) {
		t.Errorf("file names = %v, want [Notes.txt]", got)
	}
}

// oneEntryTwoNames makes old.txt and new.txt answer for one file, as two
// spellings of a name do on an exFAT drive (#5817). They are hard links, between
// which a rename does nothing, and moving old.txt away takes new.txt with it.
// finish replaces the rename to new.txt that follows.
func oneEntryTwoNames(t *testing.T, finish func(oldPath, newPath string) error) string {
	t.Helper()
	filesDir := t.TempDir()
	seedTree(t, filesDir, "old.txt")
	newPath := filepath.Join(filesDir, "new.txt")
	if err := os.Link(filepath.Join(filesDir, "old.txt"), newPath); err != nil {
		t.Fatalf("Link: %v", err)
	}
	origRename := renameForMove
	renameForMove = func(from, to string) error {
		if filepath.Base(from) == "old.txt" && to != newPath {
			if err := os.Remove(newPath); err != nil {
				return err
			}
		}
		if to == newPath {
			return finish(from, to)
		}
		return origRename(from, to)
	}
	t.Cleanup(func() { renameForMove = origRename })
	return filesDir
}

func TestHostMove_RenamesAnEntryThatAnswersToBothNames(t *testing.T) {
	filesDir := oneEntryTwoNames(t, os.Rename)
	if err := hostMove(filesDir, "old.txt", "new.txt"); err != nil {
		t.Fatalf("hostMove: %v", err)
	}
	if got := entryNames(t, filesDir); !slices.Equal(got, []string{"new.txt"}) {
		t.Errorf("names = %v, want [new.txt]", got)
	}
}

func TestHostMove_PutsTheOldNameBackWhenTheRenameFails(t *testing.T) {
	filesDir := oneEntryTwoNames(t, func(string, string) error { return syscall.EIO })
	if err := hostMove(filesDir, "old.txt", "new.txt"); !errors.Is(err, syscall.EIO) {
		t.Errorf("hostMove error = %v, want EIO", err)
	}
	if got := entryNames(t, filesDir); !slices.Equal(got, []string{"old.txt"}) {
		t.Errorf("names = %v, want [old.txt]", got)
	}
}

func TestHostMove_OntoAHardLinkLeavesOnlyTheNewName(t *testing.T) {
	filesDir := t.TempDir()
	seedTree(t, filesDir, "old.txt")
	if err := os.Link(filepath.Join(filesDir, "old.txt"), filepath.Join(filesDir, "new.txt")); err != nil {
		t.Fatalf("Link: %v", err)
	}
	if err := hostMove(filesDir, "old.txt", "new.txt"); err != nil {
		t.Fatalf("hostMove: %v", err)
	}
	if got := entryNames(t, filesDir); !slices.Equal(got, []string{"new.txt"}) {
		t.Errorf("names = %v, want [new.txt]", got)
	}
}
