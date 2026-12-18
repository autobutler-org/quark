package searchutil

// cspell:ignore epubutil oebps idref itemref rootfile rootfiles Ishmael moby Melville Pequod Loomings Petrov

import (
	"archive/zip"
	"bytes"
	"context"
	"fmt"
	"io"
	"os"
	"runtime"
	"runtime/debug"
	"strings"
	"sync/atomic"
	"testing"
	"time"
	"unicode/utf8"

	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

const testContainerXML = `<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>`

// testOPF is a package document titled title by author whose spine is
// chapters, each an xhtml item named c<i>.xhtml unless it is given as
// "image", an item that is not text.
func testOPF(title, author string, chapters []string) string {
	var manifest, spine strings.Builder
	for i, kind := range chapters {
		href, media := fmt.Sprintf("c%d.xhtml", i), "application/xhtml+xml"
		if kind == "image" {
			href, media = fmt.Sprintf("c%d.png", i), "image/png"
		}
		fmt.Fprintf(&manifest, `<item id="c%d" href="%s" media-type="%s"/>`, i, href, media)
		fmt.Fprintf(&spine, `<itemref idref="c%d"/>`, i)
	}
	return `<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0">` +
		`<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>` + title + `</dc:title>` +
		`<dc:creator>` + author + `</dc:creator></metadata>` +
		`<manifest>` + manifest.String() + `</manifest><spine>` + spine.String() + `</spine></package>`
}

// testEPUB zips name, body pairs into an EPUB with the container in place.
func testEPUB(t testing.TB, parts ...string) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	parts = append([]string{"META-INF/container.xml", testContainerXML}, parts...)
	for i := 0; i+1 < len(parts); i += 2 {
		w, err := zw.Create(parts[i])
		if err != nil {
			t.Fatal(err)
		}
		if _, err := io.WriteString(w, parts[i+1]); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func chapter(body string) string {
	return `<html xmlns="http://www.w3.org/1999/xhtml"><body>` + body + `</body></html>`
}

// indexBook returns the text data is indexed with as a file called name.
func indexBook(t *testing.T, name string, data []byte) string {
	t.Helper()
	return ExtractText(name, bytes.NewReader(data))
}

func TestExtractText_MobyDickFoundByItsFirstChapter(t *testing.T) {
	data, err := os.ReadFile("../../../datalinks/example/data/files/books/moby-dick.epub")
	if err != nil {
		t.Fatalf("the Moby-Dick fixture: %v", err)
	}
	ctx := context.Background()
	sqlDB := newTestDB(t)
	mem := vfstest.NewMemVFS("files")
	if err := mem.Write(ctx, "books/moby-dick.epub", bytes.NewReader(data), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	if err := IndexFile(ctx, sqlDB, mem, "", "books/moby-dick.epub"); err != nil {
		t.Fatalf("IndexFile: %v", err)
	}
	// The first line of Loomings, the first chapter; the author; and a
	// name from the opening chapters.
	for _, q := range []string{"Call me Ishmael", "Melville", "Pequod"} {
		hits, err := Search(ctx, sqlDB, q, 10)
		if err != nil {
			t.Fatalf("Search(%q): %v", q, err)
		}
		if len(hits) != 1 || hits[0].RelPath != "books/moby-dick.epub" {
			t.Errorf("Search(%q) = %+v, want the book", q, hits)
		}
	}

	text := indexBook(t, "moby-dick.epub", data)
	if !strings.HasPrefix(text, "Moby Dick") || len(text) > MaxExtractBytes || !utf8.ValidString(text) {
		t.Errorf("text starts %q and is %d bytes, valid UTF-8 %v", text[:min(len(text), 40)], len(text), utf8.ValidString(text))
	}
	// The novel runs past the cap, so it is indexed for its opening
	// chapters and not its last line.
	if len(text) < MaxExtractBytes-1<<10 || strings.Contains(text, "another orphan") {
		t.Errorf("a %d-byte text; the last chapter indexed %v", len(text), strings.Contains(text, "another orphan"))
	}
}

func TestBackfillTree_IndexesBooksAlreadyOnDisk(t *testing.T) {
	ctx := context.Background()
	sqlDB := newTestDB(t)
	mem := vfstest.NewMemVFS("files")
	data := testEPUB(t, "OEBPS/content.opf", testOPF("Lighthouse", "Ann Author", []string{"text"}),
		"OEBPS/c0.xhtml", chapter(`<p>The keeper trimmed the wick.</p>`))
	if err := mem.Write(ctx, "Library/lighthouse.epub", bytes.NewReader(data), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	res, err := BackfillTree(ctx, BackfillTreeParams{DB: sqlDB, FS: mem})
	if err != nil || res.Indexed != 1 {
		t.Fatalf("BackfillTree = %+v, %v", res, err)
	}
	hits, err := Search(ctx, sqlDB, "wick", 10)
	if err != nil || len(hits) != 1 || hits[0].RelPath != "Library/lighthouse.epub" {
		t.Fatalf("Search = %+v, %v", hits, err)
	}
}

func TestExtractText_EPUBTitleAuthorsThenChaptersInOrder(t *testing.T) {
	data := testEPUB(t, "OEBPS/content.opf", testOPF("Lighthouse", "Ann Author", []string{"text", "image", "text"}),
		"OEBPS/c0.xhtml", chapter(`<h1>One</h1><p>First <b>words</b>.</p><table><tr><td>cell text</td></tr></table>`),
		"OEBPS/c1.png", "not a picture",
		"OEBPS/c2.xhtml", chapter(`<p>Last words.</p>`))
	got := indexBook(t, "x.epub", data)
	want := "Lighthouse\nAnn Author\nOne\nFirst words.\ncell text\nLast words."
	if got != want {
		t.Errorf("text = %q, want %q", got, want)
	}
}

func TestExtractText_ProtectedEPUBIsTitleAndAuthorOnly(t *testing.T) {
	const encryption = `<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">` +
		`<enc:EncryptedData><enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-cbc"/>` +
		`<enc:CipherData><enc:CipherReference URI="OEBPS/c0.xhtml"/></enc:CipherData></enc:EncryptedData></encryption>`
	data := testEPUB(t, "META-INF/encryption.xml", encryption,
		"OEBPS/content.opf", testOPF("Locked", "Ann Author", []string{"text"}),
		"OEBPS/c0.xhtml", chapter(`<p>secret words</p>`))
	if got := indexBook(t, "x.epub", data); got != "Locked\nAnn Author" {
		t.Errorf("text = %q, want the title and author only", got)
	}
}

func TestExtractText_HostileEPUBs(t *testing.T) {
	// Every chapter but the last, past maxBookChapters, is empty.
	kinds := make([]string, maxBookChapters+1)
	parts := []string{}
	for i := range kinds {
		kinds[i] = "text"
		body := chapter(`<p></p>`)
		if i == maxBookChapters {
			body = chapter(`<p>needle</p>`)
		}
		parts = append(parts, fmt.Sprintf("OEBPS/c%d.xhtml", i), body)
	}
	manyChapters := testEPUB(t, append([]string{"OEBPS/content.opf", testOPF("Many", "A", kinds)}, parts...)...)

	for name, tc := range map[string]struct {
		data []byte
		want string
	}{
		"not a zip":         {[]byte("PK\x03\x04 not really"), ""},
		"no package":        {testEPUB(t), ""},
		"malformed chapter": {testEPUB(t, "OEBPS/content.opf", testOPF("T", "A", []string{"text", "text"}), "OEBPS/c0.xhtml", "<p>unclosed <b>bold", "OEBPS/c1.xhtml", chapter(`<p>after</p>`)), "T\nA\nunclosed bold\nafter"},
		"missing chapter":   {testEPUB(t, "OEBPS/content.opf", testOPF("T", "A", []string{"text"})), "T\nA"},
		"script and style":  {testEPUB(t, "OEBPS/content.opf", testOPF("T", "A", []string{"text"}), "OEBPS/c0.xhtml", chapter(`<script>alert(1)</script><style>p{}</style><p>shown</p>`)), "T\nA\nshown"},
		"too many chapters": {manyChapters, "Many\nA"},
	} {
		if got := indexBook(t, "x.epub", tc.data); got != tc.want {
			t.Errorf("%s: text = %q, want %q", name, got, tc.want)
		}
	}
}

func TestExtractText_EPUBNeedsAReaderAt(t *testing.T) {
	data := testEPUB(t, "OEBPS/content.opf", testOPF("T", "A", nil))
	if got := ExtractText("x.epub", io.MultiReader(bytes.NewReader(data))); got != "" {
		t.Errorf("a plain reader gave %q", got)
	}
}

func TestExtractText_EPUBCutAtTheCapOnARune(t *testing.T) {
	// Chapters of two-byte runes, enough of them to pass the cap.
	para := `<p>` + strings.Repeat("é", 1000) + `</p>`
	body := chapter(strings.Repeat(para, 100))
	kinds := []string{"text", "text", "text", "text"}
	parts := []string{"OEBPS/content.opf", testOPF("T", "A", kinds)}
	for i := range kinds {
		parts = append(parts, fmt.Sprintf("OEBPS/c%d.xhtml", i), body)
	}
	got := indexBook(t, "x.epub", testEPUB(t, parts...))
	if len(got) > MaxExtractBytes || len(got) < MaxExtractBytes-2 || !utf8.ValidString(got) {
		t.Errorf("%d bytes, valid UTF-8 %v", len(got), utf8.ValidString(got))
	}
}

func TestExtractEPUB_CanceledContextReadsNoChapter(t *testing.T) {
	data := testEPUB(t, "OEBPS/content.opf", testOPF("T", "A", []string{"text"}), "OEBPS/c0.xhtml", chapter(`<p>words</p>`))
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if got := extractEPUB(ctx, bytes.NewReader(data), int64(len(data))); got != "T\nA" {
		t.Errorf("text = %q", got)
	}
}

// countingReaderAt counts the bytes read from it.
type countingReaderAt struct {
	r *bytes.Reader
	n atomic.Int64
}

func (c *countingReaderAt) ReadAt(p []byte, off int64) (int, error) {
	n, err := c.r.ReadAt(p, off)
	c.n.Add(int64(n))
	return n, err
}

func (c *countingReaderAt) Seek(off int64, whence int) (int64, error) { return c.r.Seek(off, whence) }

func (c *countingReaderAt) Read(p []byte) (int, error) { return c.r.Read(p) }

func TestExtractText_FiftyMegabyteChapterStopsAtTheCap(t *testing.T) {
	if testing.Short() {
		t.Skip("builds a 50 MB book")
	}
	data := storedChapterEPUB(t, 50<<20)
	src := &countingReaderAt{r: bytes.NewReader(data)}
	var text string
	peak := peakHeap(func() { text = ExtractText("long.epub", src) })
	if len(text) > MaxExtractBytes || len(text) < MaxExtractBytes/2 || !strings.HasPrefix(text, "Long\nwhale") {
		t.Fatalf("a %d-byte text starting %q", len(text), text[:min(len(text), 20)])
	}
	t.Logf("read %d bytes, peak heap %d bytes, text %d bytes", src.n.Load(), peak, len(text))
	if read := src.n.Load(); read > 4<<20 {
		t.Errorf("read %d MiB of a 50 MB chapter", read>>20)
	}
	if peak > 16<<20 {
		t.Errorf("held %d MiB of heap at its peak", peak>>20)
	}
}

func TestExtractText_FB2(t *testing.T) {
	raw := []byte(`<?xml version="1.0" encoding="utf-8"?><FictionBook><description><title-info>` +
		`<author><first-name>Ivan</first-name><last-name>Petrov</last-name></author>` +
		`<book-title>Northern Tales</book-title></title-info></description>` +
		`<body><section><title><p>Chapter 1</p></title><p>Snow fell softly.</p></section></body></FictionBook>`)

	var zipBuf bytes.Buffer
	zw := zip.NewWriter(&zipBuf)
	w, err := zw.Create("tales.fb2")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := w.Write(raw); err != nil {
		t.Fatal(err)
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}

	want := "Northern Tales\nIvan Petrov\nChapter 1\nSnow fell softly."
	for _, tc := range []struct {
		name string
		data []byte
	}{
		{"tales.fb2", raw},
		{"tales.fb2.zip", zipBuf.Bytes()},
		{"tales.fbz", zipBuf.Bytes()},
	} {
		if !IsIndexable(tc.name) {
			t.Errorf("IsIndexable(%q) = false, want true", tc.name)
		}
		if got := ExtractText(tc.name, bytes.NewReader(tc.data)); got != want {
			t.Errorf("ExtractText(%q) = %q, want %q", tc.name, got, want)
		}
	}
}

// storedChapterEPUB is an EPUB whose one chapter is a paragraph of about
// size bytes, stored uncompressed so its ratio is no reason to refuse it.
func storedChapterEPUB(t testing.TB, size int) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for _, p := range [][2]string{{"META-INF/container.xml", testContainerXML}, {"OEBPS/content.opf", testOPF("Long", "", []string{"text"})}} {
		w, err := zw.Create(p[0])
		if err != nil {
			t.Fatal(err)
		}
		if _, err := io.WriteString(w, p[1]); err != nil {
			t.Fatal(err)
		}
	}
	w, err := zw.CreateHeader(&zip.FileHeader{Name: "OEBPS/c0.xhtml", Method: zip.Store})
	if err != nil {
		t.Fatal(err)
	}
	head, tail := "<html><body><p>", "</p></body></html>"
	words := strings.Repeat("whale ", 1<<14)
	if _, err := io.WriteString(w, head); err != nil {
		t.Fatal(err)
	}
	for written := len(head) + len(tail); written < size; written += len(words) {
		if _, err := io.WriteString(w, words[:min(len(words), size-written)]); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := io.WriteString(w, tail); err != nil {
		t.Fatal(err)
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// peakHeap runs fn and reports the most heap it held above what was held
// before, sampled while it ran.
func peakHeap(fn func()) uint64 {
	defer debug.SetGCPercent(debug.SetGCPercent(10))
	runtime.GC()
	var stats runtime.MemStats
	runtime.ReadMemStats(&stats)
	base := stats.HeapAlloc
	var peak atomic.Uint64
	done := make(chan struct{})
	sampled := make(chan struct{})
	go func() {
		defer close(sampled)
		var s runtime.MemStats
		for {
			select {
			case <-done:
				return
			case <-time.After(time.Millisecond):
			}
			runtime.ReadMemStats(&s)
			if s.HeapAlloc > base && s.HeapAlloc-base > peak.Load() {
				peak.Store(s.HeapAlloc - base)
			}
		}
	}()
	fn()
	close(done)
	<-sampled
	return peak.Load()
}
