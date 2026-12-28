package books_test

// cspell:ignore cbzutil comicinfo akira katsuhiro otomo notzip

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"testing"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/cbzutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func buildCBZ(t *testing.T, entries map[string][]byte) []byte {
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

func TestReadMetadataAndCoverForCBZ(t *testing.T) {
	t.Parallel()
	fsys := vfstest.NewMemVFS("files")
	ctx := context.Background()
	comicBytes := buildCBZ(t, map[string][]byte{
		"ComicInfo.xml": []byte(`<ComicInfo>
			<Title>The Arrival</Title>
			<Series>Star Saga</Series>
			<Number>2</Number>
			<Writer>Jane Doe, John Smith</Writer>
			<Publisher>Indie Press</Publisher>
			<Year>2024</Year>
			<Manga>Yes</Manga>
		</ComicInfo>`),
		"page10.jpg": []byte("page10-data"),
		"page2.png":  []byte("\x89PNG-cover-data"),
		"notes.txt":  []byte("ignored"),
	})
	if err := fsys.Write(ctx, "comics/star-saga-2.cbz", bytes.NewReader(comicBytes), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}

	meta, err := books.ReadMetadata(ctx, fsys, "comics/star-saga-2.cbz")
	if err != nil {
		t.Fatalf("ReadMetadata failed: %v", err)
	}
	if meta.Format != books.FormatCBZ {
		t.Errorf("Format = %q, want cbz", meta.Format)
	}
	if meta.Title != "The Arrival" || meta.SortTitle != "Arrival, The" {
		t.Errorf("Title/SortTitle = %q / %q", meta.Title, meta.SortTitle)
	}
	if meta.Series != "Star Saga" || meta.SeriesIndex != 2 {
		t.Errorf("Series = %q #%v", meta.Series, meta.SeriesIndex)
	}
	if len(meta.Authors) != 2 || meta.Authors[0].Name != "Jane Doe" || meta.Authors[1].Name != "John Smith" {
		t.Errorf("Authors = %+v", meta.Authors)
	}
	if meta.PageCount != 2 {
		t.Errorf("PageCount = %d, want 2", meta.PageCount)
	}
	if meta.Cover.Kind != books.CoverPackage || meta.Cover.Path != "page2.png" {
		t.Errorf("Cover = %+v, want CoverPackage page2.png", meta.Cover)
	}

	coverBytes, err := books.ReadCover(ctx, fsys, "comics/star-saga-2.cbz", meta.Cover)
	if err != nil {
		t.Fatalf("ReadCover failed: %v", err)
	}
	if string(coverBytes) != "\x89PNG-cover-data" {
		t.Errorf("cover bytes = %q, want page2.png bytes", coverBytes)
	}
}

func TestComicReaderManifestPagesAndHeaders(t *testing.T) {
	t.Parallel()
	h := newReaderHarness(t)
	h.write("comics/manga.cbz", buildCBZ(t, map[string][]byte{
		"ComicInfo.xml": []byte(`<ComicInfo><Title>Akira</Title><Series>Akira</Series><Number>1</Number><Writer>Katsuhiro Otomo</Writer><Manga>Yes</Manga></ComicInfo>`),
		"page10.jpg":    []byte("jpg-10"),
		"page2.png":     []byte("png-2"),
		"page1.webp":    []byte("webp-1"),
		"extra.txt":     []byte("ignore"),
		"bad.svg":       []byte("<svg><script/></svg>"),
	}))

	w := h.get("comic", "path", "comics/manga.cbz")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /books/comic = %d %s", w.Code, w.Body.String())
	}
	var manifest books.ComicManifestJSON
	if err := json.Unmarshal(w.Body.Bytes(), &manifest); err != nil {
		t.Fatalf("unmarshal comic manifest: %v", err)
	}
	if manifest.Metadata.Title != "Akira" || manifest.Metadata.Series != "Akira" || manifest.Metadata.SeriesIndex != 1 {
		t.Errorf("metadata = %+v", manifest.Metadata)
	}
	if !slices.Equal(manifest.Metadata.Authors, []string{"Katsuhiro Otomo"}) {
		t.Errorf("authors = %v", manifest.Metadata.Authors)
	}
	if !manifest.RightToLeft {
		t.Error("RightToLeft = false, want true")
	}
	if manifest.MaxPageBytes != cbzutil.MaxPageBytes {
		t.Errorf("MaxPageBytes = %d, want %d", manifest.MaxPageBytes, cbzutil.MaxPageBytes)
	}
	gotNames := make([]string, len(manifest.Pages))
	for i, p := range manifest.Pages {
		gotNames[i] = p.Name
	}
	if !slices.Equal(gotNames, []string{"page1.webp", "page2.png", "page10.jpg"}) {
		t.Fatalf("pages = %v, want [page1.webp page2.png page10.jpg]", gotNames)
	}

	// Stream page 1 (page2.png) and verify bytes + security headers.
	pw := h.get("comic/page", "path", "comics/manga.cbz", "index", "1")
	if pw.Code != http.StatusOK || pw.Body.String() != "png-2" {
		t.Fatalf("page 1 = %d %q", pw.Code, pw.Body.String())
	}
	for header, want := range map[string]string{
		"Content-Type":            "image/png",
		"X-Content-Type-Options":  "nosniff",
		"Content-Security-Policy": "default-src 'none'; sandbox",
	} {
		if got := pw.Header().Get(header); got != want {
			t.Errorf("%s = %q, want %q", header, got, want)
		}
	}

	// Error cases.
	for name, tc := range map[string]struct {
		route string
		query []string
		code  int
	}{
		"page out of range": {"comic/page", []string{"path", "comics/manga.cbz", "index", "3"}, http.StatusNotFound},
		"negative page":     {"comic/page", []string{"path", "comics/manga.cbz", "index", "-1"}, http.StatusBadRequest},
		"missing index":     {"comic/page", []string{"path", "comics/manga.cbz"}, http.StatusBadRequest},
		"non-cbz on comic":  {"comic", []string{"path", "comics/book.epub"}, http.StatusBadRequest},
		"missing cbz":       {"comic", []string{"path", "comics/gone.cbz"}, http.StatusNotFound},
		"unplugged drive":   {"comic", []string{"path", "comics/manga.cbz", "serial", "GONE"}, http.StatusNotFound},
	} {
		if w := h.get(tc.route, tc.query...); w.Code != tc.code {
			t.Errorf("%s = %d %s, want %d", name, w.Code, w.Body.String(), tc.code)
		}
	}
}

func TestComicReaderLimitsAndAccessGrants(t *testing.T) {
	t.Parallel()
	h := newReaderHarness(t)
	h.write("shared/good.cbz", buildCBZ(t, map[string][]byte{"01.jpg": []byte("ok")}))
	h.write("private/secret.cbz", buildCBZ(t, map[string][]byte{"01.jpg": []byte("secret")}))
	h.write("shared/notzip.cbz", []byte("not a zip"))
	h.write("shared/bomb.cbz", buildCBZ(t, map[string][]byte{"bomb.jpg": bytes.Repeat([]byte{0}, 2<<20)}))

	refusal(t, h.get("comic", "path", "shared/notzip.cbz"), books.RefusalMalformed)
	refusal(t, h.get("comic/page", "path", "shared/bomb.cbz", "index", "0"), books.RefusalTooLarge)

	ask := func(path string, want int) {
		t.Helper()
		for _, tc := range []struct {
			route string
			query []string
		}{
			{"comic", []string{"path", path}},
			{"comic/page", []string{"path", path, "index", "0"}},
		} {
			if w := h.get(tc.route, tc.query...); w.Code != want {
				t.Errorf("%s %s = %d %s, want %d", tc.route, path, w.Code, w.Body.String(), want)
			}
		}
	}

	h.principal = h.user("reader", "shared", authutil.AppBooks)
	ask("shared/good.cbz", http.StatusOK)
	ask("private/secret.cbz", http.StatusNotFound)

	h.principal = h.user("docsOnly", "shared", authutil.AppDocs)
	ask("shared/good.cbz", http.StatusNotFound)

	h.principal = h.user("filesOnly", "shared", authutil.AppFiles)
	ask("shared/good.cbz", http.StatusOK)
}

func TestListBooksIncludesCBZAndFormatFilter(t *testing.T) {
	t.Parallel()
	l := newLibrary(t)
	l.write("novel.epub")
	l.write("manual.pdf")
	comic := buildCBZ(t, map[string][]byte{
		"ComicInfo.xml": []byte(`<ComicInfo><Title>Issue One</Title><Writer>Alice</Writer></ComicInfo>`),
		"01.jpg":        []byte("cover"),
	})
	if err := os.WriteFile(filepath.Join(l.filesDir, "issue1.cbz"), comic, 0o644); err != nil {
		t.Fatal(err)
	}
	l.backfill()

	var all []books.BookJSON
	l.get("/api/v1/books", &all)
	if len(all) != 3 {
		t.Fatalf("all books = %d, want 3", len(all))
	}

	var comics []books.BookJSON
	l.get("/api/v1/books?format=cbz", &comics)
	if len(comics) != 1 || comics[0].Title != "Issue One" || comics[0].Format != "cbz" || !comics[0].HasCover {
		t.Fatalf("cbz filter = %+v", comics)
	}
}
