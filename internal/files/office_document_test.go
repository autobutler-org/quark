package files_test

// cspell:ignore dcterms fonttbl Msftedit nofchars

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"

	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// writeDocx packages a one-paragraph DOCX holding a table at rel.
func writeDocx(t *testing.T, filesDir, rel string) {
	t.Helper()
	const relNS = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
	full := filepath.Join(filesDir, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatal(err)
	}
	f, err := os.Create(full)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	zw := zip.NewWriter(f)
	for name, content := range map[string]string{
		"_rels/.rels": `<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">` +
			`<Relationship Id="rId1" Type="` + relNS + `/officeDocument" Target="word/document.xml"/></Relationships>`,
		"word/document.xml": `<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>` +
			`<w:p><w:r><w:t>Minutes of the meeting</w:t></w:r></w:p>` +
			`<w:tbl><w:tr><w:tc><w:p><w:r><w:t>a</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>b</w:t></w:r></w:p></w:tc></w:tr></w:tbl>` +
			`</w:body></w:document>`,
	} {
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
}

func TestConvertDocument_WritesAQdocTheCallerOwns(t *testing.T) {
	t.Parallel()
	h := newAccessHarness(t, false)
	writeDocx(t, h.filesDir, "shared/minutes.docx")
	h.grant(t, "shared", accessutil.Write)

	w := h.post("/api/v1/files/convert/document?filePath=shared/minutes.docx")
	if w.Code != http.StatusOK {
		t.Fatalf("convert = %d: %s", w.Code, w.Body.String())
	}
	var got files.ConvertDocumentJSON
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	if got.Path != "shared/minutes.qdoc" || got.Truncated || got.Words != 6 {
		t.Errorf("response = %+v", got)
	}
	if len(got.Warnings) != 1 || !strings.Contains(got.Warnings[0], "table") {
		t.Errorf("warnings = %q, want the flattened table named", got.Warnings)
	}
	raw, err := os.ReadFile(filepath.Join(h.filesDir, "shared", "minutes.qdoc"))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(raw), "Minutes of the meeting") || !strings.Contains(string(raw), `{"insert":"\t"}`) {
		t.Errorf(".qdoc = %s", raw)
	}
	if lv := h.levels(t)["shared/minutes.qdoc"]; lv != "owner" {
		t.Errorf("level of the new .qdoc = %q, want owner", lv)
	}

	expectCodes(t, http.StatusConflict, map[string]*httptest.ResponseRecorder{
		"again": h.post("/api/v1/files/convert/document?filePath=shared/minutes.docx"),
	})
	expectCodes(t, http.StatusOK, map[string]*httptest.ResponseRecorder{
		"overwrite": h.post("/api/v1/files/convert/document?filePath=shared/minutes.docx&overwrite=true"),
	})
}

func TestConvertDocument_Refusals(t *testing.T) {
	t.Parallel()
	h := newAccessHarness(t, false)
	writeDocx(t, h.filesDir, "shared/minutes.docx")
	writeDocx(t, h.filesDir, "other/secret.docx")
	writeFixture(t, h.filesDir, "shared/fake.docx")
	h.grant(t, "shared", accessutil.Read)

	expectCodes(t, http.StatusForbidden, map[string]*httptest.ResponseRecorder{
		"read-only share": h.post("/api/v1/files/convert/document?filePath=shared/minutes.docx"),
	})
	expectCodes(t, http.StatusNotFound, map[string]*httptest.ResponseRecorder{
		"no access": h.post("/api/v1/files/convert/document?filePath=other/secret.docx"),
	})
	h.grant(t, "shared", accessutil.Write)
	expectCodes(t, http.StatusBadRequest, map[string]*httptest.ResponseRecorder{
		"not what it claims": h.post("/api/v1/files/convert/document?filePath=shared/fake.docx"),
		"no filePath":        h.post("/api/v1/files/convert/document"),
	})
	for _, rel := range []string{"shared/minutes.qdoc", "shared/fake.qdoc", "other/secret.qdoc"} {
		if _, err := os.Stat(filepath.Join(h.filesDir, filepath.FromSlash(rel))); !os.IsNotExist(err) {
			t.Errorf("a refused conversion wrote %s", rel)
		}
	}
}

func TestConvertDocument_ConcurrentConversionsDoNotCollide(t *testing.T) {
	t.Parallel()
	h := newAccessHarness(t, false)
	writeDocx(t, h.filesDir, "shared/minutes.docx")
	h.grant(t, "shared", accessutil.Write)

	const workers = 6
	codes := make([]int, workers)
	var wg sync.WaitGroup
	for i := range workers {
		wg.Add(1)
		go func() {
			defer wg.Done()
			w := h.post("/api/v1/files/convert/document?filePath=shared/minutes.docx&overwrite=true")
			codes[i] = w.Code
		}()
	}
	wg.Wait()

	for i, code := range codes {
		if code != http.StatusOK {
			t.Errorf("worker %d returned status %d, want 200", i, code)
		}
	}
	entries, err := os.ReadDir(filepath.Join(h.filesDir, "shared"))
	if err != nil {
		t.Fatal(err)
	}
	for _, e := range entries {
		if strings.HasPrefix(e.Name(), storageutil.WriteTempPrefix) || strings.HasSuffix(e.Name(), ".converting") {
			t.Errorf("leftover conversion temp: %s", e.Name())
		}
	}
}

// pngBytes stands in for an image part; nothing here decodes it.
const pngBytes = "\x89PNG\r\n\x1a\nnot really"

// documentParts is a one-paragraph DOCX with one image in its media folder
// and a non-image part beside it.
func documentParts(body string) map[string]string {
	const rels = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
	return map[string]string{
		"[Content_Types].xml": `<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"/>`,
		"_rels/.rels": `<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">` +
			`<Relationship Id="rId1" Type="` + rels + `/officeDocument" Target="word/document.xml"/></Relationships>`,
		"word/document.xml": `<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>` +
			body + `</w:body></w:document>`,
		"word/_rels/document.xml.rels": `<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"/>`,
		"word/media/image1.png":        pngBytes,
		"word/media/notes.txt":         "not an image",
	}
}

const helloBody = `<w:p><w:r><w:t>Hello there world</w:t></w:r></w:p>`

// newDocumentFixture is a files namespace holding report.docx.
func newDocumentFixture(t *testing.T, parts map[string]string) (string, vfs.Registry) {
	t.Helper()
	root := t.TempDir()
	seedParts(t, root, "report.docx", parts)
	fsys, err := vfstest.NewLocalVFS(root, "files")
	if err != nil {
		t.Fatal(err)
	}
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: "files", MountPath: "/"}, fsys); err != nil {
		t.Fatal(err)
	}
	return root, registry
}

func convertDocumentParams(registry vfs.Registry) files.ConvertDocumentParams {
	return files.ConvertDocumentParams{
		Ctx:      context.Background(),
		Registry: registry,
		EventBus: eventbus.New(),
		FilePath: "report.docx",
	}
}

func TestConvertDocumentToQdocWritesASiblingDoc(t *testing.T) {
	t.Parallel()
	root, registry := newDocumentFixture(t, documentParts(helloBody))

	result, err := files.ConvertDocumentToQdoc(convertDocumentParams(registry))
	if err != nil {
		t.Fatalf("ConvertDocumentToQdoc: %v", err)
	}
	if result.Path != "report.qdoc" || result.Replaced || result.Words != 3 {
		t.Errorf("result = %+v, want report.qdoc, new, 3 words", result)
	}
	raw, err := os.ReadFile(filepath.Join(root, "report.qdoc"))
	if err != nil {
		t.Fatal(err)
	}
	var delta struct {
		Ops []struct {
			Insert string `json:"insert"`
		} `json:"ops"`
	}
	if err := json.Unmarshal(raw, &delta); err != nil {
		t.Fatalf("not a Delta: %v\n%s", err, raw)
	}
	var text strings.Builder
	for _, op := range delta.Ops {
		text.WriteString(op.Insert)
	}
	if text.String() != "Hello there world\n" {
		t.Errorf("text = %q", text.String())
	}
	if got := leftovers(t, root); len(got) != 0 {
		t.Errorf("left behind %v", got)
	}
}

func TestConvertDocumentToQdocRefusesToClobberUnlessAsked(t *testing.T) {
	t.Parallel()
	root, registry := newDocumentFixture(t, documentParts(helloBody))
	existing := filepath.Join(root, "report.qdoc")
	if err := os.WriteFile(existing, []byte(`{"ops":[{"insert":"mine\n"}]}`), 0o600); err != nil {
		t.Fatal(err)
	}

	_, err := files.ConvertDocumentToQdoc(convertDocumentParams(registry))
	if !errors.Is(err, vfs.ErrConflict) {
		t.Fatalf("err = %v, want a conflict", err)
	}
	if raw, _ := os.ReadFile(existing); !strings.Contains(string(raw), "mine") {
		t.Fatal("a refused conversion changed the existing .qdoc")
	}

	params := convertDocumentParams(registry)
	params.Overwrite = true
	result, err := files.ConvertDocumentToQdoc(params)
	if err != nil || !result.Replaced {
		t.Fatalf("overwrite = %+v, %v; want replaced", result, err)
	}
	if raw, _ := os.ReadFile(existing); !strings.Contains(string(raw), "Hello") {
		t.Errorf("overwrite left %s", raw)
	}
}

func TestConvertDocumentToQdocRejectsOtherExtensions(t *testing.T) {
	t.Parallel()
	_, registry := newDocumentFixture(t, documentParts(helloBody))
	params := convertDocumentParams(registry)
	params.FilePath = "notes.txt"
	var unsupported *files.UnsupportedError
	if _, err := files.ConvertDocumentToQdoc(params); !errors.As(err, &unsupported) {
		t.Errorf("err = %v, want UnsupportedError", err)
	}
}

func TestConvertDocumentToQdocLeavesNothingBehindWhenTheDocumentIsBroken(t *testing.T) {
	t.Parallel()
	root, registry := newDocumentFixture(t, documentParts(`<w:p><w:r><w:t>unclosed`))

	_, err := files.ConvertDocumentToQdoc(convertDocumentParams(registry))
	var unsupported *files.UnsupportedError
	if !errors.As(err, &unsupported) {
		t.Fatalf("err = %v, want UnsupportedError", err)
	}
	if _, err := os.Stat(filepath.Join(root, "report.qdoc")); !os.IsNotExist(err) {
		t.Error("a failed conversion wrote report.qdoc")
	}
	if got := leftovers(t, root); len(got) != 0 {
		t.Errorf("left behind %v", got)
	}
}

func TestPreviewDocumentStreamsBlocks(t *testing.T) {
	t.Parallel()
	_, registry := newDocumentFixture(t, documentParts(helloBody))
	var out bytes.Buffer

	result, err := files.PreviewDocument(files.PreviewDocumentParams{
		Ctx: context.Background(), Source: files.DocumentSource{Registry: registry, FilePath: "report.docx"}, Out: &out,
	})
	if err != nil {
		t.Fatalf("PreviewDocument: %v", err)
	}
	if result {
		t.Error("a one-line document came back truncated")
	}
	lines := strings.Split(strings.TrimSpace(out.String()), "\n")
	if len(lines) != 3 || !strings.Contains(lines[0], `"type":"meta"`) ||
		!strings.Contains(lines[1], "Hello there world") || !strings.Contains(lines[2], `"type":"end"`) {
		t.Errorf("stream = %q", lines)
	}
}

func TestPreviewDocumentWritesNothingForAFileThatIsNotADocument(t *testing.T) {
	t.Parallel()
	root, registry := newDocumentFixture(t, documentParts(helloBody))
	if err := os.WriteFile(filepath.Join(root, "fake.docx"), []byte("plain text"), 0o600); err != nil {
		t.Fatal(err)
	}
	var out bytes.Buffer

	_, err := files.PreviewDocument(files.PreviewDocumentParams{
		Ctx: context.Background(), Source: files.DocumentSource{Registry: registry, FilePath: "fake.docx"}, Out: &out,
	})
	var unsupported *files.UnsupportedError
	if !errors.As(err, &unsupported) {
		t.Errorf("err = %v, want UnsupportedError", err)
	}
	if out.Len() != 0 {
		t.Errorf("wrote %q before failing", out.String())
	}
}

func TestOpenDocumentPart(t *testing.T) {
	t.Parallel()
	_, registry := newDocumentFixture(t, documentParts(helloBody))
	open := func(part string) (files.OpenDocumentPartResult, error) {
		return files.OpenDocumentPart(files.OpenDocumentPartParams{
			Ctx: context.Background(), Source: files.DocumentSource{Registry: registry, FilePath: "report.docx"}, Part: part,
		})
	}

	got, err := open("word/media/image1.png")
	if err != nil {
		t.Fatalf("open the image: %v", err)
	}
	body, err := io.ReadAll(got.Reader)
	if closeErr := got.Close(); err != nil || closeErr != nil {
		t.Fatalf("read %v, close %v", err, closeErr)
	}
	if string(body) != pngBytes || got.ContentType != "image/png" {
		t.Errorf("served %q as %s", body, got.ContentType)
	}

	for _, part := range []string{
		"word/document.xml",               // not in the media folder
		"word/media/notes.txt",            // not an image
		"word/media/missing.png",          // not in the package
		"word/media/../document.xml",      // climbs out
		"word/media/../../etc/passwd.png", // climbs out of the package
		"/word/media/image1.png",          // absolute
		"word\\media\\image1.png",         // backslashes
		"word/media/",                     // the folder itself
		"",
	} {
		var notFound *files.NotFoundError
		if _, err := open(part); !errors.As(err, &notFound) {
			t.Errorf("part %q: err = %v, want NotFoundError", part, err)
		}
	}
}

func TestOpenDocumentPartServesODTPictures(t *testing.T) {
	t.Parallel()
	root, registry := newDocumentFixture(t, documentParts(helloBody))
	seedParts(t, root, "notes.odt", map[string]string{
		"mimetype":         "application/vnd.oasis.opendocument.text",
		"content.xml":      "<office:document-content/>",
		"Pictures/a.png":   pngBytes,
		"Pictures/a.svg":   "<svg/>",
		"word/media/b.png": pngBytes,
	})
	open := func(part string) (files.OpenDocumentPartResult, error) {
		return files.OpenDocumentPart(files.OpenDocumentPartParams{
			Ctx: context.Background(), Source: files.DocumentSource{Registry: registry, FilePath: "notes.odt"}, Part: part,
		})
	}

	got, err := open("Pictures/a.png")
	if err != nil {
		t.Fatalf("open the picture: %v", err)
	}
	if err := got.Close(); err != nil || got.ContentType != "image/png" {
		t.Errorf("content type %q, close %v", got.ContentType, err)
	}
	for _, part := range []string{"content.xml", "Pictures/a.svg", "word/media/b.png"} {
		var notFound *files.NotFoundError
		if _, err := open(part); !errors.As(err, &notFound) {
			t.Errorf("part %q: err = %v, want NotFoundError", part, err)
		}
	}
}

func zipOf(t *testing.T, parts map[string]string) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for name, body := range parts {
		w, err := zw.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write([]byte(body)); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func extract(t *testing.T, name string, data []byte) (files.Properties, error) {
	t.Helper()
	res, err := files.Extract(files.ExtractParams{
		Source: bytes.NewReader(data), Size: int64(len(data)), Name: name,
	})
	return res.Properties, err
}

func TestExtract_OOXML(t *testing.T) {
	t.Parallel()
	data := zipOf(t, map[string]string{
		"docProps/core.xml": `<cp:coreProperties xmlns:cp="c" xmlns:dc="d" xmlns:dcterms="t">` +
			`<dc:title>Quarterly</dc:title><dc:creator>Ada</dc:creator><dc:subject>Money</dc:subject>` +
			`<dcterms:created>2024-03-01T10:00:00Z</dcterms:created><dcterms:modified>2024-03-02T11:30:00Z</dcterms:modified>` +
			`</cp:coreProperties>`,
		"docProps/app.xml": `<Properties xmlns="a" xmlns:vt="v"><Application>Microsoft Office Word</Application>` +
			`<Pages>7</Pages><Words>1200</Words><Characters>6400</Characters><Slides>12</Slides>` +
			`<HeadingPairs><vt:vector size="4" baseType="variant"><vt:variant><vt:lpstr>Worksheets</vt:lpstr></vt:variant>` +
			`<vt:variant><vt:i4>3</vt:i4></vt:variant></vt:vector></HeadingPairs></Properties>`,
	})
	got, err := extract(t, "report.docx", data)
	if err != nil {
		t.Fatal(err)
	}
	want := files.Properties{
		Title: "Quarterly", Author: "Ada", Subject: "Money",
		Created: "2024-03-01T10:00:00Z", Modified: "2024-03-02T11:30:00Z",
		Application: "Microsoft Office Word", Pages: 7, Words: 1200, Characters: 6400, Slides: 12, Sheets: 3,
		CountsSource: "saved",
	}
	if got != want {
		t.Errorf("got %+v, want %+v", got, want)
	}
}

func TestExtract_OOXMLWithoutMetadataIsEmpty(t *testing.T) {
	t.Parallel()
	for _, name := range []string{"a.docx", "a.pptx", "a.xlsx"} {
		got, err := extract(t, name, zipOf(t, map[string]string{"word/document.xml": "<x/>"}))
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		if got != (files.Properties{CountsSource: "saved"}) {
			t.Errorf("%s: got %+v, want only countsSource", name, got)
		}
	}
}

func TestExtract_OOXMLOddValues(t *testing.T) {
	t.Parallel()
	data := zipOf(t, map[string]string{
		"docProps/core.xml": `<coreProperties><created>last tuesday</created><title>  padded  </title></coreProperties>`,
		"docProps/app.xml":  `<Properties><Pages>-4</Pages><Words>many</Words></Properties>`,
	})
	got, err := extract(t, "odd.docx", data)
	if err != nil {
		t.Fatal(err)
	}
	if got.Title != "padded" || got.Created != "last tuesday" || got.Pages != 0 || got.Words != 0 {
		t.Errorf("got %+v", got)
	}
}

func TestExtract_ODF(t *testing.T) {
	t.Parallel()
	meta := func(stat string) string {
		return `<office:document-meta xmlns:office="o" xmlns:meta="m" xmlns:dc="d"><office:meta>` +
			`<dc:title>Notes</dc:title><dc:subject>S</dc:subject><meta:initial-creator>Grace</meta:initial-creator>` +
			`<dc:creator>Someone Else</dc:creator><meta:creation-date>2023-01-05T08:00:00.5</meta:creation-date>` +
			`<dc:date>2023-02-06T09:00:00</dc:date><meta:generator>LibreOffice/7.6</meta:generator>` +
			`<meta:document-statistic ` + stat + `/></office:meta></office:document-meta>`
	}
	const stat = `meta:page-count="4" meta:word-count="300" meta:character-count="1500" meta:table-count="2"`
	for name, want := range map[string]files.Properties{
		"a.odt": {Pages: 4},
		"a.odp": {Slides: 4},
		"a.ods": {Sheets: 2},
	} {
		got, err := extract(t, name, zipOf(t, map[string]string{"meta.xml": meta(stat)}))
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		want.Title, want.Subject, want.Author = "Notes", "S", "Grace"
		want.Created, want.Modified = "2023-01-05T08:00:00Z", "2023-02-06T09:00:00Z"
		want.Application, want.Words, want.Characters, want.CountsSource = "LibreOffice/7.6", 300, 1500, "saved"
		if got != want {
			t.Errorf("%s: got %+v, want %+v", name, got, want)
		}
	}
}

func TestExtract_ODFFallsBackToLastModifierAndToEmpty(t *testing.T) {
	t.Parallel()
	got, err := extract(t, "a.odt", zipOf(t, map[string]string{
		"meta.xml": `<document-meta><meta><creator>Only Me</creator></meta></document-meta>`,
	}))
	if err != nil || got.Author != "Only Me" {
		t.Errorf("got %+v, %v", got, err)
	}
	got, err = extract(t, "a.odt", zipOf(t, map[string]string{"content.xml": "<x/>"}))
	if err != nil || got != (files.Properties{CountsSource: "saved"}) {
		t.Errorf("got %+v, %v", got, err)
	}
}

func TestExtract_RTF(t *testing.T) {
	t.Parallel()
	rtf := `{\rtf1\ansi\deff0{\fonttbl{\f0 Arial;}}{\*\generator Msftedit 5.41;}` +
		`{\info{\title Ren\'e9 \{plan\}}{\author Ada}{\subject Q1}{\*\company Acme}` +
		`{\creatim\yr2022\mo4\dy9\hr13\min5}{\revtim\yr2022\mo5\dy1\hr0\min0}` +
		`\nofpages3\nofwords250\nofchars1300}\pard The body mentions \nofpages99.\par}`
	got, err := extract(t, "a.rtf", []byte(rtf))
	if err != nil {
		t.Fatal(err)
	}
	want := files.Properties{
		Title: "Ren\u00e9 {plan}", Author: "Ada", Subject: "Q1",
		Created: "2022-04-09T13:05:00Z", Modified: "2022-05-01T00:00:00Z",
		Pages: 3, Words: 250, Characters: 1300, Application: "Msftedit 5.41", CountsSource: "saved",
	}
	if got != want {
		t.Errorf("got %+v, want %+v", got, want)
	}
}

func TestExtract_RTFWithoutInfoIsEmpty(t *testing.T) {
	t.Parallel()
	got, err := extract(t, "a.rtf", []byte(`{\rtf1 hello \nofpages9}`))
	if err != nil || got != (files.Properties{CountsSource: "saved"}) {
		t.Errorf("got %+v, %v", got, err)
	}
}

func TestExtract_RTFScansOnlyItsHeader(t *testing.T) {
	t.Parallel()
	// An \info group placed after the cap is never reached, and the scan
	// does not read the filler into memory to look for it.
	pad := strings.Repeat("x", files.MaxRTFHeaderBytes+10)
	got, err := extract(t, "a.rtf", []byte(`{\rtf1 `+pad+`{\info{\title Late}}}`))
	if err != nil || got.Title != "" {
		t.Errorf("got %+v, %v", got, err)
	}
}

func TestExtract_RTFDeepNestingIsMalformed(t *testing.T) {
	t.Parallel()
	_, err := extract(t, "a.rtf", []byte(`{\rtf1`+strings.Repeat("{", 1000)))
	if !errors.Is(err, files.ErrMalformed) {
		t.Errorf("err = %v, want ErrMalformed", err)
	}
}

func TestExtract_Refusals(t *testing.T) {
	t.Parallel()
	for name, tc := range map[string]struct {
		file string
		data []byte
		want error
	}{
		"not a zip":        {"a.docx", []byte("plain text"), files.ErrMalformed},
		"not an rtf":       {"a.rtf", []byte("plain text"), files.ErrMalformed},
		"unknown format":   {"a.txt", []byte("x"), files.ErrUnsupportedFormat},
		"broken xml":       {"a.docx", zipOf(t, map[string]string{"docProps/core.xml": "<a><b></a>"}), files.ErrMalformed},
		"broken odf xml":   {"a.odt", zipOf(t, map[string]string{"meta.xml": "not xml <"}), files.ErrMalformed},
		"oversize entry":   {"a.docx", zipOf(t, map[string]string{"docProps/core.xml": "<a>" + strings.Repeat("x", files.MaxMetadataBytes+1) + "</a>"}), files.ErrTooLarge},
		"oversize meta":    {"a.odt", zipOf(t, map[string]string{"meta.xml": "<a>" + strings.Repeat("x", files.MaxMetadataBytes+1) + "</a>"}), files.ErrTooLarge},
		"too many element": {"a.docx", zipOf(t, map[string]string{"docProps/app.xml": "<a>" + strings.Repeat("<b/>", 100_001) + "</a>"}), files.ErrTooLarge},
	} {
		if _, err := extract(t, tc.file, tc.data); !errors.Is(err, tc.want) {
			t.Errorf("%s: err = %v, want %v", name, err, tc.want)
		}
	}
}
