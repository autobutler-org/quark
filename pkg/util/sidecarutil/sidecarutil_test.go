package sidecarutil_test

import (
	"context"
	"errors"
	"io"
	"path"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/sidecarutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func writeFile(t *testing.T, fsys vfs.VFS, p, body string) {
	t.Helper()
	if err := fsys.Write(context.Background(), p, strings.NewReader(body), vfs.WriteOptions{}); err != nil {
		t.Fatalf("write %s: %v", p, err)
	}
}

func readFile(t *testing.T, fsys vfs.VFS, p string) string {
	t.Helper()
	f, err := fsys.Open(context.Background(), p)
	if err != nil {
		t.Fatalf("open %s: %v", p, err)
	}
	defer f.Close()
	b, err := io.ReadAll(f)
	if err != nil {
		t.Fatalf("read %s: %v", p, err)
	}
	return string(b)
}

func TestCleanDirAndCleanPath(t *testing.T) {
	if got := sidecarutil.CleanDir(`/a\b/c/`); got != "a/b/c" {
		t.Errorf("CleanDir = %q, want a/b/c", got)
	}
	if got := sidecarutil.CleanDir("/"); got != "" {
		t.Errorf("CleanDir(/) = %q, want empty", got)
	}

	errBad := errors.New("bad path")
	if got, err := sidecarutil.CleanPath("/docs/note.qdoc", errBad); err != nil || got != "docs/note.qdoc" {
		t.Errorf("CleanPath valid = %q, %v", got, err)
	}
	for _, bad := range []string{"", "/", storageutil.VersionsDirName + "/a", "sub/" + storageutil.OriginalsDirName + "/a.jpg", ".trash/1/a.jpg"} {
		if _, err := sidecarutil.CleanPath(bad, errBad); !errors.Is(err, errBad) {
			t.Errorf("CleanPath(%q) = %v, want %v", bad, err, errBad)
		}
	}
}

func TestManager_LockSameKeyDoesNotDeadlock(t *testing.T) {
	m := sidecarutil.NewManager(sidecarutil.ManagerConfig{DirName: storageutil.OriginalsDirName})
	unlock := m.Lock("a/b.jpg", "a/b.jpg", "c/d.jpg")
	unlock()
}

func TestManager_FollowFileSidecar(t *testing.T) {
	ctx := context.Background()
	fsys := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	m := sidecarutil.NewManager(sidecarutil.ManagerConfig{
		DirName:       storageutil.OriginalsDirName,
		SidecarIsFile: true,
	})

	writeFile(t, fsys, "a/photo.jpg", "edited")
	writeFile(t, fsys, m.Path("a/photo.jpg"), "orig-a")
	writeFile(t, fsys, "b/moved.jpg", "edited")
	// Existing sidecar at destination should be replaced.
	writeFile(t, fsys, m.Path("b/moved.jpg"), "stale-b")

	// While old file still exists, Follow does nothing.
	moved, err := m.Follow(sidecarutil.FollowParams{Ctx: ctx, FS: fsys, OldPath: "a/photo.jpg", NewPath: "b/moved.jpg"})
	if err != nil || moved {
		t.Fatalf("Follow while old exists = %v, %v; want false, nil", moved, err)
	}

	// Remove old file, now Follow moves sidecar and cleans empty .quark-originals dir.
	if err := fsys.Delete(ctx, "a/photo.jpg", vfs.DeleteOptions{}); err != nil {
		t.Fatal(err)
	}
	moved, err = m.Follow(sidecarutil.FollowParams{Ctx: ctx, FS: fsys, OldPath: "a/photo.jpg", NewPath: "b/moved.jpg"})
	if err != nil || !moved {
		t.Fatalf("Follow = %v, %v; want true, nil", moved, err)
	}
	if got := readFile(t, fsys, m.Path("b/moved.jpg")); got != "orig-a" {
		t.Errorf("moved sidecar = %q, want orig-a", got)
	}
	if sidecarutil.Exists(ctx, fsys, path.Join("a", storageutil.OriginalsDirName)) {
		t.Error("empty old sidecar dir was not removed")
	}
}

func TestManager_FollowDirSidecarWithOnConflict(t *testing.T) {
	ctx := context.Background()
	fsys := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	var merged bool
	m := sidecarutil.NewManager(sidecarutil.ManagerConfig{
		DirName: storageutil.VersionsDirName,
		OnConflict: func(ctx context.Context, fsys vfs.VFS, from, into string) error {
			merged = true
			return sidecarutil.RemoveAll(ctx, fsys, from)
		},
	})

	writeFile(t, fsys, path.Join(m.Path("a.qdoc"), "index.json"), "{}")
	writeFile(t, fsys, "b.qdoc", "new")
	writeFile(t, fsys, path.Join(m.Path("b.qdoc"), "index.json"), "{}")

	moved, err := m.Follow(sidecarutil.FollowParams{Ctx: ctx, FS: fsys, OldPath: "a.qdoc", NewPath: "b.qdoc"})
	if err != nil || !moved || !merged {
		t.Fatalf("Follow with conflict = moved:%v merged:%v err:%v; want true, true, nil", moved, merged, err)
	}
}

func TestManager_SweepRespectsRestorable(t *testing.T) {
	ctx := context.Background()
	fsys := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	m := sidecarutil.NewManager(sidecarutil.ManagerConfig{DirName: storageutil.OriginalsDirName})

	writeFile(t, fsys, "dir/kept.jpg", "x")
	writeFile(t, fsys, m.Path("dir/kept.jpg"), "orig-kept")
	writeFile(t, fsys, m.Path("dir/trashed.jpg"), "orig-trashed")
	writeFile(t, fsys, m.Path("dir/purged.jpg"), "orig-purged")

	removed, err := m.Sweep(sidecarutil.SweepParams{
		Ctx:        ctx,
		FS:         fsys,
		Dir:        "dir",
		Restorable: func(p string) bool { return p == "dir/trashed.jpg" },
	})
	if err != nil {
		t.Fatalf("Sweep: %v", err)
	}
	if len(removed) != 1 || removed[0] != "dir/purged.jpg" {
		t.Errorf("removed = %v, want [dir/purged.jpg]", removed)
	}
	if !sidecarutil.Exists(ctx, fsys, m.Path("dir/kept.jpg")) {
		t.Error("kept sidecar was removed")
	}
	if !sidecarutil.Exists(ctx, fsys, m.Path("dir/trashed.jpg")) {
		t.Error("restorable sidecar was removed")
	}
	if sidecarutil.Exists(ctx, fsys, m.Path("dir/purged.jpg")) {
		t.Error("purged sidecar survived")
	}
}

func TestManager_WatchFollowsMoveAndRespectsInternalOnly(t *testing.T) {
	ctx := context.Background()
	reg := vfs.NewRegistry()
	internal := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	usb := vfstest.NewMemVFS(vfs.FilesNamespace("USB-1"))
	if err := reg.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, internal); err != nil {
		t.Fatal(err)
	}
	if err := reg.Register(vfs.Namespace{ID: vfs.FilesNamespace("USB-1")}, usb); err != nil {
		t.Fatal(err)
	}

	m := sidecarutil.NewManager(sidecarutil.ManagerConfig{
		DirName:       storageutil.OriginalsDirName,
		Subscriber:    "test-sidecar",
		LogPrefix:     "test-sidecar",
		InternalOnly:  true,
		SidecarIsFile: true,
	})
	watchCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	bus := eventbus.New()
	m.Watch(sidecarutil.WatchParams{Ctx: watchCtx, Bus: bus, Registry: reg})

	writeFile(t, internal, "b.jpg", "data")
	writeFile(t, internal, m.Path("a.jpg"), "orig-internal")
	writeFile(t, usb, "b.jpg", "data")
	writeFile(t, usb, m.Path("a.jpg"), "orig-usb")

	bus.Publish(eventbus.Event{Kind: eventbus.EventMove, Path: "a.jpg", NewPath: "b.jpg", DeviceSerial: "USB-1"})
	bus.Publish(eventbus.Event{Kind: eventbus.EventMove, Path: "a.jpg", NewPath: "b.jpg", DeviceSerial: ""})

	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		if sidecarutil.Exists(ctx, internal, m.Path("b.jpg")) {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	if !sidecarutil.Exists(ctx, internal, m.Path("b.jpg")) {
		t.Fatal("internal sidecar did not follow EventMove")
	}
	if sidecarutil.Exists(ctx, usb, m.Path("b.jpg")) {
		t.Fatal("InternalOnly watcher unexpectedly moved USB sidecar")
	}
}

// TestManager_CompanionsFollowAndSweep checks a companion moves with its
// sidecar, replaces the one beside the file the move replaced, and is swept
// with it once the file is gone (#4644).
func TestManager_CompanionsFollowAndSweep(t *testing.T) {
	ctx := context.Background()
	fsys := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	m := sidecarutil.NewManager(sidecarutil.ManagerConfig{
		DirName:       storageutil.OriginalsDirName,
		SidecarIsFile: true,
		Companions:    []string{".json"},
	})

	writeFile(t, fsys, m.Path("a/photo.jpg"), "orig")
	writeFile(t, fsys, m.Path("a/photo.jpg")+".json", "marks")
	writeFile(t, fsys, "b/moved.jpg", "edited")
	writeFile(t, fsys, m.Path("b/moved.jpg")+".json", "stale")

	moved, err := m.Follow(sidecarutil.FollowParams{Ctx: ctx, FS: fsys, OldPath: "a/photo.jpg", NewPath: "b/moved.jpg"})
	if err != nil || !moved {
		t.Fatalf("Follow = %v, %v; want true, nil", moved, err)
	}
	if got := readFile(t, fsys, m.Path("b/moved.jpg")+".json"); got != "marks" {
		t.Errorf("moved companion = %q, want marks", got)
	}
	if sidecarutil.Exists(ctx, fsys, path.Join("a", storageutil.OriginalsDirName)) {
		t.Error("the old sidecar folder was left behind")
	}

	// A companion whose sidecar is already gone is swept on its own.
	writeFile(t, fsys, m.Path("b/orphan.jpg")+".json", "marks")
	writeFile(t, fsys, m.Path("b/kept.jpg"), "orig")
	writeFile(t, fsys, m.Path("b/kept.jpg")+".json", "marks")
	writeFile(t, fsys, "b/kept.jpg", "edited")
	if err := fsys.Delete(ctx, "b/moved.jpg", vfs.DeleteOptions{}); err != nil {
		t.Fatal(err)
	}
	removed, err := m.Sweep(sidecarutil.SweepParams{Ctx: ctx, FS: fsys, Dir: "b"})
	if err != nil {
		t.Fatalf("Sweep: %v", err)
	}
	slices.Sort(removed)
	if strings.Join(removed, ",") != "b/moved.jpg,b/orphan.jpg" {
		t.Errorf("removed = %v, want [b/moved.jpg b/orphan.jpg]", removed)
	}
	for _, p := range []string{m.Path("b/moved.jpg"), m.Path("b/moved.jpg") + ".json", m.Path("b/orphan.jpg") + ".json"} {
		if sidecarutil.Exists(ctx, fsys, p) {
			t.Errorf("%s survived the sweep", p)
		}
	}
	if !sidecarutil.Exists(ctx, fsys, m.Path("b/kept.jpg")+".json") {
		t.Error("the companion of a photo still there was swept")
	}
}

// TestManager_FollowCompanionOnly verifies that a companion file without a
// primary sidecar (such as playback-only video edit instructions) follows its
// file on move and cleans up the old hidden directory (#4210).
func TestManager_FollowCompanionOnly(t *testing.T) {
	ctx := context.Background()
	fsys := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	m := sidecarutil.NewManager(sidecarutil.ManagerConfig{
		DirName:       storageutil.OriginalsDirName,
		SidecarIsFile: true,
		Companions:    []string{".json"},
	})

	writeFile(t, fsys, m.Path("a/clip.mp4")+".json", `{"version":1}`)
	writeFile(t, fsys, "b/renamed.mp4", "video-bytes")
	writeFile(t, fsys, m.Path("b/renamed.mp4"), "stale-orig")
	writeFile(t, fsys, m.Path("b/renamed.mp4")+".json", `{"stale":true}`)

	moved, err := m.Follow(sidecarutil.FollowParams{
		Ctx: ctx, FS: fsys, OldPath: "a/clip.mp4", NewPath: "b/renamed.mp4",
	})
	if err != nil || !moved {
		t.Fatalf("Follow = %v, %v; want true, nil", moved, err)
	}
	if got := readFile(t, fsys, m.Path("b/renamed.mp4")+".json"); got != `{"version":1}` {
		t.Errorf("moved companion = %q, want {\"version\":1}", got)
	}
	if sidecarutil.Exists(ctx, fsys, m.Path("b/renamed.mp4")) {
		t.Error("stale destination sidecar survived companion-only move")
	}
	if sidecarutil.Exists(ctx, fsys, path.Join("a", storageutil.OriginalsDirName)) {
		t.Error("empty old sidecar dir was not removed")
	}
}
