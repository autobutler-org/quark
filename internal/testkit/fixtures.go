package testkit

import (
	"archive/zip"
	"bytes"
	"image"
	"image/color"
	"image/draw"
	"image/jpeg"
	"image/png"
	"maps"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/gin-gonic/gin"
)

func solidImage(w, h int, c color.Color) *image.RGBA {
	if c == nil {
		c = color.Black
	}
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	draw.Draw(img, img.Bounds(), &image.Uniform{C: c}, image.Point{}, draw.Src)
	return img
}

// SolidJPEG encodes a solid-color w x h JPEG image and fails the test on error.
func SolidJPEG(t testing.TB, w, h int, c color.Color) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, solidImage(w, h, c), nil); err != nil {
		t.Fatalf("testkit: encode jpeg: %v", err)
	}
	return buf.Bytes()
}

// SolidPNG encodes a solid-color w x h PNG image and fails the test on error.
func SolidPNG(t testing.TB, w, h int, c color.Color) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := png.Encode(&buf, solidImage(w, h, c)); err != nil {
		t.Fatalf("testkit: encode png: %v", err)
	}
	return buf.Bytes()
}

// ZipBytes builds a deterministic zip archive from entries keyed by archive
// path and fails the test on error.
func ZipBytes(t testing.TB, entries map[string][]byte) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for _, name := range slices.Sorted(maps.Keys(entries)) {
		fw, err := zw.Create(name)
		if err != nil {
			t.Fatalf("testkit: create zip entry %q: %v", name, err)
		}
		if _, err := fw.Write(entries[name]); err != nil {
			t.Fatalf("testkit: write zip entry %q: %v", name, err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatalf("testkit: close zip: %v", err)
	}
	return buf.Bytes()
}

func buildMultipartRequest(t testing.TB, method, path, field, filename string, data []byte, fields map[string]string) *http.Request {
	t.Helper()
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	if field != "" {
		fw, err := mw.CreateFormFile(field, filename)
		if err != nil {
			t.Fatalf("testkit: create form file %q/%q: %v", field, filename, err)
		}
		if _, err := fw.Write(data); err != nil {
			t.Fatalf("testkit: write form file %q/%q: %v", field, filename, err)
		}
	}
	for _, k := range slices.Sorted(maps.Keys(fields)) {
		if err := mw.WriteField(k, fields[k]); err != nil {
			t.Fatalf("testkit: write form field %q: %v", k, err)
		}
	}
	if err := mw.Close(); err != nil {
		t.Fatalf("testkit: close multipart writer: %v", err)
	}
	req := httptest.NewRequest(method, path, &buf)
	req.Header.Set("Content-Type", mw.FormDataContentType())
	return req
}

// DoMultipart sends a multipart/form-data request to engine. When field is
// empty, only fields are encoded.
func DoMultipart(t testing.TB, engine *gin.Engine, method, path, field, filename string, data []byte, fields map[string]string) *httptest.ResponseRecorder {
	t.Helper()
	return Serve(engine, buildMultipartRequest(t, method, path, field, filename, data, fields))
}

// DoBearerMultipart sends a multipart/form-data request authenticated with a
// Bearer token. When field is empty, only fields are encoded.
func DoBearerMultipart(t testing.TB, engine *gin.Engine, method, path, token, field, filename string, data []byte, fields map[string]string) *httptest.ResponseRecorder {
	t.Helper()
	req := buildMultipartRequest(t, method, path, field, filename, data, fields)
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	return Serve(engine, req)
}

// WriteFile writes data to rel (slash-separated) under root, creating parent
// directories as needed, and returns the full host path.
func WriteFile(t testing.TB, root, rel string, data []byte) string {
	t.Helper()
	full := filepath.Join(root, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatalf("testkit: mkdir %q: %v", filepath.Dir(full), err)
	}
	if err := os.WriteFile(full, data, 0o644); err != nil {
		t.Fatalf("testkit: write %q: %v", full, err)
	}
	return full
}

// Eventually polls cond every 5ms until it returns true or timeout elapses,
// failing the test if the condition is never met.
func Eventually(t testing.TB, timeout time.Duration, cond func() bool) {
	t.Helper()
	if cond() {
		return
	}
	timer := time.NewTimer(timeout)
	defer timer.Stop()
	ticker := time.NewTicker(5 * time.Millisecond)
	defer ticker.Stop()
	for {
		select {
		case <-ticker.C:
			if cond() {
				return
			}
		case <-timer.C:
			if cond() {
				return
			}
			t.Fatalf("testkit: condition not met within %s", timeout)
			return
		}
	}
}
