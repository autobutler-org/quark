package mobiutil_test

// cspell:ignore epubutil mobiutil docreadutil palmdb palmdoc exth huff cdic fdst indx kf8 filepos recindex pagebreak mbp

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/docreadutil"
	"github.com/autobutler-org/quark/pkg/util/mobiutil"
)

type streamLine struct {
	Type    string            `json:"type"`
	Part    string            `json:"part"`
	Alt     string            `json:"alt"`
	Level   int               `json:"level"`
	Anchors []string          `json:"anchors"`
	Runs    []docreadutil.Run `json:"runs"`
}

func readChapterLines(t *testing.T, data []byte, book *mobiutil.Book, spine int) []streamLine {
	t.Helper()
	var buf bytes.Buffer
	_, err := mobiutil.WriteChapter(mobiutil.ChapterParams{
		Source: bytes.NewReader(data),
		Size:   int64(len(data)),
		Book:   book,
		Spine:  spine,
		Out:    &buf,
	})
	if err != nil {
		t.Fatalf("WriteChapter(%d): %v", spine, err)
	}
	var lines []streamLine
	sc := bufio.NewScanner(&buf)
	for sc.Scan() {
		var l streamLine
		if err := json.Unmarshal(sc.Bytes(), &l); err != nil {
			t.Fatalf("invalid NDJSON line %q: %v", sc.Text(), err)
		}
		lines = append(lines, l)
	}
	if err := sc.Err(); err != nil {
		t.Fatalf("scanning NDJSON: %v", err)
	}
	if len(lines) < 2 || lines[0].Type != "meta" || lines[len(lines)-1].Type != "end" {
		t.Fatalf("expected meta..end envelope, got %+v", lines)
	}
	return lines
}

func joinText(lines []streamLine) string {
	var sb strings.Builder
	for _, l := range lines {
		for _, r := range l.Runs {
			sb.WriteString(r.Text)
		}
		sb.WriteByte('\n')
	}
	return sb.String()
}

func TestMOBI6UncompressedAndPalmDOCAndHuff(t *testing.T) {
	for _, tc := range []struct {
		name        string
		compression uint16
	}{
		{"uncompressed", 1},
		{"PalmDOC", 2},
		{"HUFF_CDIC", 17480},
	} {
		t.Run(tc.name, func(t *testing.T) {
			data := buildSyntheticMOBI6(tc.compression, false)
			book, err := mobiutil.Open(bytes.NewReader(data), int64(len(data)))
			if err != nil {
				t.Fatalf("Open: %v", err)
			}
			if book.IsKF8 || book.Protected {
				t.Fatalf("IsKF8=%v Protected=%v, want false/false", book.IsKF8, book.Protected)
			}
			if book.Metadata.Title != "Old Mobi Tale" {
				t.Errorf("Title = %q, want %q", book.Metadata.Title, "Old Mobi Tale")
			}
			if len(book.Metadata.Authors) != 1 || book.Metadata.Authors[0].Name != "Herman Melville" {
				t.Errorf("Authors = %+v", book.Metadata.Authors)
			}
			if book.Metadata.Language != "en-US" {
				t.Errorf("Language = %q, want en-US", book.Metadata.Language)
			}
			if book.Cover != "img/1.jpg" {
				t.Errorf("Cover = %q, want img/1.jpg", book.Cover)
			}
			if len(book.Spine) != 2 {
				t.Fatalf("Spine len = %d, want 2 (%+v)", len(book.Spine), book.Spine)
			}

			// Chapter 0: heading, filepos link to chapter 1, and recindex image.
			ch0 := readChapterLines(t, data, book, 0)
			if txt := joinText(ch0); !strings.Contains(txt, "First Part") || !strings.Contains(txt, "Jump ahead") {
				t.Errorf("chapter 0 text = %q", txt)
			}
			var foundLocator *docreadutil.Locator
			var foundImg string
			for _, l := range ch0 {
				if l.Type == "image" {
					foundImg = l.Part
				}
				for _, r := range l.Runs {
					if r.Locator != nil {
						foundLocator = r.Locator
					}
				}
			}
			if foundImg != "img/2.png" {
				t.Errorf("chapter 0 image = %q, want img/2.png", foundImg)
			}
			if foundLocator == nil || foundLocator.Spine != 1 || !strings.HasPrefix(foundLocator.Anchor, "pos-") {
				t.Errorf("chapter 0 filepos locator = %+v, want Spine=1 with pos-* anchor", foundLocator)
			}

			// Chapter 1: heading, anchor matching the filepos link, destination text.
			ch1 := readChapterLines(t, data, book, 1)
			if txt := joinText(ch1); !strings.Contains(txt, "Second Part") || !strings.Contains(txt, "Destination paragraph.") {
				t.Errorf("chapter 1 text = %q", txt)
			}
			foundAnchor := false
			for _, l := range ch1 {
				for _, a := range l.Anchors {
					if a == foundLocator.Anchor {
						foundAnchor = true
					}
				}
			}
			if !foundAnchor {
				t.Errorf("chapter 1 missing target anchor %q in %+v", foundLocator.Anchor, ch1)
			}

			// OpenImage streams the exact cover and inline image bytes.
			imgRes, err := mobiutil.OpenImage(mobiutil.ImageParams{
				Source: bytes.NewReader(data), Size: int64(len(data)), Book: book, Part: book.Cover,
			})
			if err != nil {
				t.Fatalf("OpenImage(cover): %v", err)
			}
			defer imgRes.Reader.Close()
			gotCover, err := io.ReadAll(imgRes.Reader)
			if err != nil || !bytes.Equal(gotCover, tinyJPEG) || imgRes.Image.MediaType != "image/jpeg" {
				t.Errorf("cover = %x (%s, err=%v), want tinyJPEG", gotCover, imgRes.Image.MediaType, err)
			}
		})
	}
}

func TestMOBI6FallbackChapterSplitAndCP1252AndTrailingBytes(t *testing.T) {
	// Build a CP1252 MOBI6 with no <mbp:pagebreak/> larger than 64 KiB and
	// extraRecordDataFlags = 0x03 (bit 0 multibyte overlap + bit 1 trailing entry).
	para := "<p>Caf\xe9 \x93smart quotes\x94 and dash \x97 sentence.</p>" // CP1252 é, “, ”, —
	body := strings.Repeat(para, 2200)                                    // ~92 KiB > 64 KiB fallback threshold
	var textRecs [][]byte
	const chunk = 4096
	for off := 0; off < len(body); off += chunk {
		end := min(off+chunk, len(body))
		rec := append([]byte(nil), body[off:end]...)
		// Bit 0: 1 byte multibyte overlap trailer (value 0 -> strip (0&3)+1 = 1 byte).
		rec = append(rec, 0x00)
		// Bit 1: 3-byte trailing entry ending with backward VWI = 3 (0x83).
		rec = append(rec, 0xAA, 0xBB, 0x83)
		textRecs = append(textRecs, rec)
	}
	hdr := buildMOBIHeaderRecord(headerOpts{
		compression:     1,
		textLength:      uint32(len(body)),
		textRecordCount: uint16(len(textRecs)),
		recordSize:      4096,
		textEncoding:    1252,
		fileVersion:     6,
		fullName:        "Caf\xe9 Tale",
		locale:          0x0C, // French fallback
		extraDataFlags:  0x03,
	})
	records := append([][]byte{hdr}, textRecs...)
	data := buildPalmDB("Cafe_Tale", records)

	book, err := mobiutil.Open(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		t.Fatalf("Open: %v", err)
	}
	if book.Metadata.Title != "Café Tale" {
		t.Errorf("Title = %q, want Café Tale", book.Metadata.Title)
	}
	if book.Metadata.Language != "fr" {
		t.Errorf("Language = %q, want fr", book.Metadata.Language)
	}
	if len(book.Spine) < 2 {
		t.Fatalf("expected fallback split into >= 2 chapters, got %d", len(book.Spine))
	}
	lines := readChapterLines(t, data, book, 0)
	txt := joinText(lines)
	if !strings.Contains(txt, "Café “smart quotes” and dash — sentence.") {
		t.Errorf("CP1252 text not decoded cleanly: %q", txt[:min(len(txt), 200)])
	}
}

func TestAZW3KF8UncompressedAndPalmDOC(t *testing.T) {
	for _, tc := range []struct {
		name        string
		compression uint16
	}{
		{"uncompressed", 1},
		{"PalmDOC", 2},
	} {
		t.Run(tc.name, func(t *testing.T) {
			data := buildSyntheticAZW3(tc.compression, false)
			book, err := mobiutil.Open(bytes.NewReader(data), int64(len(data)))
			if err != nil {
				t.Fatalf("Open: %v", err)
			}
			if !book.IsKF8 || book.Protected {
				t.Fatalf("IsKF8=%v Protected=%v, want true/false", book.IsKF8, book.Protected)
			}
			if book.Metadata.Title != "The KF8 Novel" || len(book.Metadata.Authors) != 1 || book.Metadata.Authors[0].Name != "Ada Lovelace" {
				t.Errorf("Metadata = %+v", book.Metadata)
			}
			if book.Metadata.Publisher != "Analytical Press" || book.Metadata.Published != "2026-01-15" ||
				book.Metadata.Description != "A bold description." || book.Metadata.Language != "en" {
				t.Errorf("Extended metadata = %+v", book.Metadata)
			}
			if len(book.Metadata.Identifiers) != 1 || book.Metadata.Identifiers[0] != "isbn:9780123456789" {
				t.Errorf("Identifiers = %+v", book.Metadata.Identifiers)
			}
			if book.Cover != "img/1.jpg" {
				t.Errorf("Cover = %q, want img/1.jpg", book.Cover)
			}
			if len(book.Spine) != 2 {
				t.Fatalf("Spine = %d, want 2", len(book.Spine))
			}
			// Nested NCX TOC: Chapter One (spine 0) -> child Chapter Two (spine 1).
			if len(book.Contents) != 1 || book.Contents[0].Title != "Chapter One" || book.Contents[0].Spine != 0 ||
				len(book.Contents[0].Children) != 1 || book.Contents[0].Children[0].Title != "Chapter Two" || book.Contents[0].Children[0].Spine != 1 {
				t.Errorf("Contents = %+v", book.Contents)
			}

			// Chapter 0: CSS flow (.lead italic), embedded PNG, kindle:pos:fid link to spine 1.
			ch0 := readChapterLines(t, data, book, 0)
			var italicLead, linkedCh1, sawImg bool
			for _, l := range ch0 {
				if l.Type == "image" && l.Part == "img/2.png" && l.Alt == "Diagram" {
					sawImg = true
				}
				for _, r := range l.Runs {
					if strings.Contains(r.Text, "Hello KF8 world.") && r.Italic {
						italicLead = true
					}
					if strings.Contains(r.Text, "Go to Two") && r.Locator != nil && r.Locator.Spine == 1 {
						linkedCh1 = true
					}
				}
			}
			if !italicLead || !sawImg || !linkedCh1 {
				t.Errorf("ch0 checks: italicLead=%v sawImg=%v linkedCh1=%v lines=%+v", italicLead, sawImg, linkedCh1, ch0)
			}

			ch1 := readChapterLines(t, data, book, 1)
			if txt := joinText(ch1); !strings.Contains(txt, "Chapter Two") || !strings.Contains(txt, "Second chapter text.") {
				t.Errorf("ch1 text = %q", txt)
			}
		})
	}
}

func TestComboMOBIAndKF8PrefersKF8AndResolvesSharedImages(t *testing.T) {
	data := buildSyntheticComboMOBIAndKF8()
	book, err := mobiutil.Open(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		t.Fatalf("Open: %v", err)
	}
	if !book.IsKF8 {
		t.Fatalf("expected combo book to select KF8 section")
	}
	if book.Metadata.Title != "Combo Masterpiece" || len(book.Metadata.Authors) != 1 || book.Metadata.Authors[0].Name != "Grace Hopper" {
		t.Errorf("Metadata = %+v", book.Metadata)
	}
	if book.Cover != "img/1.jpg" {
		t.Errorf("Cover = %q, want img/1.jpg", book.Cover)
	}
	ch0 := readChapterLines(t, data, book, 0)
	txt := joinText(ch0)
	if !strings.Contains(txt, "Combo KF8 Chapter") || strings.Contains(txt, "Legacy MOBI6") {
		t.Errorf("ch0 text = %q", txt)
	}
	sawSharedImg := false
	for _, l := range ch0 {
		if l.Type == "image" && l.Part == "img/2.png" {
			sawSharedImg = true
		}
	}
	if !sawSharedImg {
		t.Errorf("expected shared inline PNG img/2.png in combo KF8 chapter: %+v", ch0)
	}
}

func TestProtectedBooksRefuseImmediately(t *testing.T) {
	for _, tc := range []struct {
		name string
		data []byte
	}{
		{"MOBI6 encrypted", buildSyntheticMOBI6(2, true)},
		{"AZW3 encrypted", buildSyntheticAZW3(2, true)},
	} {
		t.Run(tc.name, func(t *testing.T) {
			book, err := mobiutil.Open(bytes.NewReader(tc.data), int64(len(tc.data)))
			if err != nil {
				t.Fatalf("Open: %v", err)
			}
			if !book.Protected {
				t.Fatalf("expected Protected=true")
			}
			if len(book.Spine) != 0 || len(book.Images) != 0 || book.Cover != "" {
				t.Errorf("protected book should not expose spine/images/cover: spine=%d images=%d cover=%q",
					len(book.Spine), len(book.Images), book.Cover)
			}
			var buf bytes.Buffer
			_, err = mobiutil.WriteChapter(mobiutil.ChapterParams{
				Source: bytes.NewReader(tc.data), Size: int64(len(tc.data)), Book: book, Spine: 0, Out: &buf,
			})
			if !errors.Is(err, mobiutil.ErrNoChapter) && !errors.Is(err, mobiutil.ErrProtected) {
				t.Errorf("WriteChapter err = %v, want ErrProtected or ErrNoChapter", err)
			}
			if buf.Len() != 0 {
				t.Errorf("WriteChapter wrote %d bytes for protected book", buf.Len())
			}
			_, err = mobiutil.OpenImage(mobiutil.ImageParams{
				Source: bytes.NewReader(tc.data), Size: int64(len(tc.data)), Book: book, Part: "img/1.jpg",
			})
			if !errors.Is(err, mobiutil.ErrProtected) {
				t.Errorf("OpenImage err = %v, want ErrProtected", err)
			}
		})
	}
}

// trackingReaderAt fails the test if any byte past maxOffset is read.
type trackingReaderAt struct {
	r         io.ReaderAt
	maxOffset int64
}

func (tr *trackingReaderAt) ReadAt(p []byte, off int64) (int, error) {
	if off+int64(len(p)) > tr.maxOffset {
		return 0, errors.New("read past allowed header/image region")
	}
	return tr.r.ReadAt(p, off)
}

func TestOpenMetadataSkipsTextDecompression(t *testing.T) {
	// Put intentionally corrupted HUFF compression in the text record; OpenMetadata
	// must succeed and extract title + cover without ever touching text or HUFF.
	hdr := buildMOBIHeaderRecord(headerOpts{
		compression:     17480,
		textLength:      100,
		textRecordCount: 1,
		recordSize:      4096,
		fileVersion:     6,
		fullName:        "Metadata Only",
		firstImageIndex: 2,
		huffOffset:      0xFFFFFFFF, // missing HUFF — would fail Open()!
		exth: []exthEntry{
			exthString(100, "Author Name"),
			exthU32(201, 0),
		},
	})
	data := buildPalmDB("Meta", [][]byte{hdr, []byte("corrupt compressed text"), tinyPNG})
	book, err := mobiutil.OpenMetadata(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		t.Fatalf("OpenMetadata: %v", err)
	}
	if book.Metadata.Title != "Metadata Only" || book.Cover != "img/1.png" {
		t.Errorf("got title=%q cover=%q", book.Metadata.Title, book.Cover)
	}
	// Protected book stops immediately at record 0 and never reads record 1+.
	encHdr := buildMOBIHeaderRecord(headerOpts{
		compression:     2,
		textLength:      100,
		textRecordCount: 1,
		encryptionType:  2,
		fullName:        "Locked",
		firstImageIndex: 2,
	})
	encData := buildPalmDB("Locked", [][]byte{encHdr, []byte("ciphertext"), tinyPNG})
	rec0End := int64(78 + 3*8 + 2 + len(encHdr))
	tr := &trackingReaderAt{r: bytes.NewReader(encData), maxOffset: rec0End}
	protectedBook, err := mobiutil.Open(tr, int64(len(encData)))
	if err != nil || !protectedBook.Protected {
		t.Fatalf("protected Open = (%+v, %v)", protectedBook, err)
	}
}
