package files_test

import (
	"archive/tar"
	"archive/zip"
	"bytes"
	"compress/gzip"
	"encoding/json"
	"image"
	"image/color"
	"image/jpeg"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"testing"

	"golang.org/x/image/bmp"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// writeZipWithBMP writes photos.zip into dir holding one small BMP entry and
// returns the BMP's bytes.
func writeZipWithBMP(t *testing.T, dir string) []byte {
	t.Helper()

	img := image.NewRGBA(image.Rect(0, 0, 4, 4))
	img.Set(1, 1, color.RGBA{R: 255, A: 255})
	var bmpBytes bytes.Buffer
	if err := bmp.Encode(&bmpBytes, img); err != nil {
		t.Fatalf("bmp.Encode: %v", err)
	}

	var archive bytes.Buffer
	zw := zip.NewWriter(&archive)
	w, err := zw.Create("pics/red.bmp")
	if err != nil {
		t.Fatalf("zip Create: %v", err)
	}
	if _, err := w.Write(bmpBytes.Bytes()); err != nil {
		t.Fatalf("zip Write: %v", err)
	}
	if err := zw.Close(); err != nil {
		t.Fatalf("zip Close: %v", err)
	}
	if err := os.WriteFile(filepath.Join(dir, "photos.zip"), archive.Bytes(), 0644); err != nil {
		t.Fatalf("WriteFile: %v", err)
	}
	return bmpBytes.Bytes()
}

// TestDownloadArchiveFile_FormatJPEG covers #1851: a BMP inside a zip comes
// back as a JPEG when the client asks for one, and as its original bytes when
// it does not, on the internal drive and on a device alike (#2644).
func TestDownloadArchiveFile_FormatJPEG(t *testing.T) {
	t.Parallel()
	for _, target := range uploadTargets {
		t.Run(target.name, func(t *testing.T) {
			engine, dir := target.engine(t)
			original := writeZipWithBMP(t, dir)
			base := target.on("/api/v1/files/download-archive-file?filePath=photos.zip&entryPath=pics/red.bmp")

			w := doRequest(engine, http.MethodGet, base+"&format=jpeg", nil, "")
			if w.Code != http.StatusOK {
				t.Fatalf("format=jpeg: got %d: %s", w.Code, w.Body.String())
			}
			if ct := w.Header().Get("Content-Type"); ct != "image/jpeg" {
				t.Errorf("format=jpeg Content-Type: got %q, want image/jpeg", ct)
			}
			if _, err := jpeg.Decode(w.Body); err != nil {
				t.Errorf("format=jpeg body is not a JPEG: %v", err)
			}

			w = doRequest(engine, http.MethodGet, base, nil, "")
			if w.Code != http.StatusOK {
				t.Fatalf("no format: got %d: %s", w.Code, w.Body.String())
			}
			if ct := w.Header().Get("Content-Type"); ct != "application/octet-stream" {
				t.Errorf("no format Content-Type: got %q, want application/octet-stream", ct)
			}
			if !bytes.Equal(w.Body.Bytes(), original) {
				t.Error("no format: body differs from the archived BMP")
			}
		})
	}
}

// An entry inside an archive on a device is read from that device: the
// internal drive's archive of the same name is not consulted, and a drive that
// is not attached is a 404 rather than the internal drive (#2644).
func TestDownloadArchiveFile_ReadsTheNamedDevice(t *testing.T) {
	t.Parallel()
	h := newDeviceUploadHarness(t)
	writeArchive(t, h.usbDir, "bundle.tar.gz", tarGzWith(t, map[string]string{"docs/a.txt": "on the device"}))
	writeArchive(t, h.internalDir, "bundle.tar.gz", tarGzWith(t, map[string]string{"docs/a.txt": "internal"}))

	const url = "/api/v1/files/download-archive-file?filePath=bundle.tar.gz&entryPath=docs/a.txt"
	w := doRequest(h.engine, http.MethodGet, url+"&serial="+testUsbSerial, nil, "")
	if w.Code != http.StatusOK || w.Body.String() != "on the device" {
		t.Errorf("device entry = %d %q, want 200 %q", w.Code, w.Body.String(), "on the device")
	}
	for _, missing := range []string{
		url + "&serial=NOPE",
		"/api/v1/files/download-archive-file?filePath=bundle.tar.gz&entryPath=docs/nope.txt&serial=" + testUsbSerial,
	} {
		if w := doRequest(h.engine, http.MethodGet, missing, nil, ""); w.Code != http.StatusNotFound {
			t.Errorf("GET %s = %d, want 404", missing, w.Code)
		}
	}
}

// An archive on a device extracts on that device, through its namespace, and
// the new folder is announced with the device's serial (#2644).
func TestExtract_ExtractsOnTheNamedDevice(t *testing.T) {
	t.Parallel()
	h := newDeviceUploadHarness(t)
	writeArchive(t, h.usbDir, "in/bundle.tar.gz", tarGzWith(t, map[string]string{
		"docs/a.txt": "a",
		"top.txt":    "top",
	}))

	w := doRequest(h.engine, http.MethodPost, "/api/v1/files/extract?filePath=in/bundle.tar.gz&serial="+testUsbSerial, nil, "")
	if w.Code != http.StatusOK {
		t.Fatalf("extract on the device = %d %s", w.Code, w.Body.String())
	}
	for rel, want := range map[string]string{"in/bundle/docs/a.txt": "a", "in/bundle/top.txt": "top"} {
		got, err := os.ReadFile(filepath.Join(h.usbDir, filepath.FromSlash(rel)))
		if err != nil || string(got) != want {
			t.Errorf("%s = %q, %v; want %q", rel, got, err, want)
		}
	}
	assertAbsent(t, filepath.Join(h.internalDir, "in", "bundle"))
	assertNoStagingDir(t, filepath.Join(h.usbDir, "in"))
	if e := h.nextEvent(t); e.Kind != eventbus.EventNewFolder || e.Path != "in/bundle" || e.DeviceSerial != testUsbSerial {
		t.Errorf("event = %+v, want a new folder in/bundle on %s", e, testUsbSerial)
	}
}

// A device that is not attached is a 404, never the internal drive, and an
// archive that cannot be read is the caller's 400 — both decided from typed
// errors, not by matching message text.
func TestExtract_StatusCodes(t *testing.T) {
	t.Parallel()
	h := newDeviceUploadHarness(t)
	writeArchive(t, h.internalDir, "bundle.zip", []byte("internal"))
	writeArchive(t, h.usbDir, "broken.zip", []byte("not a zip"))
	writeArchive(t, h.usbDir, "notes.txt", []byte("plain"))

	cases := map[string]int{
		"filePath=bundle.zip&serial=NOPE":                     http.StatusNotFound,
		"filePath=missing.zip&serial=" + testUsbSerial:        http.StatusNotFound,
		"filePath=broken.zip&serial=" + testUsbSerial:         http.StatusBadRequest,
		"filePath=notes.txt&serial=" + testUsbSerial:          http.StatusBadRequest,
		"filePath=" + "../escape.zip&serial=" + testUsbSerial: http.StatusNotFound,
	}
	for query, want := range cases {
		if w := doRequest(h.engine, http.MethodPost, "/api/v1/files/extract?"+query, nil, ""); w.Code != want {
			t.Errorf("extract %s = %d %s, want %d", query, w.Code, w.Body.String(), want)
		}
	}
	assertAbsent(t, filepath.Join(h.internalDir, "bundle"))
	assertNoStagingDir(t, h.usbDir)
}

// assertNoStagingDir fails when an extraction left its hidden folder in dir.
func assertNoStagingDir(t *testing.T, dir string) {
	t.Helper()
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	for _, e := range entries {
		if strings.HasPrefix(e.Name(), storageutil.WriteTempPrefix) {
			t.Errorf("%s was left in %s", e.Name(), dir)
		}
	}
}

// A device's archive is listed from that device, in every format, and an
// unattached drive is a 404 (#2644).
func TestListArchive_ListsTheNamedDevice(t *testing.T) {
	t.Parallel()
	h := newDeviceUploadHarness(t)
	writeArchive(t, h.usbDir, "bundle.tar.gz", tarGzWith(t, map[string]string{
		"docs/a.txt": "a",
		"top.txt":    "top",
	}))
	writeArchive(t, h.internalDir, "bundle.tar.gz", tarGzWith(t, map[string]string{"internal.txt": "x"}))

	w := doRequest(h.engine, http.MethodGet, "/api/v1/files/list-archive?filePath=bundle.tar.gz&serial="+testUsbSerial, nil, "")
	if w.Code != http.StatusOK {
		t.Fatalf("list-archive on the device = %d %s", w.Code, w.Body.String())
	}
	var listed []struct {
		Name         string `json:"name"`
		DeviceSerial string `json:"deviceSerial"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &listed); err != nil {
		t.Fatalf("decode: %v: %s", err, w.Body.String())
	}
	var names []string
	for _, e := range listed {
		names = append(names, e.Name)
		if e.DeviceSerial != testUsbSerial {
			t.Errorf("%s carries serial %q, want %q", e.Name, e.DeviceSerial, testUsbSerial)
		}
	}
	if !slices.Equal(names, []string{"docs", "top.txt"}) {
		t.Errorf("listed %v, want the device archive's docs and top.txt", names)
	}

	w = doRequest(h.engine, http.MethodGet, "/api/v1/files/list-archive?filePath=bundle.tar.gz&serial=NOPE", nil, "")
	if w.Code != http.StatusNotFound {
		t.Errorf("list-archive on an unattached device = %d, want 404", w.Code)
	}
}

// An archive that is unsafe to open is a 400 whose message says why, not a
// listing with the bad entry quietly left out, and not a 500 (#2990).
func TestListArchive_RefusesAnEscapingName(t *testing.T) {
	t.Parallel()
	h := newDeviceUploadHarness(t)
	writeArchive(t, h.usbDir, "evil.tar.gz", tarGzWith(t, map[string]string{
		"../evil.txt": "evil",
		"ok.txt":      "ok",
	}))

	w := doRequest(h.engine, http.MethodGet, "/api/v1/files/list-archive?filePath=evil.tar.gz&serial="+testUsbSerial, nil, "")
	if w.Code != http.StatusBadRequest {
		t.Fatalf("list-archive of an archive naming ../evil.txt = %d %s, want 400", w.Code, w.Body.String())
	}
	if !strings.Contains(w.Body.String(), "points outside the archive") {
		t.Errorf("the 400 should say why the archive was refused, got %s", w.Body.String())
	}
}

// writeArchive writes archive bytes at rel under filesDir.
func writeArchive(t *testing.T, filesDir, rel string, data []byte) {
	t.Helper()
	full := filepath.Join(filesDir, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(full, data, 0o644); err != nil {
		t.Fatal(err)
	}
}

// tarGzWith builds a tar.gz of entries, in name order.
func tarGzWith(t *testing.T, entries map[string]string) []byte {
	t.Helper()
	var buf bytes.Buffer
	gw := gzip.NewWriter(&buf)
	tw := tar.NewWriter(gw)
	names := make([]string, 0, len(entries))
	for name := range entries {
		names = append(names, name)
	}
	sort.Strings(names)
	for _, name := range names {
		if err := tw.WriteHeader(&tar.Header{Name: name, Typeflag: tar.TypeReg, Size: int64(len(entries[name])), Mode: 0o644}); err != nil {
			t.Fatal(err)
		}
		if _, err := tw.Write([]byte(entries[name])); err != nil {
			t.Fatal(err)
		}
	}
	if err := tw.Close(); err != nil {
		t.Fatal(err)
	}
	if err := gw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}
