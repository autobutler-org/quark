package books

// cspell:ignore xref startxref endobj objstm nendstream APDF Moby Brontë

import (
	"bytes"
	"compress/zlib"
	"errors"
	"fmt"
	"os"
	"runtime"
	"testing"
)

// buildPDF writes a PDF of the given objects, numbered from 1, with a
// classic cross-reference table and trailer naming /Root 1 0 R plus extra.
func buildPDF(objects []string, extra string) []byte {
	var b bytes.Buffer
	b.WriteString("%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
	offsets := make([]int, len(objects))
	for i, obj := range objects {
		offsets[i] = b.Len()
		fmt.Fprintf(&b, "%d 0 obj\n%s\nendobj\n", i+1, obj)
	}
	xref := b.Len()
	fmt.Fprintf(&b, "xref\n0 %d\n0000000000 65535 f \n", len(objects)+1)
	for _, off := range offsets {
		fmt.Fprintf(&b, "%010d 00000 n \n", off)
	}
	fmt.Fprintf(&b, "trailer\n<< /Size %d /Root 1 0 R %s >>\nstartxref\n%d\n%%%%EOF\n", len(objects)+1, extra, xref)
	return b.Bytes()
}

// infoPDF is a three-page PDF whose information dictionary is object 3.
func infoPDF(info string) []byte {
	return buildPDF([]string{
		"<< /Type /Catalog /Pages 2 0 R >>",
		"<< /Type /Pages /Kids [] /Count 3 >>",
		info,
	}, "/Info 3 0 R")
}

func readPDF(t testing.TB, data []byte) (pdfInfo, error) {
	t.Helper()
	return readPDFInfo(bytes.NewReader(data), int64(len(data)))
}

func TestPDFInformationDictionary(t *testing.T) {
	t.Parallel()
	// The author is UTF-16BE behind its byte order mark: "Brontë".
	data := infoPDF(`<< /Title (Moby\055Dick \(or, The Whale\)) /Author <FEFF00420072006F006E007400EB> >>`)
	info, err := readPDF(t, data)
	if err != nil {
		t.Fatal(err)
	}
	want := pdfInfo{Title: "Moby-Dick (or, The Whale)", Author: "Brontë", PageCount: 3}
	if info != want {
		t.Fatalf("got %+v, want %+v", info, want)
	}
}

func TestPDFDocEncoding(t *testing.T) {
	t.Parallel()
	info, err := readPDF(t, infoPDF(`<< /Title <93A0E9> >>`))
	if err != nil {
		t.Fatal(err)
	}
	if info.Title != "ﬁ€é" {
		t.Fatalf("title %q", info.Title)
	}
}

func TestPDFWithoutInformationDictionary(t *testing.T) {
	t.Parallel()
	data := buildPDF([]string{"<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Count 7 >>"}, "")
	info, err := readPDF(t, data)
	if err != nil {
		t.Fatal(err)
	}
	if info != (pdfInfo{PageCount: 7}) {
		t.Fatalf("got %+v", info)
	}
}

func TestPDFEncrypted(t *testing.T) {
	t.Parallel()
	data := buildPDF([]string{
		"<< /Type /Catalog /Pages 2 0 R >>",
		"<< /Type /Pages /Count 1 >>",
		"<< /Title (scrambled) >>",
		"<< /Filter /Standard /V 2 >>",
	}, "/Info 3 0 R /Encrypt 4 0 R")
	if _, err := readPDF(t, data); !errors.Is(err, errPDFEncrypted) {
		t.Fatalf("err = %v, want errPDFEncrypted", err)
	}
}

func TestPDFIncrementalUpdate(t *testing.T) {
	t.Parallel()
	base := infoPDF("<< /Title (Old) >>")
	// Append a new Info object and a table naming the old one with /Prev.
	var b bytes.Buffer
	b.Write(base)
	off := b.Len()
	b.WriteString("3 0 obj\n<< /Title (New) >>\nendobj\n")
	xref := b.Len()
	prev := bytes.Index(base, []byte("\nxref\n")) + 1
	fmt.Fprintf(&b, "xref\n3 1\n%010d 00000 n \ntrailer\n<< /Size 4 /Root 1 0 R /Info 3 0 R /Prev %d >>\nstartxref\n%d\n%%%%EOF\n", off, prev, xref)
	info, err := readPDF(t, b.Bytes())
	if err != nil {
		t.Fatal(err)
	}
	if info.Title != "New" || info.PageCount != 3 {
		t.Fatalf("got %+v", info)
	}
}

func TestPDFPrevLoop(t *testing.T) {
	t.Parallel()
	data := infoPDF("<< /Title (Loop) >>")
	xref := bytes.Index(data, []byte("\nxref\n")) + 1
	data = bytes.Replace(data, []byte("/Info 3 0 R"), fmt.Appendf(nil, "/Info 3 0 R /Prev %d", xref), 1)
	if _, err := readPDF(t, data); !errors.Is(err, errPDFMalformed) {
		t.Fatalf("err = %v, want a loop refused", err)
	}
}

// TestPDFFixture reads the repository's sample PDF, whose cross-reference
// data is a compressed stream with a PNG predictor and whose objects sit in
// object streams.
func TestPDFFixture(t *testing.T) {
	t.Parallel()
	data, err := os.ReadFile("../../datalinks/example/data/files/books/001-part.pdf")
	if err != nil {
		t.Fatal("fixture missing:", err)
	}
	info, err := readPDF(t, data)
	if err != nil {
		t.Fatal(err)
	}
	if info.PageCount < 1 {
		t.Fatalf("got %+v, want pages", info)
	}
}

func TestPDFTruncatedNeverPanics(t *testing.T) {
	t.Parallel()
	data := infoPDF("<< /Title (Truncated) /Author (Someone) >>")
	for n := range len(data) {
		_, _ = readPDF(t, data[:n])
	}
	// Cut anywhere but the very end, the startxref is gone.
	if _, err := readPDF(t, data[:len(data)-20]); err == nil {
		t.Fatal("a truncated pdf read without error")
	}
}

func TestPDFNotAPDF(t *testing.T) {
	t.Parallel()
	if _, err := readPDF(t, []byte("PK\x03\x04 this is a zip")); !errors.Is(err, errPDFMalformed) {
		t.Fatalf("err = %v", err)
	}
}

// allocated reports how many bytes fn allocates on the heap.
func allocated(fn func()) uint64 {
	runtime.GC()
	var before, after runtime.MemStats
	runtime.ReadMemStats(&before)
	fn()
	runtime.ReadMemStats(&after)
	return after.TotalAlloc - before.TotalAlloc
}

// xrefStreamPDF is a PDF whose cross-reference stream carries the given
// dictionary entries and data.
func xrefStreamPDF(dict string, data []byte) []byte {
	var b bytes.Buffer
	b.WriteString("%PDF-1.5\n")
	off := b.Len()
	fmt.Fprintf(&b, "1 0 obj\n<< /Type /XRef %s /Length %d >>\nstream\n", dict, len(data))
	b.Write(data)
	b.WriteString("\nendstream\nendobj\n")
	fmt.Fprintf(&b, "startxref\n%d\n%%%%EOF\n", off)
	return b.Bytes()
}

// TestPDFHugeDeclarationsFailWithoutAllocating offers PDFs that declare
// huge objects: a stream that inflates to 64 MiB, a cross-reference stream
// naming a trillion entries, a stream whose /Length is past the file, and a
// table subsection of a trillion entries. Each is refused, and none
// allocates much past one stream's bound: the bomb's buffer doubles up to
// it, and is dropped once a byte past it arrives.
func TestPDFHugeDeclarationsFailWithoutAllocating(t *testing.T) {
	// Not parallel: it measures the whole process's heap.
	var bomb bytes.Buffer
	zw, _ := zlib.NewWriterLevel(&bomb, zlib.BestCompression)
	zero := make([]byte, 1<<20)
	for range 64 {
		_, _ = zw.Write(zero)
	}
	_ = zw.Close()

	table := []byte("%PDF-1.4\nxref\n0 1000000000000\n0000000000 65535 f \ntrailer\n<< /Size 1 >>\nstartxref\n9\n%%EOF\n")
	cases := map[string][]byte{
		"inflation bomb":      xrefStreamPDF("/Filter /FlateDecode /W [1 2 1] /Size 4", bomb.Bytes()),
		"trillion entries":    xrefStreamPDF("/W [1 8 8] /Index [0 1000000000000]", []byte{1, 0, 0}),
		"length past the end": bytes.Replace(xrefStreamPDF("/W [1 2 1] /Size 1", []byte{1, 0, 9, 0}), []byte("/Length 4"), []byte("/Length 1099511627776"), 1),
		"trillion subsection": table,
	}
	for name, data := range cases {
		t.Run(name, func(t *testing.T) {
			var err error
			got := allocated(func() { _, err = readPDF(t, data) })
			if err == nil {
				t.Fatal("read without error")
			}
			if got > 6*pdfMaxStreamBytes {
				t.Fatalf("allocated %d bytes", got)
			}
		})
	}
}

// FuzzReadPDFInfo feeds the reader corrupt PDFs; it must never panic.
func FuzzReadPDFInfo(f *testing.F) {
	f.Add(infoPDF(`<< /Title (Seed) /Author <FEFF0041> >>`))
	f.Add(buildPDF([]string{"<< /Type /Catalog /Pages 2 0 R >>", "<< /Count 2 >>"}, ""))
	f.Add(xrefStreamPDF("/W [1 2 1] /Size 2", []byte{0, 0, 0, 0, 1, 0, 9, 0}))
	f.Add([]byte("%PDF-1.7\nstartxref\n0\n%%EOF"))
	if data, err := os.ReadFile("../../datalinks/example/data/files/books/001-part.pdf"); err == nil {
		f.Add(data)
	}
	f.Fuzz(func(t *testing.T, data []byte) {
		_, _ = readPDF(t, data)
	})
}
