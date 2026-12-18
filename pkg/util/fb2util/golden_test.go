package fb2util_test

// cspell:ignore Sergeevich Petrov glava Толстой Война Роман эпопея судьбах людей Русская классика Глава первая Вечер тихий ясный

import (
	"archive/zip"
	"bytes"
	"image/png"
	"io"
	"os"
	"path/filepath"
	"reflect"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/epubutil"
	"github.com/autobutler-org/quark/pkg/util/fb2util"
	"golang.org/x/text/encoding/charmap"
)

func wrapZip(t testing.TB, entryName string, content []byte) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	w, err := zw.Create(entryName)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := w.Write(content); err != nil {
		t.Fatal(err)
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func TestGolden_SampleFB2AndArchives(t *testing.T) {
	raw, err := os.ReadFile(filepath.Join("testdata", "sample.fb2"))
	if err != nil {
		t.Fatal(err)
	}

	variants := []struct {
		name string
		data []byte
	}{
		{"plain.fb2", raw},
		{"sample.fb2.zip", wrapZip(t, "sample.fb2", raw)},
		{"sample.fbz", wrapZip(t, "nested/book.fb2", raw)},
	}

	wantMeta := epubutil.Metadata{
		Title: "Northern Tales",
		Authors: []epubutil.Author{
			{Name: "Ivan Sergeevich Petrov", FileAs: "Petrov, Ivan Sergeevich"},
			{Name: "N. Borealis"},
		},
		Series:      "Arctic Chronicles",
		SeriesIndex: 2,
		Language:    "en",
		Publisher:   "Polar Press",
		Published:   "1905-11-01",
		Description: "Stories from the far north.\n\nCollected in winter.",
		Identifiers: []string{"fb2-northern-tales-001", "isbn:978-0-123456-47-2"},
	}

	wantContents := []epubutil.ContentsEntry{
		{
			Title: "Part I",
			Spine: 0,
			Children: []epubutil.ContentsEntry{
				{Title: "Chapter 1 The Departure", Spine: 1, Children: []epubutil.ContentsEntry{}},
				{Title: "Chapter 2", Spine: 2, Children: []epubutil.ContentsEntry{}},
			},
		},
	}

	for _, v := range variants {
		t.Run(v.name, func(t *testing.T) {
			src := bytes.NewReader(v.data)
			book, err := fb2util.Open(src, int64(len(v.data)))
			if err != nil {
				t.Fatalf("Open(%s): %v", v.name, err)
			}
			if !reflect.DeepEqual(book.Metadata, wantMeta) {
				t.Errorf("Metadata =\n%+v\nwant\n%+v", book.Metadata, wantMeta)
			}
			if !reflect.DeepEqual(book.Contents, wantContents) {
				t.Errorf("Contents =\n%+v\nwant\n%+v", book.Contents, wantContents)
			}
			if book.Cover != "cover.png" {
				t.Errorf("Cover = %q, want cover.png", book.Cover)
			}
			if len(book.Images) != 2 || book.Images[0].Part != "cover.png" || book.Images[1].Part != "map.png" {
				t.Fatalf("Images = %+v", book.Images)
			}
			if len(book.Spine) != 4 {
				t.Fatalf("len(Spine) = %d, want 4", len(book.Spine))
			}
			if !book.Spine[0].Linear || !book.Spine[1].Linear || !book.Spine[2].Linear || book.Spine[3].Linear {
				t.Errorf("Spine Linear flags = [%v %v %v %v], want [true true true false]",
					book.Spine[0].Linear, book.Spine[1].Linear, book.Spine[2].Linear, book.Spine[3].Linear)
			}

			for i := range book.Spine {
				var out bytes.Buffer
				if _, err := fb2util.WriteChapter(fb2util.ChapterParams{
					Source: src,
					Size:   int64(len(v.data)),
					Book:   book,
					Spine:  i,
					Out:    &out,
				}); err != nil {
					t.Fatalf("WriteChapter(%d): %v", i, err)
				}
				goldenPath := filepath.Join("testdata", "sample.spine"+string(rune('0'+i))+".ndjson")
				wantBytes, err := os.ReadFile(goldenPath)
				if err != nil {
					t.Fatal(err)
				}
				if got, want := out.String(), string(wantBytes); got != want {
					t.Errorf("spine %d mismatch:\n--- got ---\n%s\n--- want ---\n%s", i, got, want)
				}
			}

			// Verify OpenImage decodes embedded PNG cleanly.
			imgRes, err := fb2util.OpenImage(fb2util.ImageParams{
				Source: src,
				Size:   int64(len(v.data)),
				Book:   book,
				Part:   "map.png",
			})
			if err != nil {
				t.Fatalf("OpenImage(map.png): %v", err)
			}
			defer imgRes.Reader.Close()
			if imgRes.Image.MediaType != "image/png" {
				t.Errorf("MediaType = %q, want image/png", imgRes.Image.MediaType)
			}
			imgBytes, err := io.ReadAll(imgRes.Reader)
			if err != nil {
				t.Fatalf("reading image stream: %v", err)
			}
			decoded, err := png.Decode(bytes.NewReader(imgBytes))
			if err != nil {
				t.Fatalf("png.Decode: %v", err)
			}
			if decoded.Bounds().Dx() != 1 || decoded.Bounds().Dy() != 1 {
				t.Errorf("decoded bounds = %v, want 1x1", decoded.Bounds())
			}
		})
	}
}

func TestGolden_Windows1251(t *testing.T) {
	utf8XML := `<?xml version="1.0" encoding="windows-1251"?>
<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" xmlns:l="http://www.w3.org/1999/xlink">
  <description>
    <title-info>
      <author><first-name>Лев</first-name><last-name>Толстой</last-name></author>
      <book-title>Война и мир</book-title>
      <annotation><p>Роман-эпопея о судьбах людей.</p></annotation>
      <lang>ru</lang>
      <sequence name="Русская классика" number="1"/>
    </title-info>
  </description>
  <body>
    <section id="glava1">
      <title><p>Глава первая</p></title>
      <p>Вечер был <emphasis>тихий</emphasis> и <strong>ясный</strong>.</p>
    </section>
  </body>
</FictionBook>`

	encoded, err := charmap.Windows1251.NewEncoder().Bytes([]byte(utf8XML))
	if err != nil {
		t.Fatal(err)
	}

	src := bytes.NewReader(encoded)
	book, err := fb2util.Open(src, int64(len(encoded)))
	if err != nil {
		t.Fatalf("Open(windows-1251): %v", err)
	}
	if book.Metadata.Title != "Война и мир" {
		t.Errorf("Title = %q, want Война и мир", book.Metadata.Title)
	}
	if len(book.Metadata.Authors) != 1 || book.Metadata.Authors[0].Name != "Лев Толстой" || book.Metadata.Authors[0].FileAs != "Толстой, Лев" {
		t.Errorf("Authors = %+v", book.Metadata.Authors)
	}
	if book.Metadata.Series != "Русская классика" || book.Metadata.SeriesIndex != 1 {
		t.Errorf("Series = %q #%v", book.Metadata.Series, book.Metadata.SeriesIndex)
	}
	if book.Metadata.Description != "Роман-эпопея о судьбах людей." {
		t.Errorf("Description = %q", book.Metadata.Description)
	}
	if len(book.Contents) != 1 || book.Contents[0].Title != "Глава первая" || book.Contents[0].Spine != 0 {
		t.Errorf("Contents = %+v", book.Contents)
	}

	var out bytes.Buffer
	res, err := fb2util.WriteChapter(fb2util.ChapterParams{
		Source: src, Size: int64(len(encoded)), Book: book, Spine: 0, Out: &out,
	})
	if err != nil {
		t.Fatalf("WriteChapter: %v", err)
	}
	want := "{\"type\":\"meta\",\"version\":1,\"format\":\"fb2\"}\n" +
		"{\"type\":\"heading\",\"level\":1,\"anchors\":[\"glava1\"],\"characters\":12,\"runs\":[{\"text\":\"Глава первая\"}]}\n" +
		"{\"type\":\"paragraph\",\"characters\":24,\"runs\":[{\"text\":\"Вечер был \"},{\"text\":\"тихий \",\"italic\":true},{\"text\":\"и \"},{\"text\":\"ясный\",\"bold\":true},{\"text\":\".\"}]}\n" +
		"{\"type\":\"end\",\"truncated\":false,\"words\":7,\"characters\":36,\"paragraphs\":2,\"warnings\":[]}\n"
	if out.String() != want {
		t.Errorf("windows-1251 chapter mismatch:\n--- got ---\n%s\n--- want ---\n%s", out.String(), want)
	}
	if res.Words != 7 || res.Characters != 36 || res.Paragraphs != 2 {
		t.Errorf("ConvertResult = %+v", res)
	}
}
