package epubutil_test

// cspell:ignore epubutil moby oebps itemref idref

import (
	"archive/zip"
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"os"
	"runtime"
	"runtime/debug"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/util/docreadutil"
	"github.com/autobutler-org/quark/pkg/util/epubutil"
)

// chapterLine is one line of a chapter's stream, as much of it as these
// tests read.
type chapterLine struct {
	Type      string                 `json:"type"`
	What      string                 `json:"what"`
	Part      string                 `json:"part"`
	Truncated bool                   `json:"truncated"`
	Runs      []docreadutil.Run      `json:"runs"`
	Rows      []docreadutil.TableRow `json:"rows"`
}

// writeChapter streams one chapter of data and parses its lines, failing
// the test unless the stream runs from a meta line to an end line.
func writeChapter(t testing.TB, data []byte, book *epubutil.Book, spine int) ([]chapterLine, docreadutil.ConvertResult) {
	t.Helper()
	var out bytes.Buffer
	result, err := epubutil.WriteChapter(epubutil.ChapterParams{
		Source: bytes.NewReader(data), Size: int64(len(data)), Book: book, Spine: spine, Out: &out,
	})
	if err != nil {
		t.Fatalf("WriteChapter(%d): %v", spine, err)
	}
	var lines []chapterLine
	sc := bufio.NewScanner(&out)
	sc.Buffer(nil, 64<<20)
	for sc.Scan() {
		var l chapterLine
		if err := json.Unmarshal(sc.Bytes(), &l); err != nil {
			t.Fatalf("line %d is not JSON: %v", len(lines), err)
		}
		lines = append(lines, l)
	}
	if len(lines) < 2 || lines[0].Type != "meta" || lines[len(lines)-1].Type != "end" {
		t.Fatalf("chapter %d does not run from meta to end: %d lines", spine, len(lines))
	}
	return lines, result
}

func TestMobyDickStreamsEveryChapter(t *testing.T) {
	t.Parallel()
	data, err := os.ReadFile("../../../datalinks/example/data/files/books/moby-dick.epub")
	if err != nil {
		t.Fatal(err)
	}
	book := mustOpen(t, data)
	words := 0
	for i := range book.Spine {
		lines, result := writeChapter(t, data, book, i)
		if result.Truncated {
			t.Errorf("chapter %d was truncated", i)
		}
		for _, l := range lines {
			// The fixture holds no script, frame, form, media or drawing.
			if l.Type == "omitted" {
				t.Errorf("chapter %d omits a %s", i, l.What)
			}
			for _, r := range l.Runs {
				if r.Locator != nil && (r.Locator.Spine < 0 || r.Locator.Spine >= len(book.Spine)) {
					t.Errorf("chapter %d links to spine %d", i, r.Locator.Spine)
				}
			}
		}
		words += result.Words
	}
	// The cover page is an <svg> wrapping the cover image.
	lines, _ := writeChapter(t, data, book, 0)
	if lines[1].Type != "image" || lines[1].Part != book.Cover {
		t.Errorf("the cover page is %+v, want the image %s", lines[1], book.Cover)
	}
	if words < 200_000 {
		t.Errorf("the book reads as %d words", words)
	}
}

func TestWriteChapterResolvesAcrossDirectories(t *testing.T) {
	t.Parallel()
	chapter := `<html><head><link rel="stylesheet" href="../styles/a.css"/></head><body>` +
		`<p class="em">Go to <a href="ch%202.xhtml#s2">two</a>.</p><img src="../images/cover%20art.jpg"/></body></html>`
	data := epub3(t, "OEBPS/styles/a.css", ".em { font-style: italic }")
	data = replaceEntry(t, data, "OEBPS/text/ch1.xhtml", chapter)
	book := mustOpen(t, data)
	lines, _ := writeChapter(t, data, book, 0)
	runs := lines[1].Runs
	if len(runs) != 3 || !runs[0].Italic || runs[1].Locator == nil || runs[1].Locator.Spine != 1 || runs[1].Locator.Anchor != "s2" {
		t.Fatalf("runs = %+v", runs)
	}
	if lines[2].Type != "image" || lines[2].Part != "OEBPS/images/cover art.jpg" {
		t.Fatalf("image = %+v", lines[2])
	}
}

func TestWriteChapterRefuses(t *testing.T) {
	t.Parallel()
	data := epub3(t)
	book := mustOpen(t, data)
	protected := *book
	protected.Protected = true
	notText := *book
	notText.Spine = append([]epubutil.SpineItem{{Part: "OEBPS/images/cover art.jpg", MediaType: "image/jpeg"}}, book.Spine...)
	cases := []struct {
		name  string
		book  *epubutil.Book
		spine int
		want  error
	}{
		{"no book", nil, 0, epubutil.ErrNoChapter},
		{"before the spine", book, -1, epubutil.ErrNoChapter},
		{"past the spine", book, len(book.Spine), epubutil.ErrNoChapter},
		{"protected", &protected, 0, epubutil.ErrProtected},
		{"not text", &notText, 0, epubutil.ErrNoChapter},
	}
	for _, c := range cases {
		var out bytes.Buffer
		_, err := epubutil.WriteChapter(epubutil.ChapterParams{Source: bytes.NewReader(data), Size: int64(len(data)), Book: c.book, Spine: c.spine, Out: &out})
		if !errors.Is(err, c.want) || out.Len() != 0 {
			t.Errorf("%s: err = %v, wrote %d bytes", c.name, err, out.Len())
		}
	}
}

func TestChapterPastTheCapIsRefused(t *testing.T) {
	t.Parallel()
	data := storedChapterEPUB(t, epubutil.MaxChapterBytes+1)
	book := mustOpen(t, data)
	var out bytes.Buffer
	_, err := epubutil.WriteChapter(epubutil.ChapterParams{Source: bytes.NewReader(data), Size: int64(len(data)), Book: book, Spine: 0, Out: &out})
	if !errors.Is(err, epubutil.ErrTooLarge) || out.Len() != 0 {
		t.Fatalf("err = %v, wrote %d bytes", err, out.Len())
	}
}

func TestFiftyMegabyteParagraphStreams(t *testing.T) {
	if testing.Short() {
		t.Skip("builds a 50 MB book")
	}
	data := storedChapterEPUB(t, 50<<20)
	book := mustOpen(t, data)
	var result docreadutil.ConvertResult
	var err error
	peak := peakHeap(func() {
		result, err = epubutil.WriteChapter(epubutil.ChapterParams{
			Source: bytes.NewReader(data), Size: int64(len(data)), Book: book, Spine: 0, Out: io.Discard,
		})
	})
	if err != nil {
		t.Fatal(err)
	}
	// The output bound stops it, a paragraph at a time.
	if !result.Truncated || result.Blocks < 10 || result.Words < 1_000_000 {
		t.Fatalf("result = %+v", result)
	}
	if peak > 16<<20 {
		t.Errorf("a 50 MB paragraph held %d MiB of heap at its peak", peak>>20)
	}
}

// storedChapterEPUB is an EPUB whose one chapter is a paragraph of about
// size bytes, stored uncompressed so its ratio is no reason to refuse it.
func storedChapterEPUB(t testing.TB, size int) []byte {
	t.Helper()
	const opf = `<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0">` +
		`<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Long</dc:title></metadata>` +
		`<manifest><item id="c" href="c.xhtml" media-type="application/xhtml+xml"/></manifest>` +
		`<spine><itemref idref="c"/></spine></package>`
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for _, p := range [][2]string{{"META-INF/container.xml", containerXML}, {"OEBPS/content.opf", opf}} {
		w, err := zw.Create(p[0])
		if err != nil {
			t.Fatal(err)
		}
		if _, err := io.WriteString(w, p[1]); err != nil {
			t.Fatal(err)
		}
	}
	w, err := zw.CreateHeader(&zip.FileHeader{Name: "OEBPS/c.xhtml", Method: zip.Store})
	if err != nil {
		t.Fatal(err)
	}
	head, tail := "<html><body><p>", "</p></body></html>"
	words := strings.Repeat("whale ", 1<<14)
	if _, err := io.WriteString(w, head); err != nil {
		t.Fatal(err)
	}
	for written := len(head) + len(tail); written < size; written += len(words) {
		chunk := words[:min(len(words), size-written)]
		if _, err := io.WriteString(w, chunk); err != nil {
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
// before, sampled while it ran. The collector runs often meanwhile, so the
// heap tracks what is live rather than garbage not yet collected.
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

// replaceEntry rewrites one entry of a zip.
func replaceEntry(t testing.TB, data []byte, name, body string) []byte {
	t.Helper()
	zr, err := zip.NewReader(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		t.Fatal(err)
	}
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for _, f := range zr.File {
		if f.Name == name {
			w, err := zw.Create(name)
			if err != nil {
				t.Fatal(err)
			}
			if _, err := io.WriteString(w, body); err != nil {
				t.Fatal(err)
			}
			continue
		}
		if err := zw.Copy(f); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}
