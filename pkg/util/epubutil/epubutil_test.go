package epubutil_test

// cspell:ignore rootfile rootfiles oebps metas idref itemref ncx moby Melville pgepubid gutenberg xlink badutf dtbncx epubutil idpf itemrefs loomings reflowable relators unwin xffutf

import (
	"archive/zip"
	"bytes"
	"errors"
	"os"
	"reflect"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/epubutil"
)

const containerXML = `<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>`

// epub3OPF refines its creator and series the EPUB 3 way, names its cover
// with properties="cover-image" and its navigation document with
// properties="nav", and is fixed-layout.
const epub3OPF = `<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:title id="t">The Fellowship of the Ring</dc:title>
<meta refines="#t" property="file-as">Fellowship of the Ring, The</meta>
<dc:creator id="c1">J. R. R. Tolkien</dc:creator>
<meta refines="#c1" property="file-as">Tolkien, J. R. R.</meta>
<meta refines="#c1" property="role" scheme="marc:relators">aut</meta>
<dc:creator id="c2">Alan Lee</dc:creator>
<meta refines="#c2" property="role" scheme="marc:relators">ill</meta>
<dc:language>en-GB</dc:language>
<dc:publisher>Allen &amp; Unwin</dc:publisher>
<dc:date>1954-07-29</dc:date>
<dc:description>The first volume.</dc:description>
<dc:identifier id="id">urn:isbn:9780261102354</dc:identifier>
<meta property="belongs-to-collection" id="s">The Lord of the Rings</meta>
<meta refines="#s" property="collection-type">series</meta>
<meta refines="#s" property="group-position">1</meta>
<meta property="rendition:layout">pre-paginated</meta>
</metadata>
<manifest>
<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
<item id="ch1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
<item id="ch2" href="text/ch%202.xhtml" media-type="application/xhtml+xml"/>
<item id="notes" href="text/notes.xhtml" media-type="application/xhtml+xml"/>
<item id="evil" href="../../etc/passwd" media-type="application/xhtml+xml"/>
<item id="evil2" href="%2e%2e/%2e%2e/etc/passwd" media-type="application/xhtml+xml"/>
<item id="remote" href="https://example.com/ch.xhtml" media-type="application/xhtml+xml"/>
<item id="img" href="images/cover%20art.jpg" media-type="image/jpeg" properties="cover-image"/>
</manifest>
<spine>
<itemref idref="ch1"/><itemref idref="evil"/><itemref idref="evil2"/><itemref idref="remote"/>
<itemref idref="missing"/><itemref idref="ch2"/><itemref idref="notes" linear="no"/>
</spine>
</package>`

const epub3Nav = `<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<body>
<nav epub:type="landmarks"><ol><li><a href="text/ch1.xhtml">Not the toc</a></li></ol></nav>
<nav epub:type="toc"><h1>Contents</h1>
<ol>
<li><a href="text/ch1.xhtml">Book <em>One</em></a>
  <ol>
  <li><a href="text/ch1.xhtml#s1">A Long-expected Party</a></li>
  <li><a href="text/ch%202.xhtml#s2">The Shadow
     of the Past</a></li>
  </ol>
</li>
<li><span>Appendices</span>
  <ol><li><a href="text/notes.xhtml">Notes</a></li><li><a href="../../etc/passwd">Escapes</a></li></ol>
</li>
</ol>
</nav>
</body>
</html>`

// epub2OPF uses opf:file-as, Calibre's series metas, the EPUB 2 cover meta,
// the legacy dc-metadata wrapper, and an NCX.
const epub2OPF = `<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" xmlns:opf="http://www.idpf.org/2007/opf" version="2.0">
<metadata><dc-metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:title>Moby
  Dick</dc:title>
<dc:creator opf:file-as="Melville, Herman" opf:role="aut">Herman Melville</dc:creator>
<dc:language>en</dc:language>
<dc:identifier opf:scheme="ISBN">9780142437247</dc:identifier>
</dc-metadata>
<meta name="cover" content="cov"/>
<meta name="calibre:series" content="Sea Stories"/>
<meta name="calibre:series_index" content="2.5"/>
</metadata>
<manifest>
<item id="cov" href="images/cover.png" media-type="image/png"/>
<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
<item id="c1" href="c1.html" media-type="application/xhtml+xml"/>
<item id="c2" href="c2.html" media-type="application/xhtml+xml"/>
</manifest>
<spine toc="ncx"><itemref idref="c1"/><itemref idref="c2"/></spine>
</package>`

const epub2NCX = `<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
<docTitle><text>Moby Dick</text></docTitle>
<navMap>
<navPoint id="p1"><navLabel><text>Loomings</text></navLabel><content src="c1.html"/>
  <navPoint id="p1a"><navLabel><text>Part A</text></navLabel><content src="c1.html#a"/></navPoint>
</navPoint>
<navPoint id="p2"><navLabel><text>The Carpet-Bag</text></navLabel><content src="c2.html#top"/></navPoint>
</navMap>
</ncx>`

// buildEPUB zips name/content pairs.
func buildEPUB(t testing.TB, parts ...string) []byte {
	t.Helper()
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

func epub3(t testing.TB, extra ...string) []byte {
	return buildEPUB(t, append([]string{"mimetype", "application/epub+zip", "META-INF/container.xml", containerXML,
		"OEBPS/content.opf", epub3OPF, "OEBPS/nav.xhtml", epub3Nav, "OEBPS/text/ch1.xhtml", "<html/>",
		"OEBPS/text/ch 2.xhtml", "<html/>", "OEBPS/text/notes.xhtml", "<html/>", "OEBPS/images/cover art.jpg", "JPEG!"}, extra...)...)
}

func epub2(t testing.TB, extra ...string) []byte {
	return buildEPUB(t, append([]string{"META-INF/container.xml", containerXML, "OEBPS/content.opf", epub2OPF,
		"OEBPS/toc.ncx", epub2NCX, "OEBPS/c1.html", "<html/>", "OEBPS/c2.html", "<html/>", "OEBPS/images/cover.png", "PNG!"}, extra...)...)
}

func open(t testing.TB, data []byte) (*epubutil.Book, error) {
	t.Helper()
	return epubutil.Open(bytes.NewReader(data), int64(len(data)))
}

func mustOpen(t testing.TB, data []byte) *epubutil.Book {
	t.Helper()
	b, err := open(t, data)
	if err != nil {
		t.Fatalf("Open: %v", err)
	}
	return b
}

func TestOpenEPUB3(t *testing.T) {
	t.Parallel()
	b := mustOpen(t, epub3(t))
	want := epubutil.Metadata{
		Title: "The Fellowship of the Ring", TitleSort: "Fellowship of the Ring, The",
		Authors: []epubutil.Author{{Name: "J. R. R. Tolkien", FileAs: "Tolkien, J. R. R."}},
		Series:  "The Lord of the Rings", SeriesIndex: 1,
		Language: "en-GB", Publisher: "Allen & Unwin", Published: "1954-07-29", Description: "The first volume.",
		Identifiers: []string{"urn:isbn:9780261102354"},
	}
	if !reflect.DeepEqual(b.Metadata, want) {
		t.Errorf("metadata\n got %+v\nwant %+v", b.Metadata, want)
	}
	if b.Package != "OEBPS/content.opf" || b.Cover != "OEBPS/images/cover art.jpg" || b.Layout != epubutil.LayoutFixed || b.Protected {
		t.Errorf("package %q cover %q layout %q protected %v", b.Package, b.Cover, b.Layout, b.Protected)
	}
	// The escaping, remote and missing itemrefs are left out.
	wantSpine := []epubutil.SpineItem{
		{Part: "OEBPS/text/ch1.xhtml", MediaType: "application/xhtml+xml", Linear: true, Size: 7},
		{Part: "OEBPS/text/ch 2.xhtml", MediaType: "application/xhtml+xml", Linear: true, Size: 7},
		{Part: "OEBPS/text/notes.xhtml", MediaType: "application/xhtml+xml", Linear: false, Size: 7},
	}
	if !reflect.DeepEqual(b.Spine, wantSpine) {
		t.Errorf("spine\n got %+v\nwant %+v", b.Spine, wantSpine)
	}
	wantContents := []epubutil.ContentsEntry{
		{Title: "Book One", Spine: 0, Children: []epubutil.ContentsEntry{
			{Title: "A Long-expected Party", Spine: 0, Fragment: "s1"},
			{Title: "The Shadow of the Past", Spine: 1, Fragment: "s2"},
		}},
		{Title: "Appendices", Spine: -1, Children: []epubutil.ContentsEntry{
			{Title: "Notes", Spine: 2},
			{Title: "Escapes", Spine: -1},
		}},
	}
	if !reflect.DeepEqual(b.Contents, wantContents) {
		t.Errorf("contents\n got %+v\nwant %+v", b.Contents, wantContents)
	}
}

func TestOpenEPUB2(t *testing.T) {
	t.Parallel()
	b := mustOpen(t, epub2(t))
	if b.Metadata.Title != "Moby Dick" || b.Metadata.Series != "Sea Stories" || b.Metadata.SeriesIndex != 2.5 ||
		!reflect.DeepEqual(b.Metadata.Authors, []epubutil.Author{{Name: "Herman Melville", FileAs: "Melville, Herman"}}) ||
		!reflect.DeepEqual(b.Metadata.Identifiers, []string{"isbn:9780142437247"}) {
		t.Errorf("metadata %+v", b.Metadata)
	}
	if b.Cover != "OEBPS/images/cover.png" || b.Layout != epubutil.LayoutReflowable {
		t.Errorf("cover %q layout %q", b.Cover, b.Layout)
	}
	want := []epubutil.ContentsEntry{
		{Title: "Loomings", Spine: 0, Children: []epubutil.ContentsEntry{{Title: "Part A", Spine: 0, Fragment: "a"}}},
		{Title: "The Carpet-Bag", Spine: 1, Fragment: "top"},
	}
	if !reflect.DeepEqual(b.Contents, want) {
		t.Errorf("contents\n got %+v\nwant %+v", b.Contents, want)
	}
}

// guideOPF names its cover only in the guide.
func guideOPF(href string) string {
	return `<package xmlns="http://www.idpf.org/2007/opf" version="2.0"><metadata/>
<manifest><item id="c" href="cover.xhtml" media-type="application/xhtml+xml"/><item id="i" href="img/c.jpg" media-type="image/jpeg"/></manifest>
<spine><itemref idref="c"/></spine>
<guide><reference type="Cover" title="Cover" href="` + href + `"/></guide></package>`
}

func TestCoverFromTheGuide(t *testing.T) {
	t.Parallel()
	page := `<html xmlns="http://www.w3.org/1999/xhtml" xmlns:xlink="http://www.w3.org/1999/xlink"><body>
<svg><image xlink:href="img/c.jpg"/></svg></body></html>`
	for name, data := range map[string][]byte{
		"an image": buildEPUB(t, "META-INF/container.xml", containerXML, "OEBPS/content.opf", guideOPF("img/c.jpg"),
			"OEBPS/img/c.jpg", "JPEG!"),
		"a page showing it": buildEPUB(t, "META-INF/container.xml", containerXML, "OEBPS/content.opf", guideOPF("cover.xhtml#top"),
			"OEBPS/cover.xhtml", page, "OEBPS/img/c.jpg", "JPEG!"),
		"an img page": buildEPUB(t, "META-INF/container.xml", containerXML, "OEBPS/content.opf", guideOPF("cover.xhtml"),
			"OEBPS/cover.xhtml", `<html><body><p><img src="img/c.jpg" alt=""/></p></body></html>`, "OEBPS/img/c.jpg", "JPEG!"),
	} {
		if got := mustOpen(t, data).Cover; got != "OEBPS/img/c.jpg" {
			t.Errorf("%s: cover %q", name, got)
		}
	}
	// A guide that points out of the package, or at a page whose image
	// is missing, names no cover.
	for name, data := range map[string][]byte{
		"escaping": buildEPUB(t, "META-INF/container.xml", containerXML, "OEBPS/content.opf", guideOPF("../../x.jpg")),
		"missing image": buildEPUB(t, "META-INF/container.xml", containerXML, "OEBPS/content.opf", guideOPF("cover.xhtml"),
			"OEBPS/cover.xhtml", `<html><body><img src="../../../etc/x.jpg"/></body></html>`),
	} {
		if got := mustOpen(t, data).Cover; got != "" {
			t.Errorf("%s: cover %q", name, got)
		}
	}
}

func TestMobyDick(t *testing.T) {
	t.Parallel()
	data, err := os.ReadFile("../../../datalinks/example/data/files/books/moby-dick.epub")
	if err != nil {
		t.Fatal(err)
	}
	b := mustOpen(t, data)
	m := b.Metadata
	if m.Title != "Moby Dick; Or, The Whale" || m.Language != "en" || m.Published != "2001-07-01" ||
		!reflect.DeepEqual(m.Authors, []epubutil.Author{{Name: "Herman Melville", FileAs: "Melville, Herman"}}) ||
		!reflect.DeepEqual(m.Identifiers, []string{"http://www.gutenberg.org/2701"}) {
		t.Errorf("metadata %+v", m)
	}
	if b.Cover != "OEBPS/6851685268238662402_2701-cover.png" || b.Layout != epubutil.LayoutReflowable || b.Protected {
		t.Errorf("cover %q layout %q protected %v", b.Cover, b.Layout, b.Protected)
	}
	if len(b.Spine) != 12 || b.Spine[0].Part != "OEBPS/wrap0000.xhtml" ||
		b.Spine[1].Part != "OEBPS/2911959719467954004_2701-h-0.htm.xhtml" || b.Spine[1].Size != 146250 {
		t.Fatalf("spine %+v", b.Spine)
	}
	if len(b.Contents) < 100 {
		t.Fatalf("%d contents entries", len(b.Contents))
	}
	first, etymology := b.Contents[0], b.Contents[2]
	if first.Title != "MOBY-DICK; or, THE WHALE." || first.Spine != 1 || first.Fragment != "pgepubid00000" {
		t.Errorf("first entry %+v", first)
	}
	if etymology.Title != "ETYMOLOGY." || len(etymology.Children) != 1 ||
		etymology.Children[0].Title != "(Supplied by a Late Consumptive Usher to a Grammar School.)" {
		t.Errorf("etymology %+v", etymology)
	}
	for _, e := range b.Contents {
		if e.Spine < 0 || e.Spine >= len(b.Spine) {
			t.Errorf("entry %q points at spine %d", e.Title, e.Spine)
		}
	}
}

func TestProtected(t *testing.T) {
	t.Parallel()
	encryption := func(algorithms ...string) string {
		var sb strings.Builder
		sb.WriteString(`<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">`)
		for _, a := range algorithms {
			sb.WriteString(`<enc:EncryptedData><enc:EncryptionMethod Algorithm="` + a + `"/><enc:CipherData><enc:CipherReference URI="OEBPS/x"/></enc:CipherData></enc:EncryptedData>`)
		}
		sb.WriteString(`</encryption>`)
		return sb.String()
	}
	const (
		idpf  = "http://www.idpf.org/2008/embedding"
		adobe = "http://ns.adobe.com/pdf/enc#RC"
		aes   = "http://www.w3.org/2001/04/xmlenc#aes128-cbc"
	)
	for name, tc := range map[string]struct {
		extra []string
		want  bool
	}{
		"no encryption":         {nil, false},
		"only obfuscated fonts": {[]string{"META-INF/encryption.xml", encryption(idpf, adobe)}, false},
		"an encrypted chapter":  {[]string{"META-INF/encryption.xml", encryption(idpf, aes)}, true},
		"no algorithm":          {[]string{"META-INF/encryption.xml", `<encryption><EncryptedData><CipherData/></EncryptedData></encryption>`}, true},
		"unreadable":            {[]string{"META-INF/encryption.xml", `<encryption><EncryptedData>`}, true},
		"rights.xml":            {[]string{"META-INF/rights.xml", `<rights/>`}, true},
	} {
		b := mustOpen(t, epub2(t, tc.extra...))
		if b.Protected != tc.want {
			t.Errorf("%s: protected %v, want %v", name, b.Protected, tc.want)
		}
		// A protected book still says what it is.
		if b.Metadata.Title != "Moby Dick" {
			t.Errorf("%s: title %q", name, b.Metadata.Title)
		}
	}
}

func TestOpenRefusesWhatIsNotAnEPUB(t *testing.T) {
	t.Parallel()
	for name, data := range map[string][]byte{
		"empty":                {},
		"not a zip":            []byte("%PDF-1.7 not a zip"),
		"no container":         buildEPUB(t, "OEBPS/content.opf", epub2OPF),
		"container names none": buildEPUB(t, "META-INF/container.xml", `<container><rootfiles/></container>`),
		"container escapes": buildEPUB(t, "META-INF/container.xml",
			`<container><rootfiles><rootfile full-path="../content.opf"/></rootfiles></container>`),
		"malformed package": buildEPUB(t, "META-INF/container.xml", containerXML, "OEBPS/content.opf", "<package><metadata>"),
		"unsafe entry name": buildEPUB(t, "META-INF/container.xml", containerXML, "../evil", "x"),
	} {
		if _, err := open(t, data); !errors.Is(err, epubutil.ErrMalformed) && !errors.Is(err, epubutil.ErrTooLarge) {
			t.Errorf("%s: err = %v", name, err)
		}
	}
}

func TestReadOPF(t *testing.T) {
	t.Parallel()
	m, err := epubutil.ReadOPF(strings.NewReader(epub2OPF))
	if err != nil || m.Title != "Moby Dick" || m.Series != "Sea Stories" {
		t.Fatalf("ReadOPF = %+v, %v", m, err)
	}
	big := `<package><metadata>` + strings.Repeat(" ", epubutil.MaxPackageBytes) + `</metadata></package>`
	if _, err := epubutil.ReadOPF(strings.NewReader(big)); !errors.Is(err, epubutil.ErrTooLarge) {
		t.Fatalf("a package document past the cap: %v", err)
	}
}

func TestClip(t *testing.T) {
	t.Parallel()
	for in, want := range map[string]string{
		"  a\n\tb  ":  "a b",
		"x\x00y\x1bz": "xyz",
		"bad\xffutf8": "badutf8",
	} {
		if got := epubutil.Clip(in, 100); got != want {
			t.Errorf("Clip(%q) = %q, want %q", in, got, want)
		}
	}
	if got := epubutil.Clip("ééé", 5); got != "éé" {
		t.Errorf("a cut inside a character: %q", got)
	}
}
