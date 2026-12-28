package books_test

// cspell:ignore epubutil moby oebps rootfile rootfiles idref itemref ishmael reflowable

import (
	"archive/zip"
	"bufio"
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/gin-gonic/gin"
)

const mobyDick = "../../datalinks/example/data/files/books/moby-dick.epub"

// readerHarness is the books router over a real files directory and a
// migrated database, asked as whichever principal the test sets.
type readerHarness struct {
	t         *testing.T
	engine    *gin.Engine
	filesDir  string
	database  *db.DatabaseSqlc
	principal accessutil.Principal
}

func newReaderHarness(t *testing.T) *readerHarness {
	t.Helper()
	store := testkit.NewTempStorage(t)
	h := &readerHarness{t: t, filesDir: store.FilesPath, database: dbtest.NewDB(t), principal: accessutil.System}
	h.engine = testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return h.principal }),
		testkit.WithRouter(books.NewRouter(books.Deps{
			Database:    h.database,
			IOSemaphore: iosemutil.New(),
			Storage:     store.Service,
			VFSRegistry: store.Registry,
		})),
	)
	return h
}

// write puts data at rel under the files directory.
func (h *readerHarness) write(rel string, data []byte) {
	h.t.Helper()
	full := filepath.Join(h.filesDir, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		h.t.Fatal(err)
	}
	if err := os.WriteFile(full, data, 0o644); err != nil {
		h.t.Fatal(err)
	}
}

// user makes an account with the app grants and a read share on readable.
func (h *readerHarness) user(name, readable string, apps ...string) accessutil.Principal {
	h.t.Helper()
	ctx := context.Background()
	u, err := h.database.Queries.CreateUser(ctx, db.CreateUserParams{Username: name, PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		h.t.Fatal(err)
	}
	for _, app := range apps {
		if err := h.database.Queries.InsertUserAppGrant(ctx, db.InsertUserAppGrantParams{UserID: u.ID, AppID: app}); err != nil {
			h.t.Fatal(err)
		}
	}
	if readable != "" {
		if err := h.database.Queries.SetUserPathAccess(ctx, db.SetUserPathAccessParams{
			RelPath: readable,
			UserID:  sql.NullInt64{Int64: u.ID, Valid: true},
			Level:   accessutil.Read.String(),
		}); err != nil {
			h.t.Fatal(err)
		}
	}
	return accessutil.Principal{UserID: u.ID}
}

func (h *readerHarness) get(route string, query ...string) *httptest.ResponseRecorder {
	h.t.Helper()
	q := url.Values{}
	for i := 0; i+1 < len(query); i += 2 {
		q.Set(query[i], query[i+1])
	}
	return testkit.DoGet(h.engine, "/api/v1/books/"+route+"?"+q.Encode())
}

func (h *readerHarness) manifest(path string) books.ManifestJSON {
	h.t.Helper()
	w := h.get("manifest", "path", path)
	var m books.ManifestJSON
	if err := json.Unmarshal(w.Body.Bytes(), &m); w.Code != http.StatusOK || err != nil {
		h.t.Fatalf("manifest = %d %s: %v", w.Code, w.Body.String(), err)
	}
	return m
}

// refusal asserts a 422 carrying code.
func refusal(t *testing.T, w *httptest.ResponseRecorder, code books.RefusalCode) {
	t.Helper()
	var r books.RefusalJSON
	if err := json.Unmarshal(w.Body.Bytes(), &r); w.Code != http.StatusUnprocessableEntity || err != nil || r.Code != code || r.Error == "" {
		t.Errorf("got %d %s, want 422 with code %s", w.Code, w.Body.String(), code)
	}
}

func readFixture(t *testing.T) []byte {
	t.Helper()
	data, err := os.ReadFile(mobyDick)
	if err != nil {
		t.Fatal(err)
	}
	return data
}

// smallEPUB is a one-chapter EPUB with a PNG cover, a stylesheet and an SVG;
// opfMeta goes in its metadata and extra are more entries.
func smallEPUB(t *testing.T, opfMeta string, extra ...string) []byte {
	t.Helper()
	parts := append([]string{
		"META-INF/container.xml", `<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>` +
			`<rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`,
		"OEBPS/content.opf", `<package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">` +
			`<dc:title>Small</dc:title>` + opfMeta + `</metadata><manifest>` +
			`<item id="c" href="ch.xhtml" media-type="application/xhtml+xml"/>` +
			`<item id="i" href="cover.png" media-type="image/png" properties="cover-image"/>` +
			`<item id="s" href="map.svg" media-type="image/svg+xml"/>` +
			`<item id="css" href="a.css" media-type="text/css"/>` +
			`</manifest><spine><itemref idref="c"/></spine></package>`,
		"OEBPS/ch.xhtml", `<html xmlns="http://www.w3.org/1999/xhtml"><body><p>Hello.</p></body></html>`,
		"OEBPS/cover.png", "\x89PNG fake",
		"OEBPS/map.svg", `<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>`,
		"OEBPS/a.css", "p{}",
	}, extra...)
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for i := 0; i+1 < len(parts); i += 2 {
		w, err := zw.Create(parts[i])
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write([]byte(parts[i+1])); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func TestReaderMobyDick(t *testing.T) {
	t.Parallel()
	h := newReaderHarness(t)
	h.write("library/moby-dick.epub", readFixture(t))

	m := h.manifest("library/moby-dick.epub")
	if m.Metadata.Title != "Moby Dick; Or, The Whale" || len(m.Metadata.Authors) != 1 || m.Metadata.Authors[0].Name != "Herman Melville" {
		t.Errorf("metadata %+v", m.Metadata)
	}
	if len(m.Spine) != 12 || m.Spine[1].Part != "OEBPS/2911959719467954004_2701-h-0.htm.xhtml" || m.Spine[1].Size != 146250 || !m.Spine[1].Linear {
		t.Errorf("spine %+v", m.Spine)
	}
	if len(m.Contents) < 100 || m.Contents[0].Spine != 1 {
		t.Errorf("%d contents entries, first %+v", len(m.Contents), m.Contents[0])
	}
	if m.Layout != "reflowable" || !m.HasCover || m.Cover != "OEBPS/6851685268238662402_2701-cover.png" || m.Unreadable != nil {
		t.Errorf("layout %q cover %v %q unreadable %+v", m.Layout, m.HasCover, m.Cover, m.Unreadable)
	}

	// The first chapter is the cover page: the cover picture, then the end.
	w := h.get("chapter", "path", "library/moby-dick.epub", "index", "0")
	if w.Code != http.StatusOK || w.Header().Get("Content-Type") != "application/x-ndjson" || w.Header().Get("X-Content-Type-Options") != "nosniff" {
		t.Fatalf("chapter 0 = %d %v", w.Code, w.Header())
	}
	type line struct {
		Type string `json:"type"`
		Part string `json:"part"`
	}
	var lines []line
	sc := bufio.NewScanner(w.Body)
	for sc.Scan() {
		var l line
		if err := json.Unmarshal(sc.Bytes(), &l); err != nil {
			t.Fatalf("line %d: %v", len(lines), err)
		}
		lines = append(lines, l)
	}
	if len(lines) < 3 || lines[0].Type != "meta" || lines[1].Type != "image" || lines[1].Part != m.Cover || lines[len(lines)-1].Type != "end" {
		t.Errorf("chapter 0 lines %+v", lines)
	}
	w = h.get("chapter", "path", "library/moby-dick.epub", "index", "1")
	if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), "Call me Ishmael") {
		t.Errorf("chapter 1 = %d, %d bytes", w.Code, w.Body.Len())
	}

	// The cover the chapter names is a picture the reader can fetch.
	w = h.get("part", "path", "library/moby-dick.epub", "part", m.Cover)
	if w.Code != http.StatusOK || w.Body.Len() != 70103 || !strings.HasPrefix(w.Body.String(), "\x89PNG") {
		t.Fatalf("cover = %d, %d bytes", w.Code, w.Body.Len())
	}
	for header, want := range map[string]string{
		"Content-Type":            "image/png",
		"X-Content-Type-Options":  "nosniff",
		"Content-Security-Policy": "default-src 'none'; sandbox",
	} {
		if got := w.Header().Get(header); got != want {
			t.Errorf("%s = %q, want %q", header, got, want)
		}
	}

	for name, tc := range map[string]struct {
		query []string
		code  int
	}{
		"a chapter past the spine": {[]string{"path", "library/moby-dick.epub", "index", "12"}, http.StatusNotFound},
		"a negative chapter":       {[]string{"path", "library/moby-dick.epub", "index", "-1"}, http.StatusBadRequest},
		"no chapter":               {[]string{"path", "library/moby-dick.epub"}, http.StatusBadRequest},
		"no path":                  {[]string{"index", "0"}, http.StatusBadRequest},
		"a PDF":                    {[]string{"path", "library/a.pdf", "index", "0"}, http.StatusBadRequest},
		"a missing book":           {[]string{"path", "library/gone.epub", "index", "0"}, http.StatusNotFound},
	} {
		if w := h.get("chapter", tc.query...); w.Code != tc.code {
			t.Errorf("%s = %d %s, want %d", name, w.Code, w.Body.String(), tc.code)
		}
	}
}

// Only a raster picture the manifest lists is served; the zip's other
// entries, an SVG that could run script among them, are not.
func TestReaderPartRefusesWhatIsNotAPicture(t *testing.T) {
	t.Parallel()
	h := newReaderHarness(t)
	h.write("small.epub", smallEPUB(t, ""))

	if w := h.get("part", "path", "small.epub", "part", "OEBPS/cover.png"); w.Code != http.StatusOK || w.Body.String() != "\x89PNG fake" {
		t.Errorf("cover = %d %q", w.Code, w.Body.String())
	}
	for _, part := range []string{"OEBPS/map.svg", "OEBPS/a.css", "OEBPS/ch.xhtml", "OEBPS/content.opf", "META-INF/container.xml", "../small.epub"} {
		w := h.get("part", "path", "small.epub", "part", part)
		if w.Code != http.StatusNotFound || strings.Contains(w.Body.String(), "<") {
			t.Errorf("%s = %d %q, want 404", part, w.Code, w.Body.String())
		}
	}
	if w := h.get("part", "path", "small.epub"); w.Code != http.StatusBadRequest {
		t.Errorf("no part = %d", w.Code)
	}
}

func TestReaderRefusesABookTheCallerCannotRead(t *testing.T) {
	t.Parallel()
	h := newReaderHarness(t)
	h.write("shared/small.epub", smallEPUB(t, ""))
	h.write("private/small.epub", smallEPUB(t, ""))

	routes := []struct {
		route string
		query []string
	}{
		{"manifest", nil},
		{"chapter", []string{"index", "0"}},
		{"part", []string{"part", "OEBPS/cover.png"}},
	}
	ask := func(path string, want int) {
		t.Helper()
		for _, r := range routes {
			if w := h.get(r.route, append([]string{"path", path}, r.query...)...); w.Code != want {
				t.Errorf("%s %s = %d %s, want %d", r.route, path, w.Code, w.Body.String(), want)
			}
		}
	}

	// An account granted Books and not Files reads the books shared with
	// it, and nothing else.
	h.principal = h.user("reader", "shared", authutil.AppBooks)
	ask("shared/small.epub", http.StatusOK)
	ask("private/small.epub", http.StatusNotFound)

	// An account whose apps do not open books reads none, shared or not.
	h.principal = h.user("writer", "shared", authutil.AppDocs)
	ask("shared/small.epub", http.StatusNotFound)

	h.principal = h.user("filer", "shared", authutil.AppFiles)
	ask("shared/small.epub", http.StatusOK)
}

func TestReaderProtectedAndFixedLayoutBooks(t *testing.T) {
	t.Parallel()
	h := newReaderHarness(t)
	h.write("protected.epub", smallEPUB(t, "", "META-INF/rights.xml", "<rights/>"))
	h.write("fixed.epub", smallEPUB(t, `<meta property="rendition:layout">pre-paginated</meta>`))

	for path, code := range map[string]books.RefusalCode{
		"protected.epub": books.RefusalProtected,
		"fixed.epub":     books.RefusalFixedLayout,
	} {
		// The manifest still says what the book is, and why it cannot be
		// read.
		m := h.manifest(path)
		if m.Metadata.Title != "Small" || m.Unreadable == nil || m.Unreadable.Code != code {
			t.Errorf("%s manifest %+v", path, m)
		}
		refusal(t, h.get("chapter", "path", path, "index", "0"), code)
	}
	refusal(t, h.get("part", "path", "protected.epub", "part", "OEBPS/cover.png"), books.RefusalProtected)
	if w := h.get("part", "path", "fixed.epub", "part", "OEBPS/cover.png"); w.Code != http.StatusOK {
		t.Errorf("a fixed-layout book's cover = %d", w.Code)
	}
}

func TestReaderUnreadableFiles(t *testing.T) {
	t.Parallel()
	h := newReaderHarness(t)
	data := readFixture(t)
	h.write("truncated.epub", data[:len(data)/2])
	h.write("text.epub", []byte("not a zip"))

	for _, path := range []string{"truncated.epub", "text.epub"} {
		refusal(t, h.get("manifest", "path", path), books.RefusalMalformed)
		refusal(t, h.get("chapter", "path", path, "index", "0"), books.RefusalMalformed)
	}
}

// A book on a drive that is not plugged in answers the 404 the viewer reads
// as a disconnected drive (#3981).
func TestReaderUnpluggedDrive(t *testing.T) {
	t.Parallel()
	h := newReaderHarness(t)
	w := h.get("manifest", "path", "moby-dick.epub", "serial", "GONE")
	var body struct {
		Error string `json:"error"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &body); w.Code != http.StatusNotFound || err != nil || body.Error != "storage device not found" {
		t.Errorf("unplugged = %d %s", w.Code, w.Body.String())
	}
}
