package server

import (
	"bytes"
	"context"
	"image"
	"image/jpeg"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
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
// photo hashes (and warms thumbnails), while preserving the #2378 licensing
// boundary for HEIC/video/3D files.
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
	if err := mem.Write(ctx, "photos/pic.jpg", bytes.NewReader(tinyJPEG(t)), vfs.WriteOptions{ContentType: "image/jpeg"}); err != nil {
		t.Fatal(err)
	}
	// HEIC and video must never be matched by the server thumbnail warmer (#2378).
	if err := mem.Write(ctx, "photos/iphone.heic", bytes.NewReader([]byte("heic")), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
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
	for _, rejected := range []string{"photos/iphone.heic", "videos/clip.mp4", "models/mesh.glb", ".trash/a/pic.jpg", "docs/hello.txt"} {
		if ing.thumbs.Matches(rejected) {
			t.Errorf("thumbnailExtractor.Matches(%q) = true, want false", rejected)
		}
	}
	if !ing.thumbs.Matches("photos/pic.jpg") {
		t.Errorf("thumbnailExtractor.Matches(photos/pic.jpg) = false, want true")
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
		status, err := photoutil.IndexStatus(photoutil.IndexStatusParams{Control: deps.PhotoIndex})
		if err != nil {
			t.Fatal(err)
		}
		if len(hits) == 1 && len(tracks) == 1 && tracks[0].Title == "Unified" &&
			status.LastRunAt != nil && !status.Running && status.Hashed >= 1 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for unified startup: hits=%d tracks=%+v photoStatus=%+v", len(hits), tracks, status)
		}
		time.Sleep(20 * time.Millisecond)
	}

	if got := mem.rootLists.Load(); got != 1 {
		t.Errorf("root directory was listed %d times during unified startup, want 1", got)
	}
	if got := deps.FileIndex.Search("pic.jpg", nil); len(got) != 1 {
		t.Errorf("file_index missing pic.jpg: %+v", got)
	}

	if !rt.stop(5 * time.Second) {
		t.Fatal("ingestion workers did not drain cleanly on context cancellation")
	}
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
	if !rt.stop(5 * time.Second) {
		t.Fatal("setupServices background workers did not shut down within timeout")
	}
}

type staticNoopDetector struct{}

func (staticNoopDetector) DetectDevices() ([]storageutil.Device, error) { return nil, nil }
