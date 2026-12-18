package videos

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"

	"github.com/autobutler-org/quark/pkg/vfs"
)

const testSerial = "test-serial"

// fakeDetector reports one USB disk mounted at a temp directory, so a serial
// resolves there and nothing falls back to the real system files directory.
type fakeDetector struct {
	mountPoint string
}

func (f *fakeDetector) DetectDevices() ([]storageutil.Device, error) {
	return []storageutil.Device{{Name: "Test Disk", MountPoint: f.mountPoint, UsbInfo: fakeUsb{}}}, nil
}

// fakeUsb answers GetSerial, the only method a serial lookup calls. Any other
// call panics on the nil embedded interface, which points straight here.
type fakeUsb struct {
	storageutil.UsbDevice
}

func (fakeUsb) GetSerial() string { return testSerial }

type harness struct {
	storage  *storageutil.StorageService
	registry vfs.Registry
	filesDir string
	events   <-chan eventbus.Event
	bus      *eventbus.Bus
	// database is nil unless a test checks a job's creator.
	database *db.DatabaseSqlc
}

func newHarness(t *testing.T) harness {
	t.Helper()
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	if err := os.MkdirAll(filesDir, 0o755); err != nil {
		t.Fatal(err)
	}
	bus := eventbus.New()
	events, unsub := bus.Subscribe("transcodeutil-test")
	t.Cleanup(unsub)
	storage := storageutil.NewStorageService(&fakeDetector{mountPoint: mountPoint})
	registry := vfs.NewRegistry()
	if _, err := vfs.SyncDeviceNamespaces(vfs.SyncDeviceNamespacesParams{Registry: registry, Storage: storage}); err != nil {
		t.Fatal(err)
	}
	return harness{
		storage:  storage,
		registry: registry,
		filesDir: filesDir,
		events:   events,
		bus:      bus,
	}
}

func (h harness) write(t *testing.T, name string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(h.filesDir, name), []byte("source"), 0o644); err != nil {
		t.Fatal(err)
	}
}

func (h harness) exists(name string) bool {
	_, err := os.Stat(filepath.Join(h.filesDir, name))
	return err == nil
}

// handler builds the transcode Handler around a fake remux func.
func (h harness) handler(remux RemuxFunc) jobutil.Handler {
	return NewHandler(NewHandlerParams{Storage: h.storage, Registry: h.registry, Database: h.database, EventBus: h.bus, Remux: remux})
}

// withAccounts gives the harness a database holding bob, who may write the
// videos folder, and returns his id. The source is videos/clip.mov.
func (h *harness) withAccounts(t *testing.T) int64 {
	t.Helper()
	h.database = dbtest.NewDB(t)
	if err := os.MkdirAll(filepath.Join(h.filesDir, "videos"), 0o755); err != nil {
		t.Fatal(err)
	}
	h.write(t, "videos/clip.mov")
	bob := h.createAccount(t, "bob")
	h.grant(t, bob, "videos", accessutil.Write)
	return bob
}

func (h harness) createAccount(t *testing.T, username string) int64 {
	t.Helper()
	user, err := h.database.Queries.CreateUser(context.Background(), db.CreateUserParams{
		Username: username, PasswordHash: "h", RecoveryPhraseHash: "r",
	})
	if err != nil {
		t.Fatal(err)
	}
	return user.ID
}

func (h harness) grant(t *testing.T, userID int64, rel string, level accessutil.Level) {
	t.Helper()
	if err := h.database.Queries.SetUserPathAccess(context.Background(), db.SetUserPathAccessParams{
		DeviceSerial: testSerial,
		RelPath:      rel,
		UserID:       sql.NullInt64{Int64: userID, Valid: true},
		Level:        level.String(),
	}); err != nil {
		t.Fatal(err)
	}
}

// rows lists the access rows as "path=level".
func (h harness) rows(t *testing.T) []string {
	t.Helper()
	list, err := h.database.Db.Query(`SELECT rel_path, level FROM path_access ORDER BY rel_path`)
	if err != nil {
		t.Fatal(err)
	}
	defer list.Close()
	var rows []string
	for list.Next() {
		var rel, level string
		if err := list.Scan(&rel, &level); err != nil {
			t.Fatal(err)
		}
		rows = append(rows, rel+"="+level)
	}
	return rows
}

func TestRunMakesTheCreatorOwnTheOutput(t *testing.T) {
	h := newHarness(t)
	bob := h.withAccounts(t)
	admin := h.createAccount(t, "root")
	if err := h.database.Queries.SetUserAdmin(context.Background(), db.SetUserAdminParams{IsAdmin: 1, Username: "root"}); err != nil {
		t.Fatal(err)
	}

	for _, tc := range []struct {
		name     string
		ctx      context.Context
		want     string
		wantRows []string
	}{
		{"an admin writes no row", jobutil.WithUserID(context.Background(), admin), "videos/clip.mp4", []string{"videos=write"}},
		{"a job with no creator writes no row", context.Background(), "videos/clip_(1).mp4", []string{"videos=write"}},
		{"bob owns what his job wrote", jobutil.WithUserID(context.Background(), bob), "videos/clip_(2).mp4", []string{"videos=write", "videos/clip_(2).mp4=owner"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if err := h.handler(writingTranscode(&[]string{})).Run(tc.ctx, params(t, "videos/clip.mov", "mp4"), func(float64) {}); err != nil {
				t.Fatal(err)
			}
			select {
			case e := <-h.events:
				// The row is written before the upload event, so a browser
				// refreshing on it already sees the file as the creator's.
				if e.Path != tc.want || !slices.Equal(h.rows(t), tc.wantRows) {
					t.Errorf("upload of %q with rows %v, want %q with %v", e.Path, h.rows(t), tc.want, tc.wantRows)
				}
			case <-time.After(time.Second):
				t.Fatal("no upload event for the output")
			}
		})
	}
}

func TestRunFailsWhenTheCreatorLosesAccess(t *testing.T) {
	for _, tc := range []struct {
		name string
		// before runs before the job starts, during while the remux runs.
		before, during func(t *testing.T, h harness, bob int64)
		wantErr        error
		wantTranscode  bool
	}{
		{
			name:    "read on the source is gone at the start",
			before:  func(t *testing.T, h harness, bob int64) { h.revoke(t, bob) },
			wantErr: ErrCreatorForbidden,
		},
		{
			name:    "the creator was disabled before the start",
			before:  func(t *testing.T, h harness, _ int64) { h.disable(t, "bob") },
			wantErr: accessutil.ErrCreatorInactive,
		},
		{
			name:          "write on the folder is revoked mid-run",
			during:        func(t *testing.T, h harness, bob int64) { h.grant(t, bob, "videos", accessutil.Read) },
			wantErr:       ErrCreatorForbidden,
			wantTranscode: true,
		},
		{
			name:          "the creator is disabled mid-run",
			during:        func(t *testing.T, h harness, _ int64) { h.disable(t, "bob") },
			wantErr:       accessutil.ErrCreatorInactive,
			wantTranscode: true,
		},
		{
			name: "the creator is deleted mid-run",
			during: func(t *testing.T, h harness, bob int64) {
				if _, err := h.database.Db.Exec(`DELETE FROM users WHERE id = $1`, bob); err != nil {
					t.Fatal(err)
				}
			},
			wantErr:       accessutil.ErrCreatorInactive,
			wantTranscode: true,
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h := newHarness(t)
			bob := h.withAccounts(t)
			if tc.before != nil {
				tc.before(t, h, bob)
			}
			transcoded := false
			transcode := func(_ context.Context, p RemuxParams) error {
				transcoded = true
				if tc.during != nil {
					tc.during(t, h, bob)
				}
				return write(p, "encoded")
			}

			err := h.handler(transcode).Run(jobutil.WithUserID(context.Background(), bob), params(t, "videos/clip.mov", "mp4"), func(float64) {})
			if !errors.Is(err, tc.wantErr) {
				t.Fatalf("Run error = %v, want %v", err, tc.wantErr)
			}
			if transcoded != tc.wantTranscode {
				t.Errorf("transcode ran = %v, want %v", transcoded, tc.wantTranscode)
			}
			if h.exists("videos/clip.mp4") {
				t.Error("the output landed")
			}
			if left := entries(t, h.stagingDir()); len(left) != 0 {
				t.Errorf("staging dir holds %v, want it empty", left)
			}
			select {
			case e := <-h.events:
				t.Errorf("published %+v for a job that failed", e)
			default:
			}
		})
	}
}

func (h harness) revoke(t *testing.T, userID int64) {
	t.Helper()
	if _, err := h.database.Queries.DeleteUserPathAccess(context.Background(), db.DeleteUserPathAccessParams{
		UserID:       sql.NullInt64{Int64: userID, Valid: true},
		DeviceSerial: testSerial,
		RelPath:      "videos",
	}); err != nil {
		t.Fatal(err)
	}
}

func (h harness) disable(t *testing.T, username string) {
	t.Helper()
	if _, err := h.database.Queries.SetUserStatus(context.Background(), db.SetUserStatusParams{
		ToStatus: authutil.StatusDisabled, Username: username, FromStatus: authutil.StatusActive,
	}); err != nil {
		t.Fatal(err)
	}
}

func params(t *testing.T, relPath string, format Format) json.RawMessage {
	t.Helper()
	return paramsAt(t, relPath, format, "")
}

// paramsAt is params with a quality, which only QualityOriginal or empty
// passes.
func paramsAt(t *testing.T, relPath string, format Format, quality string) json.RawMessage {
	t.Helper()
	raw, err := json.Marshal(Params{RelPath: relPath, Serial: testSerial, Format: format, Quality: quality})
	if err != nil {
		t.Fatal(err)
	}
	return raw
}

// writingTranscode writes its output and reports halfway, the way a
// successful remux would. It records the host path of every staged file it
// was asked to write.
func writingTranscode(paths *[]string) RemuxFunc {
	return func(_ context.Context, p RemuxParams) error {
		*paths = append(*paths, staged(p))
		p.OnProgress(0.5)
		return write(p, "encoded")
	}
}

// staged is the host path of the staging file a remux writes into.
func staged(p RemuxParams) string {
	return p.Output.(*os.File).Name()
}

// write writes content as a remux's output.
func write(p RemuxParams, content string) error {
	_, err := io.WriteString(p.Output, content)
	return err
}

func TestRunWritesOutputBesideSourceAndPublishesUpload(t *testing.T) {
	h := newHarness(t)
	h.write(t, "clip.mov")
	var paths []string
	var reported []float64

	err := h.handler(writingTranscode(&paths)).Run(context.Background(), params(t, "clip.mov", "mp4"), func(p float64) {
		reported = append(reported, p)
	})
	if err != nil {
		t.Fatal(err)
	}

	if len(paths) != 1 || filepath.Ext(paths[0]) != ".mp4" {
		t.Fatalf("transcoded to %v, want one staged file keeping the extension", paths)
	}
	if len(reported) != 1 || reported[0] != 0.5 {
		t.Errorf("reported progress %v, want the transcode's 0.5 passed through", reported)
	}
	if content, _ := os.ReadFile(filepath.Join(h.filesDir, "clip.mp4")); string(content) != "encoded" {
		t.Error("output was not moved into place")
	}
	if _, err := os.Stat(paths[0]); !errors.Is(err, os.ErrNotExist) {
		t.Error("staged file was left behind")
	}
	select {
	case e := <-h.events:
		if e.Kind != eventbus.EventUpload || e.Path != "clip.mp4" || e.DeviceSerial != testSerial {
			t.Errorf("event = %+v, want an upload of clip.mp4 on %s", e, testSerial)
		}
	case <-time.After(time.Second):
		t.Error("no upload event for the output")
	}
}

// stagingDir is where this instance's in-progress transcodes belong: its
// data dir's instance-scoped tmp area, beside the files tree rather than in it.
func (h harness) stagingDir() string {
	return filepath.Join(storageutil.InstanceTmpDir(filepath.Dir(h.filesDir)), "transcode-jobs")
}

// entries lists a directory's names, or nil when it does not exist.
func entries(t *testing.T, dir string) []string {
	t.Helper()
	list, err := os.ReadDir(dir)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		t.Fatal(err)
	}
	names := make([]string, 0, len(list))
	for _, e := range list {
		names = append(names, e.Name())
	}
	return names
}

func TestRunStagesOutputOutsideTheFilesTree(t *testing.T) {
	h := newHarness(t)
	h.write(t, "clip.mov")
	var duringRun []string
	var outDir string
	observing := func(_ context.Context, p RemuxParams) error {
		if err := write(p, "encoded"); err != nil {
			return err
		}
		duringRun = entries(t, h.filesDir)
		outDir = filepath.Dir(staged(p))
		return nil
	}

	if err := h.handler(observing).Run(context.Background(), params(t, "clip.mov", "mp4"), func(float64) {}); err != nil {
		t.Fatal(err)
	}

	if len(duringRun) != 1 || duringRun[0] != "clip.mov" {
		t.Errorf("files dir during the run = %v, want only clip.mov: a partial output must not be listable", duringRun)
	}
	if outDir != h.stagingDir() {
		t.Errorf("transcoded into %s, want the staging dir %s", outDir, h.stagingDir())
	}
	if !h.exists("clip.mp4") {
		t.Error("output was not moved into place")
	}
	if left := entries(t, h.stagingDir()); len(left) != 0 {
		t.Errorf("staging dir holds %v after success, want it empty", left)
	}
}

func TestRunClearsOnlyLeftoversFromAnEarlierProcess(t *testing.T) {
	h := newHarness(t)
	h.write(t, "clip.mov")
	if err := os.MkdirAll(h.stagingDir(), 0o755); err != nil {
		t.Fatal(err)
	}
	stale := filepath.Join(h.stagingDir(), "transcode-123.mp4")
	if err := os.WriteFile(stale, []byte("partial"), 0o644); err != nil {
		t.Fatal(err)
	}
	// Written by a process that has since exited.
	before := processStart.Add(-time.Hour)
	if err := os.Chtimes(stale, before, before); err != nil {
		t.Fatal(err)
	}
	// Another job is writing this one right now.
	live := filepath.Join(h.stagingDir(), "transcode-456.mp4")
	if err := os.WriteFile(live, []byte("in progress"), 0o644); err != nil {
		t.Fatal(err)
	}

	if err := h.handler(writingTranscode(&[]string{})).Run(context.Background(), params(t, "clip.mov", "mp4"), func(float64) {}); err != nil {
		t.Fatal(err)
	}
	if left := entries(t, h.stagingDir()); len(left) != 1 || left[0] != "transcode-456.mp4" {
		t.Errorf("staging dir holds %v, want the crashed run's leftover gone and the running job's output kept", left)
	}
}

func TestPrepareStagingDoesNotTouchSiblingInstances(t *testing.T) {
	dataDir := t.TempDir()

	// Instance A has an older in-flight transcode staged in its own tmp/<inst-a> dir.
	t.Setenv(storageutil.InstanceIDEnvVar, "inst-a")
	dirA, err := prepareStaging(dataDir)
	if err != nil {
		t.Fatalf("prepareStaging A: %v", err)
	}
	inFlightA := filepath.Join(dirA, "transcode-live-a.mp4")
	if err := os.WriteFile(inFlightA, []byte("live-from-a"), 0o600); err != nil {
		t.Fatal(err)
	}
	// Older than instance B's processStart — previously prepareStaging would delete this!
	beforeB := processStart.Add(-2 * time.Hour)
	if err := os.Chtimes(inFlightA, beforeB, beforeB); err != nil {
		t.Fatal(err)
	}

	// Instance B prepares its own staging dir on the same dataDir.
	t.Setenv(storageutil.InstanceIDEnvVar, "inst-b")
	dirB, err := prepareStaging(dataDir)
	if err != nil {
		t.Fatalf("prepareStaging B: %v", err)
	}
	if dirA == dirB {
		t.Fatalf("instance A and B shared staging dir %s", dirA)
	}
	if _, err := os.Stat(inFlightA); err != nil {
		t.Errorf("instance B deleted instance A's live staged transcode: %v", err)
	}
}

func TestRunNeverOverwritesAndNamesOutputWhenItRuns(t *testing.T) {
	h := newHarness(t)
	h.write(t, "clip.mov")
	h.write(t, "clip.mkv")
	h.write(t, "clip.webm")
	handler := h.handler(writingTranscode(&[]string{}))
	ctx := context.Background()

	// Both jobs share a stem; the second runs after the first wrote clip.mp4.
	for _, name := range []string{"clip.mov", "clip.mkv"} {
		if err := handler.Run(ctx, params(t, name, "mp4"), func(float64) {}); err != nil {
			t.Fatal(err)
		}
	}
	// An MKV of clip.webm must not replace the clip.mkv already there.
	if err := handler.Run(ctx, params(t, "clip.webm", "mkv"), func(float64) {}); err != nil {
		t.Fatal(err)
	}

	for _, name := range []string{"clip.mp4", "clip_(1).mp4", "clip_(1).mkv"} {
		if !h.exists(name) {
			t.Errorf("%s is missing", name)
		}
	}
	if content, _ := os.ReadFile(filepath.Join(h.filesDir, "clip.mkv")); string(content) != "source" {
		t.Error("the MKV overwrote a file that was already there")
	}
}

func TestRunRemovesTempFileOnFailure(t *testing.T) {
	h := newHarness(t)
	h.write(t, "clip.mov")
	failing := func(_ context.Context, p RemuxParams) error {
		if err := write(p, "partial"); err != nil {
			return err
		}
		return errors.New("remux exploded")
	}

	err := h.handler(failing).Run(context.Background(), params(t, "clip.mov", "mp4"), func(float64) {})
	if err == nil || err.Error() != "remux exploded" {
		t.Fatalf("Run error = %v, want the remux's error", err)
	}
	if h.exists("clip.mp4") || len(entries(t, h.stagingDir())) != 0 {
		t.Error("a failed transcode left a file behind")
	}
}

func TestRunRemovesTempFileOnCancel(t *testing.T) {
	h := newHarness(t)
	h.write(t, "clip.mov")
	started := make(chan struct{})
	blocking := func(ctx context.Context, p RemuxParams) error {
		if err := write(p, "partial"); err != nil {
			return err
		}
		close(started)
		<-ctx.Done()
		return ctx.Err()
	}

	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() {
		done <- h.handler(blocking).Run(ctx, params(t, "clip.mov", "mp4"), func(float64) {})
	}()
	<-started
	cancel()

	if err := <-done; !errors.Is(err, context.Canceled) {
		t.Fatalf("Run error = %v, want context.Canceled", err)
	}
	if h.exists("clip.mp4") || len(entries(t, h.stagingDir())) != 0 {
		t.Error("a canceled transcode left a file behind")
	}
}

func TestRunPicksAFreeNameWhenOneAppearsMidRun(t *testing.T) {
	h := newHarness(t)
	h.write(t, "clip.mov")
	// Someone uploads clip.mp4 while the remux is still writing.
	racing := func(_ context.Context, p RemuxParams) error {
		h.write(t, "clip.mp4")
		return write(p, "encoded")
	}

	if err := h.handler(racing).Run(context.Background(), params(t, "clip.mov", "mp4"), func(float64) {}); err != nil {
		t.Fatal(err)
	}
	if content, _ := os.ReadFile(filepath.Join(h.filesDir, "clip.mp4")); string(content) != "source" {
		t.Error("the transcode replaced a file that appeared mid-run")
	}
	if content, _ := os.ReadFile(filepath.Join(h.filesDir, "clip_(1).mp4")); string(content) != "encoded" {
		t.Error("the output did not land under the next free name")
	}
}

// TestRunFailsWhenTheDeviceIsUnplugged checks that a retry of a job whose
// device has gone neither runs nor lands anything: its namespace is gone, and
// nothing falls back to the internal drive.
func TestRunFailsWhenTheDeviceIsUnplugged(t *testing.T) {
	h := newHarness(t)
	h.write(t, "clip.mov")
	h.registry.Unregister(vfs.FilesNamespace(testSerial))
	ran := false
	remux := func(_ context.Context, p RemuxParams) error {
		ran = true
		return write(p, "encoded")
	}

	err := h.handler(remux).Run(context.Background(), params(t, "clip.mov", "mp4"), func(float64) {})
	if !errors.Is(err, ErrSourceNotFound) || ran {
		t.Fatalf("Run error = %v, remux ran = %v; want ErrSourceNotFound before any remux", err, ran)
	}
	if h.exists("clip.mp4") {
		t.Error("the output landed")
	}
}

func TestValidate(t *testing.T) {
	h := newHarness(t)
	h.write(t, "clip.mov")
	outside := filepath.Join(t.TempDir(), "outside.mov")
	if err := os.WriteFile(outside, []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, filepath.Join(h.filesDir, "escape.mov")); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(filepath.Join(h.filesDir, "videos.mov"), 0o755); err != nil {
		t.Fatal(err)
	}
	validate := h.handler(nil).Validate

	cases := []struct {
		name    string
		params  json.RawMessage
		wantErr error
	}{
		{"source still there", params(t, "clip.mov", "mp4"), nil},
		{"original quality", paramsAt(t, "clip.mov", "mp4", QualityOriginal), nil},
		{"source gone", params(t, "gone.mov", "mp4"), ErrSourceNotFound},
		{"path traversal", params(t, "../../../etc/passwd", "mp4"), ErrInvalidPath},
		{"symlink out of the files dir", params(t, "escape.mov", "mp4"), ErrInvalidPath},
		{"a folder", params(t, "videos.mov", "mp4"), ErrSourceNotFound},
		{"unknown format", params(t, "clip.mov", "h264"), ErrInvalidFormat},
		{"small quality, which only a re-encode offered", paramsAt(t, "clip.mov", "mp4", "small"), ErrInvalidQuality},
		{"same format", params(t, "clip.mp4", "mp4"), ErrInvalidFormat},
		{"a format sprocket does not write", params(t, "clip.mp4", "avi"), ErrInvalidFormat},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			if err := validate(c.params); !errors.Is(err, c.wantErr) {
				t.Errorf("Validate error = %v, want %v", err, c.wantErr)
			}
		})
	}
}

// fixture copies videoutil's H.264 and AAC test clip into the files dir as
// name.
func (h harness) fixture(t *testing.T, name string) {
	t.Helper()
	h.fixtureFrom(t, "h264-gop12.mp4", name)
}

// fixtureFrom copies the videoutil test clip clip into the files dir as name.
func (h harness) fixtureFrom(t *testing.T, clip, name string) {
	t.Helper()
	src, err := os.Open(filepath.Join("testdata", clip))
	if err != nil {
		t.Fatal(err)
	}
	defer src.Close()
	dst, err := os.Create(filepath.Join(h.filesDir, name))
	if err != nil {
		t.Fatal(err)
	}
	defer dst.Close()
	if _, err := io.Copy(dst, src); err != nil {
		t.Fatal(err)
	}
}

func (h harness) queue(t *testing.T) *jobutil.Queue {
	t.Helper()
	queue := jobutil.NewQueue(jobutil.NewQueueParams{Database: dbtest.NewDB(t)})
	queue.Register(jobutil.RegisterParams{Kind: Kind, Handler: h.handler(nil)})
	return queue
}

func TestEnqueueQueuesARemuxInTheCopyLane(t *testing.T) {
	h := newHarness(t)
	h.fixture(t, "clip.mp4")
	result, err := Enqueue(context.Background(), EnqueueParams{Queue: h.queue(t), Registry: h.registry, Params: Params{RelPath: "clip.mp4", Serial: testSerial, Format: "mkv"}})
	if err != nil {
		t.Fatal(err)
	}
	if result.Job.Lane != LaneCopy || result.Job.Name != "Convert clip.mp4 to MKV" {
		t.Fatalf("job = %+v, want %q in the copy lane", result.Job, "Convert clip.mp4 to MKV")
	}
}

// TestRunRemuxesForReal runs the default remux, not a fake, end to end.
func TestRunRemuxesForReal(t *testing.T) {
	h := newHarness(t)
	h.fixture(t, "clip.mp4")
	if err := h.handler(nil).Run(context.Background(), params(t, "clip.mp4", "mkv"), func(float64) {}); err != nil {
		t.Fatal(err)
	}
	info, err := Probe(context.Background(), filepath.Join(h.filesDir, "clip.mkv"))
	if err != nil || info.VideoCodec != "h264" {
		t.Fatalf("output probe = %+v, %v, want the source's h264", info, err)
	}
}

func TestEnqueueRejectsBadRequests(t *testing.T) {
	h := newHarness(t)
	queue := h.queue(t)
	h.write(t, "notes.txt")
	h.fixture(t, "clip.mp4")
	h.fixtureFrom(t, "fragmented.mp4", "fragmented.mp4")

	cases := []struct {
		name    string
		params  Params
		wantErr error
	}{
		{"unknown format", Params{RelPath: "clip.mp4", Serial: testSerial, Format: "h264"}, ErrInvalidFormat},
		{"small quality", Params{RelPath: "clip.mp4", Serial: testSerial, Format: "mkv", Quality: "small"}, ErrInvalidQuality},
		{"same format", Params{RelPath: "clip.MP4", Serial: testSerial, Format: "mp4"}, ErrInvalidFormat},
		{"codecs the format cannot hold", Params{RelPath: "clip.mp4", Serial: testSerial, Format: "webm"}, ErrInvalidFormat},
		// Its codecs fit MKV, but the device cannot write from a fragmented
		// MP4, so the job would only fail (#3419).
		{"a fragmented MP4", Params{RelPath: "fragmented.mp4", Serial: testSerial, Format: "mkv"}, ErrInvalidFormat},
		{"missing relPath", Params{Serial: testSerial, Format: "mp4"}, ErrInvalidPath},
		{"path traversal", Params{RelPath: "../../../etc/passwd", Serial: testSerial, Format: "mp4"}, ErrInvalidPath},
		{"missing source", Params{RelPath: "gone.mov", Serial: testSerial, Format: "mp4"}, ErrSourceNotFound},
		{"not a video", Params{RelPath: "notes.txt", Serial: testSerial, Format: "mp4"}, ErrNotAVideo},
		// The internal drive is never asked in its place.
		{"a device that is not attached", Params{RelPath: "clip.mp4", Serial: "unplugged", Format: "mkv"}, ErrSourceNotFound},
		{"the device root", Params{RelPath: ".", Serial: testSerial, Format: "mkv"}, ErrInvalidPath},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			_, err := Enqueue(context.Background(), EnqueueParams{Queue: queue, Registry: h.registry, Params: c.params})
			if !errors.Is(err, c.wantErr) {
				t.Errorf("Enqueue error = %v, want %v", err, c.wantErr)
			}
		})
	}
	list, err := queue.List(context.Background(), jobutil.ListParams{Kinds: []string{Kind}})
	if err != nil {
		t.Fatal(err)
	}
	if len(list.Jobs) != 0 {
		t.Errorf("rejected requests queued %d job(s)", len(list.Jobs))
	}
}
