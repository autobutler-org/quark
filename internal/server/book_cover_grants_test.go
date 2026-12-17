package server

// cspell:ignore OEBPS rootfile rootfiles moby unindexed

import (
	"archive/zip"
	"bytes"
	"context"
	"net/http"
	"path/filepath"
	"testing"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/pkg/util/authutil"
)

// coverEPUB is an EPUB whose package names cover.jpg, holding cover, as its
// cover image.
func coverEPUB(t *testing.T, cover []byte) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for _, part := range [][2]string{
		{"mimetype", "application/epub+zip"},
		{"META-INF/container.xml", `<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`},
		{"OEBPS/content.opf", `<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Moby-Dick</dc:title></metadata><manifest><item id="cov" href="cover.jpg" media-type="image/jpeg" properties="cover-image"/></manifest><spine/></package>`},
		{"OEBPS/cover.jpg", string(cover)},
	} {
		w, err := zw.Create(part[0])
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write([]byte(part[1])); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// TestAppGrants_BookCovers: an account granted only Books gets the covers of
// the books it can read (#4888, #4121), uploads a PDF's first page, and is
// refused every other kind of thumbnail; an account granted only Photos is
// refused a book's cover.
func TestAppGrants_BookCovers(t *testing.T) {
	h := newAppGrantHarness(t)
	booksOnly := h.account(t, "books-user", false, []string{authutil.AppBooks})
	photosOnly := h.account(t, "photos-user", false, []string{authutil.AppPhotos})

	writeFixtureFile(t, filepath.Join(h.filesDir, "shared", "moby.epub"), coverEPUB(t, tinyJPEGBytes(t)))
	writeFixtureFile(t, filepath.Join(h.filesDir, "shared", "paper.pdf"), []byte("%PDF-1.7 not much of one"))
	writeFixtureFile(t, filepath.Join(h.filesDir, "private", "secret.epub"), coverEPUB(t, tinyJPEGBytes(t)))
	for _, rel := range []string{"shared/moby.epub", "shared/paper.pdf", "private/secret.epub"} {
		if _, err := books.IndexBook(context.Background(), h.database.Db, h.filesVFS, "", rel); err != nil {
			t.Fatalf("index %s: %v", rel, err)
		}
	}

	if w := h.doJSON(http.MethodGet, "/api/v0/thumbnails/shared/moby.epub?size=sm", booksOnly.token, nil); w.Code != http.StatusOK {
		t.Errorf("books GET EPUB cover = %d, want 200; body = %s", w.Code, w.Body.String())
	}
	if w := h.doJSON(http.MethodGet, "/api/v0/thumbnails/private/secret.epub?size=sm", booksOnly.token, nil); w.Code != http.StatusNotFound {
		t.Errorf("books GET unreadable EPUB cover = %d, want 404", w.Code)
	}
	if w := h.doJSON(http.MethodGet, "/api/v0/thumbnails/shared/paper.pdf?size=sm", booksOnly.token, nil); w.Code != http.StatusNotFound {
		t.Errorf("books GET unrendered PDF cover = %d, want 404", w.Code)
	}
	if w := h.doMultipart(http.MethodPut, "/api/v0/thumbnails/shared/paper.pdf", booksOnly.token, "thumbnail", "thumb.jpg", tinyJPEGBytes(t)); w.Code != http.StatusNoContent {
		t.Fatalf("books PUT PDF cover = %d, want 204; body = %s", w.Code, w.Body.String())
	}
	if w := h.doJSON(http.MethodGet, "/api/v0/thumbnails/shared/paper.pdf?size=sm", booksOnly.token, nil); w.Code != http.StatusOK {
		t.Errorf("books GET rendered PDF cover = %d, want 200; body = %s", w.Code, w.Body.String())
	}

	assertAppRefused(t, "books GET photo thumbnail", h.doJSON(http.MethodGet, "/api/v0/thumbnails/shared/photo.jpg?size=sm", booksOnly.token, nil))
	assertAppRefused(t, "photos GET EPUB cover", h.doJSON(http.MethodGet, "/api/v0/thumbnails/shared/moby.epub?size=sm", photosOnly.token, nil))
	assertAppRefused(t, "photos PUT PDF cover", h.doMultipart(http.MethodPut, "/api/v0/thumbnails/shared/paper.pdf", photosOnly.token, "thumbnail", "thumb.jpg", tinyJPEGBytes(t)))
}
