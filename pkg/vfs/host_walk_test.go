package vfs

import (
	"context"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

func seedTree(t *testing.T, root string, rel ...string) {
	t.Helper()
	for _, r := range rel {
		full := filepath.Join(root, filepath.FromSlash(r))
		if strings.HasSuffix(r, "/") {
			if err := os.MkdirAll(full, 0755); err != nil {
				t.Fatalf("mkdir %s: %v", full, err)
			}
			continue
		}
		if err := os.MkdirAll(filepath.Dir(full), 0755); err != nil {
			t.Fatalf("mkdir %s: %v", filepath.Dir(full), err)
		}
		if err := os.WriteFile(full, []byte(r), 0644); err != nil {
			t.Fatalf("write %s: %v", full, err)
		}
	}
}

func collectWalk(t *testing.T, root string) []walkedFile {
	t.Helper()
	var got []walkedFile
	err := hostWalkDir(context.Background(), root, "dev", "/data", "SERIAL",
		func(f walkedFile) error {
			got = append(got, f)
			return nil
		},
	)
	if err != nil {
		t.Fatalf("hostWalkDir: %v", err)
	}
	return got
}

func relPaths(files []walkedFile) []string {
	out := make([]string, 0, len(files))
	for _, f := range files {
		out = append(out, f.RelPath)
	}
	sort.Strings(out)
	return out
}

// The core of #1605: nested files must be reachable. hostListDir, which this
// replaces at every recursive call site, only ever saw the top level.
func TestHostWalkDir_ReachesNestedFiles(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	seedTree(t, root, "top.txt", "sub/deep.qdoc", "sub/nested/deeper.txt", "empty/")

	got := relPaths(collectWalk(t, root))
	want := []string{"empty", "sub", "sub/deep.qdoc", "sub/nested", "sub/nested/deeper.txt", "top.txt"}
	if strings.Join(got, ",") != strings.Join(want, ",") {
		t.Errorf("walk\n got: %v\nwant: %v", got, want)
	}
}

func TestHostWalkDir_RelPathIsSlashSeparatedAndRootRelative(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	seedTree(t, root, "a/b/c.txt")

	for _, f := range collectWalk(t, root) {
		if strings.HasPrefix(f.RelPath, "/") {
			t.Errorf("RelPath should be relative, got %q", f.RelPath)
		}
		if strings.Contains(f.RelPath, "\\") {
			t.Errorf("RelPath should be slash-separated, got %q", f.RelPath)
		}
		if !strings.HasPrefix(f.Info.FullPath, root) {
			t.Errorf("FullPath %q escaped the walk root %q", f.Info.FullPath, root)
		}
	}
}

func TestHostWalkDir_DoesNotVisitTheRoot(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	seedTree(t, root, "only.txt")

	for _, f := range collectWalk(t, root) {
		if f.RelPath == "." || f.RelPath == "" {
			t.Errorf("walk visited the root itself: %+v", f)
		}
	}
}

func TestHostWalkDir_CarriesDeviceMetadata(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	seedTree(t, root, "sub/deep.txt")

	for _, f := range collectWalk(t, root) {
		if f.Info.DeviceName != "dev" || f.Info.DevicePath != "/data" || f.Info.DeviceSerial != "SERIAL" {
			t.Errorf("device metadata not propagated: %+v", f.Info)
		}
	}
}

// fs.SkipAll is how a bounded caller stops a walk over a large library instead
// of materializing every file first.
func TestHostWalkDir_SkipAllStopsTheWalk(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	seedTree(t, root, "a.txt", "b.txt", "c.txt", "sub/d.txt")

	var seen int
	err := hostWalkDir(context.Background(), root, "dev", "", "",
		func(walkedFile) error {
			seen++
			if seen == 2 {
				return fs.SkipAll
			}
			return nil
		},
	)
	if err != nil {
		t.Fatalf("fs.SkipAll should end the walk cleanly, got %v", err)
	}
	if seen != 2 {
		t.Errorf("expected the walk to stop after 2 entries, saw %d", seen)
	}
}

func TestHostWalkDir_SkipDirSkipsSubtree(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	seedTree(t, root, "keep.txt", "pruned/hidden.txt", "pruned/deeper/also.txt")

	var seen []string
	err := hostWalkDir(context.Background(), root, "dev", "", "",
		func(f walkedFile) error {
			if f.RelPath == "pruned" {
				return fs.SkipDir
			}
			seen = append(seen, f.RelPath)
			return nil
		},
	)
	if err != nil {
		t.Fatalf("hostWalkDir: %v", err)
	}
	sort.Strings(seen)
	if strings.Join(seen, ",") != "keep.txt" {
		t.Errorf("SkipDir should have pruned the subtree, saw %v", seen)
	}
}

func TestHostWalkDir_VisitErrorStopsAndPropagates(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	seedTree(t, root, "a.txt", "b.txt")

	sentinel := errors.New("stop here")
	err := hostWalkDir(context.Background(), root, "dev", "", "",
		func(walkedFile) error { return sentinel },
	)
	if !errors.Is(err, sentinel) {
		t.Errorf("expected the visit error to propagate, got %v", err)
	}
}

func TestHostWalkDir_MissingDirReportsPathNotFound(t *testing.T) {
	t.Parallel()
	err := hostWalkDir(
		context.Background(), filepath.Join(t.TempDir(), "nope"), "dev", "", "",
		func(walkedFile) error { return nil },
	)
	if !errors.Is(err, storageutil.ErrPathNotFound) {
		t.Errorf("expected ErrPathNotFound, got %v", err)
	}
}

// A recursive walk over a large library has to be cancellable.
func TestHostWalkDir_HonorsContextCancellation(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	seedTree(t, root, "a.txt", "b.txt", "c.txt")

	ctx, cancel := context.WithCancel(context.Background())
	cancel()

	err := hostWalkDir(ctx, root, "dev", "", "",
		func(walkedFile) error {
			t.Error("visit should not be called after cancellation")
			return nil
		},
	)
	if !errors.Is(err, context.Canceled) {
		t.Errorf("expected context.Canceled, got %v", err)
	}
}

// Symlinks are reported but never followed, so the walk cannot escape the root
// or loop — the same containment the single-level listing has.
func TestHostWalkDir_DoesNotFollowSymlinks(t *testing.T) {
	t.Parallel()
	outside := t.TempDir()
	seedTree(t, outside, "secret.txt")

	root := t.TempDir()
	seedTree(t, root, "inside.txt")
	if err := os.Symlink(outside, filepath.Join(root, "escape")); err != nil {
		t.Skipf("symlinks unavailable: %v", err)
	}

	for _, f := range collectWalk(t, root) {
		if strings.Contains(f.RelPath, "secret.txt") {
			t.Errorf("walk followed a symlink out of the root: %q", f.RelPath)
		}
	}
}

// A self-referential symlink must not hang the walk.
func TestHostWalkDir_SurvivesSymlinkLoop(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	seedTree(t, root, "sub/file.txt")
	if err := os.Symlink(root, filepath.Join(root, "sub", "loop")); err != nil {
		t.Skipf("symlinks unavailable: %v", err)
	}

	got := collectWalk(t, root)
	if len(got) == 0 {
		t.Error("expected entries from a tree containing a symlink loop")
	}
}

// #1828: an upload's temp file and the trash must not surface in either
// listing, while a user's own dotfile still does.
func TestListingsSkipInternalEntriesButNotDotfiles(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	seedTree(t, root, ".vfs-write-123", ".trash/gone.txt", ".env", "docs/.vfs-write-9", "docs/a.txt")

	if got, want := strings.Join(relPaths(collectWalk(t, root)), ","), ".env,docs,docs/a.txt"; got != want {
		t.Errorf("hostWalkDir visited %s, want %s", got, want)
	}

	files, err := hostListDir(root, "dev", "/data", "SERIAL", false)
	if err != nil {
		t.Fatalf("hostListDir: %v", err)
	}
	names := make([]string, 0, len(files))
	for _, f := range files {
		names = append(names, f.Name())
	}
	if got, want := strings.Join(names, ","), "docs/,.env"; got != want {
		t.Errorf("hostListDir listed %s, want %s", got, want)
	}
}

// A single-level listing puts folders before files, and sizes a folder by
// everything under it unless told to skip that walk (#2759).
func TestHostListDir_FoldersFirst(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	seedTree(t, root, "file1.txt", "file2.txt", "subdir/a.txt", "subdir/deep/b.txt")

	files, err := hostListDir(root, "TestDevice", "/test", "", false)
	if err != nil {
		t.Fatalf("hostListDir: %v", err)
	}
	if len(files) != 3 {
		t.Fatalf("got %d entries, want 3", len(files))
	}
	if !files[0].IsDir() {
		t.Error("want the folder first")
	}
	if want := int64(len("subdir/a.txt") + len("subdir/deep/b.txt")); files[0].Size() != want {
		t.Errorf("folder size %d, want %d", files[0].Size(), want)
	}

	skipped, err := hostListDir(root, "TestDevice", "/test", "", true)
	if err != nil {
		t.Fatalf("hostListDir: %v", err)
	}
	if !skipped[0].IsDir() || skipped[0].Size() != 0 {
		t.Errorf("with SkipFolderSizes the folder reports %d, want 0", skipped[0].Size())
	}
}

// A file's version store (#1173) is Quark's bookkeeping, not the user's: the
// folder listing and the recursive walk every by-type and recent view uses
// both skip it, while the file it versions stays visible. The file-name
// index skips it too (indexutil.TestBuildPopulatesIndex).
func TestVersionStoreIsHidden(t *testing.T) {
	t.Parallel()
	if !storageutil.IsInternalName(storageutil.VersionsDirName) {
		t.Fatalf("IsInternalName(%q) = false, want true", storageutil.VersionsDirName)
	}
	filesDir := t.TempDir()
	seedTree(t, filesDir,
		"docs/pitch.qslide",
		"docs/"+storageutil.VersionsDirName+"/pitch.qslide/20261005T101530Z-3f9a0c1d.snap",
		"docs/"+storageutil.VersionsDirName+"/pitch.qslide/index.json",
	)

	listed, err := hostListDir(filepath.Join(filesDir, "docs"), "versions", filesDir, "", false)
	if err != nil {
		t.Fatal(err)
	}
	if len(listed) != 1 || listed[0].Name() != "pitch.qslide" {
		t.Errorf("docs listing has %d entries, want only pitch.qslide", len(listed))
	}
	var walked []string
	for _, f := range collectWalk(t, filesDir) {
		if !f.Info.IsDir() {
			walked = append(walked, f.RelPath)
		}
	}
	if len(walked) != 1 || walked[0] != "docs/pitch.qslide" {
		t.Errorf("walk = %v, want only docs/pitch.qslide", walked)
	}
}

// A files directory that is itself a symlink (a shared mount linked into the
// data directory, #2971) is walked through: filepath.WalkDir alone stops at a
// symlinked root, so every backfill saw an empty library while List, which
// follows it, did not. Paths stay under the link, not its target.
func TestHostWalkDir_FollowsASymlinkedRoot(t *testing.T) {
	t.Parallel()
	target := t.TempDir()
	seedTree(t, target, "sub/song.mp3")
	root := filepath.Join(t.TempDir(), "files")
	if err := os.Symlink(target, root); err != nil {
		t.Fatal(err)
	}

	got := collectWalk(t, root)
	if paths := relPaths(got); strings.Join(paths, ",") != "sub,sub/song.mp3" {
		t.Fatalf("walk through a symlinked root got %v, want [sub sub/song.mp3]", paths)
	}
	for _, f := range got {
		if want := filepath.Join(root, filepath.FromSlash(f.RelPath)); f.Info.FullPath != want {
			t.Errorf("%s: FullPath %s, want %s", f.RelPath, f.Info.FullPath, want)
		}
	}
}
