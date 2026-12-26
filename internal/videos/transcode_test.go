package videos_test

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/playback"
	syspkg "github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/internal/videos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/transcodeutil"

	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
	"github.com/gin-gonic/gin"
)

const testSerial = "test-serial"

// fakeUsb answers GetSerial, the only method a serial lookup calls. Any other
// call panics on the nil embedded interface, which points straight here.
type fakeUsb struct {
	storageutil.UsbDevice
}

func (fakeUsb) GetSerial() string { return testSerial }

type harness struct {
	engine   *gin.Engine
	filesDir string
	// dataDir is the disk's data dir, whose tmp area stages conversions.
	dataDir  string
	registry vfs.Registry
	database *db.DatabaseSqlc
	queue    *jobutil.Queue
	events   <-chan eventbus.Event
	// principal is who every request acts as: the system unless a test
	// changes it.
	principal *accessutil.Principal
}

// newHarness mounts the videos router over a fake USB disk and a real temp
// database, with the transcode job kind registered as it is at boot. The
// worker is not started, so jobs stay pending unless a test calls runWorker.
func newHarness(t *testing.T) harness {
	t.Helper()
	return newHarnessWithRemux(t, nil)
}

// newHarnessWithRemux is newHarness with the jobs router mounted beside the
// videos one and remux doing the conversions; nil is the real remux.
func newHarnessWithRemux(t *testing.T, remux videos.RemuxFunc) harness {
	t.Helper()
	// Anything that falls back to the system data dir lands in a temp HOME.
	t.Setenv("HOME", t.TempDir())
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	if err := os.MkdirAll(filesDir, 0o755); err != nil {
		t.Fatal(err)
	}
	bus, events := testkit.NewEventBus(t)
	storage := storageutil.NewStorageService(testkit.StaticDetector{
		Devices: []storageutil.Device{{Name: "Test Disk", MountPoint: mountPoint, UsbInfo: fakeUsb{}}},
	})
	// The disk's namespace, as the server registers it on mount (#2639).
	registry := vfs.NewRegistry()
	if _, err := vfs.SyncDeviceNamespaces(vfs.SyncDeviceNamespacesParams{Registry: registry, Storage: storage}); err != nil {
		t.Fatal(err)
	}
	database := dbtest.NewDB(t)
	queue := jobutil.NewQueue(jobutil.NewQueueParams{Database: database, EventBus: bus})
	queue.Register(jobutil.RegisterParams{
		Kind: videos.Kind,
		Handler: videos.NewHandler(videos.NewHandlerParams{
			Storage: storage, Registry: registry, Database: database, EventBus: bus, Remux: remux,
		}),
	})
	queue.Register(jobutil.RegisterParams{
		Kind: videos.TrimKind,
		Handler: videos.NewTrimHandler(videos.NewTrimHandlerParams{
			Storage: storage, Registry: registry, Database: database, EventBus: bus,
		}),
	})
	system := accessutil.System
	principal := &system

	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return *principal }),
		testkit.WithRouter(
			videos.NewRouter(videos.Deps{
				Database:    database,
				EventBus:    bus,
				JobQueue:    queue,
				Storage:     storage,
				VFSRegistry: registry,
				ListEmbeddedSubtitles: func(src io.ReaderAt, size int64) ([]transcodeutil.SubtitleTrack, error) {
					subs, err := (playback.ContainerSubtitles{}).ListEmbeddedSubtitles(src, size)
					if err != nil {
						return nil, err
					}
					out := make([]transcodeutil.SubtitleTrack, len(subs))
					for i, s := range subs {
						out[i] = transcodeutil.SubtitleTrack{Language: s.Language, Label: s.Label, Codec: s.Codec}
					}
					return out, nil
				},
				CountEmbeddedChapters: func(src io.ReaderAt, size int64) (int, error) {
					chapters, err := (playback.ContainerChapters{}).ReadEmbeddedChapters(src, size)
					return len(chapters), err
				},
			}),
			syspkg.NewJobsRouter(syspkg.JobsDeps{
				Database: database,
				JobQueue: queue,
				Storage:  storage,
			}),
		),
	)
	return harness{
		engine: engine, filesDir: filesDir, dataDir: filepath.Dir(filesDir), registry: registry,
		database: database, queue: queue, events: events, principal: principal,
	}
}

func (h harness) post(body string) *httptest.ResponseRecorder {
	return testkit.DoJSON(h.engine, http.MethodPost, "/api/v1/videos/transcode", body)
}

func (h harness) runWorker(t *testing.T) {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		defer close(done)
		h.queue.Run(ctx)
	}()
	t.Cleanup(func() {
		cancel()
		<-done
	})
}

func (h harness) job(t *testing.T, id int64) jobutil.Job {
	t.Helper()
	res, err := h.queue.Get(context.Background(), jobutil.GetParams{ID: id})
	if err != nil {
		t.Fatal(err)
	}
	return res.Job
}

// The clips are videoutil's test fixtures, copied from sprocket's corpus:
// three seconds of H.264 and AAC at 128x72, keyframes every half second, and
// an MPEG-TS copy of the same streams.
const (
	gopFixture = "testdata/h264-gop12.mp4"
	tsFixture  = "testdata/h264-aac.ts"
)

// copyFixture copies the fixture at src to dst, making dst's folder.
func copyFixture(t *testing.T, src, dst string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
		t.Fatal(err)
	}
	in, err := os.Open(src)
	if err != nil {
		t.Fatal(err)
	}
	defer in.Close()
	out, err := os.Create(dst)
	if err != nil {
		t.Fatal(err)
	}
	defer out.Close()
	if _, err := io.Copy(out, in); err != nil {
		t.Fatal(err)
	}
}

// writeClip puts the H.264 and AAC fixture at rel.
func (h harness) writeClip(t *testing.T, rel string) {
	t.Helper()
	copyFixture(t, gopFixture, filepath.Join(h.filesDir, rel))
}

func transcodeBody(relPath, format, quality string) string {
	return fmt.Sprintf(`{"relPath":%q,"serial":%q,"format":%q,"quality":%q}`, relPath, testSerial, format, quality)
}

// acceptedJobID reads the jobId out of a 202 response.
func acceptedJobID(t *testing.T, w *httptest.ResponseRecorder) int64 {
	t.Helper()
	if w.Code != http.StatusAccepted {
		t.Fatalf("POST returned %d, want 202: %s", w.Code, w.Body.String())
	}
	var body struct {
		JobID int64 `json:"jobId"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil || body.JobID == 0 {
		t.Fatalf("POST body %s has no jobId: %v", w.Body.String(), err)
	}
	return body.JobID
}

func TestTranscodeVideoRejectsBadRequests(t *testing.T) {
	h := newHarness(t)

	cases := []struct {
		name string
		body string
		want int
	}{
		{"malformed body", `{`, http.StatusBadRequest},
		{"missing relPath", transcodeBody("", "mkv", "original"), http.StatusBadRequest},
		{"path traversal", transcodeBody("../../../../etc/passwd", "mkv", "original"), http.StatusBadRequest},
		{"the files dir itself", transcodeBody(".", "mkv", "original"), http.StatusBadRequest},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			if w := h.post(c.body); w.Code != c.want {
				t.Fatalf("POST returned %d, want %d: %s", w.Code, c.want, w.Body.String())
			}
		})
	}
	list, err := h.queue.List(context.Background(), jobutil.ListParams{Kinds: []string{videos.Kind}})
	if err != nil {
		t.Fatal(err)
	}
	if len(list.Jobs) != 0 {
		t.Fatalf("rejected requests queued %d job(s)", len(list.Jobs))
	}
}

func TestTranscodeVideoQueuesARemux(t *testing.T) {
	h := newHarness(t)
	h.writeClip(t, "clip.mp4")

	cases := []struct {
		name string
		body string
		want videos.Params
	}{
		{"original quality", transcodeBody("clip.mp4", "mkv", "original"), videos.Params{RelPath: "clip.mp4", Serial: testSerial, Format: "mkv", Quality: "original"}},
		{"no quality", fmt.Sprintf(`{"relPath":"clip.mp4","serial":%q,"format":"mkv"}`, testSerial), videos.Params{RelPath: "clip.mp4", Serial: testSerial, Format: "mkv"}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			job := h.job(t, acceptedJobID(t, h.post(c.body)))
			if job.Kind != videos.Kind || job.Name != "Convert clip.mp4 to MKV" || job.Lane != videos.LaneCopy || job.Status != jobutil.StatusPending {
				t.Errorf("queued job = %+v, want a pending remux into MKV in the copy lane", job)
			}
			var params videos.Params
			if err := json.Unmarshal(job.Params, &params); err != nil || params != c.want {
				t.Errorf("queued job params = %s (%v), want %+v", job.Params, err, c.want)
			}
		})
	}
}

// get sends a GET and returns the recorder.
func (h harness) get(path string) *httptest.ResponseRecorder {
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, httptest.NewRequest(http.MethodGet, path, nil))
	return w
}

func (h harness) trim(body string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(http.MethodPost, "/api/v1/videos/trim", strings.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, req)
	return w
}

func TestTrimVideo(t *testing.T) {
	h := newHarness(t)
	events := h.record(t)
	h.runWorker(t)
	h.writeClip(t, "phone.MOV")

	t.Run("a MOV stays a MOV", func(t *testing.T) {
		got := h.trimOK(t, "phone.MOV", 1200, 2200)
		if got.RelPath != "phone_trimmed.MOV" || got.ActualStartMs != 1200 {
			t.Fatalf("trim = %+v, want phone_trimmed.MOV starting at 1200ms", got)
		}
		if _, err := videos.Probe(context.Background(), filepath.Join(h.filesDir, got.RelPath)); err != nil {
			t.Errorf("the clip is not a readable video: %v", err)
		}
		// Open file browsers refresh on this, so the clip is listed
		// without waiting for the next refresh interval. It is published
		// before the job completes.
		if !slices.Contains(events.uploads(), "phone_trimmed.MOV") {
			t.Errorf("uploads = %v, want one of phone_trimmed.MOV", events.uploads())
		}
	})

	// A voice memo is an audio-only MP4 (#4930): it is cut the same way, and
	// its clip keeps the .m4a name an audio player opens.
	t.Run("a voice memo stays an m4a", func(t *testing.T) {
		copyFixture(t, "testdata/audio-only.mp4", filepath.Join(h.filesDir, "memo.m4a"))
		got := h.trimOK(t, "memo.m4a", 200, 700)
		if got.RelPath != "memo_trimmed.m4a" {
			t.Fatalf("trim landed at %q, want memo_trimmed.m4a", got.RelPath)
		}
		info, err := videos.Probe(context.Background(), filepath.Join(h.filesDir, got.RelPath))
		if err != nil {
			t.Fatalf("the clip is not readable: %v", err)
		}
		if info.AudioCodec != "aac" || info.VideoCodec != "" || info.Duration >= time.Second {
			t.Errorf("clip = %+v, want a sub-second AAC with no video", info)
		}
		if !slices.Contains(events.uploads(), got.RelPath) {
			t.Errorf("uploads = %v, want one of %s", events.uploads(), got.RelPath)
		}
	})

	// The web app records voice memos as WAV (#4930), which the same trim job
	// cuts by its samples into a WAV beside it.
	t.Run("a web voice memo stays a wav", func(t *testing.T) {
		if err := os.WriteFile(filepath.Join(h.filesDir, "memo.wav"), wavBytes(voiceMemo), 0o644); err != nil {
			t.Fatal(err)
		}
		got := h.trimOK(t, "memo.wav", 500, 1500)
		if got.RelPath != "memo_trimmed.wav" || got.ActualStartMs != 500 {
			t.Fatalf("trim = %+v, want memo_trimmed.wav from 500ms", got)
		}
		info, err := videos.Probe(context.Background(), filepath.Join(h.filesDir, got.RelPath))
		if err != nil || info.Duration != time.Second || info.AudioCodec != "pcm_s16le" {
			t.Fatalf("clip = %+v, %v, want a second of 16-bit PCM", info, err)
		}
		if !slices.Contains(events.uploads(), got.RelPath) {
			t.Errorf("uploads = %v, want one of %s", events.uploads(), got.RelPath)
		}
	})
}

// TestAnUnattachedDeviceIsNotFound names a serial no attached device has. Every
// route answers 404 and leaves the internal drive alone, though it holds a
// video at the same path: the serial has no namespace, and nothing falls back
// to another one.
func TestAnUnattachedDeviceIsNotFound(t *testing.T) {
	h := newHarness(t)
	internal := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	clip, err := os.Open(gopFixture)
	if err != nil {
		t.Fatal(err)
	}
	defer clip.Close()
	if err := internal.Write(context.Background(), "clip.mp4", clip, vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	if err := h.registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, internal); err != nil {
		t.Fatal(err)
	}

	const gone = "unplugged"
	for name, w := range map[string]*httptest.ResponseRecorder{
		"metadata":  h.get("/api/v1/videos/metadata?relPath=clip.mp4&serial=" + gone),
		"formats":   h.get("/api/v1/videos/transcode/formats?relPath=clip.mp4&serial=" + gone),
		"trim":      h.trim(fmt.Sprintf(`{"relPath":"clip.mp4","serial":%q,"startMs":0,"endMs":1000}`, gone)),
		"transcode": h.post(fmt.Sprintf(`{"relPath":"clip.mp4","serial":%q,"format":"mkv"}`, gone)),
	} {
		if w.Code != http.StatusNotFound {
			t.Errorf("%s returned %d, want 404: %s", name, w.Code, w.Body.String())
		}
	}
	list, err := internal.List(context.Background(), "", nil)
	if err != nil || len(list) != 1 {
		t.Fatalf("the internal drive holds %v (%v), want only clip.mp4", list, err)
	}
}

// TestTranscodeEnqueueFailureIsLoggedAndNamed breaks the job store, as a
// read-only database does on a device (#3422): the POST answers 500 with the
// cause in its body.
func TestTranscodeEnqueueFailureIsLoggedAndNamed(t *testing.T) {
	h := newHarness(t)
	h.writeClip(t, "clip.mp4")
	if _, err := h.database.Db.Exec("DROP TABLE jobs"); err != nil {
		t.Fatal(err)
	}

	w := h.post(transcodeBody("clip.mp4", "mkv", "original"))
	if w.Code != http.StatusInternalServerError || !strings.Contains(w.Body.String(), "couldn't queue the conversion") ||
		!strings.Contains(w.Body.String(), "create job") {
		t.Fatalf("POST returned %d %s, want a 500 naming the failed job insert", w.Code, w.Body.String())
	}
}
