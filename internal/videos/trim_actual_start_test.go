package videos_test

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/autobutler-org/quark/internal/videos"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// sparseGOPFixture is four seconds at 24 fps with keyframes at 0 and 3
// seconds only, so a start between them carries the longest lead-in a trim
// can. videoutil's trim_actual_start_test.go derives the start each cut of it
// is shown from out of its keyframe table; these tests pin that the trim job
// reports that same start, so neither hop can lose it (#3430, #3426).
const sparseGOPFixture = "testdata/h264-gop72.mp4"

// queueTrim posts a trim of rel and returns the job the 202 names.
func (h harness) queueTrim(t *testing.T, rel string, startMs, endMs int64) int64 {
	t.Helper()
	w := h.trim(fmt.Sprintf(`{"relPath":%q,"serial":%q,"startMs":%d,"endMs":%d}`, rel, testSerial, startMs, endMs))
	if w.Code != http.StatusAccepted {
		t.Fatalf("trim returned %d, want 202: %s", w.Code, w.Body.String())
	}
	var body struct {
		JobID int64 `json:"jobId"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil || body.JobID == 0 {
		t.Fatalf("trim body %s names no job: %v", w.Body.String(), err)
	}
	return body.JobID
}

// trimOK queues a trim of rel, waits for its job to complete, and reads the
// clip off the job's detail. The worker has to be running.
func (h harness) trimOK(t *testing.T, rel string, startMs, endMs int64) videos.TrimJobDetail {
	t.Helper()
	job := h.waitForStatus(t, h.queueTrim(t, rel, startMs, endMs), jobutil.StatusCompleted)
	var detail videos.TrimJobDetail
	if err := json.Unmarshal(job.Detail, &detail); err != nil || detail.RelPath == "" {
		t.Fatalf("completed trim job carries detail %s, want the clip: %v", job.Detail, err)
	}
	return detail
}

// TestTrimJobReportsTheActualStart is the API half of the saved toast (#3426):
// a mid-GOP cut of an MP4 is shown from where it was asked, with the lead-in
// hidden, and the same cut into a TS output, which has nothing to hide it
// behind, reports the keyframe it starts on instead.
func TestTrimJobReportsTheActualStart(t *testing.T) {
	h := newHarness(t)
	h.runWorker(t)
	copyFixture(t, sparseGOPFixture, filepath.Join(h.filesDir, "clip.mp4"))
	// MP4 data under a .ts name: sprocket reads it as the MP4 it is and
	// writes the clip as TS, the format of the name.
	copyFixture(t, sparseGOPFixture, filepath.Join(h.filesDir, "relabeled.ts"))

	for _, c := range []struct {
		source, wantPath string
		wantStartMs      int64
	}{
		{"clip.mp4", "clip_trimmed.mp4", 1800},
		{"relabeled.ts", "relabeled_trimmed.ts", 0},
	} {
		got := h.trimOK(t, c.source, 1800, 3500)
		if got.RelPath != c.wantPath || got.ActualStartMs != c.wantStartMs {
			t.Errorf("trim of %s = %+v, want %s shown from %dms", c.source, got, c.wantPath, c.wantStartMs)
		}
	}
}

// TestTrimJobReportsProgress follows a trim's job_* events: it reports
// progress on the way, and completes at 1.
func TestTrimJobReportsProgress(t *testing.T) {
	h := newHarness(t)
	events := h.record(t)
	h.runWorker(t)
	copyFixture(t, sparseGOPFixture, filepath.Join(h.filesDir, "clip.mp4"))
	id := h.queueTrim(t, "clip.mp4", 0, 3500)
	job := h.waitForStatus(t, id, jobutil.StatusCompleted)
	if job.Progress != 1 {
		t.Errorf("completed trim has progress %v, want 1", job.Progress)
	}
	var progress []float64
	for _, e := range events.jobEvents(id) {
		if e.Kind == eventbus.EventJobProgress {
			progress = append(progress, e.Data.(jobutil.Job).Progress)
		}
	}
	if len(progress) == 0 || !slices.IsSorted(progress) || progress[0] <= 0 || progress[len(progress)-1] > 1 {
		t.Errorf("progress events = %v, want at least one, rising within (0, 1]", progress)
	}
}

// cancelingVFS is a namespace whose Write cancels the trim job writing to it
// through DELETE /jobs/{id} once the clip's first bytes have arrived, the way
// a user pressing Cancel mid-trim does, and then lets the real Write carry
// on. It counts the bytes the trim managed to send.
type cancelingVFS struct {
	vfs.VFS
	h    harness
	t    *testing.T
	sent atomic.Int64
	// done is closed once the canceled Write has returned, and with it
	// whatever the namespace cleans up after one.
	done chan struct{}
}

func (c *cancelingVFS) Write(ctx context.Context, p string, r io.Reader, opts vfs.WriteOptions) error {
	r = &countingReader{r: r, n: &c.sent}
	first := make([]byte, 1)
	if _, err := io.ReadFull(r, first); err != nil {
		return err
	}
	if w := c.h.send(http.MethodDelete, fmt.Sprintf("/api/v1/jobs/%d", jobutil.JobID(ctx)), ""); w.Code != http.StatusOK {
		c.t.Errorf("cancel returned %d: %s", w.Code, w.Body.String())
	}
	defer close(c.done)
	return c.VFS.Write(ctx, p, io.MultiReader(strings.NewReader(string(first)), r), opts)
}

type countingReader struct {
	r io.Reader
	n *atomic.Int64
}

func (c *countingReader) Read(p []byte) (int, error) {
	n, err := c.r.Read(p)
	c.n.Add(int64(n))
	return n, err
}

// TestTrimCancelLeavesNothingBehind cancels a trim job while the clip is
// being written: the trim stops short of the whole clip, the job reads
// canceled, nothing is left under any _trimmed name or anywhere else in the
// folder, and no upload event tells a file browser to list a clip that is not
// there (#3426).
func TestTrimCancelLeavesNothingBehind(t *testing.T) {
	h := newHarness(t)
	events := h.record(t)
	h.runWorker(t)
	copyFixture(t, sparseGOPFixture, filepath.Join(h.filesDir, "clip.mp4"))
	whole := h.trimOK(t, "clip.mp4", 1800, 3500)
	stat, err := os.Stat(filepath.Join(h.filesDir, whole.RelPath))
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(filepath.Join(h.filesDir, whole.RelPath)); err != nil {
		t.Fatal(err)
	}

	// Put the canceling namespace where the disk's is.
	id := vfs.FilesNamespace(testSerial)
	// One listing: the registry lists in no fixed order, so a second call can
	// put another namespace at i.
	listed := h.registry.List("")
	i := slices.IndexFunc(listed, func(ns vfs.Namespace) bool { return ns.ID == id })
	if i < 0 {
		t.Fatalf("no namespace %s registered", id)
	}
	ns := listed[i]
	disk, _ := h.registry.Get(id)
	canceling := &cancelingVFS{VFS: disk, h: h, t: t, done: make(chan struct{})}
	h.registry.Unregister(id)
	if err := h.registry.Register(ns, canceling); err != nil {
		t.Fatal(err)
	}

	uploadsBefore := len(events.uploads())
	h.waitForStatus(t, h.queueTrim(t, "clip.mp4", 1800, 3500), jobutil.StatusCanceled)
	<-canceling.done

	if sent := canceling.sent.Load(); sent >= stat.Size() {
		t.Errorf("the trim sent %d bytes after it was canceled, the whole %d-byte clip", sent, stat.Size())
	}
	left, err := os.ReadDir(h.filesDir)
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, e := range left {
		got = append(got, e.Name())
	}
	if !slices.Equal(got, []string{"clip.mp4"}) {
		t.Errorf("the folder holds %v after a canceled trim, want only clip.mp4", got)
	}
	if uploads := events.uploads(); len(uploads) != uploadsBefore {
		t.Errorf("a canceled trim published uploads %v", uploads[uploadsBefore:])
	}
}
