package v0_files_test

import (
	"archive/zip"
	"bytes"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"

	v0_files "github.com/autobutler-org/quark/internal/server/api/v0/files"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/zipselectionutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
	"github.com/bep/imagemeta"
	"github.com/gin-gonic/gin"
)

// stripEngine serves the files router over a LocalVFS holding the GPS
// fixtures, as a browser download through a token when viaToken is set. It
// has no database, so an account's choice reads as the defaults: location
// removed, camera details kept.
func stripEngine(t *testing.T, viaToken bool) (*gin.Engine, string) {
	t.Helper()
	dir := t.TempDir()
	localVFS, err := vfstest.NewLocalVFS(dir, "files")
	if err != nil {
		t.Fatal(err)
	}
	reg := vfs.NewRegistry()
	if err := reg.Register(vfs.Namespace{ID: "files"}, localVFS); err != nil {
		t.Fatal(err)
	}
	mountPoint := t.TempDir()
	if err := os.MkdirAll(filepath.Join(mountPoint, "quark", "data", "files"), 0o755); err != nil {
		t.Fatal(err)
	}
	deps := v0_files.Deps{
		EventBus:    eventbus.New(),
		Storage:     storageutil.NewStorageService(&fakeDetector{mountPoint: mountPoint}),
		VFSRegistry: reg,
	}

	for _, name := range []string{"gps.jpg", "gps.png"} {
		b, err := os.ReadFile(filepath.Join("testdata", name))
		if err != nil {
			t.Fatal(err)
		}
		writeAt(t, dir, "trip/"+name, string(b))
	}
	// A HEIC the stripper cannot rewrite yet; its bytes only need to be
	// recognizably the same.
	writeAt(t, dir, "trip/phone.heic", "\x00\x00\x00\x18ftyp"+"heic heic bytes with GPS inside")
	return selectionEngine(deps, viaToken), dir
}

func fixture(t *testing.T, name string) []byte {
	t.Helper()
	b, err := os.ReadFile(filepath.Join("testdata", name))
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func hasGPS(t *testing.T, b []byte, format imagemeta.ImageFormat) bool {
	t.Helper()
	data, err := photoutil.DecodeExif(bytes.NewReader(b), format)
	if err != nil {
		t.Fatalf("DecodeExif: %v", err)
	}
	return data != nil && data.HasGPS
}

func get(engine *gin.Engine, target string, header ...string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(http.MethodGet, target, nil)
	for i := 0; i+1 < len(header); i += 2 {
		req.Header.Set(header[i], header[i+1])
	}
	w := httptest.NewRecorder()
	engine.ServeHTTP(w, req)
	return w
}

// assertStoredUnchanged fails when a download wrote to the stored fixture.
func assertStoredUnchanged(t *testing.T, dir string) {
	t.Helper()
	for _, name := range []string{"gps.jpg", "gps.png"} {
		stored, err := os.ReadFile(filepath.Join(dir, "trip", name))
		if err != nil {
			t.Fatal(err)
		}
		if !bytes.Equal(stored, fixture(t, name)) {
			t.Errorf("stored %s changed", name)
		}
	}
}

func TestDownload_StripLocationRemovesGPS(t *testing.T) {
	engine, dir := stripEngine(t, false)
	for name, format := range map[string]imagemeta.ImageFormat{"gps.jpg": imagemeta.JPEG, "gps.png": imagemeta.PNG} {
		t.Run(name, func(t *testing.T) {
			w := get(engine, "/api/v0/files/download?stripLocation=true&filePath=trip/"+name)
			if w.Code != http.StatusOK {
				t.Fatalf("status %d: %s", w.Code, w.Body.String())
			}
			if got := w.Header().Get(fileutil.MetadataRemovedHeader); got != "true" {
				t.Errorf("%s = %q, want true", fileutil.MetadataRemovedHeader, got)
			}
			if hasGPS(t, w.Body.Bytes(), format) {
				t.Error("downloaded copy still has GPS")
			}
			if w.Body.Len() != len(fixture(t, name)) {
				t.Errorf("copy is %d bytes, stored %d", w.Body.Len(), len(fixture(t, name)))
			}
		})
	}
	assertStoredUnchanged(t, dir)
}

// The app reads files through the same endpoint to show and edit them. With
// no choice in the request and no token, it gets the stored bytes.
func TestDownload_NoChoiceOutsideATokenIsByteIdentical(t *testing.T) {
	engine, _ := stripEngine(t, false)
	for _, query := range []string{"", "&stripLocation=false"} {
		w := get(engine, "/api/v0/files/download?filePath=trip/gps.jpg"+query)
		if !bytes.Equal(w.Body.Bytes(), fixture(t, "gps.jpg")) {
			t.Errorf("query %q: download differs from the stored file", query)
		}
		if got := w.Header().Get(fileutil.MetadataRemovedHeader); got != "" {
			t.Errorf("query %q: %s = %q, want none", query, fileutil.MetadataRemovedHeader, got)
		}
	}
}

// A browser saving through a download token is a copy leaving the Quark, so
// it follows the account setting, on by default.
func TestDownload_TokenDownloadStripsByDefault(t *testing.T) {
	engine, dir := stripEngine(t, true)
	w := get(engine, "/api/v0/files/download?filePath=trip/gps.jpg")
	if w.Code != http.StatusOK {
		t.Fatalf("status %d", w.Code)
	}
	if hasGPS(t, w.Body.Bytes(), imagemeta.JPEG) {
		t.Error("a token download kept GPS by default")
	}
	w = get(engine, "/api/v0/files/download?stripLocation=false&filePath=trip/gps.jpg")
	if !bytes.Equal(w.Body.Bytes(), fixture(t, "gps.jpg")) {
		t.Error("stripLocation=false did not give the stored bytes")
	}
	assertStoredUnchanged(t, dir)
}

func TestDownload_StrippedCopyServesRanges(t *testing.T) {
	engine, _ := stripEngine(t, false)
	full := get(engine, "/api/v0/files/download?stripLocation=true&filePath=trip/gps.jpg").Body.Bytes()
	// 10-400 crosses the EXIF and XMP segments the strip rewrote.
	w := get(engine, "/api/v0/files/download?stripLocation=true&filePath=trip/gps.jpg", "Range", "bytes=10-400")
	if w.Code != http.StatusPartialContent {
		t.Fatalf("status %d, want 206", w.Code)
	}
	if !bytes.Equal(w.Body.Bytes(), full[10:401]) {
		t.Error("ranged bytes differ from the same range of the whole stripped copy")
	}
}

func TestDownload_UnsupportedTypeGoesOutUnchangedAndSaysSo(t *testing.T) {
	engine, _ := stripEngine(t, false)
	w := get(engine, "/api/v0/files/download?stripLocation=true&filePath=trip/phone.heic")
	if w.Code != http.StatusOK {
		t.Fatalf("status %d", w.Code)
	}
	if got := w.Header().Get(fileutil.MetadataRemovedHeader); got != "false" {
		t.Errorf("%s = %q, want false", fileutil.MetadataRemovedHeader, got)
	}
	if !strings.Contains(w.Body.String(), "heic bytes with GPS inside") {
		t.Error("HEIC body changed")
	}
}

func TestDownload_StripChoiceMustBeABoolean(t *testing.T) {
	engine, _ := stripEngine(t, false)
	if w := get(engine, "/api/v0/files/download?stripLocation=yes&filePath=trip/gps.jpg"); w.Code != http.StatusBadRequest {
		t.Errorf("status %d, want 400", w.Code)
	}
}

// zipFiles reads an archive's entries with their declared sizes.
func zipFiles(t *testing.T, body []byte) map[string]*zip.File {
	t.Helper()
	zr, err := zip.NewReader(bytes.NewReader(body), int64(len(body)))
	if err != nil {
		t.Fatalf("not a zip: %v", err)
	}
	files := map[string]*zip.File{}
	for _, f := range zr.File {
		files[f.Name] = f
	}
	return files
}

func readEntry(t *testing.T, f *zip.File) []byte {
	t.Helper()
	rc, err := f.Open()
	if err != nil {
		t.Fatal(err)
	}
	defer rc.Close()
	b, err := io.ReadAll(rc)
	if err != nil {
		t.Fatalf("read %s: %v", f.Name, err)
	}
	return b
}

// assertStrippedZip checks a zip of the fixtures: each photo stripped at its
// stored size, and the HEIC named in the notice.
func assertStrippedZip(t *testing.T, files map[string]*zip.File, prefix string) {
	t.Helper()
	for name, format := range map[string]imagemeta.ImageFormat{"gps.jpg": imagemeta.JPEG, "gps.png": imagemeta.PNG} {
		f := files[prefix+name]
		if f == nil {
			t.Fatalf("no %s in the zip", prefix+name)
		}
		if f.UncompressedSize64 != uint64(len(fixture(t, name))) {
			t.Errorf("%s declared %d bytes, stored %d", name, f.UncompressedSize64, len(fixture(t, name)))
		}
		// Reading through the zip reader checks the CRC and the size.
		if hasGPS(t, readEntry(t, f), format) {
			t.Errorf("%s in the zip still has GPS", name)
		}
	}
	notice := files[fileutil.StripNoticeName]
	if notice == nil {
		t.Fatalf("no %s naming the HEIC", fileutil.StripNoticeName)
	}
	if text := string(readEntry(t, notice)); !strings.Contains(text, "phone.heic") || strings.Contains(text, "gps.jpg") {
		t.Errorf("notice: %q", text)
	}
}

func TestDownloadFolder_StripsPhotosByDefault(t *testing.T) {
	engine, dir := stripEngine(t, false)
	w := get(engine, "/api/v0/files/download?filePath=trip")
	if w.Code != http.StatusOK {
		t.Fatalf("status %d", w.Code)
	}
	assertStrippedZip(t, zipFiles(t, w.Body.Bytes()), "trip/")
	assertStoredUnchanged(t, dir)
}

func TestDownloadFolder_KeepsLocationWhenAsked(t *testing.T) {
	engine, _ := stripEngine(t, false)
	files := zipFiles(t, get(engine, "/api/v0/files/download?stripLocation=false&filePath=trip").Body.Bytes())
	if !bytes.Equal(readEntry(t, files["trip/gps.jpg"]), fixture(t, "gps.jpg")) {
		t.Error("stripLocation=false changed the photo")
	}
	if files[fileutil.StripNoticeName] != nil {
		t.Error("a zip that strips nothing has a notice")
	}
}

func TestDownloadSelection_StripsPhotosByDefault(t *testing.T) {
	engine, dir := stripEngine(t, true)
	paths := []zipselectionutil.Path{
		{FilePath: "trip/gps.jpg"}, {FilePath: "trip/gps.png"}, {FilePath: "trip/phone.heic"},
	}
	w := postSelection(t, engine, "?filePath="+url.QueryEscape(zipselectionutil.SelectionKey(paths)), paths)
	if w.Code != http.StatusOK {
		t.Fatalf("status %d: %s", w.Code, w.Body.String())
	}
	assertStrippedZip(t, zipFiles(t, w.Body.Bytes()), "")
	assertStoredUnchanged(t, dir)
}
