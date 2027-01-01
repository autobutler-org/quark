package files_test

// cspell:ignore docx qdoc

import (
	"archive/zip"
	"bytes"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// writeQdoc seeds a one-line .qdoc at rel under filesDir.
func writeQdoc(t *testing.T, filesDir, rel string) {
	t.Helper()
	full := filepath.Join(filesDir, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(full, []byte(`{"ops":[{"insert":"Hello\n"}]}`), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestExportDocument_StreamsADownload(t *testing.T) {
	t.Parallel()
	h := newAccessHarness(t, true)
	writeQdoc(t, h.filesDir, "notes/Trip.qdoc")

	for ext, contentType := range map[string]string{
		"docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
		"txt":  "text/plain; charset=utf-8",
		"md":   "text/markdown; charset=utf-8",
		"html": "text/html; charset=utf-8",
	} {
		w := h.get("/api/v1/files/export/" + ext + "?filePath=notes/Trip.qdoc")
		if w.Code != http.StatusOK {
			t.Fatalf("%s export = %d: %s", ext, w.Code, w.Body.String())
		}
		if got := w.Header().Get("Content-Type"); got != contentType {
			t.Errorf("%s Content-Type = %q", ext, got)
		}
		if got := w.Header().Get("Content-Disposition"); got != "attachment; filename=Trip."+ext {
			t.Errorf("%s Content-Disposition = %q", ext, got)
		}
		switch ext {
		case "txt", "md":
			if got := w.Body.String(); got != "Hello\n" {
				t.Errorf("%s = %q", ext, got)
			}
			continue
		case "html":
			body := w.Body.String()
			if !strings.Contains(body, "<title>Trip</title>") || !strings.Contains(body, "<p>Hello</p>") {
				t.Errorf("page = %s", body)
			}
			continue
		}
		zr, err := zip.NewReader(bytes.NewReader(w.Body.Bytes()), int64(w.Body.Len()))
		if err != nil {
			t.Fatalf("the export is not a package: %v", err)
		}
		if _, err := zr.Open("word/document.xml"); err != nil {
			t.Error(err)
		}
	}
	if got, want := h.names(t, "notes"), []string{"Trip.qdoc"}; !slices.Equal(got, want) {
		t.Errorf("folder after export = %v, want %v", got, want)
	}
}

func TestExportDocument_RejectsBadRequests(t *testing.T) {
	t.Parallel()
	h := newAccessHarness(t, true)
	writeFixture(t, h.filesDir, "notes.txt")
	writeFixture(t, h.filesDir, "Broken.qdoc")

	for _, ext := range []string{"docx", "txt", "md", "html"} {
		route := "/api/v1/files/export/" + ext
		bad := map[string]*httptest.ResponseRecorder{
			ext + " no path":     h.get(route),
			ext + " not a qdoc":  h.get(route + "?filePath=notes.txt"),
			ext + " broken qdoc": h.get(route + "?filePath=Broken.qdoc"),
		}
		expectCodes(t, http.StatusBadRequest, bad)
		expectCodes(t, http.StatusNotFound, map[string]*httptest.ResponseRecorder{
			ext + " missing": h.get(route + "?filePath=Missing.qdoc"),
		})
		for name, w := range bad {
			if got := w.Header().Get("Content-Type"); !strings.HasPrefix(got, "application/json") {
				t.Errorf("%s: Content-Type = %q", name, got)
			}
		}
	}
}

func TestExportDocument_NeedsOnlyReadAccess(t *testing.T) {
	t.Parallel()
	h := newAccessHarness(t, false)
	writeQdoc(t, h.filesDir, "shared/Trip.qdoc")
	writeQdoc(t, h.filesDir, "other/Trip.qdoc")
	h.grant(t, "shared", accessutil.Read)

	for _, ext := range []string{"docx", "md", "html"} {
		if w := h.get("/api/v1/files/export/" + ext + "?filePath=shared/Trip.qdoc"); w.Code != http.StatusOK {
			t.Fatalf("%s export in a read share = %d: %s", ext, w.Code, w.Body.String())
		}
		expectCodes(t, http.StatusNotFound, map[string]*httptest.ResponseRecorder{
			ext + " no share": h.get("/api/v1/files/export/" + ext + "?filePath=other/Trip.qdoc"),
		})
	}
}
