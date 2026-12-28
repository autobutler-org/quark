package files_test

// cspell:ignore descr

import (
	"archive/zip"
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"image"
	"image/png"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/gin-gonic/gin"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/internal/versions"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/docreadutil"
	"github.com/autobutler-org/quark/pkg/util/pptxutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// imageBytes stands in for a picture; nothing on the server decodes it.
const imageBytes = "\x89PNG\r\n\x1a\nfake image"

const docNamespaces = `xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" ` +
	`xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" ` +
	`xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" ` +
	`xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" ` +
	`xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"`

// pictureBody is a heading-less document: a paragraph, then an inline
// picture of word/media/image1.png.
const pictureBody = `<w:p><w:r><w:t>Quarterly report</w:t></w:r></w:p>` +
	`<w:p><w:r><w:drawing><wp:inline><wp:extent cx="6096000" cy="3429000"/><wp:docPr id="1" name="Picture 1" descr="Revenue"/>` +
	`<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic><pic:blipFill>` +
	`<a:blip r:embed="rImg"/></pic:blipFill></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>`

// harness is the previews previewsRouter over a real files directory and a migrated
// database, signed in as a non-admin who can read "shared" and nothing else.
type harness struct {
	engine   *gin.Engine
	filesDir string
}

func newHarness(t *testing.T) harness {
	t.Helper()
	store := testkit.NewTempStorage(t)
	database := dbtest.NewDB(t)
	user := testkit.CreateUser(t, database, "bob")
	testkit.GrantPathAccess(t, database, user.ID, "shared", accessutil.Read)
	engine := testkit.NewTestEngine(
		testkit.WithPrincipal(accessutil.Principal{UserID: user.ID}),
		testkit.WithRouter(files.NewPreviewsRouter(files.PreviewsDeps{
			Database:    database,
			Storage:     store.Service,
			VFSRegistry: store.Registry,
		})),
	)
	return harness{engine: engine, filesDir: store.FilesPath}
}

// writeDocx packages body as a DOCX at rel, with the picture pictureBody
// names and a non-image part in its media folder.
func (h harness) writeDocx(t *testing.T, rel, body string) {
	t.Helper()
	const relNS = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
	parts := map[string]string{
		"[Content_Types].xml": `<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"/>`,
		"_rels/.rels": `<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">` +
			`<Relationship Id="rId1" Type="` + relNS + `/officeDocument" Target="word/document.xml"/></Relationships>`,
		"word/document.xml": `<w:document ` + docNamespaces + `><w:body>` + body + `</w:body></w:document>`,
		"word/_rels/document.xml.rels": `<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">` +
			`<Relationship Id="rImg" Type="` + relNS + `/image" Target="media/image1.png"/></Relationships>`,
		"word/media/image1.png": imageBytes,
		"word/media/readme.txt": "not an image",
	}
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for name, content := range parts {
		w, err := zw.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write([]byte(content)); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	h.writeFile(t, rel, buf.Bytes())
}

func (h harness) writeFile(t *testing.T, rel string, content []byte) {
	t.Helper()
	full := filepath.Join(h.filesDir, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(full, content, 0o644); err != nil {
		t.Fatal(err)
	}
}

func (h harness) get(route string, query map[string]string) *httptest.ResponseRecorder {
	q := url.Values{}
	for k, v := range query {
		q.Set(k, v)
	}
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/api/v1/previews/"+route+"?"+q.Encode(), nil))
	return w
}

// lines decodes an NDJSON body into its objects.
func lines(t *testing.T, body string) []map[string]any {
	t.Helper()
	var out []map[string]any
	sc := bufio.NewScanner(strings.NewReader(body))
	sc.Buffer(nil, 1<<20)
	for sc.Scan() {
		var line map[string]any
		if err := json.Unmarshal(sc.Bytes(), &line); err != nil {
			t.Fatalf("line %q is not JSON: %v", sc.Text(), err)
		}
		out = append(out, line)
	}
	if err := sc.Err(); err != nil {
		t.Fatal(err)
	}
	return out
}

func TestPreviewDocument_StreamsBlocks(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.writeDocx(t, "shared/report.docx", pictureBody)

	w := h.get("document", map[string]string{"filePath": "shared/report.docx"})
	if w.Code != http.StatusOK {
		t.Fatalf("status = %d: %s", w.Code, w.Body.String())
	}
	if ct := w.Header().Get("Content-Type"); ct != docreadutil.NDJSONContentType {
		t.Errorf("Content-Type = %q", ct)
	}
	got := lines(t, w.Body.String())
	if len(got) != 4 {
		t.Fatalf("got %d lines, want meta, paragraph, image, end: %s", len(got), w.Body.String())
	}
	if got[0]["type"] != "meta" || got[0]["format"] != "docx" {
		t.Errorf("first line = %v", got[0])
	}
	if got[2]["type"] != "image" || got[2]["part"] != "word/media/image1.png" || got[2]["alt"] != "Revenue" {
		t.Errorf("image line = %v", got[2])
	}
	if end := got[3]; end["type"] != "end" || end["truncated"] != false || end["words"] != float64(2) {
		t.Errorf("end line = %v", end)
	}
}

func TestPreviewDocument_TruncatedStreamStillEnds(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	body := strings.Repeat(`<w:p><w:r><w:t>x</w:t></w:r></w:p>`, docreadutil.DefaultMaxBlocks+10)
	h.writeDocx(t, "shared/long.docx", body)

	w := h.get("document", map[string]string{"filePath": "shared/long.docx"})
	if w.Code != http.StatusOK {
		t.Fatalf("status = %d: %s", w.Code, w.Body.String())
	}
	got := lines(t, w.Body.String())
	end := got[len(got)-1]
	if end["type"] != "end" || end["truncated"] != true {
		t.Errorf("last line = %v, want an end line marked truncated", end)
	}
	// meta, the admitted blocks, end.
	if len(got) != docreadutil.DefaultMaxBlocks+2 {
		t.Errorf("got %d lines, want %d", len(got), docreadutil.DefaultMaxBlocks+2)
	}
}

func TestPreviewDocument_Refusals(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.writeDocx(t, "other/secret.docx", pictureBody)
	h.writeFile(t, "shared/fake.docx", []byte("this is plain text"))
	h.writeFile(t, "shared/notes.txt", []byte("notes"))

	for name, tc := range map[string]struct {
		filePath string
		want     int
	}{
		"no access":          {"other/secret.docx", http.StatusNotFound},
		"missing":            {"shared/missing.docx", http.StatusNotFound},
		"not what it claims": {"shared/fake.docx", http.StatusBadRequest},
		"not a document":     {"shared/notes.txt", http.StatusBadRequest},
		"no filePath":        {"", http.StatusBadRequest},
	} {
		w := h.get("document", map[string]string{"filePath": tc.filePath})
		if w.Code != tc.want {
			t.Errorf("%s: status = %d, want %d: %s", name, w.Code, tc.want, w.Body.String())
		}
		if ct := w.Header().Get("Content-Type"); strings.Contains(ct, "ndjson") {
			t.Errorf("%s: a refusal was labeled %q", name, ct)
		}
	}
}

func TestGetPart_ServesAMediaImage(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.writeDocx(t, "shared/report.docx", pictureBody)

	w := h.get("part", map[string]string{"filePath": "shared/report.docx", "part": "word/media/image1.png"})
	if w.Code != http.StatusOK {
		t.Fatalf("status = %d: %s", w.Code, w.Body.String())
	}
	if w.Body.String() != imageBytes || w.Header().Get("Content-Type") != "image/png" {
		t.Errorf("served %q as %q", w.Body.String(), w.Header().Get("Content-Type"))
	}
	if w.Header().Get("X-Content-Type-Options") != "nosniff" {
		t.Error("an image part must not be sniffed")
	}
}

func TestGetPart_Refusals(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.writeDocx(t, "shared/report.docx", pictureBody)
	h.writeDocx(t, "other/secret.docx", pictureBody)
	h.writePptx(t, "shared/talk.pptx")
	h.writeOdp(t, "shared/talk.odp", false)
	h.writeOdp(t, "other/secret.odp", false)
	// Every part below is present, so a 404 is the allow-list refusing it.
	h.writePackage(t, "shared/macros.pptm", map[string]string{
		"ppt/vbaProject.bin":   "macros",
		"vbaProject.bin":       "macros",
		"ppt/presentation.xml": "<p:presentation/>",
		"ppt/media/image1.png": "\x89PNG",
	})

	for name, tc := range map[string]struct {
		filePath, part string
		want           int
	}{
		"no access":            {"other/secret.docx", "word/media/image1.png", http.StatusNotFound},
		"traversal":            {"shared/report.docx", "word/media/../document.xml", http.StatusNotFound},
		"traversal out":        {"shared/report.docx", "word/media/../../../../etc/passwd.png", http.StatusNotFound},
		"absolute":             {"shared/report.docx", "/word/media/image1.png", http.StatusNotFound},
		"non-media part":       {"shared/report.docx", "word/document.xml", http.StatusNotFound},
		"package relationship": {"shared/report.docx", "_rels/.rels", http.StatusNotFound},
		"non-image in media":   {"shared/report.docx", "word/media/readme.txt", http.StatusNotFound},
		"absent image":         {"shared/report.docx", "word/media/image9.png", http.StatusNotFound},
		"no part":              {"shared/report.docx", "", http.StatusBadRequest},
		"pptx slide":           {"shared/talk.pptx", "ppt/slides/slide1.xml", http.StatusNotFound},
		"pptx macros":          {"shared/macros.pptm", "ppt/vbaProject.bin", http.StatusNotFound},
		"pptx root macros":     {"shared/macros.pptm", "vbaProject.bin", http.StatusNotFound},
		"pptx traversal":       {"shared/macros.pptm", "ppt/media/../presentation.xml", http.StatusNotFound},
		"odp no access":        {"other/secret.odp", "Pictures/slide1.png", http.StatusNotFound},
		"odp content":          {"shared/talk.odp", "content.xml", http.StatusNotFound},
		"odp manifest":         {"shared/talk.odp", "META-INF/manifest.xml", http.StatusNotFound},
		"odp traversal":        {"shared/talk.odp", "Pictures/../content.xml", http.StatusNotFound},
		"odp non-image":        {"shared/talk.odp", "Pictures/readme.txt", http.StatusNotFound},
		"odp svg":              {"shared/talk.odp", "Pictures/icon.svg", http.StatusNotFound},
		"odp absent image":     {"shared/talk.odp", "Pictures/missing.png", http.StatusNotFound},
		"odp wrong media dir":  {"shared/talk.odp", "ppt/media/image1.png", http.StatusNotFound},
	} {
		w := h.get("part", map[string]string{"filePath": tc.filePath, "part": tc.part})
		if w.Code != tc.want {
			t.Errorf("%s: status = %d, want %d: %s", name, w.Code, tc.want, w.Body.String())
		}
	}
}

// writePackage writes parts as a zip at rel.
func (h harness) writePackage(t *testing.T, rel string, parts map[string]string) {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for name, content := range parts {
		w, err := zw.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write([]byte(content)); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	h.writeFile(t, rel, buf.Bytes())
}

func TestGetProperties_EachFormat(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.writePackage(t, "shared/a.docx", map[string]string{
		"docProps/core.xml": `<coreProperties><title>Report</title><creator>Ada</creator></coreProperties>`,
		"docProps/app.xml":  `<Properties><Application>Word</Application><Pages>3</Pages><Words>40</Words></Properties>`,
	})
	h.writePackage(t, "shared/a.odt", map[string]string{
		"meta.xml": `<document-meta><meta><title>Notes</title><document-statistic page-count="2" word-count="9"/></meta></document-meta>`,
	})
	h.writeFile(t, "shared/a.rtf", []byte(`{\rtf1{\info{\title Memo}\nofpages5}}`))

	for file, want := range map[string]map[string]any{
		"shared/a.docx": {"title": "Report", "author": "Ada", "application": "Word", "pages": float64(3), "words": float64(40)},
		"shared/a.odt":  {"title": "Notes", "pages": float64(2), "words": float64(9)},
		"shared/a.rtf":  {"title": "Memo", "pages": float64(5)},
	} {
		w := h.get("properties", map[string]string{"filePath": file})
		if w.Code != http.StatusOK {
			t.Fatalf("%s: status = %d: %s", file, w.Code, w.Body.String())
		}
		var body map[string]any
		if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
			t.Fatalf("%s: %v: %s", file, err, w.Body.String())
		}
		if body["countsSource"] != "saved" {
			t.Errorf("%s: countsSource = %v", file, body["countsSource"])
		}
		for k, v := range want {
			if body[k] != v {
				t.Errorf("%s: %s = %v, want %v (%v)", file, k, body[k], v, body)
			}
		}
	}
}

func TestGetProperties_Refusals(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.writePackage(t, "other/secret.docx", map[string]string{"docProps/core.xml": `<a><title>x</title></a>`})
	h.writeFile(t, "shared/fake.docx", []byte("this is plain text"))
	h.writeFile(t, "shared/notes.txt", []byte("notes"))
	h.writePackage(t, "shared/huge.docx", map[string]string{
		"docProps/core.xml": "<a>" + strings.Repeat("x", 2<<20) + "</a>",
	})

	for name, tc := range map[string]struct {
		filePath string
		want     int
	}{
		"no access":          {"other/secret.docx", http.StatusNotFound},
		"missing":            {"shared/missing.docx", http.StatusNotFound},
		"not what it claims": {"shared/fake.docx", http.StatusBadRequest},
		"not a document":     {"shared/notes.txt", http.StatusBadRequest},
		"oversize metadata":  {"shared/huge.docx", http.StatusBadRequest},
		"no filePath":        {"", http.StatusBadRequest},
	} {
		w := h.get("properties", map[string]string{"filePath": tc.filePath})
		if w.Code != tc.want {
			t.Errorf("%s: status = %d, want %d: %s", name, w.Code, tc.want, w.Body.String())
		}
	}
}

// snapshotThenReplace keeps name's content as a named version, then
// replaces the live file with replacement, so a read that reaches the live
// file shows the replacement. It returns the version's id.
func snapshotThenReplace(t *testing.T, root string, registry vfs.Registry, store *versions.Store, name string, replacement []byte) string {
	t.Helper()
	fsys, err := vfs.FilesFS(registry, "")
	if err != nil {
		t.Fatal(err)
	}
	res, err := store.Snapshot(versions.SnapshotParams{
		Ctx: context.Background(), FS: fsys, Path: name, Kind: versions.KindNamed, Label: "first",
	})
	if err != nil {
		t.Fatalf("snapshot: %v", err)
	}
	if err := os.WriteFile(filepath.Join(root, name), replacement, 0o600); err != nil {
		t.Fatal(err)
	}
	return res.Version.ID
}

func TestPreviewDocumentReadsAVersion(t *testing.T) {
	t.Parallel()
	root, registry := newDocumentFixture(t, documentParts(helloBody))
	store := versions.NewStore(versions.NewStoreParams{})
	id := snapshotThenReplace(t, root, registry, store, "report.docx", nil)
	seedParts(t, root, "report.docx", map[string]string{"word/media/image1.png": "new picture"})
	source := files.DocumentSource{Registry: registry, FilePath: "report.docx", Versions: store, Version: id}

	var out bytes.Buffer
	if _, err := files.PreviewDocument(files.PreviewDocumentParams{
		Ctx: context.Background(), Source: source, Out: &out,
	}); err != nil {
		t.Fatalf("PreviewDocument: %v", err)
	}
	if !strings.Contains(out.String(), "Hello there world") {
		t.Errorf("stream = %q, want the version's text", out.String())
	}

	part, err := files.OpenDocumentPart(files.OpenDocumentPartParams{
		Ctx: context.Background(), Source: source, Part: "word/media/image1.png",
	})
	if err != nil {
		t.Fatalf("open the version's picture: %v", err)
	}
	body, err := io.ReadAll(part.Reader)
	if closeErr := part.Close(); err != nil || closeErr != nil {
		t.Fatalf("read %v, close %v", err, closeErr)
	}
	if string(body) != pngBytes {
		t.Errorf("picture = %q, want the version's", body)
	}
}

func TestPreviewSlidesReadsAVersion(t *testing.T) {
	t.Parallel()
	root, registry := newSlidesFixture(t)
	store := versions.NewStore(versions.NewStoreParams{})
	id := snapshotThenReplace(t, root, registry, store, "talk.pptx", []byte("not a presentation any more"))

	var out bytes.Buffer
	result, err := files.PreviewSlides(files.PreviewSlidesParams{
		Ctx:    context.Background(),
		Source: files.DocumentSource{Registry: registry, FilePath: "talk.pptx", Versions: store, Version: id},
		Out:    &out,
	})
	if err != nil {
		t.Fatalf("preview the version: %v", err)
	}
	if result.Slides != 2 {
		t.Errorf("slides = %d, want the version's 2", result.Slides)
	}
}

func TestPreviewVersionRefusals(t *testing.T) {
	t.Parallel()
	_, registry := newDocumentFixture(t, documentParts(helloBody))
	store := versions.NewStore(versions.NewStoreParams{})
	preview := func(source files.DocumentSource) error {
		_, err := files.PreviewDocument(files.PreviewDocumentParams{
			Ctx: context.Background(), Source: source, Out: io.Discard,
		})
		return err
	}

	var unsupported *files.UnsupportedError
	if err := preview(files.DocumentSource{
		Registry: registry, FilePath: "report.docx", Serial: "usb1", Versions: store, Version: "20260101T000000Z-abcdef",
	}); !errors.As(err, &unsupported) {
		t.Errorf("a version on a removable drive: err = %v, want UnsupportedError", err)
	}
	if err := preview(files.DocumentSource{
		Registry: registry, FilePath: "report.docx", Versions: store, Version: "../../etc/passwd",
	}); !errors.Is(err, versions.ErrInvalidID) {
		t.Errorf("a malformed id: err = %v, want ErrInvalidID", err)
	}
}

// qsheetRows decodes a one-tab .qsheet body into its tab name and rows.
func qsheetRows(t *testing.T, body []byte) (string, [][]string) {
	t.Helper()
	var doc struct {
		Tabs []struct {
			Name string `json:"name"`
			Data struct {
				Rows [][]string `json:"rows"`
			} `json:"data"`
		} `json:"tabs"`
	}
	if err := json.Unmarshal(body, &doc); err != nil {
		t.Fatalf("not a .qsheet: %v: %s", err, body)
	}
	if len(doc.Tabs) != 1 {
		t.Fatalf("got %d tabs, want 1: %s", len(doc.Tabs), body)
	}
	return doc.Tabs[0].Name, doc.Tabs[0].Data.Rows
}

func TestPreviewSheet_StreamsQsheetAndWritesNothing(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	seedParts(t, h.filesDir, "shared/budget.xlsx", workbookParts())

	w := h.get("sheet", map[string]string{"filePath": "shared/budget.xlsx"})
	if w.Code != http.StatusOK {
		t.Fatalf("status = %d: %s", w.Code, w.Body.String())
	}
	if ct := w.Header().Get("Content-Type"); ct != "application/json" {
		t.Errorf("Content-Type = %q", ct)
	}
	if got := w.Header().Get("X-Content-Type-Options"); got != "nosniff" {
		t.Errorf("X-Content-Type-Options = %q, want nosniff", got)
	}
	name, rows := qsheetRows(t, w.Body.Bytes())
	if name != "Ledger" || len(rows) != 2 || rows[0][0] != "Item" || rows[1][0] != "Coffee" {
		t.Errorf("tab %q rows %v, want Ledger with Item, Coffee", name, rows)
	}

	entries, err := os.ReadDir(filepath.Join(h.filesDir, "shared"))
	if err != nil {
		t.Fatal(err)
	}
	if len(entries) != 1 {
		var names []string
		for _, e := range entries {
			names = append(names, e.Name())
		}
		t.Errorf("shared holds %v, want only the workbook", names)
	}
}

func TestPreviewSheet_Refusals(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	seedParts(t, h.filesDir, "other/secret.xlsx", workbookParts())
	h.writeFile(t, "shared/fake.xlsx", []byte("this is plain text"))
	h.writeDocx(t, "shared/report.docx", pictureBody)

	for name, tc := range map[string]struct {
		filePath string
		want     int
	}{
		"no access":          {"other/secret.xlsx", http.StatusNotFound},
		"missing":            {"shared/missing.xlsx", http.StatusNotFound},
		"not what it claims": {"shared/fake.xlsx", http.StatusBadRequest},
		"not a workbook":     {"shared/report.docx", http.StatusBadRequest},
		"no filePath":        {"", http.StatusBadRequest},
	} {
		w := h.get("sheet", map[string]string{"filePath": tc.filePath})
		if w.Code != tc.want {
			t.Errorf("%s: status = %d, want %d: %s", name, w.Code, tc.want, w.Body.String())
		}
	}
}

func TestPreviewSheetReadsAVersion(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	seedWorkbook(t, root, "budget.xlsx")
	fsys, err := vfstest.NewLocalVFS(root, "files")
	if err != nil {
		t.Fatal(err)
	}
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: "files", MountPath: "/"}, fsys); err != nil {
		t.Fatal(err)
	}
	store := versions.NewStore(versions.NewStoreParams{})
	id := snapshotThenReplace(t, root, registry, store, "budget.xlsx", []byte("not a workbook any more"))

	var out bytes.Buffer
	result, err := files.PreviewSheet(files.PreviewSheetParams{
		Ctx:    context.Background(),
		Source: files.DocumentSource{Registry: registry, FilePath: "budget.xlsx", Versions: store, Version: id},
		Out:    &out,
	})
	if err != nil {
		t.Fatalf("preview the version: %v", err)
	}
	if result.Tabs != 1 || result.Rows != 2 {
		t.Errorf("result = %+v, want the version's 1 tab and 2 rows", result)
	}
	if _, rows := qsheetRows(t, out.Bytes()); len(rows) != 2 || rows[1][0] != "Coffee" {
		t.Errorf("rows = %v, want the version's", rows)
	}
}

const odpTestXMLNS = `xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" ` +
	`xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" ` +
	`xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" ` +
	`xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" ` +
	`xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0" ` +
	`xmlns:xlink="http://www.w3.org/1999/xlink" ` +
	`xmlns:presentation="urn:oasis:names:tc:opendocument:xmlns:presentation:1.0" ` +
	`xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0"`

// buildOdpBytes builds a minimal .odp zip archive with the given pages XML,
// optional extra manifest entries, and optional extra zip parts.
func buildOdpBytes(t *testing.T, pagesXML, extraManifest string, extraParts map[string][]byte) []byte {
	t.Helper()
	const mime = "application/vnd.oasis.opendocument.presentation"
	styles := `<?xml version="1.0" encoding="UTF-8"?><office:document-styles ` + odpTestXMLNS + `>` +
		`<office:automatic-styles><style:page-layout style:name="PM1">` +
		`<style:page-layout-properties fo:page-width="28cm" fo:page-height="15.75cm"/></style:page-layout></office:automatic-styles>` +
		`<office:master-styles><style:master-page style:name="Default" style:page-layout-name="PM1"/></office:master-styles>` +
		`</office:document-styles>`
	content := `<?xml version="1.0" encoding="UTF-8"?><office:document-content ` + odpTestXMLNS + `>` +
		`<office:body><office:presentation>` + pagesXML + `</office:presentation></office:body></office:document-content>`
	manifest := `<?xml version="1.0" encoding="UTF-8"?>` +
		`<manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0">` +
		`<manifest:file-entry manifest:full-path="/" manifest:media-type="` + mime + `"/>` +
		extraManifest + `</manifest:manifest>`

	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for _, entry := range []struct {
		name string
		body []byte
	}{
		{"mimetype", []byte(mime)},
		{"META-INF/manifest.xml", []byte(manifest)},
		{"styles.xml", []byte(styles)},
		{"content.xml", []byte(content)},
	} {
		w, err := zw.Create(entry.name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write(entry.body); err != nil {
			t.Fatal(err)
		}
	}
	for name, body := range extraParts {
		w, err := zw.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write(body); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// writeOdp writes a two-slide .odp at rel: slide 1 carries Pictures/slide1.png,
// and slide 2 carries speaker notes and an embedded object that yields one
// import warning when withWarning is true.
func (h harness) writeOdp(t *testing.T, rel string, withWarning bool) {
	t.Helper()
	var pic bytes.Buffer
	if err := png.Encode(&pic, image.NewGray(image.Rect(0, 0, 2, 2))); err != nil {
		t.Fatal(err)
	}
	slide2Inner := `<presentation:notes><draw:frame presentation:class="notes" svg:width="5cm" svg:height="5cm">` +
		`<draw:text-box><text:p>Thanks</text:p></draw:text-box></draw:frame></presentation:notes>`
	if withWarning {
		slide2Inner = `<draw:frame svg:width="5cm" svg:height="5cm"><draw:object xlink:href="./Object 1"/></draw:frame>` + slide2Inner
	}
	pages := `<draw:page draw:name="p1" draw:master-page-name="Default">` +
		`<draw:frame svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="4cm">` +
		`<draw:image xlink:href="Pictures/slide1.png"/></draw:frame></draw:page>` +
		`<draw:page draw:name="p2" draw:master-page-name="Default">` + slide2Inner + `</draw:page>`
	h.writeFile(t, rel, buildOdpBytes(t, pages, "", map[string][]byte{
		"Pictures/slide1.png": pic.Bytes(),
		"Pictures/photo.jpg":  []byte("\xff\xd8\xff\xe0jpeg"),
		"Pictures/anim.gif":   []byte("GIF89a\x01\x00"),
		"Pictures/hero.webp":  []byte("RIFF\x00\x00\x00\x00WEBP"),
		"Pictures/readme.txt": []byte("not an image"),
		"Pictures/icon.svg":   []byte("<svg/>"),
	}))
}

// writePptx exports a one-slide deck showing one picture as a .pptx at rel.
func (h harness) writePptx(t *testing.T, rel string) {
	t.Helper()
	var pic bytes.Buffer
	if err := png.Encode(&pic, image.NewGray(image.Rect(0, 0, 2, 2))); err != nil {
		t.Fatal(err)
	}
	const deck = `{"schemaVersion":1,"title":"Talk","slides":[{"id":"s1","elements":[` +
		`{"id":"a","type":"image","frame":{"x":0,"y":0,"width":10,"height":10},"source":"dog.png"}]}]}`
	var out bytes.Buffer
	if _, err := pptxutil.ExportQslide(pptxutil.ExportQslideParams{
		Source: strings.NewReader(deck),
		Out:    &out,
		OpenImage: func(string) (io.ReadCloser, int64, error) {
			return io.NopCloser(bytes.NewReader(pic.Bytes())), int64(pic.Len()), nil
		},
	}); err != nil {
		t.Fatal(err)
	}
	h.writeFile(t, rel, out.Bytes())
}

func TestPreviewSlides_StreamsQslideWithPartReferences(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.writePptx(t, "shared/talk.pptx")

	w := h.get("slides", map[string]string{"filePath": "shared/talk.pptx"})
	if w.Code != http.StatusOK {
		t.Fatalf("status = %d: %s", w.Code, w.Body.String())
	}
	if ct := w.Header().Get("Content-Type"); ct != "application/json" {
		t.Errorf("Content-Type = %q", ct)
	}
	if got := w.Header().Get("X-Quark-Import-Warnings"); got != "0" {
		t.Errorf("warnings header = %q, want 0", got)
	}
	if got := w.Header().Get("X-Content-Type-Options"); got != "nosniff" {
		t.Errorf("X-Content-Type-Options = %q, want nosniff", got)
	}
	var deck struct {
		Slides []struct{ Elements []struct{ Source string } }
	}
	if err := json.Unmarshal(w.Body.Bytes(), &deck); err != nil {
		t.Fatalf("not JSON: %v: %s", err, w.Body.String())
	}
	if len(deck.Slides) != 1 || len(deck.Slides[0].Elements) != 1 {
		t.Fatalf("deck = %s", w.Body.String())
	}
	source := deck.Slides[0].Elements[0].Source
	part, ok := strings.CutPrefix(source, "part:")
	if !ok {
		t.Fatalf("picture source = %q, want a part: reference", source)
	}

	img := h.get("part", map[string]string{"filePath": "shared/talk.pptx", "part": part})
	if img.Code != http.StatusOK || img.Header().Get("Content-Type") != "image/png" {
		t.Errorf("part %q: status %d, %q", part, img.Code, img.Header().Get("Content-Type"))
	}
}

func TestPreviewSlides_StreamsOdpWithPartReferencesAndWarnings(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.writeOdp(t, "shared/talk.odp", true)

	w := h.get("slides", map[string]string{"filePath": "shared/talk.odp"})
	if w.Code != http.StatusOK {
		t.Fatalf("status = %d: %s", w.Code, w.Body.String())
	}
	if ct := w.Header().Get("Content-Type"); ct != "application/json" {
		t.Errorf("Content-Type = %q", ct)
	}
	if got := w.Header().Get("X-Quark-Import-Warnings"); got != "1" {
		t.Errorf("warnings header = %q, want 1", got)
	}
	if got := w.Header().Get("X-Content-Type-Options"); got != "nosniff" {
		t.Errorf("X-Content-Type-Options = %q, want nosniff", got)
	}
	var deck struct {
		Slides []struct {
			Elements []struct{ Source string }
			Notes    string
		}
	}
	if err := json.Unmarshal(w.Body.Bytes(), &deck); err != nil {
		t.Fatalf("not JSON: %v: %s", err, w.Body.String())
	}
	if len(deck.Slides) != 2 || len(deck.Slides[0].Elements) != 1 || deck.Slides[1].Notes != "Thanks" {
		t.Fatalf("deck = %s", w.Body.String())
	}
	source := deck.Slides[0].Elements[0].Source
	if source != "part:Pictures/slide1.png" {
		t.Fatalf("picture source = %q, want part:Pictures/slide1.png", source)
	}

	for part, wantType := range map[string]string{
		"Pictures/slide1.png": "image/png",
		"Pictures/photo.jpg":  "image/jpeg",
		"Pictures/anim.gif":   "image/gif",
		"Pictures/hero.webp":  "image/webp",
	} {
		img := h.get("part", map[string]string{"filePath": "shared/talk.odp", "part": part})
		if img.Code != http.StatusOK || img.Header().Get("Content-Type") != wantType {
			t.Errorf("part %q: status %d, %q, want %q", part, img.Code, img.Header().Get("Content-Type"), wantType)
		}
	}
}

func TestPreviewSlides_Refusals(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.writePptx(t, "other/secret.pptx")
	h.writeOdp(t, "other/secret.odp", false)
	h.writeFile(t, "shared/fake.pptx", []byte("this is plain text"))
	h.writeFile(t, "shared/fake.odp", []byte("this is plain text"))
	h.writeFile(t, "shared/encrypted.odp", buildOdpBytes(
		t,
		`<draw:page draw:name="p1" draw:master-page-name="Default"/>`,
		`<manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"><manifest:encryption-data/></manifest:file-entry>`,
		nil,
	))
	h.writeDocx(t, "shared/report.docx", pictureBody)

	for name, tc := range map[string]struct {
		filePath string
		want     int
	}{
		"no access":              {"other/secret.pptx", http.StatusNotFound},
		"no access odp":          {"other/secret.odp", http.StatusNotFound},
		"missing":                {"shared/missing.pptx", http.StatusNotFound},
		"missing odp":            {"shared/missing.odp", http.StatusNotFound},
		"not what it claims":     {"shared/fake.pptx", http.StatusBadRequest},
		"not what it claims odp": {"shared/fake.odp", http.StatusBadRequest},
		"encrypted odp":          {"shared/encrypted.odp", http.StatusBadRequest},
		"not a presentation":     {"shared/report.docx", http.StatusBadRequest},
		"no filePath":            {"", http.StatusBadRequest},
	} {
		w := h.get("slides", map[string]string{"filePath": tc.filePath})
		if w.Code != tc.want {
			t.Errorf("%s: status = %d, want %d: %s", name, w.Code, tc.want, w.Body.String())
		}
	}

	enc := h.get("slides", map[string]string{"filePath": "shared/encrypted.odp"})
	if !strings.Contains(enc.Body.String(), "encrypted") {
		t.Errorf("encrypted odp body = %q, want a readable encrypted message", enc.Body.String())
	}
}
