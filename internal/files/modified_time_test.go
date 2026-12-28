package files_test

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/gin-gonic/gin"

	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// newDatedRegistry is a registry whose internal namespace is a host directory
// holding photo.jpg and a folder, the way a device's files are kept.
func newDatedRegistry(t *testing.T) (vfs.Registry, vfs.VFS) {
	t.Helper()
	ctx := context.Background()
	fsys, err := vfstest.NewLocalVFS(t.TempDir(), vfs.FilesNamespace(""))
	if err != nil {
		t.Fatal(err)
	}
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, fsys); err != nil {
		t.Fatal(err)
	}
	if err := fsys.Write(ctx, "photo.jpg", strings.NewReader("x"), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	if err := fsys.MkdirAll(ctx, "folder"); err != nil {
		t.Fatal(err)
	}
	return registry, fsys
}

func TestSetModifiedTimeDatesTheFileAndAnnouncesIt(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	registry, fsys := newDatedRegistry(t)
	bus := eventbus.New()
	events, unsubscribe := bus.Subscribe("test")
	defer unsubscribe()
	want := time.Date(2015, 6, 1, 9, 30, 0, 0, time.UTC)

	result, err := files.SetModifiedTime(files.SetModifiedTimeParams{
		Ctx: ctx, Registry: registry, EventBus: bus, FilePath: "photo.jpg", ModifiedAt: want,
	})
	if err != nil {
		t.Fatalf("SetModifiedTime: %v", err)
	}
	if !result.ModTime.Equal(want) {
		t.Errorf("result ModTime = %v, want %v", result.ModTime, want)
	}
	info, err := fsys.Stat(ctx, "photo.jpg")
	if err != nil {
		t.Fatal(err)
	}
	if !info.ModTime.Equal(want) {
		t.Errorf("stat ModTime = %v, want %v", info.ModTime, want)
	}
	select {
	case evt := <-events:
		if evt.Kind != eventbus.EventUpload || evt.Path != "photo.jpg" {
			t.Errorf("event = %+v, want an upload of photo.jpg", evt)
		}
	case <-time.After(time.Second):
		t.Error("no event published")
	}
}

func TestSetModifiedTimeNormalizesPathAndAllowsNilEventBus(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	registry, fsys := newDatedRegistry(t)
	bus := eventbus.New()
	events, unsubscribe := bus.Subscribe("test")
	defer unsubscribe()
	want := time.Date(2016, 7, 2, 10, 15, 0, 0, time.UTC)

	if _, err := files.SetModifiedTime(files.SetModifiedTimeParams{
		Ctx: ctx, Registry: registry, EventBus: bus, FilePath: "/photo.jpg", ModifiedAt: want,
	}); err != nil {
		t.Fatalf("SetModifiedTime(/photo.jpg): %v", err)
	}
	select {
	case evt := <-events:
		if evt.Kind != eventbus.EventUpload || evt.Path != "photo.jpg" {
			t.Errorf("event = %+v, want cleaned path photo.jpg", evt)
		}
	case <-time.After(time.Second):
		t.Error("no event published")
	}

	wantNilBus := time.Date(2017, 8, 3, 11, 20, 0, 0, time.UTC)
	if _, err := files.SetModifiedTime(files.SetModifiedTimeParams{
		Ctx: ctx, Registry: registry, EventBus: nil, FilePath: "photo.jpg", ModifiedAt: wantNilBus,
	}); err != nil {
		t.Fatalf("SetModifiedTime with nil EventBus: %v", err)
	}
	info, err := fsys.Stat(ctx, "photo.jpg")
	if err != nil {
		t.Fatal(err)
	}
	if !info.ModTime.Equal(wantNilBus) {
		t.Errorf("stat ModTime = %v, want %v", info.ModTime, wantNilBus)
	}
}

func TestSetModifiedTimeRefusals(t *testing.T) {
	t.Parallel()
	registry, _ := newDatedRegistry(t)
	memRegistry := vfs.NewRegistry()
	if err := memRegistry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, vfstest.NewMemVFS(vfs.FilesNamespace(""))); err != nil {
		t.Fatal(err)
	}
	valid := time.Date(2015, 6, 1, 0, 0, 0, 0, time.UTC)
	var invalid *files.InvalidRequestError
	var missing *files.NotFoundError

	for name, tc := range map[string]struct {
		registry vfs.Registry
		path     string
		at       time.Time
		want     func(error) bool
	}{
		"folder":                  {registry, "folder", valid, func(err error) bool { return errors.As(err, &invalid) }},
		"before 1970":             {registry, "photo.jpg", time.Date(1969, 12, 31, 0, 0, 0, 0, time.UTC), func(err error) bool { return errors.As(err, &invalid) }},
		"two days ahead":          {registry, "photo.jpg", time.Now().Add(48 * time.Hour), func(err error) bool { return errors.As(err, &invalid) }},
		"climbs out":              {registry, "../photo.jpg", valid, func(err error) bool { return errors.As(err, &invalid) }},
		"trash":                   {registry, ".trash/x/photo.jpg", valid, func(err error) bool { return errors.As(err, &invalid) }},
		"leading slash trash":     {registry, "/.trash/x/photo.jpg", valid, func(err error) bool { return errors.As(err, &invalid) }},
		"versions dir":            {registry, ".quark-versions/photo.jpg/v1", valid, func(err error) bool { return errors.As(err, &invalid) }},
		"leading slash originals": {registry, "/.quark-originals/photo.jpg", valid, func(err error) bool { return errors.As(err, &invalid) }},
		"temp write file":         {registry, "folder/.vfs-write-123", valid, func(err error) bool { return errors.As(err, &invalid) }},
		"empty path":              {registry, "", valid, func(err error) bool { return errors.As(err, &invalid) }},
		"root slash":              {registry, "/", valid, func(err error) bool { return errors.As(err, &invalid) }},
		"missing":                 {registry, "gone.jpg", valid, func(err error) bool { return errors.As(err, &missing) }},
		"no mtime":                {memRegistry, "photo.jpg", valid, func(err error) bool { return errors.Is(err, files.ErrModifiedTimeUnsupported) }},
	} {
		t.Run(name, func(t *testing.T) {
			_, err := files.SetModifiedTime(files.SetModifiedTimeParams{
				Ctx: context.Background(), Registry: tc.registry, EventBus: eventbus.New(),
				FilePath: tc.path, ModifiedAt: tc.at,
			})
			if !tc.want(err) {
				t.Errorf("err = %v (%T)", err, err)
			}
		})
	}
}

// setModifiedTime calls PUT /api/v1/files/modified-time.
func setModifiedTime(engine *gin.Engine, serial, filePath string, at time.Time) *httptest.ResponseRecorder {
	body, _ := json.Marshal(map[string]string{
		"filePath": filePath, "serial": serial, "modifiedAt": at.Format(time.RFC3339),
	})
	return doRequest(engine, http.MethodPut, "/api/v1/files/modified-time", bytes.NewReader(body), "application/json")
}

// hostModTime is the host file's modification time.
func hostModTime(t *testing.T, filesDir, rel string) time.Time {
	t.Helper()
	fi, err := os.Stat(filepath.Join(filesDir, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatal(err)
	}
	return fi.ModTime()
}

// A file on the internal drive or a USB device takes the date it is given,
// and the listing reports it (#3973).
func TestSetModifiedTime_DatesAFileOnEachDevice(t *testing.T) {
	t.Parallel()
	h := newDeviceUploadHarness(t)
	taken := time.Date(2016, 8, 14, 17, 5, 0, 0, time.UTC)

	for serial, dir := range map[string]string{"": h.internalDir, testUsbSerial: h.usbDir} {
		writeFixture(t, dir, "Camera/IMG_1.jpg")
		w := setModifiedTime(h.engine, serial, "Camera/IMG_1.jpg", taken)
		if w.Code != http.StatusOK {
			t.Fatalf("serial %q: PUT = %d %s, want 200", serial, w.Code, w.Body.String())
		}
		var got struct {
			Name       string    `json:"name"`
			ModifiedAt time.Time `json:"modifiedAt"`
		}
		if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
			t.Fatal(err)
		}
		if got.Name != "IMG_1.jpg" || !got.ModifiedAt.Equal(taken) {
			t.Errorf("serial %q: body = %+v, want IMG_1.jpg at %v", serial, got, taken)
		}
		if mt := hostModTime(t, dir, "Camera/IMG_1.jpg"); !mt.Equal(taken) {
			t.Errorf("serial %q: host mtime = %v, want %v", serial, mt, taken)
		}
		if evt := h.nextEvent(t); evt.Kind != eventbus.EventUpload || evt.Path != "Camera/IMG_1.jpg" || evt.DeviceSerial != serial {
			t.Errorf("serial %q: event = %+v, want an upload of the file on its device", serial, evt)
		}
	}

	w := doRequest(h.engine, http.MethodGet, "/api/v1/files?rootDir=Camera", nil, "")
	var listed []struct {
		ModifiedAt time.Time `json:"modifiedAt"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &listed); w.Code != http.StatusOK || err != nil {
		t.Fatalf("listing = %d %s", w.Code, w.Body.String())
	}
	for _, entry := range listed {
		if !entry.ModifiedAt.Equal(taken) {
			t.Errorf("listed modifiedAt = %v, want %v", entry.ModifiedAt, taken)
		}
	}
}

func TestSetModifiedTime_RefusesBadRequests(t *testing.T) {
	t.Parallel()
	h := newDeviceUploadHarness(t)
	writeFixture(t, h.internalDir, "a.jpg")
	if err := os.MkdirAll(filepath.Join(h.internalDir, "folder"), 0o755); err != nil {
		t.Fatal(err)
	}
	valid := time.Date(2016, 1, 1, 0, 0, 0, 0, time.UTC)

	for name, tc := range map[string]struct {
		path string
		at   time.Time
		want int
	}{
		"folder":              {"folder", valid, http.StatusBadRequest},
		"leading slash trash": {"/.trash/x/a.jpg", valid, http.StatusBadRequest},
		"versions dir":        {".quark-versions/a.jpg", valid, http.StatusBadRequest},
		"before 1970":         {"a.jpg", time.Date(1960, 1, 1, 0, 0, 0, 0, time.UTC), http.StatusBadRequest},
		"future":              {"a.jpg", time.Now().Add(72 * time.Hour), http.StatusBadRequest},
		"missing":             {"gone.jpg", valid, http.StatusNotFound},
	} {
		if w := setModifiedTime(h.engine, "", tc.path, tc.at); w.Code != tc.want {
			t.Errorf("%s: PUT = %d %s, want %d", name, w.Code, w.Body.String(), tc.want)
		}
	}
	bad := doRequest(h.engine, http.MethodPut, "/api/v1/files/modified-time",
		strings.NewReader(`{"filePath":"a.jpg","modifiedAt":"yesterday"}`), "application/json")
	if bad.Code != http.StatusBadRequest {
		t.Errorf("unparsable time: PUT = %d, want 400", bad.Code)
	}
}

// Dating a file is a change: a read share is refused and a path outside every
// share reads as missing.
func TestSetModifiedTime_NeedsWriteAccess(t *testing.T) {
	t.Parallel()
	h := newAccessHarness(t, false)
	writeFixture(t, h.filesDir, "shared/f.jpg")
	writeFixture(t, h.filesDir, "other/o.jpg")
	h.grant(t, "shared", accessutil.Read)
	before := hostModTime(t, h.filesDir, "shared/f.jpg")
	at := time.Date(2016, 1, 1, 0, 0, 0, 0, time.UTC)

	expectCodes(t, http.StatusForbidden, map[string]*httptest.ResponseRecorder{
		"read share": setModifiedTime(h.engine, "", "shared/f.jpg", at),
	})
	expectCodes(t, http.StatusNotFound, map[string]*httptest.ResponseRecorder{
		"outside": setModifiedTime(h.engine, "", "other/o.jpg", at),
	})
	if mt := hostModTime(t, h.filesDir, "shared/f.jpg"); !mt.Equal(before) {
		t.Errorf("a refused request changed the mtime to %v", mt)
	}
}
