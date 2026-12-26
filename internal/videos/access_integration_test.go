package videos_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/internal/videos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"

	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// systemDevice is the internal drive at "/", whose files directory is the one
// storageutil.GetFilesDir resolves under HOME, served as the "files"
// namespace.
type systemDevice struct{}

func (systemDevice) DetectDevices() ([]storageutil.Device, error) {
	return []storageutil.Device{{Name: "Internal", MountPoint: "/", IsInternal: true}}, nil
}

// videoHarness serves the video routes over a real files directory and a
// migrated database, acting as whoever principal names (#1904).
type videoHarness struct {
	engine    *gin.Engine
	filesDir  string
	database  *db.DatabaseSqlc
	queue     *jobutil.Queue
	userID    int64
	principal *accessutil.Principal
}

func newVideoHarness(t *testing.T) videoHarness {
	t.Helper()
	t.Setenv("HOME", t.TempDir())
	filesDir, err := storageutil.GetFilesDir()
	if err != nil {
		t.Fatal(err)
	}
	database := dbtest.NewDB(t)
	user, err := database.Queries.CreateUser(context.Background(), db.CreateUserParams{
		Username: "bob", PasswordHash: "h", RecoveryPhraseHash: "r",
	})
	if err != nil {
		t.Fatal(err)
	}
	storage := storageutil.NewStorageService(systemDevice{})
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, vfs.NewStorageServiceVFS(storage, vfs.FilesNamespace(""))); err != nil {
		t.Fatal(err)
	}
	queue := jobutil.NewQueue(jobutil.NewQueueParams{Database: database})
	queue.Register(jobutil.RegisterParams{
		Kind:    videos.Kind,
		Handler: videos.NewHandler(videos.NewHandlerParams{Storage: storage, Registry: registry, Database: database}),
	})
	queue.Register(jobutil.RegisterParams{
		Kind:    videos.TrimKind,
		Handler: videos.NewTrimHandler(videos.NewTrimHandlerParams{Storage: storage, Registry: registry, Database: database}),
	})
	system := accessutil.System
	principal := &system

	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return *principal }),
		testkit.WithRouter(videos.NewRouter(videos.Deps{
			Database:    database,
			JobQueue:    queue,
			Storage:     storage,
			VFSRegistry: registry,
		})),
	)

	h := videoHarness{engine: engine, filesDir: filesDir, database: database, queue: queue, userID: user.ID, principal: principal}
	h.writeVideo(t, "shared/clip.mp4")
	h.writeVideo(t, "private/clip.mp4")
	return h
}

func (h videoHarness) writeVideo(t *testing.T, rel string) {
	t.Helper()
	copyFixture(t, gopFixture, filepath.Join(h.filesDir, filepath.FromSlash(rel)))
}

func (h videoHarness) grant(t *testing.T, rel string, level accessutil.Level) {
	t.Helper()
	if err := h.database.Queries.SetUserPathAccess(context.Background(), db.SetUserPathAccessParams{
		RelPath: rel,
		UserID:  sql.NullInt64{Int64: h.userID, Valid: true},
		Level:   level.String(),
	}); err != nil {
		t.Fatal(err)
	}
}

// do sends a request and returns the status and, on success, the relPath the
// edit wrote.
func (h videoHarness) do(t *testing.T, method, path, body string) (int, string) {
	t.Helper()
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, httptest.NewRequest(method, path, strings.NewReader(body)))
	var out struct {
		RelPath string `json:"relPath"`
	}
	if w.Code == http.StatusOK && method == http.MethodPost {
		if err := json.Unmarshal(w.Body.Bytes(), &out); err != nil {
			t.Fatalf("decode %s: %v", w.Body.String(), err)
		}
	}
	return w.Code, out.RelPath
}

// expect checks the status of metadata and the formats it converts to, which
// need read, and of trim, which needs write too, on one video.
func (h videoHarness) expect(t *testing.T, rel string, read, edit int) {
	t.Helper()
	if code, _ := h.do(t, http.MethodGet, "/api/v1/videos/metadata?relPath="+rel, ""); code != read {
		t.Errorf("metadata %s = %d, want %d", rel, code, read)
	}
	if code, _ := h.do(t, http.MethodGet, "/api/v1/videos/transcode/formats?relPath="+rel, ""); code != read {
		t.Errorf("transcode formats %s = %d, want %d", rel, code, read)
	}
	if code, _ := h.do(t, http.MethodPost, "/api/v1/videos/trim", `{"relPath":"`+rel+`","startMs":0,"endMs":500}`); code != edit {
		t.Errorf("trim %s = %d, want %d", rel, code, edit)
	}
}

func (h videoHarness) level(t *testing.T, rel string) string {
	t.Helper()
	var level string
	err := h.database.Db.QueryRow(`SELECT level FROM path_access WHERE rel_path = $1`, rel).Scan(&level)
	if err != nil && err != sql.ErrNoRows {
		t.Fatal(err)
	}
	return level
}

// runJobs runs the queue until the test ends, so a queued trim lands.
func (h videoHarness) runJobs(t *testing.T) {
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

// trimmed queues a trim of rel, waits for it to complete, and returns the
// clip its detail names.
func (h videoHarness) trimmed(t *testing.T, rel string) string {
	t.Helper()
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, httptest.NewRequest(http.MethodPost, "/api/v1/videos/trim", strings.NewReader(`{"relPath":"`+rel+`","startMs":0,"endMs":500}`)))
	var queued struct {
		JobID int64 `json:"jobId"`
	}
	if w.Code != http.StatusAccepted || json.Unmarshal(w.Body.Bytes(), &queued) != nil {
		t.Fatalf("trim %s = %d %s, want 202 naming a job", rel, w.Code, w.Body.String())
	}
	deadline := time.Now().Add(30 * time.Second)
	for {
		res, err := h.queue.Get(context.Background(), jobutil.GetParams{ID: queued.JobID})
		if err != nil {
			t.Fatal(err)
		}
		if res.Job.Status == jobutil.StatusCompleted {
			var detail videos.TrimJobDetail
			if err := json.Unmarshal(res.Job.Detail, &detail); err != nil {
				t.Fatal(err)
			}
			return detail.RelPath
		}
		if res.Job.Status != jobutil.StatusPending && res.Job.Status != jobutil.StatusRunning || time.Now().After(deadline) {
			t.Fatalf("trim job = %+v, want completed", res.Job)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func TestVideoAccess_AdminWritesNoRows(t *testing.T) {
	h := newVideoHarness(t)
	h.runJobs(t)
	h.expect(t, "private/clip.mp4", http.StatusOK, http.StatusAccepted)
	h.trimmed(t, "private/clip.mp4")
	var rows int
	if err := h.database.Db.QueryRow(`SELECT COUNT(*) FROM path_access`).Scan(&rows); err != nil {
		t.Fatal(err)
	}
	if rows != 0 {
		t.Errorf("admin video edits wrote %d access rows, want 0", rows)
	}
}

func TestVideoAccess_NonAdmin(t *testing.T) {
	h := newVideoHarness(t)
	*h.principal = accessutil.Principal{UserID: h.userID}

	h.expect(t, "shared/clip.mp4", http.StatusNotFound, http.StatusNotFound)

	h.grant(t, "shared", accessutil.Read)
	h.expect(t, "shared/clip.mp4", http.StatusOK, http.StatusForbidden)
	h.expect(t, "private/clip.mp4", http.StatusNotFound, http.StatusNotFound)

	h.grant(t, "shared", accessutil.Write)
	h.runJobs(t)
	if clip := h.trimmed(t, "shared/clip.mp4"); h.level(t, clip) != "owner" {
		t.Errorf("owner row on trimmed %q = %q, want owner", clip, h.level(t, clip))
	}
	if got := h.level(t, "shared/clip.mp4"); got != "" {
		t.Errorf("source video gained a %q row, want none", got)
	}
}

// TestTranscodeAccess_NonAdmin queues a transcode only for a caller who can read
// the video and write its folder, and records them as the job's creator (#1979).
func TestTranscodeAccess_NonAdmin(t *testing.T) {
	h := newVideoHarness(t)
	*h.principal = accessutil.Principal{UserID: h.userID}
	transcode := func(rel string) int {
		code, _ := h.do(t, http.MethodPost, "/api/v1/videos/transcode", `{"relPath":"`+rel+`","format":"mkv","quality":"original"}`)
		return code
	}

	for _, rel := range []string{"shared/clip.mp4", "shared/missing.mp4", "../../etc/passwd"} {
		if got := transcode(rel); got != http.StatusNotFound {
			t.Errorf("transcode %s with no access = %d, want 404", rel, got)
		}
	}
	h.grant(t, "shared", accessutil.Read)
	if got := transcode("shared/clip.mp4"); got != http.StatusForbidden {
		t.Errorf("transcode with read only = %d, want 403", got)
	}
	h.grant(t, "shared", accessutil.Write)
	if got := transcode("private/clip.mp4"); got != http.StatusNotFound {
		t.Errorf("transcode of an unshared video = %d, want 404", got)
	}
	if got := transcode("shared/clip.mp4"); got != http.StatusAccepted {
		t.Fatalf("transcode with write = %d, want 202", got)
	}

	var jobs int
	var creator sql.NullInt64
	if err := h.database.Db.QueryRow(`SELECT COUNT(*), MAX(user_id) FROM jobs`).Scan(&jobs, &creator); err != nil {
		t.Fatal(err)
	}
	if jobs != 1 || creator.Int64 != h.userID {
		t.Errorf("queued %d job(s) created by %v, want 1 created by %d", jobs, creator, h.userID)
	}
}
