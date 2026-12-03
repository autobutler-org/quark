package backup

import (
	"context"
	"os"
	"path"
	"path/filepath"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// A saved edit keeps the photo's original in a hidden folder beside it
// (#4163). Every listing skips that folder, and a backup must not: the
// original is the only copy of the camera's bytes.
var editedPhotoFiles = map[string]string{
	"beach.jpg": "edited at the root",
	storageutil.OriginalsDirName + "/beach.jpg":                 "original at the root",
	"trip/day1/sunset.jpg":                                      "edited",
	"trip/day1/" + storageutil.OriginalsDirName + "/sunset.jpg": "original",
	"trip/plain.jpg":                                            "never edited",
	// A version store is history, pruned anyway, and stays out of a backup.
	"trip/" + storageutil.VersionsDirName + "/plain.jpg/1.snap": "old version",
}

func TestSnapshotBackup_ContainsASavedEditsOriginal(t *testing.T) {
	src := makeSource(t, "Pi Storage", "", editedPhotoFiles)
	target := makeTarget(t)
	job := newJob("TARGET")

	if err := SnapshotBackup(context.Background(), SnapshotBackupParams{
		TargetDeviceSerial: "TARGET",
		Job:                job,
	}, []SourceDevice{src}, target.VFS); err != nil {
		t.Fatalf("SnapshotBackup failed: %v", err)
	}

	run := filepath.Join(runHostDir(t, target), "Built-in storage")
	for rel, content := range editedPhotoFiles {
		full := filepath.Join(run, filepath.FromSlash(rel))
		if filepath.Base(filepath.Dir(filepath.Dir(full))) == storageutil.VersionsDirName {
			if _, err := os.Stat(full); err == nil {
				t.Errorf("the run holds a version store's %s", rel)
			}
			continue
		}
		assertFileContent(t, full, content)
	}
	if job.FilesCopied != 5 {
		t.Errorf("FilesCopied = %d, want the 3 photos and 2 originals", job.FilesCopied)
	}

	// The run's manifest lists the originals, so verifying the drive checks them.
	manifest, err := GenerateManifest(context.Background(), target.VFS, path.Join(BackupsDir, onlyRun(t, target).Folder))
	if err != nil {
		t.Fatal(err)
	}
	if _, ok := manifest.Files["Built-in storage/trip/day1/"+storageutil.OriginalsDirName+"/sunset.jpg"]; !ok {
		t.Errorf("the manifest leaves out the kept original: %v", manifest.Files)
	}
}

func TestSyncWorker_MirrorsASavedEditsOriginal(t *testing.T) {
	w, srcDir, dstDir := newTestSyncWorker(t)
	for rel, content := range editedPhotoFiles {
		writeTestFile(t, srcDir, rel, content)
	}
	original := "trip/day1/" + storageutil.OriginalsDirName + "/sunset.jpg"

	// A save publishes the photo's own path.
	w.syncPath(context.Background(), "trip/day1/sunset.jpg")
	if got := readTestFile(t, dstDir, original); got != "original" {
		t.Errorf("mirrored original = %q", got)
	}
	if got := readTestFile(t, dstDir, "trip/day1/sunset.jpg"); got != "edited" {
		t.Errorf("mirrored photo = %q", got)
	}

	// After missed events, the full pass carries the root's too.
	w.reconcile(context.Background())
	if got := readTestFile(t, dstDir, storageutil.OriginalsDirName+"/beach.jpg"); got != "original at the root" {
		t.Errorf("reconciled original = %q", got)
	}
	if _, err := os.Stat(filepath.Join(dstDir, "trip", storageutil.VersionsDirName)); err == nil {
		t.Error("the mirror holds a version store")
	}
}
