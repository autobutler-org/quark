package cbzutil_test

// cspell:ignore cbzutil comicinfo kazuo koike goseki kojima

import (
	"archive/zip"
	"bytes"
	"errors"
	"fmt"
	"io"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/cbzutil"
)

func buildZip(t *testing.T, entries map[string][]byte) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for name, data := range entries {
		w, err := zw.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write(data); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func TestOpenNaturalOrderAndNonImageSkip(t *testing.T) {
	data := buildZip(t, map[string][]byte{
		"pages/":                nil,
		"pages/page10.jpg":      []byte("p10"),
		"pages/page2.JPG":       []byte("p2"),
		"pages/page1.png":       []byte("p1"),
		"pages/page3.webp":      []byte("p3"),
		"pages/page11.gif":      []byte("p11"),
		"pages/notes.txt":       []byte("ignore me"),
		"pages/vector.svg":      []byte("<svg/>"),
		"__MACOSX/._page0.jpg":  []byte("junk"),
		"pages/._page00.jpg":    []byte("junk"),
		"Thumbs.db":             []byte("junk"),
		"pages/sub2/img2.jpeg":  []byte("s2-2"),
		"pages/sub2/img10.jpeg": []byte("s2-10"),
		"pages/sub10/img1.jpeg": []byte("s10-1"),
	})

	comic, err := cbzutil.Open(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		t.Fatalf("Open failed: %v", err)
	}
	gotParts := make([]string, len(comic.Pages))
	gotTypes := make([]string, len(comic.Pages))
	for i, p := range comic.Pages {
		if p.Index != i {
			t.Errorf("page %d has Index %d", i, p.Index)
		}
		gotParts[i] = p.Part
		gotTypes[i] = p.MediaType
	}
	wantParts := []string{
		"pages/page1.png",
		"pages/page2.JPG",
		"pages/page3.webp",
		"pages/page10.jpg",
		"pages/page11.gif",
		"pages/sub2/img2.jpeg",
		"pages/sub2/img10.jpeg",
		"pages/sub10/img1.jpeg",
	}
	if !slices.Equal(gotParts, wantParts) {
		t.Fatalf("pages = %v, want %v", gotParts, wantParts)
	}
	wantTypes := []string{
		"image/png", "image/jpeg", "image/webp", "image/jpeg",
		"image/gif", "image/jpeg", "image/jpeg", "image/jpeg",
	}
	if !slices.Equal(gotTypes, wantTypes) {
		t.Fatalf("mediaTypes = %v, want %v", gotTypes, wantTypes)
	}

	// Stream page 1 (page2.JPG) and verify bytes.
	res, err := cbzutil.OpenPage(cbzutil.PageParams{
		Source: bytes.NewReader(data),
		Size:   int64(len(data)),
		Comic:  comic,
		Index:  1,
	})
	if err != nil {
		t.Fatalf("OpenPage(1) failed: %v", err)
	}
	defer func() { _ = res.Reader.Close() }()
	gotBytes, err := io.ReadAll(res.Reader)
	if err != nil {
		t.Fatalf("reading page 1: %v", err)
	}
	if string(gotBytes) != "p2" || res.Page.MediaType != "image/jpeg" {
		t.Errorf("page 1 = %q (%s), want p2 (image/jpeg)", gotBytes, res.Page.MediaType)
	}

	// Out of range index returns ErrNoPage.
	if _, err := cbzutil.OpenPage(cbzutil.PageParams{
		Source: bytes.NewReader(data), Size: int64(len(data)), Comic: comic, Index: 99,
	}); !errors.Is(err, cbzutil.ErrNoPage) {
		t.Errorf("OpenPage(99) err = %v, want ErrNoPage", err)
	}
}

func TestOpenComicInfoMetadataAndRTL(t *testing.T) {
	xml := `<?xml version="1.0"?>
<ComicInfo>
  <Title>  Chapter One  </Title>
  <Series>Lone Wolf</Series>
  <Number>12.5</Number>
  <Writer>Kazuo Koike, Goseki Kojima, kazuo koike</Writer>
  <Publisher>Dark Horse</Publisher>
  <Summary>A wandering samurai.</Summary>
  <LanguageISO>ja</LanguageISO>
  <Year>1970</Year>
  <Month>9</Month>
  <Day>5</Day>
  <Manga>YesAndRightToLeft</Manga>
</ComicInfo>`
	data := buildZip(t, map[string][]byte{
		"ComicInfo.xml": []byte(xml),
		"01.jpg":        []byte("img"),
	})

	comic, err := cbzutil.Open(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		t.Fatalf("Open failed: %v", err)
	}
	if !comic.RightToLeft {
		t.Error("RightToLeft = false, want true")
	}
	m := comic.Metadata
	if m.Title != "Chapter One" || m.Series != "Lone Wolf" || m.SeriesIndex != 12.5 {
		t.Errorf("metadata = %+v", m)
	}
	if !slices.Equal(m.Authors, []string{"Kazuo Koike", "Goseki Kojima"}) {
		t.Errorf("authors = %v", m.Authors)
	}
	if m.Publisher != "Dark Horse" || m.Published != "1970-09-05" || m.Language != "ja" || m.Description != "A wandering samurai." {
		t.Errorf("extra metadata = %+v", m)
	}

	// Manga="Yes" also enables RightToLeft; Manga="No" leaves it false.
	for mangaVal, wantRTL := range map[string]bool{
		"Yes":               true,
		"yes":               true,
		"YesAndRightToLeft": true,
		"No":                false,
		"Unknown":           false,
		"":                  false,
	} {
		z := buildZip(t, map[string][]byte{
			"comicinfo.xml": fmt.Appendf(nil, "<ComicInfo><Manga>%s</Manga></ComicInfo>", mangaVal),
			"1.png":         []byte("x"),
		})
		c, err := cbzutil.Open(bytes.NewReader(z), int64(len(z)))
		if err != nil {
			t.Fatalf("Manga=%q Open failed: %v", mangaVal, err)
		}
		if c.RightToLeft != wantRTL {
			t.Errorf("Manga=%q RightToLeft = %v, want %v", mangaVal, c.RightToLeft, wantRTL)
		}
	}
}

func TestOpenAndPageSecurityLimits(t *testing.T) {
	t.Run("not a zip", func(t *testing.T) {
		raw := []byte("plain text")
		if _, err := cbzutil.Open(bytes.NewReader(raw), int64(len(raw))); !errors.Is(err, cbzutil.ErrMalformed) {
			t.Errorf("err = %v, want ErrMalformed", err)
		}
	})

	t.Run("zip slip path traversal", func(t *testing.T) {
		data := buildZip(t, map[string][]byte{"../evil.jpg": []byte("x")})
		if _, err := cbzutil.Open(bytes.NewReader(data), int64(len(data))); !errors.Is(err, cbzutil.ErrMalformed) {
			t.Errorf("err = %v, want ErrMalformed", err)
		}
	})

	t.Run("max entries exceeded", func(t *testing.T) {
		entries := map[string][]byte{}
		for i := range 6 {
			entries[fmt.Sprintf("p%d.jpg", i)] = []byte("x")
		}
		data := buildZip(t, entries)
		if _, err := cbzutil.OpenWithLimits(bytes.NewReader(data), int64(len(data)), cbzutil.Limits{MaxEntries: 4}); !errors.Is(err, cbzutil.ErrTooLarge) {
			t.Errorf("err = %v, want ErrTooLarge", err)
		}
	})

	t.Run("max path depth exceeded", func(t *testing.T) {
		data := buildZip(t, map[string][]byte{"a/b/c/d/page.jpg": []byte("x")})
		if _, err := cbzutil.OpenWithLimits(bytes.NewReader(data), int64(len(data)), cbzutil.Limits{MaxPathDepth: 3}); !errors.Is(err, cbzutil.ErrTooLarge) {
			t.Errorf("err = %v, want ErrTooLarge", err)
		}
	})

	t.Run("total declared size exceeded", func(t *testing.T) {
		data := buildZip(t, map[string][]byte{
			"1.jpg": bytes.Repeat([]byte("a"), 1024),
			"2.jpg": bytes.Repeat([]byte("b"), 1024),
		})
		if _, err := cbzutil.OpenWithLimits(bytes.NewReader(data), int64(len(data)), cbzutil.Limits{MaxArchiveTotalBytes: 1500}); !errors.Is(err, cbzutil.ErrTooLarge) {
			t.Errorf("err = %v, want ErrTooLarge", err)
		}
	})

	t.Run("oversize page rejected on OpenPage", func(t *testing.T) {
		data := buildZip(t, map[string][]byte{
			"1.jpg": bytes.Repeat([]byte("x"), 2048),
		})
		comic, err := cbzutil.Open(bytes.NewReader(data), int64(len(data)))
		if err != nil {
			t.Fatal(err)
		}
		if _, err := cbzutil.OpenPage(cbzutil.PageParams{
			Source: bytes.NewReader(data),
			Size:   int64(len(data)),
			Comic:  comic,
			Index:  0,
			Limits: cbzutil.Limits{MaxPageBytes: 1024},
		}); !errors.Is(err, cbzutil.ErrTooLarge) {
			t.Errorf("OpenPage err = %v, want ErrTooLarge", err)
		}
	})

	t.Run("zip bomb compression ratio rejected", func(t *testing.T) {
		// 2 MiB of zeros compresses to ~2 KiB -> ratio ~1000:1 > MaxRatio (200).
		bomb := bytes.Repeat([]byte{0}, 2<<20)
		data := buildZip(t, map[string][]byte{"bomb.jpg": bomb})
		comic, err := cbzutil.Open(bytes.NewReader(data), int64(len(data)))
		if err != nil {
			t.Fatal(err)
		}
		if _, err := cbzutil.OpenPage(cbzutil.PageParams{
			Source: bytes.NewReader(data),
			Size:   int64(len(data)),
			Comic:  comic,
			Index:  0,
		}); !errors.Is(err, cbzutil.ErrTooLarge) {
			t.Errorf("OpenPage bomb err = %v, want ErrTooLarge", err)
		}
	})

	t.Run("oversize ComicInfo.xml rejected", func(t *testing.T) {
		bigXML := "<ComicInfo><Summary>" + strings.Repeat("a", 4096) + "</Summary></ComicInfo>"
		data := buildZip(t, map[string][]byte{
			"ComicInfo.xml": []byte(bigXML),
			"1.jpg":         []byte("x"),
		})
		if _, err := cbzutil.OpenWithLimits(bytes.NewReader(data), int64(len(data)), cbzutil.Limits{MaxComicInfoBytes: 512}); !errors.Is(err, cbzutil.ErrTooLarge) {
			t.Errorf("Open oversize ComicInfo err = %v, want ErrTooLarge", err)
		}
	})
}
