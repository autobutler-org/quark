package files

import (
	"archive/zip"
	"bytes"
	"context"
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// usbDetector presents a single USB device rooted at a temp dir.
type usbDetector struct {
	mountPoint string
	serial     string
}

func (d *usbDetector) DetectDevices() ([]storageutil.Device, error) {
	return []storageutil.Device{{
		Name:       "USB Disk",
		MountPoint: d.mountPoint,
		UsbInfo:    &serialOnlyUsbDevice{serial: d.serial},
	}}, nil
}

// serialOnlyUsbDevice implements only GetSerial; any other call panics on the
// nil embedded interface.
type serialOnlyUsbDevice struct {
	storageutil.UsbDevice
	serial string
}

func (u *serialOnlyUsbDevice) GetSerial() string { return u.serial }

// newDeviceRegistry registers svc's devices the way deputil does: the internal
// drive as "files" and one namespace per other device.
func newDeviceRegistry(t testing.TB, svc *storageutil.StorageService) vfs.Registry {
	t.Helper()
	// The internal drive lives under $HOME, so a developer's real files would
	// otherwise reach the index.
	t.Setenv("HOME", t.TempDir())
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, vfs.NewStorageServiceVFS(svc, vfs.FilesNamespace(""))); err != nil {
		t.Fatal(err)
	}
	if _, err := vfs.SyncDeviceNamespaces(vfs.SyncDeviceNamespacesParams{Registry: registry, Storage: svc}); err != nil {
		t.Fatal(err)
	}
	return registry
}

// TestVFSListingsCarryTheDevice is the regression for #1867: every listing
// served through the VFS registry dropped the device name, path and serial.
func TestVFSListingsCarryTheDevice(t *testing.T) {
	const serial = "USB-1867"
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	if err := os.MkdirAll(filesDir, 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(filesDir, "photo.jpg"), []byte("jpg"), 0644); err != nil {
		t.Fatal(err)
	}

	svc := storageutil.NewStorageService(&usbDetector{mountPoint: mountPoint, serial: serial})
	registry := newDeviceRegistry(t, svc)
	ctx := context.Background()

	system, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.System})
	if err != nil {
		t.Fatal(err)
	}
	listed, err := ListFiles(ListFilesParams{Ctx: ctx, Registry: registry, Access: system.Access})
	if err != nil {
		t.Fatalf("ListFiles failed: %v", err)
	}
	searched, err := SearchFiles(SearchFilesParams{Ctx: ctx, Registry: registry, Query: "photo", Access: system.Access})
	if err != nil {
		t.Fatalf("SearchFiles failed: %v", err)
	}
	recent, err := ListRecent(ListRecentParams{Ctx: ctx, Registry: registry, Access: system.Access})
	if err != nil {
		t.Fatalf("ListRecent failed: %v", err)
	}
	byType, err := ListByType(ListByTypeParams{Ctx: ctx, Registry: registry, FileType: storageutil.FileTypeImage, Access: system.Access})
	if err != nil {
		t.Fatalf("ListByType failed: %v", err)
	}
	// Indexed search (#1896) only knew the serial.
	index := indexutil.NewFileIndex(dbtest.NewDB(t))
	index.Build(context.Background(), registry)
	indexed, err := SearchFiles(SearchFilesParams{Ctx: ctx, Index: index, Registry: registry, Query: "photo", Access: system.Access})
	if err != nil {
		t.Fatalf("indexed SearchFiles failed: %v", err)
	}

	indexedRecent, err := ListRecent(ListRecentParams{Ctx: ctx, Registry: registry, Access: system.Access, Index: index})
	if err != nil {
		t.Fatalf("indexed ListRecent failed: %v", err)
	}
	indexedByType, err := ListByType(ListByTypeParams{Ctx: ctx, Registry: registry, FileType: storageutil.FileTypeImage, Access: system.Access, Index: index})
	if err != nil {
		t.Fatalf("indexed ListByType failed: %v", err)
	}

	cases := map[string][]FileNode{
		"indexed ListRecent":  indexedRecent.Files,
		"indexed ListByType":  indexedByType.Files,
		"ListFiles":           listed.Files,
		"SearchFiles":         searched.Files,
		"ListRecent":          recent.Files,
		"ListByType":          byType.Files,
		"indexed SearchFiles": indexed.Files,
	}
	for name, files := range cases {
		if len(files) != 1 {
			t.Errorf("%s: expected 1 file, got %+v", name, files)
			continue
		}
		f := files[0]
		if f.DeviceSerial != serial || f.DeviceName != "USB Disk" || f.DevicePath == "" {
			t.Errorf("%s: device fields not carried through, got serial=%q name=%q path=%q",
				name, f.DeviceSerial, f.DeviceName, f.DevicePath)
		}
		if f.FileType != string(storageutil.FileTypeImage) {
			t.Errorf("%s: expected file type %q, got %q", name, storageutil.FileTypeImage, f.FileType)
		}
	}
}

// namedUSBDetector presents one USB device per name, each rooted at its own
// temp dir.
type namedUSBDetector struct {
	devices []storageutil.Device
}

func (d *namedUSBDetector) DetectDevices() ([]storageutil.Device, error) {
	return d.devices, nil
}

// listOnUSBDevices builds one USB device per name, serial "USB-<name>", and
// returns the registry over them with the files directory of each.
func listOnUSBDevices(t *testing.T, names ...string) (vfs.Registry, []string) {
	t.Helper()
	detector := &namedUSBDetector{}
	var filesDirs []string
	for _, name := range names {
		mountPoint := t.TempDir()
		filesDir := filepath.Join(mountPoint, "quark", "data", "files")
		if err := os.MkdirAll(filesDir, 0755); err != nil {
			t.Fatal(err)
		}
		detector.devices = append(detector.devices, storageutil.Device{
			Name:       name,
			MountPoint: mountPoint,
			UsbInfo:    &serialOnlyUsbDevice{serial: "USB-" + name},
		})
		filesDirs = append(filesDirs, filesDir)
	}
	return newDeviceRegistry(t, storageutil.NewStorageService(detector)), filesDirs
}

// listAsSystem lists rootDir on every device in registry as the system
// principal, who may see everything.
func listAsSystem(t *testing.T, registry vfs.Registry, rootDir string) ([]FileNode, error) {
	t.Helper()
	system, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.System})
	if err != nil {
		t.Fatal(err)
	}
	result, err := ListFiles(ListFilesParams{Ctx: context.Background(), Registry: registry, Access: system.Access, RootDir: rootDir})
	return result.Files, err
}

func TestListFiles_EmptyDevice(t *testing.T) {
	registry, _ := listOnUSBDevices(t, "test-device")
	result, err := listAsSystem(t, registry, "")
	if err != nil {
		t.Fatalf("ListFiles failed: %v", err)
	}
	if len(result) != 0 {
		t.Errorf("Expected 0 files in empty device, got %d", len(result))
	}
}

func TestListFiles_WithFiles(t *testing.T) {
	registry, filesDirs := listOnUSBDevices(t, "test-device")

	if err := os.WriteFile(filepath.Join(filesDirs[0], "file1.txt"), []byte("hello"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(filesDirs[0], "file2.pdf"), []byte("world"), 0644); err != nil {
		t.Fatal(err)
	}

	result, err := listAsSystem(t, registry, "")
	if err != nil {
		t.Fatalf("ListFiles failed: %v", err)
	}
	if len(result) != 2 {
		t.Errorf("Expected 2 files, got %d", len(result))
	}

	names := make(map[string]bool)
	for _, f := range result {
		names[f.Name] = true
		if f.DeviceName != "test-device" {
			t.Errorf("Expected DeviceName 'test-device', got %q", f.DeviceName)
		}
		if f.IsDir {
			t.Errorf("Expected file, got directory for %q", f.Name)
		}
	}
	if !names["file1.txt"] || !names["file2.pdf"] {
		t.Errorf("Expected file1.txt and file2.pdf, got %v", names)
	}
}

func TestListFiles_WithSubdirectory(t *testing.T) {
	registry, filesDirs := listOnUSBDevices(t, "test-device")

	subdir := filepath.Join(filesDirs[0], "docs")
	if err := os.Mkdir(subdir, 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(subdir, "readme.txt"), []byte("hi"), 0644); err != nil {
		t.Fatal(err)
	}

	result, err := listAsSystem(t, registry, "")
	if err != nil {
		t.Fatalf("ListFiles failed: %v", err)
	}
	if len(result) != 1 || !result[0].IsDir || result[0].DirPath != "docs" {
		t.Fatalf("Expected the docs dir alone, got %+v", result)
	}
	// "docs" has no extension and is not a path under the process working
	// directory, so only IsDir can make it a folder (#3720).
	if result[0].FileType != string(storageutil.FileTypeFolder) {
		t.Errorf("docs FileType = %q, want %q", result[0].FileType, storageutil.FileTypeFolder)
	}

	result, err = listAsSystem(t, registry, "docs")
	if err != nil {
		t.Fatalf("ListFiles for subdir failed: %v", err)
	}
	if len(result) != 1 || result[0].Name != "readme.txt" {
		t.Errorf("Expected readme.txt in docs/, got %+v", result)
	}
}

func TestListFiles_DeduplicateFolders(t *testing.T) {
	// Two devices both have a "photos" folder — should appear once
	registry, filesDirs := listOnUSBDevices(t, "device1", "device2")
	for _, dir := range filesDirs {
		if err := os.Mkdir(filepath.Join(dir, "photos"), 0755); err != nil {
			t.Fatal(err)
		}
	}

	result, err := listAsSystem(t, registry, "")
	if err != nil {
		t.Fatalf("ListFiles failed: %v", err)
	}
	if len(result) != 1 || !result[0].IsDir {
		t.Errorf("Expected 1 deduplicated 'photos' folder, got %+v", result)
	}
}

func TestListFiles_FilesNotDeduplicatedAcrossDevices(t *testing.T) {
	// Files with the same name on two devices should both appear (only folders deduplicate)
	registry, filesDirs := listOnUSBDevices(t, "device1", "device2")
	for _, dir := range filesDirs {
		if err := os.WriteFile(filepath.Join(dir, "backup.zip"), []byte("data"), 0644); err != nil {
			t.Fatal(err)
		}
	}

	result, err := listAsSystem(t, registry, "")
	if err != nil {
		t.Fatalf("ListFiles failed: %v", err)
	}
	if len(result) != 2 {
		t.Errorf("Expected 2 entries (same filename on two devices), got %d", len(result))
	}
}

func TestListFiles_NoDevices(t *testing.T) {
	registry, _ := listOnUSBDevices(t)
	result, err := listAsSystem(t, registry, "")
	if err != nil {
		t.Fatalf("ListFiles failed: %v", err)
	}
	if len(result) != 0 {
		t.Errorf("Expected empty result for no devices, got %d", len(result))
	}
}

func TestListFiles_NonExistentSubdir(t *testing.T) {
	registry, _ := listOnUSBDevices(t, "test-device")

	// Listing a subdir that doesn't exist should fail so the client can render
	// an explicit invalid-folder state instead of an empty listing.
	result, err := listAsSystem(t, registry, "nonexistent")
	var notFound *NotFoundError
	if !errors.As(err, &notFound) {
		t.Fatalf("expected a NotFoundError for a nonexistent subdir, got %v", err)
	}
	if result != nil {
		t.Errorf("expected no results for nonexistent subdir, got %d", len(result))
	}
}

// TestListFiles_NoRegistry: without the internal drive's namespace there is
// nothing to list through, and the listing says so rather than walking disks.
func TestListFiles_NoRegistry(t *testing.T) {
	if _, err := listAsSystem(t, nil, ""); !errors.Is(err, ErrNoFilesNamespace) {
		t.Fatalf("expected ErrNoFilesNamespace, got %v", err)
	}
}

func TestFileNodeJSON_Fields(t *testing.T) {
	registry, filesDirs := listOnUSBDevices(t, "my-device")
	if err := os.WriteFile(filepath.Join(filesDirs[0], "test.txt"), []byte("content"), 0644); err != nil {
		t.Fatal(err)
	}

	result, err := listAsSystem(t, registry, "")
	if err != nil {
		t.Fatalf("ListFiles failed: %v", err)
	}
	if len(result) != 1 {
		t.Fatalf("Expected 1 file, got %d", len(result))
	}

	f := result[0]
	if f.Name != "test.txt" {
		t.Errorf("Expected Name 'test.txt', got %q", f.Name)
	}
	if f.IsDir {
		t.Error("Expected IsDir false")
	}
	if f.DeviceName != "my-device" || f.DeviceSerial != "USB-my-device" {
		t.Errorf("Expected device my-device/USB-my-device, got %q/%q", f.DeviceName, f.DeviceSerial)
	}
	if f.Size != int64(len("content")) {
		t.Errorf("Expected Size %d, got %d", len("content"), f.Size)
	}
	if f.DirPath != "test.txt" || f.FullPath != "test.txt" {
		t.Errorf("Expected DirPath and FullPath test.txt, got %q and %q", f.DirPath, f.FullPath)
	}
}

// TestSearchResultsCarrySizeAndPath is the regression for #2017: the indexed
// search and the VFS fallback left Size and FullPath empty, so every result
// showed as 0 bytes.
func TestSearchResultsCarrySizeAndPath(t *testing.T) {
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	if err := os.MkdirAll(filepath.Join(filesDir, "docs"), 0755); err != nil {
		t.Fatal(err)
	}
	const content = "twelve bytes"
	if err := os.WriteFile(filepath.Join(filesDir, "docs", "notes.txt"), []byte(content), 0644); err != nil {
		t.Fatal(err)
	}

	svc := storageutil.NewStorageService(&usbDetector{mountPoint: mountPoint, serial: "USB-2017"})
	registry := newDeviceRegistry(t, svc)
	ctx := context.Background()
	system, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.System})
	if err != nil {
		t.Fatal(err)
	}
	listed, err := ListFiles(ListFilesParams{Ctx: ctx, Registry: registry, Access: system.Access, RootDir: "docs"})
	if err != nil || len(listed.Files) != 1 {
		t.Fatalf("ListFiles: %+v, %v", listed.Files, err)
	}
	want := listed.Files[0]

	index := indexutil.NewFileIndex(dbtest.NewDB(t))
	index.Build(context.Background(), registry)
	indexed, err := SearchFiles(SearchFilesParams{Ctx: ctx, Index: index, Registry: registry, Access: system.Access, Query: "notes"})
	if err != nil {
		t.Fatalf("indexed SearchFiles failed: %v", err)
	}
	viaVFS, err := SearchFiles(SearchFilesParams{Ctx: ctx, Registry: registry, Access: system.Access, Query: "notes"})
	if err != nil {
		t.Fatalf("VFS SearchFiles failed: %v", err)
	}

	for name, files := range map[string][]FileNode{"indexed": indexed.Files, "VFS": viaVFS.Files} {
		if len(files) != 1 {
			t.Errorf("%s: expected 1 file, got %+v", name, files)
			continue
		}
		got := files[0]
		if got.Size != int64(len(content)) {
			t.Errorf("%s: size = %d, want %d", name, got.Size, len(content))
		}
		if got.FullPath != want.FullPath {
			t.Errorf("%s: full path = %q, want %q as listed", name, got.FullPath, want.FullPath)
		}
	}
}

// TestListingsCarryModifiedAt is the regression for #1565: only the recent and
// by-type listings reported when a file was last modified, so the file browser
// had nothing to put in a Modified column.
func TestListingsCarryModifiedAt(t *testing.T) {
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	if err := os.MkdirAll(filesDir, 0755); err != nil {
		t.Fatal(err)
	}
	notes := filepath.Join(filesDir, "notes.txt")
	if err := os.WriteFile(notes, []byte("notes"), 0644); err != nil {
		t.Fatal(err)
	}
	mtime := time.Date(2021, time.March, 4, 5, 6, 7, 0, time.UTC)
	if err := os.Chtimes(notes, mtime, mtime); err != nil {
		t.Fatal(err)
	}

	svc := storageutil.NewStorageService(&usbDetector{mountPoint: mountPoint, serial: "USB-1565"})
	registry := newDeviceRegistry(t, svc)
	index := indexutil.NewFileIndex(dbtest.NewDB(t))
	index.Build(context.Background(), registry)
	ctx := context.Background()
	system, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.System})
	if err != nil {
		t.Fatal(err)
	}
	access := system.Access

	cases := map[string]func() ([]FileNode, error){
		"ListFiles through the VFS": func() ([]FileNode, error) {
			r, err := ListFiles(ListFilesParams{Ctx: ctx, Registry: registry, Access: access})
			return r.Files, err
		},
		"SearchFiles from the index": func() ([]FileNode, error) {
			r, err := SearchFiles(SearchFilesParams{Ctx: ctx, Index: index, Registry: registry, Access: access, Query: "notes"})
			return r.Files, err
		},
		"SearchFiles through the VFS": func() ([]FileNode, error) {
			r, err := SearchFiles(SearchFilesParams{Ctx: ctx, Registry: registry, Access: access, Query: "notes"})
			return r.Files, err
		},
	}
	for name, list := range cases {
		files, err := list()
		if err != nil || len(files) != 1 {
			t.Errorf("%s: expected 1 file, got %+v, %v", name, files, err)
			continue
		}
		if !files[0].ModifiedAt.Equal(mtime) {
			t.Errorf("%s: modified at %v, want %v", name, files[0].ModifiedAt, mtime)
		}
	}
}

// TestArchiveListingsCarryModifiedAt covers what an archive can and cannot
// say: an entry's own time is reported, while an entry written without one and
// a folder the archive only implies are left without (#1565).
func TestArchiveListingsCarryModifiedAt(t *testing.T) {
	mtime := time.Date(2021, time.March, 4, 5, 6, 8, 0, time.UTC)
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for _, header := range []zip.FileHeader{
		{Name: "dated.txt", Modified: mtime},
		{Name: "undated.txt"},
		{Name: "implied/inner.txt", Modified: mtime},
	} {
		if _, err := zw.CreateHeader(&header); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}

	const serial = "USB-1565"
	ctx := context.Background()
	registry := vfs.NewRegistry()
	for _, id := range []string{vfs.FilesNamespace(""), vfs.FilesNamespace(serial)} {
		mem := vfstest.NewMemVFS(id)
		if err := mem.Write(ctx, "bundle.zip", bytes.NewReader(buf.Bytes()), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
		if err := registry.Register(vfs.Namespace{ID: id}, mem); err != nil {
			t.Fatal(err)
		}
	}

	cases := map[string]ListArchiveParams{
		"on the internal drive": {Ctx: ctx, Registry: registry, FilePath: "bundle.zip"},
		"on the device":         {Ctx: ctx, Registry: registry, FilePath: "bundle.zip", Serial: serial},
	}
	for name, params := range cases {
		listed, err := ListArchive(params)
		if err != nil {
			t.Errorf("%s: ListArchive failed: %v", name, err)
			continue
		}
		got := map[string]time.Time{}
		for _, e := range listed {
			got[e.Name] = e.ModifiedAt
		}
		if len(got) != 3 {
			t.Errorf("%s: expected 3 entries, got %+v", name, listed)
			continue
		}
		if !got["dated.txt"].Equal(mtime) {
			t.Errorf("%s: dated.txt modified at %v, want %v", name, got["dated.txt"], mtime)
		}
		for _, unknown := range []string{"undated.txt", "implied"} {
			if !got[unknown].IsZero() {
				t.Errorf("%s: %s modified at %v, want none", name, unknown, got[unknown])
			}
		}
	}
}

// devicesDetector reports a fixed set of devices.
type devicesDetector []storageutil.Device

func (d devicesDetector) DetectDevices() ([]storageutil.Device, error) { return d, nil }

// The reported symptom (#3338): a new doc on the internal drive, mirrored by
// live sync onto the default-storage drive, was listed once per drive.
func TestListByType_HidesTheDefaultStorageMirror(t *testing.T) {
	const ssd, other = "USB-SSD", "USB-OTHER"
	var devices devicesDetector
	filesDirs := map[string]string{}
	for _, serial := range []string{"", ssd, other} {
		mountPoint := t.TempDir()
		filesDirs[serial] = filepath.Join(mountPoint, "quark", "data", "files")
		device := storageutil.Device{Name: "Internal", MountPoint: mountPoint, IsInternal: true}
		if serial != "" {
			device = storageutil.Device{Name: serial, MountPoint: mountPoint, UsbInfo: &serialOnlyUsbDevice{serial: serial}}
		}
		devices = append(devices, device)
	}
	write := func(serial, relPath string) {
		t.Helper()
		p := filepath.Join(filesDirs[serial], relPath)
		if err := os.MkdirAll(filepath.Dir(p), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte("doc"), 0644); err != nil {
			t.Fatal(err)
		}
	}
	// hello is mirrored; ssd-only lives on the SSD alone; the other drive's
	// copy of hello is an unrelated file at the same path.
	write("", "docs/hello.qdoc")
	write(ssd, "docs/hello.qdoc")
	write(ssd, "ssd-only.qdoc")
	write(other, "docs/hello.qdoc")

	registry := newDeviceRegistry(t, storageutil.NewStorageService(devices))
	system, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.System})
	if err != nil {
		t.Fatal(err)
	}
	list := func(mirror string, serials ...string) []string {
		t.Helper()
		result, err := ListByType(ListByTypeParams{
			Ctx: context.Background(), Registry: registry, Access: system.Access,
			FileType: storageutil.FileTypeQdoc, Serials: serials, MirrorSerial: mirror,
		})
		if err != nil {
			t.Fatalf("ListByType: %v", err)
		}
		var got []string
		for _, f := range result.Files {
			got = append(got, f.DirPath+"@"+f.DeviceSerial)
		}
		slices.Sort(got)
		return got
	}

	want := []string{"docs/hello.qdoc@", "docs/hello.qdoc@" + other, "ssd-only.qdoc@" + ssd}
	if got := list(ssd); !slices.Equal(got, want) {
		t.Errorf("with %s as default storage: got %v, want %v", ssd, got, want)
	}
	// Without a default-storage drive nothing is a mirror.
	if got := list(""); len(got) != 4 {
		t.Errorf("without default storage: got %v, want all four files", got)
	}
	// Asking for the SSD alone still shows its copy: the internal one is not
	// in the listing to stand in for it.
	want = []string{"docs/hello.qdoc@" + ssd, "ssd-only.qdoc@" + ssd}
	if got := list(ssd, ssd); !slices.Equal(got, want) {
		t.Errorf("SSD alone: got %v, want %v", got, want)
	}
}

// TestRecentAndByTypeFromTheIndex: with an index, the recent and by-type
// listings read memory and answer what the walk does, on every device or on
// the ones Serials names; a file gone from the disk without an event is still
// listed, which only a listing that did not walk can do (#2759).
func TestRecentAndByTypeFromTheIndex(t *testing.T) {
	registry, dirs := listOnUSBDevices(t, "one", "two")
	files := map[string]string{
		"a.jpg": dirs[0], "docs/b.pdf": dirs[0], "c.txt": dirs[0], "d.jpg": dirs[1], "x/e.jpg": dirs[1],
	}
	at := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	for rel, dir := range files {
		full := filepath.Join(dir, filepath.FromSlash(rel))
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte(rel), 0o644); err != nil {
			t.Fatal(err)
		}
		at = at.Add(time.Hour + 123*time.Nanosecond)
		if err := os.Chtimes(full, at, at); err != nil {
			t.Fatal(err)
		}
	}
	index := indexutil.NewFileIndex(dbtest.NewDB(t))
	index.Build(context.Background(), registry)
	system, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.System})
	if err != nil {
		t.Fatal(err)
	}
	list := func(index *indexutil.FileIndex, serials []string, recent bool) []FileNode {
		t.Helper()
		ctx := context.Background()
		if recent {
			result, err := ListRecent(ListRecentParams{Ctx: ctx, Registry: registry, Access: system.Access, Serials: serials, Index: index})
			if err != nil {
				t.Fatal(err)
			}
			return result.Files
		}
		result, err := ListByType(ListByTypeParams{
			Ctx: ctx, Registry: registry, Access: system.Access, Serials: serials, Index: index,
			FileType: storageutil.FileTypeImage,
		})
		if err != nil {
			t.Fatal(err)
		}
		return result.Files
	}
	same := func(a, b FileNode) bool {
		modA, modB := a.ModifiedAt, b.ModifiedAt
		a.ModifiedAt, b.ModifiedAt = time.Time{}, time.Time{}
		return reflect.DeepEqual(a, b) && modA.Equal(modB)
	}
	for _, serials := range [][]string{nil, {"USB-two"}} {
		for _, recent := range []bool{true, false} {
			walked, indexed := list(nil, serials, recent), list(index, serials, recent)
			if len(walked) == 0 || !slices.EqualFunc(walked, indexed, same) {
				t.Errorf("serials %v, recent %v:\n walked  %+v\n indexed %+v", serials, recent, walked, indexed)
			}
		}
	}

	if err := os.Remove(filepath.Join(dirs[1], "d.jpg")); err != nil {
		t.Fatal(err)
	}
	if walked, indexed := list(nil, nil, true), list(index, nil, true); len(indexed) != len(walked)+1 {
		t.Errorf("after a removal no event reported: walked %d, indexed %d; the index should not walk", len(walked), len(indexed))
	}
}

// TestListFilesFolderSizesFromTheIndex: with an index a folder listing sizes
// each folder from memory, and reports what the walk would, at the root and a
// level down, a folder on two devices included (#2759).
func TestListFilesFolderSizesFromTheIndex(t *testing.T) {
	registry, dirs := listOnUSBDevices(t, "one", "two")
	for _, f := range []struct{ dir, rel string }{
		{dirs[0], "docs/a.txt"}, {dirs[0], "docs/deep/b.txt"}, {dirs[0], "top.txt"},
		{dirs[1], "docs/c.txt"}, {dirs[1], "music/d.mp3"},
	} {
		full := filepath.Join(f.dir, filepath.FromSlash(f.rel))
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte(f.rel), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	index := indexutil.NewFileIndex(dbtest.NewDB(t))
	index.Build(context.Background(), registry)
	system, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.System})
	if err != nil {
		t.Fatal(err)
	}
	for _, rootDir := range []string{"", "docs"} {
		list := func(index *indexutil.FileIndex) []FileNode {
			result, err := ListFiles(ListFilesParams{
				Ctx: context.Background(), Registry: registry, Access: system.Access, RootDir: rootDir, Index: index,
			})
			if err != nil {
				t.Fatal(err)
			}
			return result.Files
		}
		// A folder's time is when it was listed, so it is left out.
		sameButTime := func(a, b FileNode) bool {
			a.ModifiedAt, b.ModifiedAt = time.Time{}, time.Time{}
			return reflect.DeepEqual(a, b)
		}
		walked, indexed := list(nil), list(index)
		if !slices.EqualFunc(walked, indexed, sameButTime) {
			t.Errorf("%q:\n walked  %+v\n indexed %+v", rootDir, walked, indexed)
		}
		if rootDir == "" && (walked[0].Name != "docs/" || walked[0].Size != int64(len("docs/a.txt")+len("docs/deep/b.txt"))) {
			t.Errorf("first folder %q sized %d, want docs on the first device", walked[0].Name, walked[0].Size)
		}
	}
}

// TestListAndSearch_SkipBackups omits backup runs under backups/ from
// SearchFiles, ListRecent, and ListByType while keeping user folders named
// backups and allowing direct root browsing of backups/.
func TestListAndSearch_SkipBackups(t *testing.T) {
	registry, dirs := listOnUSBDevices(t, "one")
	for _, rel := range []string{
		"keep-photo.jpg",
		"docs/backups/nested-photo.jpg",
		"backups/2026-11-09 06.38/Quark/copy-photo.jpg",
	} {
		full := filepath.Join(dirs[0], filepath.FromSlash(rel))
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte(rel), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	system, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.System})
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()

	searched, err := SearchFiles(SearchFilesParams{Ctx: ctx, Registry: registry, Query: "photo", Access: system.Access})
	if err != nil {
		t.Fatalf("SearchFiles: %v", err)
	}
	recent, err := ListRecent(ListRecentParams{Ctx: ctx, Registry: registry, Access: system.Access})
	if err != nil {
		t.Fatalf("ListRecent: %v", err)
	}
	byType, err := ListByType(ListByTypeParams{Ctx: ctx, Registry: registry, Access: system.Access, FileType: storageutil.FileTypeImage})
	if err != nil {
		t.Fatalf("ListByType: %v", err)
	}

	for name, nodes := range map[string][]FileNode{
		"SearchFiles": searched.Files,
		"ListRecent":  recent.Files,
		"ListByType":  byType.Files,
	} {
		got := make([]string, 0, len(nodes))
		for _, n := range nodes {
			got = append(got, n.DirPath)
		}
		slices.Sort(got)
		want := []string{"docs/backups/nested-photo.jpg", "keep-photo.jpg"}
		if !slices.Equal(got, want) {
			t.Errorf("%s = %v, want %v", name, got, want)
		}
	}

	// Direct folder browsing at the drive root still shows backups/ so backup
	// drives remain visible.
	listed, err := listAsSystem(t, registry, "")
	if err != nil {
		t.Fatalf("ListFiles: %v", err)
	}
	var names []string
	for _, n := range listed {
		names = append(names, n.Name)
	}
	if !slices.Contains(names, "backups/") {
		t.Errorf("root listing = %v, want backups/ present", names)
	}
}
