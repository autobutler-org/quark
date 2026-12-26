package files_test

import (
	"archive/zip"
	"bytes"
	"encoding/json"
	"image"
	"image/png"
	"io"
	"net/http"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/pptxutil"
)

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
