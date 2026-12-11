package photos_test

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/bep/imagemeta"
)

// withLocation splices into a JPEG an APP1 segment whose IFD0 points at a GPS
// IFD placing it at 47°N 122°W.
func withLocation(jpg []byte) []byte {
	le := binary.LittleEndian
	tiff := []byte("II*\x00\x08\x00\x00\x00")
	// IFD0: one entry, the GPS pointer, to the IFD at 8+18.
	tiff = le.AppendUint16(tiff, 1)
	tiff = append(le.AppendUint32(le.AppendUint16(le.AppendUint16(tiff, 0x8825), 4), 1), le.AppendUint32(nil, 26)...)
	tiff = le.AppendUint32(tiff, 0)
	// GPS IFD at 26: GPSLatitudeRef "N", GPSLatitude 47/1 0/1 0/1 at 26+30.
	tiff = le.AppendUint16(tiff, 2)
	tiff = append(le.AppendUint32(le.AppendUint16(le.AppendUint16(tiff, 0x0001), 2), 2), 'N', 0, 0, 0)
	tiff = le.AppendUint32(le.AppendUint32(le.AppendUint16(le.AppendUint16(tiff, 0x0002), 5), 3), 56)
	tiff = le.AppendUint32(tiff, 0)
	for _, v := range []uint32{47, 1, 0, 1, 0, 1} {
		tiff = le.AppendUint32(tiff, v)
	}
	payload := append([]byte("Exif\x00\x00"), tiff...)
	segment := binary.BigEndian.AppendUint16([]byte{0xFF, 0xE1}, uint16(len(payload)+2))
	segment = append(segment, payload...)
	return append(append(append([]byte{}, jpg[:2]...), segment...), jpg[2:]...)
}

func hasGPS(t *testing.T, content []byte) bool {
	t.Helper()
	found := false
	_, _ = imagemeta.Decode(imagemeta.Options{
		R: bytes.NewReader(content), ImageFormat: imagemeta.JPEG, Sources: imagemeta.EXIF,
		HandleTag: func(info imagemeta.TagInfo) error {
			found = found || info.Tag == "GPSLatitude"
			return nil
		},
	})
	return found
}

func (h photoHarness) put(t *testing.T, rel string, content []byte) {
	t.Helper()
	full := filepath.Join(h.filesDir, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(full, content, 0o644); err != nil {
		t.Fatal(err)
	}
}

func (h photoHarness) read(t *testing.T, rel string) []byte {
	t.Helper()
	content, err := os.ReadFile(filepath.Join(h.filesDir, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatal(err)
	}
	return content
}

// export posts an export request and returns the status and the body.
func (h photoHarness) export(t *testing.T, request map[string]any) (int, map[string]any) {
	t.Helper()
	body, err := json.Marshal(request)
	if err != nil {
		t.Fatal(err)
	}
	w := h.do(http.MethodPost, "/api/v0/photos/export", string(body))
	var got map[string]any
	_ = json.Unmarshal(w.Body.Bytes(), &got)
	return w.Code, got
}

func exportPhotoRefs(rels ...string) []map[string]string {
	var out []map[string]string
	for _, rel := range rels {
		out = append(out, map[string]string{"relPath": rel})
	}
	return out
}

// The ticket's first acceptance criterion: a 24 MP JPEG exported to a
// 2048 px JPEG with the location removed is a new file, 2048 on its long
// edge, with no GPS tags, and the original's SHA-256 is unchanged.
func TestPhotoExport_24MPToEmailSize(t *testing.T) {
	if testing.Short() {
		t.Skip("encodes a 24 MP photo")
	}
	h := newPhotoHarness(t)
	src := image.NewYCbCr(image.Rect(0, 0, 6000, 4000), image.YCbCrSubsampleRatio420)
	for i := range src.Y {
		src.Y[i] = uint8(i / 6000)
	}
	var encoded bytes.Buffer
	if err := jpeg.Encode(&encoded, src, &jpeg.Options{Quality: 85}); err != nil {
		t.Fatal(err)
	}
	const rel = "shared/big.jpg"
	h.put(t, rel, withLocation(encoded.Bytes()))
	if !hasGPS(t, h.read(t, rel)) {
		t.Fatal("fixture carries no location")
	}
	before := h.fileSHA(t, rel)

	code, got := h.export(t, map[string]any{
		"photos":  exportPhotoRefs(rel),
		"options": map[string]any{"format": "jpeg", "longEdge": 2048, "metadata": "remove-location"},
	})
	if code != http.StatusOK || got["relPath"] != "shared/big (export).jpg" {
		t.Fatalf("export = %d %v", code, got)
	}
	exported := h.read(t, "shared/big (export).jpg")
	cfg, err := jpeg.DecodeConfig(bytes.NewReader(exported))
	if err != nil || max(cfg.Width, cfg.Height) != 2048 {
		t.Fatalf("export decodes to %+v, %v; want a 2048 long edge", cfg, err)
	}
	if hasGPS(t, exported) {
		t.Fatal("export carries the location")
	}
	if h.fileSHA(t, rel) != before {
		t.Fatal("the original changed")
	}
}

// PNG export is lossless: an 8-bit PNG at its own size comes back pixel for
// pixel.
func TestPhotoExport_PNGIsLossless(t *testing.T) {
	h := newPhotoHarness(t)
	src := image.NewNRGBA(image.Rect(0, 0, 31, 17))
	for i := range src.Pix {
		src.Pix[i] = uint8(i * 37)
	}
	var encoded bytes.Buffer
	if err := png.Encode(&encoded, src); err != nil {
		t.Fatal(err)
	}
	h.put(t, "shared/chart.png", encoded.Bytes())
	code, got := h.export(t, map[string]any{"photos": exportPhotoRefs("shared/chart.png"), "options": map[string]any{"format": "png"}})
	if code != http.StatusOK {
		t.Fatalf("export = %d %v", code, got)
	}
	out, err := png.Decode(bytes.NewReader(h.read(t, got["relPath"].(string))))
	if err != nil {
		t.Fatal(err)
	}
	for y := range 17 {
		for x := range 31 {
			if color.NRGBAModel.Convert(out.At(x, y)) != src.NRGBAAt(x, y) {
				t.Fatalf("pixel (%d, %d) differs", x, y)
			}
		}
	}
}

// An edited photo exports with the edit applied: the export of a photo an
// edit was saved over is the edit, not the kept original.
func TestPhotoExport_EditedPhotoExportsTheEdit(t *testing.T) {
	h := newPhotoHarness(t)
	const rel = "shared/a.jpg"
	edit := editedJPEG(t)
	if w, _ := h.saveEdit(rel, "replace", "", edit); w.Code != http.StatusOK {
		t.Fatalf("save edit = %d %s", w.Code, w.Body.String())
	}
	code, got := h.export(t, map[string]any{"photos": exportPhotoRefs(rel), "options": map[string]any{"format": "png"}})
	if code != http.StatusOK {
		t.Fatalf("export = %d %v", code, got)
	}
	out, err := png.Decode(bytes.NewReader(h.read(t, got["relPath"].(string))))
	if err != nil {
		t.Fatal(err)
	}
	want, err := jpeg.Decode(bytes.NewReader(edit))
	if err != nil {
		t.Fatal(err)
	}
	for y := range 8 {
		for x := range 8 {
			if color.RGBAModel.Convert(out.At(x, y)) != color.RGBAModel.Convert(want.At(x, y)) {
				t.Fatalf("pixel (%d, %d) is not the edit's", x, y)
			}
		}
	}
}

// A download streams the export as an attachment and writes nothing.
func TestPhotoExport_Download(t *testing.T) {
	h := newPhotoHarness(t)
	q := url.Values{"relPath": {"shared/a.jpg"}, "format": {"png"}, "longEdge": {"16"}}
	w := h.do(http.MethodGet, "/api/v0/photos/export?"+q.Encode(), "")
	if w.Code != http.StatusOK || w.Header().Get("Content-Type") != "image/png" {
		t.Fatalf("download = %d %q", w.Code, w.Header().Get("Content-Type"))
	}
	if got := w.Header().Get("Content-Disposition"); got != `attachment; filename="a (export).png"` {
		t.Fatalf("Content-Disposition = %q", got)
	}
	if _, err := png.DecodeConfig(w.Body); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(h.filesDir, "shared", "a (export).png")); !os.IsNotExist(err) {
		t.Fatalf("a download wrote a file: %v", err)
	}

	q.Set("format", "webp")
	if w := h.do(http.MethodGet, "/api/v0/photos/export?"+q.Encode(), ""); w.Code != http.StatusUnprocessableEntity {
		t.Fatalf("webp download = %d, want 422", w.Code)
	}
	q.Set("format", "jpeg")
	q.Set("relPath", "shared/missing.jpg")
	if w := h.do(http.MethodGet, "/api/v0/photos/export?"+q.Encode(), ""); w.Code != http.StatusNotFound || w.Header().Get("Content-Disposition") != "" {
		t.Fatalf("missing photo download = %d %q, want a 404 with no attachment", w.Code, w.Header().Get("Content-Disposition"))
	}
}

// Several photos queue one job; the request names its id.
func TestPhotoExport_SeveralPhotosQueueAJob(t *testing.T) {
	h := newPhotoHarness(t)
	code, got := h.export(t, map[string]any{
		"photos": exportPhotoRefs("shared/a.jpg", "shared/sub/b.jpg"), "options": map[string]any{"format": "jpeg"},
	})
	if code != http.StatusAccepted || got["jobId"] == nil {
		t.Fatalf("export = %d %v, want 202 with a job id", code, got)
	}
}

// Access: a photo the caller cannot see reads as missing, a folder they
// cannot write to is 403, and a format the Quark cannot encode is 422.
func TestPhotoExport_AccessAndFormats(t *testing.T) {
	h := newPhotoHarness(t)
	h.grant(t, "shared", accessutil.Read)
	*h.principal = accessutil.Principal{UserID: h.userID}
	jpegOpts := map[string]any{"format": "jpeg"}

	if code, got := h.export(t, map[string]any{"photos": exportPhotoRefs("private/c.jpg"), "options": jpegOpts}); code != http.StatusNotFound {
		t.Errorf("private photo = %d %v, want 404", code, got)
	}
	if code, got := h.export(t, map[string]any{"photos": exportPhotoRefs("shared/a.jpg"), "options": jpegOpts}); code != http.StatusForbidden {
		t.Errorf("read-only folder = %d %v, want 403", code, got)
	}
	if code, got := h.export(t, map[string]any{"photos": exportPhotoRefs("shared/a.jpg"), "options": map[string]any{"format": "heic"}}); code != http.StatusUnprocessableEntity {
		t.Errorf("heic = %d %v, want 422", code, got)
	}
	if code, got := h.export(t, map[string]any{"photos": exportPhotoRefs("shared/a.jpg"), "options": map[string]any{"format": "jpeg", "quality": 500}}); code != http.StatusBadRequest {
		t.Errorf("quality 500 = %d %v, want 400", code, got)
	}
}

// Both synchronous export endpoints acquire a Decode semaphore slot and answer
// 503 with Retry-After when all decode slots are busy.
func TestPhotoExport_DecodeSemaphoreBusy(t *testing.T) {
	sem := iosemutil.NewWithConcurrency(1)
	h := newPhotoHarness(t, func(d *photos.Deps) {
		d.IOSemaphore = sem
	})
	if !sem.Acquire(context.Background(), time.Second) {
		t.Fatal("failed to hold decode semaphore")
	}
	defer sem.Release()

	getCtx, getCancel := context.WithTimeout(context.Background(), 20*time.Millisecond)
	defer getCancel()
	getReq := httptest.NewRequest(http.MethodGet, "/api/v0/photos/export?relPath=shared/a.jpg&format=jpeg", nil).WithContext(getCtx)
	getW := httptest.NewRecorder()
	h.engine.ServeHTTP(getW, getReq)
	if getW.Code != http.StatusServiceUnavailable || getW.Header().Get("Retry-After") == "" {
		t.Errorf("GET export when decode busy = %d (Retry-After=%q), want 503", getW.Code, getW.Header().Get("Retry-After"))
	}

	postCtx, postCancel := context.WithTimeout(context.Background(), 20*time.Millisecond)
	defer postCancel()
	postReq := httptest.NewRequest(http.MethodPost, "/api/v0/photos/export",
		strings.NewReader(`{"photos":[{"relPath":"shared/a.jpg"}],"options":{"format":"jpeg"}}`)).WithContext(postCtx)
	postReq.Header.Set("Content-Type", "application/json")
	postW := httptest.NewRecorder()
	h.engine.ServeHTTP(postW, postReq)
	if postW.Code != http.StatusServiceUnavailable || postW.Header().Get("Retry-After") == "" {
		t.Errorf("POST single export when decode busy = %d (Retry-After=%q), want 503", postW.Code, postW.Header().Get("Retry-After"))
	}
}
