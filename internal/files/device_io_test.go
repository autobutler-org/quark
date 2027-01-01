package files_test

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

const (
	testOfflineDataRoot = "/run/media/quark/sandisk/quark/data"
	testOfflineHostRoot = testOfflineDataRoot + "/files"
)

// eioVFS is a mounted device namespace whose kernel block device has gone
// offline (#5953): every filesystem operation fails with an *os.PathError
// carrying the host path and EIO.
type eioVFS struct {
	errno syscall.Errno
}

func (f eioVFS) pathErr(op, rel string) error {
	err := syscall.EIO
	if f.errno != 0 {
		err = f.errno
	}
	return &os.PathError{
		Op:   op,
		Path: filepath.Join(testOfflineHostRoot, filepath.FromSlash(rel)),
		Err:  err,
	}
}

func (f eioVFS) List(_ context.Context, p string, _ *vfs.ListFilter) ([]vfs.FileInfo, error) {
	return nil, f.pathErr("open", p)
}

func (f eioVFS) Stat(_ context.Context, p string) (vfs.FileInfo, error) {
	return vfs.FileInfo{}, f.pathErr("stat", p)
}

func (f eioVFS) Open(_ context.Context, p string) (vfs.File, error) {
	return nil, f.pathErr("open", p)
}

func (f eioVFS) Write(_ context.Context, p string, _ io.Reader, _ vfs.WriteOptions) error {
	return f.pathErr("open", p)
}

func (f eioVFS) Delete(_ context.Context, p string, _ vfs.DeleteOptions) error {
	return f.pathErr("remove", p)
}

func (f eioVFS) MkdirAll(_ context.Context, p string) error {
	return f.pathErr("mkdir", p)
}

func (f eioVFS) Move(_ context.Context, src, _ string) error {
	return f.pathErr("rename", src)
}

func (f eioVFS) Copy(_ context.Context, src, _ string, _ vfs.CopyOptions) error {
	return f.pathErr("open", src)
}

func (f eioVFS) Watch(_ context.Context, _ string) (<-chan vfs.WatchEvent, error) {
	return nil, vfs.ErrWatchNotSupported
}

func (f eioVFS) MoveFileIn(_ context.Context, _, dst string, _ vfs.WriteOptions) error {
	return f.pathErr("rename", dst)
}

func (f eioVFS) StagingDir(_ context.Context, name string) (string, error) {
	return "", f.pathErr("mkdir", filepath.Join("..", "tmp", name))
}

func (f eioVFS) Trash(_ context.Context, paths []string, opts vfs.TrashOptions) ([]vfs.TrashedItem, error) {
	rel := ""
	if len(paths) > 0 {
		rel = filepath.Join(opts.RootDir, paths[0])
	}
	return nil, f.pathErr("rename", rel)
}

func (f eioVFS) ListTrash(_ context.Context) ([]vfs.TrashItem, error) {
	return nil, f.pathErr("open", ".trash")
}

func (f eioVFS) ReadTrashEntry(_ context.Context, trashName string) (vfs.TrashEntry, error) {
	return vfs.TrashEntry{}, f.pathErr("open", filepath.Join(".trash", trashName))
}

func (f eioVFS) ListTrashContents(_ context.Context, ref vfs.TrashRef) (vfs.TrashContents, error) {
	return vfs.TrashContents{}, f.pathErr("open", filepath.Join(".trash", ref.TrashName))
}

func (f eioVFS) RestoreTrash(_ context.Context, _ []vfs.TrashRef) ([]vfs.RestoredItem, error) {
	return nil, f.pathErr("rename", ".trash")
}

func (f eioVFS) DeleteTrash(_ context.Context, _ []vfs.TrashRef) ([]string, error) {
	return nil, f.pathErr("remove", ".trash")
}

func (f eioVFS) EmptyTrash(_ context.Context) ([]string, error) {
	return nil, f.pathErr("open", ".trash")
}

func (f eioVFS) PurgeExpiredTrash(_ context.Context, _ time.Time) ([]string, error) {
	return nil, f.pathErr("open", ".trash")
}

func newOfflineDeviceEngine(t *testing.T, errno syscall.Errno) (*gin.Engine, string) {
	t.Helper()
	deps, internalDir, _ := newDeviceUploadDeps(t)
	deps.VFSRegistry.Unregister(vfs.FilesNamespace(testUsbSerial))
	if err := deps.VFSRegistry.Register(
		vfs.Namespace{ID: vfs.FilesNamespace(testUsbSerial), MountPath: testOfflineHostRoot},
		eioVFS{errno: errno},
	); err != nil {
		t.Fatal(err)
	}
	return newEngineForDeps(deps), internalDir
}

func multipartUploadRequest(t *testing.T, url, name, content string) *http.Request {
	t.Helper()
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	fw, err := mw.CreateFormFile("files", name)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := io.WriteString(fw, content); err != nil {
		t.Fatal(err)
	}
	if err := mw.Close(); err != nil {
		t.Fatal(err)
	}
	req := httptest.NewRequest(http.MethodPost, url, &buf)
	req.Header.Set("Content-Type", mw.FormDataContentType())
	return req
}

// Not parallel: swaps slog.SetDefault to verify the full OS error and host path
// still land in the server log while neither leaves in the HTTP body (#5953).
func TestDevice_IOErrorHidesHostPathAndLogsFullError(t *testing.T) {
	engine, internalDir := newOfflineDeviceEngine(t, syscall.EIO)
	writeFixture(t, internalDir, "docs/report.txt")

	prev := slog.Default()
	var logs bytes.Buffer
	slog.SetDefault(slog.New(slog.NewTextHandler(&logs, nil)))
	t.Cleanup(func() { slog.SetDefault(prev) })

	cases := []struct {
		name string
		call func() *httptest.ResponseRecorder
	}{
		{
			name: "create folder",
			call: func() *httptest.ResponseRecorder {
				return testkit.DoRequest(
					engine,
					http.MethodPost,
					"/api/v1/files/folder/Photos?serial="+testUsbSerial,
					strings.NewReader("folderName=2026"),
					"application/x-www-form-urlencoded",
				)
			},
		},
		{
			name: "list root",
			call: func() *httptest.ResponseRecorder {
				return testkit.DoGet(engine, "/api/v1/files?serial="+testUsbSerial)
			},
		},
		{
			name: "list folder",
			call: func() *httptest.ResponseRecorder {
				return testkit.DoGet(engine, "/api/v1/files?rootDir=Photos&serial="+testUsbSerial)
			},
		},
		{
			name: "stat file",
			call: func() *httptest.ResponseRecorder {
				return testkit.DoGet(engine, "/api/v1/files/stat?filePath=Photos/a.jpg&serial="+testUsbSerial)
			},
		},
		{
			name: "download file",
			call: func() *httptest.ResponseRecorder {
				return testkit.DoGet(engine, "/api/v1/files/download?filePath=Photos/a.jpg&serial="+testUsbSerial)
			},
		},
		{
			name: "upload multipart",
			call: func() *httptest.ResponseRecorder {
				return testkit.Serve(
					engine,
					multipartUploadRequest(t, "/api/v1/files/upload/Photos?serial="+testUsbSerial, "a.jpg", "bytes"),
				)
			},
		},
		{
			name: "upload session",
			call: func() *httptest.ResponseRecorder {
				return testkit.DoJSON(engine, http.MethodPost, "/api/v1/files/upload-session", map[string]any{
					"rootDir":   "Photos",
					"fileName":  "movie.mp4",
					"totalSize": 1024,
					"serial":    testUsbSerial,
				})
			},
		},
		{
			name: "move on device",
			call: func() *httptest.ResponseRecorder {
				return testkit.DoJSON(engine, http.MethodPut, "/api/v1/files", map[string]string{
					"oldFilePath":     "Photos/a.jpg",
					"newFilePath":     "Photos/b.jpg",
					"oldDeviceSerial": testUsbSerial,
					"newDeviceSerial": testUsbSerial,
				})
			},
		},
		{
			name: "move onto device",
			call: func() *httptest.ResponseRecorder {
				return testkit.DoJSON(engine, http.MethodPut, "/api/v1/files", map[string]string{
					"oldFilePath":     "docs/report.txt",
					"newFilePath":     "archive/report.txt",
					"oldDeviceSerial": "",
					"newDeviceSerial": testUsbSerial,
				})
			},
		},
		{
			name: "delete",
			call: func() *httptest.ResponseRecorder {
				return testkit.DoRequest(
					engine,
					http.MethodDelete,
					"/api/v1/files?rootDir=Photos&filePaths=a.jpg&serial="+testUsbSerial,
					nil,
					"",
				)
			},
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			logs.Reset()
			w := tc.call()
			raw := w.Body.String()
			if w.Code != http.StatusInternalServerError {
				t.Fatalf("status = %d (%s), want 500", w.Code, raw)
			}
			var body struct {
				Error string `json:"error"`
			}
			if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
				t.Fatalf("decode %q: %v", raw, err)
			}
			if body.Error != "storage device not responding" {
				t.Errorf("error = %q, want %q", body.Error, "storage device not responding")
			}
			if strings.Contains(raw, testOfflineDataRoot) || strings.Contains(raw, syscall.EIO.Error()) {
				t.Errorf("response body leaked host path or OS error: %s", raw)
			}
			logged := logs.String()
			if !strings.Contains(logged, testOfflineDataRoot) || !strings.Contains(logged, syscall.EIO.Error()) {
				t.Errorf("server log = %q, want host path %q and OS error %q", logged, testOfflineDataRoot, syscall.EIO.Error())
			}
		})
	}

	for _, errno := range []syscall.Errno{syscall.ENODEV, syscall.ENXIO} {
		t.Run(errno.Error(), func(t *testing.T) {
			logs.Reset()
			altEngine, _ := newOfflineDeviceEngine(t, errno)
			w := testkit.DoRequest(
				altEngine,
				http.MethodPost,
				"/api/v1/files/folder/Photos?serial="+testUsbSerial,
				strings.NewReader("folderName=2026"),
				"application/x-www-form-urlencoded",
			)
			raw := w.Body.String()
			if w.Code != http.StatusInternalServerError || !strings.Contains(raw, `"error":"storage device not responding"`) {
				t.Fatalf("status = %d (%s), want 500 storage device not responding", w.Code, raw)
			}
			if strings.Contains(raw, testOfflineDataRoot) || strings.Contains(raw, errno.Error()) {
				t.Errorf("response body leaked host path or OS error: %s", raw)
			}
			if logged := logs.String(); !strings.Contains(logged, testOfflineDataRoot) || !strings.Contains(logged, errno.Error()) {
				t.Errorf("server log = %q, want host path %q and OS error %q", logged, testOfflineDataRoot, errno.Error())
			}
		})
	}
}
