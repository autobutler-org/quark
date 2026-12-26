package thumbnails_test

// cspell:ignore OEBPS rootfile rootfiles moby unindexed

import (
	"archive/tar"
	"archive/zip"
	"bytes"
	"context"
	"encoding/base64"
	"encoding/binary"
	"hash/crc32"
	"image"
	"image/color"
	"image/jpeg"
	"net/http"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

const bookContainerXML = `<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>`

const bookOPF = `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Moby-Dick</dc:title></metadata>
<manifest><item id="cov" href="cover.jpg" media-type="image/jpeg" properties="cover-image"/></manifest>
<spine/>
</package>`

// calibreOPF is a Calibre metadata.opf, which makes its folder a book folder
// whose cover.jpg is the book's cover.
const calibreOPF = `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Jane Eyre</dc:title></metadata>
</package>`

// coverOf is a w x h JPEG in one color.
func coverOf(t *testing.T, w, h int, c color.Color) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			img.Set(x, y, c)
		}
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, nil); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// epubWithCover is an EPUB whose package names cover as its cover image.
func epubWithCover(t *testing.T, cover []byte) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for _, part := range []struct {
		name string
		data []byte
	}{
		{"mimetype", []byte("application/epub+zip")},
		{"META-INF/container.xml", []byte(bookContainerXML)},
		{"OEBPS/content.opf", []byte(bookOPF)},
		{"OEBPS/cover.jpg", cover},
	} {
		w, err := zw.Create(part.name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write(part.data); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// writeBooks writes each file into the internal drive, then indexes every
// book among them into the books library.
func (h thumbnailHarness) writeBooks(t *testing.T, files map[string][]byte) {
	t.Helper()
	for rel, data := range files {
		full := filepath.Join(h.filesDir, filepath.FromSlash(rel))
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, data, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	fsys, err := vfstest.NewLocalVFS(h.filesDir, vfs.FilesNamespace(""))
	if err != nil {
		t.Fatal(err)
	}
	for rel := range files {
		if !books.IsBookPath(rel) {
			continue
		}
		if _, err := books.IndexBook(context.Background(), h.database.Db, fsys, "", rel); err != nil {
			t.Fatalf("index %s: %v", rel, err)
		}
	}
}

// TestGetThumbnail_EPUBCover: an EPUB's thumbnail is the cover image its
// package names, at every size tier, served as a JPEG the browser may not
// sniff.
func TestGetThumbnail_EPUBCover(t *testing.T) {
	h := newThumbnailHarness(t)
	h.writeBooks(t, map[string][]byte{"Books/moby.epub": epubWithCover(t, coverOf(t, 300, 450, color.White))})

	for _, tier := range []struct {
		size          string
		width, height int
	}{{"sm", 96, 96}, {"md", 240, 240}, {"lg", 400, 400}, {"preview", 300, 450}} {
		w := h.do("/api/v1/thumbnails/Books/moby.epub?size=" + tier.size)
		expectJPEG(t, w, tier.width, tier.height)
		if got := w.Header().Get("X-Content-Type-Options"); got != "nosniff" {
			t.Errorf("%s: X-Content-Type-Options = %q, want nosniff", tier.size, got)
		}
	}
}

// TestGetThumbnail_CBZCover: a CBZ comic's thumbnail is its first image page
// in natural order, served as a JPEG with nosniff.
func TestGetThumbnail_CBZCover(t *testing.T) {
	h := newThumbnailHarness(t)
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for _, part := range []struct {
		name string
		data []byte
	}{
		{"ComicInfo.xml", []byte("<ComicInfo><Title>Space Adventures</Title></ComicInfo>")},
		{"page10.jpg", coverOf(t, 200, 300, color.Black)},
		{"page2.jpg", coverOf(t, 300, 450, color.White)},
	} {
		w, err := zw.Create(part.name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write(part.data); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	h.writeBooks(t, map[string][]byte{"Comics/space.cbz": buf.Bytes()})

	w := h.do("/api/v1/thumbnails/Comics/space.cbz?size=md")
	expectJPEG(t, w, 240, 240)
	if got := w.Header().Get("X-Content-Type-Options"); got != "nosniff" {
		t.Errorf("X-Content-Type-Options = %q, want nosniff", got)
	}
}

// TestGetThumbnail_ComicArchiveCovers: .cbr, .cb7, and .cbt comics serve their
// first natural-order page as a re-encoded JPEG thumbnail with nosniff.
func TestGetThumbnail_ComicArchiveCovers(t *testing.T) {
	h := newThumbnailHarness(t)
	coverJPEG := coverOf(t, 300, 450, color.White)

	// Build .cbt (tar).
	var cbtBuf bytes.Buffer
	tw := tar.NewWriter(&cbtBuf)
	for _, part := range []struct {
		name string
		data []byte
	}{
		{"page10.jpg", coverOf(t, 200, 300, color.Black)},
		{"page2.jpg", coverJPEG},
	} {
		if err := tw.WriteHeader(&tar.Header{Name: part.name, Mode: 0o644, Size: int64(len(part.data)), Typeflag: tar.TypeReg}); err != nil {
			t.Fatal(err)
		}
		if _, err := tw.Write(part.data); err != nil {
			t.Fatal(err)
		}
	}
	if err := tw.Close(); err != nil {
		t.Fatal(err)
	}

	// Build stored RAR5 (.cbr) holding the JPEG cover.
	cbrBytes := minimalStoredRAR5(t, "page1.jpg", coverJPEG)

	// Reuse the real solid .cb7 fixture from internal/books/testdata.
	cb7Bytes, err := os.ReadFile(filepath.Join("..", "books", "testdata", "sample.cb7"))
	if err != nil {
		t.Fatal(err)
	}

	h.writeBooks(t, map[string][]byte{
		"Comics/issue.cbr": cbrBytes,
		"Comics/issue.cb7": cb7Bytes,
		"Comics/issue.cbt": cbtBuf.Bytes(),
	})

	for _, rel := range []string{"Comics/issue.cbr", "Comics/issue.cb7", "Comics/issue.cbt"} {
		t.Run(rel, func(t *testing.T) {
			w := h.do("/api/v1/thumbnails/" + rel + "?size=md")
			expectJPEG(t, w, 240, 240)
			if got := w.Header().Get("X-Content-Type-Options"); got != "nosniff" {
				t.Errorf("X-Content-Type-Options = %q, want nosniff", got)
			}
		})
	}
}

func minimalStoredRAR5(t *testing.T, name string, data []byte) []byte {
	t.Helper()
	appendBlock := func(dst *bytes.Buffer, blockType uint64, body, payload []byte) {
		var hdr bytes.Buffer
		var tmp [binary.MaxVarintLen64]byte
		putU := func(v uint64) { hdr.Write(tmp[:binary.PutUvarint(tmp[:], v)]) }
		flags := uint64(0)
		if len(payload) > 0 {
			flags |= 0x0002
		}
		putU(blockType)
		putU(flags)
		if len(payload) > 0 {
			putU(uint64(len(payload)))
		}
		hdr.Write(body)
		var sized bytes.Buffer
		sized.Write(tmp[:binary.PutUvarint(tmp[:], uint64(hdr.Len()))])
		sized.Write(hdr.Bytes())
		var crcBuf [4]byte
		binary.LittleEndian.PutUint32(crcBuf[:], crc32.ChecksumIEEE(sized.Bytes()))
		dst.Write(crcBuf[:])
		dst.Write(sized.Bytes())
		dst.Write(payload)
	}
	var out bytes.Buffer
	out.WriteString("Rar!\x1a\x07\x01\x00")
	appendBlock(&out, 1, []byte{0x00}, nil)
	var body bytes.Buffer
	var tmp [binary.MaxVarintLen64]byte
	putU := func(v uint64) { body.Write(tmp[:binary.PutUvarint(tmp[:], v)]) }
	putU(0x0004)
	putU(uint64(len(data)))
	putU(0o644)
	var crcBuf [4]byte
	binary.LittleEndian.PutUint32(crcBuf[:], crc32.ChecksumIEEE(data))
	body.Write(crcBuf[:])
	putU(0) // stored
	putU(1) // unix
	putU(uint64(len(name)))
	body.WriteString(name)
	appendBlock(&out, 2, body.Bytes(), data)
	appendBlock(&out, 5, []byte{0x00}, nil)
	return out.Bytes()
}

// TestGetThumbnail_SidecarCover: a book in a Calibre folder has the folder's
// cover.jpg, a PDF as well as an EPUB, and the device never asks a client to
// render that PDF.
func TestGetThumbnail_SidecarCover(t *testing.T) {
	h := newThumbnailHarness(t)
	h.writeBooks(t, map[string][]byte{
		"Calibre/Jane Eyre/metadata.opf":  []byte(calibreOPF),
		"Calibre/Jane Eyre/cover.jpg":     coverOf(t, 200, 300, color.White),
		"Calibre/Jane Eyre/Jane Eyre.pdf": []byte("%PDF-1.7 not much of one"),
	})
	expectJPEG(t, h.do("/api/v1/thumbnails/Calibre/Jane%20Eyre/Jane%20Eyre.pdf?size=md"), 240, 240)
}

// TestGetThumbnail_OversizedCoverRefused: a cover over books.MaxCoverBytes is
// refused by its size before it is decoded, and the book reads as having no
// cover.
func TestGetThumbnail_OversizedCoverRefused(t *testing.T) {
	h := newThumbnailHarness(t)
	h.writeBooks(t, map[string][]byte{"Books/huge.epub": epubWithCover(t, make([]byte, books.MaxCoverBytes+1))})

	w := h.do("/api/v1/thumbnails/Books/huge.epub")
	if clientRender(t, w) {
		t.Error("an EPUB's missing cover is the client's to draw, not to render")
	}
}

// TestGetThumbnail_BookWithoutCover: an EPUB with no cover, or none the
// device can decode, is a plain 404 the client draws a placeholder for.
func TestGetThumbnail_BookWithoutCover(t *testing.T) {
	h := newThumbnailHarness(t)
	h.writeBooks(t, map[string][]byte{"Books/broken.epub": epubWithCover(t, []byte("<svg onload=alert(1)/>"))})
	if clientRender(t, h.do("/api/v1/thumbnails/Books/broken.epub")) {
		t.Error("an undecodable EPUB cover should not ask for a client render")
	}
	writeUndecodable(t, h.filesDir, "Books/unindexed.epub")
	if clientRender(t, h.do("/api/v1/thumbnails/Books/unindexed.epub")) {
		t.Error("an EPUB the index has no row for should not ask for a client render")
	}
}

// TestGetThumbnail_PDFNeedsClientRender: a PDF with no sidecar cover is a
// 404 marked clientRender, the first page a client PUTs is then served at
// every tier, and a PDF has no preview tier to render.
func TestGetThumbnail_PDFNeedsClientRender(t *testing.T) {
	h := newThumbnailHarness(t)
	h.writeBooks(t, map[string][]byte{"Books/paper.pdf": []byte("%PDF-1.7 not much of one")})

	if !clientRender(t, h.do("/api/v1/thumbnails/Books/paper.pdf?size=sm")) {
		t.Fatal("want clientRender on a PDF's 404")
	}
	if clientRender(t, h.do("/api/v1/thumbnails/Books/paper.pdf?size=preview")) {
		t.Error("a PDF's preview should be a plain 404")
	}
	w := h.put(t, "/api/v1/thumbnails/Books/paper.pdf", map[string][]byte{"thumbnail": jpegOf(t, 300, 400)})
	if w.Code != http.StatusNoContent {
		t.Fatalf("PUT = %d: %s", w.Code, w.Body.String())
	}
	expectJPEG(t, h.do("/api/v1/thumbnails/Books/paper.pdf?size=sm"), 96, 96)
	expectJPEG(t, h.do("/api/v1/thumbnails/Books/paper.pdf"), 400, 400)

	w = h.put(t, "/api/v1/thumbnails/Books/paper.pdf", map[string][]byte{"preview": jpegOf(t, 300, 400)})
	if w.Code != http.StatusBadRequest {
		t.Errorf("PUT a PDF preview = %d, want 400", w.Code)
	}
}

// TestGetThumbnail_ReplacedBookGetsNewCover: a book replaced by another with
// a different cover is served the new one, not the cache entry of the old.
func TestGetThumbnail_ReplacedBookGetsNewCover(t *testing.T) {
	h := newThumbnailHarness(t)
	rel := "Books/moby.epub"
	h.writeBooks(t, map[string][]byte{rel: epubWithCover(t, coverOf(t, 200, 300, color.White))})
	if got := centerGray(t, h.do("/api/v1/thumbnails/"+rel+"?size=sm").Body.Bytes()); got < 200 {
		t.Fatalf("first cover is %d gray, want white", got)
	}

	// Written and dated a minute on before it is indexed again, as a sync
	// replacing it would.
	full := filepath.Join(h.filesDir, filepath.FromSlash(rel))
	if err := os.WriteFile(full, epubWithCover(t, coverOf(t, 200, 300, color.Black)), 0o644); err != nil {
		t.Fatal(err)
	}
	later := time.Now().Add(time.Minute)
	if err := os.Chtimes(full, later, later); err != nil {
		t.Fatal(err)
	}
	fsys, err := vfstest.NewLocalVFS(h.filesDir, vfs.FilesNamespace(""))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := books.IndexBook(context.Background(), h.database.Db, fsys, "", rel); err != nil {
		t.Fatal(err)
	}
	if got := centerGray(t, h.do("/api/v1/thumbnails/"+rel+"?size=sm").Body.Bytes()); got > 50 {
		t.Errorf("replaced cover is %d gray, want black", got)
	}
}

// centerGray is the gray level of the middle pixel of a JPEG.
func centerGray(t *testing.T, data []byte) uint8 {
	t.Helper()
	img, err := jpeg.Decode(bytes.NewReader(data))
	if err != nil {
		t.Fatalf("not a JPEG: %v", err)
	}
	b := img.Bounds()
	return color.GrayModel.Convert(img.At(b.Dx()/2, b.Dy()/2)).(color.Gray).Y
}

func TestGetThumbnail_FolderAudiobookCover(t *testing.T) {
	h := newThumbnailHarness(t)
	files := map[string][]byte{
		"Audiobooks/Dune/01.mp3":    []byte("not-a-real-mp3"),
		"Audiobooks/Dune/02.mp3":    []byte("not-a-real-mp3"),
		"Audiobooks/Dune/cover.jpg": coverOf(t, 200, 300, color.White),
	}
	for rel, data := range files {
		full := filepath.Join(h.filesDir, filepath.FromSlash(rel))
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, data, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	fsys, err := vfstest.NewLocalVFS(h.filesDir, vfs.FilesNamespace(""))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := books.BackfillDevice(context.Background(), h.database.Db, fsys, ""); err != nil {
		t.Fatalf("BackfillDevice: %v", err)
	}
	expectJPEG(t, h.do("/api/v1/thumbnails/Audiobooks/Dune?size=md"), 240, 240)
}

// fb2WithCover is an FB2 file whose <coverpage> names cover.png holding cover.
func fb2WithCover(t *testing.T, cover []byte) []byte {
	t.Helper()
	return []byte(`<?xml version="1.0" encoding="utf-8"?><FictionBook xmlns:l="http://www.w3.org/1999/xlink">` +
		`<description><title-info><book-title>FB2 Cover</book-title><coverpage><image l:href="#cover.png"/></coverpage></title-info></description>` +
		`<body><section><p>hi</p></section></body>` +
		`<binary id="cover.png" content-type="image/png">` + base64.StdEncoding.EncodeToString(cover) + `</binary></FictionBook>`)
}

// TestGetThumbnail_FB2Cover: an FB2's thumbnail (plain or .fb2.zip) is its
// embedded cover picture, re-encoded as a JPEG.
func TestGetThumbnail_FB2Cover(t *testing.T) {
	h := newThumbnailHarness(t)
	raw := fb2WithCover(t, coverOf(t, 200, 300, color.White))
	var zipBuf bytes.Buffer
	zw := zip.NewWriter(&zipBuf)
	w, err := zw.Create("story.fb2")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := w.Write(raw); err != nil {
		t.Fatal(err)
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	h.writeBooks(t, map[string][]byte{
		"Books/story.fb2":     raw,
		"Books/story.fb2.zip": zipBuf.Bytes(),
	})

	expectJPEG(t, h.do("/api/v1/thumbnails/Books/story.fb2?size=md"), 240, 240)
	expectJPEG(t, h.do("/api/v1/thumbnails/Books/story.fb2.zip?size=sm"), 96, 96)
}
