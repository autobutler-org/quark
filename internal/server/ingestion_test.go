package server

// cspell:ignore nendobj nstartxref

import (
	"bytes"
	"context"
	"fmt"
	"image"
	"image/jpeg"
	"math"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/searchutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// listCountingVFS counts root directory List calls to verify a single canonical
// walk drives file_index and all extractors.
type listCountingVFS struct {
	vfs.VFS
	rootLists atomic.Int64
}

func (l *listCountingVFS) List(ctx context.Context, p string, filter *vfs.ListFilter) ([]vfs.FileInfo, error) {
	if p == "" {
		l.rootLists.Add(1)
	}
	return l.VFS.List(ctx, p, filter)
}

func tinyJPEG(t *testing.T) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, image.NewRGBA(image.Rect(0, 0, 16, 16)), nil); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// TestUnifiedIngestion_SingleWalkDrivesAllExtractors proves that startup walks
// each device once and populates file_index, content FTS, music tracks, and
// photo hashes (and warms thumbnails) and the book library, while preserving the #2378 licensing
// boundary for video/3D files.
func TestUnifiedIngestion_SingleWalkDrivesAllExtractors(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	database := dbtest.NewDB(t)
	bus := eventbus.New()
	reg := vfs.NewRegistry()
	mem := &listCountingVFS{VFS: vfstest.NewMemVFS(vfs.FilesNamespace(""))}
	if err := reg.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, mem); err != nil {
		t.Fatal(err)
	}

	ctx := context.Background()
	if err := mem.Write(ctx, "docs/hello.txt", bytes.NewReader([]byte("unified pipeline text")), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	if err := mem.Write(ctx, "music/song.flac", bytes.NewReader(flacTrack("Unified")), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	if err := mem.Write(ctx, "books/manual.pdf", bytes.NewReader(bookPDF("Unified Manual")), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	if err := mem.Write(ctx, "photos/pic.jpg", bytes.NewReader(tinyJPEG(t)), vfs.WriteOptions{ContentType: "image/jpeg"}); err != nil {
		t.Fatal(err)
	}
	// Video must never be matched by the server thumbnail warmer (#2378).
	if err := mem.Write(ctx, "videos/clip.mp4", bytes.NewReader([]byte("mp4")), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}

	// Pre-seed one music row so startup runs incremental inline music scan
	// rather than deferring to the first-start rescan job.
	if _, err := database.Queries.UpsertMusicTrack(ctx, db.UpsertMusicTrackParams{
		Serial: "", RelPath: "music/old.flac", Title: "Old", AlbumKey: "k",
	}); err != nil {
		t.Fatal(err)
	}

	deps := NewDeps()
	deps.Database = database
	deps.EventBus = bus
	deps.VFSRegistry = reg
	deps.IOSemaphore = iosemutil.New()
	deps.JobQueue = jobutil.NewQueue(jobutil.NewQueueParams{Database: database, EventBus: bus})

	ing := newIngestion(deps)
	t.Cleanup(ing.stop)

	// Verify licensing boundary (#2378) on thumbnailExtractor.Matches.
	for _, rejected := range []string{"videos/clip.mp4", "models/mesh.glb", ".trash/a/pic.jpg", "docs/hello.txt"} {
		if ing.thumbs.Matches(rejected) {
			t.Errorf("thumbnailExtractor.Matches(%q) = true, want false", rejected)
		}
	}
	// The Quark decodes HEIC itself (#4202).
	for _, matched := range []string{"photos/pic.jpg", "photos/iphone.heic"} {
		if !ing.thumbs.Matches(matched) {
			t.Errorf("thumbnailExtractor.Matches(%q) = false, want true", matched)
		}
	}

	runCtx, cancel := context.WithCancel(context.Background())
	var rt serviceRuntime
	rt.cancel = cancel
	rt.ingestion = ing
	ing.start(runCtx, rt.goLoop)

	deadline := time.Now().Add(5 * time.Second)
	for {
		hits, err := searchutil.Search(ctx, database.Db, "unified", 10)
		if err != nil {
			t.Fatal(err)
		}
		tracks, err := database.Queries.ListMusicTracksAfter(ctx, db.ListMusicTracksAfterParams{Limit: 10})
		if err != nil {
			t.Fatal(err)
		}
		status, err := photos.IndexStatus(photos.IndexStatusParams{Control: deps.PhotoIndex})
		if err != nil {
			t.Fatal(err)
		}
		bookRows, err := database.Queries.ListBooks(ctx, db.ListBooksParams{Serials: `[""]`, Pattern: "%", AfterFirst: math.MinInt64, Limit: 10})
		if err != nil {
			t.Fatal(err)
		}
		if len(hits) == 1 && len(tracks) == 1 && tracks[0].Title == "Unified" &&
			len(bookRows) == 1 && bookRows[0].Title == "Unified Manual" &&
			status.LastRunAt != nil && !status.Running && status.Hashed >= 1 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for unified startup: hits=%d tracks=%+v books=%+v photoStatus=%+v", len(hits), tracks, bookRows, status)
		}
		time.Sleep(20 * time.Millisecond)
	}

	if got := mem.rootLists.Load(); got != 1 {
		t.Errorf("root directory was listed %d times during unified startup, want 1", got)
	}
	if got := deps.FileIndex.Search("pic.jpg", nil); len(got) != 1 {
		t.Errorf("file_index missing pic.jpg: %+v", got)
	}

	stopWorkers(t, rt.stop)
}

// stopWorkers stops the background workers and fails with every goroutine's stack
// if one is still running. They stop within milliseconds; the limit is long
// because a loaded CI machine can stall a file or database write for seconds
// (#5924).
func stopWorkers(t *testing.T, stop func(time.Duration) bool) {
	t.Helper()
	if !stop(30 * time.Second) {
		stacks := make([]byte, 1<<20)
		stacks = stacks[:runtime.Stack(stacks, true)]
		t.Fatalf("background workers did not stop; still running:\n%s", stacks)
	}
}

// bookPDF is a minimal PDF whose information dictionary names its title.
func bookPDF(title string) []byte {
	var buf bytes.Buffer
	buf.WriteString("%PDF-1.4\n")
	offsets := make([]int, 0, 3)
	for _, obj := range []string{
		"<< /Type /Catalog /Pages 2 0 R >>",
		"<< /Type /Pages /Kids [] /Count 0 >>",
		"<< /Title (" + title + ") >>",
	} {
		offsets = append(offsets, buf.Len())
		fmt.Fprintf(&buf, "%d 0 obj\n%s\nendobj\n", len(offsets), obj)
	}
	xref := buf.Len()
	buf.WriteString("xref\n0 4\n0000000000 65535 f \n")
	for _, off := range offsets {
		fmt.Fprintf(&buf, "%010d 00000 n \n", off)
	}
	fmt.Fprintf(&buf, "trailer\n<< /Size 4 /Root 1 0 R /Info 3 0 R >>\nstartxref\n%d\n%%%%EOF\n", xref)
	return buf.Bytes()
}

// TestBookExtractor_LiveEvents drives the book library through the pipeline's
// file events: an upload indexes, a folder move rewrites paths without a
// read, a delete drops, an unplugged drive loses its rows, and each change
// announces book_library_changed.
func TestBookExtractor_LiveEvents(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	database := dbtest.NewDB(t)
	bus := eventbus.New()
	reg := vfs.NewRegistry()
	internal := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	usb := vfstest.NewMemVFS(vfs.FilesNamespace("USB-1"))
	for serial, fsys := range map[string]vfs.VFS{"": internal, "USB-1": usb} {
		if err := reg.Register(vfs.Namespace{ID: vfs.FilesNamespace(serial)}, fsys); err != nil {
			t.Fatal(err)
		}
	}
	ctx := context.Background()
	for _, w := range []struct {
		fsys vfs.VFS
		path string
	}{{internal, "shelf/a.pdf"}, {internal, "shelf/b.pdf"}, {usb, "c.pdf"}} {
		if err := w.fsys.MkdirAll(ctx, "shelf"); err != nil {
			t.Fatal(err)
		}
		if err := w.fsys.Write(ctx, w.path, bytes.NewReader(bookPDF(w.path)), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}

	books := newBookExtractor(bus, database.Db, reg)
	books.changes.delay = 10 * time.Millisecond
	t.Cleanup(books.changes.stop)
	events, unsub := bus.Subscribe("test")
	t.Cleanup(unsub)
	pipeline := indexutil.NewPipeline(indexutil.PipelineParams{
		Index: indexutil.NewFileIndex(database), Registry: reg, Extractors: []indexutil.Extractor{books},
	})

	paths := func() []string {
		t.Helper()
		list, err := database.Queries.ListBooks(ctx, db.ListBooksParams{Serials: `["", "USB-1"]`, Pattern: "%", Sort: "title", AfterFirst: math.MinInt64, Limit: 10})
		if err != nil {
			t.Fatal(err)
		}
		out := []string{}
		for _, row := range list {
			out = append(out, row.DeviceSerial+":"+row.RelPath)
		}
		slices.Sort(out)
		return out
	}
	expectChange := func(serial string) {
		t.Helper()
		timeout := time.After(2 * time.Second)
		for {
			select {
			case evt := <-events:
				if evt.Kind == eventbus.EventBookLibraryChanged && evt.DeviceSerial == serial {
					return
				}
			case <-timeout:
				t.Fatalf("no book_library_changed for %q", serial)
			}
		}
	}

	pipeline.Startup(ctx)
	if got := paths(); !slices.Equal(got, []string{":shelf/a.pdf", ":shelf/b.pdf", "USB-1:c.pdf"}) {
		t.Fatalf("after startup = %v", got)
	}
	expectChange("")

	if err := internal.Write(ctx, "new.pdf", bytes.NewReader(bookPDF("New")), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	pipeline.HandleEvent(ctx, eventbus.Event{Kind: eventbus.EventUpload, Path: "new.pdf"})
	expectChange("")

	if err := internal.Move(ctx, "shelf", "library"); err != nil {
		t.Fatal(err)
	}
	pipeline.HandleEvent(ctx, eventbus.Event{Kind: eventbus.EventMove, Path: "shelf", NewPath: "library"})
	pipeline.HandleEvent(ctx, eventbus.Event{Kind: eventbus.EventDelete, Path: "new.pdf"})
	if got := paths(); !slices.Equal(got, []string{":library/a.pdf", ":library/b.pdf", "USB-1:c.pdf"}) {
		t.Fatalf("after move and delete = %v", got)
	}
	expectChange("")

	reg.Unregister(vfs.FilesNamespace("USB-1"))
	pipeline.SyncDevices(ctx)
	if got := paths(); !slices.Equal(got, []string{":library/a.pdf", ":library/b.pdf"}) {
		t.Fatalf("after unplug = %v", got)
	}
	expectChange("USB-1")
}

// TestSetupServices_GracefulShutdown verifies that setupServices wires a root
// context through every background worker, periodic loop, USB monitor, upload
// sweeper, and job queue, and drains cleanly without hanging or os.Exit.
func TestSetupServices_GracefulShutdown(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	if err := os.MkdirAll(filepath.Join(home, ".autobutler", "data", "files"), 0o755); err != nil {
		t.Fatal(err)
	}

	database := dbtest.NewDB(t)
	bus := eventbus.New()
	svc := storageutil.NewStorageService(staticNoopDetector{})
	reg := vfs.NewRegistry()
	if err := reg.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, vfstest.NewMemVFS(vfs.FilesNamespace(""))); err != nil {
		t.Fatal(err)
	}

	deps := NewDeps()
	deps.Database = database
	deps.EventBus = bus
	deps.StorageService = svc
	deps.VFSRegistry = reg
	deps.IOSemaphore = iosemutil.New()
	deps.JobQueue = jobutil.NewQueue(jobutil.NewQueueParams{Database: database, EventBus: bus})

	ctx, cancel := context.WithCancel(context.Background())
	rt, err := setupServices(ctx, deps)
	if err != nil {
		t.Fatalf("setupServices: %v", err)
	}
	if deps.FileIndex == nil {
		t.Fatal("setupServices did not populate deps.FileIndex")
	}

	cancel()
	stopWorkers(t, rt.stop)
}

type staticNoopDetector struct{}

func (staticNoopDetector) DetectDevices() ([]storageutil.Device, error) { return nil, nil }

// TestHashExtractor_HashesInTheBackground runs the server's own pipeline: the
// startup walk and a later upload each lead to a pass, hashes of files gone
// from the drive are dropped, and an unplugged drive keeps its own (#5577).
func TestHashExtractor_HashesInTheBackground(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	ctx := context.Background()
	deps := NewDeps()
	deps.Database = dbtest.NewDB(t)
	deps.EventBus = eventbus.New()
	deps.VFSRegistry = vfs.NewRegistry()
	deps.IOSemaphore = iosemutil.New()
	deps.JobQueue = jobutil.NewQueue(jobutil.NewQueueParams{Database: deps.Database, EventBus: deps.EventBus})
	mem := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	if err := deps.VFSRegistry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, mem); err != nil {
		t.Fatal(err)
	}
	write := func(p string) {
		t.Helper()
		if err := mem.Write(ctx, p, bytes.NewReader([]byte(p)), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	write("a.txt")
	for _, row := range []db.UpsertFileHashParams{{RelPath: "gone.txt", ContentHash: "x"}, {DeviceSerial: "USB-1", RelPath: "b.txt", ContentHash: "x"}} {
		if err := deps.Database.Queries.UpsertFileHash(ctx, row); err != nil {
			t.Fatal(err)
		}
	}

	ing := newIngestion(deps)
	t.Cleanup(ing.stop)
	ing.hashes.delay = 10 * time.Millisecond
	ing.hashes.params.Now = func() time.Time { return time.Now().Add(time.Hour) }
	runCtx, cancel := context.WithCancel(ctx)
	var rt serviceRuntime
	rt.cancel = cancel
	rt.ingestion = ing
	ing.start(runCtx, rt.goLoop)

	expect := func(want ...string) {
		t.Helper()
		var got []string
		for deadline := time.Now().Add(5 * time.Second); time.Now().Before(deadline); time.Sleep(10 * time.Millisecond) {
			rows, err := deps.Database.Db.Query(`SELECT device_serial || ':' || rel_path FROM file_hashes ORDER BY 1`)
			if err != nil {
				t.Fatal(err)
			}
			got = nil
			for rows.Next() {
				var s string
				if err := rows.Scan(&s); err != nil {
					t.Fatal(err)
				}
				got = append(got, s)
			}
			if err := rows.Close(); err != nil {
				t.Fatal(err)
			}
			slices.Sort(got)
			if slices.Equal(got, want) {
				return
			}
		}
		t.Fatalf("hashed = %v, want %v", got, want)
	}
	expect(":a.txt", "USB-1:b.txt")
	write("later.txt")
	deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: "later.txt"})
	expect(":a.txt", ":later.txt", "USB-1:b.txt")
	stopWorkers(t, rt.stop)
}
