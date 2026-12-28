package files_test

import (
	"archive/tar"
	"archive/zip"
	"bytes"
	"compress/gzip"
	"context"
	"errors"
	"hash/crc32"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"

	"github.com/mholt/archiver/v4"

	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// archiveSerial names the USB drive the device cases run against.
const archiveSerial = "USB-ARCHIVE"

// archiveTarget is a device an archive test runs against: the internal drive
// or archiveSerial, each a namespace of its own in one registry.
type archiveTarget struct {
	name   string
	serial string
}

var archiveTargets = []archiveTarget{{name: "internal"}, {name: "device", serial: archiveSerial}}

// archiveRegistry registers a MemVFS for the internal drive and one for
// archiveSerial, and returns the registry, the namespace target names and
// the other one.
func archiveRegistry(t *testing.T, target archiveTarget) (vfs.Registry, vfs.VFS, vfs.VFS) {
	t.Helper()
	registry := vfs.NewRegistry()
	internal := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	device := vfstest.NewMemVFS(vfs.FilesNamespace(archiveSerial))
	for id, fsys := range map[string]vfs.VFS{vfs.FilesNamespace(""): internal, vfs.FilesNamespace(archiveSerial): device} {
		if err := registry.Register(vfs.Namespace{ID: id}, fsys); err != nil {
			t.Fatal(err)
		}
	}
	if target.serial == "" {
		return registry, internal, device
	}
	return registry, device, internal
}

// archiveEntries is what every multi-entry fixture holds.
var archiveEntries = map[string]string{
	"top.txt":          "top",
	"nested/inner.txt": "inner",
}

// archiveFormats builds the same entries in each format Quark extracts.
var archiveFormats = map[string]func(t *testing.T, entries map[string]string) string{
	"bundle.zip":    zipWith,
	"bundle.tar":    func(t *testing.T, e map[string]string) string { return tarWith(t, e) },
	"bundle.tar.gz": func(t *testing.T, e map[string]string) string { return gzipped(t, tarWith(t, e)) },
	"bundle.tgz":    func(t *testing.T, e map[string]string) string { return gzipped(t, tarWith(t, e)) },
	"bundle.7z": func(t *testing.T, _ map[string]string) string {
		// Go has no 7z writer, so the fixture is checked in; it holds
		// archiveEntries.
		data, err := os.ReadFile(filepath.Join("testdata", "archive", "bundle.7z"))
		if err != nil {
			t.Fatal(err)
		}
		return string(data)
	},
}

// Every format lists, reads and extracts through the namespace of the device
// the request names, and nothing lands on the other one (#2644).
func TestArchivesListReadAndExtractOnEveryDevice(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	for _, target := range archiveTargets {
		for name, build := range archiveFormats {
			t.Run(target.name+"/"+name, func(t *testing.T) {
				registry, fsys, other := archiveRegistry(t, target)
				writeMem(t, fsys, "in/"+name, build(t, archiveEntries))

				listed, err := files.ListArchive(files.ListArchiveParams{
					Ctx: ctx, Registry: registry, FilePath: "in/" + name, Serial: target.serial,
				})
				if err != nil {
					t.Fatalf("ListArchive failed: %v", err)
				}
				if got := nodeNames(listed); !slices.Equal(got, []string{"nested/", "top.txt"}) {
					t.Errorf("root listing = %v, want the folder first, then top.txt", got)
				}
				for _, node := range listed {
					if node.DeviceSerial != target.serial {
						t.Errorf("%s carries serial %q, want %q", node.Name, node.DeviceSerial, target.serial)
					}
				}
				sub, err := files.ListArchive(files.ListArchiveParams{
					Ctx: ctx, Registry: registry, FilePath: "in/" + name, SubPath: "nested", Serial: target.serial,
				})
				if err != nil {
					t.Fatalf("ListArchive(nested) failed: %v", err)
				}
				if len(sub) != 1 || sub[0].FullPath != "in/"+name+"/nested/inner.txt" || sub[0].Size != 5 {
					t.Errorf("nested listing = %+v, want inner.txt of 5 bytes", sub)
				}

				if got := readEntry(t, registry, target.serial, "in/"+name, "nested/inner.txt"); got != "inner" {
					t.Errorf("entry read = %q, want %q", got, "inner")
				}

				extracted, err := files.ExtractArchive(files.ExtractArchiveParams{
					Ctx: ctx, Registry: registry, FilePath: "in/" + name, Serial: target.serial,
				})
				if err != nil {
					t.Fatalf("ExtractArchive failed: %v", err)
				}
				if extracted != "in/bundle" {
					t.Errorf("CreatedPath = %q, want in/bundle", extracted)
				}
				for entry, want := range archiveEntries {
					if got := readMem(t, fsys, "in/bundle/"+entry); got != want {
						t.Errorf("extracted %s = %q, want %q", entry, got, want)
					}
				}
				if _, err := other.Stat(ctx, "in/bundle"); !errors.Is(err, vfs.ErrNotFound) {
					t.Errorf("the other device got the extraction: %v", err)
				}
				assertNoStaging(t, fsys, "in")
			})
		}
	}
}

// A .gz that holds no tar is one file: it lists as the archive's stem, reads
// as the decompressed stream, and extracts to a file beside the archive.
func TestBareGzipIsOneFile(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	for _, target := range archiveTargets {
		t.Run(target.name, func(t *testing.T) {
			registry, fsys, _ := archiveRegistry(t, target)
			writeMem(t, fsys, "notes.txt.gz", gzipped(t, "hello"))

			listed, err := files.ListArchive(files.ListArchiveParams{
				Ctx: ctx, Registry: registry, FilePath: "notes.txt.gz", Serial: target.serial,
			})
			if err != nil {
				t.Fatalf("ListArchive failed: %v", err)
			}
			if got := nodeNames(listed); !slices.Equal(got, []string{"notes.txt"}) {
				t.Errorf("listing = %v, want notes.txt", got)
			}

			opened, err := files.OpenArchiveEntry(files.OpenArchiveEntryParams{
				Ctx: ctx, Registry: registry, ArchivePath: "notes.txt.gz", EntryPath: "notes.txt", Serial: target.serial,
			})
			if err != nil {
				t.Fatalf("OpenArchiveEntry failed: %v", err)
			}
			defer opened.Reader.Close()
			if opened.Size >= 0 {
				t.Errorf("Size = %d, want negative: a gzip stream does not say", opened.Size)
			}
			if got, _ := io.ReadAll(opened.Reader); string(got) != "hello" {
				t.Errorf("entry read = %q, want hello", got)
			}

			writeMem(t, fsys, "notes.txt", "already here")
			extracted, err := files.ExtractArchive(files.ExtractArchiveParams{
				Ctx: ctx, Registry: registry, FilePath: "notes.txt.gz", Serial: target.serial,
			})
			if err != nil {
				t.Fatalf("ExtractArchive failed: %v", err)
			}
			if extracted == "notes.txt" {
				t.Fatal("the decompressed file replaced the one already there")
			}
			if got := readMem(t, fsys, extracted); got != "hello" {
				t.Errorf("%s = %q, want hello", extracted, got)
			}
			if got := readMem(t, fsys, "notes.txt"); got != "already here" {
				t.Errorf("notes.txt = %q, want it untouched", got)
			}
		})
	}
}

// A serial with no namespace is a drive that is not attached: every entry
// point answers 404 and never falls back to the internal drive.
func TestArchivesOnAnUnattachedDeviceAreNotFound(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	registry, internal, _ := archiveRegistry(t, archiveTargets[0])
	writeMem(t, internal, "bundle.zip", zipWith(t, archiveEntries))

	_, listErr := files.ListArchive(files.ListArchiveParams{
		Ctx: ctx, Registry: registry, FilePath: "bundle.zip", Serial: "NOPE",
	})
	_, openErr := files.OpenArchiveEntry(files.OpenArchiveEntryParams{
		Ctx: ctx, Registry: registry, ArchivePath: "bundle.zip", EntryPath: "top.txt", Serial: "NOPE",
	})
	_, extractErr := files.ExtractArchive(files.ExtractArchiveParams{
		Ctx: ctx, Registry: registry, FilePath: "bundle.zip", Serial: "NOPE",
	})
	for name, err := range map[string]error{"list": listErr, "open": openErr, "extract": extractErr} {
		var notFound *files.NotFoundError
		if !errors.As(err, &notFound) || !errors.Is(err, files.ErrNoDevice) {
			t.Errorf("%s on an unattached device = %v, want a NotFoundError for ErrNoDevice", name, err)
		}
	}
	if _, err := internal.Stat(ctx, "bundle"); !errors.Is(err, vfs.ErrNotFound) {
		t.Errorf("the extraction fell back to the internal drive: %v", err)
	}
}

// What is missing or not an archive gets a typed error, which the handler
// maps to 404 and 400 rather than matching message text.
func TestArchiveErrorsAreTyped(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	registry, fsys, _ := archiveRegistry(t, archiveTargets[1])
	writeMem(t, fsys, "notes.txt", "plain")
	writeMem(t, fsys, "broken.zip", "not a zip")
	writeMem(t, fsys, "bundle.zip", zipWith(t, archiveEntries))

	cases := []struct {
		name        string
		path, entry string
		notFound    bool
	}{
		{name: "missing archive", path: "missing.zip", entry: "top.txt", notFound: true},
		{name: "missing entry", path: "bundle.zip", entry: "nope.txt", notFound: true},
		{name: "folder entry", path: "bundle.zip", entry: "nested", notFound: true},
		{name: "escaping entry", path: "bundle.zip", entry: "../bundle.zip", notFound: true},
		{name: "not an archive", path: "notes.txt", entry: "x"},
		{name: "corrupt archive", path: "broken.zip", entry: "x"},
	}
	for _, c := range cases {
		_, err := files.OpenArchiveEntry(files.OpenArchiveEntryParams{
			Ctx: ctx, Registry: registry, ArchivePath: c.path, EntryPath: c.entry, Serial: archiveSerial,
		})
		var notFound *files.NotFoundError
		var unsupported *files.UnsupportedError
		switch {
		case c.notFound && !errors.As(err, &notFound):
			t.Errorf("%s: got %T %v, want a NotFoundError", c.name, err, err)
		case !c.notFound && !errors.As(err, &unsupported):
			t.Errorf("%s: got %T %v, want an UnsupportedError", c.name, err, err)
		}
	}
	for _, p := range []string{"notes.txt", "broken.zip"} {
		_, err := files.ExtractArchive(files.ExtractArchiveParams{
			Ctx: ctx, Registry: registry, FilePath: p, Serial: archiveSerial,
		})
		var unsupported *files.UnsupportedError
		if !errors.As(err, &unsupported) {
			t.Errorf("extracting %s: got %T %v, want an UnsupportedError", p, err, err)
		}
	}
}

// An extraction never merges into what is already there: a taken name is
// numbered, and the folder that had it is left alone. The new folder is
// announced with the serial of the device it is on.
func TestExtractArchiveTakesAFreeNameAndPublishes(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	registry, fsys, _ := archiveRegistry(t, archiveTargets[1])
	writeMem(t, fsys, "bundle.zip", zipWith(t, archiveEntries))
	writeMem(t, fsys, "bundle/top.txt", "mine")

	bus := eventbus.New()
	events, unsubscribe := bus.Subscribe(t.Name())
	defer unsubscribe()

	extracted, err := files.ExtractArchive(files.ExtractArchiveParams{
		Ctx: ctx, Registry: registry, EventBus: bus, FilePath: "bundle.zip", Serial: archiveSerial,
	})
	if err != nil {
		t.Fatalf("ExtractArchive failed: %v", err)
	}
	want := storageutil.NumberedName("bundle", 1)
	if extracted != want {
		t.Errorf("CreatedPath = %q, want %q", extracted, want)
	}
	if got := readMem(t, fsys, "bundle/top.txt"); got != "mine" {
		t.Errorf("bundle/top.txt = %q, want it untouched", got)
	}
	if got := readMem(t, fsys, want+"/top.txt"); got != "top" {
		t.Errorf("%s/top.txt = %q, want top", want, got)
	}
	e := <-events
	if e.Kind != eventbus.EventNewFolder || e.Path != want || e.DeviceSerial != archiveSerial {
		t.Errorf("event = %+v, want a new folder %s on %s", e, want, archiveSerial)
	}
}

// An extraction that fails partway leaves nothing a user would see: not the
// entries already written, not the half-filled folder.
func TestExtractArchiveThatFailsLeavesNothingBehind(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	limits := files.ArchiveLimits{MaxEntryBytes: 4}

	cases := map[string]string{
		// The second entry declares more than the limit.
		"bundle.tar": tarWith(t, map[string]string{"a/ok.txt": "abc", "a/z-big.txt": "0123456789"}),
		// A gzip stream declares nothing, so only reading it finds out.
		"notes.gz": gzipped(t, "0123456789"),
	}
	for name, archive := range cases {
		t.Run(name, func(t *testing.T) {
			registry, fsys, _ := archiveRegistry(t, archiveTargets[1])
			writeMem(t, fsys, name, archive)

			bus := eventbus.New()
			events, unsubscribe := bus.Subscribe(t.Name())
			defer unsubscribe()

			_, err := files.ExtractArchive(files.ExtractArchiveParams{
				Ctx: ctx, Registry: registry, EventBus: bus, Limits: limits, FilePath: name, Serial: archiveSerial,
			})
			var unsupported *files.UnsupportedError
			if !errors.As(err, &unsupported) {
				t.Fatalf("got %T %v, want an UnsupportedError for the oversized entry", err, err)
			}
			if got := listNames(t, fsys, ""); !slices.Equal(got, []string{name}) {
				t.Errorf("after a failed extraction the folder holds %v, want only %s", got, name)
			}
			select {
			case e := <-events:
				t.Errorf("a failed extraction published %+v", e)
			default:
			}
		})
	}
}

// A link is never written, since it can point anywhere, and an absolute name
// lands inside the extraction folder rather than at the root it names. A name
// that climbs out refuses the archive outright (TestArchiveRefusesEscapingNames).
func TestExtractArchiveSkipsLinksAndRootsAbsoluteNames(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	registry, fsys, _ := archiveRegistry(t, archiveTargets[1])

	var buf bytes.Buffer
	tw := tar.NewWriter(&buf)
	for _, h := range []*tar.Header{
		{Name: "/abs.txt", Typeflag: tar.TypeReg, Size: 4, Mode: 0o644},
		{Name: "ok.txt", Typeflag: tar.TypeReg, Size: 4, Mode: 0o644},
		{Name: "link", Typeflag: tar.TypeSymlink, Linkname: "../../etc/passwd", Mode: 0o777},
	} {
		if err := tw.WriteHeader(h); err != nil {
			t.Fatal(err)
		}
		if h.Size > 0 {
			if _, err := tw.Write([]byte("data")); err != nil {
				t.Fatal(err)
			}
		}
	}
	if err := tw.Close(); err != nil {
		t.Fatal(err)
	}
	writeMem(t, fsys, "in/bundle.tar", buf.String())

	if _, err := files.ExtractArchive(files.ExtractArchiveParams{
		Ctx: ctx, Registry: registry, FilePath: "in/bundle.tar", Serial: archiveSerial,
	}); err != nil {
		t.Fatalf("ExtractArchive failed: %v", err)
	}
	if got := listNames(t, fsys, "in/bundle"); !slices.Equal(got, []string{"abs.txt", "ok.txt"}) {
		t.Errorf("extracted %v, want abs.txt and ok.txt and no link", got)
	}
	if got := listNames(t, fsys, "in"); !slices.Equal(got, []string{"bundle", "bundle.tar"}) {
		t.Errorf("beside the archive: %v, want nothing but the archive and its folder", got)
	}
}

// An archive over the entry limit is refused before it is written out.
func TestExtractArchiveRefusesTooManyEntries(t *testing.T) {
	t.Parallel()
	registry, fsys, _ := archiveRegistry(t, archiveTargets[1])
	writeMem(t, fsys, "many.zip", zipWith(t, map[string]string{"a": "1", "b": "2", "c": "3"}))
	_, err := files.ExtractArchive(files.ExtractArchiveParams{
		Ctx: context.Background(), Registry: registry, Limits: files.ArchiveLimits{MaxEntries: 2},
		FilePath: "many.zip", Serial: archiveSerial,
	})
	if err == nil || !strings.Contains(err.Error(), "exceeds maximum") {
		t.Fatalf("got %v, want the entry limit", err)
	}
	if got := listNames(t, fsys, ""); !slices.Equal(got, []string{"many.zip"}) {
		t.Errorf("after a refused extraction the folder holds %v", got)
	}
}

// TestLargeArchiveEntriesStream is the #1705 guard: an entry of hundreds of
// megabytes reads and extracts in a few megabytes of heap, for a zip read in
// place and a tar.gz streamed, so a 4 GiB archive cannot ask for gigabytes.
// The archives are zeros, which compress to almost nothing, so the test costs
// disk only for the extracted copy.
func TestLargeArchiveEntriesStream(t *testing.T) {
	// Not parallel: it measures the whole process's heap.
	if testing.Short() {
		t.Skip("writes a large extracted file")
	}
	const entrySize = 256 << 20
	const heapBudget = 32 << 20
	ctx := context.Background()

	for _, name := range []string{"big.zip", "big.tar.gz"} {
		t.Run(name, func(t *testing.T) {
			root := t.TempDir()
			writeZeroArchive(t, filepath.Join(root, name), entrySize)
			local, err := vfstest.NewLocalVFS(root, vfs.FilesNamespace(archiveSerial))
			if err != nil {
				t.Fatal(err)
			}
			registry := vfs.NewRegistry()
			for _, id := range []string{vfs.FilesNamespace(""), vfs.FilesNamespace(archiveSerial)} {
				if err := registry.Register(vfs.Namespace{ID: id}, local); err != nil {
					t.Fatal(err)
				}
			}

			allocated := allocatedBy(t, func() {
				opened, err := files.OpenArchiveEntry(files.OpenArchiveEntryParams{
					Ctx: ctx, Registry: registry, ArchivePath: name, EntryPath: "zeros.bin", Serial: archiveSerial,
				})
				if err != nil {
					t.Fatalf("OpenArchiveEntry failed: %v", err)
				}
				defer opened.Reader.Close()
				n, err := io.Copy(io.Discard, opened.Reader)
				if err != nil || n != entrySize {
					t.Fatalf("read %d bytes, %v; want %d", n, err, entrySize)
				}
			})
			if allocated > heapBudget {
				t.Errorf("reading a %d MiB entry allocated %d MiB", entrySize>>20, allocated>>20)
			}

			allocated = allocatedBy(t, func() {
				extracted, err := files.ExtractArchive(files.ExtractArchiveParams{
					Ctx: ctx, Registry: registry, FilePath: name, Serial: archiveSerial,
				})
				if err != nil {
					t.Fatalf("ExtractArchive failed: %v", err)
				}
				info, err := os.Stat(filepath.Join(root, extracted, "zeros.bin"))
				if err != nil || info.Size() != entrySize {
					t.Fatalf("extracted entry: %v, %v; want %d bytes", info, err, entrySize)
				}
			})
			if allocated > heapBudget {
				t.Errorf("extracting a %d MiB entry allocated %d MiB", entrySize>>20, allocated>>20)
			}
		})
	}
}

// TestOpenArchiveEntryVFSOutlivesTheCall guards the other half of the streaming
// change: the entry reader reads out of the archive file rather than a buffer,
// so the archive has to stay open until the entry is closed.
func TestOpenArchiveEntryVFSOutlivesTheCall(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	if err := os.WriteFile(filepath.Join(root, "bundle.zip"), []byte(zipWith(t, map[string]string{
		"nested/inner.txt": "inner",
	})), 0o600); err != nil {
		t.Fatalf("failed to seed the archive: %v", err)
	}
	fsys, err := vfstest.NewLocalVFS(root, "files")
	if err != nil {
		t.Fatalf("NewLocalVFS failed: %v", err)
	}
	if got := readEntry(t, registryWith(t, fsys), "", "bundle.zip", "nested/inner.txt"); got != "inner" {
		t.Errorf("entry content: got %q, want %q", got, "inner")
	}
}

// TestExtractArchiveRejectsUnsupportedCompression covers what the 4 GiB
// archive in #1705 actually was: 1189 entries in Deflate64 (method 9), which
// Go's archive/zip cannot decompress. That used to surface as
// "zip: unsupported compression algorithm" behind a 500; it is now a 400 that
// names the method and the way out.
func TestExtractArchiveRejectsUnsupportedCompression(t *testing.T) {
	t.Parallel()
	fsys := vfstest.NewMemVFS("files")
	writeMem(t, fsys, "bundle.zip", zipWithMethod(t, "audio.mp3", "payload", 9))

	_, err := files.ExtractArchive(files.ExtractArchiveParams{
		Ctx: context.Background(), Registry: registryWith(t, fsys), FilePath: "bundle.zip",
	})
	if err == nil {
		t.Fatal("extracting a Deflate64 archive should fail")
	}
	var unsupported *files.UnsupportedError
	if !errors.As(err, &unsupported) {
		t.Fatalf("error should be an UnsupportedError so the handler answers 400, got %T: %v", err, err)
	}
	if !strings.Contains(err.Error(), "Deflate64") || !strings.Contains(err.Error(), "audio.mp3") {
		t.Errorf("error should name the method and the entry, got: %v", err)
	}
	if got := listNames(t, fsys, ""); !slices.Equal(got, []string{"bundle.zip"}) {
		t.Errorf("after a failed extraction the folder holds %v", got)
	}
}

// zipWithMethod builds a one-entry archive declaring an arbitrary compression
// method. The bytes are stored raw, which is enough: nothing here gets far
// enough to decompress them.
func zipWithMethod(t *testing.T, name, content string, method uint16) string {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	w, err := zw.CreateRaw(&zip.FileHeader{
		Name:               name,
		Method:             method,
		CRC32:              crc32.ChecksumIEEE([]byte(content)),
		CompressedSize64:   uint64(len(content)),
		UncompressedSize64: uint64(len(content)),
	})
	if err != nil {
		t.Fatalf("failed to create the raw zip entry: %v", err)
	}
	if _, err := w.Write([]byte(content)); err != nil {
		t.Fatalf("failed to write the raw zip entry: %v", err)
	}
	if err := zw.Close(); err != nil {
		t.Fatalf("failed to close the zip: %v", err)
	}
	return buf.String()
}

// tarWith builds an uncompressed tar of entries, in name order.
func tarWith(t *testing.T, entries map[string]string) string {
	t.Helper()
	var buf bytes.Buffer
	tw := tar.NewWriter(&buf)
	names := make([]string, 0, len(entries))
	for name := range entries {
		names = append(names, name)
	}
	slices.Sort(names)
	for _, name := range names {
		content := entries[name]
		if err := tw.WriteHeader(&tar.Header{Name: name, Typeflag: tar.TypeReg, Size: int64(len(content)), Mode: 0o644}); err != nil {
			t.Fatal(err)
		}
		if _, err := tw.Write([]byte(content)); err != nil {
			t.Fatal(err)
		}
	}
	if err := tw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.String()
}

// gzipped compresses content with gzip.
func gzipped(t *testing.T, content string) string {
	t.Helper()
	var buf bytes.Buffer
	gw := gzip.NewWriter(&buf)
	if _, err := gw.Write([]byte(content)); err != nil {
		t.Fatal(err)
	}
	if err := gw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.String()
}

// writeZeroArchive writes an archive at p holding zeros.bin, size zero bytes,
// streaming it so the test itself stays small.
func writeZeroArchive(t *testing.T, p string, size int64) {
	t.Helper()
	f, err := os.Create(p)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	zeros := io.LimitReader(zeroReader{}, size)
	if strings.HasSuffix(p, ".zip") {
		zw := zip.NewWriter(f)
		w, err := zw.CreateHeader(&zip.FileHeader{Name: "zeros.bin", Method: zip.Deflate})
		if err == nil {
			_, err = io.Copy(w, zeros)
		}
		if err == nil {
			err = zw.Close()
		}
		if err != nil {
			t.Fatal(err)
		}
		return
	}
	gw, _ := gzip.NewWriterLevel(f, gzip.BestSpeed)
	tw := tar.NewWriter(gw)
	err = tw.WriteHeader(&tar.Header{Name: "zeros.bin", Typeflag: tar.TypeReg, Size: size, Mode: 0o644})
	if err == nil {
		_, err = io.Copy(tw, zeros)
	}
	if err == nil {
		err = tw.Close()
	}
	if err == nil {
		err = gw.Close()
	}
	if err != nil {
		t.Fatal(err)
	}
}

// zeroReader reads zeros forever.
type zeroReader struct{}

func (zeroReader) Read(p []byte) (int, error) {
	clear(p)
	return len(p), nil
}

// allocatedBy reports how many bytes of heap fn allocated in total.
func allocatedBy(t *testing.T, fn func()) uint64 {
	t.Helper()
	var before, after runtime.MemStats
	runtime.GC()
	runtime.ReadMemStats(&before)
	fn()
	runtime.ReadMemStats(&after)
	return after.TotalAlloc - before.TotalAlloc
}

// readEntry reads one archive entry whole. The entries are a few bytes.
func readEntry(t *testing.T, registry vfs.Registry, serial, archive, entry string) string {
	t.Helper()
	opened, err := files.OpenArchiveEntry(files.OpenArchiveEntryParams{
		Ctx: context.Background(), Registry: registry, ArchivePath: archive, EntryPath: entry, Serial: serial,
	})
	if err != nil {
		t.Fatalf("OpenArchiveEntry(%s, %s) failed: %v", archive, entry, err)
	}
	defer opened.Reader.Close()
	got, err := io.ReadAll(opened.Reader)
	if err != nil {
		t.Fatalf("reading %s from %s failed: %v", entry, archive, err)
	}
	return string(got)
}

// readMem reads a small file out of fsys.
func readMem(t *testing.T, fsys vfs.VFS, p string) string {
	t.Helper()
	f, err := fsys.Open(context.Background(), p)
	if err != nil {
		t.Fatalf("open %s: %v", p, err)
	}
	defer f.Close()
	got, err := io.ReadAll(f)
	if err != nil {
		t.Fatalf("read %s: %v", p, err)
	}
	return string(got)
}

// listNames lists dir in fsys, internal names included, sorted.
func listNames(t *testing.T, fsys vfs.VFS, dir string) []string {
	t.Helper()
	infos, err := fsys.List(context.Background(), dir, nil)
	if err != nil {
		t.Fatalf("list %q: %v", dir, err)
	}
	names := make([]string, 0, len(infos))
	for _, info := range infos {
		names = append(names, info.Name)
	}
	slices.Sort(names)
	return names
}

// assertNoStaging fails when an extraction left its hidden folder in dir.
func assertNoStaging(t *testing.T, fsys vfs.VFS, dir string) {
	t.Helper()
	for _, name := range listNames(t, fsys, dir) {
		if strings.HasPrefix(name, storageutil.WriteTempPrefix) {
			t.Errorf("%s/%s was left behind", dir, name)
		}
	}
}

// nodeNames is each node's name, with a slash after a folder's.
func nodeNames(nodes []files.FileNode) []string {
	names := make([]string, 0, len(nodes))
	for _, n := range nodes {
		if n.IsDir {
			names = append(names, n.Name+"/")
			continue
		}
		names = append(names, n.Name)
	}
	return names
}

// compressed compresses content with one of archiver's compressors, the same
// library that reads it back.
func compressed(t *testing.T, c archiver.Compressor, content string) string {
	t.Helper()
	var buf bytes.Buffer
	w, err := c.OpenWriter(&buf)
	if err == nil {
		_, err = w.Write([]byte(content))
	}
	if err == nil {
		err = w.Close()
	}
	if err != nil {
		t.Fatal(err)
	}
	return buf.String()
}

// Every container added for #2990 lists, reads and extracts like the formats
// before it: compressed tars under their long and short names, comic book
// archives, and the packages that are zips underneath.
func TestMoreContainersListReadAndExtract(t *testing.T) {
	t.Parallel()
	sevenZip, err := os.ReadFile(filepath.Join("testdata", "archive", "bundle.7z"))
	if err != nil {
		t.Fatal(err)
	}
	tarball := func(t *testing.T) string { return tarWith(t, archiveEntries) }
	formats := map[string]func(t *testing.T) string{
		"bundle.tar.zst": func(t *testing.T) string { return compressed(t, archiver.Zstd{}, tarball(t)) },
		"bundle.tzst":    func(t *testing.T) string { return compressed(t, archiver.Zstd{}, tarball(t)) },
		"bundle.tar.xz":  func(t *testing.T) string { return compressed(t, archiver.Xz{}, tarball(t)) },
		"bundle.txz":     func(t *testing.T) string { return compressed(t, archiver.Xz{}, tarball(t)) },
		"bundle.tar.bz2": func(t *testing.T) string { return compressed(t, archiver.Bz2{}, tarball(t)) },
		"bundle.tbz2":    func(t *testing.T) string { return compressed(t, archiver.Bz2{}, tarball(t)) },
		"bundle.cbz":     func(t *testing.T) string { return zipWith(t, archiveEntries) },
		"bundle.cb7":     func(*testing.T) string { return string(sevenZip) },
		"bundle.jar":     func(t *testing.T) string { return zipWith(t, archiveEntries) },
		"bundle.apk":     func(t *testing.T) string { return zipWith(t, archiveEntries) },
		"bundle.whl":     func(t *testing.T) string { return zipWith(t, archiveEntries) },
	}
	for name, build := range formats {
		t.Run(name, func(t *testing.T) {
			ctx := context.Background()
			registry, fsys, _ := archiveRegistry(t, archiveTargets[1])
			writeMem(t, fsys, name, build(t))

			listed, err := files.ListArchive(files.ListArchiveParams{
				Ctx: ctx, Registry: registry, FilePath: name, Serial: archiveSerial,
			})
			if err != nil {
				t.Fatalf("ListArchive failed: %v", err)
			}
			if got := nodeNames(listed); !slices.Equal(got, []string{"nested/", "top.txt"}) {
				t.Errorf("listed %v, want [nested/ top.txt]", got)
			}
			if got := readEntry(t, registry, archiveSerial, name, "nested/inner.txt"); got != "inner" {
				t.Errorf("nested/inner.txt = %q, want inner", got)
			}
			found, err := files.FindArchive(files.FindArchiveParams{
				Ctx: ctx, Registry: registry, FilePath: name + "/top.txt", Serial: archiveSerial,
			})
			if err != nil || !found.Found || found.ArchivePath != name || found.EntryPath != "top.txt" {
				t.Errorf("FindArchive(%s/top.txt) = %+v, %v; want the entry top.txt of %s", name, found, err, name)
			}

			extracted, err := files.ExtractArchive(files.ExtractArchiveParams{
				Ctx: ctx, Registry: registry, FilePath: name, Serial: archiveSerial,
			})
			if err != nil {
				t.Fatalf("ExtractArchive failed: %v", err)
			}
			if extracted != "bundle" {
				t.Errorf("extracted into %q, want bundle", extracted)
			}
			if got := readMem(t, fsys, "bundle/nested/inner.txt"); got != "inner" {
				t.Errorf("bundle/nested/inner.txt = %q, want inner", got)
			}
		})
	}
}

// A bare .zst, .xz or .bz2 is one compressed file, like a bare .gz: it lists
// as that file and decompresses beside itself.
func TestBareCompressedStreamsAreOneFile(t *testing.T) {
	t.Parallel()
	formats := map[string]archiver.Compressor{
		"notes.txt.zst": archiver.Zstd{},
		"notes.txt.xz":  archiver.Xz{},
		"notes.txt.bz2": archiver.Bz2{},
	}
	for name, c := range formats {
		t.Run(name, func(t *testing.T) {
			ctx := context.Background()
			registry, fsys, _ := archiveRegistry(t, archiveTargets[1])
			writeMem(t, fsys, name, compressed(t, c, "hello"))

			listed, err := files.ListArchive(files.ListArchiveParams{
				Ctx: ctx, Registry: registry, FilePath: name, Serial: archiveSerial,
			})
			if err != nil {
				t.Fatalf("ListArchive failed: %v", err)
			}
			if got := nodeNames(listed); !slices.Equal(got, []string{"notes.txt"}) {
				t.Errorf("listed %v, want [notes.txt]", got)
			}
			if got := readEntry(t, registry, archiveSerial, name, "notes.txt"); got != "hello" {
				t.Errorf("notes.txt = %q, want hello", got)
			}
			extracted, err := files.ExtractArchive(files.ExtractArchiveParams{
				Ctx: ctx, Registry: registry, FilePath: name, Serial: archiveSerial,
			})
			if err != nil {
				t.Fatalf("ExtractArchive failed: %v", err)
			}
			if got := readMem(t, fsys, extracted); extracted != "notes.txt" || got != "hello" {
				t.Errorf("decompressed to %q holding %q, want notes.txt holding hello", extracted, got)
			}
		})
	}
}

// The new containers obey the same limits: a jar is refused for a name that
// climbs out exactly as a .zip is.
func TestMoreContainersKeepTheSafetyLimits(t *testing.T) {
	t.Parallel()
	ops := newArchiveOps(t, "evil.jar", zipWith(t, map[string]string{"../evil.class": "x"}), files.ArchiveLimits{})
	var unsafe *files.UnsafeArchiveEntryError
	if err := ops.list(); !errors.As(err, &unsafe) {
		t.Errorf("listing a jar with an escaping name: got %v, want an UnsafeArchiveEntryError", err)
	}
	if !storageutil.IsZipArchive("evil.jar") {
		t.Error("a jar should be read as a zip")
	}
}

// archiveOps runs each archive operation Quark offers against one archive, so
// a limit is shown to hold for listing, reading and extracting alike.
type archiveOps struct {
	registry vfs.Registry
	fsys     vfs.VFS
	path     string
	limits   files.ArchiveLimits
}

func newArchiveOps(t *testing.T, name, archive string, limits files.ArchiveLimits) archiveOps {
	t.Helper()
	registry, fsys, _ := archiveRegistry(t, archiveTargets[1])
	writeMem(t, fsys, name, archive)
	return archiveOps{registry: registry, fsys: fsys, path: name, limits: limits}
}

func (o archiveOps) list() error {
	_, err := files.ListArchive(files.ListArchiveParams{
		Ctx: context.Background(), Registry: o.registry, Limits: o.limits, FilePath: o.path, Serial: archiveSerial,
	})
	return err
}

// read opens entry and reads it to the end, which is where a stream that
// declared nothing finds out it is too big.
func (o archiveOps) read(entry string) error {
	opened, err := files.OpenArchiveEntry(files.OpenArchiveEntryParams{
		Ctx: context.Background(), Registry: o.registry, Limits: o.limits,
		ArchivePath: o.path, EntryPath: entry, Serial: archiveSerial,
	})
	if err != nil {
		return err
	}
	defer opened.Reader.Close()
	_, err = io.Copy(io.Discard, opened.Reader)
	return err
}

// extract extracts the archive and fails the test if a refused extraction left
// anything beside it.
func (o archiveOps) extract(t *testing.T) error {
	t.Helper()
	_, err := files.ExtractArchive(files.ExtractArchiveParams{
		Ctx: context.Background(), Registry: o.registry, Limits: o.limits, FilePath: o.path, Serial: archiveSerial,
	})
	if err != nil {
		if got := listNames(t, o.fsys, ""); !slices.Equal(got, []string{o.path}) {
			t.Errorf("after a refused extraction the folder holds %v, want only %s", got, o.path)
		}
	}
	return err
}

// wantLimit fails unless err is an ArchiveLimitError for limit, inside the
// UnsupportedError the handler answers with 400.
func wantLimit(t *testing.T, op string, err error, limit files.ArchiveLimit) {
	t.Helper()
	var unsupported *files.UnsupportedError
	var limitErr *files.ArchiveLimitError
	if !errors.As(err, &unsupported) || !errors.As(err, &limitErr) {
		t.Fatalf("%s: got %T %v, want an ArchiveLimitError inside an UnsupportedError", op, err, err)
	}
	if limitErr.Limit != limit {
		t.Errorf("%s: tripped the %s limit, want %s", op, limitErr.Limit, limit)
	}
}

// zeroZip builds a zip of entries, each size zero bytes deflated: a
// megabyte of zeros is about a kilobyte stored, the shape of a zip bomb.
func zeroZip(t *testing.T, size int64, names ...string) string {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for _, name := range names {
		w, err := zw.CreateHeader(&zip.FileHeader{Name: name, Method: zip.Deflate})
		if err == nil {
			_, err = io.Copy(w, io.LimitReader(zeroReader{}, size))
		}
		if err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.String()
}

// rawZip builds a one-entry stored zip whose header says whatever h says,
// around content.
func rawZip(t *testing.T, h zip.FileHeader, content string) string {
	t.Helper()
	h.CRC32 = crc32.ChecksumIEEE([]byte(content))
	h.CompressedSize64 = uint64(len(content))
	if h.UncompressedSize64 == 0 {
		h.UncompressedSize64 = uint64(len(content))
	}
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	w, err := zw.CreateRaw(&h)
	if err == nil {
		_, err = w.Write([]byte(content))
	}
	if err == nil {
		err = zw.Close()
	}
	if err != nil {
		t.Fatal(err)
	}
	return buf.String()
}

// tarOf builds an uncompressed tar of regular files, in the order given.
func tarOf(t *testing.T, entries ...[2]string) string {
	t.Helper()
	var buf bytes.Buffer
	tw := tar.NewWriter(&buf)
	for _, e := range entries {
		err := tw.WriteHeader(&tar.Header{Name: e[0], Typeflag: tar.TypeReg, Size: int64(len(e[1])), Mode: 0o644})
		if err == nil {
			_, err = tw.Write([]byte(e[1]))
		}
		if err != nil {
			t.Fatal(err)
		}
	}
	if err := tw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.String()
}

// One entry more than MaxEntries refuses the archive for every operation.
func TestArchiveRefusesTooManyEntries(t *testing.T) {
	t.Parallel()
	ops := newArchiveOps(t, "many.zip", zipWith(t, map[string]string{"a": "1", "b": "2", "c": "3"}),
		files.ArchiveLimits{MaxEntries: 2})
	wantLimit(t, "list", ops.list(), files.ArchiveLimitEntries)
	wantLimit(t, "extract", ops.extract(t), files.ArchiveLimitEntries)

	ops.limits.MaxEntries = 3
	if err := ops.list(); err != nil {
		t.Errorf("an archive at the entry limit should list: %v", err)
	}
}

// A zip bomb: a kilobyte that deflates to a megabyte. Its header is honest,
// so reading or extracting the entry is refused before a byte is inflated,
// while listing it, which inflates nothing, still works.
func TestArchiveRefusesAnEntryOverItsSize(t *testing.T) {
	t.Parallel()
	bomb := zeroZip(t, 1<<20, "zeros.bin")
	if len(bomb) > 8<<10 {
		t.Fatalf("the fixture is %d bytes; it should be a small file that inflates", len(bomb))
	}
	ops := newArchiveOps(t, "bomb.zip", bomb, files.ArchiveLimits{MaxEntryBytes: 64 << 10})
	if err := ops.list(); err != nil {
		t.Errorf("listing reads headers only and should work: %v", err)
	}
	wantLimit(t, "read", ops.read("zeros.bin"), files.ArchiveLimitEntryBytes)
	wantLimit(t, "extract", ops.extract(t), files.ArchiveLimitEntryBytes)
}

// A bare gzip says nothing of its size, so the cap is only found by reading:
// the served stream stops at it, and so does the extraction.
func TestArchiveCapsAStreamThatDeclaresNothing(t *testing.T) {
	t.Parallel()
	var buf bytes.Buffer
	gw := gzip.NewWriter(&buf)
	if _, err := io.Copy(gw, io.LimitReader(zeroReader{}, 1<<20)); err != nil {
		t.Fatal(err)
	}
	if err := gw.Close(); err != nil {
		t.Fatal(err)
	}

	ops := newArchiveOps(t, "zeros.gz", buf.String(), files.ArchiveLimits{MaxEntryBytes: 64 << 10})
	wantLimit(t, "read", ops.read("zeros"), files.ArchiveLimitEntryBytes)
	wantLimit(t, "extract", ops.extract(t), files.ArchiveLimitEntryBytes)

	// Under the entry limit but over the total, the extraction is still
	// refused: the total counts what is actually written.
	ops.limits = files.ArchiveLimits{MaxTotalBytes: 64 << 10}
	wantLimit(t, "extract", ops.extract(t), files.ArchiveLimitTotalBytes)
}

// Entries that each pass but between them declare more than MaxTotalBytes
// refuse the archive, listing included: the shape of 42.zip, or of a bomb
// whose entries all point at the same compressed bytes.
func TestArchiveRefusesMoreThanItsTotal(t *testing.T) {
	t.Parallel()
	cases := map[string]string{
		"bomb.zip":    zeroZip(t, 40<<10, "a.bin", "b.bin"),
		"bomb.tar.gz": gzipped(t, tarOf(t, [2]string{"a.bin", string(make([]byte, 40<<10))}, [2]string{"b.bin", string(make([]byte, 40<<10))})),
	}
	for name, archive := range cases {
		t.Run(name, func(t *testing.T) {
			ops := newArchiveOps(t, name, archive, files.ArchiveLimits{MaxTotalBytes: 64 << 10})
			wantLimit(t, "list", ops.list(), files.ArchiveLimitTotalBytes)
			wantLimit(t, "extract", ops.extract(t), files.ArchiveLimitTotalBytes)
		})
	}
}

// A header claiming more than an int64 holds is not taken for an unknown
// size: the default limits refuse it, with nothing lowered for the test.
func TestArchiveRefusesAnImpossibleDeclaredSize(t *testing.T) {
	t.Parallel()
	archive := rawZip(t, zip.FileHeader{Name: "huge.bin", Method: zip.Store, UncompressedSize64: 1<<64 - 1}, "tiny")
	ops := newArchiveOps(t, "huge.zip", archive, files.ArchiveLimits{})
	wantLimit(t, "list", ops.list(), files.ArchiveLimitTotalBytes)
}

// An entry nested deeper than MaxDepth refuses the archive.
func TestArchiveRefusesTooDeepANesting(t *testing.T) {
	t.Parallel()
	archive := zipWith(t, map[string]string{"a/b/c/d.txt": "deep"})
	ops := newArchiveOps(t, "deep.zip", archive, files.ArchiveLimits{MaxDepth: 3})
	wantLimit(t, "list", ops.list(), files.ArchiveLimitDepth)
	wantLimit(t, "read", ops.read("a/b/c/d.txt"), files.ArchiveLimitDepth)
	wantLimit(t, "extract", ops.extract(t), files.ArchiveLimitDepth)

	ops.limits.MaxDepth = 4
	if err := ops.list(); err != nil {
		t.Errorf("an entry at the depth limit should list: %v", err)
	}
}

// A name that climbs out of the archive refuses the whole archive, so nothing
// lands beside the extraction folder (Zip Slip), whichever separator it uses.
func TestArchiveRefusesEscapingNames(t *testing.T) {
	t.Parallel()
	cases := map[string]string{
		"parent.zip":    zipWith(t, map[string]string{"../evil.txt": "evil", "ok.txt": "ok"}),
		"inner.zip":     zipWith(t, map[string]string{"a/../../evil.txt": "evil"}),
		"backslash.zip": zipWith(t, map[string]string{`..\evil.txt`: "evil"}),
		// A tar streams, so a read checks only the entries before the one
		// it serves; the escaping one comes first here.
		"parent.tar": tarOf(t, [2]string{"../evil.txt", "evil"}, [2]string{"ok.txt", "ok"}),
	}
	for name, archive := range cases {
		t.Run(name, func(t *testing.T) {
			ops := newArchiveOps(t, name, archive, files.ArchiveLimits{})
			for op, err := range map[string]error{"list": ops.list(), "read": ops.read("ok.txt"), "extract": ops.extract(t)} {
				var unsupported *files.UnsupportedError
				var unsafe *files.UnsafeArchiveEntryError
				if !errors.As(err, &unsupported) || !errors.As(err, &unsafe) {
					t.Errorf("%s: got %T %v, want an UnsafeArchiveEntryError inside an UnsupportedError", op, err, err)
				}
			}
		})
	}
}

// An encrypted entry still lists, since its name is not encrypted, but
// reading or extracting it is a typed error rather than ciphertext.
func TestArchiveReportsEncryptedEntries(t *testing.T) {
	t.Parallel()
	archive := rawZip(t, zip.FileHeader{Name: "secret.txt", Method: zip.Store, Flags: 0x1}, "ciphertext")
	ops := newArchiveOps(t, "secret.zip", archive, files.ArchiveLimits{})
	if err := ops.list(); err != nil {
		t.Errorf("an encrypted archive's names should still list: %v", err)
	}
	for op, err := range map[string]error{"read": ops.read("secret.txt"), "extract": ops.extract(t)} {
		var unsupported *files.UnsupportedError
		var encrypted *files.EncryptedArchiveError
		if !errors.As(err, &unsupported) || !errors.As(err, &encrypted) {
			t.Errorf("%s: got %T %v, want an EncryptedArchiveError inside an UnsupportedError", op, err, err)
			continue
		}
		if encrypted.Name != "secret.txt" {
			t.Errorf("%s: names %q, want the entry secret.txt", op, encrypted.Name)
		}
	}
}
