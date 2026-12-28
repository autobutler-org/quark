package files_test

import (
	"bytes"
	"encoding/json"
	"fmt"
	"image"
	"image/jpeg"
	"io"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"

	"github.com/gin-gonic/gin"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// A resumable upload may carry the SHA-256 its client computed. The Quark
// checks the staged bytes against it before the file lands, so phone backup
// can call a photo safe only when the Quark holds an identical copy (#4160).

const checksumMismatchMessage = "The uploaded file did not match its checksum."

type checksumResponse struct {
	Complete bool   `json:"complete"`
	Path     string `json:"path"`
	SHA256   string `json:"sha256"`
	Error    string `json:"error"`
}

func decodeChecksum(t *testing.T, w *httptest.ResponseRecorder) checksumResponse {
	t.Helper()
	var decoded checksumResponse
	if err := json.Unmarshal(w.Body.Bytes(), &decoded); err != nil {
		t.Fatalf("decode response: %v\nbody: %s", err, w.Body.String())
	}
	return decoded
}

func TestUploadWithAMatchingChecksumCompletesAndReturnsIt(t *testing.T) {
	t.Parallel()

	engine, filesDir, _ := newUploadSessionEngine(t)
	content := randomContent(t, 3*uploadChunkSize+17)
	want := sha256Hex(content)

	opened := openSession(t, engine, map[string]any{
		"rootDir": "photos", "fileName": "IMG_0001.jpg", "totalSize": len(content), "sha256": want,
	})
	if opened.Code != http.StatusOK {
		t.Fatalf("open session returned %d: %s", opened.Code, opened.Body.String())
	}
	sessionID := decodeSession(t, opened).SessionID

	final := decodeChecksum(t, uploadInChunks(t, engine, sessionID, content, uploadChunkSize))
	if !final.Complete {
		t.Fatalf("the last chunk did not complete the upload: %+v", final)
	}
	if final.SHA256 != want {
		t.Errorf("completed upload reports sha256 %q, want %q", final.SHA256, want)
	}
	uploaded := filepath.Join(filesDir, "photos", "IMG_0001.jpg")
	if got := sha256File(t, uploaded); got != want {
		t.Errorf("uploaded file hashes to %s, want %s", got, want)
	}
}

func TestUploadWithAMismatchedChecksumIsRefusedAndLeavesNoFile(t *testing.T) {
	t.Parallel()

	engine, filesDir, store := newUploadSessionEngine(t)
	content := randomContent(t, 2*uploadChunkSize+5)
	wrong := sha256Hex([]byte("some other photo"))

	opened := openSession(t, engine, map[string]any{
		"rootDir": "photos", "fileName": "IMG_0002.jpg", "totalSize": len(content), "sha256": wrong,
	})
	if opened.Code != http.StatusOK {
		t.Fatalf("open session returned %d: %s", opened.Code, opened.Body.String())
	}
	sessionID := decodeSession(t, opened).SessionID

	var last *httptest.ResponseRecorder
	for start := 0; start < len(content); start += uploadChunkSize {
		end := min(start+uploadChunkSize, len(content))
		last = putSlice(t, engine, sessionID, content, start, end)
	}
	if last.Code != http.StatusUnprocessableEntity {
		t.Fatalf("mismatched upload returned %d, want %d: %s",
			last.Code, http.StatusUnprocessableEntity, last.Body.String())
	}
	if got := decodeChecksum(t, last).Error; got != checksumMismatchMessage {
		t.Errorf("mismatch error is %q, want %q", got, checksumMismatchMessage)
	}

	if _, err := os.Stat(filepath.Join(filesDir, "photos", "IMG_0002.jpg")); !os.IsNotExist(err) {
		t.Errorf("a mismatched upload left a file behind (stat error: %v)", err)
	}
	if w := getSession(t, engine, sessionID); w.Code != http.StatusNotFound {
		t.Errorf("mismatched session returned %d, want %d", w.Code, http.StatusNotFound)
	}
	if staged := stagedFileCount(t, store.StagingDir()); staged != 0 {
		t.Errorf("a mismatched upload left %d staged file(s)", staged)
	}
}

func TestMismatchedOverwriteKeepsTheFileItWouldHaveReplaced(t *testing.T) {
	t.Parallel()

	engine, filesDir, _ := newUploadSessionEngine(t)
	original := randomContent(t, uploadChunkSize)
	firstID := openSessionOK(t, engine, "photos", "IMG_0003.jpg", len(original))
	uploadInChunks(t, engine, firstID, original, uploadChunkSize)

	replacement := []byte(strings.Repeat("replacement", 100))
	opened := openSession(t, engine, map[string]any{
		"rootDir": "photos", "fileName": "IMG_0003.jpg", "totalSize": len(replacement),
		"overwrite": true, "sha256": sha256Hex([]byte("not the replacement")),
	})
	if opened.Code != http.StatusOK {
		t.Fatalf("open session returned %d: %s", opened.Code, opened.Body.String())
	}
	sessionID := decodeSession(t, opened).SessionID
	if w := putSlice(t, engine, sessionID, replacement, 0, len(replacement)); w.Code != http.StatusUnprocessableEntity {
		t.Fatalf("mismatched overwrite returned %d, want %d: %s",
			w.Code, http.StatusUnprocessableEntity, w.Body.String())
	}

	kept := filepath.Join(filesDir, "photos", "IMG_0003.jpg")
	if got, want := sha256File(t, kept), sha256Hex(original); got != want {
		t.Errorf("the file a mismatched overwrite targeted hashes to %s, want the original %s", got, want)
	}
}

func TestOpenUploadSessionRejectsAMalformedChecksum(t *testing.T) {
	t.Parallel()

	engine, _, _ := newUploadSessionEngine(t)
	valid := sha256Hex([]byte("photo"))

	cases := map[string]string{
		"uppercase hex": strings.ToUpper(valid),
		"too short":     valid[:63],
		"too long":      valid + "0",
		"not hex":       strings.Repeat("z", 64),
		"prefixed":      "sha256:" + valid[:57],
	}
	for name, checksum := range cases {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			w := openSession(t, engine, map[string]any{
				"rootDir": "photos", "fileName": "IMG_0004.jpg", "totalSize": 10, "sha256": checksum,
			})
			if w.Code != http.StatusBadRequest {
				t.Errorf("checksum %q returned %d, want %d: %s", checksum, w.Code, http.StatusBadRequest, w.Body.String())
			}
		})
	}
}

func TestUploadWithoutAChecksumReportsNone(t *testing.T) {
	t.Parallel()

	engine, _, _ := newUploadSessionEngine(t)
	content := randomContent(t, uploadChunkSize+1)
	sessionID := openSessionOK(t, engine, "photos", "IMG_0005.jpg", len(content))
	last := uploadInChunks(t, engine, sessionID, content, uploadChunkSize)

	var raw map[string]any
	if err := json.Unmarshal(last.Body.Bytes(), &raw); err != nil {
		t.Fatalf("decode response: %v", err)
	}
	if _, present := raw["sha256"]; present {
		t.Errorf("an upload opened without a checksum reports one: %s", last.Body.String())
	}
}

func TestAResumedUploadStillVerifiesItsChecksum(t *testing.T) {
	t.Parallel()

	engine, filesDir, _ := newUploadSessionEngine(t)
	content := randomContent(t, 4*uploadChunkSize)
	want := sha256Hex(content)

	opened := openSession(t, engine, map[string]any{
		"rootDir": "photos", "fileName": "IMG_0006.jpg", "totalSize": len(content), "sha256": want,
	})
	if opened.Code != http.StatusOK {
		t.Fatalf("open session returned %d: %s", opened.Code, opened.Body.String())
	}
	sessionID := decodeSession(t, opened).SessionID

	if w := putSlice(t, engine, sessionID, content, 0, uploadChunkSize); w.Code != http.StatusOK {
		t.Fatalf("first chunk returned %d: %s", w.Code, w.Body.String())
	}
	resumeAt := int(decodeSession(t, getSession(t, engine, sessionID)).Offset)
	if resumeAt != uploadChunkSize {
		t.Fatalf("session reports offset %d, want %d", resumeAt, uploadChunkSize)
	}

	tampered := append([]byte(nil), content...)
	tampered[len(tampered)-1] ^= 0xff
	var last *httptest.ResponseRecorder
	for start := resumeAt; start < len(tampered); start += uploadChunkSize {
		last = putSlice(t, engine, sessionID, tampered, start, min(start+uploadChunkSize, len(tampered)))
	}
	if last.Code != http.StatusUnprocessableEntity {
		t.Fatalf("a resumed upload with a changed byte returned %d, want %d: %s",
			last.Code, http.StatusUnprocessableEntity, last.Body.String())
	}
	if _, err := os.Stat(filepath.Join(filesDir, "photos", "IMG_0006.jpg")); !os.IsNotExist(err) {
		t.Errorf("a resumed upload that failed its checksum left a file behind (stat error: %v)", err)
	}
}

// The collision rules for uploads from several phones (#4212), through the
// HTTP layer: a retry of an identical upload answers existing on the session
// and multipart paths, and a group lands under one number.

type collisionSessionResponse struct {
	SessionID string `json:"sessionId"`
	Complete  bool   `json:"complete"`
	Path      string `json:"path"`
	Existing  bool   `json:"existing"`
}

func decodeCollision(t *testing.T, w *httptest.ResponseRecorder) collisionSessionResponse {
	t.Helper()
	var decoded collisionSessionResponse
	if err := json.Unmarshal(w.Body.Bytes(), &decoded); err != nil {
		t.Fatalf("decode: %v: %s", err, w.Body.String())
	}
	return decoded
}

func TestSessionRetryOfAnIdenticalUploadAnswersExisting(t *testing.T) {
	t.Parallel()

	engine, filesDir, _ := newUploadSessionEngine(t)
	content := randomContent(t, 2048)
	request := map[string]any{
		"rootDir": "backup", "fileName": "IMG_0001.HEIC", "totalSize": len(content),
		"keepBoth": true, "sha256": sha256Hex(content),
	}

	w := openSession(t, engine, request)
	if w.Code != http.StatusOK {
		t.Fatalf("open = %d: %s", w.Code, w.Body.String())
	}
	opened := decodeCollision(t, w)
	if opened.Existing || opened.SessionID == "" {
		t.Fatalf("first open = %+v, want a session", opened)
	}
	if last := uploadInChunks(t, engine, opened.SessionID, content, 1024); decodeCollision(t, last).Path != "backup/IMG_0001.HEIC" {
		t.Fatalf("first upload: %s", last.Body.String())
	}

	w = openSession(t, engine, request)
	again := decodeCollision(t, w)
	if w.Code != http.StatusOK || !again.Existing || again.SessionID != "" || again.Path != "backup/IMG_0001.HEIC" {
		t.Errorf("retry = %d %s, want 200 existing at backup/IMG_0001.HEIC", w.Code, w.Body.String())
	}
	entries, err := os.ReadDir(filepath.Join(filesDir, "backup"))
	if err != nil || len(entries) != 1 {
		t.Errorf("backup holds %d entries (%v), want one", len(entries), err)
	}
}

// Without the hash up front, the commit finds the same bytes and answers
// existing, writing nothing.
func TestSessionCommitOfIdenticalBytesAnswersExisting(t *testing.T) {
	t.Parallel()

	engine, filesDir, _ := newUploadSessionEngine(t)
	content := randomContent(t, 1024)
	if err := os.WriteFile(filepath.Join(filesDir, "IMG_0001.HEIC"), content, 0o644); err != nil {
		t.Fatal(err)
	}
	w := openSession(t, engine, map[string]any{"fileName": "IMG_0001.HEIC", "totalSize": len(content), "keepBoth": true})
	opened := decodeCollision(t, w)
	last := uploadInChunks(t, engine, opened.SessionID, content, 512)
	done := decodeCollision(t, last)
	if !done.Complete || !done.Existing || done.Path != "IMG_0001.HEIC" {
		t.Errorf("commit = %s, want complete and existing", last.Body.String())
	}
	if _, err := os.Stat(filepath.Join(filesDir, "IMG_0001_(1).HEIC")); err == nil {
		t.Error("a copy was written")
	}
}

func TestSessionGroupLandsUnderOneNumber(t *testing.T) {
	t.Parallel()

	engine, filesDir, _ := newUploadSessionEngine(t)
	if err := os.WriteFile(filepath.Join(filesDir, "IMG_0001.mov"), []byte("older video"), 0o644); err != nil {
		t.Fatal(err)
	}
	group := []string{"IMG_0001.HEIC", "IMG_0001.MOV"}
	landed := map[string]string{}
	for _, name := range group {
		w := openSession(t, engine, map[string]any{
			"fileName": name, "totalSize": 4, "keepBoth": true,
			"group": "asset-1", "groupNames": group,
		})
		if w.Code != http.StatusOK {
			t.Fatalf("open %s = %d: %s", name, w.Code, w.Body.String())
		}
		id := decodeCollision(t, w).SessionID
		last := uploadInChunks(t, engine, id, []byte(name[len(name)-4:]), 4)
		landed[name] = decodeCollision(t, last).Path
	}
	if landed["IMG_0001.HEIC"] != "IMG_0001_(1).HEIC" || landed["IMG_0001.MOV"] != "IMG_0001_(1).MOV" {
		t.Errorf("landed = %v, want both as _(1)", landed)
	}
}

func TestSessionRefusesAnOversizedGroup(t *testing.T) {
	t.Parallel()

	engine, _, _ := newUploadSessionEngine(t)
	names := make([]string, 17)
	for i := range names {
		names[i] = "f" + string(rune('a'+i))
	}
	w := openSession(t, engine, map[string]any{
		"fileName": "fa", "totalSize": 1, "keepBoth": true, "group": "g", "groupNames": names,
	})
	if w.Code != http.StatusBadRequest {
		t.Errorf("open = %d, want 400: %s", w.Code, w.Body.String())
	}
}

// The multipart path: an identical part is listed under existing and leaves
// no copy, and the parts in groupNames share a number.
func TestMultipartUploadFollowsTheCollisionRules(t *testing.T) {
	t.Parallel()

	engine, filesDir := newStorageVFSTestEngine(t)
	dir := filepath.Join(filesDir, "photos")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	for name, content := range map[string]string{"same.jpg": "same", "IMG_0001.heic": "older"} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}

	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	for _, part := range [][2]string{{"same.jpg", "same"}, {"IMG_0001.HEIC", "still"}, {"IMG_0001.MOV", "video"}} {
		fw, err := mw.CreateFormFile("files", part[0])
		if err != nil {
			t.Fatal(err)
		}
		if _, err := fw.Write([]byte(part[1])); err != nil {
			t.Fatal(err)
		}
	}
	if err := mw.Close(); err != nil {
		t.Fatal(err)
	}
	query := url.Values{"keepBoth": {"true"}, "groupNames": {"IMG_0001.HEIC", "IMG_0001.MOV"}}
	w := doRequest(engine, http.MethodPost, "/api/v1/files/upload/photos?"+query.Encode(), &buf, mw.FormDataContentType())
	if w.Code != http.StatusOK {
		t.Fatalf("upload = %d: %s", w.Code, w.Body.String())
	}
	var got struct {
		Paths    []string `json:"paths"`
		Existing []string `json:"existing"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	if want := []string{"photos/same.jpg", "photos/IMG_0001_(1).HEIC", "photos/IMG_0001_(1).MOV"}; !slices.Equal(got.Paths, want) {
		t.Errorf("paths = %v, want %v", got.Paths, want)
	}
	if !slices.Equal(got.Existing, []string{"photos/same.jpg"}) {
		t.Errorf("existing = %v, want [photos/same.jpg]", got.Existing)
	}
	entries, err := os.ReadDir(dir)
	if err != nil || len(entries) != 4 {
		t.Errorf("photos holds %d entries (%v), want 4", len(entries), err)
	}
}

// One collision rule on every upload path (#2016). A name that is taken is a
// 409 on the internal drive or a USB one, in one multipart request or in
// chunks, and it is never silently renamed. The client
// answers the 409 by asking again with keepBoth (the server picks a free name)
// or overwrite (the upload replaces the file).
func TestUploadNameConflict(t *testing.T) {
	t.Parallel()

	cases := []struct {
		name  string
		query string
		code  int
		// want maps a name in notes/ to the content it must hold afterwards;
		// "" means the name must not exist.
		want map[string]string
	}{
		{
			name: "no choice is a conflict",
			code: http.StatusConflict,
			want: map[string]string{"clash.txt": "original", "clash_(1).txt": ""},
		},
		{
			name:  "keep both lands under a free name",
			query: "?keepBoth=true",
			code:  http.StatusOK,
			want:  map[string]string{"clash.txt": "original", "clash_(1).txt": "second"},
		},
		{
			name:  "overwrite replaces",
			query: "?overwrite=true",
			code:  http.StatusOK,
			want:  map[string]string{"clash.txt": "second", "clash_(1).txt": ""},
		},
		{
			name:  "both choices at once is refused",
			query: "?keepBoth=true&overwrite=true",
			code:  http.StatusBadRequest,
			want:  map[string]string{"clash.txt": "original", "clash_(1).txt": ""},
		},
	}

	for _, eng := range uploadTargets {
		for _, tc := range cases {
			t.Run(eng.name+"/"+tc.name, func(t *testing.T) {
				t.Parallel()
				e, filesDir := eng.engine(t)
				if w := uploadFile(t, e, eng.on("/api/v1/files/upload/notes"), "clash.txt", "original"); w.Code != http.StatusOK {
					t.Fatalf("first upload returned %d: %s", w.Code, w.Body.String())
				}
				w := uploadFile(t, e, eng.on("/api/v1/files/upload/notes"+tc.query), "clash.txt", "second")
				if w.Code != tc.code {
					t.Fatalf("second upload returned %d, want %d: %s", w.Code, tc.code, w.Body.String())
				}
				assertContents(t, filepath.Join(filesDir, "notes"), tc.want)
			})
		}
	}
}

// An upload answers with where each file landed, keepBoth's rename included,
// so a client can act on the file it just sent (#2240).
func TestUploadReportsLandedPaths(t *testing.T) {
	t.Parallel()

	for _, eng := range uploadTargets {
		t.Run(eng.name, func(t *testing.T) {
			t.Parallel()
			e, _ := eng.engine(t)
			for i, want := range []string{"notes/clash.txt", "notes/clash_(1).txt"} {
				w := uploadFile(t, e, eng.on("/api/v1/files/upload/notes?keepBoth=true"), "clash.txt", fmt.Sprint("copy ", i))
				if w.Code != http.StatusOK {
					t.Fatalf("upload returned %d: %s", w.Code, w.Body.String())
				}
				var got struct {
					Paths []string `json:"paths"`
				}
				if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
					t.Fatalf("decode upload response: %v\nbody: %s", err, w.Body.String())
				}
				if len(got.Paths) != 1 || got.Paths[0] != want {
					t.Fatalf("paths = %v, want [%s]", got.Paths, want)
				}
			}
		})
	}
}

// The chunked path answers the clash when the session is opened, before a
// byte is staged, so a client never sends gigabytes only to be told the name
// is taken.
func TestUploadSessionNameConflict(t *testing.T) {
	t.Parallel()

	for _, eng := range uploadTargets {
		t.Run(eng.name+"/opening on a taken name is a conflict", func(t *testing.T) {
			t.Parallel()
			e, filesDir := eng.engine(t)
			if w := uploadFile(t, e, eng.on("/api/v1/files/upload/notes"), "clash.bin", "original"); w.Code != http.StatusOK {
				t.Fatalf("first upload returned %d: %s", w.Code, w.Body.String())
			}
			w := openSession(t, e, eng.session(map[string]any{"rootDir": "notes", "fileName": "clash.bin", "totalSize": 4}))
			if w.Code != http.StatusConflict {
				t.Fatalf("open session returned %d, want %d: %s", w.Code, http.StatusConflict, w.Body.String())
			}
			assertContents(t, filepath.Join(filesDir, "notes"), map[string]string{"clash.bin": "original"})
		})
		t.Run(eng.name+"/keep both commits under a free name", func(t *testing.T) {
			t.Parallel()
			e, filesDir := eng.engine(t)
			if w := uploadFile(t, e, eng.on("/api/v1/files/upload/notes"), "clash.bin", "original"); w.Code != http.StatusOK {
				t.Fatalf("first upload returned %d: %s", w.Code, w.Body.String())
			}
			w := openSession(t, e, eng.session(map[string]any{
				"rootDir": "notes", "fileName": "clash.bin", "totalSize": 4, "keepBoth": true,
			}))
			if w.Code != http.StatusOK {
				t.Fatalf("open session returned %d: %s", w.Code, w.Body.String())
			}
			done := putChunk(t, e, decodeSession(t, w).SessionID, 0, 3, 4, []byte("abcd"))
			if done.Code != http.StatusOK {
				t.Fatalf("chunk returned %d: %s", done.Code, done.Body.String())
			}
			if got := decodeSession(t, done).Path; got != "notes/clash_(1).bin" {
				t.Errorf("upload reports path %q, want %q", got, "notes/clash_(1).bin")
			}
			assertContents(t, filepath.Join(filesDir, "notes"), map[string]string{
				"clash.bin": "original", "clash_(1).bin": "abcd",
			})
		})
		t.Run(eng.name+"/both choices at once is refused", func(t *testing.T) {
			t.Parallel()
			e, _ := eng.engine(t)
			w := openSession(t, e, eng.session(map[string]any{
				"fileName": "x.bin", "totalSize": 4, "keepBoth": true, "overwrite": true,
			}))
			if w.Code != http.StatusBadRequest {
				t.Fatalf("open session returned %d, want %d: %s", w.Code, http.StatusBadRequest, w.Body.String())
			}
		})
	}
}

// assertContents checks each name in dir against the content it must hold; ""
// means the name must be absent.
func assertContents(t *testing.T, dir string, want map[string]string) {
	t.Helper()
	for name, content := range want {
		got, err := os.ReadFile(filepath.Join(dir, name))
		switch {
		case content == "" && err == nil:
			t.Errorf("%s exists; nothing should have been written there", name)
		case content == "":
		case err != nil:
			t.Errorf("read %s: %v", name, err)
		case string(got) != content:
			t.Errorf("%s holds %q, want %q", name, got, content)
		}
	}
}

// testUsbSerial names the USB drive the device-scoped upload tests write to.
const testUsbSerial = "USB1"

// deviceUploadHarness is an internal drive and a USB drive, each with its own
// files namespace the way production registers them (#2639), so an upload with
// ?serial= can be checked to land on the device it names and nowhere else.
type deviceUploadHarness struct {
	engine      *gin.Engine
	internalDir string
	usbDir      string
	events      <-chan eventbus.Event
}

// newDeviceUploadDeps builds the dependency graph behind the harness, for a
// test that has to add to it. It returns the internal and USB files
// directories.
func newDeviceUploadDeps(t *testing.T) (files.Deps, string, string) {
	t.Helper()
	mountPoint := t.TempDir()
	usbMount := t.TempDir()
	internalDir := filepath.Join(mountPoint, "quark", "data", "files")
	usbDir := filepath.Join(usbMount, "quark", "data", "files")
	for _, dir := range []string{internalDir, usbDir} {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	svc := storageutil.NewStorageService(&fakeDetector{
		mountPoint: mountPoint,
		extra: []storageutil.Device{{
			Name: "USB", MountPoint: usbMount, UsbInfo: fakeUsb{serial: testUsbSerial},
		}},
	})
	deps := files.Deps{
		EventBus:       eventbus.New(),
		Storage:        svc,
		UploadSessions: newTestSessionStore(mountPoint),
		VFSRegistry:    newFilesRegistry(t, svc),
	}
	return deps, internalDir, usbDir
}

// newFilesRegistry registers a files namespace for every managed device of
// svc, the way the server does in production.
func newFilesRegistry(t *testing.T, svc *storageutil.StorageService) vfs.Registry {
	t.Helper()
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, vfs.NewStorageServiceVFS(svc, vfs.FilesNamespace(""))); err != nil {
		t.Fatal(err)
	}
	if _, err := vfs.SyncDeviceNamespaces(vfs.SyncDeviceNamespacesParams{Registry: registry, Storage: svc}); err != nil {
		t.Fatal(err)
	}
	return registry
}

func newDeviceUploadHarness(t *testing.T) deviceUploadHarness {
	t.Helper()
	deps, internalDir, usbDir := newDeviceUploadDeps(t)
	events, unsubscribe := deps.EventBus.Subscribe(t.Name())
	t.Cleanup(unsubscribe)
	return deviceUploadHarness{engine: newEngineForDeps(deps), internalDir: internalDir, usbDir: usbDir, events: events}
}

// uploadTarget is a device an upload test runs against: the engine, the files
// directory of the device the requests name, and its serial, empty for the
// internal drive.
type uploadTarget struct {
	name   string
	serial string
	engine func(t *testing.T) (*gin.Engine, string)
}

// uploadTargets are the internal drive and a USB drive, which every upload
// path has to treat alike (#2643).
var uploadTargets = []uploadTarget{
	{name: "internal", engine: newStorageVFSTestEngine},
	{name: "device", serial: testUsbSerial, engine: func(t *testing.T) (*gin.Engine, string) {
		h := newDeviceUploadHarness(t)
		return h.engine, h.usbDir
	}},
}

// on adds the target's serial to an upload URL.
func (u uploadTarget) on(url string) string {
	if u.serial == "" {
		return url
	}
	sep := "?"
	if strings.Contains(url, "?") {
		sep = "&"
	}
	return url + sep + "serial=" + u.serial
}

// session adds the target's serial to a session request.
func (u uploadTarget) session(body map[string]any) map[string]any {
	if u.serial != "" {
		body["serial"] = u.serial
	}
	return body
}

// nextUpload returns the next upload event, failing if none was published.
func (h deviceUploadHarness) nextUpload(t *testing.T) eventbus.Event {
	t.Helper()
	for {
		select {
		case e := <-h.events:
			if e.Kind == eventbus.EventUpload {
				return e
			}
		default:
			t.Fatal("no upload event was published")
			return eventbus.Event{}
		}
	}
}

func assertContent(t *testing.T, path, want string) {
	t.Helper()
	got, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("expected a file at %s: %v", path, err)
	}
	if string(got) != want {
		t.Errorf("%s holds %q, want %q", path, got, want)
	}
}

func assertAbsent(t *testing.T, path string) {
	t.Helper()
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Errorf("%s exists (stat err %v); nothing should have been written there", path, err)
	}
}

// A multipart upload to a device serial lands in that device's namespace, and
// the event that announces it names the device (#2643).
func TestUploadToDeviceLandsOnTheDevice(t *testing.T) {
	t.Parallel()
	h := newDeviceUploadHarness(t)

	w := uploadFile(t, h.engine, "/api/v1/files/upload/docs?serial="+testUsbSerial, "a.txt", "on usb")
	if w.Code != http.StatusOK {
		t.Fatalf("upload returned %d: %s", w.Code, w.Body.String())
	}
	assertContent(t, filepath.Join(h.usbDir, "docs", "a.txt"), "on usb")
	assertAbsent(t, filepath.Join(h.internalDir, "docs", "a.txt"))
	if e := h.nextUpload(t); e.DeviceSerial != testUsbSerial {
		t.Errorf("upload event carries serial %q, want %q", e.DeviceSerial, testUsbSerial)
	}
}

// A serial with no namespace is not a device to upload to. The StorageService
// used to resolve an unknown serial to the internal drive, so an admin's
// upload to a drive that had just been unplugged landed somewhere else.
func TestUploadToUnknownDeviceIsNotFound(t *testing.T) {
	t.Parallel()
	h := newDeviceUploadHarness(t)

	w := uploadFile(t, h.engine, "/api/v1/files/upload?serial=GONE", "a.txt", "lost")
	if w.Code != http.StatusNotFound {
		t.Fatalf("upload returned %d, want 404: %s", w.Code, w.Body.String())
	}
	assertAbsent(t, filepath.Join(h.internalDir, "a.txt"))
}

// A device upload refuses a taken name and keeps both on request, the same
// as the internal drive (#2016).
func TestUploadToDeviceConflict(t *testing.T) {
	t.Parallel()
	h := newDeviceUploadHarness(t)
	base := "/api/v1/files/upload?serial=" + testUsbSerial

	if w := uploadFile(t, h.engine, base, "a.txt", "first"); w.Code != http.StatusOK {
		t.Fatalf("first upload returned %d: %s", w.Code, w.Body.String())
	}
	if w := uploadFile(t, h.engine, base, "a.txt", "second"); w.Code != http.StatusConflict {
		t.Fatalf("taken name returned %d, want 409: %s", w.Code, w.Body.String())
	}
	if w := uploadFile(t, h.engine, base+"&keepBoth=true", "a.txt", "both"); w.Code != http.StatusOK {
		t.Fatalf("keepBoth returned %d: %s", w.Code, w.Body.String())
	}
	if w := uploadFile(t, h.engine, base+"&overwrite=true", "a.txt", "replaced"); w.Code != http.StatusOK {
		t.Fatalf("overwrite returned %d: %s", w.Code, w.Body.String())
	}
	assertContent(t, filepath.Join(h.usbDir, "a.txt"), "replaced")
	assertContent(t, filepath.Join(h.usbDir, "a_(1).txt"), "both")
}

// A chunked upload to a device serial commits into that device's namespace.
func TestUploadSessionToDeviceLandsOnTheDevice(t *testing.T) {
	t.Parallel()
	h := newDeviceUploadHarness(t)
	content := []byte("chunked onto the usb drive")

	w := openSession(t, h.engine, map[string]any{
		"rootDir": "docs", "fileName": "big.bin", "totalSize": len(content), "serial": testUsbSerial,
	})
	if w.Code != http.StatusOK {
		t.Fatalf("open session returned %d: %s", w.Code, w.Body.String())
	}
	w = putSlice(t, h.engine, decodeSession(t, w).SessionID, content, 0, len(content))
	if w.Code != http.StatusOK {
		t.Fatalf("chunk returned %d: %s", w.Code, w.Body.String())
	}
	if got := decodeSession(t, w); !got.Complete || got.Path != "docs/big.bin" {
		t.Errorf("commit reported %+v, want complete at docs/big.bin", got)
	}
	assertContent(t, filepath.Join(h.usbDir, "docs", "big.bin"), string(content))
	assertAbsent(t, filepath.Join(h.internalDir, "docs", "big.bin"))
	if e := h.nextUpload(t); e.DeviceSerial != testUsbSerial {
		t.Errorf("upload event carries serial %q, want %q", e.DeviceSerial, testUsbSerial)
	}
}

// A session for a serial with no namespace has nowhere to land, so it is
// refused before a byte is sent.
func TestUploadSessionToUnknownDeviceIsNotFound(t *testing.T) {
	t.Parallel()
	h := newDeviceUploadHarness(t)

	w := openSession(t, h.engine, map[string]any{"fileName": "a.bin", "totalSize": 4, "serial": "GONE"})
	if w.Code != http.StatusNotFound {
		t.Fatalf("open session returned %d, want 404: %s", w.Code, w.Body.String())
	}
}

// A body cut off in the middle of a file is the client's fault, and says so;
// nothing is left under the file's name. The StorageService writer answered
// 400, and the VFS writer has to as well now that it takes every upload.
func TestUploadTruncatedBodyIsBadRequest(t *testing.T) {
	t.Parallel()
	h := newDeviceUploadHarness(t)

	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	fw, err := mw.CreateFormFile("files", "cut.txt")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := io.WriteString(fw, "the first half and the second half"); err != nil {
		t.Fatal(err)
	}
	// No closing boundary: the connection dropped partway through the file.
	body := buf.Bytes()[:buf.Len()-10]

	w := doRequest(h.engine, http.MethodPost, "/api/v1/files/upload?serial="+testUsbSerial, bytes.NewReader(body), mw.FormDataContentType())
	if w.Code != http.StatusBadRequest {
		t.Fatalf("truncated upload returned %d, want 400: %s", w.Code, w.Body.String())
	}
	assertAbsent(t, filepath.Join(h.usbDir, "cut.txt"))
}

// uploadFailure is the body of a batch upload that stopped partway: the
// error, and the files-relative path of every file that landed before it
// (#3533), so a client resends only the rest.
type uploadFailure struct {
	Error  string   `json:"error"`
	Landed []string `json:"landed"`
}

func decodeUploadFailure(t *testing.T, w *httptest.ResponseRecorder) uploadFailure {
	t.Helper()
	var got uploadFailure
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatalf("decode upload failure: %v\nbody: %s", err, w.Body.String())
	}
	if got.Error == "" {
		t.Errorf("failure body carries no error: %s", w.Body.String())
	}
	return got
}

// A name clash partway through a batch is a 409 that names the files before
// it, which landed, and not the clash or anything after it, which did not.
func TestUploadConflictReportsLandedFiles(t *testing.T) {
	t.Parallel()

	for _, eng := range uploadTargets {
		t.Run(eng.name, func(t *testing.T) {
			t.Parallel()
			e, filesDir := eng.engine(t)
			if w := uploadFile(t, e, eng.on("/api/v1/files/upload/notes"), "b.txt", "original"); w.Code != http.StatusOK {
				t.Fatalf("first upload returned %d: %s", w.Code, w.Body.String())
			}
			w := postUpload(t, e, eng.on("/api/v1/files/upload/notes"), func(t *testing.T, mw *multipart.Writer) {
				writeUploadPart(t, mw, "files", "a.txt", "a")
				writeUploadPart(t, mw, "files", "b.txt", "b")
				writeUploadPart(t, mw, "files", "c.txt", "c")
			})
			if w.Code != http.StatusConflict {
				t.Fatalf("batch returned %d, want 409: %s", w.Code, w.Body.String())
			}
			if got := decodeUploadFailure(t, w).Landed; !slices.Equal(got, []string{"notes/a.txt"}) {
				t.Fatalf("landed = %v, want [notes/a.txt]", got)
			}
			assertContents(t, filepath.Join(filesDir, "notes"), map[string]string{
				"a.txt": "a", "b.txt": "original", "c.txt": "",
			})
		})
	}
}

// A body cut off mid-file is a 400 that names the files that arrived whole.
func TestUploadCutBodyReportsLandedFiles(t *testing.T) {
	t.Parallel()

	for _, eng := range uploadTargets {
		t.Run(eng.name, func(t *testing.T) {
			t.Parallel()
			e, filesDir := eng.engine(t)
			var buf bytes.Buffer
			mw := multipart.NewWriter(&buf)
			writeUploadPart(t, mw, "files", "a.txt", "first file")
			writeUploadPart(t, mw, "files", "b.txt", "second file")
			writeUploadPart(t, mw, "files", "c.txt", "third file, cut off")
			if err := mw.Close(); err != nil {
				t.Fatal(err)
			}
			at := bytes.Index(buf.Bytes(), []byte("third file"))
			if at < 0 {
				t.Fatal("c.txt not found in the request body")
			}
			cut := io.LimitReader(&buf, int64(at+5))

			w := doRequest(e, http.MethodPost, eng.on("/api/v1/files/upload/notes"), cut, mw.FormDataContentType())
			if w.Code != http.StatusBadRequest {
				t.Fatalf("cut batch returned %d, want 400: %s", w.Code, w.Body.String())
			}
			if got := decodeUploadFailure(t, w).Landed; !slices.Equal(got, []string{"notes/a.txt", "notes/b.txt"}) {
				t.Fatalf("landed = %v, want [notes/a.txt notes/b.txt]", got)
			}
			assertContents(t, filepath.Join(filesDir, "notes"), map[string]string{
				"a.txt": "first file", "b.txt": "second file", "c.txt": "",
			})
		})
	}
}

// A batch that fails before anything lands still answers with an empty
// list, so a client reads one shape.
func TestUploadFailureBeforeAnyFileReportsNoneLanded(t *testing.T) {
	t.Parallel()

	e, _ := newStorageVFSTestEngine(t)
	if w := uploadFile(t, e, "/api/v1/files/upload/notes", "a.txt", "original"); w.Code != http.StatusOK {
		t.Fatalf("first upload returned %d: %s", w.Code, w.Body.String())
	}
	w := uploadFile(t, e, "/api/v1/files/upload/notes", "a.txt", "again")
	if w.Code != http.StatusConflict {
		t.Fatalf("upload returned %d, want 409: %s", w.Code, w.Body.String())
	}
	got := decodeUploadFailure(t, w)
	if got.Landed == nil || len(got.Landed) != 0 {
		t.Fatalf("landed = %#v, want []", got.Landed)
	}
}

// A directory smuggled into the multipart filename is dropped: the upload
// lands at the upload root under the filename's basename. Two layers enforce
// that — multipart.Part.FileName() already applies filepath.Base per RFC 7578
// §4.2, and the handler applies it again — so removing either one on its own
// does not change the behavior these tests assert.
//
// That silent flattening is what made "New Document" 404: the frontend sent
// "notes/meeting.qdoc" as the filename and then navigated to /docs/notes/
// meeting.qdoc, while the file was written to the root as meeting.qdoc
// (#1603). The fix is client-side — a "/" is now rejected in the New Document
// / New Spreadsheet dialog — so what these tests pin is the backend half of
// the invariant: for a flat name, the path the caller navigates to and the
// path the backend writes are the same string, and a name that is not flat
// never silently becomes one somewhere else.
func TestUploadStripsDirectoryFromFileName(t *testing.T) {
	t.Parallel()

	cases := []struct {
		name     string
		uploaded string
		want     string
		wantGone string
	}{
		{
			name:     "nested name flattens to its basename",
			uploaded: "notes/meeting.qdoc",
			want:     "meeting.qdoc",
			wantGone: "notes",
		},
		{
			name:     "traversal cannot escape the upload root",
			uploaded: "../../escape.qdoc",
			want:     "escape.qdoc",
		},
	}

	for _, tc := range cases {
		for _, target := range uploadTargets {
			t.Run(tc.name+" ("+target.name+")", func(t *testing.T) {
				t.Parallel()
				e, filesDir := target.engine(t)
				assertUploadLandsAt(t, e, target.on("/api/v1/files/upload"), filesDir, tc.uploaded, tc.want, tc.wantGone)
			})
		}
	}
}

// TestUploadIntoNestedRootDirKeepsTheDirectory is the other half: a directory
// passed as the upload path (not smuggled into the filename) is honored, and
// the file is reachable at rootDir/basename. This is the shape option (a) of
// #1603 would build on if creating docs in subfolders is ever wanted.
func TestUploadIntoNestedRootDirKeepsTheDirectory(t *testing.T) {
	t.Parallel()

	e, filesDir := newStorageVFSTestEngine(t)
	w := uploadFile(t, e, "/api/v1/files/upload/notes", "meeting.qdoc", "{}")
	if w.Code != http.StatusOK {
		t.Fatalf("upload returned %d: %s", w.Code, w.Body.String())
	}
	assertFileExists(t, filepath.Join(filesDir, "notes", "meeting.qdoc"))
}

func assertUploadLandsAt(
	t *testing.T,
	e *gin.Engine,
	url, filesDir, uploaded, want, wantGone string,
) {
	t.Helper()

	w := uploadFile(t, e, url, uploaded, "{}")
	if w.Code != http.StatusOK {
		t.Fatalf("upload of %q returned %d: %s", uploaded, w.Code, w.Body.String())
	}

	assertFileExists(t, filepath.Join(filesDir, want))

	if wantGone != "" {
		gone := filepath.Join(filesDir, wantGone)
		if _, err := os.Stat(gone); err == nil {
			t.Fatalf("upload of %q created %s; the directory should have been stripped", uploaded, gone)
		}
	}

	// Nothing may be written above the upload root.
	outside := filepath.Join(filepath.Dir(filesDir), want)
	if _, err := os.Stat(outside); err == nil {
		t.Fatalf("upload of %q escaped the upload root to %s", uploaded, outside)
	}
}

func assertFileExists(t *testing.T, path string) {
	t.Helper()
	if _, err := os.Stat(path); err != nil {
		t.Fatalf("expected a file at %s: %v", path, err)
	}
}

// The client uploads several files at once now, and a folder upload sends a
// whole directory's worth concurrently to the same nested rootDir. Each
// request calls MkdirAll on that directory before writing, so they race on
// creating it. os.MkdirAll tolerates the directory already existing, but that
// is the kind of thing worth holding still rather than assuming.
func TestConcurrentUploadsIntoTheSameNestedDir(t *testing.T) {
	t.Parallel()

	const workers = 8

	for _, tc := range uploadTargets {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			e, filesDir := tc.engine(t)

			var wg sync.WaitGroup
			codes := make([]int, workers)
			for i := range workers {
				wg.Add(1)
				go func() {
					defer wg.Done()
					name := fmt.Sprintf("file%d.txt", i)
					w := uploadFile(t, e, tc.on("/api/v1/files/upload/notes/2024"), name, name)
					codes[i] = w.Code
				}()
			}
			wg.Wait()

			for i, code := range codes {
				if code != http.StatusOK {
					t.Errorf("upload %d returned %d, want %d", i, code, http.StatusOK)
				}
			}

			// Every file is present, in the one directory they all created.
			for i := range workers {
				assertFileExists(t, filepath.Join(filesDir, "notes", "2024", fmt.Sprintf("file%d.txt", i)))
			}
		})
	}
}

// noFilesUploadMessage is the 400 a body that saves nothing must carry (#3618).
const noFilesUploadMessage = "no files in upload; send each file as a multipart part named files"

// A body that never sends a part named "files" used to answer 200 with an
// empty list: Swagger told clients to use "file", and every other name was
// skipped. Both upload routes now refuse it. A part named files still lands,
// including one whose content is empty — a new text file is zero bytes, and
// that is a file.
func TestUploadWithoutFilesPartIsBadRequest(t *testing.T) {
	t.Parallel()

	routes := []string{"/api/v1/files/upload", "/api/v1/files/upload/notes"}
	cases := []struct {
		name    string
		build   func(t *testing.T, mw *multipart.Writer)
		want    int
		landed  string
		content string
	}{
		{
			name: "part named file",
			build: func(t *testing.T, mw *multipart.Writer) {
				writeUploadPart(t, mw, "file", "note.txt", "lost")
			},
			want: http.StatusBadRequest,
		},
		{
			name:  "no parts",
			build: func(t *testing.T, mw *multipart.Writer) {},
			want:  http.StatusBadRequest,
		},
		{
			name: "files part",
			build: func(t *testing.T, mw *multipart.Writer) {
				writeUploadPart(t, mw, "files", "note.txt", "kept")
			},
			want:    http.StatusOK,
			landed:  "note.txt",
			content: "kept",
		},
		{
			name: "empty files part",
			build: func(t *testing.T, mw *multipart.Writer) {
				writeUploadPart(t, mw, "files", "empty.txt", "")
			},
			want:    http.StatusOK,
			landed:  "empty.txt",
			content: "",
		},
	}

	for _, target := range uploadTargets {
		for _, route := range routes {
			for _, tc := range cases {
				t.Run(tc.name+" "+route+" ("+target.name+")", func(t *testing.T) {
					t.Parallel()
					e, filesDir := target.engine(t)
					url := target.on(route)
					w := postUpload(t, e, url, tc.build)
					if w.Code != tc.want {
						t.Fatalf("returned %d, want %d: %s", w.Code, tc.want, w.Body.String())
					}
					nested := route == "/api/v1/files/upload/notes"
					if tc.want == http.StatusBadRequest {
						var body struct {
							Error string `json:"error"`
						}
						if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
							t.Fatalf("decode error: %v (%s)", err, w.Body.String())
						}
						if body.Error != noFilesUploadMessage {
							t.Errorf("error = %q, want %q", body.Error, noFilesUploadMessage)
						}
						assertAbsent(t, filepath.Join(filesDir, "note.txt"))
						// A refused body must not leave the directory it would
						// have uploaded into.
						if nested {
							assertAbsent(t, filepath.Join(filesDir, "notes"))
						}
						return
					}
					rel := tc.landed
					if nested {
						rel = filepath.Join("notes", tc.landed)
					}
					assertContent(t, filepath.Join(filesDir, rel), tc.content)
				})
			}
		}
	}
}

func writeUploadPart(t *testing.T, mw *multipart.Writer, field, name, content string) {
	t.Helper()
	part, err := mw.CreateFormFile(field, name)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := part.Write([]byte(content)); err != nil {
		t.Fatal(err)
	}
}

func postUpload(t *testing.T, e *gin.Engine, url string, build func(t *testing.T, mw *multipart.Writer)) *httptest.ResponseRecorder {
	t.Helper()
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	build(t, mw)
	if err := mw.Close(); err != nil {
		t.Fatal(err)
	}
	return doRequest(e, http.MethodPost, url, &buf, mw.FormDataContentType())
}

// Saving over an editor document snapshots what it replaces first (#1173),
// so the history holds the state the save overwrote. Any other file is
// overwritten without one, and a new document has nothing to snapshot.
func TestUploadOverwriteSnapshotsEditorDocuments(t *testing.T) {
	t.Parallel()
	e, filesDir := newStorageVFSTestEngine(t)
	for _, name := range []string{"deck.qslide", "notes.txt"} {
		if w := uploadFile(t, e, "/api/v1/files/upload/docs", name, "first"); w.Code != http.StatusOK {
			t.Fatalf("upload %s returned %d: %s", name, w.Code, w.Body.String())
		}
		if w := uploadFile(t, e, "/api/v1/files/upload/docs?overwrite=true", name, "second"); w.Code != http.StatusOK {
			t.Fatalf("overwrite %s returned %d: %s", name, w.Code, w.Body.String())
		}
	}
	store := filepath.Join(filesDir, "docs", storageutil.VersionsDirName)
	snaps, err := filepath.Glob(filepath.Join(store, "deck.qslide", "*.snap"))
	if err != nil || len(snaps) != 1 {
		t.Fatalf("deck.qslide snapshots = %v (%v), want one", snaps, err)
	}
	if b, err := os.ReadFile(snaps[0]); err != nil || string(b) != "first" {
		t.Errorf("snapshot holds %q (%v), want the content the save replaced", b, err)
	}
	if b, err := os.ReadFile(filepath.Join(filesDir, "docs", "deck.qslide")); err != nil || string(b) != "second" {
		t.Errorf("deck.qslide holds %q (%v), want the saved content", b, err)
	}
	if _, err := os.Stat(filepath.Join(store, "notes.txt")); !os.IsNotExist(err) {
		t.Errorf("notes.txt was versioned (stat err %v); only editor documents are", err)
	}
}

// uploadPart is one part of a multipart upload body.
type uploadPart struct {
	form, name string
	data       []byte
}

func uploadParts(t *testing.T, engine *gin.Engine, path string, parts ...uploadPart) int {
	t.Helper()
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	for _, p := range parts {
		w, err := mw.CreateFormFile(p.form, p.name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write(p.data); err != nil {
			t.Fatal(err)
		}
	}
	if err := mw.Close(); err != nil {
		t.Fatal(err)
	}
	return doRequest(engine, http.MethodPost, path, &buf, mw.FormDataContentType()).Code
}

func sidecarJPEG(t *testing.T, w, h int) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, image.NewRGBA(image.Rect(0, 0, w, h)), nil); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// sidecarEnv is an upload engine over a real files directory, with the
// thumbnail cache kept inside the test.
type sidecarEnv struct {
	engine   *gin.Engine
	filesDir string
	database *db.DatabaseSqlc
	// target names the device the uploads go to.
	target uploadTarget
}

// hasThumbnail reports whether the file at rel has a client thumbnail to
// serve its tiers from.
func (e sidecarEnv) hasThumbnail(t *testing.T, rel string) bool {
	t.Helper()
	info, err := os.Stat(filepath.Join(e.filesDir, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatalf("%s did not land: %v", rel, err)
	}
	result, err := photos.FromClientThumbnail(photos.FromClientThumbnailParams{
		Queries: e.database.Queries, Serial: e.target.serial, RelPath: rel, FilePath: "/" + rel,
		SourceModTime: info.ModTime(), SourceSize: info.Size(), Size: photos.SizeSm,
	})
	if err != nil {
		t.Fatal(err)
	}
	return result.Found
}

// hasPreview reports whether the file at rel has a client preview to serve
// as its preview tier (#4470).
func (e sidecarEnv) hasPreview(t *testing.T, rel string) bool {
	t.Helper()
	info, err := os.Stat(filepath.Join(e.filesDir, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatalf("%s did not land: %v", rel, err)
	}
	result, err := photos.FromClientPreview(photos.FromClientPreviewParams{
		Serial: e.target.serial, RelPath: rel, SourceModTime: info.ModTime(), SourceSize: info.Size(),
	})
	if err != nil {
		t.Fatal(err)
	}
	return result.Found
}

// sidecarEnvs are an upload to the internal drive and one to a USB drive.
// Each device's files are a namespace of its own, and a thumbnail has to find
// its file on either (#2643).
func sidecarEnvs(t *testing.T) map[string]func() sidecarEnv {
	build := func(target uploadTarget) sidecarEnv {
		deps, filesDir := newStorageVFSDeps(t)
		if target.serial != "" {
			deps, _, filesDir = newDeviceUploadDeps(t)
		}
		database := dbtest.NewDB(t)
		deps.Database = database
		return sidecarEnv{
			engine: newEngineForDeps(deps), filesDir: filesDir, database: database, target: target,
		}
	}
	envs := map[string]func() sidecarEnv{}
	for _, target := range uploadTargets {
		envs[target.name] = func() sidecarEnv { return build(target) }
	}
	return envs
}

// TestUploadWithThumbnails: a client sends each file's thumbnail right after
// it, as a part named thumbnail whose filename names the file.
func TestUploadWithThumbnails(t *testing.T) {
	t.Parallel()
	for name, build := range sidecarEnvs(t) {
		t.Run(name, func(t *testing.T) {
			env := build()
			code := uploadParts(t, env.engine, env.target.on("/api/v1/files/upload/album"),
				uploadPart{"files", "clip.mov", []byte("video")},
				uploadPart{"thumbnail", "clip.mov", sidecarJPEG(t, 400, 225)},
				uploadPart{"files", "photo.heic", []byte("heic")},
				uploadPart{"thumbnail", "photo.heic", sidecarJPEG(t, 300, 400)},
				uploadPart{"files", "notes.txt", []byte("text")},
				uploadPart{"thumbnail", "notes.txt", sidecarJPEG(t, 300, 400)},
			)
			if code != http.StatusOK {
				t.Fatalf("upload = %d", code)
			}
			for rel, want := range map[string]bool{
				"album/clip.mov":   true,
				"album/photo.heic": true,
				"album/notes.txt":  false,
			} {
				if got := env.hasThumbnail(t, rel); got != want {
					t.Errorf("%s thumbnail stored = %v, want %v", rel, got, want)
				}
			}
		})
	}
}

// TestUploadWithPreviews: a client sends a HEIC's or a video's screen-sized
// rendition right after it, as a part named preview, beside or instead of
// its thumbnail (#4470). A photo the device decodes takes none.
func TestUploadWithPreviews(t *testing.T) {
	t.Parallel()
	// A folder of its own: the tests share one thumbnail cache, and
	// TestUploadWithThumbnails uploads the same names to album (#5868).
	for name, build := range sidecarEnvs(t) {
		t.Run(name, func(t *testing.T) {
			env := build()
			code := uploadParts(t, env.engine, env.target.on("/api/v1/files/upload/previewed"),
				uploadPart{"files", "clip.mov", []byte("video")},
				uploadPart{"thumbnail", "clip.mov", sidecarJPEG(t, 400, 225)},
				uploadPart{"preview", "clip.mov", sidecarJPEG(t, 2048, 1152)},
				uploadPart{"files", "photo.heic", []byte("heic")},
				uploadPart{"preview", "photo.heic", sidecarJPEG(t, 1536, 2048)},
				uploadPart{"files", "big.heic", []byte("heic")},
				uploadPart{"preview", "big.heic", sidecarJPEG(t, 2049, 16)},
				uploadPart{"files", "plain.jpg", sidecarJPEG(t, 8, 8)},
				uploadPart{"preview", "plain.jpg", sidecarJPEG(t, 8, 8)},
			)
			if code != http.StatusOK {
				t.Fatalf("upload = %d", code)
			}
			for rel, want := range map[string][2]bool{
				"previewed/clip.mov":   {true, true},
				"previewed/photo.heic": {false, true},
				"previewed/big.heic":   {false, false},
				"previewed/plain.jpg":  {false, false},
			} {
				if got := env.hasThumbnail(t, rel); got != want[0] {
					t.Errorf("%s thumbnail stored = %v, want %v", rel, got, want[0])
				}
				if got := env.hasPreview(t, rel); got != want[1] {
					t.Errorf("%s preview stored = %v, want %v", rel, got, want[1])
				}
			}
		})
	}
}

// TestUploadThumbnailFollowsKeepBothRename: the thumbnail names the file as
// the client sent it, and lands on wherever keepBoth put it.
func TestUploadThumbnailFollowsKeepBothRename(t *testing.T) {
	t.Parallel()
	for name, build := range sidecarEnvs(t) {
		t.Run(name, func(t *testing.T) {
			env := build()
			writeFixture(t, env.filesDir, "clip.mov")
			code := uploadParts(t, env.engine, env.target.on("/api/v1/files/upload?keepBoth=true"),
				uploadPart{"files", "clip.mov", []byte("video")},
				uploadPart{"thumbnail", "clip.mov", sidecarJPEG(t, 400, 225)},
			)
			if code != http.StatusOK {
				t.Fatalf("upload = %d", code)
			}
			if env.hasThumbnail(t, "clip.mov") {
				t.Error("the thumbnail landed on the file that was already there")
			}
			if !env.hasThumbnail(t, "clip_(1).mov") {
				t.Error("the renamed upload has no thumbnail")
			}
		})
	}
}

// TestUploadIgnoresUnpairedOrBadThumbnails: an older client sends none, a
// confused one sends them for a file not in the upload or not a JPEG, or
// sends only a preview, which is not a thumbnail; the files land either way.
func TestUploadIgnoresUnpairedOrBadThumbnails(t *testing.T) {
	t.Parallel()
	for name, build := range sidecarEnvs(t) {
		t.Run(name, func(t *testing.T) {
			env := build()
			code := uploadParts(t, env.engine, env.target.on("/api/v1/files/upload"),
				uploadPart{"thumbnail", "early.mov", sidecarJPEG(t, 400, 225)},
				uploadPart{"files", "early.mov", []byte("video")},
				uploadPart{"files", "bad.mov", []byte("video")},
				uploadPart{"thumbnail", "bad.mov", []byte("not a jpeg")},
				uploadPart{"files", "other.mov", []byte("video")},
				uploadPart{"preview", "other.mov", sidecarJPEG(t, 400, 225)},
				uploadPart{"thumbnail", "absent.mov", sidecarJPEG(t, 400, 225)},
			)
			if code != http.StatusOK {
				t.Fatalf("upload = %d", code)
			}
			for _, rel := range []string{"early.mov", "bad.mov", "other.mov"} {
				if env.hasThumbnail(t, rel) {
					t.Errorf("%s got a thumbnail it should not have", rel)
				}
			}
		})
	}
}

type listedSession struct {
	SessionID string `json:"sessionId"`
	FileName  string `json:"fileName"`
	TotalSize int64  `json:"totalSize"`
	Offset    int64  `json:"offset"`
	State     string `json:"state"`
}

type listedSessions struct {
	Active   []listedSession `json:"active"`
	Finished []listedSession `json:"finished"`
}

func listSessions(t *testing.T, engine *gin.Engine) listedSessions {
	t.Helper()
	w := doRequest(engine, http.MethodGet, "/api/v1/files/upload-sessions", nil, "")
	if w.Code != http.StatusOK {
		t.Fatalf("list returned %d: %s", w.Code, w.Body.String())
	}
	var decoded listedSessions
	if err := json.Unmarshal(w.Body.Bytes(), &decoded); err != nil {
		t.Fatalf("decode list: %v\nbody: %s", err, w.Body.String())
	}
	return decoded
}

// GET /files/upload-sessions is what the Jobs page shows for uploads (#3971):
// a session in flight with what it has committed, and then how it ended.
func TestListUploadSessionsFollowsAnUpload(t *testing.T) {
	t.Parallel()
	deps, _ := newStorageVFSDeps(t)
	engine := newEngineForDeps(deps)
	events, unsubscribe := deps.EventBus.Subscribe("test")
	t.Cleanup(unsubscribe)

	if got := listSessions(t, engine); got.Active == nil || got.Finished == nil || len(got.Active)+len(got.Finished) != 0 {
		t.Fatalf("an empty store listed %+v, want two empty arrays", got)
	}

	content := randomContent(t, 3*uploadChunkSize)
	id := openSessionOK(t, engine, "", "big.bin", len(content))
	if w := putSlice(t, engine, id, content, 0, uploadChunkSize); w.Code != http.StatusOK {
		t.Fatalf("first chunk returned %d: %s", w.Code, w.Body.String())
	}

	got := listSessions(t, engine)
	if len(got.Active) != 1 {
		t.Fatalf("active is %+v, want the one session", got.Active)
	}
	if s := got.Active[0]; s.SessionID != id || s.FileName != "big.bin" || s.TotalSize != int64(len(content)) ||
		s.Offset != uploadChunkSize || s.State != "uploading" {
		t.Errorf("in-flight session listed as %+v", s)
	}

	for start := uploadChunkSize; start < len(content); start += uploadChunkSize {
		if w := putSlice(t, engine, id, content, start, start+uploadChunkSize); w.Code != http.StatusOK {
			t.Fatalf("chunk at %d returned %d: %s", start, w.Code, w.Body.String())
		}
	}

	got = listSessions(t, engine)
	if len(got.Active) != 0 || len(got.Finished) != 1 || got.Finished[0].SessionID != id || got.Finished[0].State != "completed" {
		t.Errorf("after the commit the list is %+v", got)
	}

	// Opening and finishing are news; the middle chunk, well inside
	// ProgressInterval, is not.
	var hints int
	for done := false; !done; {
		select {
		case evt := <-events:
			if evt.Kind != eventbus.EventUploadSessionChanged {
				continue
			}
			changed, ok := evt.Data.(eventbus.UploadSessionChanged)
			if !ok || changed.SessionID != id {
				t.Errorf("event data is %#v", evt.Data)
			}
			hints++
		default:
			done = true
		}
	}
	if hints != 2 {
		t.Errorf("published %d upload_session_changed events, want 2 (opened, completed)", hints)
	}
}

func TestDeletingAnUploadSessionListsItAsCanceled(t *testing.T) {
	t.Parallel()
	engine, _, _ := newUploadSessionEngine(t)
	id := openSessionOK(t, engine, "", "gone.bin", 1024)
	if w := doRequest(engine, http.MethodDelete, "/api/v1/files/upload-session/"+id, nil, ""); w.Code != http.StatusOK {
		t.Fatalf("delete returned %d: %s", w.Code, w.Body.String())
	}
	got := listSessions(t, engine)
	if len(got.Active) != 0 || len(got.Finished) != 1 || got.Finished[0].State != "canceled" {
		t.Errorf("after a delete the list is %+v", got)
	}
}
