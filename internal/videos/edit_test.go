// cspell:ignore tkhd

package videos_test

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/internal/videos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

type editHarness struct {
	engine    *gin.Engine
	filesDir  string
	database  *db.DatabaseSqlc
	queue     *jobutil.Queue
	bus       *eventbus.Bus
	events    <-chan eventbus.Event
	userID    int64
	principal *accessutil.Principal
}

func newEditHarness(t *testing.T) editHarness {
	t.Helper()
	t.Setenv("HOME", t.TempDir())
	filesDir, err := storageutil.GetFilesDir()
	if err != nil {
		t.Fatal(err)
	}
	database := dbtest.NewDB(t)
	user, err := database.Queries.CreateUser(context.Background(), db.CreateUserParams{
		Username: "alice", PasswordHash: "h", RecoveryPhraseHash: "r",
	})
	if err != nil {
		t.Fatal(err)
	}
	storage := storageutil.NewStorageService(systemDevice{})
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, vfs.NewStorageServiceVFS(storage, vfs.FilesNamespace(""))); err != nil {
		t.Fatal(err)
	}
	bus := eventbus.New()
	events, unsub := bus.Subscribe("video-edit-test")
	t.Cleanup(unsub)

	edits := videos.NewEditStore()
	queue := jobutil.NewQueue(jobutil.NewQueueParams{Database: database, EventBus: bus})
	queue.Register(jobutil.RegisterParams{
		Kind: videos.EditKind,
		Handler: videos.NewEditHandler(videos.NewEditHandlerParams{
			Storage: storage, Registry: registry, Database: database, EventBus: bus, Edits: edits,
		}),
	})

	runCtx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		defer close(done)
		queue.Run(runCtx)
	}()
	t.Cleanup(func() {
		cancel()
		<-done
	})

	system := accessutil.System
	principal := &system
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return *principal }),
		testkit.WithRouter(videos.NewRouter(videos.Deps{
			Database:    database,
			Edits:       edits,
			EventBus:    bus,
			JobQueue:    queue,
			Storage:     storage,
			VFSRegistry: registry,
		})),
	)

	return editHarness{
		engine:    engine,
		filesDir:  filesDir,
		database:  database,
		queue:     queue,
		bus:       bus,
		events:    events,
		userID:    user.ID,
		principal: principal,
	}
}

func (h editHarness) put(t *testing.T, fixture, rel string) string {
	t.Helper()
	dst := filepath.Join(h.filesDir, filepath.FromSlash(rel))
	copyFixture(t, filepath.Join("testdata", fixture), dst)
	return rel
}

func (h editHarness) sha256(t *testing.T, rel string) [32]byte {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(h.filesDir, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatalf("read %s: %v", rel, err)
	}
	return sha256.Sum256(b)
}

func (h editHarness) req(t *testing.T, method, target, body string) *httptest.ResponseRecorder {
	t.Helper()
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, httptest.NewRequest(method, target, strings.NewReader(body)))
	return w
}

func (h editHarness) waitJob(t *testing.T, id int64) jobutil.Job {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		res, err := h.queue.Get(context.Background(), jobutil.GetParams{ID: id})
		if err != nil {
			t.Fatalf("get job %d: %v", id, err)
		}
		switch res.Job.Status {
		case jobutil.StatusCompleted, jobutil.StatusFailed, jobutil.StatusCanceled:
			return res.Job
		}
		time.Sleep(15 * time.Millisecond)
	}
	t.Fatalf("job %d did not finish in time", id)
	return jobutil.Job{}
}

func (h editHarness) queueEdit(t *testing.T, body string) jobutil.Job {
	t.Helper()
	w := h.req(t, http.MethodPost, "/api/v1/videos/edit", body)
	if w.Code != http.StatusAccepted {
		t.Fatalf("POST /videos/edit = %d, want 202: %s", w.Code, w.Body.String())
	}
	var resp struct {
		JobID int64 `json:"jobId"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode response: %v", err)
	}
	return h.waitJob(t, resp.JobID)
}

func (h editHarness) getState(t *testing.T, rel string) videos.VideoEditStateJSON {
	t.Helper()
	w := h.req(t, http.MethodGet, "/api/v1/videos/edit?relPath="+url.QueryEscape(rel), "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /videos/edit = %d, want 200: %s", w.Code, w.Body.String())
	}
	var state videos.VideoEditStateJSON
	if err := json.Unmarshal(w.Body.Bytes(), &state); err != nil {
		t.Fatalf("decode state: %v", err)
	}
	return state
}

func (h editHarness) expectUploadEvent(t *testing.T, wantPath string) {
	t.Helper()
	deadline := time.After(2 * time.Second)
	for {
		select {
		case evt := <-h.events:
			if evt.Kind == eventbus.EventUpload && evt.Path == wantPath {
				return
			}
		case <-deadline:
			t.Fatalf("timed out waiting for EventUpload on %q", wantPath)
		}
	}
}

func TestVideoEdit_RotateReplaceAndRevertRestoresSHA256(t *testing.T) {
	h := newEditHarness(t)
	rel := h.put(t, "h264-aac.mp4", "clips/family.mp4")
	origSum := h.sha256(t, rel)

	initial := h.getState(t, rel)
	if initial.HasOriginal || initial.HasEdits || !initial.CanBakeRotation || initial.Rotation != 0 {
		t.Fatalf("initial state = %+v", initial)
	}

	// First Save: bake +90 CW rotation plus crop & color playback instructions.
	job := h.queueEdit(t, `{
		"relPath": "clips/family.mp4",
		"mode": "replace",
		"rotateDelta": 90,
		"edits": {
			"flipHorizontal": true,
			"crop": {"left": 0.1, "top": 0.1, "right": 0.9, "bottom": 0.9},
			"color": {"exposure": 0.25, "warmth": 0.15}
		}
	}`)
	if job.Status != jobutil.StatusCompleted {
		t.Fatalf("job status = %s (%s), want completed", job.Status, job.Error)
	}
	h.expectUploadEvent(t, rel)

	var detail videos.EditJobDetail
	if err := json.Unmarshal(job.Detail, &detail); err != nil {
		t.Fatalf("decode detail: %v", err)
	}
	if detail.RelPath != rel || detail.Mode != videos.EditModeReplace || !detail.BakedRotation {
		t.Fatalf("detail = %+v", detail)
	}

	// File now probes rotated (90 CW = 270 CCW in ffprobe convention).
	info, err := videos.Probe(context.Background(), filepath.Join(h.filesDir, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatal(err)
	}
	if info.Rotation != 270 {
		t.Fatalf("probed rotation = %d, want 270", info.Rotation)
	}
	// Original bytes are preserved in .quark-originals/family.mp4.
	origRel := videos.OriginalPath(rel)
	if got := h.sha256(t, origRel); got != origSum {
		t.Fatalf("kept original SHA-256 differs from source")
	}

	state := h.getState(t, rel)
	if !state.HasOriginal || !state.HasEdits || state.Rotation != 270 || !state.Edits.FlipHorizontal || state.Edits.Crop == nil || state.Edits.Color == nil || state.Edits.Rotation != 0 {
		t.Fatalf("state after save = %+v", state)
	}

	// Second Save with another +90 CW rotation keeps the FIRST original intact.
	job2 := h.queueEdit(t, `{"relPath": "clips/family.mp4", "mode": "replace", "rotateDelta": 90}`)
	if job2.Status != jobutil.StatusCompleted {
		t.Fatalf("second job status = %s (%s)", job2.Status, job2.Error)
	}
	if got := h.sha256(t, origRel); got != origSum {
		t.Fatalf("second save overwrote the first kept original")
	}
	info2, err := videos.Probe(context.Background(), filepath.Join(h.filesDir, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatal(err)
	}
	if info2.Rotation != 180 {
		t.Fatalf("probed rotation after second turn = %d, want 180", info2.Rotation)
	}

	// Revert restores byte-identical original and cleans .quark-originals.
	w := h.req(t, http.MethodPost, "/api/v1/videos/edit/revert", `{"relPath": "clips/family.mp4"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("revert = %d, want 200: %s", w.Code, w.Body.String())
	}
	var rev videos.RevertResult
	if err := json.Unmarshal(w.Body.Bytes(), &rev); err != nil {
		t.Fatal(err)
	}
	if !rev.RevertedFile {
		t.Error("RevertedFile = false, want true")
	}
	if got := h.sha256(t, rel); got != origSum {
		t.Fatalf("reverted file SHA-256 does not match original")
	}
	if _, err := os.Stat(filepath.Join(h.filesDir, "clips", storageutil.OriginalsDirName)); !os.IsNotExist(err) {
		t.Errorf(".quark-originals directory was not cleaned up after revert: %v", err)
	}

	// Reverting again returns 409 Conflict.
	w2 := h.req(t, http.MethodPost, "/api/v1/videos/edit/revert", `{"relPath": "clips/family.mp4"}`)
	if w2.Code != http.StatusConflict {
		t.Fatalf("second revert = %d, want 409: %s", w2.Code, w2.Body.String())
	}
}

func TestVideoEdit_CropAndColorOnlyLeavesVideoFileUntouched(t *testing.T) {
	h := newEditHarness(t)
	rel := h.put(t, "h264-aac.mp4", "clips/sunny.mp4")
	origSum := h.sha256(t, rel)

	job := h.queueEdit(t, `{
		"relPath": "clips/sunny.mp4",
		"mode": "replace",
		"edits": {
			"crop": {"left": 0.0, "top": 0.125, "right": 1.0, "bottom": 0.875},
			"color": {"contrast": 0.2, "saturation": 0.3}
		}
	}`)
	if job.Status != jobutil.StatusCompleted {
		t.Fatalf("job status = %s (%s)", job.Status, job.Error)
	}
	var detail videos.EditJobDetail
	if err := json.Unmarshal(job.Detail, &detail); err != nil {
		t.Fatal(err)
	}
	if detail.BakedRotation {
		t.Error("BakedRotation = true when rotateDelta == 0")
	}

	// Video bytes untouched and no duplicate .quark-originals/sunny.mp4 created.
	if got := h.sha256(t, rel); got != origSum {
		t.Fatal("video bytes changed during crop/color-only save")
	}
	if _, err := os.Stat(filepath.Join(h.filesDir, filepath.FromSlash(videos.OriginalPath(rel)))); !os.IsNotExist(err) {
		t.Errorf("unexpected original video duplicate created on crop/color-only save")
	}

	state := h.getState(t, rel)
	if state.HasOriginal || !state.HasEdits || state.Edits.Crop == nil || state.Edits.Color == nil {
		t.Fatalf("state = %+v", state)
	}

	// Revert clears instructions and reports RevertedFile == false.
	w := h.req(t, http.MethodPost, "/api/v1/videos/edit/revert", `{"relPath": "clips/sunny.mp4"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("revert = %d: %s", w.Code, w.Body.String())
	}
	var rev videos.RevertResult
	if err := json.Unmarshal(w.Body.Bytes(), &rev); err != nil {
		t.Fatal(err)
	}
	if rev.RevertedFile {
		t.Error("RevertedFile = true on instructions-only revert, want false")
	}
	after := h.getState(t, rel)
	if after.HasEdits {
		t.Fatalf("state still has edits after revert: %+v", after)
	}
}

func TestVideoEdit_SaveAsCopyLeavesOriginalUntouched(t *testing.T) {
	h := newEditHarness(t)
	rel := h.put(t, "h264-aac.mp4", "clips/trip.mp4")
	origSum := h.sha256(t, rel)

	job := h.queueEdit(t, `{
		"relPath": "clips/trip.mp4",
		"mode": "copy",
		"rotateDelta": 90,
		"edits": {"color": {"warmth": 0.4}}
	}`)
	if job.Status != jobutil.StatusCompleted {
		t.Fatalf("copy job = %s (%s)", job.Status, job.Error)
	}
	var detail videos.EditJobDetail
	if err := json.Unmarshal(job.Detail, &detail); err != nil {
		t.Fatal(err)
	}
	wantCopy := "clips/trip (edited).mp4"
	if detail.RelPath != wantCopy || detail.Mode != videos.EditModeCopy || !detail.BakedRotation {
		t.Fatalf("detail = %+v, want relPath=%s copy baked=true", detail, wantCopy)
	}
	h.expectUploadEvent(t, wantCopy)

	// Original is byte-for-byte untouched and unedited.
	if got := h.sha256(t, rel); got != origSum {
		t.Fatal("original modified by Save as copy")
	}
	if st := h.getState(t, rel); st.HasEdits || st.HasOriginal {
		t.Fatalf("original state changed by copy: %+v", st)
	}

	// Copy is rotated and carries the color adjustment instructions.
	copyState := h.getState(t, wantCopy)
	if copyState.Rotation != 270 || copyState.Edits.Color == nil || copyState.Edits.Color.Warmth != 0.4 {
		t.Fatalf("copy state = %+v", copyState)
	}

	// Second Save as copy gets numbered name "clips/trip (edited) (1).mp4".
	job2 := h.queueEdit(t, `{"relPath": "clips/trip.mp4", "mode": "copy", "rotateDelta": 180}`)
	if job2.Status != jobutil.StatusCompleted {
		t.Fatalf("second copy job = %s (%s)", job2.Status, job2.Error)
	}
	var detail2 videos.EditJobDetail
	if err := json.Unmarshal(job2.Detail, &detail2); err != nil {
		t.Fatal(err)
	}
	if detail2.RelPath != "clips/trip (edited) (1).mp4" {
		t.Fatalf("second copy path = %q, want clips/trip (edited) (1).mp4", detail2.RelPath)
	}
}

func TestVideoEdit_MKVRotationStoredAsPlaybackInstruction(t *testing.T) {
	h := newEditHarness(t)
	rel := h.put(t, "h264-aac.mkv", "clips/movie.mkv")
	origSum := h.sha256(t, rel)

	st := h.getState(t, rel)
	if st.CanBakeRotation {
		t.Fatal("MKV reported CanBakeRotation = true")
	}

	job := h.queueEdit(t, `{"relPath": "clips/movie.mkv", "mode": "replace", "rotateDelta": 90}`)
	if job.Status != jobutil.StatusCompleted {
		t.Fatalf("mkv job = %s (%s)", job.Status, job.Error)
	}
	if got := h.sha256(t, rel); got != origSum {
		t.Fatal("MKV bytes changed")
	}
	after := h.getState(t, rel)
	if !after.HasEdits || after.HasOriginal || after.Edits.Rotation != 90 {
		t.Fatalf("mkv state = %+v, want playback rotation 90", after)
	}
}

func TestVideoEdit_ValidationAndAccess(t *testing.T) {
	h := newEditHarness(t)
	rel := h.put(t, "h264-aac.mp4", "clips/clip.mp4")

	// Bad rotateDelta, out-of-range color, tiny crop, bad mode, and no-op all return 400.
	badBodies := []string{
		`{"relPath":"clips/clip.mp4","rotateDelta":45}`,
		`{"relPath":"clips/clip.mp4","mode":"bogus","rotateDelta":90}`,
		`{"relPath":"clips/clip.mp4","edits":{"crop":{"left":0.4,"top":0.4,"right":0.41,"bottom":0.9}}}`,
		`{"relPath":"clips/clip.mp4","edits":{"color":{"exposure":2.0}}}`,
		`{"relPath":"clips/clip.mp4","mode":"replace"}`,
		`{"relPath":"clips/clip.mp4","mode":"copy"}`,
	}
	for _, body := range badBodies {
		w := h.req(t, http.MethodPost, "/api/v1/videos/edit", body)
		if w.Code != http.StatusBadRequest {
			t.Errorf("POST /videos/edit %s = %d, want 400: %s", body, w.Code, w.Body.String())
		}
	}

	// Non-admin with no access gets 404 on GET, POST, and revert.
	member := accessutil.Principal{UserID: h.userID}
	*h.principal = member
	if w := h.req(t, http.MethodGet, "/api/v1/videos/edit?relPath="+rel, ""); w.Code != http.StatusNotFound {
		t.Errorf("unauthorized GET = %d, want 404", w.Code)
	}
	if w := h.req(t, http.MethodPost, "/api/v1/videos/edit", `{"relPath":"clips/clip.mp4","rotateDelta":90}`); w.Code != http.StatusNotFound {
		t.Errorf("unauthorized POST = %d, want 404", w.Code)
	}
	if w := h.req(t, http.MethodPost, "/api/v1/videos/edit/revert", `{"relPath":"clips/clip.mp4"}`); w.Code != http.StatusNotFound {
		t.Errorf("unauthorized revert = %d, want 404", w.Code)
	}

	// Read-only grant: GET succeeds, POST edit & revert return 403.
	if err := h.database.Queries.SetUserPathAccess(context.Background(), db.SetUserPathAccessParams{
		RelPath: path.Dir(rel),
		UserID:  sql.NullInt64{Int64: h.userID, Valid: true},
		Level:   accessutil.Read.String(),
	}); err != nil {
		t.Fatal(err)
	}
	if w := h.req(t, http.MethodGet, "/api/v1/videos/edit?relPath="+rel, ""); w.Code != http.StatusOK {
		t.Errorf("read-only GET = %d, want 200: %s", w.Code, w.Body.String())
	}
	if w := h.req(t, http.MethodPost, "/api/v1/videos/edit", `{"relPath":"clips/clip.mp4","rotateDelta":90}`); w.Code != http.StatusForbidden {
		t.Errorf("read-only POST = %d, want 403: %s", w.Code, w.Body.String())
	}
	if w := h.req(t, http.MethodPost, "/api/v1/videos/edit/revert", `{"relPath":"clips/clip.mp4"}`); w.Code != http.StatusForbidden {
		t.Errorf("read-only revert = %d, want 403: %s", w.Code, w.Body.String())
	}
}
