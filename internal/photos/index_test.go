package photos_test

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"image"
	"image/color"
	"image/jpeg"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gin-gonic/gin"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

type indexTestDeps struct {
	database   *db.DatabaseSqlc
	eventBus   *eventbus.Bus
	photoIndex *photos.IndexControl
}

// newIndexEngine mounts the photos admin router behind RequireAdmin, the way
// routes.go does, with requests coming from *username.
func newIndexEngine(t *testing.T, username *string) (*gin.Engine, indexTestDeps) {
	t.Helper()
	database := dbtest.NewDB(t)
	testkit.CreateUser(t, database, "admin")
	testkit.CreateUser(t, database, "member")
	if _, err := database.Queries.PromoteToAdmin(context.Background(), "admin"); err != nil {
		t.Fatal(err)
	}
	bus := eventbus.New()
	photoIndex := photos.NewIndexControl()
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal {
			return accessutil.Principal{IsAdmin: *username == "admin"}
		}),
		testkit.WithMiddleware(func(c *gin.Context) {
			c = ctxutil.With(c, "username", *username)
			c.Next()
		}),
		testkit.WithAdminRouter(database, photos.NewAdminRouter(photos.AdminDeps{
			EventBus:   bus,
			PhotoIndex: photoIndex,
		})),
	)
	return engine, indexTestDeps{database: database, eventBus: bus, photoIndex: photoIndex}
}

func doIndexReq(t *testing.T, engine *gin.Engine, method, path string) (int, photos.IndexStatusResult) {
	t.Helper()
	w := httptest.NewRecorder()
	engine.ServeHTTP(w, httptest.NewRequest(method, path, nil))
	var status photos.IndexStatusResult
	if w.Code == http.StatusOK {
		if err := json.Unmarshal(w.Body.Bytes(), &status); err != nil {
			t.Fatalf("decode %s: %v", w.Body.String(), err)
		}
	}
	return w.Code, status
}

// TestPhotoIndex_StatusPauseResume: an admin reads the index status, pauses
// the pass and resumes it, and each change is announced; a member is refused
// all three (#3556).
func TestPhotoIndex_StatusPauseResume(t *testing.T) {
	t.Parallel()
	username := "member"
	engine, deps := newIndexEngine(t, &username)
	for _, r := range []struct{ method, path string }{
		{http.MethodGet, "/api/v1/photos/index-status"},
		{http.MethodPost, "/api/v1/photos/index/pause"},
		{http.MethodPost, "/api/v1/photos/index/resume"},
	} {
		if code, _ := doIndexReq(t, engine, r.method, r.path); code != http.StatusForbidden {
			t.Errorf("member %s %s = %d, want 403", r.method, r.path, code)
		}
	}

	username = "admin"
	events, unsubscribe := deps.eventBus.Subscribe("test")
	defer unsubscribe()
	expectEvent := func(after string) {
		t.Helper()
		select {
		case evt := <-events:
			if evt.Kind != eventbus.EventPhotoIndexChanged {
				t.Errorf("after %s: event %q, want photo_index_changed", after, evt.Kind)
			}
		case <-time.After(5 * time.Second):
			t.Errorf("after %s: no photo_index_changed", after)
		}
	}

	code, status := doIndexReq(t, engine, http.MethodGet, "/api/v1/photos/index-status")
	if code != http.StatusOK || status.Running || status.Paused || status.LastRunAt != nil || status.Failures == nil {
		t.Fatalf("status = %d %+v, want 200, idle, never run, an empty failure list", code, status)
	}
	if code, status = doIndexReq(t, engine, http.MethodPost, "/api/v1/photos/index/pause"); code != http.StatusOK || !status.Paused {
		t.Fatalf("pause = %d %+v, want 200 and paused", code, status)
	}
	expectEvent("pause")
	if _, status = doIndexReq(t, engine, http.MethodGet, "/api/v1/photos/index-status"); !status.Paused {
		t.Errorf("status after pause = %+v, want paused", status)
	}
	if code, status = doIndexReq(t, engine, http.MethodPost, "/api/v1/photos/index/resume"); code != http.StatusOK || status.Paused {
		t.Fatalf("resume = %d %+v, want 200 and not paused", code, status)
	}
	expectEvent("resume")
}

// TestPhotoIndex_StatusReportsThePass: what the background pass counted is
// what the status route returns.
func TestPhotoIndex_StatusReportsThePass(t *testing.T) {
	t.Parallel()
	username := "admin"
	engine, deps := newIndexEngine(t, &username)
	ctx := context.Background()
	reg := vfs.NewRegistry()
	mem := vfstest.NewMemVFS("files")
	if err := reg.Register(vfs.Namespace{ID: "files", Description: "files"}, mem); err != nil {
		t.Fatal(err)
	}
	var photo bytes.Buffer
	if err := jpeg.Encode(&photo, image.NewRGBA(image.Rect(0, 0, 16, 16)), nil); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"/a.jpg", "/broken.jpg"} {
		body := photo.Bytes()
		if name == "/broken.jpg" {
			body = []byte("not a jpeg")
		}
		if err := mem.Write(ctx, name, bytes.NewReader(body), vfs.WriteOptions{ContentType: "image/jpeg"}); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := photos.BackfillHashes(photos.BackfillHashesParams{
		Ctx: ctx, Queries: deps.database.Queries, Registry: reg,
		Control: deps.photoIndex, EventBus: deps.eventBus,
	}); err != nil {
		t.Fatal(err)
	}
	code, status := doIndexReq(t, engine, http.MethodGet, "/api/v1/photos/index-status")
	want := []photos.IndexFailure{{RelPath: "broken.jpg", Reason: photos.IndexFailureUndecodable}}
	if code != http.StatusOK || status.Running || status.LastRunAt == nil ||
		status.Total != 2 || status.Hashed != 1 || status.DatesRead != 2 || status.Failed != 1 ||
		!reflect.DeepEqual(status.Failures, want) {
		t.Errorf("status = %d %+v, want 200 and a finished pass: 2 photos, 1 hashed, 2 dated, broken.jpg undecodable", code, status)
	}
}

// TestPauseResumeIndex_Idempotent: pausing twice or resuming a pass that is
// not paused changes nothing, so a repeated tap or a retried request is safe.
func TestPauseResumeIndex_Idempotent(t *testing.T) {
	t.Parallel()
	control := photos.NewIndexControl()
	for range 2 {
		status, err := photos.PauseIndex(photos.PauseIndexParams{Control: control})
		if err != nil {
			t.Fatal(err)
		}
		if !status.Paused || status.Running {
			t.Errorf("after pause: %+v, want paused and not running", status)
		}
	}
	for range 2 {
		status, err := photos.ResumeIndex(photos.ResumeIndexParams{Control: control})
		if err != nil {
			t.Fatal(err)
		}
		if status.Paused {
			t.Errorf("after resume: %+v, want not paused", status)
		}
	}
}

// TestIndexStatus_NoControl: a graph without an index control reports an
// idle, empty index and refuses to pause what it cannot control.
func TestIndexStatus_NoControl(t *testing.T) {
	t.Parallel()
	status, err := photos.IndexStatus(photos.IndexStatusParams{})
	if err != nil {
		t.Fatal(err)
	}
	if status.Running || status.Paused || status.Total != 0 || status.LastRunAt != nil || status.Failures == nil {
		t.Errorf("status = %+v, want idle, empty, and an empty failure list", status)
	}
	if _, err := photos.PauseIndex(photos.PauseIndexParams{}); err == nil {
		t.Error("pause without a control succeeded, want an error")
	}
	if _, err := photos.ResumeIndex(photos.ResumeIndexParams{}); err == nil {
		t.Error("resume without a control succeeded, want an error")
	}
}

// photoJPEG encodes a 64x48 JPEG whose pixels depend on seed, so two seeds
// hash apart.
func photoJPEG(t *testing.T, seed int) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, 64, 48))
	for y := range 48 {
		for x := range 64 {
			v := uint8((x*4 + y*seed*7) % 256)
			img.Set(x, y, color.RGBA{R: v, G: 255 - v, B: uint8(seed * 40), A: 255})
		}
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, nil); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// hashRows lists the photo_hashes rows that have a dHash, keyed by path.
func hashRows(t *testing.T, q db.Querier) map[string]db.ListNearDuplicatesRow {
	t.Helper()
	rows, err := q.ListNearDuplicates(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	out := map[string]db.ListNearDuplicatesRow{}
	for _, r := range rows {
		out[r.RelPath] = r
	}
	return out
}

// TestBackfillHashes: photos whose thumbnails were cached before hashes were
// stored had no photo_hashes row, so duplicate detection never saw them
// (#1666). The backfill hashes them, leaves complete rows alone, and does
// nothing on a second run.
func TestBackfillHashes(t *testing.T) {
	t.Parallel()
	const serial = "USB-PHOTOS"
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	same := photoJPEG(t, 1)
	for name, data := range map[string][]byte{
		"a.jpg":        same,
		"copy/a.jpg":   same,
		"b.jpg":        photoJPEG(t, 3),
		"done.jpg":     photoJPEG(t, 5),
		"notes.txt":    []byte("not a photo"),
		"legacy/c.jpg": photoJPEG(t, 2),
	} {
		full := filepath.Join(filesDir, name)
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, data, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	svc := storageutil.NewStorageService(usbDetector{mountPoint: mountPoint, serial: serial})
	database := dbtest.NewDB(t)
	ctx := context.Background()
	// A complete row is trusted as it is; a legacy row with only the dHash
	// the old thumbnail path wrote gets its content hash.
	seedHashes(t, database.Queries, []hashRow{
		{serial, "done.jpg", "00000000000000aa", "kept"},
		{serial, "legacy/c.jpg", "00000000000000bb", ""},
	})

	params := photos.BackfillHashesParams{
		Ctx: ctx, Queries: database.Queries, Registry: deviceRegistry(t, svc), IOSemaphore: iosemutil.NewWithConcurrency(1),
	}
	res, err := photos.BackfillHashes(params)
	if err != nil {
		t.Fatal(err)
	}
	// done.jpg's hashes are complete, so only its capture date is read.
	if res != (photos.BackfillHashesResult{Scanned: 5, Hashed: 4, Dated: 1}) {
		t.Fatalf("result = %+v, want 5 scanned, 4 hashed and 1 dated", res)
	}

	rows := hashRows(t, database.Queries)
	sum := sha256.Sum256(same)
	for _, p := range []string{"a.jpg", "copy/a.jpg"} {
		if rows[p].ContentHash.String != hex.EncodeToString(sum[:]) || !rows[p].Dhash.Valid {
			t.Errorf("%s: row = %+v, want its dHash and SHA-256", p, rows[p])
		}
	}
	if got := rows["done.jpg"]; got.Dhash.String != "00000000000000aa" || got.ContentHash.String != "kept" {
		t.Errorf("done.jpg was rehashed: %+v", got)
	}
	if got := rows["legacy/c.jpg"]; !got.ContentHash.Valid || got.Dhash.String == "00000000000000bb" {
		t.Errorf("legacy/c.jpg: row = %+v, want a fresh dHash and a content hash", got)
	}

	// The identical pair comes back as one exact group.
	groups := listGroups(t, photos.ListDuplicatesParams{
		Ctx: ctx, Queries: database.Queries, Threshold: 0, Access: systemAccess(t),
	})
	if want := []string{"exact: " + serial + "|a.jpg " + serial + "|copy/a.jpg"}; !reflect.DeepEqual(groups, want) {
		t.Errorf("groups = %q, want %q", groups, want)
	}

	again, err := photos.BackfillHashes(params)
	if err != nil {
		t.Fatal(err)
	}
	if again != (photos.BackfillHashesResult{Scanned: 5}) {
		t.Errorf("second run = %+v, want nothing hashed", again)
	}
}

// TestBackfillHashesKeepsADHashItCannotDecode: a photo only a client could
// render keeps the dHash it sent and gains a content hash.
func TestBackfillHashesKeepsADHashItCannotDecode(t *testing.T) {
	t.Parallel()
	const serial = "USB-PHOTOS"
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	if err := os.MkdirAll(filesDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(filesDir, "x.jpg"), []byte("undecodable"), 0o644); err != nil {
		t.Fatal(err)
	}
	database := dbtest.NewDB(t)
	seedHashes(t, database.Queries, []hashRow{{serial, "x.jpg", "00000000000000cc", ""}})

	if _, err := photos.BackfillHashes(photos.BackfillHashesParams{
		Ctx: context.Background(), Queries: database.Queries,
		Registry: deviceRegistry(t, storageutil.NewStorageService(usbDetector{mountPoint: mountPoint, serial: serial})),
	}); err != nil {
		t.Fatal(err)
	}
	got := hashRows(t, database.Queries)["x.jpg"]
	sum := sha256.Sum256([]byte("undecodable"))
	if got.Dhash.String != "00000000000000cc" || got.ContentHash.String != hex.EncodeToString(sum[:]) {
		t.Errorf("row = %+v, want the old dHash and the file's SHA-256", got)
	}
}

// TestStorePhotoHashes_SkipsTrashAndCanonicalizes: the row is keyed the way
// ListDuplicates and the access checks spell the path, and a trashed photo
// gets none.
func TestStorePhotoHashes_SkipsTrashAndCanonicalizes(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	for _, p := range []string{"/trip//a.jpg", ".trash/x/a.jpg"} {
		if _, err := photos.StorePhotoHashes(photos.StorePhotoHashesParams{
			Ctx: context.Background(), Queries: database.Queries, RelPath: p,
			DHash: "0000000000000001", Source: bytes.NewReader([]byte("a")),
		}); err != nil {
			t.Fatal(err)
		}
	}
	rows := hashRows(t, database.Queries)
	if len(rows) != 1 || !rows["trip/a.jpg"].ContentHash.Valid {
		t.Errorf("rows = %+v, want only trip/a.jpg", rows)
	}
}

// backfillLibrary writes files under a USB device's files directory and
// returns params for a backfill over it.
func backfillLibrary(t *testing.T, files map[string][]byte) photos.BackfillHashesParams {
	t.Helper()
	const serial = "USB-PHOTOS"
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	for name, data := range files {
		full := filepath.Join(filesDir, name)
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, data, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	return photos.BackfillHashesParams{
		Ctx:      context.Background(),
		Queries:  dbtest.NewDB(t).Queries,
		Registry: deviceRegistry(t, storageutil.NewStorageService(usbDetector{mountPoint: mountPoint, serial: serial})),
	}
}

// waitFor polls cond until it holds, failing the test after five seconds.
func waitFor(t *testing.T, what string, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for !cond() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(5 * time.Millisecond)
	}
}

func indexStatus(t *testing.T, control *photos.IndexControl) photos.IndexStatusResult {
	t.Helper()
	status, err := photos.IndexStatus(photos.IndexStatusParams{Control: control})
	if err != nil {
		t.Fatal(err)
	}
	return status
}

// TestBackfillHashes_PausesBetweenFilesAndYieldsItsSlot: a paused pass reads
// no photo and holds no IO slot, so foreground requests get every one, and on
// resume it carries on and finishes the library (#3556).
func TestBackfillHashes_PausesBetweenFilesAndYieldsItsSlot(t *testing.T) {
	t.Parallel()
	params := backfillLibrary(t, map[string][]byte{
		"a.jpg": photoJPEG(t, 1), "b.jpg": photoJPEG(t, 2), "c.jpg": photoJPEG(t, 3),
	})
	sem := iosemutil.NewWithConcurrency(3)
	control := photos.NewIndexControl()
	params.IOSemaphore, params.Control = sem, control
	if _, err := photos.PauseIndex(photos.PauseIndexParams{Control: control}); err != nil {
		t.Fatal(err)
	}

	// Watch the semaphore for as long as the pass runs: it never holds more
	// than one slot.
	var fewest atomic.Int64
	fewest.Store(int64(sem.Cap()))
	stop := make(chan struct{})
	watched := make(chan struct{})
	go func() {
		defer close(watched)
		for {
			select {
			case <-stop:
				return
			default:
			}
			if n := int64(sem.Available()); n < fewest.Load() {
				fewest.Store(n)
			}
		}
	}()

	done := make(chan photos.BackfillHashesResult)
	go func() {
		res, err := photos.BackfillHashes(params)
		if err != nil {
			t.Error(err)
		}
		done <- res
	}()

	waitFor(t, "the pass to list the library", func() bool { return indexStatus(t, control).Total == 3 })
	time.Sleep(50 * time.Millisecond)
	status := indexStatus(t, control)
	if !status.Running || !status.Paused || status.Hashed != 0 {
		t.Fatalf("paused status = %+v, want running and paused with nothing hashed", status)
	}
	if sem.Available() != sem.Cap() {
		t.Fatalf("paused pass holds %d IO slots, want none", sem.Cap()-sem.Available())
	}

	resumed, err := photos.ResumeIndex(photos.ResumeIndexParams{Control: control})
	if err != nil {
		t.Fatal(err)
	}
	if resumed.Paused {
		t.Errorf("resume returned %+v, want not paused", resumed)
	}
	var res photos.BackfillHashesResult
	select {
	case res = <-done:
	case <-time.After(10 * time.Second):
		t.Fatal("the resumed pass never finished")
	}
	close(stop)
	<-watched

	if res != (photos.BackfillHashesResult{Scanned: 3, Hashed: 3}) {
		t.Errorf("result = %+v, want 3 scanned and hashed", res)
	}
	if got := sem.Cap() - int(fewest.Load()); got > 1 {
		t.Errorf("the pass held %d IO slots at once, want at most one", got)
	}
	final := indexStatus(t, control)
	if final.Running || final.Total != 3 || final.Hashed != 3 || final.DatesRead != 3 || final.Failed != 0 || final.LastRunAt == nil {
		t.Errorf("final status = %+v, want 3 of 3 hashed and dated, a last run time, not running", final)
	}
}

// TestBackfillHashes_PausedPassStopsOnCancel: a pass paused at shutdown
// returns instead of waiting forever for a resume.
func TestBackfillHashes_PausedPassStopsOnCancel(t *testing.T) {
	t.Parallel()
	params := backfillLibrary(t, map[string][]byte{"a.jpg": photoJPEG(t, 1)})
	ctx, cancel := context.WithCancel(context.Background())
	params.Ctx = ctx
	params.Control = photos.NewIndexControl()
	if _, err := photos.PauseIndex(photos.PauseIndexParams{Control: params.Control}); err != nil {
		t.Fatal(err)
	}
	done := make(chan error)
	go func() {
		_, err := photos.BackfillHashes(params)
		done <- err
	}()
	waitFor(t, "the pass to list the library", func() bool { return indexStatus(t, params.Control).Total == 1 })
	cancel()
	select {
	case err := <-done:
		if !errors.Is(err, context.Canceled) {
			t.Errorf("err = %v, want context.Canceled", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("a canceled, paused pass never returned")
	}
	if status := indexStatus(t, params.Control); status.Running {
		t.Errorf("status = %+v, want not running", status)
	}
}

// TestBackfillHashes_ListsFailuresByReason: a photo that will not decode is
// counted as failed and listed with its reason, rather than counted hashed
// while its row stays incomplete (#3556).
func TestBackfillHashes_ListsFailuresByReason(t *testing.T) {
	t.Parallel()
	params := backfillLibrary(t, map[string][]byte{
		"good.jpg":   photoJPEG(t, 1),
		"broken.jpg": []byte("not a jpeg"),
	})
	params.Control = photos.NewIndexControl()
	res, err := photos.BackfillHashes(params)
	if err != nil {
		t.Fatal(err)
	}
	if res != (photos.BackfillHashesResult{Scanned: 2, Hashed: 1, Failed: 1}) {
		t.Errorf("result = %+v, want 1 hashed and 1 failed", res)
	}
	status := indexStatus(t, params.Control)
	if status.Hashed != 1 || status.Failed != 1 || len(status.Failures) != 1 {
		t.Fatalf("status = %+v, want 1 hashed and broken.jpg failed", status)
	}
	if got := status.Failures[0]; got.RelPath != "broken.jpg" || got.Serial != "USB-PHOTOS" || got.Reason != photos.IndexFailureUndecodable {
		t.Errorf("failure = %+v, want broken.jpg undecodable", got)
	}
}

// TestBackfillHashes_PublishesIndexEvents: the pass announces its start and
// its finish, and pause and resume announce themselves, so an open status
// view fetches the status again.
func TestBackfillHashes_PublishesIndexEvents(t *testing.T) {
	t.Parallel()
	params := backfillLibrary(t, map[string][]byte{"a.jpg": photoJPEG(t, 1)})
	bus := eventbus.New()
	events, unsubscribe := bus.Subscribe("test")
	defer unsubscribe()
	params.Control, params.EventBus = photos.NewIndexControl(), bus

	if _, err := photos.PauseIndex(photos.PauseIndexParams{Control: params.Control, EventBus: bus}); err != nil {
		t.Fatal(err)
	}
	if _, err := photos.ResumeIndex(photos.ResumeIndexParams{Control: params.Control, EventBus: bus}); err != nil {
		t.Fatal(err)
	}
	if _, err := photos.BackfillHashes(params); err != nil {
		t.Fatal(err)
	}
	// Pause, resume, the pass starting, and the pass finishing.
	for i := range 4 {
		select {
		case evt := <-events:
			if evt.Kind != eventbus.EventPhotoIndexChanged || evt.Path != "" || evt.Data != nil {
				t.Errorf("event %d = %+v, want a bare photo_index_changed", i, evt)
			}
		case <-time.After(5 * time.Second):
			t.Fatalf("got %d events, want 4", i)
		}
	}
}

// TestBackfillHashes_HandsEveryLibraryPhotoToWarm: the backfill is where an
// existing library's grid thumbnails are queued (#4219). Every photo it
// lists, hashed already or not, reaches Warm once the pass is done; nothing
// in the trash does.
func TestBackfillHashes_HandsEveryLibraryPhotoToWarm(t *testing.T) {
	t.Parallel()
	params := backfillLibrary(t, map[string][]byte{
		"a.jpg": photoJPEG(t, 1), "Camera/b.jpg": photoJPEG(t, 2), ".trash/1-c/c.jpg": photoJPEG(t, 3),
	})
	if _, err := photos.BackfillHashes(params); err != nil {
		t.Fatal(err)
	}
	var warmed []string
	params.Warm = func(photo photos.DuplicatePhoto) {
		warmed = append(warmed, photo.DeviceSerial+":"+photo.RelPath)
	}
	// The second pass hashes nothing, and still hands every photo over.
	if _, err := photos.BackfillHashes(params); err != nil {
		t.Fatal(err)
	}
	slices.Sort(warmed)
	want := []string{"USB-PHOTOS:Camera/b.jpg", "USB-PHOTOS:a.jpg"}
	if !slices.Equal(warmed, want) {
		t.Errorf("Warm heard %v, want %v", warmed, want)
	}
}
