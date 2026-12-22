// cspell:ignore moby

package thumbnails_test

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"hash/crc32"
	"image"
	"image/color"
	"image/png"
	"mime/multipart"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"testing"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/reading"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func coverRoute(rel string) string {
	return "/api/v0/books/cover?" + url.Values{"path": {rel}}.Encode()
}

// chooseCover uploads picture as rel's cover and expects want.
func (h thumbnailHarness) chooseCover(t *testing.T, rel string, picture []byte, want int) books.BookEditJSON {
	t.Helper()
	var body bytes.Buffer
	form := multipart.NewWriter(&body)
	part, err := form.CreateFormFile("cover", "picture")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := part.Write(picture); err != nil {
		t.Fatal(err)
	}
	if err := form.Close(); err != nil {
		t.Fatal(err)
	}
	w := testkit.DoRequest(h.engine, http.MethodPut, coverRoute(rel), &body, form.FormDataContentType())
	if w.Code != want {
		t.Fatalf("PUT cover of %s = %d %s, want %d", rel, w.Code, w.Body.String(), want)
	}
	var out books.BookEditJSON
	if want == http.StatusOK {
		if err := json.Unmarshal(w.Body.Bytes(), &out); err != nil {
			t.Fatal(err)
		}
	}
	return out
}

func (h thumbnailHarness) getJSON(t *testing.T, path string, out any) {
	t.Helper()
	w := testkit.DoGet(h.engine, path)
	if w.Code != http.StatusOK {
		t.Fatalf("GET %s = %d %s", path, w.Code, w.Body.String())
	}
	if err := json.Unmarshal(w.Body.Bytes(), out); err != nil {
		t.Fatal(err)
	}
}

// coverColor is the color in the middle of the thumbnail of rel, and the
// response's Cache-Control.
func (h thumbnailHarness) coverColor(t *testing.T, rel, version string) (color.RGBA, string) {
	t.Helper()
	w := testkit.DoGet(h.engine, "/api/v0/thumbnails/"+(&url.URL{Path: rel}).EscapedPath()+"?v="+version)
	if w.Code != http.StatusOK {
		t.Fatalf("thumbnail of %s = %d %s", rel, w.Code, w.Body.String())
	}
	img, format, err := image.Decode(w.Body)
	if err != nil || format != "jpeg" {
		t.Fatalf("thumbnail of %s is %q: %v", rel, format, err)
	}
	c := color.RGBAModel.Convert(img.At(img.Bounds().Dx()/2, img.Bounds().Dy()/2)).(color.RGBA)
	return c, w.Header().Get("Cache-Control")
}

func isRed(c color.RGBA) bool  { return c.R > 200 && c.G < 60 && c.B < 60 }
func isBlue(c color.RGBA) bool { return c.B > 200 && c.R < 60 && c.G < 60 }

// TestBookCover_Chosen: a chosen cover wins over the book's own, a sidecar and
// a missing one, is named by a version everywhere a cover is listed, outlasts a
// rebuild and a rename, and goes back to the book's own.
func TestBookCover_Chosen(t *testing.T) {
	h := newThumbnailHarness(t)
	red, blue := color.RGBA{R: 255, A: 255}, color.RGBA{B: 255, A: 255}
	own := coverOf(t, 300, 450, blue)
	h.writeBooks(t, map[string][]byte{
		"moby.epub":          epubWithCover(t, own),
		"eyre/book.epub":     epubWithCover(t, own),
		"eyre/metadata.opf":  []byte(calibreOPF),
		"eyre/cover.jpg":     own,
		"bare.pdf":           []byte("%PDF-1.4\n%%EOF"),
		"series/second.epub": epubWithCover(t, own),
	})

	fsys, err := vfstest.NewLocalVFS(h.filesDir, vfs.FilesNamespace(""))
	if err != nil {
		t.Fatal(err)
	}
	backfill := func() {
		t.Helper()
		if _, err := books.BackfillDevice(context.Background(), h.database.Db, fsys, ""); err != nil {
			t.Fatal(err)
		}
	}
	backfill()

	if c, _ := h.coverColor(t, "moby.epub", ""); !isBlue(c) {
		t.Fatalf("the book's own cover = %v", c)
	}
	var version string
	for _, rel := range []string{"moby.epub", "eyre/book.epub", "bare.pdf"} {
		saved := h.chooseCover(t, rel, coverOf(t, 300, 450, red), http.StatusOK)
		if saved.CoverVersion == "" || !saved.HasCover {
			t.Fatalf("saved cover of %s = %+v", rel, saved)
		}
		version = saved.CoverVersion
		c, cache := h.coverColor(t, rel, version)
		if !isRed(c) || cache != photos.Immutable {
			t.Errorf("chosen cover of %s = %v, %q", rel, c, cache)
		}
	}
	if _, cache := h.coverColor(t, "moby.epub", "stale"); cache == photos.Immutable {
		t.Error("another version's address is kept for good")
	}
	if own, err := os.ReadFile(filepath.Join(h.filesDir, "moby.epub")); err != nil || !bytes.Equal(own, epubWithCover(t, coverOf(t, 300, 450, blue))) {
		t.Errorf("the book file changed: %v", err)
	}

	// Correcting the text keeps the cover.
	w := testkit.DoJSON(h.engine, http.MethodPut, "/api/v0/books/edits", map[string]any{
		"relPath": "moby.epub", "title": "The Whale", "authors": []string{"Herman Melville"}, "series": "Sea",
	})
	if w.Code != http.StatusOK {
		t.Fatalf("PUT edits = %d %s", w.Code, w.Body.String())
	}

	listed := func(rel string) books.BookJSON {
		t.Helper()
		var list []books.BookJSON
		h.getJSON(t, "/api/v0/books", &list)
		for _, b := range list {
			if b.RelPath == rel {
				return b
			}
		}
		t.Fatalf("%s is not listed", rel)
		return books.BookJSON{}
	}
	if b := listed("moby.epub"); b.CoverVersion != version || !b.HasCover || b.Title != "The Whale" {
		t.Errorf("listed = %+v", b)
	}
	if b := listed("series/second.epub"); b.CoverVersion != "" || !b.HasCover {
		t.Errorf("a book with its own cover is listed as %+v", b)
	}
	admin := *h.principal
	*h.principal = accessutil.Principal{UserID: h.userID}
	testkit.GrantPathAccess(t, h.database, h.userID, "moby.epub", accessutil.Read)
	reader := *h.principal
	for name, who := range map[string]accessutil.Principal{"an admin": admin, "a reader": reader} {
		*h.principal = who
		for _, group := range []string{"authors", "series"} {
			var groups []books.GroupJSON
			h.getJSON(t, "/api/v0/books/"+group, &groups)
			if len(groups) != 1 || groups[0].Cover == nil || groups[0].Cover.CoverVersion != version {
				t.Errorf("%s of %s = %+v", group, name, groups)
			}
		}
	}
	*h.principal = reader
	made := testkit.DoJSON(h.engine, http.MethodPost, "/api/v0/books/collections", map[string]string{"name": "Club"})
	var shelf books.CollectionJSON
	if err := json.Unmarshal(made.Body.Bytes(), &shelf); err != nil {
		t.Fatal(err)
	}
	if _, err := h.database.Db.Exec("INSERT INTO book_collection_items (collection_id, device_serial, rel_path) VALUES ($1, '', 'moby.epub')", shelf.ID); err != nil {
		t.Fatal(err)
	}
	var shelves []books.CollectionJSON
	h.getJSON(t, "/api/v0/books/collections", &shelves)
	if len(shelves) != 1 || shelves[0].Cover == nil || shelves[0].Cover.CoverVersion != version {
		t.Errorf("collections = %+v", shelves)
	}
	*h.principal = admin

	// A rename, and a library read again from the files.
	if err := os.Rename(filepath.Join(h.filesDir, "moby.epub"), filepath.Join(h.filesDir, "whale.epub")); err != nil {
		t.Fatal(err)
	}
	if err := reading.MovePath(context.Background(), h.database.Queries, "", "moby.epub", "", "whale.epub"); err != nil {
		t.Fatal(err)
	}
	if _, err := books.DropDevice(context.Background(), h.database.Db, ""); err != nil {
		t.Fatal(err)
	}
	backfill()
	if c, _ := h.coverColor(t, "whale.epub", version); !isRed(c) {
		t.Errorf("cover after the rename = %v", c)
	}

	// Dropping the cover keeps the title.
	if w := testkit.DoRequest(h.engine, http.MethodDelete, coverRoute("whale.epub"), nil, ""); w.Code != http.StatusOK {
		t.Fatalf("DELETE cover = %d %s", w.Code, w.Body.String())
	}
	if b := listed("whale.epub"); b.CoverVersion != "" || b.Title != "The Whale" {
		t.Errorf("listed after dropping the cover = %+v", b)
	}
	if c, _ := h.coverColor(t, "whale.epub", ""); !isBlue(c) {
		t.Errorf("cover after dropping the chosen one = %v", c)
	}
	// A book with nothing left corrected keeps no row.
	if w := testkit.DoRequest(h.engine, http.MethodDelete, coverRoute("bare.pdf"), nil, ""); w.Code != http.StatusOK {
		t.Fatalf("DELETE cover = %d %s", w.Code, w.Body.String())
	}
	if _, err := h.database.Queries.GetBookEdit(context.Background(), db.GetBookEditParams{RelPath: "bare.pdf"}); err == nil {
		t.Error("an empty correction was kept")
	}
}

// TestBookCover_ChosenRefusals: what cannot be a cover, and who cannot choose
// one.
func TestBookCover_ChosenRefusals(t *testing.T) {
	h := newThumbnailHarness(t)
	h.writeBooks(t, map[string][]byte{"shared/moby.epub": epubWithCover(t, coverOf(t, 10, 10, color.White))})
	const rel = "shared/moby.epub"
	picture := coverOf(t, 10, 10, color.Black)

	h.chooseCover(t, rel, []byte("<svg xmlns='http://www.w3.org/2000/svg'/>"), http.StatusUnsupportedMediaType)
	h.chooseCover(t, rel, bytes.Repeat([]byte{1}, books.MaxCoverBytes+1), http.StatusRequestEntityTooLarge)
	h.chooseCover(t, rel, bytes.Repeat([]byte{1}, books.MaxCoverBytes+1<<20), http.StatusRequestEntityTooLarge)
	h.chooseCover(t, rel, hugePNG(t), http.StatusRequestEntityTooLarge)
	h.chooseCover(t, "missing.epub", picture, http.StatusNotFound)
	if w := testkit.DoRequest(h.engine, http.MethodPut, coverRoute(rel), nil, ""); w.Code != http.StatusBadRequest {
		t.Errorf("no picture = %d", w.Code)
	}

	*h.principal = accessutil.Principal{UserID: h.userID}
	h.chooseCover(t, rel, picture, http.StatusNotFound)
	testkit.GrantPathAccess(t, h.database, h.userID, "shared", accessutil.Read)
	h.chooseCover(t, rel, picture, http.StatusForbidden)
	testkit.GrantPathAccess(t, h.database, h.userID, "shared", accessutil.Write)
	h.chooseCover(t, rel, picture, http.StatusOK)
}

// hugePNG is a tiny PNG whose header claims 60,000 pixels on a side.
func hugePNG(t *testing.T) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := png.Encode(&buf, image.NewGray(image.Rect(0, 0, 1, 1))); err != nil {
		t.Fatal(err)
	}
	data := buf.Bytes()
	binary.BigEndian.PutUint32(data[16:], 60_000)
	binary.BigEndian.PutUint32(data[20:], 60_000)
	binary.BigEndian.PutUint32(data[29:], crc32.ChecksumIEEE(data[12:29]))
	return data
}

// TestEncodeBookCover: a big picture is scaled down, a small one is not scaled
// up, and a see-through one lands on white.
func TestEncodeBookCover(t *testing.T) {
	var seeThrough bytes.Buffer
	if err := png.Encode(&seeThrough, image.NewNRGBA(image.Rect(0, 0, 40, 60))); err != nil {
		t.Fatal(err)
	}
	for name, tc := range map[string]struct {
		in   []byte
		w, h int
	}{
		"tall":        {coverOf(t, 1000, 2000, color.White), 800, 1600},
		"see-through": {seeThrough.Bytes(), 40, 60},
	} {
		t.Run(name, func(t *testing.T) {
			out, err := photos.EncodeBookCover(bytes.NewReader(tc.in))
			if err != nil {
				t.Fatal(err)
			}
			img, format, err := image.Decode(bytes.NewReader(out))
			if err != nil || format != "jpeg" {
				t.Fatalf("format %q: %v", format, err)
			}
			if size := img.Bounds().Size(); size.X != tc.w || size.Y != tc.h {
				t.Errorf("size = %v", size)
			}
			if r, g, b, _ := img.At(5, 5).RGBA(); min(r, g, b) < 0xf000 {
				t.Errorf("corner = %x %x %x, want white", r, g, b)
			}
		})
	}
}
