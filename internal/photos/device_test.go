package photos_test

import (
	"context"
	"errors"
	"io"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

const usbSerial = "USB-1"

// twoDevices is a registry holding the internal drive and one USB drive, each
// a MemVFS with the given files.
func twoDevices(t *testing.T, internal, usb map[string]string) vfs.Registry {
	t.Helper()
	registry := vfs.NewRegistry()
	for serial, files := range map[string]map[string]string{"": internal, usbSerial: usb} {
		fsys := vfstest.NewMemVFS(vfs.FilesNamespace(serial))
		for p, content := range files {
			if err := fsys.Write(context.Background(), p, strings.NewReader(content), vfs.WriteOptions{}); err != nil {
				t.Fatal(err)
			}
		}
		if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace(serial)}, fsys); err != nil {
			t.Fatal(err)
		}
	}
	return registry
}

// TestMetadata_ReadsTheDevicesFile: a photo's metadata used to be read from
// the internal drive whatever its serial (#2645), so a USB photo reported the
// size, date and Live Photo of whatever the internal drive held at that path.
func TestMetadata_ReadsTheDevicesFile(t *testing.T) {
	t.Parallel()
	registry := twoDevices(t,
		map[string]string{"trip/a.jpg": "internal"},
		map[string]string{"trip/a.jpg": "the usb drive's photo", "trip/a.MOV": "video"},
	)
	database := dbtest.NewDB(t)
	params := photos.MetadataParams{
		Ctx: context.Background(), Queries: database.Queries, Registry: registry, RelPath: "trip/a.jpg",
	}

	params.Serial = usbSerial
	usb, err := photos.Metadata(params)
	if err != nil {
		t.Fatal(err)
	}
	if usb.FileSize != int64(len("the usb drive's photo")) || usb.LivePhotoVideoPath != "trip/a.MOV" {
		t.Errorf("usb metadata = size %d, live %q; want the usb drive's file", usb.FileSize, usb.LivePhotoVideoPath)
	}
	if time.Since(time.Unix(usb.MTime, 0)) > time.Hour {
		t.Errorf("usb mtime = %d, want the file's", usb.MTime)
	}

	params.Serial = ""
	internal, err := photos.Metadata(params)
	if err != nil {
		t.Fatal(err)
	}
	if internal.FileSize != int64(len("internal")) || internal.LivePhotoVideoPath != "" {
		t.Errorf("internal metadata = size %d, live %q; want the internal drive's file", internal.FileSize, internal.LivePhotoVideoPath)
	}
}

func TestMetadata_Errors(t *testing.T) {
	t.Parallel()
	registry := twoDevices(t, map[string]string{"a.jpg": "x"}, nil)
	database := dbtest.NewDB(t)
	cases := []struct {
		name, serial, relPath string
		want                  error
	}{
		{"missing file", "", "gone.jpg", storageutil.ErrPathNotFound},
		// An unplugged drive's photo is missing, not the internal drive's.
		{"unknown device", "UNPLUGGED", "a.jpg", storageutil.ErrPathNotFound},
		{"the root", "", "/", photos.ErrInvalidRelPath},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			_, err := photos.Metadata(photos.MetadataParams{
				Ctx: context.Background(), Queries: database.Queries, Registry: registry,
				Serial: tc.serial, RelPath: tc.relPath,
			})
			if !errors.Is(err, tc.want) {
				t.Errorf("err = %v, want %v", err, tc.want)
			}
		})
	}
}

// TestListPhotos_MarksLivePhotos checks that a VFS listing marks Live Photos
// when a companion video sits beside the image in the same folder.
func TestListPhotos_MarksLivePhotos(t *testing.T) {
	t.Parallel()
	registry := twoDevices(t,
		map[string]string{"a.HEIC": "x", "a.mov": "v", "b.jpg": "x", "c.png": "x", "c.mov": "v", "d/e.jpg": "x"},
		map[string]string{"e.jpg": "x", "d/e.MOV": "v"},
	)
	page, err := photos.ListPhotos(photos.ListPhotosParams{
		Ctx: context.Background(), Registry: registry, Access: systemAccess(t), Limit: 50,
	})
	if err != nil {
		t.Fatal(err)
	}
	live := map[string]bool{}
	for _, p := range page.Photos {
		live[p.Serial+"|"+p.RelPath] = p.HasLiveVideo
	}
	want := map[string]bool{
		"|a.HEIC": true, "|b.jpg": false, "|c.png": false, "|d/e.jpg": false,
		usbSerial + "|e.jpg": false,
	}
	if len(live) != len(want) {
		t.Fatalf("listed %v, want %v", live, want)
	}
	for k, v := range want {
		if got, ok := live[k]; !ok || got != v {
			t.Errorf("%s: live = %v (listed %v), want %v", k, got, ok, v)
		}
	}
}

func TestCopyPhoto_OnTheDevice(t *testing.T) {
	t.Parallel()
	registry := twoDevices(t,
		map[string]string{"trip/a.jpg": "internal"},
		map[string]string{"trip/a.jpg": "usb", "trip/a_copy.jpg": "taken"},
	)
	bus := eventbus.New()
	events, unsubscribe := bus.Subscribe("test")
	defer unsubscribe()

	result, err := photos.CopyPhoto(photos.CopyPhotoParams{
		Ctx: context.Background(), Registry: registry, EventBus: bus, Serial: usbSerial, RelPath: "/trip/a.jpg",
	})
	if err != nil {
		t.Fatal(err)
	}
	if result != "trip/a_copy_2.jpg" {
		t.Errorf("copy = %q, want trip/a_copy_2.jpg", result)
	}
	usb, _ := vfs.FilesFS(registry, usbSerial)
	if got := readAll(t, usb, result); got != "usb" {
		t.Errorf("copy holds %q, want the usb photo", got)
	}
	internal, _ := vfs.FilesFS(registry, "")
	if _, err := internal.Stat(context.Background(), result); !errors.Is(err, vfs.ErrNotFound) {
		t.Errorf("the copy landed on the internal drive too: %v", err)
	}
	select {
	case e := <-events:
		if e.Kind != eventbus.EventUpload || e.Path != result || e.DeviceSerial != usbSerial {
			t.Errorf("event = %+v, want an upload of the copy on %s", e, usbSerial)
		}
	case <-time.After(time.Second):
		t.Error("no event for the copy")
	}

	for _, serial := range []string{"", "UNPLUGGED"} {
		_, err := photos.CopyPhoto(photos.CopyPhotoParams{
			Ctx: context.Background(), Registry: registry, Serial: serial, RelPath: "gone.jpg",
		})
		if !errors.Is(err, vfs.ErrNotFound) {
			t.Errorf("serial %q: err = %v, want vfs.ErrNotFound", serial, err)
		}
	}
}

func TestExistsIn(t *testing.T) {
	t.Parallel()
	registry := twoDevices(t, map[string]string{"a.jpg": "x"}, map[string]string{"b.jpg": "x"})
	exists := photos.ExistsIn(context.Background(), registry)
	for _, tc := range []struct {
		serial, relPath string
		want            bool
	}{
		{"", "a.jpg", true},
		{"", "b.jpg", false},
		{usbSerial, "b.jpg", true},
		{usbSerial, "a.jpg", false},
		{"UNPLUGGED", "a.jpg", false},
	} {
		if got := exists(tc.serial, tc.relPath); got != tc.want {
			t.Errorf("exists(%q, %q) = %v, want %v", tc.serial, tc.relPath, got, tc.want)
		}
	}
}

// TestBackfillHashes_ThroughTheVFS checks that a namespace with no disk path
// behind it still hashes every photo.
func TestBackfillHashes_ThroughTheVFS(t *testing.T) {
	t.Parallel()
	registry := twoDevices(t, nil, map[string]string{"a.jpg": string(photoJPEG(t, 1))})
	database := dbtest.NewDB(t)
	res, err := photos.BackfillHashes(photos.BackfillHashesParams{
		Ctx: context.Background(), Queries: database.Queries, Registry: registry,
	})
	if err != nil {
		t.Fatal(err)
	}
	if res != (photos.BackfillHashesResult{Scanned: 1, Hashed: 1}) {
		t.Fatalf("result = %+v, want one photo hashed", res)
	}
	if row := hashRows(t, database.Queries)["a.jpg"]; row.DeviceSerial != usbSerial || !row.Dhash.Valid || !row.ContentHash.Valid {
		t.Errorf("row = %+v, want both hashes on %s", row, usbSerial)
	}
}

func readAll(t *testing.T, fsys vfs.VFS, p string) string {
	t.Helper()
	f, err := fsys.Open(context.Background(), p)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	data, err := io.ReadAll(f)
	if err != nil {
		t.Fatal(err)
	}
	return string(data)
}

// TestListPhotos_FromTheIndex: a listing answered by the file index returns
// what the walk does, sizes and dates included, through the access filter, a
// Live Photo pairing, a presentation's pictures, a name query and a device
// scope (#2759).
func TestListPhotos_FromTheIndex(t *testing.T) {
	registry := twoDevices(t,
		map[string]string{
			"shared/a.jpg": "photo", "shared/a.mov": "video", "shared/b.png": "png",
			"private/c.jpg": "secret", "Talk.qslide": "deck", "Talk_media/image1.png": "slide",
			"notes.txt": "text",
		},
		map[string]string{"a.jpg": "usb photo", "x/b.jpg": "b"},
	)
	index := indexutil.NewFileIndex(dbtest.NewDB(t))
	index.Build(context.Background(), registry)
	user := userAccess(t, dbtest.NewDB(t), "shared")

	for _, tc := range []struct {
		name   string
		params photos.ListPhotosParams
	}{
		{"everything", photos.ListPhotosParams{Access: systemAccess(t)}},
		{"one device", photos.ListPhotosParams{Access: systemAccess(t), Serial: usbSerial}},
		{"a user's share", photos.ListPhotosParams{Access: user}},
		{"a name query", photos.ListPhotosParams{Access: systemAccess(t), Query: "A"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			list := func(index *indexutil.FileIndex) photos.ListPhotosResult {
				params := tc.params
				params.Ctx, params.Registry, params.Index, params.Limit = context.Background(), registry, index, 50
				result, err := photos.ListPhotos(params)
				if err != nil {
					t.Fatal(err)
				}
				slices.SortFunc(result.Photos, func(a, b photos.PhotoSummary) int {
					return strings.Compare(a.Serial+"|"+a.RelPath, b.Serial+"|"+b.RelPath)
				})
				return result
			}
			walked, indexed := list(nil), list(index)
			if len(walked.Photos) == 0 {
				t.Fatal("the walk listed nothing")
			}
			if indexed.Total != walked.Total || !slices.Equal(indexed.Photos, walked.Photos) {
				t.Errorf("from the index: %d %+v\nwalked: %d %+v", indexed.Total, indexed.Photos, walked.Total, walked.Photos)
			}
		})
	}
}

// TestListPhotos_IndexDoesNotWalk: with an index the listing reads memory, so
// a file removed behind the index's back is still listed until an event says
// otherwise, while a walk no longer finds it.
func TestListPhotos_IndexDoesNotWalk(t *testing.T) {
	t.Parallel()
	registry := twoDevices(t, map[string]string{"a.jpg": "x", "b.jpg": "x"}, nil)
	index := indexutil.NewFileIndex(dbtest.NewDB(t))
	index.Build(context.Background(), registry)
	fsys, _ := registry.Get(vfs.FilesNamespace(""))
	if err := fsys.Delete(context.Background(), "b.jpg", vfs.DeleteOptions{}); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		index *indexutil.FileIndex
		want  int
	}{{index, 2}, {nil, 1}} {
		page, err := photos.ListPhotos(photos.ListPhotosParams{
			Ctx: context.Background(), Registry: registry, Access: systemAccess(t), Limit: 50, Index: tc.index,
		})
		if err != nil {
			t.Fatal(err)
		}
		if page.Total != tc.want {
			t.Errorf("index %v: listed %d, want %d", tc.index != nil, page.Total, tc.want)
		}
	}
}
