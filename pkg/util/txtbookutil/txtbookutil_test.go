package txtbookutil

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"unicode/utf16"
	"unicode/utf8"

	"github.com/autobutler-org/quark/pkg/util/docreadutil"
)

// update rewrites golden fixtures under testdata:
// go test ./pkg/util/txtbookutil -run TestGolden -update
var update = flag.Bool("update", false, "rewrite golden test outputs")

// TestGoldenGutenberg verifies TOC discovery, chapter splitting, and NDJSON
// block output for a Project Gutenberg-style plain-text book.
func TestGoldenGutenberg(t *testing.T) {
	raw, err := os.ReadFile(filepath.Join("testdata", "gutenberg.txt"))
	if err != nil {
		t.Fatal(err)
	}
	r := bytes.NewReader(raw)
	book, err := Open(r, int64(len(raw)))
	if err != nil {
		t.Fatalf("Open: %v", err)
	}
	if book.Encoding != EncodingUTF8 {
		t.Fatalf("Encoding = %q, want %q", book.Encoding, EncodingUTF8)
	}

	var got bytes.Buffer
	contentsJSON, err := json.MarshalIndent(book.Contents, "", "  ")
	if err != nil {
		t.Fatal(err)
	}
	got.WriteString("=== CONTENTS ===\n")
	got.Write(contentsJSON)
	got.WriteByte('\n')

	for i := range book.Chapters {
		fmt.Fprintf(&got, "=== CHAPTER %d (%s) ===\n", i, book.Chapters[i].Part)
		res, err := WriteChapter(ChapterParams{
			Source: r,
			Size:   int64(len(raw)),
			Book:   book,
			Spine:  i,
			Out:    &got,
		})
		if err != nil {
			t.Fatalf("WriteChapter(%d): %v", i, err)
		}
		if res.Truncated {
			t.Errorf("chapter %d unexpectedly truncated", i)
		}
	}

	goldenPath := filepath.Join("testdata", "gutenberg.golden")
	if *update {
		if err := os.WriteFile(goldenPath, got.Bytes(), 0o644); err != nil {
			t.Fatal(err)
		}
		return
	}
	want, err := os.ReadFile(goldenPath)
	if err != nil {
		t.Fatalf("reading golden %s (run with -update to create): %v", goldenPath, err)
	}
	if got.String() != string(want) {
		t.Fatalf("golden mismatch:\n--- got ---\n%s\n--- want ---\n%s", got.String(), string(want))
	}
}

func TestEncodings(t *testing.T) {
	const sample = "PROLOGUE\r\n\r\nCaf\u00e9 \u2014 \u201cHello\u201d\r\n"

	encodeUTF16 := func(s string, order binary.ByteOrder, bom [2]byte) []byte {
		units := utf16.Encode([]rune(s))
		out := make([]byte, 2+len(units)*2)
		out[0], out[1] = bom[0], bom[1]
		for i, u := range units {
			order.PutUint16(out[2+i*2:], u)
		}
		return out
	}

	// Windows-1252 bytes for "PROLOGUE\r\n\r\nCafé — “Hello”\r\n".
	win1252 := []byte("PROLOGUE\r\n\r\nCaf\xe9 \x97 \x93Hello\x94\r\n")

	cases := []struct {
		name    string
		data    []byte
		wantEnc Encoding
		wantTxt string
	}{
		{
			name:    "UTF-8 without BOM",
			data:    []byte(sample),
			wantEnc: EncodingUTF8,
			wantTxt: "Caf\u00e9 \u2014 \u201cHello\u201d",
		},
		{
			name:    "UTF-8 with BOM",
			data:    append([]byte{0xEF, 0xBB, 0xBF}, []byte(sample)...),
			wantEnc: EncodingUTF8,
			wantTxt: "Caf\u00e9 \u2014 \u201cHello\u201d",
		},
		{
			name:    "UTF-16 LE with BOM and surrogate pair",
			data:    encodeUTF16(sample+"Star \U0001F31F\n", binary.LittleEndian, [2]byte{0xFF, 0xFE}),
			wantEnc: EncodingUTF16LE,
			wantTxt: "Caf\u00e9 \u2014 \u201cHello\u201d Star \U0001F31F",
		},
		{
			name:    "UTF-16 BE with BOM",
			data:    encodeUTF16(sample, binary.BigEndian, [2]byte{0xFE, 0xFF}),
			wantEnc: EncodingUTF16BE,
			wantTxt: "Caf\u00e9 \u2014 \u201cHello\u201d",
		},
		{
			name:    "Windows-1252 fallback",
			data:    win1252,
			wantEnc: EncodingWindows1252,
			wantTxt: "Caf\u00e9 \u2014 \u201cHello\u201d",
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			r := bytes.NewReader(tc.data)
			book, err := Open(r, int64(len(tc.data)))
			if err != nil {
				t.Fatalf("Open: %v", err)
			}
			if book.Encoding != tc.wantEnc {
				t.Fatalf("Encoding = %q, want %q", book.Encoding, tc.wantEnc)
			}
			if len(book.Contents) != 1 || book.Contents[0].Title != "PROLOGUE" {
				t.Fatalf("Contents = %+v, want [PROLOGUE]", book.Contents)
			}
			blocks := readChapterBlocks(t, r, int64(len(tc.data)), book, 0)
			if len(blocks) != 2 {
				t.Fatalf("blocks = %+v, want 2 blocks", blocks)
			}
			if blocks[0].Type != docreadutil.BlockHeading || blocks[0].Runs[0].Text != "PROLOGUE" {
				t.Errorf("block[0] = %+v, want heading PROLOGUE", blocks[0])
			}
			if blocks[1].Type != docreadutil.BlockParagraph || blocks[1].Runs[0].Text != tc.wantTxt {
				t.Errorf("block[1] = %+v, want paragraph %q", blocks[1], tc.wantTxt)
			}
		})
	}

	// Late Windows-1252 byte after >64 KiB of pure ASCII still switches cleanly.
	t.Run("Windows-1252 after 64 KiB ASCII prefix", func(t *testing.T) {
		var buf bytes.Buffer
		for buf.Len() < readBufSize+1024 {
			buf.WriteString("Simple ASCII paragraph line.\n\n")
		}
		buf.WriteString("Caf\xe9\n")
		data := buf.Bytes()
		r := bytes.NewReader(data)
		book, err := Open(r, int64(len(data)))
		if err != nil {
			t.Fatalf("Open: %v", err)
		}
		if book.Encoding != EncodingWindows1252 {
			t.Fatalf("Encoding = %q, want %q", book.Encoding, EncodingWindows1252)
		}
		last := readChapterBlocks(t, r, int64(len(data)), book, len(book.Chapters)-1)
		if len(last) == 0 || last[len(last)-1].Runs[0].Text != "Caf\u00e9" {
			t.Fatalf("last block = %+v, want Café", last)
		}
	})
}

func TestHeadingsAndEdgeCases(t *testing.T) {
	// Empty and BOM-only files return 0 chapters without error.
	for name, raw := range map[string][]byte{
		"empty":     nil,
		"utf8-bom":  {0xEF, 0xBB, 0xBF},
		"utf16-bom": {0xFF, 0xFE},
	} {
		book, err := Open(bytes.NewReader(raw), int64(len(raw)))
		if err != nil {
			t.Fatalf("%s: Open: %v", name, err)
		}
		if len(book.Chapters) != 0 || len(book.Contents) != 0 {
			t.Errorf("%s: got %d chapters, %d contents; want 0, 0", name, len(book.Chapters), len(book.Contents))
		}
	}

	// Single-letter Roman numeral "I" followed by blank line IS a heading,
	// while "I\nwent home." is a paragraph.
	input := "I\n\nFirst section.\n\nI\nwent home.\n\n\"STOP!\"\n\nChapters are short.\n\nchapter 2\nSecond section.\n"
	r := bytes.NewReader([]byte(input))
	book, err := Open(r, int64(len(input)))
	if err != nil {
		t.Fatalf("Open: %v", err)
	}
	wantTitles := []string{"I", "chapter 2"}
	if len(book.Contents) != len(wantTitles) {
		t.Fatalf("Contents = %+v, want %v", book.Contents, wantTitles)
	}
	for i, want := range wantTitles {
		if book.Contents[i].Title != want {
			t.Errorf("Contents[%d].Title = %q, want %q", i, book.Contents[i].Title, want)
		}
	}
	// Verify "I\nwent home." stayed joined as one paragraph.
	ch0 := readChapterBlocks(t, r, int64(len(input)), book, 0)
	foundJoined := false
	for _, b := range ch0 {
		if b.Type == docreadutil.BlockParagraph && len(b.Runs) > 0 && b.Runs[0].Text == "I went home." {
			foundJoined = true
		}
	}
	if !foundJoined {
		t.Errorf("expected paragraph %q in chapter 0, got %+v", "I went home.", ch0)
	}

	// Out-of-bounds spine returns ErrNoChapter before writing anything.
	var out bytes.Buffer
	_, err = WriteChapter(ChapterParams{
		Source: r,
		Size:   int64(len(input)),
		Book:   book,
		Spine:  len(book.Chapters),
		Out:    &out,
	})
	if !errors.Is(err, ErrNoChapter) {
		t.Fatalf("out-of-range WriteChapter err = %v, want ErrNoChapter", err)
	}
	if out.Len() != 0 {
		t.Errorf("out-of-range WriteChapter wrote %d bytes", out.Len())
	}
}

func TestLongFileChapterSplitting(t *testing.T) {
	// 5 MiB plain-text file with paragraphs and NO headings must split into
	// bounded chapters at paragraph boundaries (never one giant 5 MiB chapter).
	const para = "The quick brown fox jumps over the lazy dog beside the quiet river.\n\n"
	const targetSize = 5 << 20
	repeats := (targetSize + len(para) - 1) / len(para)
	src := &repeatingReaderAt{pattern: []byte(para), total: int64(repeats * len(para))}

	book, err := Open(src, src.total)
	if err != nil {
		t.Fatalf("Open: %v", err)
	}
	if len(book.Chapters) < 50 {
		t.Fatalf("len(Chapters) = %d, want >= 50 for a 5 MiB file", len(book.Chapters))
	}
	if len(book.Contents) != 0 {
		t.Errorf("len(Contents) = %d, want 0 when file has no headings", len(book.Contents))
	}
	for i, ch := range book.Chapters {
		span := ch.End - ch.Start
		if span <= 0 || span > TargetChapterBytes+int64(len(para))*2 {
			t.Fatalf("chapter %d span = %d, out of bounded range", i, span)
		}
		if i > 0 && ch.Start != book.Chapters[i-1].End {
			t.Fatalf("chapter %d Start=%d != prev End=%d", i, ch.Start, book.Chapters[i-1].End)
		}
	}
	// Spot-check a chapter streams whole paragraphs without cutting any in half.
	blocks := readChapterBlocks(t, src, src.total, book, 10)
	if len(blocks) == 0 {
		t.Fatal("chapter 10 produced 0 blocks")
	}
	wantLine := strings.TrimSpace(para)
	for i, b := range blocks {
		if b.Type != docreadutil.BlockParagraph || b.Runs[0].Text != wantLine {
			t.Fatalf("chapter 10 block %d = %+v, want intact paragraph %q", i, b, wantLine)
		}
	}
}

// TestHeapBounded_200MBNoLineBreaks proves that a synthetic 200 MiB text stream
// with ZERO line breaks is split into bounded chapters and bounded paragraphs
// while keeping heap strictly bounded.
func TestHeapBounded_200MBNoLineBreaks(t *testing.T) {
	const fileSize = 200 << 20 // 200 MiB
	// Multi-byte UTF-8 pattern with no newlines and no spaces to exercise
	// worst-case rune-boundary splitting across 200 MiB.
	pattern := []byte("ab\u00e9\u4e2d")
	src := &repeatingReaderAt{pattern: pattern, total: fileSize}

	runtime.GC()
	var before runtime.MemStats
	runtime.ReadMemStats(&before)

	book, err := OpenContext(context.Background(), src, fileSize)
	if err != nil {
		t.Fatalf("OpenContext(200 MiB): %v", err)
	}

	wantMinChapters := int(fileSize/TargetChapterBytes) - 1
	if len(book.Chapters) < wantMinChapters {
		t.Fatalf("len(Chapters) = %d, want >= %d", len(book.Chapters), wantMinChapters)
	}
	var covered int64
	for i, ch := range book.Chapters {
		if ch.Start != covered {
			t.Fatalf("chapter %d gap: Start=%d, want %d", i, ch.Start, covered)
		}
		span := ch.End - ch.Start
		if span <= 0 || span > TargetChapterBytes+utf8.UTFMax {
			t.Fatalf("chapter %d span = %d, want (0, %d]", i, span, TargetChapterBytes+utf8.UTFMax)
		}
		covered = ch.End
	}
	if covered != fileSize {
		t.Fatalf("chapters covered %d bytes, want %d", covered, fileSize)
	}

	// Stream first, middle, and last chapters to io.Discard and verify valid
	// UTF-8 and bounded paragraph sizes.
	for _, spine := range []int{0, len(book.Chapters) / 2, len(book.Chapters) - 1} {
		blocks := readChapterBlocks(t, src, fileSize, book, spine)
		if len(blocks) == 0 {
			t.Fatalf("chapter %d emitted 0 blocks", spine)
		}
		for j, b := range blocks {
			if b.Type != docreadutil.BlockParagraph {
				t.Fatalf("chapter %d block %d type = %q, want paragraph", spine, j, b.Type)
			}
			text := b.Runs[0].Text
			if len(text) == 0 || len(text) > MaxParagraphBytes {
				t.Fatalf("chapter %d block %d len = %d, want (0, %d]", spine, j, len(text), MaxParagraphBytes)
			}
			if !utf8.ValidString(text) || strings.ContainsRune(text, utf8.RuneError) {
				t.Fatalf("chapter %d block %d contains invalid UTF-8", spine, j)
			}
		}
	}

	runtime.GC()
	var after runtime.MemStats
	runtime.ReadMemStats(&after)

	// Total allocations across scanning 200 MiB + streaming 3 chapters must stay
	// a small fraction of the 200 MiB file size (strictly bounded).
	const maxAllowedTotalAlloc = 32 << 20 // 32 MiB
	const maxAllowedLiveHeap = 16 << 20   // 16 MiB
	totalAllocDelta := after.TotalAlloc - before.TotalAlloc
	if totalAllocDelta > maxAllowedTotalAlloc {
		t.Errorf("TotalAlloc delta = %d MiB, want <= %d MiB", totalAllocDelta>>20, maxAllowedTotalAlloc>>20)
	}
	var liveDelta uint64
	if after.HeapAlloc > before.HeapAlloc {
		liveDelta = after.HeapAlloc - before.HeapAlloc
	}
	if liveDelta > maxAllowedLiveHeap {
		t.Errorf("HeapAlloc delta = %d MiB, want <= %d MiB", liveDelta>>20, maxAllowedLiveHeap>>20)
	}
}

// repeatingReaderAt synthesizes a huge deterministic io.ReaderAt without
// allocating a backing buffer.
type repeatingReaderAt struct {
	pattern []byte
	total   int64
}

func (r *repeatingReaderAt) ReadAt(p []byte, off int64) (int, error) {
	if off < 0 || off >= r.total {
		return 0, io.EOF
	}
	avail := r.total - off
	eof := false
	if int64(len(p)) >= avail {
		p = p[:avail]
		eof = true
	}
	patLen := len(r.pattern)
	pos := int(off % int64(patLen))
	written := 0
	for written < len(p) {
		n := copy(p[written:], r.pattern[pos:])
		written += n
		pos = (pos + n) % patLen
	}
	if eof {
		return written, io.EOF
	}
	return written, nil
}

func readChapterBlocks(t *testing.T, src io.ReaderAt, size int64, book *Book, spine int) []docreadutil.Block {
	t.Helper()
	var buf bytes.Buffer
	if _, err := WriteChapter(ChapterParams{
		Source: src,
		Size:   size,
		Book:   book,
		Spine:  spine,
		Out:    &buf,
	}); err != nil {
		t.Fatalf("WriteChapter(%d): %v", spine, err)
	}
	lines := strings.Split(strings.TrimSpace(buf.String()), "\n")
	if len(lines) < 2 {
		t.Fatalf("chapter %d stream too short: %q", spine, buf.String())
	}
	var meta struct {
		Type   string `json:"type"`
		Format string `json:"format"`
	}
	if err := json.Unmarshal([]byte(lines[0]), &meta); err != nil || meta.Type != "meta" || meta.Format != string(docreadutil.FormatTXT) {
		t.Fatalf("invalid meta line %q: %v", lines[0], err)
	}
	var end struct {
		Type string `json:"type"`
	}
	if err := json.Unmarshal([]byte(lines[len(lines)-1]), &end); err != nil || end.Type != "end" {
		t.Fatalf("invalid end line %q: %v", lines[len(lines)-1], err)
	}
	blocks := make([]docreadutil.Block, 0, len(lines)-2)
	for _, line := range lines[1 : len(lines)-1] {
		var b docreadutil.Block
		if err := json.Unmarshal([]byte(line), &b); err != nil {
			t.Fatalf("invalid block line %q: %v", line, err)
		}
		blocks = append(blocks, b)
	}
	return blocks
}
