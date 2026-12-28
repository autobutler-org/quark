package files_test

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/gin-gonic/gin"

	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// --- ValidateDeleteFiles ---

func TestValidateDeleteFilesRefusesBadPaths(t *testing.T) {
	t.Parallel()
	cases := []struct {
		name    string
		rootDir string
		paths   []string
	}{
		{"parent", "", []string{".."}},
		{"climbs out", "", []string{"../../etc/passwd"}},
		{"climbs out of rootDir", "photos", []string{"../../etc/passwd"}},
		{"rootDir climbs out", "../..", []string{"etc/passwd"}},
		{"absolute rootDir climbs out", "/photos", []string{"../../etc/passwd"}},
		{"files directory itself", "", []string{"."}},
		{"empty", "", []string{""}},
		{"one bad path among good ones", "", []string{"a.txt", "../b.txt"}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			err := files.ValidateDeleteFiles(files.DeleteFilesParams{RootDir: tc.rootDir, FilePaths: tc.paths})
			var invalid *files.InvalidRequestError
			if !errors.As(err, &invalid) {
				t.Fatalf("ValidateDeleteFiles(%q, %q) = %v, want an InvalidRequestError", tc.rootDir, tc.paths, err)
			}
		})
	}
}

func TestValidateDeleteFilesAcceptsPathsInside(t *testing.T) {
	t.Parallel()
	err := files.ValidateDeleteFiles(files.DeleteFilesParams{
		RootDir:   "/photos",
		FilePaths: []string{"a.jpg", "trip/b.jpg", "trip/../c.jpg"},
	})
	if err != nil {
		t.Fatalf("ValidateDeleteFiles = %v, want nil", err)
	}
}

func TestValidateDeleteFilesCapsTheBatch(t *testing.T) {
	t.Parallel()
	paths := make([]string, files.MaxDeleteFiles+1)
	for i := range paths {
		paths[i] = fmt.Sprintf("f%d.txt", i)
	}
	if err := files.ValidateDeleteFiles(files.DeleteFilesParams{FilePaths: paths[:files.MaxDeleteFiles]}); err != nil {
		t.Fatalf("a batch of exactly MaxDeleteFiles = %v, want nil", err)
	}
	var invalid *files.InvalidRequestError
	if err := files.ValidateDeleteFiles(files.DeleteFilesParams{FilePaths: paths}); !errors.As(err, &invalid) {
		t.Fatalf("a batch over MaxDeleteFiles = %v, want an InvalidRequestError", err)
	}
}

// DeleteFiles validates before it touches storage, so a bad path is refused
// as the caller's mistake rather than reaching the trash and failing there.
func TestDeleteFilesRefusesAnEscapingPath(t *testing.T) {
	t.Parallel()
	err := files.DeleteFiles(files.DeleteFilesParams{FilePaths: []string{"../../etc/passwd"}})
	var invalid *files.InvalidRequestError
	if !errors.As(err, &invalid) {
		t.Fatalf("DeleteFiles = %v, want an InvalidRequestError", err)
	}
}

// MoveFile and ListFiles share the check, so neither hands an escaping path
// to the storage layer to fail there with an error the handler answers 500.
func TestMoveFileRefusesAnEscapingPath(t *testing.T) {
	t.Parallel()
	for _, p := range []files.MoveFileParams{
		{OldFilePath: "../../etc/passwd", NewFilePath: "x"},
		{OldFilePath: "x", NewFilePath: "/a/../../x"},
	} {
		err := files.MoveFile(p)
		var invalid *files.InvalidRequestError
		if !errors.As(err, &invalid) {
			t.Errorf("MoveFile(%q -> %q) = %v, want an InvalidRequestError", p.OldFilePath, p.NewFilePath, err)
		}
	}
}

func TestListFilesRefusesAnEscapingRootDir(t *testing.T) {
	t.Parallel()
	_, err := files.ListFiles(files.ListFilesParams{Ctx: context.Background(), RootDir: "../.."})
	var invalid *files.InvalidRequestError
	if !errors.As(err, &invalid) {
		t.Fatalf("ListFiles = %v, want an InvalidRequestError", err)
	}
}

// A move that replaces a file runs BeforeOverwrite while the old content is
// still there (#2992), and releases it only once the move has landed (#4716).
// A move to a free name, or onto a folder, does not.
func TestMoveFileRunsBeforeOverwriteOnlyWhenReplacingAFile(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	fsys := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, fsys); err != nil {
		t.Fatal(err)
	}
	for p, content := range map[string]string{"a.qslide": "moved", "b.qslide": "replaced", "c.qslide": "renamed"} {
		if err := fsys.Write(ctx, p, strings.NewReader(content), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	if err := fsys.MkdirAll(ctx, "folder"); err != nil {
		t.Fatal(err)
	}

	var seen []string
	for _, move := range [][2]string{{"a.qslide", "b.qslide"}, {"c.qslide", "free.qslide"}, {"free.qslide", "folder"}} {
		// A move onto a folder may be refused; only the hook matters here.
		_ = files.MoveFile(files.MoveFileParams{
			Ctx: ctx, Registry: registry, EventBus: eventbus.New(),
			OldFilePath: move[0], NewFilePath: move[1],
			BeforeOverwrite: func(p string) func() {
				read := func() string {
					rc, err := fsys.Open(ctx, p)
					if err != nil {
						t.Fatalf("open %s in the hook: %v", p, err)
					}
					defer func() { _ = rc.Close() }()
					content, _ := io.ReadAll(rc)
					return string(content)
				}
				seen = append(seen, p+"="+read())
				return func() { seen = append(seen, "released "+p+"="+read()) }
			},
		})
	}
	if want := []string{"b.qslide=replaced", "released b.qslide=moved"}; !slices.Equal(seen, want) {
		t.Errorf("BeforeOverwrite saw %q, want %q", seen, want)
	}
}

func TestMoveFileCarriesDocumentMediaMarkerAcrossDevices(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	registry := vfs.NewRegistry()
	devices := map[string]*vfstest.MemVFS{
		"":    vfstest.NewMemVFS(vfs.FilesNamespace("")),
		"USB": vfstest.NewMemVFS(vfs.FilesNamespace("USB")),
	}
	for serial, fsys := range devices {
		if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace(serial)}, fsys); err != nil {
			t.Fatal(err)
		}
	}
	if err := devices[""].Write(ctx, "Talk_media/image.png", strings.NewReader("picture"), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	if err := photos.MarkDocumentMedia(ctx, devices[""], "Talk_media"); err != nil {
		t.Fatal(err)
	}
	if err := files.MoveFile(files.MoveFileParams{
		Ctx: ctx, Registry: registry, EventBus: eventbus.New(),
		OldFilePath: "Talk_media", NewFilePath: "archive/assets",
		NewDeviceSerial: "USB",
	}); err != nil {
		t.Fatal(err)
	}
	if !photos.IsDocumentMedia(ctx, devices["USB"], "archive/assets/image.png") {
		t.Fatal("moved media lost its document ownership marker")
	}
}

// statPath calls GET /api/v1/files/stat and returns the decoded JSON body.
func statPath(t *testing.T, engine *gin.Engine, filePath string) (map[string]any, int) {
	t.Helper()
	url := fmt.Sprintf("/api/v1/files/stat?filePath=%s", filePath)
	w := doRequest(engine, http.MethodGet, url, nil, "")
	if w.Code == http.StatusOK {
		var result map[string]any
		if err := json.Unmarshal(w.Body.Bytes(), &result); err != nil {
			t.Fatalf("failed to decode stat response: %v", err)
		}
		return result, w.Code
	}
	return nil, w.Code
}

func TestStatFile(t *testing.T) {
	t.Parallel()
	tests := []struct {
		name     string
		path     string
		dir      bool
		fileType string
		content  []byte
	}{
		{name: "qdoc", path: "note.qdoc", fileType: "qdoc", content: []byte("{}")},
		{name: "qsheet", path: "budget.qsheet", fileType: "qsheet", content: []byte("{}")},
		{name: "image", path: "photo.jpg", fileType: "image", content: []byte("\xFF\xD8")},
		{name: "video", path: "clip.mp4", fileType: "video", content: []byte("ftyp")},
		{name: "plain directory", path: "photos", dir: true, fileType: "folder"},
		{name: "folder named like qdoc", path: "things.qdoc", dir: true, fileType: "folder"},
		{name: "folder named like qsheet", path: "data.qsheet", dir: true, fileType: "folder"},
		{name: "folder named like image", path: "photo.jpg", dir: true, fileType: "folder"},
		{name: "folder named like video", path: "clip.mp4", dir: true, fileType: "folder"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			engine, filesDir := newTestEngine(t)
			target := filepath.Join(filesDir, tt.path)
			var err error
			if tt.dir {
				err = os.Mkdir(target, 0755)
			} else {
				err = os.WriteFile(target, tt.content, 0644)
			}
			if err != nil {
				t.Fatal(err)
			}
			body, code := statPath(t, engine, tt.path)
			if code != http.StatusOK {
				t.Fatalf("expected 200, got %d", code)
			}
			if isDir, _ := body["isDir"].(bool); isDir != tt.dir {
				t.Errorf("isDir = %v, want %v", isDir, tt.dir)
			}
			if ft, _ := body["fileType"].(string); ft != tt.fileType {
				t.Errorf("fileType = %q, want %q", ft, tt.fileType)
			}
		})
	}
}

// --- stat endpoint: nested paths ---

func TestStatFile_NestedFile(t *testing.T) {
	t.Parallel()
	engine, filesDir := newTestEngine(t)
	sub := filepath.Join(filesDir, "docs")
	if err := os.Mkdir(sub, 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(sub, "report.qdoc"), []byte("{}"), 0644); err != nil {
		t.Fatal(err)
	}

	body, code := statPath(t, engine, "docs/report.qdoc")
	if code != http.StatusOK {
		t.Fatalf("expected 200, got %d", code)
	}
	if isDir, _ := body["isDir"].(bool); isDir {
		t.Error("expected isDir=false for a nested qdoc file")
	}
	if ft, _ := body["fileType"].(string); ft != "qdoc" {
		t.Errorf("expected fileType %q, got %q", "qdoc", ft)
	}
}

func TestStatFile_NestedFolderNamedLikeFile(t *testing.T) {
	t.Parallel()
	engine, filesDir := newTestEngine(t)
	sub := filepath.Join(filesDir, "projects")
	if err := os.Mkdir(sub, 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(filepath.Join(sub, "archive.zip"), 0755); err != nil {
		t.Fatal(err)
	}

	body, code := statPath(t, engine, "projects/archive.zip")
	if code != http.StatusOK {
		t.Fatalf("expected 200, got %d", code)
	}
	if isDir, _ := body["isDir"].(bool); !isDir {
		t.Error("expected isDir=true: nested folder named archive.zip must not be treated as an archive file")
	}
	if ft, _ := body["fileType"].(string); ft != "folder" {
		t.Errorf("expected fileType %q, got %q", "folder", ft)
	}
}

// --- stat endpoint: not found ---

func TestStatFile_NotFound(t *testing.T) {
	t.Parallel()
	engine, _ := newTestEngine(t)

	_, code := statPath(t, engine, "nonexistent.qdoc")
	if code != http.StatusNotFound {
		t.Errorf("expected 404 for missing path, got %d", code)
	}
}

// newStorageVFSTestEngine mirrors newTestEngine but also registers the "files"
// namespace backed by StorageServiceVFS, the way the server does in production. Without a registry the handlers take their legacy
// non-VFS fallback, so an endpoint test would never exercise the code that
// actually runs on a device.
//
// This is deliberately not newVFSTestEngine, which
// registers a LocalVFS for the same namespace — that one cannot reproduce
// anything specific to the StorageService-backed implementation.
func newStorageVFSTestEngine(t *testing.T) (*gin.Engine, string) {
	t.Helper()
	deps, filesDir := newStorageVFSDeps(t)
	return newEngineForDeps(deps), filesDir
}

// newStorageVFSDeps builds the dependency graph behind newStorageVFSTestEngine.
// It is split out so a test that has to reach into deps — at the upload session
// store, for instance (#1629) — gets the same wiring instead of a second copy
// of it that drifts.
func newStorageVFSDeps(t *testing.T) (files.Deps, string) {
	t.Helper()
	store := testkit.NewTempStorage(t)
	deps := files.Deps{
		EventBus:       eventbus.New(),
		Storage:        store.Service,
		UploadSessions: newTestSessionStore(store.MountPoint),
		VFSRegistry:    store.Registry,
	}
	return deps, store.FilesPath
}

// newTestSessionStore stages chunked uploads under the test's own mount point.
// The production default sits in the real data directory, which a test must
// never write to.
func newTestSessionStore(mountPoint string) *files.SessionStore {
	return files.NewSessionStore(files.NewSessionStoreParams{
		StagingDir: filepath.Join(mountPoint, "quark", "data", "tmp", "upload-sessions"),
	})
}

// newEngineForDeps registers the files routes against a given dependency graph.
func newEngineForDeps(deps files.Deps) *gin.Engine {
	return testkit.NewTestEngine(
		testkit.WithSystemPrincipal(),
		testkit.WithRouter(files.NewRouter(deps)),
	)
}

func writeFixture(t *testing.T, filesDir, rel string) {
	t.Helper()
	full := filepath.Join(filesDir, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0755); err != nil {
		t.Fatalf("mkdir %s: %v", filepath.Dir(full), err)
	}
	if err := os.WriteFile(full, []byte("fixture "+rel), 0644); err != nil {
		t.Fatalf("write %s: %v", full, err)
	}
}

type fileEntry struct {
	Name    string `json:"name"`
	DirPath string `json:"dirPath"`
	IsDir   bool   `json:"isDir"`
}

// decodeFilePaths pulls the returned files' DirPath values — the API-relative
// path a client would use directly — out of the response. Directories are
// dropped; these listings are about which files are reachable.
func decodeFilePaths(t *testing.T, body []byte) []string {
	t.Helper()
	var entries []fileEntry
	if err := json.Unmarshal(body, &entries); err != nil {
		t.Fatalf("decode response: %v\nbody: %s", err, body)
	}
	out := make([]string, 0, len(entries))
	for _, e := range entries {
		if e.IsDir {
			continue
		}
		out = append(out, e.DirPath)
	}
	return out
}

// The reported symptom: the Docs page was empty on load because every existing
// .qdoc lived in a subfolder, and /files/by-type only ever saw the storage
// root (#1605).
func TestListFilesByType_FindsNestedDocs(t *testing.T) {
	t.Parallel()
	engine, filesDir := newStorageVFSTestEngine(t)

	writeFixture(t, filesDir, "root.qdoc")
	writeFixture(t, filesDir, "sub/deep.qdoc")
	writeFixture(t, filesDir, "sub/nested/deeper.qdoc")
	writeFixture(t, filesDir, "sub/ignored.txt")

	w := doRequest(engine, http.MethodGet, "/api/v1/files/by-type?fileType=qdoc", nil, "")
	if w.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", w.Code, w.Body.String())
	}

	got := decodeFilePaths(t, w.Body.Bytes())
	for _, want := range []string{"root.qdoc", "sub/deep.qdoc", "sub/nested/deeper.qdoc"} {
		if !slices.Contains(got, want) {
			t.Errorf("expected %q in the by-type listing, got %v", want, got)
		}
	}
	if slices.Contains(got, "sub/ignored.txt") {
		t.Errorf("by-type returned a file of the wrong type: %v", got)
	}
	if len(got) != 3 {
		t.Errorf("expected exactly 3 docs, got %d: %v", len(got), got)
	}
}

// Recent files reads the same recursive listing.
func TestListRecentFiles_FindsNestedFiles(t *testing.T) {
	t.Parallel()
	engine, filesDir := newStorageVFSTestEngine(t)

	writeFixture(t, filesDir, "root.txt")
	writeFixture(t, filesDir, "sub/nested/deep.txt")

	w := doRequest(engine, http.MethodGet, "/api/v1/files/recent", nil, "")
	if w.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", w.Code, w.Body.String())
	}

	got := decodeFilePaths(t, w.Body.Bytes())
	if !slices.Contains(got, "sub/nested/deep.txt") {
		t.Errorf("recent files missed the nested file, got %v", got)
	}
}

// Ordinary browsing must stay one level deep — list_files passes
// Recursive:false, and a recursive listing there would flood the browser.
func TestListFiles_StaysAtOneLevel(t *testing.T) {
	t.Parallel()
	engine, filesDir := newStorageVFSTestEngine(t)

	writeFixture(t, filesDir, "root.txt")
	writeFixture(t, filesDir, "sub/deep.txt")

	w := doRequest(engine, http.MethodGet, "/api/v1/files", nil, "")
	if w.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", w.Code, w.Body.String())
	}

	got := decodeFilePaths(t, w.Body.Bytes())
	if slices.Contains(got, "sub/deep.txt") {
		t.Errorf("plain listing should not descend into subfolders, got %v", got)
	}
}
