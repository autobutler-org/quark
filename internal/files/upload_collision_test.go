package files_test

import (
	"bytes"
	"encoding/json"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"testing"
)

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
	w := doRequest(engine, http.MethodPost, "/api/v0/files/upload/photos?"+query.Encode(), &buf, mw.FormDataContentType())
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
