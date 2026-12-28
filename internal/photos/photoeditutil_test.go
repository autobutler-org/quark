package photos

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/trash"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/sidecarutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// Content that http.DetectContentType reads as each format. The bytes after
// the signature tell one fixture from another.
const (
	jpegA = "\xff\xd8\xff\xe0 camera original"
	jpegB = "\xff\xd8\xff\xe0 first edit"
	jpegC = "\xff\xd8\xff\xe0 second edit"
	pngA  = "\x89PNG\r\n\x1a\n rendered as png"
)

type fakeDetector struct{ mountPoint string }

func (d fakeDetector) DetectDevices() ([]storageutil.Device, error) {
	return []storageutil.Device{{Name: "Disk", MountPoint: d.mountPoint, IsInternal: true}}, nil
}

// fixture is a EditStore over the production StorageService-backed files
// namespace, on a real directory.
type fixture struct {
	store    *EditStore
	fs       vfs.VFS
	registry vfs.Registry
	filesDir string
	ctx      context.Context
}

func newFixture(t *testing.T) *fixture {
	t.Helper()
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	if err := os.MkdirAll(filesDir, 0o755); err != nil {
		t.Fatal(err)
	}
	svc := storageutil.NewStorageService(fakeDetector{mountPoint: mountPoint})
	fsys := vfs.NewStorageServiceVFS(svc, "files")
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: "files"}, fsys); err != nil {
		t.Fatal(err)
	}
	return &fixture{store: NewEditStore(), fs: fsys, registry: registry, filesDir: filesDir, ctx: context.Background()}
}

func (f *fixture) write(t *testing.T, rel, content string) {
	t.Helper()
	full := filepath.Join(f.filesDir, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(full, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
}

func (f *fixture) read(t *testing.T, rel string) string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(f.filesDir, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func (f *fixture) sha(t *testing.T, rel string) string {
	t.Helper()
	sum := sha256.Sum256([]byte(f.read(t, rel)))
	return hex.EncodeToString(sum[:])
}

func (f *fixture) exists(rel string) bool {
	_, err := os.Stat(filepath.Join(f.filesDir, filepath.FromSlash(rel)))
	return err == nil
}

func (f *fixture) save(t *testing.T, p, content string) SaveEditResult {
	t.Helper()
	res, err := f.store.Save(SaveEditParams{Ctx: f.ctx, FS: f.fs, Path: p, Content: strings.NewReader(content)})
	if err != nil {
		t.Fatalf("Save(%s): %v", p, err)
	}
	return res
}

func (f *fixture) original(t *testing.T, p string) string {
	t.Helper()
	res, err := Original(OriginalParams{Ctx: f.ctx, FS: f.fs, Path: p})
	if err != nil {
		t.Fatalf("Original(%s): %v", p, err)
	}
	return res.Path
}

// The acceptance criterion: after Save the photo holds the edit, and Revert
// restores a file whose SHA-256 equals the original's.
func TestSaveThenRevert_RestoresTheOriginalBytes(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.write(t, "trip/beach.jpg", jpegA)
	before := f.sha(t, "trip/beach.jpg")

	if got := f.original(t, "trip/beach.jpg"); got != "" {
		t.Fatalf("an unedited photo reports an original at %q", got)
	}
	if res := f.save(t, "trip/beach.jpg", jpegB); !res.KeptOriginal {
		t.Error("the first save did not report keeping the original")
	}
	if got := f.read(t, "trip/beach.jpg"); got != jpegB {
		t.Fatalf("photo = %q, want the edit", got)
	}
	kept := "trip/" + storageutil.OriginalsDirName + "/beach.jpg"
	if got := f.original(t, "trip/beach.jpg"); got != kept {
		t.Fatalf("original = %q, want %q", got, kept)
	}
	if f.sha(t, kept) != before {
		t.Fatal("the kept original is not the photo's bytes from before the save")
	}

	if err := f.store.Revert(RevertParams{Ctx: f.ctx, FS: f.fs, Path: "trip/beach.jpg"}); err != nil {
		t.Fatalf("Revert: %v", err)
	}
	if f.sha(t, "trip/beach.jpg") != before {
		t.Fatal("the reverted photo's SHA-256 differs from the original's")
	}
	if f.exists("trip/" + storageutil.OriginalsDirName) {
		t.Error("a revert left the originals folder behind")
	}
	if err := f.store.Revert(RevertParams{Ctx: f.ctx, FS: f.fs, Path: "trip/beach.jpg"}); !errors.Is(err, ErrNoOriginal) {
		t.Errorf("a second revert = %v, want ErrNoOriginal", err)
	}
}

// A second save replaces the photo again and leaves the first original, the
// camera's, as the one Revert goes back to.
func TestSave_KeepsTheFirstOriginal(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.write(t, "beach.jpg", jpegA)
	f.save(t, "beach.jpg", jpegB)
	if res := f.save(t, "beach.jpg", jpegC); res.KeptOriginal {
		t.Error("the second save reported keeping an original")
	}
	if got := f.read(t, "beach.jpg"); got != jpegC {
		t.Fatalf("photo = %q, want the second edit", got)
	}
	if got := f.read(t, OriginalPath("beach.jpg")); got != jpegA {
		t.Fatalf("kept original = %q, want the camera original", got)
	}
}

// A revert moves the modified time forward: the thumbnail cache and the
// backup mirror both take an older time to mean nothing changed.
func TestRevert_DoesNotMoveTheModifiedTimeBack(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.write(t, "beach.jpg", jpegA)
	old := time.Now().Add(-48 * time.Hour)
	if err := os.Chtimes(filepath.Join(f.filesDir, "beach.jpg"), old, old); err != nil {
		t.Fatal(err)
	}
	f.save(t, "beach.jpg", jpegB)
	edited, err := f.fs.Stat(f.ctx, "beach.jpg")
	if err != nil {
		t.Fatal(err)
	}
	if err := f.store.Revert(RevertParams{Ctx: f.ctx, FS: f.fs, Path: "beach.jpg"}); err != nil {
		t.Fatal(err)
	}
	reverted, err := f.fs.Stat(f.ctx, "beach.jpg")
	if err != nil {
		t.Fatal(err)
	}
	if reverted.ModTime.Before(edited.ModTime) {
		t.Errorf("reverted mtime %v is older than the edit's %v", reverted.ModTime, edited.ModTime)
	}
}

func TestSave_RefusesWhatItCannotPutInThePhotosPlace(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.write(t, "beach.jpg", jpegA)
	f.write(t, "phone.heic", "not decoded here")
	if err := f.fs.MkdirAll(f.ctx, "folder.jpg"); err != nil {
		t.Fatal(err)
	}
	cases := []struct {
		name    string
		path    string
		content string
		want    error
	}{
		{"another format", "beach.jpg", pngA, ErrFormatMismatch},
		{"a jpeg over a heic", "phone.heic", jpegB, ErrFormatMismatch},
		{"not an image", "beach.jpg", "just text", ErrUnsupportedFormat},
		{"empty", "beach.jpg", "", ErrUnsupportedFormat},
		{"a missing photo", "gone.jpg", jpegB, ErrNotFound},
		{"a folder", "folder.jpg", jpegB, ErrNotFound},
		{"the root", "", jpegB, ErrInvalidPath},
		{"a kept original", OriginalPath("beach.jpg"), jpegB, ErrInvalidPath},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			_, err := f.store.Save(SaveEditParams{Ctx: f.ctx, FS: f.fs, Path: tc.path, Content: strings.NewReader(tc.content)})
			if !errors.Is(err, tc.want) {
				t.Fatalf("Save = %v, want %v", err, tc.want)
			}
		})
	}
	if got := f.read(t, "beach.jpg"); got != jpegA {
		t.Errorf("a refused save changed the photo to %q", got)
	}
	if f.exists(storageutil.OriginalsDirName) {
		t.Error("a refused save left an originals folder behind")
	}
}

// The acceptance criterion: after Save as copy the original's SHA-256 is
// unchanged and a new file holds the edit.
func TestSaveCopy_WritesANewFileAndLeavesThePhotoAlone(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.write(t, "trip/beach.jpg", jpegA)
	before := f.sha(t, "trip/beach.jpg")
	saveCopy := func(content, destDir string) string {
		t.Helper()
		res, err := f.store.SaveCopy(SaveCopyParams{
			Ctx: f.ctx, FS: f.fs, Path: "trip/beach.jpg", DestDir: destDir, Content: strings.NewReader(content),
		})
		if err != nil {
			t.Fatalf("SaveCopy: %v", err)
		}
		if got := f.read(t, res.Path); got != content {
			t.Fatalf("%s = %q, want the edit", res.Path, got)
		}
		return res.Path
	}

	for i, want := range []string{"trip/beach (edited).jpg", "trip/beach (edited) (1).jpg", "trip/beach (edited) (2).jpg"} {
		if got := saveCopy(jpegB, ""); got != want {
			t.Fatalf("copy %d landed at %q, want %q", i, got, want)
		}
	}
	// Content in another format takes that format's extension.
	if got := saveCopy(pngA, ""); got != "trip/beach (edited).png" {
		t.Errorf("a png copy landed at %q", got)
	}
	if got := saveCopy(jpegB, "picked/folder"); got != "picked/folder/beach (edited).jpg" {
		t.Errorf("a copy to a picked folder landed at %q", got)
	}
	if got := saveCopy(jpegB, "/"); got != "beach (edited).jpg" {
		t.Errorf("a copy to the root landed at %q", got)
	}

	if f.sha(t, "trip/beach.jpg") != before {
		t.Error("Save as copy changed the original's SHA-256")
	}
	if got := f.original(t, "trip/beach.jpg"); got != "" {
		t.Errorf("Save as copy kept an original at %q", got)
	}
	if _, err := f.store.SaveCopy(SaveCopyParams{
		Ctx: f.ctx, FS: f.fs, Path: "trip/beach.jpg", DestDir: storageutil.OriginalsDirName, Content: strings.NewReader(jpegB),
	}); !errors.Is(err, ErrInvalidPath) {
		t.Errorf("a copy into the originals folder = %v, want ErrInvalidPath", err)
	}
}

func TestSaveAndRevert_PublishTheChange(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	bus := eventbus.New()
	events, _ := bus.Subscribe("test")
	f.write(t, "beach.jpg", jpegA)
	next := func() eventbus.Event {
		t.Helper()
		select {
		case evt := <-events:
			return evt
		case <-time.After(5 * time.Second):
			t.Fatal("no event was published")
			return eventbus.Event{}
		}
	}

	if _, err := f.store.Save(SaveEditParams{Ctx: f.ctx, FS: f.fs, Bus: bus, Serial: "S1", Path: "beach.jpg", Content: strings.NewReader(jpegB)}); err != nil {
		t.Fatal(err)
	}
	if evt := next(); evt.Kind != eventbus.EventUpload || evt.Path != "beach.jpg" || evt.DeviceSerial != "S1" {
		t.Errorf("save published %+v", evt)
	}
	if _, err := f.store.SaveCopy(SaveCopyParams{Ctx: f.ctx, FS: f.fs, Bus: bus, Path: "beach.jpg", Content: strings.NewReader(jpegB)}); err != nil {
		t.Fatal(err)
	}
	if evt := next(); evt.Kind != eventbus.EventUpload || evt.Path != "beach (edited).jpg" {
		t.Errorf("save as copy published %+v", evt)
	}
	if err := f.store.Revert(RevertParams{Ctx: f.ctx, FS: f.fs, Bus: bus, Path: "beach.jpg"}); err != nil {
		t.Fatal(err)
	}
	if evt := next(); evt.Kind != eventbus.EventUpload || evt.Path != "beach.jpg" {
		t.Errorf("revert published %+v", evt)
	}
}

// Every listing hides the kept original: it is not a second photo.
func TestOriginal_IsHiddenFromListingsAndWalks(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.write(t, "trip/beach.jpg", jpegA)
	f.save(t, "trip/beach.jpg", jpegB)

	entries, err := f.fs.List(f.ctx, "trip", nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(entries) != 1 || entries[0].Name != "beach.jpg" {
		t.Errorf("listing = %+v, want only beach.jpg", entries)
	}
	var walked []string
	if err := vfs.Walk(f.ctx, f.fs, "", func(fi vfs.FileInfo) error {
		walked = append(walked, fi.Path)
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(strings.Join(walked, "\n"), storageutil.OriginalsDirName) {
		t.Errorf("a walk visited the originals folder: %v", walked)
	}
}

func TestFollow(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.write(t, "a.jpg", jpegA)
	f.save(t, "a.jpg", jpegB)
	follow := func(from, to string) bool {
		t.Helper()
		res, err := f.store.Follow(FollowParams{Ctx: f.ctx, FS: f.fs, OldPath: from, NewPath: to})
		if err != nil {
			t.Fatalf("Follow(%s, %s): %v", from, to, err)
		}
		return res.Moved
	}

	// The photo has not moved: its original stays.
	f.write(t, "elsewhere.jpg", jpegC)
	if follow("a.jpg", "elsewhere.jpg") {
		t.Fatal("an original followed a photo that never moved")
	}

	// The destination held an edited photo of its own, which the move replaced.
	f.write(t, "dir/b.jpg", jpegC)
	f.save(t, "dir/b.jpg", jpegC)
	if err := f.fs.Move(f.ctx, "a.jpg", "dir/b.jpg"); err != nil {
		t.Fatal(err)
	}
	if !follow("a.jpg", "dir/b.jpg") {
		t.Fatal("the original did not follow its photo")
	}
	if got := f.read(t, OriginalPath("dir/b.jpg")); got != jpegA {
		t.Errorf("original beside the moved photo = %q, want the moved photo's", got)
	}
	if f.exists(storageutil.OriginalsDirName) {
		t.Error("the emptied originals folder was left behind")
	}
	if err := f.store.Revert(RevertParams{Ctx: f.ctx, FS: f.fs, Path: "dir/b.jpg"}); err != nil {
		t.Fatalf("Revert after a move: %v", err)
	}
	if got := f.read(t, "dir/b.jpg"); got != jpegA {
		t.Errorf("reverted photo = %q, want the camera original", got)
	}
}

// Watch subscribes and moves an original when its photo moves.
func TestWatch_FollowsAMove(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	bus := eventbus.New()
	f.store.Watch(WatchParams{Bus: bus, Registry: f.registry})

	f.write(t, "a.jpg", jpegA)
	f.save(t, "a.jpg", jpegB)
	if err := f.fs.Move(f.ctx, "a.jpg", "dir/b.jpg"); err != nil {
		t.Fatal(err)
	}
	bus.Publish(eventbus.Event{Kind: eventbus.EventMove, Path: "a.jpg", NewPath: "dir/b.jpg"})
	deadline := time.Now().Add(5 * time.Second)
	for f.original(t, "dir/b.jpg") == "" {
		if time.Now().After(deadline) {
			t.Fatal("the original did not follow the move")
		}
		time.Sleep(10 * time.Millisecond)
	}
}

// The real delete path, in the order DeleteFiles publishes it: trashing keeps
// the original for a restore, and it goes once the trash is emptied. Events
// are handed over directly so each step can be checked after it.
func TestWatch_KeepsTheOriginalInTheTrashAndDropsItAfter(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	params := sidecarutil.WatchParams{Registry: f.registry}
	handle := func(evt eventbus.Event) { f.store.sidecar.HandleEvent(params, evt) }

	f.write(t, "dir/b.jpg", jpegA)
	f.write(t, "dir/kept.jpg", jpegA)
	f.save(t, "dir/b.jpg", jpegB)
	f.save(t, "dir/kept.jpg", jpegB)

	if _, err := f.fs.(vfs.Trasher).Trash(f.ctx, []string{"dir/b.jpg"}, vfs.TrashOptions{}); err != nil {
		t.Fatal(err)
	}
	handle(eventbus.Event{Kind: eventbus.EventTrashChanged})
	handle(eventbus.Event{Kind: eventbus.EventDelete, Path: "dir/b.jpg"})
	handle(eventbus.Event{Kind: eventbus.EventTrashChanged})
	if !f.exists(OriginalPath("dir/b.jpg")) {
		t.Fatal("trashing the photo removed its original")
	}

	if _, err := trash.Empty(trash.EmptyParams{Device: trash.Device{Registry: f.registry}}); err != nil {
		t.Fatal(err)
	}
	handle(eventbus.Event{Kind: eventbus.EventTrashChanged})
	if f.exists(OriginalPath("dir/b.jpg")) {
		t.Error("the original outlived its photo leaving the trash")
	}
	if !f.exists(OriginalPath("dir/kept.jpg")) {
		t.Error("a sweep removed the original of a photo that still exists")
	}
}

// A photo's kept marks (#4644) live and die with its original: kept while
// the photo waits in the trash, removed once it leaves the trash for good.
func TestWatch_DropsTheInstructionsWithTheOriginal(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	params := sidecarutil.WatchParams{Registry: f.registry}
	handle := func(evt eventbus.Event) { f.store.sidecar.HandleEvent(params, evt) }
	marks := &EditInstructions{Markup: &Markup{Marks: []MarkupMark{{
		Tool: MarkupPen, Points: []MarkupPoint{{X: 0.5, Y: 0.5}}, Width: 0.01,
	}}}}

	f.write(t, "dir/b.jpg", jpegA)
	if _, err := f.store.Save(SaveEditParams{
		Ctx: f.ctx, FS: f.fs, Path: "dir/b.jpg", Content: strings.NewReader(jpegB), Instructions: marks,
	}); err != nil {
		t.Fatal(err)
	}
	kept, err := f.store.Instructions(InstructionsParams{Ctx: f.ctx, FS: f.fs, Path: "dir/b.jpg"})
	if err != nil || kept.Instructions == nil || len(kept.Instructions.Markup.Marks) != 1 {
		t.Fatalf("Instructions = %+v, %v; want the saved marks", kept, err)
	}

	if _, err := f.fs.(vfs.Trasher).Trash(f.ctx, []string{"dir/b.jpg"}, vfs.TrashOptions{}); err != nil {
		t.Fatal(err)
	}
	handle(eventbus.Event{Kind: eventbus.EventDelete, Path: "dir/b.jpg"})
	handle(eventbus.Event{Kind: eventbus.EventTrashChanged})
	if !f.exists(InstructionsPath("dir/b.jpg")) {
		t.Fatal("trashing the photo removed its instructions")
	}
	if _, err := trash.Empty(trash.EmptyParams{Device: trash.Device{Registry: f.registry}}); err != nil {
		t.Fatal(err)
	}
	handle(eventbus.Event{Kind: eventbus.EventTrashChanged})
	if f.exists(InstructionsPath("dir/b.jpg")) || f.exists(OriginalPath("dir/b.jpg")) {
		t.Error("the instructions outlived their photo leaving the trash")
	}
}

// Instructions describe the photo only as the save left it: a photo written
// since by anything else carries none.
func TestInstructions_StaleOnceThePhotoChanges(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.write(t, "a.jpg", jpegA)
	if _, err := f.store.Save(SaveEditParams{
		Ctx: f.ctx, FS: f.fs, Path: "a.jpg", Content: strings.NewReader(jpegB),
		Instructions: &EditInstructions{Markup: &Markup{}},
	}); err != nil {
		t.Fatal(err)
	}
	f.write(t, "a.jpg", jpegC)
	kept, err := f.store.Instructions(InstructionsParams{Ctx: f.ctx, FS: f.fs, Path: "a.jpg"})
	if err != nil || kept.Instructions != nil {
		t.Fatalf("Instructions of a photo changed since = %+v, %v; want none", kept, err)
	}
}
