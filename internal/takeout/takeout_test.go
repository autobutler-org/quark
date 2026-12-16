package takeout_test

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"sort"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/takeout"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// fixture is an account on an internal drive backed by a real directory, so
// files keep the modification times the import sets.
type fixture struct {
	root     string
	queries  db.Querier
	database *db.DatabaseSqlc
	registry vfs.Registry
	fsys     vfs.VFS
	access   accessutil.Access
	owner    int64
	bus      *eventbus.Bus
}

func newFixture(t *testing.T) fixture {
	t.Helper()
	t.Setenv("HOME", t.TempDir())
	ctx := context.Background()
	database := dbtest.NewDB(t)
	root := t.TempDir()
	local, err := vfstest.NewLocalVFS(root, vfs.FilesNamespace(""))
	if err != nil {
		t.Fatal(err)
	}
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, local); err != nil {
		t.Fatal(err)
	}
	user, err := database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "grandma", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	loaded, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.Principal{UserID: user.ID, IsAdmin: true}})
	if err != nil {
		t.Fatal(err)
	}
	return fixture{
		root: root, queries: database.Queries, database: database, registry: registry, fsys: local,
		access: loaded.Access, owner: user.ID, bus: eventbus.New(),
	}
}

// entry is one file of a fixture archive.
type entry struct {
	name    string
	content []byte
}

// writeZip writes a zip of entries at rel on the drive.
func (f fixture) writeZip(t *testing.T, rel string, entries ...entry) {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for _, e := range entries {
		w, err := zw.Create(e.name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write(e.content); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	if err := f.fsys.Write(context.Background(), rel, &buf, vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
}

// run imports the export one archive belongs to and returns what it did.
func (f fixture) run(t *testing.T, archive string) takeout.ImportResult {
	t.Helper()
	ctx := context.Background()
	queue := jobutil.NewQueue(jobutil.NewQueueParams{Database: f.database})
	queue.Register(jobutil.RegisterParams{Kind: takeout.Kind, Handler: takeout.NewHandler(takeout.NewHandlerParams{
		Database: f.database, Registry: f.registry,
	})})
	started, err := takeout.StartImport(takeout.StartImportParams{
		Ctx: ctx, Registry: f.registry, Queue: queue, Access: f.access, ArchivePath: archive,
	})
	if err != nil {
		t.Fatalf("StartImport: %v", err)
	}
	var progress []float64
	result, err := takeout.Import(takeout.ImportParams{
		Ctx: ctx, Queries: f.queries, Registry: f.registry, Access: f.access, EventBus: f.bus,
		Job:    takeout.JobParams{Serial: started.Serial, RelPath: started.RelPath, Archives: started.Archives},
		Report: func(p float64) { progress = append(progress, p) },
	})
	if err != nil {
		t.Fatalf("Import: %v", err)
	}
	if len(progress) == 0 || progress[len(progress)-1] != 1 || !slices.IsSorted(progress) {
		t.Errorf("progress should climb to 1, got %v", progress)
	}
	return result
}

// files lists every file under the import folder, relative to it.
func (f fixture) files(t *testing.T) []string {
	t.Helper()
	var out []string
	dir := filepath.Join(f.root, takeout.FolderName)
	err := filepath.WalkDir(dir, func(p string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		rel, _ := filepath.Rel(dir, p)
		out = append(out, filepath.ToSlash(rel))
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	sort.Strings(out)
	return out
}

// albumItems lists the account's albums by name, each with its photos.
func (f fixture) albumItems(t *testing.T) map[string][]string {
	t.Helper()
	ctx := context.Background()
	albums, err := f.queries.ListRootAlbums(ctx, f.owner)
	if err != nil {
		t.Fatal(err)
	}
	out := map[string][]string{}
	for _, a := range albums {
		items, err := f.queries.ListAlbumItems(ctx, a.ID)
		if err != nil {
			t.Fatal(err)
		}
		paths := []string{}
		for _, it := range items {
			paths = append(paths, it.RelPath)
		}
		sort.Strings(paths)
		out[a.Name] = paths
	}
	return out
}

// sidecar is a Takeout sidecar for title, taken at the Unix time when.
func sidecar(title string, when int64) []byte {
	return fmt.Appendf(nil, `{"title":%q,"photoTakenTime":{"timestamp":"%d","formatted":"whenever"}}`, title, when)
}

// exifJPEG is a small JPEG, distinct per seed, whose EXIF DateTimeOriginal is
// taken, written "2006:01:02 15:04:05" the way cameras write it; "" leaves
// the EXIF out.
func exifJPEG(t *testing.T, seed int, taken string) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, 32, 24))
	for y := range 24 {
		for x := range 32 {
			v := uint8((x*8 + y*seed*7) % 256)
			img.Set(x, y, color.RGBA{R: v, G: 255 - v, B: uint8(seed * 40), A: 255})
		}
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, nil); err != nil {
		t.Fatal(err)
	}
	plain := buf.Bytes()
	if taken == "" {
		return plain
	}
	const ifd0, exifIFD, dateOffset = 8, 8 + 18, 8 + 18 + 18
	value := append([]byte(taken), 0)
	tiff := new(bytes.Buffer)
	for _, v := range []any{
		[]byte("II"), uint16(42), uint32(ifd0),
		uint16(1), uint16(0x8769), uint16(4), uint32(1), uint32(exifIFD), uint32(0),
		uint16(1), uint16(0x9003), uint16(2), uint32(len(value)), uint32(dateOffset), uint32(0),
		value,
	} {
		_ = binary.Write(tiff, binary.LittleEndian, v)
	}
	payload := append([]byte("Exif\x00\x00"), tiff.Bytes()...)
	segment := []byte{0xFF, 0xE1, 0, 0}
	binary.BigEndian.PutUint16(segment[2:], uint16(len(payload)+2))
	segment = append(segment, payload...)
	return append(append(append([]byte{}, plain[:2]...), segment...), plain[2:]...)
}

const (
	root     = "Takeout/Google Photos/"
	part1    = "takeout-20241201T101010Z-001.zip"
	part2    = "takeout-20241201T101010Z-002.zip"
	otherZip = "takeout-20230101T000000Z-001.zip"
)

// The capture dates of the fixture.
var (
	// editedDate is the date a person set in Google Photos for rome.jpg,
	// years before what its camera wrote.
	editedDate = time.Date(2015, 6, 1, 12, 0, 0, 0, time.UTC)
	videoDate  = time.Date(2019, 8, 2, 9, 30, 0, 0, time.UTC)
)

// writeExport writes a two-part export laid out as Takeout lays one out:
//
//   - rome.jpg in its year folder and again in the "Trip" album, whose
//     metadata names it "Trip to Rome", with a sidecar dating it to
//     editedDate though its EXIF says 2019;
//   - beach.jpg in its year folder with no sidecar, so its EXIF date stands;
//   - clip.mp4 in the second zip, its sidecar in the first, and in the album
//     too;
//   - a photo only in the trash, and the export's HTML index.
//
// A different export beside it must not be read.
func (f fixture) writeExport(t *testing.T) {
	t.Helper()
	rome := exifJPEG(t, 1, "2019:07:01 10:00:00")
	beach := exifJPEG(t, 2, "2020:01:02 03:04:05")
	video := []byte("not really an mp4, but named like one")
	f.writeZip(t, part1,
		entry{root + "Photos from 2019/rome.jpg", rome},
		entry{root + "Photos from 2019/rome.jpg.supplemental-metadata.json", sidecar("rome.jpg", editedDate.Unix())},
		entry{root + "Trip/rome.jpg", rome},
		entry{root + "Trip/rome.jpg.json", sidecar("rome.jpg", editedDate.Unix())},
		entry{root + "Trip/metadata.json", []byte(`{"title":"Trip to Rome"}`)},
		entry{root + "Trip/clip.mp4.json", sidecar("clip.mp4", videoDate.Unix())},
		entry{root + "Photos from 2020/beach.jpg", beach},
		entry{root + "Trash/gone.jpg", exifJPEG(t, 3, "")},
		entry{root + "Trash/gone.jpg.json", sidecar("gone.jpg", 1)},
		entry{"Takeout/archive_browser.html", []byte("<html></html>")},
	)
	f.writeZip(t, part2,
		entry{root + "Trip/clip.mp4", video},
	)
	f.writeZip(t, otherZip, entry{root + "Photos from 2010/old.jpg", exifJPEG(t, 4, "")})
}

// TestImportKeepsDatesAndAlbums is the import end to end: a split export
// imports as one, each photo is stored once, the sidecar's date wins over the
// EXIF's, albums are made, the trash and the sidecars stay out, and a second
// run stores nothing.
func TestImportKeepsDatesAndAlbums(t *testing.T) {
	f := newFixture(t)
	f.writeExport(t)
	ctx := context.Background()
	events, unsubscribe := f.bus.Subscribe("test")
	defer unsubscribe()

	got := f.run(t, part2)
	if got.Imported != 3 || got.AlbumsCreated != 1 {
		t.Errorf("imported %d and made %d albums, want 3 and 1", got.Imported, got.AlbumsCreated)
	}
	wantSkips := []takeout.Skip{{Name: "gone.jpg", Folder: "Trash", Reason: takeout.ReasonInTrash}}
	if !slices.Equal(got.Skipped, wantSkips) {
		t.Errorf("skipped %v, want %v", got.Skipped, wantSkips)
	}
	wantFiles := []string{takeout.SummaryName, "Photos from 2019/rome.jpg", "Photos from 2020/beach.jpg", "Trip/clip.mp4"}
	if files := f.files(t); !slices.Equal(files, wantFiles) {
		t.Errorf("import folder holds %v, want %v", files, wantFiles)
	}
	wantAlbums := map[string][]string{"Trip to Rome": {
		"Google Photos/Photos from 2019/rome.jpg", "Google Photos/Trip/clip.mp4",
	}}
	if albums := f.albumItems(t); fmt.Sprint(albums) != fmt.Sprint(wantAlbums) {
		t.Errorf("albums %v, want %v", albums, wantAlbums)
	}

	// Every photo and video stored lands in the account's To-Do (#978); the
	// summary is not one.
	imports, err := f.queries.ListPhotoImportsSince(ctx, db.ListPhotoImportsSinceParams{UserID: f.owner})
	if err != nil {
		t.Fatal(err)
	}
	var imported []string
	for _, row := range imports {
		imported = append(imported, row.RelPath)
	}
	slices.Sort(imported)
	wantImported := []string{"Google Photos/Photos from 2019/rome.jpg", "Google Photos/Photos from 2020/beach.jpg", "Google Photos/Trip/clip.mp4"}
	if !slices.Equal(imported, wantImported) {
		t.Errorf("recorded as imported %v, want %v", imported, wantImported)
	}

	// The sidecar's date is the photo's and the video's modification time.
	for rel, want := range map[string]time.Time{
		"Photos from 2019/rome.jpg": editedDate,
		"Trip/clip.mp4":             videoDate,
	} {
		info, err := os.Stat(filepath.Join(f.root, takeout.FolderName, rel))
		if err != nil || !info.ModTime().Equal(want) {
			t.Errorf("%s modified %v (%v), want %v", rel, info.ModTime(), err, want)
		}
	}

	// The sidecar's date wins over the EXIF's, through a later EXIF reread
	// too; a photo with no sidecar keeps its EXIF date.
	rome := "Google Photos/Photos from 2019/rome.jpg"
	reread, err := f.fsys.Open(ctx, rome)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := photos.StorePhotoHashes(photos.StorePhotoHashesParams{
		Ctx: ctx, Queries: f.queries, RelPath: rome, DHash: "0123456789abcdef", Source: reread,
	}); err != nil {
		t.Fatal(err)
	}
	reread.Close()
	taken, err := photos.TakenDates(photos.TakenDatesParams{Ctx: ctx, Queries: f.queries})
	if err != nil {
		t.Fatal(err)
	}
	if at := taken[photos.DuplicatePhoto{RelPath: rome}]; !at.Equal(editedDate) {
		t.Errorf("rome.jpg taken %v, want the sidecar's %v", at, editedDate)
	}
	beachTaken := time.Date(2020, 1, 2, 3, 4, 5, 0, time.Local)
	if at := taken[photos.DuplicatePhoto{RelPath: "Google Photos/Photos from 2020/beach.jpg"}]; !at.Equal(beachTaken) {
		t.Errorf("beach.jpg taken %v, want its EXIF's %v", at, beachTaken)
	}
	meta, err := photos.Metadata(photos.MetadataParams{Ctx: ctx, Queries: f.queries, UserID: f.owner, Registry: f.registry, RelPath: rome})
	if err != nil {
		t.Fatal(err)
	}
	if meta.Exif == nil || meta.Exif.DateTaken == nil || *meta.Exif.DateTaken != editedDate.Format(time.RFC3339) {
		t.Errorf("the detail view shows %+v, want the sidecar's date", meta.Exif)
	}

	// Open clients hear of every file written.
	published := map[string]bool{}
	deadline := time.After(5 * time.Second)
	for len(published) < len(wantFiles) {
		select {
		case e := <-events:
			if e.Kind == eventbus.EventUpload {
				published[strings.TrimPrefix(e.Path, takeout.FolderName+"/")] = true
			}
		case <-deadline:
			t.Fatalf("waited for the upload events; got %v", published)
		}
	}
	for _, rel := range wantFiles {
		if !published[rel] {
			t.Errorf("no upload event for %s; got %v", rel, published)
		}
	}

	again := f.run(t, part1)
	if again.Imported != 0 || again.AlbumsCreated != 0 {
		t.Errorf("a second run imported %d and made %d albums, want none", again.Imported, again.AlbumsCreated)
	}
	if files := f.files(t); !slices.Equal(files, wantFiles) {
		t.Errorf("after a second run the import folder holds %v, want %v", files, wantFiles)
	}
	if albums := f.albumItems(t); fmt.Sprint(albums) != fmt.Sprint(wantAlbums) {
		t.Errorf("after a second run albums are %v, want %v", albums, wantAlbums)
	}
	summary, err := os.ReadFile(filepath.Join(f.root, takeout.FolderName, takeout.SummaryName))
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{
		"Photos and videos imported: 0", "Albums created: 0", takeout.ReasonAlreadyHere + ": 3",
		"rome.jpg (in Photos from 2019): " + takeout.ReasonAlreadyHere,
	} {
		if !strings.Contains(string(summary), want) {
			t.Errorf("summary lacks %q:\n%s", want, summary)
		}
	}
}

// TestImportAddsPhotosAlreadyHereToTheirAlbums: a photo the Quark holds from
// elsewhere is not stored again, and its album points at the copy it has.
func TestImportAddsPhotosAlreadyHereToTheirAlbums(t *testing.T) {
	f := newFixture(t)
	ctx := context.Background()
	photo := exifJPEG(t, 5, "")
	if err := f.fsys.MkdirAll(ctx, "Phone backup"); err != nil {
		t.Fatal(err)
	}
	if err := f.fsys.Write(ctx, "Phone backup/IMG_1.jpg", bytes.NewReader(photo), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	held, err := f.fsys.Open(ctx, "Phone backup/IMG_1.jpg")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := photos.StorePhotoHashes(photos.StorePhotoHashesParams{
		Ctx: ctx, Queries: f.queries, RelPath: "Phone backup/IMG_1.jpg", Source: held,
	}); err != nil {
		t.Fatal(err)
	}
	held.Close()
	f.writeZip(t, "takeout.zip", entry{root + "Garden/IMG_1(1).jpg", photo})

	got := f.run(t, "takeout.zip")
	if got.Imported != 0 || len(got.Skipped) != 1 || got.Skipped[0].Reason != takeout.ReasonAlreadyHere {
		t.Errorf("got %+v, want the one photo skipped as already here", got)
	}
	if albums := f.albumItems(t); !slices.Equal(albums["Garden"], []string{"Phone backup/IMG_1.jpg"}) {
		t.Errorf("albums %v, want Garden holding the copy already here", albums)
	}
}

// TestStartImportRefusesWhatIsNotAZip names the failures a caller can fix.
func TestStartImportRefusesWhatIsNotAZip(t *testing.T) {
	f := newFixture(t)
	queue := jobutil.NewQueue(jobutil.NewQueueParams{Database: f.database})
	for archive, want := range map[string]error{
		"photos.tar":  takeout.ErrNotZip,
		"missing.zip": takeout.ErrArchiveNotFound,
	} {
		_, err := takeout.StartImport(takeout.StartImportParams{
			Ctx: context.Background(), Registry: f.registry, Queue: queue, Access: f.access, ArchivePath: archive,
		})
		if !errors.Is(err, want) {
			t.Errorf("StartImport(%s) = %v, want %v", archive, err, want)
		}
	}
}

// TestImportStreamsLargeEntries is the #1705 guard for the import: a video of
// hundreds of megabytes is hashed, stored and hashed again in a few megabytes
// of heap. The archive is zeros, which compress to almost nothing, so the
// test costs disk only for the stored copy.
func TestImportStreamsLargeEntries(t *testing.T) {
	if testing.Short() {
		t.Skip("writes a large file")
	}
	const entrySize = 256 << 20
	const heapBudget = 32 << 20
	f := newFixture(t)

	out, err := os.Create(filepath.Join(f.root, "takeout.zip"))
	if err != nil {
		t.Fatal(err)
	}
	zw := zip.NewWriter(out)
	w, err := zw.Create(root + "Photos from 2021/zeros.mp4")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := io.CopyN(w, zeroReader{}, entrySize); err != nil {
		t.Fatal(err)
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	if err := out.Close(); err != nil {
		t.Fatal(err)
	}

	var got takeout.ImportResult
	allocated := allocatedBy(func() { got = f.run(t, "takeout.zip") })
	if got.Imported != 1 {
		t.Fatalf("imported %d, want 1", got.Imported)
	}
	info, err := os.Stat(filepath.Join(f.root, takeout.FolderName, "Photos from 2021", "zeros.mp4"))
	if err != nil || info.Size() != entrySize {
		t.Fatalf("stored copy: %v, %v; want %d bytes", info, err, entrySize)
	}
	if allocated > heapBudget {
		t.Errorf("importing a %d MiB entry allocated %d MiB", entrySize>>20, allocated>>20)
	}
}

// zeroReader reads zeros forever.
type zeroReader struct{}

func (zeroReader) Read(p []byte) (int, error) {
	clear(p)
	return len(p), nil
}

// allocatedBy is how many bytes fn allocated on the heap in total.
func allocatedBy(fn func()) uint64 {
	var before, after runtime.MemStats
	runtime.GC()
	runtime.ReadMemStats(&before)
	fn()
	runtime.ReadMemStats(&after)
	return after.TotalAlloc - before.TotalAlloc
}

// TestImportKeepsAFileAlreadyThere: a different file already holding a
// photo's name in the import folder is left alone, and the photo takes the
// next free name.
func TestImportKeepsAFileAlreadyThere(t *testing.T) {
	f := newFixture(t)
	ctx := context.Background()
	if err := f.fsys.MkdirAll(ctx, "Google Photos/Photos from 2019"); err != nil {
		t.Fatal(err)
	}
	if err := f.fsys.Write(ctx, "Google Photos/Photos from 2019/IMG_1.jpg", strings.NewReader("mine"), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	f.writeZip(t, "takeout.zip", entry{root + "Photos from 2019/IMG_1.jpg", exifJPEG(t, 6, "")})

	if got := f.run(t, "takeout.zip"); got.Imported != 1 {
		t.Fatalf("imported %d, want 1", got.Imported)
	}
	want := []string{takeout.SummaryName, "Photos from 2019/IMG_1 (2).jpg", "Photos from 2019/IMG_1.jpg"}
	if files := f.files(t); !slices.Equal(files, want) {
		t.Errorf("import folder holds %v, want %v", files, want)
	}
	if mine, err := os.ReadFile(filepath.Join(f.root, "Google Photos", "Photos from 2019", "IMG_1.jpg")); err != nil || string(mine) != "mine" {
		t.Errorf("the file already there reads %q, %v", mine, err)
	}
}
