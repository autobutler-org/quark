package v0_files_test

import (
	"bytes"
	"encoding/binary"
	"image"
	"image/jpeg"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// rawWithPreview is a TIFF-shaped camera RAW whose IFD0 carries orientation
// and points at jpg, the way a CR2 or NEF keeps its preview.
func rawWithPreview(jpg []byte, orientation uint16) []byte {
	le := binary.LittleEndian
	b := []byte("II*\x00\x08\x00\x00\x00")
	b = le.AppendUint16(b, 3)
	jpegAt := uint32(len(b) + 3*12 + 4)
	for _, e := range [][3]uint32{{0x0112, 3, uint32(orientation)}, {0x0201, 4, jpegAt}, {0x0202, 4, uint32(len(jpg))}} {
		b = le.AppendUint16(b, uint16(e[0]))
		b = le.AppendUint16(b, uint16(e[1]))
		b = le.AppendUint32(b, 1)
		b = le.AppendUint32(b, e[2])
	}
	b = le.AppendUint32(b, 0)
	return append(b, jpg...)
}

// With nothing on PATH, a RAW comes back as JPEG from the preview it carries:
// as its own bytes when it is upright, turned and re-encoded when it is not,
// on the internal drive and on a device alike (#4198). One with no preview
// fails as it always has, naming the converter it lacks.
func TestDownloadFile_RawAsJPEGWithoutTools(t *testing.T) {
	t.Setenv("PATH", t.TempDir())
	var preview bytes.Buffer
	if err := jpeg.Encode(&preview, image.NewRGBA(image.Rect(0, 0, 16, 12)), nil); err != nil {
		t.Fatal(err)
	}
	for _, target := range uploadTargets {
		t.Run(target.name, func(t *testing.T) {
			engine, dir := target.engine(t)
			for name, data := range map[string][]byte{
				"upright.cr2": rawWithPreview(preview.Bytes(), 1),
				"turned.nef":  rawWithPreview(preview.Bytes(), 6),
				"bare.dng":    []byte("a RAW with no preview in it at all"),
			} {
				if err := os.WriteFile(filepath.Join(dir, name), data, 0o644); err != nil {
					t.Fatal(err)
				}
			}

			w := doRequest(engine, http.MethodGet, target.on("/api/v0/files/download?filePath=upright.cr2&format=jpeg"), nil, "")
			if w.Code != http.StatusOK || w.Header().Get("Content-Type") != "image/jpeg" {
				t.Fatalf("upright: got %d %q: %s", w.Code, w.Header().Get("Content-Type"), w.Body.String())
			}
			if !bytes.Equal(w.Body.Bytes(), preview.Bytes()) {
				t.Errorf("upright: body is %d bytes, want the %d-byte preview as it is", w.Body.Len(), preview.Len())
			}
			if cd := w.Header().Get("Content-Disposition"); !strings.Contains(cd, "upright.jpg") {
				t.Errorf("upright: Content-Disposition = %q, want upright.jpg", cd)
			}

			w = doRequest(engine, http.MethodGet, target.on("/api/v0/files/download?filePath=turned.nef&format=jpeg"), nil, "")
			if w.Code != http.StatusOK {
				t.Fatalf("turned: got %d: %s", w.Code, w.Body.String())
			}
			cfg, err := jpeg.DecodeConfig(w.Body)
			if err != nil || cfg.Width != 12 || cfg.Height != 16 {
				t.Errorf("turned: got %dx%d (%v), want 12x16", cfg.Width, cfg.Height, err)
			}

			w = doRequest(engine, http.MethodGet, target.on("/api/v0/files/download?filePath=bare.dng&format=jpeg"), nil, "")
			if w.Code == http.StatusOK || !strings.Contains(w.Body.String(), "no RAW converter available") {
				t.Errorf("bare: got %d %s, want the missing-converter error", w.Code, w.Body.String())
			}
		})
	}
}
