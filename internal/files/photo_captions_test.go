package files

import (
	"context"
	"database/sql"
	"errors"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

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

// TestPhotoCaptions_MoveAndDelete checks that captions travel with moved
// photos and are dropped when their photo or folder is deleted (#4176).
func TestPhotoCaptions_MoveAndDelete(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	q := database.Queries

	t.Run("move carries caption", func(t *testing.T) {
		const usb = "USB-4176"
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
	})

	t.Run("delete forgets caption", func(t *testing.T) {
		resetPhotoRows(t, database.Db)
		const serial = "USB-4176"
		mountPoint := t.TempDir()
		paths := []string{"keep.jpg", "gone.jpg", "trip/b.jpg", "trip/sub/c.jpg", "trips/d.jpg"}
		writeDiskFiles(t, filepath.Join(mountPoint, "quark", "data", "files"), paths...)
		for _, p := range paths {
			caption(t, q, serial, p, "on "+p)
		}
		caption(t, q, "", "gone.jpg", "other device")

		deleteFilesAndWait(t, DeleteFilesParams{
			Registry: usbRegistry(t, mountPoint, serial), EventBus: eventbus.New(), Database: database,
			RootDir: "/", FilePaths: []string{"gone.jpg", "trip"}, Serial: serial,
		})

		captions := []string{
			captionOf(t, q, serial, "keep.jpg"),
			captionOf(t, q, serial, "trips/d.jpg"),
			captionOf(t, q, "", "gone.jpg"),
			captionOf(t, q, serial, "gone.jpg"),
			captionOf(t, q, serial, "trip/b.jpg"),
			captionOf(t, q, serial, "trip/sub/c.jpg"),
		}
		if want := []string{"on keep.jpg", "on trips/d.jpg", "other device", "", "", ""}; !reflect.DeepEqual(captions, want) {
			t.Errorf("captions = %q, want %q", captions, want)
		}
	})
}
