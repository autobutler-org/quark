package fb2util_test

// cspell:ignore Привет Текст

import (
	"archive/zip"
	"bytes"
	"errors"
	"fmt"
	"io"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/docreadutil"
	"github.com/autobutler-org/quark/pkg/util/fb2util"
	"golang.org/x/text/encoding/charmap"
	"golang.org/x/text/encoding/unicode"
)

func TestOpen_Encodings(t *testing.T) {
	t.Run("KOI8-R", func(t *testing.T) {
		xmlStr := `<?xml version="1.0" encoding="koi8-r"?><FictionBook><description><title-info><book-title>Привет</book-title></title-info></description><body><section><p>Мир</p></section></body></FictionBook>`
		raw, err := charmap.KOI8R.NewEncoder().Bytes([]byte(xmlStr))
		if err != nil {
			t.Fatal(err)
		}
		b, err := fb2util.Open(bytes.NewReader(raw), int64(len(raw)))
		if err != nil {
			t.Fatalf("Open KOI8-R: %v", err)
		}
		if b.Metadata.Title != "Привет" {
			t.Errorf("Title = %q, want Привет", b.Metadata.Title)
		}
	})

	t.Run("ISO-8859-1", func(t *testing.T) {
		xmlStr := `<?xml version="1.0" encoding="iso-8859-1"?><FictionBook><description><title-info><book-title>Café</book-title></title-info></description><body><section><p>Naïve</p></section></body></FictionBook>`
		raw, err := charmap.ISO8859_1.NewEncoder().Bytes([]byte(xmlStr))
		if err != nil {
			t.Fatal(err)
		}
		b, err := fb2util.Open(bytes.NewReader(raw), int64(len(raw)))
		if err != nil {
			t.Fatalf("Open ISO-8859-1: %v", err)
		}
		if b.Metadata.Title != "Café" {
			t.Errorf("Title = %q, want Café", b.Metadata.Title)
		}
	})

	t.Run("UTF-16LE with BOM", func(t *testing.T) {
		xmlStr := `<?xml version="1.0" encoding="utf-16"?><FictionBook><description><title-info><book-title>Привет UTF16</book-title></title-info></description><body><section><p>Текст</p></section></body></FictionBook>`
		raw, err := unicode.UTF16(unicode.LittleEndian, unicode.ExpectBOM).NewEncoder().Bytes([]byte(xmlStr))
		if err != nil {
			t.Fatal(err)
		}
		b, err := fb2util.Open(bytes.NewReader(raw), int64(len(raw)))
		if err != nil {
			t.Fatalf("Open UTF-16LE: %v", err)
		}
		if b.Metadata.Title != "Привет UTF16" {
			t.Errorf("Title = %q, want Привет UTF16", b.Metadata.Title)
		}
	})

	t.Run("unknown encoding rejected", func(t *testing.T) {
		raw := []byte(`<?xml version="1.0" encoding="definitely-not-an-encoding"?><FictionBook/>`)
		_, err := fb2util.Open(bytes.NewReader(raw), int64(len(raw)))
		if !errors.Is(err, fb2util.ErrMalformed) {
			t.Errorf("err = %v, want ErrMalformed", err)
		}
	})
}

func TestOpen_MalformedAndLimits(t *testing.T) {
	t.Run("empty file", func(t *testing.T) {
		_, err := fb2util.Open(bytes.NewReader(nil), 0)
		if !errors.Is(err, fb2util.ErrMalformed) {
			t.Errorf("err = %v, want ErrMalformed", err)
		}
	})

	t.Run("wrong root element", func(t *testing.T) {
		raw := []byte(`<?xml version="1.0"?><html><body><p>nope</p></body></html>`)
		_, err := fb2util.Open(bytes.NewReader(raw), int64(len(raw)))
		if !errors.Is(err, fb2util.ErrMalformed) {
			t.Errorf("err = %v, want ErrMalformed", err)
		}
	})

	t.Run("deep nesting refused", func(t *testing.T) {
		deep := strings.Repeat("<section>", fb2util.MaxDepth+10) + strings.Repeat("</section>", fb2util.MaxDepth+10)
		raw := []byte(`<FictionBook><body>` + deep + `</body></FictionBook>`)
		_, err := fb2util.Open(bytes.NewReader(raw), int64(len(raw)))
		if !errors.Is(err, fb2util.ErrTooLarge) {
			t.Errorf("err = %v, want ErrTooLarge", err)
		}
	})

	t.Run("oversized single tag refused", func(t *testing.T) {
		raw := []byte(`<FictionBook><body name="` + strings.Repeat("a", 300<<10) + `"></body></FictionBook>`)
		_, err := fb2util.Open(bytes.NewReader(raw), int64(len(raw)))
		if !errors.Is(err, fb2util.ErrTooLarge) {
			t.Errorf("err = %v, want ErrTooLarge", err)
		}
	})

	t.Run("zip with no fb2 entry refused", func(t *testing.T) {
		z := wrapZip(t, "readme.txt", []byte("hello"))
		_, err := fb2util.Open(bytes.NewReader(z), int64(len(z)))
		if !errors.Is(err, fb2util.ErrMalformed) {
			t.Errorf("err = %v, want ErrMalformed", err)
		}
	})

	t.Run("zip with two fb2 entries refused", func(t *testing.T) {
		var buf bytes.Buffer
		zw := zip.NewWriter(&buf)
		for _, name := range []string{"a.fb2", "b.fb2"} {
			w, _ := zw.Create(name)
			_, _ = w.Write([]byte(`<FictionBook/>`))
		}
		_ = zw.Close()
		z := buf.Bytes()
		_, err := fb2util.Open(bytes.NewReader(z), int64(len(z)))
		if !errors.Is(err, fb2util.ErrMalformed) {
			t.Errorf("err = %v, want ErrMalformed", err)
		}
	})

	t.Run("zip with too many entries refused", func(t *testing.T) {
		var buf bytes.Buffer
		zw := zip.NewWriter(&buf)
		for i := range fb2util.MaxZipEntries + 2 {
			w, _ := zw.Create(fmt.Sprintf("f%d.txt", i))
			_, _ = w.Write([]byte("x"))
		}
		_ = zw.Close()
		z := buf.Bytes()
		_, err := fb2util.Open(bytes.NewReader(z), int64(len(z)))
		if !errors.Is(err, fb2util.ErrTooLarge) {
			t.Errorf("err = %v, want ErrTooLarge", err)
		}
	})
}

func TestWriteChapter_SecurityAndEdgeCases(t *testing.T) {
	raw := []byte(`<?xml version="1.0" encoding="utf-8"?>
<FictionBook xmlns:l="http://www.w3.org/1999/xlink">
  <body>
    <title><p>Book Preamble</p></title>
    <section>
      <p>Bad link <a l:href="javascript:alert(1)">click</a> and remote <image l:href="https://evil.example/a.png" alt="ext"/> and missing <image l:href="#missing.png"/> and svg <image l:href="#vec.svg"/>.</p>
    </section>
  </body>
  <binary id="vec.svg" content-type="image/svg+xml">PHN2Zy8+</binary>
</FictionBook>`)

	src := bytes.NewReader(raw)
	book, err := fb2util.Open(src, int64(len(raw)))
	if err != nil {
		t.Fatalf("Open: %v", err)
	}
	if len(book.Images) != 0 {
		t.Fatalf("SVG should not be indexed as raster image, got %+v", book.Images)
	}
	if len(book.Spine) != 2 {
		t.Fatalf("len(Spine) = %d, want 2 (preamble + section)", len(book.Spine))
	}

	// Preamble is spine 0.
	var out0 bytes.Buffer
	if _, err := fb2util.WriteChapter(fb2util.ChapterParams{Source: src, Size: int64(len(raw)), Book: book, Spine: 0, Out: &out0}); err != nil {
		t.Fatalf("WriteChapter(0): %v", err)
	}
	if !strings.Contains(out0.String(), `"Book Preamble"`) {
		t.Errorf("preamble output = %s", out0.String())
	}

	// Section is spine 1.
	var out1 bytes.Buffer
	res, err := fb2util.WriteChapter(fb2util.ChapterParams{Source: src, Size: int64(len(raw)), Book: book, Spine: 1, Out: &out1})
	if err != nil {
		t.Fatalf("WriteChapter(1): %v", err)
	}
	got := out1.String()
	if strings.Contains(got, "javascript:") || strings.Contains(got, "evil.example") {
		t.Errorf("unsafe URL leaked into stream: %s", got)
	}
	if !strings.Contains(got, `"external":true`) {
		t.Errorf("remote image should emit external:true: %s", got)
	}
	if !strings.Contains(got, `"type":"omitted","what":"image"`) {
		t.Errorf("missing/svg images should emit omitted block: %s", got)
	}
	if len(res.Warnings) != 2 {
		t.Errorf("Warnings = %v, want 2 (linked image + images)", res.Warnings)
	}

	// Out-of-range chapter fails before writing bytes.
	var outBad bytes.Buffer
	_, err = fb2util.WriteChapter(fb2util.ChapterParams{Source: src, Size: int64(len(raw)), Book: book, Spine: 99, Out: &outBad})
	if !errors.Is(err, fb2util.ErrNoChapter) || outBad.Len() != 0 {
		t.Errorf("out-of-range spine: err=%v, bytes=%d", err, outBad.Len())
	}

	// Missing/SVG image fails with ErrNoImage.
	if _, err := fb2util.OpenImage(fb2util.ImageParams{Source: src, Size: int64(len(raw)), Book: book, Part: "vec.svg"}); !errors.Is(err, fb2util.ErrNoImage) {
		t.Errorf("OpenImage(vec.svg) = %v, want ErrNoImage", err)
	}

	// Truncation by MaxBlocks produces a clean end line with truncated:true.
	var truncOut bytes.Buffer
	truncRes, err := fb2util.WriteChapter(fb2util.ChapterParams{
		Source: src, Size: int64(len(raw)), Book: book, Spine: 1, Out: &truncOut,
		Limits: docreadutil.Limits{MaxBlocks: 1},
	})
	if err != nil {
		t.Fatalf("truncated WriteChapter: %v", err)
	}
	if !truncRes.Truncated || !strings.Contains(truncOut.String(), `"truncated":true`) {
		t.Errorf("expected truncation, res=%+v, out=%s", truncRes, truncOut.String())
	}
}

func TestOpenImage_CorruptBase64(t *testing.T) {
	raw := []byte(`<FictionBook><body><section><p>hi</p></section></body><binary id="bad.png" content-type="image/png">!!!not-base64!!!</binary></FictionBook>`)
	src := bytes.NewReader(raw)
	book, err := fb2util.Open(src, int64(len(raw)))
	if err != nil {
		t.Fatal(err)
	}
	res, err := fb2util.OpenImage(fb2util.ImageParams{Source: src, Size: int64(len(raw)), Book: book, Part: "bad.png"})
	if err != nil {
		t.Fatal(err)
	}
	defer res.Reader.Close()
	_, err = io.Copy(io.Discard, res.Reader)
	if !errors.Is(err, fb2util.ErrMalformed) {
		t.Errorf("corrupt base64 err = %v, want ErrMalformed", err)
	}
}
