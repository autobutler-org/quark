package files

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func captionOf(t *testing.T, q db.Querier, serial, relPath string) string {
	t.Helper()
	caption, err := q.GetPhotoCaption(context.Background(), db.GetPhotoCaptionParams{DeviceSerial: serial, RelPath: relPath})
	if errors.Is(err, sql.ErrNoRows) {
		return ""
	}
	if err != nil {
		t.Fatalf("GetPhotoCaption(%q, %q): %v", serial, relPath, err)
	}
	return caption
}

func caption(t *testing.T, q db.Querier, serial, relPath, text string) {
	t.Helper()
	if err := q.UpsertPhotoCaption(context.Background(), db.UpsertPhotoCaptionParams{
		DeviceSerial: serial, RelPath: relPath, Caption: text,
	}); err != nil {
		t.Fatalf("UpsertPhotoCaption(%q): %v", relPath, err)
	}
}

// TestMoveFileCarriesPhotoCaption: a caption travels with its photo when it
// is renamed, moved inside a folder, or moved to another device (#4176). A
// caption stored at a replaced destination was the old file's and goes; a
// prefix-sharing sibling keeps its own.
func TestMoveFileCarriesPhotoCaption(t *testing.T) {
	const usb = "USB-4176"
	ctx := context.Background()
	internal := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	drive := vfstest.NewMemVFS(vfs.FilesNamespace(usb))
	registry := vfs.NewRegistry()
	for serial, fsys := range map[string]vfs.VFS{"": internal, usb: drive} {
		if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace(serial)}, fsys); err != nil {
			t.Fatal(err)
		}
	}
	for _, p := range []string{"a.jpg", "b.jpg", "replaced.jpg", "trip/c.jpg", "trip/sub/d.jpg", "trips/e.jpg", "far.jpg"} {
		if err := internal.Write(ctx, p, strings.NewReader("x"), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	database := dbtest.NewDB(t)
	q := database.Queries
	caption(t, q, "", "a.jpg", "Grandma's 90th")
	caption(t, q, "", "replaced.jpg", "Old file")
	caption(t, q, "", "trip/c.jpg", "Harbour")
	caption(t, q, "", "trip/sub/d.jpg", "Lighthouse")
	caption(t, q, "", "trips/e.jpg", "Sibling")
	caption(t, q, "", "far.jpg", "Far away")

	for _, m := range []struct{ oldSerial, oldPath, newSerial, newPath string }{
		{"", "a.jpg", "", "renamed.jpg"},
		{"", "b.jpg", "", "replaced.jpg"},
		{"", "/trip", "", "2024/trip"},
		{"", "far.jpg", usb, "moved/far.jpg"},
	} {
		if err := MoveFile(MoveFileParams{
			Ctx: ctx, Registry: registry, EventBus: eventbus.New(), Database: database,
			OldDeviceSerial: m.oldSerial, OldFilePath: m.oldPath, NewDeviceSerial: m.newSerial, NewFilePath: m.newPath,
		}); err != nil {
			t.Fatalf("MoveFile(%q, %q): %v", m.oldPath, m.newPath, err)
		}
	}

	for _, c := range []struct{ serial, path, want string }{
		{"", "renamed.jpg", "Grandma's 90th"},
		{"", "a.jpg", ""},
		{"", "replaced.jpg", ""},
		{"", "2024/trip/c.jpg", "Harbour"},
		{"", "2024/trip/sub/d.jpg", "Lighthouse"},
		{"", "trip/c.jpg", ""},
		{"", "trips/e.jpg", "Sibling"},
		{usb, "moved/far.jpg", "Far away"},
		{"", "far.jpg", ""},
	} {
		if got := captionOf(t, q, c.serial, c.path); got != c.want {
			t.Errorf("caption of %q|%q = %q, want %q", c.serial, c.path, got, c.want)
		}
	}
}

// TestDeleteFilesForgetsPhotoCaption: a deleted photo, or a photo in a
// deleted folder, loses its caption row; a prefix-sharing sibling and the
// same path on another device keep theirs.
func TestDeleteFilesForgetsPhotoCaption(t *testing.T) {
	const serial = "USB-4176"
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	paths := []string{"keep.jpg", "gone.jpg", "trip/b.jpg", "trip/sub/c.jpg", "trips/d.jpg"}
	for _, p := range paths {
		full := filepath.Join(filesDir, p)
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte("x"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	database := dbtest.NewDB(t)
	q := database.Queries
	for _, p := range paths {
		caption(t, q, serial, p, "on "+p)
	}
	caption(t, q, "", "gone.jpg", "other device")

	if err := DeleteFiles(DeleteFilesParams{
		Registry:  usbRegistry(t, mountPoint, serial),
		EventBus:  eventbus.New(),
		Database:  database,
		RootDir:   "/",
		FilePaths: []string{"gone.jpg", "trip"},
		Serial:    serial,
	}); err != nil {
		t.Fatalf("DeleteFiles: %v", err)
	}

	captions := func() []string {
		return []string{
			captionOf(t, q, serial, "keep.jpg"),
			captionOf(t, q, serial, "trips/d.jpg"),
			captionOf(t, q, "", "gone.jpg"),
			captionOf(t, q, serial, "gone.jpg"),
			captionOf(t, q, serial, "trip/b.jpg"),
			captionOf(t, q, serial, "trip/sub/c.jpg"),
		}
	}
	want := []string{"on keep.jpg", "on trips/d.jpg", "other device", "", "", ""}
	deadline := time.Now().Add(5 * time.Second)
	for !reflect.DeepEqual(captions(), want) && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	if got := captions(); !reflect.DeepEqual(got, want) {
		t.Errorf("captions = %q, want %q", got, want)
	}
}
