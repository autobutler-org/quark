package storageutil

import (
	"os"
	"path/filepath"
	"testing"
)

func TestApplySimpleCategorization_CountsVersionHistoryOnItsOwn(t *testing.T) {
	mountPoint := t.TempDir()
	filesDir, err := GetFilesDirForDevice(mountPoint)
	if err != nil {
		t.Fatal(err)
	}
	write := func(rel string, size int) {
		full := filepath.Join(filesDir, filepath.FromSlash(rel))
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, make([]byte, size), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	write("docs/a.qdoc", 10)
	write("docs/"+VersionsDirName+"/a.qdoc/20261005T101530Z-3f9a0c1d.snap", 7)
	write("docs/"+VersionsDirName+"/a.qdoc/index.json", 3)

	d := Device{MountPoint: mountPoint}
	d.ApplySimpleCategorization()
	if d.Categories["versions"] != 10 || d.Categories["documents"] != 10 {
		t.Errorf("categories = %v, want 10 bytes of versions and 10 of documents", d.Categories)
	}
}
