// cspell:words thumbversionutil

package photos_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/gin-gonic/gin"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func TestVersion(t *testing.T) {
	at := time.Unix(1700000000, 999_000_000)
	if got := photos.Version(at, 0, "", ""); got != "1700000000.0" {
		t.Errorf("Version = %q, want 1700000000.0", got)
	}
	if got := photos.Version(at, 3, "", ""); got != "1700000000.3" {
		t.Errorf("Version = %q, want 1700000000.3", got)
	}
	if got := photos.Version(at, 1, "9f2c", ""); got != "1700000000.1.k9f2c" {
		t.Errorf("Version = %q, want 1700000000.1.k9f2c", got)
	}
	if got := photos.Version(at, 2, "", "a1b2c3d4"); got != "1700000000.2.ra1b2c3d4" {
		t.Errorf("Version = %q, want 1700000000.2.ra1b2c3d4", got)
	}
	if got := photos.AvatarVersion(at); got != "1700000000999" {
		t.Errorf("AvatarVersion = %q, want 1700000000999", got)
	}
}

func TestCacheControl(t *testing.T) {
	cases := []struct{ requested, current, want string }{
		{"", "1.0", photos.Revalidate},
		{"1.0", "1.0", photos.Immutable},
		{"1.0", "1.1", photos.Revalidate},
		// No current version: nothing a client names can match it.
		{"", "", photos.Revalidate},
		{"1.0", "", photos.Revalidate},
	}
	for _, tc := range cases {
		if got := photos.CacheControl(tc.requested, tc.current); got != tc.want {
			t.Errorf("CacheControl(%q, %q) = %q, want %q", tc.requested, tc.current, got, tc.want)
		}
	}
}

func TestSemaphoreClass(t *testing.T) {
	cases := []struct {
		path    string
		isVideo bool
		want    iosemutil.Class
	}{
		{"photos/a.jpg", false, iosemutil.Decode},
		{"photos/a.heic", false, iosemutil.Decode},
		{"photos/a.jxl", false, iosemutil.Decode},
		{"photos/a.CR2", false, iosemutil.Raw},
		{"photos/a.mp4", true, iosemutil.Video},
	}
	for _, tc := range cases {
		if got := photos.SemaphoreClass(tc.path, tc.isVideo); got != tc.want {
			t.Errorf("SemaphoreClass(%q, %v) = %v, want %v", tc.path, tc.isVideo, got, tc.want)
		}
	}
}

func newPhotosEngine(t *testing.T, reg vfs.Registry) *gin.Engine {
	t.Helper()
	return testkit.NewTestEngine(
		testkit.WithSystemPrincipal(),
		testkit.WithRouter(photos.NewRouter(photos.Deps{
			VFSRegistry: reg,
		})),
	)
}

func newPhotosEngineWithNS(t *testing.T) (*gin.Engine, *vfstest.MemVFS) {
	t.Helper()
	reg, mem := testkit.NewMemRegistry(t)
	return newPhotosEngine(t, reg), mem
}

func doPhotosReq(engine *gin.Engine, method, path string, body []byte) *httptest.ResponseRecorder {
	return testkit.DoJSON(engine, method, path, body)
}

func TestCopyPhoto_Refusals(t *testing.T) {
	engine, _ := newPhotosEngineWithNS(t)

	cases := []struct {
		name     string
		body     []byte
		wantCode int
	}{
		{"not found", []byte(`{"relPath":"/ghost.jpg"}`), http.StatusNotFound},
		{"missing relPath", []byte(`{}`), http.StatusBadRequest},
		{"invalid JSON", []byte(`not-json`), http.StatusBadRequest},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			w := doPhotosReq(engine, http.MethodPost, "/api/v1/photos/copy", tc.body)
			if w.Code != tc.wantCode {
				t.Errorf("expected %d, got %d: %s", tc.wantCode, w.Code, w.Body.String())
			}
		})
	}
}

// TestDevicePhoto_ReadAndCopiedOnItsDevice: a photo on a USB drive used to be
// copied by the storage service and described from the internal drive's file
// at the same path (#2645). Both now go through the drive's own namespace.
func TestDevicePhoto_ReadAndCopiedOnItsDevice(t *testing.T) {
	const serial = "USB-1"
	ctx := context.Background()
	reg := vfs.NewRegistry()
	internal := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	usb := vfstest.NewMemVFS(vfs.FilesNamespace(serial))
	for id, ns := range map[string]*vfstest.MemVFS{vfs.FilesNamespace(""): internal, vfs.FilesNamespace(serial): usb} {
		if err := reg.Register(vfs.Namespace{ID: id}, ns); err != nil {
			t.Fatal(err)
		}
	}
	_ = internal.Write(ctx, "a.jpg", strings.NewReader("internal"), vfs.WriteOptions{})
	_ = usb.Write(ctx, "a.jpg", strings.NewReader("usb photo"), vfs.WriteOptions{})
	_ = usb.Write(ctx, "a.mov", strings.NewReader("live"), vfs.WriteOptions{})
	engine := testkit.NewTestEngine(
		testkit.WithSystemPrincipal(),
		testkit.WithRouter(photos.NewRouter(photos.Deps{
			Database:    dbtest.NewDB(t),
			VFSRegistry: reg,
		})),
	)

	body, _ := json.Marshal(map[string]string{"relPath": "a.jpg", "serial": serial})
	w := doPhotosReq(engine, http.MethodPost, "/api/v1/photos/copy", body)
	if w.Code != http.StatusOK {
		t.Fatalf("copy returned %d: %s", w.Code, w.Body.String())
	}
	var copyResp struct {
		RelPath string `json:"relPath"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &copyResp); err != nil {
		t.Fatalf("unmarshal copy response: %v", err)
	}
	if copyResp.RelPath != "a_copy.jpg" {
		t.Errorf("RelPath = %q, want a_copy.jpg", copyResp.RelPath)
	}
	if _, err := usb.Stat(ctx, "a.jpg"); err != nil {
		t.Errorf("original photo removed: %v", err)
	}
	if _, err := usb.Stat(ctx, "a_copy.jpg"); err != nil {
		t.Errorf("copy not on the usb drive: %v", err)
	}
	if _, err := internal.Stat(ctx, "a_copy.jpg"); err == nil {
		t.Error("copy landed on the internal drive")
	}

	w = doPhotosReq(engine, http.MethodGet, "/api/v1/photos/metadata?serial="+serial+"&relPath=a.jpg", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("metadata returned %d: %s", w.Code, w.Body.String())
	}
	var meta photos.PhotoMetadataJSON
	if err := json.Unmarshal(w.Body.Bytes(), &meta); err != nil {
		t.Fatal(err)
	}
	if meta.FileSize != int64(len("usb photo")) || meta.LivePhotoVideoPath != "a.mov" {
		t.Errorf("metadata = size %d, live %q; want the usb drive's photo", meta.FileSize, meta.LivePhotoVideoPath)
	}

	w = doPhotosReq(engine, http.MethodGet, "/api/v1/photos/metadata?serial=UNPLUGGED&relPath=a.jpg", nil)
	if w.Code != http.StatusNotFound {
		t.Errorf("metadata on an unplugged drive returned %d, want 404", w.Code)
	}
}
