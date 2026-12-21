package thumbnails_test

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"image"
	"image/jpeg"
	"image/png"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

func jpegOf(t *testing.T, w, h int) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, image.NewRGBA(image.Rect(0, 0, w, h)), nil); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// put sends PUT /thumbnails with one part per entry of parts, named for it.
func (h thumbnailHarness) put(t *testing.T, path string, parts map[string][]byte) *httptest.ResponseRecorder {
	t.Helper()
	var body bytes.Buffer
	mw := multipart.NewWriter(&body)
	for name, data := range parts {
		w, err := mw.CreateFormFile(name, name+".jpg")
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write(data); err != nil {
			t.Fatal(err)
		}
	}
	if err := mw.Close(); err != nil {
		t.Fatal(err)
	}
	req := httptest.NewRequest(http.MethodPut, path, &body)
	req.Header.Set("Content-Type", mw.FormDataContentType())
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, req)
	return w
}

func (h thumbnailHarness) do(path string) *httptest.ResponseRecorder {
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, httptest.NewRequest(http.MethodGet, path, nil))
	return w
}

func (h thumbnailHarness) grant(t *testing.T, rel string, level accessutil.Level) {
	t.Helper()
	if err := h.database.Queries.SetUserPathAccess(context.Background(), db.SetUserPathAccessParams{
		RelPath: rel,
		UserID:  sql.NullInt64{Int64: h.userID, Valid: true},
		Level:   level.String(),
	}); err != nil {
		t.Fatal(err)
	}
}

// writeUndecodable writes a media file the device cannot render, so any
// thumbnail served for it came from what the client uploaded.
func writeUndecodable(t *testing.T, filesDir, rel string) {
	t.Helper()
	full := filepath.Join(filesDir, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(full, []byte("not decodable here"), 0o600); err != nil {
		t.Fatal(err)
	}
}

func expectJPEG(t *testing.T, w *httptest.ResponseRecorder, width, height int) {
	t.Helper()
	if w.Code != http.StatusOK {
		t.Fatalf("got %d, want 200: %s", w.Code, w.Body.String())
	}
	if ct := w.Header().Get("Content-Type"); ct != "image/jpeg" {
		t.Errorf("Content-Type = %q, want image/jpeg", ct)
	}
	cfg, err := jpeg.DecodeConfig(w.Body)
	if err != nil {
		t.Fatalf("body is not a JPEG: %v", err)
	}
	if cfg.Width != width || cfg.Height != height {
		t.Errorf("got %dx%d, want %dx%d", cfg.Width, cfg.Height, width, height)
	}
}

// clientRender decodes a 404 body and reports its clientRender marker.
func clientRender(t *testing.T, w *httptest.ResponseRecorder) bool {
	t.Helper()
	return clientRenderBody(t, w).ClientRender
}

// notFoundBody is the 404 body a thumbnail request answers with.
type notFoundBody struct {
	Error        string    `json:"error"`
	ClientRender bool      `json:"clientRender"`
	ModTime      time.Time `json:"modTime"`
	Reason       string    `json:"reason"`
}

// clientRenderBody decodes a 404 body, checking the fields every one carries.
func clientRenderBody(t *testing.T, w *httptest.ResponseRecorder) notFoundBody {
	t.Helper()
	if w.Code != http.StatusNotFound {
		t.Fatalf("got %d, want 404: %s", w.Code, w.Body.String())
	}
	var body notFoundBody
	if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
		t.Fatalf("404 body is not JSON: %v: %s", err, w.Body.String())
	}
	if body.Error == "" {
		t.Error("the 404 body should carry an error message")
	}
	if body.ClientRender && body.ModTime.IsZero() {
		t.Error("a clientRender 404 should carry the file's modTime")
	}
	return body
}

// TestThumbnail_ClientRenderMarkerThenPut is the loop a client runs: a video,
// HEIC or 3D model the device cannot render answers 404 with clientRender,
// the client PUTs a thumbnail, and every size is then served from it.
func TestThumbnail_ClientRenderMarkerThenPut(t *testing.T) {
	for _, rel := range []string{"clips/clip.mov", "photos/photo.heic", "models/part.stl"} {
		h := newThumbnailHarness(t)
		writeUndecodable(t, h.filesDir, rel)

		if !clientRender(t, h.do("/api/v0/thumbnails/"+rel+"?size=sm")) {
			t.Fatalf("%s: want clientRender on the 404", rel)
		}

		w := h.put(t, "/api/v0/thumbnails/"+rel, map[string][]byte{"thumbnail": jpegOf(t, 400, 300)})
		if w.Code != http.StatusNoContent {
			t.Fatalf("PUT %s = %d: %s", rel, w.Code, w.Body.String())
		}

		expectJPEG(t, h.do("/api/v0/thumbnails/"+rel+"?size=sm"), 96, 96)
		expectJPEG(t, h.do("/api/v0/thumbnails/"+rel+"?size=md"), 240, 240)
		expectJPEG(t, h.do("/api/v0/thumbnails/"+rel), 400, 400)
	}
}

// TestThumbnail_ModelTakesPNG: the PNG a client renders a 3D model to
// (#3227) is stored and served as JPEG tiers.
func TestThumbnail_ModelTakesPNG(t *testing.T) {
	h := newThumbnailHarness(t)
	writeUndecodable(t, h.filesDir, "models/part.ply")
	var thumb bytes.Buffer
	if err := png.Encode(&thumb, image.NewRGBA(image.Rect(0, 0, 400, 400))); err != nil {
		t.Fatal(err)
	}
	w := h.put(t, "/api/v0/thumbnails/models/part.ply", map[string][]byte{"thumbnail": thumb.Bytes()})
	if w.Code != http.StatusNoContent {
		t.Fatalf("PUT = %d: %s", w.Code, w.Body.String())
	}
	expectJPEG(t, h.do("/api/v0/thumbnails/models/part.ply?size=md"), 240, 240)
}

// TestThumbnail_MissingFileHasNoMarker: a file that is not there is a plain
// 404, not an invitation to render.
func TestThumbnail_MissingFileHasNoMarker(t *testing.T) {
	h := newThumbnailHarness(t)
	w := h.do("/api/v0/thumbnails/gone.mov")
	if w.Code != http.StatusNotFound {
		t.Fatalf("got %d, want 404", w.Code)
	}
	if bytes.Contains(w.Body.Bytes(), []byte("clientRender")) {
		t.Errorf("a missing file carries the marker: %s", w.Body.String())
	}
}

// TestThumbnail_TrashedFileAsksAgain: the Trash page asks for
// a trashed item's TrashPath, which the thumbnail was not uploaded under, so
// the device answers with the marker again rather than a stale thumbnail.
func TestThumbnail_TrashedFileAsksAgain(t *testing.T) {
	h := newThumbnailHarness(t)
	writeUndecodable(t, h.filesDir, "clip.mov")
	if w := h.put(t, "/api/v0/thumbnails/clip.mov", map[string][]byte{"thumbnail": jpegOf(t, 400, 300)}); w.Code != http.StatusNoContent {
		t.Fatalf("PUT = %d: %s", w.Code, w.Body.String())
	}
	if !clientRender(t, h.do("/api/v0/thumbnails/"+storageutil.TrashPath(h.trash(t, "clip.mov"), "")+"?size=sm")) {
		t.Error("want clientRender for the trashed copy")
	}
}

func TestPutThumbnail_Rejections(t *testing.T) {
	h := newThumbnailHarness(t)
	writeUndecodable(t, h.filesDir, "clip.mov")
	writeUndecodable(t, h.filesDir, "notes.txt")
	valid := map[string][]byte{"thumbnail": jpegOf(t, 400, 300)}

	for name, tc := range map[string]struct {
		path  string
		parts map[string][]byte
		want  int
	}{
		"not a jpeg":      {"/api/v0/thumbnails/clip.mov", map[string][]byte{"thumbnail": []byte("nope")}, http.StatusBadRequest},
		"too large":       {"/api/v0/thumbnails/clip.mov", map[string][]byte{"thumbnail": jpegOf(t, 3000, 2000)}, http.StatusBadRequest},
		"no thumbnail":    {"/api/v0/thumbnails/clip.mov", map[string][]byte{"poster": jpegOf(t, 4, 4)}, http.StatusBadRequest},
		"not media":       {"/api/v0/thumbnails/notes.txt", valid, http.StatusBadRequest},
		"missing file":    {"/api/v0/thumbnails/gone.mov", valid, http.StatusNotFound},
		"escapes the dir": {"/api/v0/thumbnails/../clip.mov", valid, http.StatusNotFound},
	} {
		t.Run(name, func(t *testing.T) {
			if w := h.put(t, tc.path, tc.parts); w.Code != tc.want {
				t.Errorf("got %d, want %d: %s", w.Code, tc.want, w.Body.String())
			}
		})
	}
}

func TestPutThumbnail_NeedsWriteAccess(t *testing.T) {
	h := newThumbnailHarness(t)
	writeUndecodable(t, h.filesDir, "shared/clip.mov")
	parts := map[string][]byte{"thumbnail": jpegOf(t, 400, 300)}
	h.asUser()

	if w := h.put(t, "/api/v0/thumbnails/shared/clip.mov", parts); w.Code != http.StatusNotFound {
		t.Errorf("no access: got %d, want 404", w.Code)
	}
	h.grant(t, "shared", accessutil.Read)
	if w := h.put(t, "/api/v0/thumbnails/shared/clip.mov", parts); w.Code != http.StatusForbidden {
		t.Errorf("read only: got %d, want 403", w.Code)
	}
	h.grant(t, "shared", accessutil.Write)
	if w := h.put(t, "/api/v0/thumbnails/shared/clip.mov", parts); w.Code != http.StatusNoContent {
		t.Errorf("writable: got %d, want 204: %s", w.Code, w.Body.String())
	}
}

// TestThumbnail_ClientPreviewThenPreview is the loop for a screen-sized
// rendition (#4470): a HEIC's or a video's preview answers 404 with
// clientRender, the client PUTs a preview, and size=preview then serves it
// exactly as sent, uncropped and never upscaled, while the grid tiers still
// come from the thumbnail.
func TestThumbnail_ClientPreviewThenPreview(t *testing.T) {
	for rel, size := range map[string][2]int{
		"photos/photo.heic": {1536, 2048},
		"photos/small.heif": {640, 480},
		"clips/clip.mov":    {2048, 1152},
	} {
		h := newThumbnailHarness(t)
		writeUndecodable(t, h.filesDir, rel)

		if !clientRender(t, h.do("/api/v0/thumbnails/"+rel+"?size=preview")) {
			t.Fatalf("%s: want clientRender on the preview 404", rel)
		}

		w := h.put(t, "/api/v0/thumbnails/"+rel, map[string][]byte{
			"thumbnail": jpegOf(t, 400, 300),
			"preview":   jpegOf(t, size[0], size[1]),
		})
		if w.Code != http.StatusNoContent {
			t.Fatalf("PUT %s = %d: %s", rel, w.Code, w.Body.String())
		}

		expectJPEG(t, h.do("/api/v0/thumbnails/"+rel+"?size=preview"), size[0], size[1])
		expectJPEG(t, h.do("/api/v0/thumbnails/"+rel), 400, 400)
	}
}

// TestThumbnail_ClientPreviewAlone: a preview may come without a thumbnail,
// and one older than its file is stale: the file was replaced after it.
func TestThumbnail_ClientPreviewAlone(t *testing.T) {
	h := newThumbnailHarness(t)
	writeUndecodable(t, h.filesDir, "photo.heic")
	if w := h.put(t, "/api/v0/thumbnails/photo.heic", map[string][]byte{"preview": jpegOf(t, 800, 600)}); w.Code != http.StatusNoContent {
		t.Fatalf("PUT = %d: %s", w.Code, w.Body.String())
	}
	expectJPEG(t, h.do("/api/v0/thumbnails/photo.heic?size=preview"), 800, 600)
	if !clientRender(t, h.do("/api/v0/thumbnails/photo.heic?size=sm")) {
		t.Error("a preview alone is not a thumbnail: want clientRender for size=sm")
	}

	later := time.Now().Add(time.Hour)
	if err := os.Chtimes(filepath.Join(h.filesDir, "photo.heic"), later, later); err != nil {
		t.Fatal(err)
	}
	if !clientRender(t, h.do("/api/v0/thumbnails/photo.heic?size=preview")) {
		t.Error("a preview older than its file was served")
	}
}

func TestPutThumbnail_PreviewRejections(t *testing.T) {
	h := newThumbnailHarness(t)
	writeUndecodable(t, h.filesDir, "photo.heic")
	writeUndecodable(t, h.filesDir, "photo.jpg")
	writeUndecodable(t, h.filesDir, "models/part.stl")
	var pngPreview bytes.Buffer
	if err := png.Encode(&pngPreview, image.NewRGBA(image.Rect(0, 0, 800, 600))); err != nil {
		t.Fatal(err)
	}

	for name, tc := range map[string]struct {
		path    string
		preview []byte
	}{
		"not a jpeg":           {"/api/v0/thumbnails/photo.heic", []byte("nope")},
		"a png":                {"/api/v0/thumbnails/photo.heic", pngPreview.Bytes()},
		"over 2048":            {"/api/v0/thumbnails/photo.heic", jpegOf(t, 2049, 16)},
		"a photo it decodes":   {"/api/v0/thumbnails/photo.jpg", jpegOf(t, 800, 600)},
		"a model has no image": {"/api/v0/thumbnails/models/part.stl", jpegOf(t, 800, 600)},
	} {
		t.Run(name, func(t *testing.T) {
			w := h.put(t, tc.path, map[string][]byte{"preview": tc.preview})
			if w.Code != http.StatusBadRequest {
				t.Errorf("got %d, want 400: %s", w.Code, w.Body.String())
			}
		})
	}
	if !clientRender(t, h.do("/api/v0/thumbnails/photo.heic?size=preview")) {
		t.Error("a refused preview was stored")
	}
}

// putPeaks sends PUT /thumbnails with data as its one "peaks" part.
func (h thumbnailHarness) putPeaks(t *testing.T, path string, data []byte) *httptest.ResponseRecorder {
	t.Helper()
	return h.put(t, path, map[string][]byte{"peaks": data})
}

// TestThumbnail_ClientPeaksThenPeaks is the loop for a waveform (#4929): an
// audio file's size=peaks answers 404 with clientRender, since the device
// decodes no audio; the client PUTs the peaks it measured, and size=peaks
// then serves them as they were sent, until the file changes.
func TestThumbnail_ClientPeaksThenPeaks(t *testing.T) {
	for _, rel := range []string{"memos/memo.wav", "memos/memo.m4a", "memos/memo.opus"} {
		h := newThumbnailHarness(t)
		writeUndecodable(t, h.filesDir, rel)

		if !clientRender(t, h.do("/api/v0/thumbnails/"+rel+"?size=peaks")) {
			t.Fatalf("%s: want clientRender on the peaks 404", rel)
		}

		peaks := []byte{0, 12, 255, 128, 7}
		if w := h.putPeaks(t, "/api/v0/thumbnails/"+rel, peaks); w.Code != http.StatusNoContent {
			t.Fatalf("PUT %s = %d: %s", rel, w.Code, w.Body.String())
		}

		w := h.do("/api/v0/thumbnails/" + rel + "?size=peaks")
		if w.Code != http.StatusOK {
			t.Fatalf("%s: got %d, want 200: %s", rel, w.Code, w.Body.String())
		}
		if ct := w.Header().Get("Content-Type"); ct != "application/octet-stream" {
			t.Errorf("%s: Content-Type = %q, want application/octet-stream", rel, ct)
		}
		if !bytes.Equal(w.Body.Bytes(), peaks) {
			t.Errorf("%s: served %v, want %v", rel, w.Body.Bytes(), peaks)
		}

		later := time.Now().Add(time.Hour)
		if err := os.Chtimes(filepath.Join(h.filesDir, filepath.FromSlash(rel)), later, later); err != nil {
			t.Fatal(err)
		}
		if !clientRender(t, h.do("/api/v0/thumbnails/"+rel+"?size=peaks")) {
			t.Errorf("%s: peaks older than their file were served", rel)
		}
	}
}

func TestPutThumbnail_PeaksRejections(t *testing.T) {
	h := newThumbnailHarness(t)
	writeUndecodable(t, h.filesDir, "memo.wav")
	writeUndecodable(t, h.filesDir, "clip.mov")

	for name, tc := range map[string]struct {
		path  string
		parts map[string][]byte
	}{
		"empty":                   {"/api/v0/thumbnails/memo.wav", map[string][]byte{"peaks": {}}},
		"over 1024":               {"/api/v0/thumbnails/memo.wav", map[string][]byte{"peaks": make([]byte, 1025)}},
		"a video has no waveform": {"/api/v0/thumbnails/clip.mov", map[string][]byte{"peaks": {1, 2, 3}}},
		"audio takes no picture":  {"/api/v0/thumbnails/memo.wav", map[string][]byte{"thumbnail": jpegOf(t, 400, 300)}},
	} {
		t.Run(name, func(t *testing.T) {
			if w := h.put(t, tc.path, tc.parts); w.Code != http.StatusBadRequest {
				t.Errorf("got %d, want 400: %s", w.Code, w.Body.String())
			}
		})
	}
	if !clientRender(t, h.do("/api/v0/thumbnails/memo.wav?size=peaks")) {
		t.Error("refused peaks were stored")
	}
	if w := h.putPeaks(t, "/api/v0/thumbnails/memo.wav", make([]byte, 1024)); w.Code != http.StatusNoContent {
		t.Errorf("1024 peaks: got %d, want 204: %s", w.Code, w.Body.String())
	}
}

// TestGetThumbnail_PeaksOnlyForAudio: a photo or a video has no waveform,
// and asking for one is a plain 404, not an invitation to measure.
func TestGetThumbnail_PeaksOnlyForAudio(t *testing.T) {
	h := newThumbnailHarness(t)
	writeUndecodable(t, h.filesDir, "clip.mov")
	if clientRender(t, h.do("/api/v0/thumbnails/clip.mov?size=peaks")) {
		t.Error("a video's peaks carry the marker")
	}
}

// TestPutThumbnail_PeaksNeedWriteAccess: as with a thumbnail, only a caller
// who may write the file stores its waveform, while one who may read it
// gets the marker and keeps the peaks it measured to itself.
func TestPutThumbnail_PeaksNeedWriteAccess(t *testing.T) {
	h := newThumbnailHarness(t)
	writeUndecodable(t, h.filesDir, "shared/memo.wav")
	h.asUser()
	h.grant(t, "shared", accessutil.Read)
	if !clientRender(t, h.do("/api/v0/thumbnails/shared/memo.wav?size=peaks")) {
		t.Error("a reader should get the marker")
	}
	if w := h.putPeaks(t, "/api/v0/thumbnails/shared/memo.wav", []byte{1}); w.Code != http.StatusForbidden {
		t.Errorf("read only: got %d, want 403", w.Code)
	}
}

// TestThumbnail_HEICFromTheFile: the device makes a HEIC's thumbnail and
// preview itself, with no client having sent any (#4202), and one a client did
// send does not take their place.
func TestThumbnail_HEICFromTheFile(t *testing.T) {
	h := newThumbnailHarness(t)
	data, err := os.ReadFile("../photos/testdata/formats/heic/irot-3-exif-6.heic")
	if err != nil {
		t.Fatal(err)
	}
	for _, rel := range []string{"alone.heic", "sent.heic"} {
		if err := os.WriteFile(filepath.Join(h.filesDir, rel), data, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if w := h.put(t, "/api/v0/thumbnails/sent.heic", map[string][]byte{
		"thumbnail": jpegOf(t, 400, 300), "preview": jpegOf(t, 800, 600),
	}); w.Code != http.StatusNoContent {
		t.Fatalf("PUT = %d: %s", w.Code, w.Body.String())
	}
	for _, rel := range []string{"alone.heic", "sent.heic"} {
		expectJPEG(t, h.do("/api/v0/thumbnails/"+rel), 400, 400)
		// Upright, and never larger than the photo.
		expectJPEG(t, h.do("/api/v0/thumbnails/"+rel+"?size=preview"), 320, 212)
	}
	if alone, sent := h.do("/api/v0/thumbnails/alone.heic?size=sm"), h.do("/api/v0/thumbnails/sent.heic?size=sm"); !bytes.Equal(alone.Body.Bytes(), sent.Body.Bytes()) {
		t.Error("the thumbnail a client sent was served, want the one made from the file")
	}
}
