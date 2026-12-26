package epubutil_test

// cspell:ignore idref itemref epubutil oebps

import (
	"archive/zip"
	"bytes"
	"compress/flate"
	"errors"
	"fmt"
	"runtime"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/epubutil"
)

// allocated reports how many bytes fn allocates on the heap.
func allocated(fn func()) uint64 {
	runtime.GC()
	var before, after runtime.MemStats
	runtime.ReadMemStats(&before)
	fn()
	runtime.ReadMemStats(&after)
	return after.TotalAlloc - before.TotalAlloc
}

// declaringEPUB is an EPUB whose package document's directory entry declares
// it unpacks to declared bytes, whatever it really holds.
func declaringEPUB(t testing.TB, declared uint64) []byte {
	t.Helper()
	var raw bytes.Buffer
	fw, err := flate.NewWriter(&raw, flate.BestCompression)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := fw.Write([]byte(epub2OPF)); err != nil {
		t.Fatal(err)
	}
	if err := fw.Close(); err != nil {
		t.Fatal(err)
	}
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	w, err := zw.Create("META-INF/container.xml")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := w.Write([]byte(containerXML)); err != nil {
		t.Fatal(err)
	}
	w, err = zw.CreateRaw(&zip.FileHeader{
		Name: "OEBPS/content.opf", Method: zip.Deflate,
		CompressedSize64: uint64(raw.Len()), UncompressedSize64: declared,
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := w.Write(raw.Bytes()); err != nil {
		t.Fatal(err)
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func TestPartDeclaringOneGiBFailsWithoutAllocating(t *testing.T) {
	data := declaringEPUB(t, 1<<30)
	var err error
	got := allocated(func() { _, err = open(t, data) })
	if !errors.Is(err, epubutil.ErrTooLarge) {
		t.Fatalf("Open err = %v, want ErrTooLarge", err)
	}
	if got > 256<<10 {
		t.Errorf("refusing a package document that declares 1 GiB allocated %d bytes", got)
	}
}

func TestPartDeclaringAnImpossibleRatioIsRefused(t *testing.T) {
	t.Parallel()
	// Past MaxPartBytes' reach, but far past the ratio a text part
	// compresses to.
	if _, err := open(t, declaringEPUB(t, 1<<20)); !errors.Is(err, epubutil.ErrTooLarge) {
		t.Fatalf("Open err = %v, want ErrTooLarge", err)
	}
}

func TestXMLNestingIsBounded(t *testing.T) {
	t.Parallel()
	deep := strings.Repeat("<x>", 10_000) + strings.Repeat("</x>", 10_000)
	opf := `<package><metadata>` + deep + `</metadata></package>`
	data := buildEPUB(t, "META-INF/container.xml", containerXML, "OEBPS/content.opf", opf)
	if _, err := open(t, data); !errors.Is(err, epubutil.ErrTooLarge) {
		t.Fatalf("Open err = %v, want ErrTooLarge", err)
	}
	if _, err := epubutil.ReadOPF(strings.NewReader(opf)); !errors.Is(err, epubutil.ErrTooLarge) {
		t.Fatalf("ReadOPF err = %v, want ErrTooLarge", err)
	}
}

func TestSpineIsBounded(t *testing.T) {
	t.Parallel()
	// Each itemref differs, so the part compresses as a real one does
	// rather than past MaxRatio.
	var refs strings.Builder
	for i := range epubutil.MaxSpine + 5 {
		fmt.Fprintf(&refs, `<itemref idref="c" n="%d"/>`, i*7919)
	}
	opf := `<package><manifest><item id="c" href="c.html"/></manifest><spine>` + refs.String() + `</spine></package>`
	b := mustOpen(t, buildEPUB(t, "META-INF/container.xml", containerXML, "OEBPS/content.opf", opf, "OEBPS/c.html", "<html/>"))
	if len(b.Spine) != epubutil.MaxSpine {
		t.Fatalf("spine of %d", len(b.Spine))
	}
}

// navEPUB is an EPUB whose navigation document's toc is list.
func navEPUB(t testing.TB, list string) []byte {
	opf := `<package><manifest><item id="n" href="nav.xhtml" properties="nav"/><item id="c" href="c.html"/></manifest>
<spine><itemref idref="c"/></spine></package>`
	nav := `<html><body><nav epub:type="toc" xmlns:epub="http://www.idpf.org/2007/ops">` + list + `</nav></body></html>`
	return buildEPUB(t, "META-INF/container.xml", containerXML, "OEBPS/content.opf", opf, "OEBPS/nav.xhtml", nav, "OEBPS/c.html", "<html/>")
}

// depth is how deeply entries nest.
func depth(entries []epubutil.ContentsEntry) int {
	d := 0
	for _, e := range entries {
		d = max(d, 1+depth(e.Children))
	}
	return d
}

// count is how many entries there are, every level together.
func count(entries []epubutil.ContentsEntry) int {
	n := 0
	for _, e := range entries {
		n += 1 + count(e.Children)
	}
	return n
}

func TestContentsAreBounded(t *testing.T) {
	t.Parallel()
	var deep strings.Builder
	for i := range 20 {
		fmt.Fprintf(&deep, `<ol><li><a href="c.html#d%d">level %d</a>`, i, i)
	}
	for range 20 {
		deep.WriteString(`</li></ol>`)
	}
	b := mustOpen(t, navEPUB(t, deep.String()))
	if got := depth(b.Contents); got != epubutil.MaxContentsDepth {
		t.Errorf("contents nest %d deep, want %d", got, epubutil.MaxContentsDepth)
	}

	var wide strings.Builder
	for i := range epubutil.MaxContents + 50 {
		fmt.Fprintf(&wide, `<li><a href="c.html#p%d">entry %d</a></li>`, i*7919, i)
	}
	b = mustOpen(t, navEPUB(t, `<ol>`+wide.String()+`</ol>`))
	if got := count(b.Contents); got != epubutil.MaxContents {
		t.Errorf("%d contents entries, want %d", got, epubutil.MaxContents)
	}

	long := `<ol><li><a href="c.html">` + strings.Repeat("é", epubutil.MaxFieldBytes) + `</a></li></ol>`
	b = mustOpen(t, navEPUB(t, long))
	if n := len(b.Contents[0].Title); n > epubutil.MaxFieldBytes || n < epubutil.MaxFieldBytes-1 {
		t.Errorf("a %d-byte title", n)
	}
}

func TestMetadataFieldsAreCapped(t *testing.T) {
	t.Parallel()
	long := strings.Repeat("é", epubutil.MaxFieldBytes)
	var creators strings.Builder
	for range epubutil.MaxAuthors + 5 {
		creators.WriteString(`<dc:creator>` + long + `</dc:creator><dc:identifier>` + long + `</dc:identifier>`)
	}
	opf := `<package><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>` + long + `</dc:title><dc:language>` + long +
		`</dc:language><dc:description>` + strings.Repeat("word ", 2000) + `</dc:description>` + creators.String() + `</metadata></package>`
	m := mustOpen(t, buildEPUB(t, "META-INF/container.xml", containerXML, "OEBPS/content.opf", opf)).Metadata
	if len(m.Title) > epubutil.MaxFieldBytes || len(m.Language) > epubutil.MaxLanguageBytes ||
		len(m.Description) > epubutil.MaxDescriptionBytes || len(m.Description) <= epubutil.MaxFieldBytes ||
		len(m.Authors) != epubutil.MaxAuthors || len(m.Identifiers) != epubutil.MaxAuthors || len(m.Authors[0].Name) > epubutil.MaxFieldBytes {
		t.Fatalf("title %d, language %d, description %d bytes; %d authors, %d identifiers",
			len(m.Title), len(m.Language), len(m.Description), len(m.Authors), len(m.Identifiers))
	}
}
