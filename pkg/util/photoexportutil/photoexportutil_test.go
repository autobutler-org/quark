package photoexportutil_test

// cspell:ignore photoexportutil

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"io"
	"path"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/photoexportutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

type fixture struct {
	database *db.DatabaseSqlc
	registry vfs.Registry
	bus      *eventbus.Bus
	files    vfs.VFS
	access   accessutil.Access
	userID   int64
}

func newFixture(t *testing.T) fixture {
	t.Helper()
	database := dbtest.NewDB(t)
	f := fixture{
		database: database,
		registry: vfs.NewRegistry(),
		bus:      eventbus.New(),
		files:    vfstest.NewMemVFS(vfs.FilesNamespace("")),
	}
	if err := f.registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, f.files); err != nil {
		t.Fatal(err)
	}
	user, err := database.Queries.CreateUser(context.Background(), db.CreateUserParams{Username: "grandma", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	f.userID = user.ID
	if err := database.Queries.SetUserAdmin(context.Background(), db.SetUserAdminParams{Username: user.Username, IsAdmin: 1}); err != nil {
		t.Fatal(err)
	}
	loaded, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.Principal{UserID: user.ID, IsAdmin: true}})
	if err != nil {
		t.Fatal(err)
	}
	f.access = loaded.Access
	return f
}

func (f fixture) put(t *testing.T, rel string, content []byte) {
	t.Helper()
	ctx := context.Background()
	if err := f.files.MkdirAll(ctx, path.Dir(rel)); err != nil {
		t.Fatal(err)
	}
	if err := f.files.Write(ctx, rel, bytes.NewReader(content), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
}

func (f fixture) read(t *testing.T, rel string) []byte {
	t.Helper()
	file, err := f.files.Open(context.Background(), rel)
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	content, err := io.ReadAll(file)
	if err != nil {
		t.Fatal(err)
	}
	return content
}

func (f fixture) export(photo string, o photoexportutil.Options, folder *photoexportutil.Folder) (photoexportutil.ExportPhotoResult, error) {
	return photoexportutil.ExportPhoto(photoexportutil.ExportPhotoParams{
		Ctx: context.Background(), Database: f.database, Registry: f.registry, EventBus: f.bus,
		Access: f.access, Photo: photoexportutil.Photo{RelPath: photo}, Options: o, Folder: folder,
	})
}

func testJPEG(t *testing.T, w, h int) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for i := range img.Pix {
		img.Pix[i] = uint8(i)
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, nil); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// An export lands beside the photo as "<name> (export).<ext>", then
// " (export) (1)", tells the clients, and leaves the photo byte for byte.
func TestExportPhotoBesideNumbersAndLeavesOriginal(t *testing.T) {
	f := newFixture(t)
	original := testJPEG(t, 300, 200)
	f.put(t, "Trip/IMG_1.jpg", original)
	sub, unsubscribe := f.bus.Subscribe("test")
	defer unsubscribe()

	o := photoexportutil.Options{Format: photoexportutil.FormatJPEG, LongEdge: 150}
	first, err := f.export("Trip/IMG_1.jpg", o, nil)
	if err != nil {
		t.Fatal(err)
	}
	if first.RelPath != "Trip/IMG_1 (export).jpg" || first.Width != 150 || first.Height != 100 {
		t.Fatalf("first export = %+v", first)
	}
	second, err := f.export("Trip/IMG_1.jpg", o, nil)
	if err != nil {
		t.Fatal(err)
	}
	if second.RelPath != "Trip/IMG_1 (export) (1).jpg" {
		t.Fatalf("second export at %q", second.RelPath)
	}
	cfg, err := jpeg.DecodeConfig(bytes.NewReader(f.read(t, second.RelPath)))
	if err != nil || cfg.Width != 150 {
		t.Fatalf("export decodes to %+v, %v", cfg, err)
	}
	if sha256.Sum256(f.read(t, "Trip/IMG_1.jpg")) != sha256.Sum256(original) {
		t.Fatal("the photo changed")
	}
	select {
	case evt := <-sub:
		if evt.Kind != eventbus.EventUpload || evt.Path != first.RelPath {
			t.Fatalf("event = %+v", evt)
		}
	default:
		t.Fatal("no event published")
	}
}

// An export into a folder lands there, in PNG with a .png name.
func TestExportPhotoIntoFolder(t *testing.T) {
	f := newFixture(t)
	f.put(t, "Trip/IMG_1.jpg", testJPEG(t, 30, 20))
	if err := f.files.MkdirAll(context.Background(), "For Mom"); err != nil {
		t.Fatal(err)
	}
	result, err := f.export("Trip/IMG_1.jpg", photoexportutil.Options{Format: photoexportutil.FormatPNG}, &photoexportutil.Folder{RelPath: "For Mom"})
	if err != nil {
		t.Fatal(err)
	}
	if result.RelPath != "For Mom/IMG_1 (export).png" {
		t.Fatalf("export at %q", result.RelPath)
	}
	if _, err := png.DecodeConfig(bytes.NewReader(f.read(t, result.RelPath))); err != nil {
		t.Fatalf("export is not a PNG: %v", err)
	}
}

// The viewer's saved rotation is part of what an export shows.
func TestExportPhotoAppliesSavedRotation(t *testing.T) {
	f := newFixture(t)
	f.put(t, "IMG_1.jpg", testJPEG(t, 30, 20))
	if err := photoutil.SaveRotation(photoutil.SaveRotationParams{
		Ctx: context.Background(), Queries: f.database.Queries, RelPath: "IMG_1.jpg", RotationQuarters: 1,
	}); err != nil {
		t.Fatal(err)
	}
	result, err := f.export("IMG_1.jpg", photoexportutil.Options{Format: photoexportutil.FormatPNG}, nil)
	if err != nil {
		t.Fatal(err)
	}
	if result.Width != 20 || result.Height != 30 {
		t.Fatalf("export is %d × %d, want 20 × 30", result.Width, result.Height)
	}
}

// The failures a person can fix come back as themselves, and none of them
// leaves a file behind.
func TestExportPhotoErrors(t *testing.T) {
	f := newFixture(t)
	f.put(t, "IMG_1.jpg", testJPEG(t, 30, 20))
	f.put(t, "notes.jpg", []byte("not a photo"))
	jpegOpts := photoexportutil.Options{Format: photoexportutil.FormatJPEG}
	for _, tc := range []struct {
		name   string
		photo  string
		o      photoexportutil.Options
		folder *photoexportutil.Folder
		want   error
	}{
		{"webp", "IMG_1.jpg", photoexportutil.Options{Format: photoexportutil.FormatWebP}, nil, photoexportutil.ErrFormatUnavailable},
		{"bad quality", "IMG_1.jpg", photoexportutil.Options{Format: photoexportutil.FormatJPEG, Quality: 101}, nil, photoexportutil.ErrInvalidOptions},
		{"tiny edge", "IMG_1.jpg", photoexportutil.Options{Format: photoexportutil.FormatJPEG, LongEdge: 2}, nil, photoexportutil.ErrInvalidOptions},
		{"missing", "gone.jpg", jpegOpts, nil, photoexportutil.ErrPhotoNotFound},
		{"no folder", "IMG_1.jpg", jpegOpts, &photoexportutil.Folder{RelPath: "nowhere"}, photoexportutil.ErrFolderNotFound},
		{"not an image", "notes.jpg", jpegOpts, nil, photoexportutil.ErrNotAnImage},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if _, err := f.export(tc.photo, tc.o, tc.folder); !errors.Is(err, tc.want) {
				t.Fatalf("err = %v, want %v", err, tc.want)
			}
		})
	}
	entries, err := f.files.List(context.Background(), "", nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(entries) != 2 {
		t.Fatalf("files after failed exports = %v, want only the two put", entries)
	}
}

// A download renders straight to the writer.
func TestRenderPhoto(t *testing.T) {
	f := newFixture(t)
	f.put(t, "IMG_1.jpg", testJPEG(t, 300, 200))
	var out bytes.Buffer
	result, err := photoexportutil.RenderPhoto(photoexportutil.RenderPhotoParams{
		Ctx: context.Background(), Queries: f.database.Queries, Registry: f.registry, Access: f.access,
		Photo: photoexportutil.Photo{RelPath: "IMG_1.jpg"}, Options: photoexportutil.Options{Format: photoexportutil.FormatJPEG, LongEdge: 30},
		Dst: &out,
	})
	if err != nil || result.Width != 30 {
		t.Fatalf("render = %+v, %v", result, err)
	}
	if _, err := jpeg.DecodeConfig(&out); err != nil {
		t.Fatal(err)
	}
	_, err = photoexportutil.RenderPhoto(photoexportutil.RenderPhotoParams{
		Ctx: context.Background(), Queries: f.database.Queries, Registry: f.registry, Access: f.access,
		Photo: photoexportutil.Photo{RelPath: "gone.jpg"}, Options: photoexportutil.Options{Format: photoexportutil.FormatJPEG}, Dst: io.Discard,
	})
	if !errors.Is(err, photoexportutil.ErrPhotoNotFound) || !errors.Is(err, photoutil.ErrRenderNotStarted) {
		t.Fatalf("missing photo: err = %v", err)
	}
}

// The job exports every photo it can, reports its progress, and fails with
// a count of those it could not.
func TestExportJob(t *testing.T) {
	f := newFixture(t)
	f.put(t, "A/1.jpg", testJPEG(t, 30, 20))
	f.put(t, "B/2.png", func() []byte {
		var buf bytes.Buffer
		img := image.NewNRGBA(image.Rect(0, 0, 8, 8))
		img.Set(1, 1, color.NRGBA{R: 9, A: 255})
		_ = png.Encode(&buf, img)
		return buf.Bytes()
	}())
	handler := photoexportutil.NewHandler(photoexportutil.NewHandlerParams{Database: f.database, Registry: f.registry, EventBus: f.bus})
	raw, err := json.Marshal(photoexportutil.JobParams{
		Photos:  []photoexportutil.Photo{{RelPath: "A/1.jpg"}, {RelPath: "B/2.png"}, {RelPath: "gone.jpg"}},
		Options: photoexportutil.Options{Format: photoexportutil.FormatJPEG},
	})
	if err != nil {
		t.Fatal(err)
	}
	var progress []float64
	ctx := jobutil.WithUserID(context.Background(), f.userID)
	err = handler.Run(ctx, raw, func(p float64) { progress = append(progress, p) })
	var partial *photoexportutil.PartialError
	if !errors.As(err, &partial) || partial.Failed != 1 || partial.Total != 3 {
		t.Fatalf("err = %v, want 1 of 3 failed", err)
	}
	if len(progress) != 3 || progress[2] != 1 {
		t.Fatalf("progress = %v", progress)
	}
	for _, rel := range []string{"A/1 (export).jpg", "B/2 (export).jpg"} {
		if _, err := f.files.Stat(context.Background(), rel); err != nil {
			t.Errorf("%s: %v", rel, err)
		}
	}
	if err := handler.Validate(raw); err != nil {
		t.Fatal(err)
	}
}

// StartExport refuses what it can tell is wrong before it queues anything.
func TestStartExportRefuses(t *testing.T) {
	f := newFixture(t)
	queue := jobutil.NewQueue(jobutil.NewQueueParams{Database: f.database})
	queue.Register(jobutil.RegisterParams{Kind: photoexportutil.Kind, Handler: photoexportutil.NewHandler(photoexportutil.NewHandlerParams{Database: f.database, Registry: f.registry})})
	start := func(photos []photoexportutil.Photo, o photoexportutil.Options) error {
		_, err := photoexportutil.StartExport(photoexportutil.StartExportParams{
			Ctx: context.Background(), Queue: queue, Access: f.access, Photos: photos, Options: o,
		})
		return err
	}
	jpegOpts := photoexportutil.Options{Format: photoexportutil.FormatJPEG}
	if err := start(nil, jpegOpts); !errors.Is(err, photoexportutil.ErrNothingToExport) {
		t.Errorf("no photos: %v", err)
	}
	if err := start(make([]photoexportutil.Photo, photoexportutil.MaxPhotos+1), jpegOpts); !errors.Is(err, photoexportutil.ErrTooManyPhotos) {
		t.Errorf("too many: %v", err)
	}
	if err := start([]photoexportutil.Photo{{RelPath: "a.jpg"}}, photoexportutil.Options{Format: "avif"}); !errors.Is(err, photoexportutil.ErrFormatUnavailable) {
		t.Errorf("avif: %v", err)
	}
	if err := start([]photoexportutil.Photo{{RelPath: "a.jpg"}, {RelPath: "b.jpg"}}, jpegOpts); err != nil {
		t.Errorf("valid export: %v", err)
	}
}

// StartExport canonicalizes a root-level photo's directory to "" (never ".").
func TestStartExportRootCanonical(t *testing.T) {
	f := newFixture(t)
	queue := jobutil.NewQueue(jobutil.NewQueueParams{Database: f.database})
	queue.Register(jobutil.RegisterParams{Kind: photoexportutil.Kind, Handler: photoexportutil.NewHandler(photoexportutil.NewHandlerParams{Database: f.database, Registry: f.registry})})
	res, err := photoexportutil.StartExport(photoexportutil.StartExportParams{
		Ctx:     context.Background(),
		Queue:   queue,
		Access:  f.access,
		Photos:  []photoexportutil.Photo{{RelPath: "a.jpg"}, {RelPath: "b.jpg"}},
		Options: photoexportutil.Options{Format: photoexportutil.FormatJPEG},
	})
	if err != nil {
		t.Fatal(err)
	}
	got, err := queue.Get(context.Background(), jobutil.GetParams{ID: res.JobID})
	if err != nil {
		t.Fatal(err)
	}
	if _, rel := got.Job.Source(); rel != "" {
		t.Fatalf("job.Source() relPath = %q, want \"\"", rel)
	}
}

// The background export job skips private photos and carries archived marks
// onto exported copies.
func TestExportJobVisibility(t *testing.T) {
	f := newFixture(t)
	f.put(t, "A/1.jpg", testJPEG(t, 30, 20))
	f.put(t, "B/2.jpg", testJPEG(t, 30, 20))
	ctx := context.Background()
	if _, err := visibilityutil.MarkPhotos(visibilityutil.MarkPhotosParams{
		Ctx: ctx, Queries: f.database.Queries, UserID: f.userID,
		State: visibilityutil.StateArchived, Marked: true, Photos: []visibilityutil.Photo{{RelPath: "A/1.jpg"}},
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := visibilityutil.MarkPhotos(visibilityutil.MarkPhotosParams{
		Ctx: ctx, Queries: f.database.Queries, UserID: f.userID,
		State: visibilityutil.StatePrivate, Marked: true, Photos: []visibilityutil.Photo{{RelPath: "B/2.jpg"}},
	}); err != nil {
		t.Fatal(err)
	}

	handler := photoexportutil.NewHandler(photoexportutil.NewHandlerParams{Database: f.database, Registry: f.registry, EventBus: f.bus})
	raw, err := json.Marshal(photoexportutil.JobParams{
		Photos:  []photoexportutil.Photo{{RelPath: "A/1.jpg"}, {RelPath: "B/2.jpg"}},
		Options: photoexportutil.Options{Format: photoexportutil.FormatJPEG},
	})
	if err != nil {
		t.Fatal(err)
	}
	err = handler.Run(jobutil.WithUserID(ctx, f.userID), raw, func(float64) {})
	var partial *photoexportutil.PartialError
	if !errors.As(err, &partial) || partial.Failed != 1 || partial.Total != 2 {
		t.Fatalf("err = %v, want 1 of 2 failed", err)
	}
	if _, err := f.files.Stat(ctx, "B/2 (export).jpg"); !errors.Is(err, vfs.ErrNotFound) {
		t.Errorf("private photo was exported: stat err = %v", err)
	}
	if _, err := f.files.Stat(ctx, "A/1 (export).jpg"); err != nil {
		t.Fatalf("archived photo was not exported: %v", err)
	}
	loaded, err := visibilityutil.Load(visibilityutil.LoadParams{Ctx: ctx, Queries: f.database.Queries, UserID: f.userID})
	if err != nil {
		t.Fatal(err)
	}
	if !loaded.View.Archived("", "A/1 (export).jpg") {
		t.Error("exported archived photo lost archived mark")
	}
}

// NewHandler acquires and releases its IOSemaphore around each photo.
func TestExportJobIOSemaphore(t *testing.T) {
	f := newFixture(t)
	f.put(t, "A/1.jpg", testJPEG(t, 30, 20))
	sem := iosemutil.NewWithConcurrency(1)
	handler := photoexportutil.NewHandler(photoexportutil.NewHandlerParams{
		Database: f.database, Registry: f.registry, EventBus: f.bus, IOSemaphore: sem,
	})
	raw, err := json.Marshal(photoexportutil.JobParams{
		Photos:  []photoexportutil.Photo{{RelPath: "A/1.jpg"}},
		Options: photoexportutil.Options{Format: photoexportutil.FormatJPEG},
	})
	if err != nil {
		t.Fatal(err)
	}

	// Hold the only slot: a short-lived context fails to acquire it and exports nothing.
	if !sem.Acquire(context.Background(), time.Second) {
		t.Fatal("failed to hold semaphore")
	}
	busyCtx, cancel := context.WithTimeout(jobutil.WithUserID(context.Background(), f.userID), 20*time.Millisecond)
	defer cancel()
	if err := handler.Run(busyCtx, raw, func(float64) {}); !errors.Is(err, context.DeadlineExceeded) {
		sem.Release()
		t.Fatalf("busy semaphore run = %v, want DeadlineExceeded", err)
	}
	sem.Release()

	// Once released, the job succeeds and returns the slot.
	if err := handler.Run(jobutil.WithUserID(context.Background(), f.userID), raw, func(float64) {}); err != nil {
		t.Fatalf("free semaphore run: %v", err)
	}
	if sem.Available() != sem.Cap() {
		t.Fatalf("semaphore leaked slot: available %d of %d", sem.Available(), sem.Cap())
	}
}
