package camera_test

// cspell:ignore GOPRO AUTPRINT

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"path"
	"runtime"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/camera"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

const cardSerial = "CARD01"

// fixture is a Quark with built-in storage and one camera card, both in
// memory.
type fixture struct {
	database *db.DatabaseSqlc
	registry vfs.Registry
	files    *vfstest.MemVFS
	card     *vfstest.MemVFS
	access   accessutil.Access
}

func newFixture(t *testing.T) fixture {
	t.Helper()
	f := fixture{
		database: dbtest.NewDB(t),
		registry: vfs.NewRegistry(),
		files:    vfstest.NewMemVFS(vfs.FilesNamespace("")),
		card:     vfstest.NewMemVFS(vfs.DeviceRootNamespace(cardSerial)),
	}
	if err := f.registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, f.files); err != nil {
		t.Fatal(err)
	}
	if err := f.registry.Register(vfs.Namespace{ID: vfs.DeviceRootNamespace(cardSerial)}, f.card); err != nil {
		t.Fatal(err)
	}
	loaded, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.System})
	if err != nil {
		t.Fatal(err)
	}
	f.access = loaded.Access
	return f
}

func put(t *testing.T, fsys vfs.VFS, p string, data []byte) {
	t.Helper()
	if err := fsys.Write(context.Background(), p, bytes.NewReader(data), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
}

func (f fixture) importCard(t *testing.T, eject func(string) error) camera.ImportResult {
	t.Helper()
	result, err := camera.Import(camera.ImportParams{
		Ctx:      context.Background(),
		Queries:  f.database.Queries,
		Registry: f.registry,
		Access:   f.access,
		Job: camera.JobParams{
			RelPath: camera.DefaultFolder, CardSerial: cardSerial, CardName: "EOS_DIGITAL",
			Eject: eject != nil,
		},
		Eject: eject,
	})
	if err != nil {
		t.Fatal(err)
	}
	return result
}

// snapshot is every file on fsys and its content hash, to show a card was
// left alone.
func snapshot(t *testing.T, fsys vfs.VFS) map[string]string {
	t.Helper()
	all, err := fsys.List(context.Background(), "", &vfs.ListFilter{Recursive: true})
	if err != nil {
		t.Fatal(err)
	}
	out := map[string]string{}
	for _, fi := range all {
		out[fi.Path] = fi.ContentHash
	}
	return out
}

// exifJPEG is a small JPEG, unique to seed, with an EXIF DateTimeOriginal
// written as "2006:01:02 15:04:05".
func exifJPEG(t *testing.T, seed int, taken string) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, 2, 2))
	img.Set(0, 0, color.RGBA{R: uint8(seed), G: uint8(seed >> 8), B: 40, A: 255})
	var plain bytes.Buffer
	if err := jpeg.Encode(&plain, img, &jpeg.Options{Quality: 100}); err != nil {
		t.Fatal(err)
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
	raw := plain.Bytes()
	// A comment segment carrying the seed keeps two seeds' bytes apart even
	// where the encoder rounds their colors alike.
	comment := []byte(fmt.Sprintf("seed %d", seed))
	com := []byte{0xFF, 0xFE, 0, 0}
	binary.BigEndian.PutUint16(com[2:], uint16(len(comment)+2))
	com = append(com, comment...)
	return slices.Concat(raw[:2], segment, com, raw[2:])
}

func sha(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

// Acceptance: importing 200 photos where 50 are already on the Quark copies
// 150 into their day folder, reports 50 skipped, and leaves the card as it
// was.
func TestImportCopiesNewPhotosIntoDayFoldersAndSkipsWhatIsHere(t *testing.T) {
	f := newFixture(t)
	ctx := context.Background()
	for i := range 200 {
		photo := exifJPEG(t, i, "2020:06:15 12:00:00")
		put(t, f.card, fmt.Sprintf("DCIM/100CANON/IMG_%04d.JPG", i), photo)
		if i < 50 {
			// Already on the Quark under another name: found by content.
			here := fmt.Sprintf("Phone/renamed_%d.jpg", i)
			put(t, f.files, here, photo)
			if err := f.database.Queries.UpsertPhotoHash(ctx, db.UpsertPhotoHashParams{
				RelPath: here, ContentHash: sql.NullString{String: sha(photo), Valid: true},
			}); err != nil {
				t.Fatal(err)
			}
		}
	}
	put(t, f.card, "DCIM/100CANON/._IMG_0001.JPG", []byte("mac resource fork"))
	put(t, f.card, "MISC/AUTPRINT.MRK", []byte("print order"))
	before := snapshot(t, f.card)

	result := f.importCard(t, nil)

	if result.Imported != 150 || result.Duplicates != 50 || len(result.Failed) != 0 {
		t.Fatalf("result = %+v, want 150 imported and 50 skipped", result)
	}
	day := "Camera imports/2020/2020-06-15"
	listed, err := f.files.List(ctx, day, nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(listed) != 150 {
		t.Errorf("%s holds %d files, want 150", day, len(listed))
	}
	if _, err := f.files.Stat(ctx, path.Join(day, "IMG_0050.JPG")); err != nil {
		t.Errorf("IMG_0050.JPG was not imported under its name: %v", err)
	}
	if _, err := f.files.Stat(ctx, path.Join(day, "IMG_0049.JPG")); !errors.Is(err, vfs.ErrNotFound) {
		t.Errorf("IMG_0049.JPG was already on the Quark and was copied again: %v", err)
	}
	if !maps(before, snapshot(t, f.card)) {
		t.Error("the import changed the card")
	}
	summary := read(t, f.files, "Camera imports/"+camera.SummaryName)
	for _, want := range []string{"Photos and videos imported: 150", "Already on your Quark, skipped: 50", "Could not be imported: 0"} {
		if !strings.Contains(summary, want) {
			t.Errorf("summary lacks %q:\n%s", want, summary)
		}
	}

	// Each copy's hash was stored, so a second run copies nothing.
	again := f.importCard(t, nil)
	if again.Imported != 0 || again.Duplicates != 200 {
		t.Errorf("second run = %+v, want everything skipped", again)
	}
}

// A RAW+JPEG pair and a Live Photo's video share the JPEG's day folder, and
// one number when the name is taken there.
func TestImportKeepsPairsTogetherUnderOneName(t *testing.T) {
	f := newFixture(t)
	ctx := context.Background()
	put(t, f.card, "DCIM/100CANON/IMG_0001.JPG", exifJPEG(t, 1, "2021:03:04 08:00:00"))
	put(t, f.card, "DCIM/100CANON/IMG_0001.CR2", []byte("raw sensor data"))
	put(t, f.card, "DCIM/100CANON/IMG_0001.MOV", []byte("live photo video"))
	day := "Camera imports/2021/2021-03-04"
	// A different photo from another card already holds the name.
	put(t, f.files, path.Join(day, "IMG_0001.JPG"), []byte("someone else's photo"))

	result := f.importCard(t, nil)

	if result.Imported != 3 {
		t.Fatalf("result = %+v, want the three files imported", result)
	}
	for _, name := range []string{"IMG_0001_(1).JPG", "IMG_0001_(1).CR2", "IMG_0001_(1).MOV"} {
		if _, err := f.files.Stat(ctx, path.Join(day, name)); err != nil {
			t.Errorf("%s is not in %s: %v", name, day, err)
		}
	}
	if got := read(t, f.files, path.Join(day, "IMG_0001.JPG")); got != "someone else's photo" {
		t.Errorf("the photo already there was overwritten: %q", got)
	}
}

// A file the card cannot give up is named in the summary, and the rest are
// imported; asking to eject ejects the card once done.
func TestImportReportsFailuresByNameAndEjects(t *testing.T) {
	f := newFixture(t)
	put(t, f.card, "DCIM/100CANON/IMG_0001.JPG", exifJPEG(t, 1, "2021:03:04 08:00:00"))
	put(t, f.card, "DCIM/100CANON/IMG_0002.JPG", exifJPEG(t, 2, "2021:03:04 08:00:00"))
	broken := &failingOpen{VFS: f.card, path: "DCIM/100CANON/IMG_0002.JPG"}
	f.registry.Unregister(vfs.DeviceRootNamespace(cardSerial))
	if err := f.registry.Register(vfs.Namespace{ID: vfs.DeviceRootNamespace(cardSerial)}, broken); err != nil {
		t.Fatal(err)
	}
	var ejected []string
	result := f.importCard(t, func(serial string) error {
		ejected = append(ejected, serial)
		return nil
	})

	if result.Imported != 1 || len(result.Failed) != 1 || result.Failed[0].Name != "IMG_0002.JPG" {
		t.Fatalf("result = %+v, want IMG_0002.JPG failed and the other imported", result)
	}
	if !slices.Equal(ejected, []string{cardSerial}) || !result.Ejected {
		t.Errorf("ejected %v, result %+v; want the card ejected", ejected, result)
	}
	summary := read(t, f.files, "Camera imports/"+camera.SummaryName)
	for _, want := range []string{"IMG_0002.JPG: " + camera.ReasonUnreadable, "The card was ejected"} {
		if !strings.Contains(summary, want) {
			t.Errorf("summary lacks %q:\n%s", want, summary)
		}
	}
}

// A video carries no EXIF date, so it goes by its modification time.
func TestImportDatesAVideoByItsModificationTime(t *testing.T) {
	f := newFixture(t)
	put(t, f.card, "DCIM/100GOPRO/GX010001.MP4", []byte("video"))
	result := f.importCard(t, nil)
	if result.Imported != 1 {
		t.Fatalf("result = %+v", result)
	}
	now := time.Now()
	day := path.Join("Camera imports", now.Format("2006"), now.Format("2006-01-02"), "GX010001.MP4")
	if _, err := f.files.Stat(context.Background(), day); err != nil {
		t.Errorf("the video is not at %s: %v", day, err)
	}
}

func TestScanAndOffer(t *testing.T) {
	f := newFixture(t)
	ctx := context.Background()
	put(t, f.card, "DCIM/100CANON/IMG_0001.JPG", []byte("a"))
	put(t, f.card, "DCIM/100CANON/IMG_0001.CR2", []byte("bb"))
	put(t, f.card, "DCIM/100CANON/MVI_0002.MOV", []byte("ccc"))
	put(t, f.card, "DCIM/100CANON/IMG_0001.THM", []byte("thumbnail"))

	offer, err := camera.GetOffer(camera.GetOfferParams{Ctx: ctx, Registry: f.registry, Serial: cardSerial})
	if err != nil {
		t.Fatal(err)
	}
	want := camera.Offer{
		DeviceSerial: cardSerial, Photos: 2, Videos: 1, Bytes: 6, DestinationPath: camera.DefaultFolder,
	}
	if offer != want {
		t.Errorf("offer = %+v, want %+v", offer, want)
	}

	// A USB stick without DCIM is not a camera card.
	stick := vfstest.NewMemVFS(vfs.DeviceRootNamespace("STICK"))
	put(t, stick, "Documents/notes.txt", []byte("notes"))
	if err := f.registry.Register(vfs.Namespace{ID: vfs.DeviceRootNamespace("STICK")}, stick); err != nil {
		t.Fatal(err)
	}
	if _, err := camera.GetOffer(camera.GetOfferParams{Ctx: ctx, Registry: f.registry, Serial: "STICK"}); !errors.Is(err, camera.ErrNotCameraCard) {
		t.Errorf("offer for a stick = %v, want ErrNotCameraCard", err)
	}
	if camera.IsCameraCard(ctx, f.registry, "STICK") || !camera.IsCameraCard(ctx, f.registry, cardSerial) {
		t.Error("IsCameraCard told the stick and the card apart wrongly")
	}
	offers, err := camera.Offers(ctx, f.registry, nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(offers) != 1 || offers[0].DeviceSerial != cardSerial {
		t.Errorf("offers = %+v, want the card alone", offers)
	}
}

func TestStartImport(t *testing.T) {
	f := newFixture(t)
	ctx := context.Background()
	put(t, f.card, "DCIM/100CANON/IMG_0001.JPG", []byte("a"))
	queue := jobutil.NewQueue(jobutil.NewQueueParams{Database: f.database})
	queue.Register(jobutil.RegisterParams{Kind: camera.Kind, Handler: jobutil.Handler{
		Run: func(context.Context, json.RawMessage, func(float64)) error { return nil },
	}})
	start := func(dest string) (jobutil.Job, error) {
		return camera.StartImport(camera.StartImportParams{
			Ctx: ctx, Registry: f.registry, Queue: queue, Access: f.access,
			CardSerial: cardSerial, DestinationSerial: dest, DestinationPath: "Trips/Camera",
		})
	}

	if _, err := start(cardSerial); !errors.Is(err, camera.ErrDestinationIsCard) {
		t.Errorf("import onto the card = %v, want ErrDestinationIsCard", err)
	}
	if _, err := start("GONE"); !errors.Is(err, camera.ErrDestinationNotFound) {
		t.Errorf("import onto a missing drive = %v, want ErrDestinationNotFound", err)
	}
	job, err := start("")
	if err != nil {
		t.Fatal(err)
	}
	if job.Kind != camera.Kind || job.Status != jobutil.StatusPending {
		t.Errorf("job = %+v", job)
	}
	if serial, relPath := job.Source(); serial != "" || relPath != "Trips/Camera" {
		t.Errorf("job source = %q %q, want the destination", serial, relPath)
	}
	if _, err := start(""); !errors.Is(err, camera.ErrImportRunning) {
		t.Errorf("a second import = %v, want ErrImportRunning", err)
	}
	offer, err := camera.GetOffer(camera.GetOfferParams{Ctx: ctx, Registry: f.registry, Queue: queue, Serial: cardSerial})
	if err != nil {
		t.Fatal(err)
	}
	if offer.ActiveJobID != job.ID || offer.DestinationPath != "Trips/Camera" {
		t.Errorf("offer = %+v, want the running import and its folder", offer)
	}
}

// Moving a large video costs a copy buffer, not the file: the card is read
// twice, to hash and to copy, and neither read is held.
func TestImportStreamsALargeVideo(t *testing.T) {
	const size = int64(512 << 20)
	f := newFixture(t)
	card := &patternCard{name: "DCIM/100GOPRO/GX010001.MP4", size: size}
	sink := &sinkVFS{}
	registry := vfs.NewRegistry()
	_ = registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, sink)
	_ = registry.Register(vfs.Namespace{ID: vfs.DeviceRootNamespace(cardSerial)}, card)

	var before, after runtime.MemStats
	runtime.GC()
	runtime.ReadMemStats(&before)
	result, err := camera.Import(camera.ImportParams{
		Ctx: context.Background(), Queries: f.database.Queries, Registry: registry, Access: f.access,
		Job: camera.JobParams{RelPath: camera.DefaultFolder, CardSerial: cardSerial},
	})
	runtime.ReadMemStats(&after)
	if err != nil {
		t.Fatal(err)
	}
	if result.Imported != 1 || sink.written != size {
		t.Fatalf("result = %+v, wrote %d bytes; want the whole video", result, sink.written)
	}
	if allocated := after.TotalAlloc - before.TotalAlloc; allocated > 16<<20 {
		t.Errorf("importing a %d MiB video allocated %d MiB", size>>20, allocated>>20)
	}
}

func read(t *testing.T, fsys vfs.VFS, p string) string {
	t.Helper()
	file, err := fsys.Open(context.Background(), p)
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	b, err := io.ReadAll(file)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func maps(a, b map[string]string) bool {
	if len(a) != len(b) {
		return false
	}
	for k, v := range a {
		if b[k] != v {
			return false
		}
	}
	return true
}

// failingOpen is a card whose file at path will not open.
type failingOpen struct {
	vfs.VFS
	path string
}

func (c *failingOpen) Open(ctx context.Context, p string) (vfs.File, error) {
	if p == c.path {
		return nil, errors.New("I/O error")
	}
	return c.VFS.Open(ctx, p)
}

// patternCard is a card holding one generated video of size bytes, read
// without ever being held.
type patternCard struct {
	vfs.VFS
	name string
	size int64
}

func (c *patternCard) List(_ context.Context, p string, _ *vfs.ListFilter) ([]vfs.FileInfo, error) {
	if p == "" {
		return []vfs.FileInfo{{Name: "DCIM", Path: "DCIM", IsDir: true}}, nil
	}
	return []vfs.FileInfo{{
		Name: path.Base(c.name), Path: c.name, Size: c.size, ModTime: time.Now(),
		MimeType: vfs.MimeTypeForName(c.name),
	}}, nil
}

func (c *patternCard) Open(context.Context, string) (vfs.File, error) {
	return &patternFile{size: c.size}, nil
}

// patternFile is size bytes of a repeating pattern.
type patternFile struct {
	size, off int64
}

func (p *patternFile) ReadAt(b []byte, off int64) (int, error) {
	if off >= p.size {
		return 0, io.EOF
	}
	n := int(min(int64(len(b)), p.size-off))
	for i := range n {
		b[i] = byte((off + int64(i)) % 251)
	}
	if n < len(b) {
		return n, io.EOF
	}
	return n, nil
}

func (p *patternFile) Read(b []byte) (int, error) {
	n, err := p.ReadAt(b, p.off)
	p.off += int64(n)
	if err == io.EOF && n > 0 {
		err = nil
	}
	return n, err
}

func (p *patternFile) Seek(offset int64, whence int) (int64, error) {
	switch whence {
	case io.SeekStart:
		p.off = offset
	case io.SeekCurrent:
		p.off += offset
	case io.SeekEnd:
		p.off = p.size + offset
	}
	return p.off, nil
}

func (p *patternFile) Close() error { return nil }

// sinkVFS is a destination that counts what is written to it and keeps
// nothing.
type sinkVFS struct {
	vfs.VFS
	written int64
}

func (s *sinkVFS) Stat(context.Context, string) (vfs.FileInfo, error) {
	return vfs.FileInfo{}, vfs.ErrNotFound
}

func (s *sinkVFS) MkdirAll(context.Context, string) error { return nil }

func (s *sinkVFS) Write(_ context.Context, p string, r io.Reader, _ vfs.WriteOptions) error {
	n, err := io.Copy(io.Discard, r)
	if !strings.HasSuffix(p, camera.SummaryName) {
		s.written += n
	}
	return err
}

func (s *sinkVFS) Open(context.Context, string) (vfs.File, error) {
	return nil, vfs.ErrNotFound
}
