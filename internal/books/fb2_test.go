package books_test

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"image"
	"image/color"
	"image/png"
	"net/http"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func samplePNG(t *testing.T) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, 4, 4))
	img.Set(0, 0, color.RGBA{R: 255, A: 255})
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func sampleFB2(t *testing.T, title string, coverPNG []byte) []byte {
	t.Helper()
	b64 := base64.StdEncoding.EncodeToString(coverPNG)
	return []byte(`<?xml version="1.0" encoding="utf-8"?>
<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" xmlns:l="http://www.w3.org/1999/xlink">
  <description>
    <title-info>
      <author><first-name>Leo</first-name><last-name>Tolstoy</last-name></author>
      <book-title>` + title + `</book-title>
      <annotation><p>A winter journey across the steppe.</p></annotation>
      <coverpage><image l:href="#cover.png"/></coverpage>
      <lang>en</lang>
      <sequence name="Classics" number="3"/>
    </title-info>
  </description>
  <body>
    <section id="s1">
      <title><p>Chapter One</p></title>
      <p>Snow fell over the quiet village<a l:href="#n1" type="note">1</a>.</p>
      <image l:href="#cover.png" alt="Cover"/>
    </section>
  </body>
  <body name="notes">
    <section id="n1">
      <p>Near Moscow.</p>
    </section>
  </body>
  <binary id="cover.png" content-type="image/png">` + b64 + `</binary>
</FictionBook>`)
}

func zipFB2(t *testing.T, entry string, raw []byte) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	w, err := zw.Create(entry)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := w.Write(raw); err != nil {
		t.Fatal(err)
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func TestFB2MetadataCoverAndListing(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	mem := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	pngBytes := samplePNG(t)
	raw := sampleFB2(t, "The Snowstorm", pngBytes)

	files := map[string][]byte{
		"books/plain.fb2":      raw,
		"books/packed.fb2.zip": zipFB2(t, "packed.fb2", raw),
		"books/short.fbz":      zipFB2(t, "short.fb2", raw),
		"books/broken.fb2.zip": []byte("not a zip"),
	}
	for p, data := range files {
		if err := mem.Write(ctx, p, bytes.NewReader(data), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}

	found, err := books.FindBooks(ctx, books.FindBooksParams{FS: mem})
	if err != nil {
		t.Fatal(err)
	}
	if len(found.Books) != 4 {
		t.Fatalf("FindBooks found %d books, want 4", len(found.Books))
	}

	for _, p := range []string{"books/plain.fb2", "books/packed.fb2.zip", "books/short.fbz"} {
		m, err := books.ReadMetadata(ctx, mem, p)
		if err != nil {
			t.Fatalf("ReadMetadata(%s): %v", p, err)
		}
		if m.Format != books.FormatFB2 || m.Title != "The Snowstorm" || m.SortTitle != "Snowstorm, The" {
			t.Errorf("%s: meta = %+v", p, m)
		}
		if len(m.Authors) != 1 || m.Authors[0].Name != "Leo Tolstoy" || m.Authors[0].SortName != "Tolstoy, Leo" {
			t.Errorf("%s: authors = %+v", p, m.Authors)
		}
		if m.Series != "Classics" || m.SeriesIndex != 3 {
			t.Errorf("%s: series = %q #%v", p, m.Series, m.SeriesIndex)
		}
		if m.Cover.Kind != books.CoverPackage || m.Cover.Path != "cover.png" {
			t.Fatalf("%s: cover = %+v", p, m.Cover)
		}
		gotCover, err := books.ReadCover(ctx, mem, p, m.Cover)
		if err != nil {
			t.Fatalf("ReadCover(%s): %v", p, err)
		}
		if !bytes.Equal(gotCover, pngBytes) {
			t.Errorf("%s: cover bytes mismatch (%d vs %d)", p, len(gotCover), len(pngBytes))
		}
	}

	// Damaged .fb2.zip falls back to its stem ("broken", not "broken.fb2").
	fallback, err := books.ReadMetadata(ctx, mem, "books/broken.fb2.zip")
	if err != nil {
		t.Fatalf("ReadMetadata(broken.fb2.zip): %v", err)
	}
	if fallback.Format != books.FormatFB2 || fallback.Title != "broken" {
		t.Errorf("fallback = %+v, want format=fb2 title=broken", fallback)
	}
}

func TestReaderFB2EndpointsAndAppGrant(t *testing.T) {
	t.Parallel()
	h := newReaderHarness(t)
	pngBytes := samplePNG(t)
	raw := sampleFB2(t, "The Snowstorm", pngBytes)

	h.write("shared/story.fb2", raw)
	h.write("shared/story.fb2.zip", zipFB2(t, "story.fb2", raw))
	h.write("shared/story.fbz", zipFB2(t, "story.fb2", raw))
	h.write("private/secret.fb2", raw)

	for _, rel := range []string{"shared/story.fb2", "shared/story.fb2.zip", "shared/story.fbz"} {
		t.Run(rel, func(t *testing.T) {
			m := h.manifest(rel)
			if m.Metadata.Title != "The Snowstorm" || !m.HasCover || m.Cover != "cover.png" || len(m.Spine) != 2 {
				t.Fatalf("manifest = %+v", m)
			}

			ch := h.get("chapter", "path", rel, "index", "0")
			if ch.Code != http.StatusOK || !strings.Contains(ch.Body.String(), `"format":"fb2"`) || !strings.Contains(ch.Body.String(), `"noteRef":true`) {
				t.Fatalf("chapter 0 = %d %s", ch.Code, ch.Body.String())
			}

			notes := h.get("chapter", "path", rel, "index", "1")
			if notes.Code != http.StatusOK || !strings.Contains(notes.Body.String(), `"note":"n1"`) {
				t.Fatalf("notes chapter = %d %s", notes.Code, notes.Body.String())
			}

			part := h.get("part", "path", rel, "part", "cover.png")
			if part.Code != http.StatusOK || part.Header().Get("Content-Type") != "image/png" || !bytes.Equal(part.Body.Bytes(), pngBytes) {
				t.Fatalf("part = %d ct=%q len=%d", part.Code, part.Header().Get("Content-Type"), part.Body.Len())
			}

			sr := h.get("search", "path", rel, "q", "quiet village")
			if sr.Code != http.StatusOK {
				t.Fatalf("search = %d %s", sr.Code, sr.Body.String())
			}
			var res books.SearchResult
			if err := json.Unmarshal(sr.Body.Bytes(), &res); err != nil {
				t.Fatal(err)
			}
			if len(res.Hits) != 1 || res.Hits[0].Chapter != "Chapter One" {
				t.Errorf("search hits = %+v", res.Hits)
			}
		})
	}

	// Books-only account (#4121) can read shared FB2 files and not private ones.
	h.principal = h.user("reader", "shared", authutil.AppBooks)
	if w := h.get("manifest", "path", "shared/story.fb2.zip"); w.Code != http.StatusOK {
		t.Errorf("Books-only manifest = %d, want 200", w.Code)
	}
	if w := h.get("manifest", "path", "private/secret.fb2"); w.Code != http.StatusNotFound {
		t.Errorf("Books-only private manifest = %d, want 404", w.Code)
	}

	// Docs-only account is refused FB2 reader access.
	h.principal = h.user("writer", "shared", authutil.AppDocs)
	if w := h.get("manifest", "path", "shared/story.fb2"); w.Code != http.StatusNotFound {
		t.Errorf("Docs-only manifest = %d, want 404", w.Code)
	}
}
