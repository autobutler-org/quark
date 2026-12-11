package indexutil

import (
	"context"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// walkCountingVFS counts List calls on the root so tests can prove Pipeline
// walks each device only once across all registered extractors.
type walkCountingVFS struct {
	vfs.VFS
	rootLists atomic.Int64
}

func (w *walkCountingVFS) List(ctx context.Context, p string, filter *vfs.ListFilter) ([]vfs.FileInfo, error) {
	if p == "" {
		w.rootLists.Add(1)
	}
	return w.VFS.List(ctx, p, filter)
}

type recordedExtractor struct {
	name            string
	ext             string
	skipStartupWalk bool

	mu               sync.Mutex
	files            []string
	deletes          []string
	moves            []string
	dropped          []string
	scanStarts       []string
	scanFinishes     []string
	startupBegin     int
	startupCompleted int
}

func (r *recordedExtractor) Name() string { return r.name }

func (r *recordedExtractor) Matches(relPath string) bool {
	return strings.HasSuffix(strings.ToLower(relPath), r.ext)
}

func (r *recordedExtractor) OnFile(_ context.Context, f ScannedFile) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.files = append(r.files, f.Serial+":"+f.RelPath)
}

func (r *recordedExtractor) OnDelete(_ context.Context, serial, relPath string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.deletes = append(r.deletes, serial+":"+relPath)
}

func (r *recordedExtractor) OnMove(_ context.Context, _ vfs.VFS, serial, oldPath, newPath string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.moves = append(r.moves, serial+":"+oldPath+"->"+newPath)
}

func (r *recordedExtractor) OnDeviceDrop(_ context.Context, serial string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.dropped = append(r.dropped, serial)
}

func (r *recordedExtractor) BeginDeviceScan(_ context.Context, serial string, _ vfs.VFS) DeviceScanSession {
	r.mu.Lock()
	r.scanStarts = append(r.scanStarts, serial)
	r.mu.Unlock()
	return &recordedSession{parent: r, serial: serial}
}

func (r *recordedExtractor) OnStartupBegin(_ context.Context) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.startupBegin++
	return !r.skipStartupWalk
}

func (r *recordedExtractor) OnStartupComplete(_ context.Context) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.startupCompleted++
}

type recordedSession struct {
	parent *recordedExtractor
	serial string
}

func (s *recordedSession) OnScannedFile(_ context.Context, f ScannedFile) {
	s.parent.mu.Lock()
	defer s.parent.mu.Unlock()
	s.parent.files = append(s.parent.files, "scan:"+f.Serial+":"+f.RelPath)
}

func (s *recordedSession) Finish(_ context.Context, completed bool) {
	s.parent.mu.Lock()
	defer s.parent.mu.Unlock()
	status := "incomplete"
	if completed {
		status = "ok"
	}
	s.parent.scanFinishes = append(s.parent.scanFinishes, s.serial+":"+status)
}

func writeMem(t *testing.T, fsys vfs.VFS, relPath, body string) {
	t.Helper()
	if err := fsys.Write(context.Background(), relPath, strings.NewReader(body), vfs.WriteOptions{}); err != nil {
		t.Fatalf("write %q: %v", relPath, err)
	}
}

// TestPipelineStartupWalksEachDeviceOnce verifies that startup walks every
// device once, populates file_index, dispatches matching files to each
// extractor's scan session, skips extractors whose OnStartupBegin returns
// false, and runs OnStartupComplete after file_index is populated.
func TestPipelineStartupWalksEachDeviceOnce(t *testing.T) {
	reg := vfs.NewRegistry()
	internal := &walkCountingVFS{VFS: vfstest.NewMemVFS(vfs.FilesNamespace(""))}
	usb := &walkCountingVFS{VFS: vfstest.NewMemVFS(vfs.FilesNamespace("USB1"))}
	writeMem(t, internal, "docs/note.txt", "hello")
	writeMem(t, internal, "music/song.flac", "audio")
	writeMem(t, internal, ".trash/ignored.txt", "trash")
	writeMem(t, usb, "trip/pic.jpg", "jpeg")
	if err := reg.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, internal); err != nil {
		t.Fatal(err)
	}
	if err := reg.Register(vfs.Namespace{ID: vfs.FilesNamespace("USB1")}, usb); err != nil {
		t.Fatal(err)
	}

	txtExt := &recordedExtractor{name: "txt", ext: ".txt"}
	audioExt := &recordedExtractor{name: "audio", ext: ".flac", skipStartupWalk: true}
	imgExt := &recordedExtractor{name: "img", ext: ".jpg"}

	idx := newIndex(t)
	p := NewPipeline(PipelineParams{
		Index:      idx,
		Bus:        eventbus.New(),
		Registry:   reg,
		Extractors: []Extractor{txtExt, audioExt, imgExt},
	})
	p.Startup(context.Background())

	if got := internal.rootLists.Load(); got != 1 {
		t.Errorf("internal root List calls = %d, want 1", got)
	}
	if got := usb.rootLists.Load(); got != 1 {
		t.Errorf("usb root List calls = %d, want 1", got)
	}
	if got := relPaths(idx.Search("", nil)); !slices.Equal(got, []string{"docs/note.txt", "music/song.flac", "trip/pic.jpg"}) {
		t.Errorf("file_index = %v", got)
	}
	if !slices.Equal(txtExt.files, []string{"scan::docs/note.txt"}) {
		t.Errorf("txtExt files = %v, want [scan::docs/note.txt]", txtExt.files)
	}
	if len(audioExt.files) != 0 || audioExt.startupBegin != 1 || audioExt.startupCompleted != 1 {
		t.Errorf("audioExt = files:%v begin:%d complete:%d, want skipped inline walk",
			audioExt.files, audioExt.startupBegin, audioExt.startupCompleted)
	}
	if !slices.Equal(imgExt.files, []string{"scan:USB1:trip/pic.jpg"}) || imgExt.startupCompleted != 1 {
		t.Errorf("imgExt files = %v complete = %d", imgExt.files, imgExt.startupCompleted)
	}
}

// TestPipelineHandlesEventsAndDeviceChanges verifies upload, move, delete,
// resync, device plug/unplug, and clean shutdown via context cancellation.
func TestPipelineHandlesEventsAndDeviceChanges(t *testing.T) {
	internal, usb := newMount(t, ""), newMount(t, "USB1")
	makeFile(t, internal.filesDir, "a.txt")
	makeFile(t, usb.filesDir, "b.txt")
	devs := newDevices(t, internal)

	txtExt := &recordedExtractor{name: "txt", ext: ".txt"}
	bus := eventbus.New()
	idx := newIndex(t)
	p := NewPipeline(PipelineParams{
		Index:      idx,
		Bus:        bus,
		Registry:   devs.registry,
		Storage:    devs.svc,
		Extractors: []Extractor{txtExt},
	})

	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		defer close(done)
		p.Run(ctx)
	}()

	waitFor(t, func() bool {
		return slices.Equal(relPaths(idx.Search("", nil)), []string{"a.txt"})
	}, "initial startup scan")

	// Upload a new file and verify both file_index and extractor see it.
	makeFile(t, makeDir(t, internal.filesDir, "sub"), "c.txt")
	bus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: "sub"})
	waitFor(t, func() bool {
		txtExt.mu.Lock()
		defer txtExt.mu.Unlock()
		return slices.Contains(txtExt.files, ":sub/c.txt")
	}, "upload dispatched to extractor")

	// Move and delete events propagate to extractors.
	bus.Publish(eventbus.Event{Kind: eventbus.EventMove, Path: "sub/c.txt", NewPath: "sub/d.txt"})
	bus.Publish(eventbus.Event{Kind: eventbus.EventDelete, Path: "sub/d.txt"})
	waitFor(t, func() bool {
		txtExt.mu.Lock()
		defer txtExt.mu.Unlock()
		return slices.Contains(txtExt.moves, ":sub/c.txt->sub/d.txt") &&
			slices.Contains(txtExt.deletes, ":sub/d.txt")
	}, "move and delete dispatched")

	// Plug in USB1, then unplug it.
	devs.detector.set(internal, usb)
	devs.svc.InvalidateDeviceCache()
	waitFor(t, func() bool {
		txtExt.mu.Lock()
		defer txtExt.mu.Unlock()
		return slices.Contains(txtExt.files, "scan:USB1:b.txt")
	}, "USB1 plugged in and scanned")

	devs.detector.set(internal)
	devs.svc.InvalidateDeviceCache()
	waitFor(t, func() bool {
		txtExt.mu.Lock()
		defer txtExt.mu.Unlock()
		return slices.Contains(txtExt.dropped, "USB1")
	}, "USB1 unplugged and dropped")

	// Context cancellation stops Pipeline.Run cleanly.
	cancel()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		t.Fatal("Pipeline.Run did not exit after context cancellation")
	}
}
