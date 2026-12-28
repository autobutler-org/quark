package books_test

// cspell:ignore epubutil moby oebps rootfile rootfiles idref itemref narwhal crème creme WHÁLÉ zzqx

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"runtime"
	"runtime/debug"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/epubutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/gin-gonic/gin"
)

// search asks for one page and decodes it, failing on anything but a 200.
func (h *readerHarness) search(path, q, cursor string) books.SearchResult {
	h.t.Helper()
	w := h.get("search", "path", path, "q", q, "cursor", cursor)
	var page books.SearchResult
	if err := json.Unmarshal(w.Body.Bytes(), &page); w.Code != http.StatusOK || err != nil {
		h.t.Fatalf("search %q from %q = %d %s: %v", q, cursor, w.Code, w.Body.String(), err)
	}
	return page
}

// before reports that a comes before b in reading order.
func before(a, b books.SearchLocator) bool {
	if a.Spine != b.Spine {
		return a.Spine < b.Spine
	}
	if a.Block != b.Block {
		return a.Block < b.Block
	}
	return a.Offset < b.Offset
}

// checkSnippet fails unless the hit's snippet marks a match of want.
func checkSnippet(t *testing.T, hit books.SearchHit, want string) {
	t.Helper()
	snippet := []rune(hit.Snippet)
	if hit.MatchStart < 0 || hit.MatchEnd > len(snippet) || hit.MatchStart >= hit.MatchEnd || len(snippet) > 300 {
		t.Fatalf("hit %+v has offsets outside its snippet", hit)
	}
	if got := string(snippet[hit.MatchStart:hit.MatchEnd]); !strings.EqualFold(got, want) {
		t.Errorf("snippet %q marks %q, want %q", hit.Snippet, got, want)
	}
}

func TestSearchMobyDickPages(t *testing.T) {
	t.Parallel()
	h := newReaderHarness(t)
	h.write("library/moby-dick.epub", readFixture(t))

	first := h.search("library/moby-dick.epub", "whale", "")
	if len(first.Hits) != books.MaxSearchHits || first.NextCursor == "" {
		t.Fatalf("first page: %d hits, cursor %q", len(first.Hits), first.NextCursor)
	}
	// The book opens on "Call me Ishmael" a chapter after the cover, and
	// its contents name every chapter a hit falls in.
	if first.Hits[0].Locator.Spine < 1 || first.Hits[0].Chapter == "" {
		t.Errorf("first hit %+v", first.Hits[0])
	}

	// Paging to the end visits every hit once, in reading order.
	var all []books.SearchHit
	page := first
	for pages := 1; ; pages++ {
		all = append(all, page.Hits...)
		if page.NextCursor == "" {
			break
		}
		if pages > 20 {
			t.Fatal("the search never ended")
		}
		page = h.search("library/moby-dick.epub", "whale", page.NextCursor)
	}
	t.Logf("%d hits for whale over the book", len(all))
	if len(all) < 1000 {
		t.Errorf("%d hits for whale in Moby-Dick", len(all))
	}
	for i, hit := range all {
		checkSnippet(t, hit, "whale")
		if i > 0 && !before(all[i-1].Locator, hit.Locator) {
			t.Fatalf("hit %d %+v does not follow %+v", i, hit.Locator, all[i-1].Locator)
		}
	}

	// Case and accents do not matter, so this is the same first page.
	accented := h.search("library/moby-dick.epub", "  WHÁLÉ ", "")
	if len(accented.Hits) != len(first.Hits) || accented.Hits[0] != first.Hits[0] || accented.NextCursor != first.NextCursor {
		t.Errorf("an accented query found %d hits, first %+v", len(accented.Hits), accented.Hits[0])
	}

	if page := h.search("library/moby-dick.epub", "zzqx", ""); len(page.Hits) != 0 || page.NextCursor != "" {
		t.Errorf("a phrase the book lacks found %+v", page)
	}
}

func TestSearchFoldsAccentsCaseAndSpacing(t *testing.T) {
	t.Parallel()
	h := newReaderHarness(t)
	h.write("cafe.epub", oneChapterEPUB(t, `<h1>Café</h1><p>A CAFE&#x301; crème, the captain’s<br/>cup.</p><p>cafe creme</p>`))

	page := h.search("cafe.epub", "café crème", "")
	if len(page.Hits) != 2 || page.NextCursor != "" {
		t.Fatalf("hits %+v", page)
	}
	// The first is written with a combining accent, which the match keeps.
	if l := page.Hits[0].Locator; l.Spine != 0 || l.Block != 1 || l.Offset != 2 || page.Hits[0].Length != 11 {
		t.Errorf("first hit %+v", page.Hits[0])
	}
	checkSnippet(t, page.Hits[0], "CAFE\u0301 crème")
	if l := page.Hits[1].Locator; l.Block != 2 || l.Offset != 0 {
		t.Errorf("second hit %+v", page.Hits[1])
	}
	// A straight apostrophe finds a curly one, and a space a line break,
	// which the snippet shows as a space.
	page = h.search("cafe.epub", "captain's cup", "")
	if len(page.Hits) != 1 {
		t.Fatalf("hits %+v", page)
	}
	checkSnippet(t, page.Hits[0], "captain’s cup")
	// The heading is a block like any other.
	if page := h.search("cafe.epub", "cafe", ""); len(page.Hits) != 3 || page.Hits[0].Locator.Block != 0 {
		t.Errorf("hits %+v", page)
	}
}

func TestSearchRefusesBadRequests(t *testing.T) {
	t.Parallel()
	h := newReaderHarness(t)
	h.write("library/moby-dick.epub", readFixture(t))
	h.write("protected.epub", smallEPUB(t, "", "META-INF/rights.xml", "<rights/>"))
	h.write("fixed.epub", smallEPUB(t, `<meta property="rendition:layout">pre-paginated</meta>`))

	for name, query := range map[string][]string{
		"one character":         {"q", "w"},
		"one accented letter":   {"q", " é\u0301 "},
		"only spaces":           {"q", "      "},
		"no query":              {},
		"a query too long":      {"q", strings.Repeat("ab", 51)},
		"a cursor of words":     {"q", "whale", "cursor", "next"},
		"a short cursor":        {"q", "whale", "cursor", "1.2"},
		"a cursor past the end": {"q", "whale", "cursor", "12.0.0"},
		"a negative cursor":     {"q", "whale", "cursor", "-1.0.0"},
		"a padded cursor":       {"q", "whale", "cursor", "01.0.0"},
		"a huge cursor":         {"q", "whale", "cursor", "99999999999999999999.0.0"},
	} {
		if w := h.get("search", append([]string{"path", "library/moby-dick.epub"}, query...)...); w.Code != http.StatusBadRequest {
			t.Errorf("%s = %d %s, want 400", name, w.Code, w.Body.String())
		}
	}
	for name, query := range map[string][]string{
		"no path":     {"q", "whale"},
		"a PDF":       {"path", "a.pdf", "q", "whale"},
		"a traversal": {"path", "../../etc/passwd.epub", "q", "whale"},
	} {
		if w := h.get("search", query...); w.Code != http.StatusBadRequest && w.Code != http.StatusNotFound {
			t.Errorf("%s = %d %s, want 400 or 404", name, w.Code, w.Body.String())
		}
	}
	if w := h.get("search", "path", "gone.epub", "q", "whale"); w.Code != http.StatusNotFound {
		t.Errorf("a missing book = %d", w.Code)
	}
	refusal(t, h.get("search", "path", "protected.epub", "q", "hello"), books.RefusalProtected)
	refusal(t, h.get("search", "path", "fixed.epub", "q", "hello"), books.RefusalFixedLayout)

	// A cursor's block or offset past its chapter's end continues from
	// there, which is the next chapter.
	page := h.search("library/moby-dick.epub", "whale", "1.999999.0")
	if len(page.Hits) == 0 || page.Hits[0].Locator.Spine < 2 {
		t.Errorf("first hit past the end of chapter 1: %+v", page.Hits)
	}
}

func TestSearchRefusesABookTheCallerCannotRead(t *testing.T) {
	t.Parallel()
	h := newReaderHarness(t)
	h.write("shared/small.epub", smallEPUB(t, ""))
	h.write("private/small.epub", smallEPUB(t, ""))

	h.principal = h.user("reader", "shared", authutil.AppBooks)
	if page := h.search("shared/small.epub", "hello", ""); len(page.Hits) != 1 {
		t.Errorf("shared book hits %+v", page)
	}
	if w := h.get("search", "path", "private/small.epub", "q", "hello"); w.Code != http.StatusNotFound || strings.Contains(w.Body.String(), "Hello") {
		t.Errorf("an unshared book = %d %s", w.Code, w.Body.String())
	}
	// An account whose apps do not open books searches none, shared or not.
	h.principal = h.user("writer", "shared", authutil.AppDocs)
	if w := h.get("search", "path", "shared/small.epub", "q", "hello"); w.Code != http.StatusNotFound {
		t.Errorf("an account without Books = %d", w.Code)
	}
}

func TestSearchIsRateLimited(t *testing.T) {
	t.Parallel()
	store := testkit.NewTempStorage(t)
	h := &readerHarness{t: t, filesDir: store.FilesPath, database: dbtest.NewDB(t), principal: accessutil.System}
	h.engine = testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return h.principal }),
		testkit.WithRouter(books.NewRouter(books.Deps{
			Database:          h.database,
			IOSemaphore:       iosemutil.New(),
			SearchRateLimiter: ratelimitutil.NewWithRate(0, 2),
			Storage:           store.Service,
			VFSRegistry:       store.Registry,
		})),
	)
	h.write("small.epub", smallEPUB(t, ""))
	for i := range 2 {
		if w := h.get("search", "path", "small.epub", "q", "hello"); w.Code != http.StatusOK {
			t.Fatalf("search %d = %d %s", i, w.Code, w.Body.String())
		}
	}
	w := h.get("search", "path", "small.epub", "q", "hello")
	if w.Code != http.StatusTooManyRequests || w.Header().Get("Retry-After") == "" {
		t.Errorf("a third search = %d %v", w.Code, w.Header())
	}
}

// A book of many small chapters is searched over several requests, each
// opening a bounded number of them, and every hit is found once.
func TestSearchBoundsTheChaptersOneRequestReads(t *testing.T) {
	t.Parallel()
	const chapters = 150
	h := newReaderHarness(t)
	h.write("many.epub", manyChapterEPUB(t, chapters))

	first := h.search("many.epub", "needle", "")
	if len(first.Hits) == 0 || len(first.Hits) >= chapters || first.NextCursor == "" {
		t.Fatalf("first page: %d hits, cursor %q", len(first.Hits), first.NextCursor)
	}
	second := h.search("many.epub", "needle", first.NextCursor)
	if got := len(first.Hits) + len(second.Hits); got != chapters || second.NextCursor != "" {
		t.Errorf("%d + %d hits, cursor %q", len(first.Hits), len(second.Hits), second.NextCursor)
	}
	if second.Hits[0].Locator.Spine != len(first.Hits) || second.Hits[0].Chapter != fmt.Sprintf("Part %d", len(first.Hits)) {
		t.Errorf("second page starts at %+v", second.Hits[0])
	}
}

// A request canceled before the scan starts answers nothing rather than
// reading the book.
func TestSearchHonorsCancellation(t *testing.T) {
	t.Parallel()
	data := readFixture(t)
	book, err := epubutil.Open(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	_, err = books.SearchBook(books.SearchParams{Ctx: ctx, Source: bytes.NewReader(data), Size: int64(len(data)), Book: book, Query: "whale"})
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("a canceled search = %v", err)
	}
}

func TestSearchFiftyMegabyteChapterHeap(t *testing.T) {
	// Not parallel: it measures the whole process's heap.
	if testing.Short() {
		t.Skip("builds a 50 MB book")
	}
	data := longChapterEPUB(t, 50<<20)
	book, err := epubutil.Open(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		t.Fatal(err)
	}
	var result books.SearchResult
	peak := peakHeap(func() {
		result, err = books.SearchBook(books.SearchParams{
			Ctx: context.Background(), Source: bytes.NewReader(data), Size: int64(len(data)), Book: book, Query: "narwhal",
		})
	})
	if err != nil || len(result.Hits) != 1 || result.Hits[0].Snippet != "A narwhal." || result.NextCursor != "" {
		t.Fatalf("result %+v, err %v", result, err)
	}
	t.Logf("peak heap %d KiB", peak>>10)
	if peak > 12<<20 {
		t.Errorf("searching a 50 MB chapter held %d MiB of heap at its peak", peak>>20)
	}
}

// peakHeap runs fn and reports the most heap it held above what was held
// before, sampled while it ran, with the collector running often.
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
			case <-time.After(5 * time.Millisecond):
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

// writeEPUB zips parts, name then content, storing chapters uncompressed.
func writeEPUB(t *testing.T, parts []string, chapter func(io.Writer) error) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for i := 0; i+1 < len(parts); i += 2 {
		w, err := zw.Create(parts[i])
		if err != nil {
			t.Fatal(err)
		}
		if _, err := io.WriteString(w, parts[i+1]); err != nil {
			t.Fatal(err)
		}
	}
	if chapter != nil {
		w, err := zw.CreateHeader(&zip.FileHeader{Name: "OEBPS/long.xhtml", Method: zip.Store})
		if err != nil {
			t.Fatal(err)
		}
		if err := chapter(w); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

const searchContainer = `<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>` +
	`<rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`

// manyChapterEPUB is a book of n one-line chapters, each holding "needle"
// once, with a contents entry per chapter.
func manyChapterEPUB(t *testing.T, n int) []byte {
	t.Helper()
	var manifest, spine, nav strings.Builder
	parts := []string{"META-INF/container.xml", searchContainer}
	for i := range n {
		fmt.Fprintf(&manifest, `<item id="c%d" href="c%d.xhtml" media-type="application/xhtml+xml"/>`, i, i)
		fmt.Fprintf(&spine, `<itemref idref="c%d"/>`, i)
		fmt.Fprintf(&nav, `<li><a href="c%d.xhtml">Part %d</a></li>`, i, i)
		parts = append(parts, fmt.Sprintf("OEBPS/c%d.xhtml", i),
			fmt.Sprintf(`<html xmlns="http://www.w3.org/1999/xhtml"><body><p>Part %d holds a needle.</p></body></html>`, i))
	}
	parts = append(parts,
		"OEBPS/content.opf", `<package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">`+
			`<dc:title>Many</dc:title></metadata><manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>`+
			manifest.String()+`</manifest><spine>`+spine.String()+`</spine></package>`,
		"OEBPS/nav.xhtml", `<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><body>`+
			`<nav epub:type="toc"><ol>`+nav.String()+`</ol></nav></body></html>`,
	)
	return writeEPUB(t, parts, nil)
}

// oneChapterEPUB is a book of one chapter whose body is body.
func oneChapterEPUB(t *testing.T, body string) []byte {
	t.Helper()
	return writeEPUB(t, []string{
		"META-INF/container.xml", searchContainer,
		"OEBPS/content.opf", `<package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">` +
			`<dc:title>One</dc:title></metadata><manifest><item id="c" href="c.xhtml" media-type="application/xhtml+xml"/></manifest>` +
			`<spine><itemref idref="c"/></spine></package>`,
		"OEBPS/c.xhtml", `<html xmlns="http://www.w3.org/1999/xhtml"><body>` + body + `</body></html>`,
	}, nil)
}

// longChapterEPUB is a book of one chapter of about size bytes of short
// paragraphs with one narwhal among them, stored uncompressed so its ratio is no reason to refuse it.
func longChapterEPUB(t *testing.T, size int) []byte {
	t.Helper()
	parts := []string{
		"META-INF/container.xml", searchContainer,
		"OEBPS/content.opf", `<package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">` +
			`<dc:title>Long</dc:title></metadata><manifest><item id="c" href="long.xhtml" media-type="application/xhtml+xml"/></manifest>` +
			`<spine><itemref idref="c"/></spine></package>`,
	}
	return writeEPUB(t, parts, func(w io.Writer) error {
		head, tail := "<html><body>", "</body></html>"
		para := "<p>" + strings.Repeat("Call me Ishmael, the whale said. ", 30) + "</p>\n"
		chunk := strings.Repeat(para, 64)
		if _, err := io.WriteString(w, head); err != nil {
			return err
		}
		planted := false
		for written := len(head) + len(tail); written < size; written += len(chunk) {
			if !planted && written > size/5 {
				// One narwhal, past ten megabytes, that only a scan of
				// the chapter that far finds.
				planted = true
				if _, err := io.WriteString(w, "<p>A narwhal.</p>"); err != nil {
					return err
				}
			}
			if _, err := io.WriteString(w, chunk); err != nil {
				return err
			}
		}
		_, err := io.WriteString(w, tail)
		return err
	})
}
