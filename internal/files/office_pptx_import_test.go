package files_test

// cspell:words Lato fntdata cmap glyf hhea loca maxp

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"image"
	"image/png"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/pptxutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// writePptx seeds a .pptx at rel: one slide with a picture, and one with
// notes.
func writePptx(t *testing.T, filesDir, rel string) {
	t.Helper()
	var pic bytes.Buffer
	if err := png.Encode(&pic, image.NewGray(image.Rect(0, 0, 2, 2))); err != nil {
		t.Fatal(err)
	}
	var out bytes.Buffer
	if _, err := pptxutil.ExportQslide(pptxutil.ExportQslideParams{
		Source: strings.NewReader(`{"schemaVersion":1,"title":"Talk","slides":[
			{"id":"s1","elements":[{"id":"a","type":"image","frame":{"x":0,"y":0,"width":10,"height":10},"source":"x.png"}]},
			{"id":"s2","elements":[],"notes":"Thanks"}]}`),
		Out: &out,
		OpenImage: func(string) (io.ReadCloser, int64, error) {
			return io.NopCloser(bytes.NewReader(pic.Bytes())), int64(pic.Len()), nil
		},
	}); err != nil {
		t.Fatal(err)
	}
	seedFile(t, filesDir, rel, out.Bytes())
}

// importResponse decodes a successful import.
func importResponse(t *testing.T, w *httptest.ResponseRecorder) files.ImportPptxJSON {
	t.Helper()
	if w.Code != http.StatusOK {
		t.Fatalf("import = %d: %s", w.Code, w.Body.String())
	}
	var got files.ImportPptxJSON
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatalf("decode %s: %v", w.Body.String(), err)
	}
	return got
}

func TestImportPptx_WritesAQslideBesideThePresentation(t *testing.T) {
	t.Parallel()
	h := newAccessHarness(t, true)
	writePptx(t, h.filesDir, "shared/Talk.pptx")

	got := importResponse(t, h.post("/api/v1/files/import/pptx?filePath=shared/Talk.pptx"))
	if got.Path != "shared/Talk.qslide" || got.MediaDir != "shared/Talk_media" || got.Slides != 2 ||
		got.Pictures != 1 || got.Warnings == nil || len(got.Warnings) != 0 {
		t.Errorf("import = %+v", got)
	}
	if names, want := h.names(t, "shared"), []string{"Talk.pptx", "Talk.qslide", "Talk_media"}; !slices.Equal(names, want) {
		t.Errorf("folder = %v, want %v", names, want)
	}
	if names := h.names(t, "shared/Talk_media"); !slices.Equal(names, []string{"image1.png"}) {
		t.Errorf("media = %v", names)
	}

	// A second import keeps the first.
	again := importResponse(t, h.post("/api/v1/files/import/pptx?filePath=shared/Talk.pptx"))
	if again.Path != "shared/Talk_(1).qslide" {
		t.Errorf("second import = %+v", again)
	}
}

func TestImportPptx_WritesIntoTheFolderAskedFor(t *testing.T) {
	t.Parallel()
	h := newAccessHarness(t, true)
	writePptx(t, h.filesDir, "inbox/Talk.pptx")

	got := importResponse(t, h.post("/api/v1/files/import/pptx?filePath=inbox/Talk.pptx&rootDir=decks"))
	if got.Path != "decks/Talk.qslide" || got.MediaDir != "decks/Talk_media" {
		t.Errorf("import = %+v", got)
	}
	if names := h.names(t, "inbox"); !slices.Equal(names, []string{"Talk.pptx"}) {
		t.Errorf("the source folder changed: %v", names)
	}
	// The files root, asked for by name.
	root := importResponse(t, h.post("/api/v1/files/import/pptx?filePath=inbox/Talk.pptx&rootDir="))
	if root.Path != "Talk.qslide" {
		t.Errorf("import to the root = %+v", root)
	}
}

func TestImportPptx_CountsTheFontsItCarried(t *testing.T) {
	t.Parallel()
	h := newAccessHarness(t, true)
	writePptx(t, h.filesDir, "Talk.pptx")
	if got := importResponse(t, h.post("/api/v1/files/import/pptx?filePath=Talk.pptx")); got.Fonts != 0 {
		t.Errorf("a presentation with no embedded font: fonts = %d", got.Fonts)
	}
	withEmbeddedFont(t, h.filesDir, "Talk.pptx", minimalInstallableTTF())

	w := h.post("/api/v1/files/import/pptx?filePath=Talk.pptx&rootDir=decks")
	got := importResponse(t, w)
	if got.Fonts != 1 || got.Pictures != 1 || len(got.Warnings) != 0 || !strings.Contains(w.Body.String(), `"fonts":1`) {
		t.Errorf("import = %s", w.Body.String())
	}
}

func TestImportPptx_ReportsWhatItLeftOut(t *testing.T) {
	t.Parallel()
	h := newAccessHarness(t, true)
	writePptx(t, h.filesDir, "Talk.pptx")
	// Swap the picture for a format the editor cannot show.
	writePptxWithMedia(t, h.filesDir, "Talk.pptx", "\x01\x00\x00\x00 an EMF, say")

	got := importResponse(t, h.post("/api/v1/files/import/pptx?filePath=Talk.pptx"))
	if len(got.Warnings) != 1 || got.Warnings[0].Slide != 1 || got.MediaDir != "" || got.Pictures != 0 {
		t.Errorf("import = %+v", got)
	}
}

func TestImportPptx_RejectsBadRequests(t *testing.T) {
	t.Parallel()
	h := newAccessHarness(t, true)
	writeFixture(t, h.filesDir, "notes.txt")
	seedFile(t, h.filesDir, "Broken.pptx", []byte("not a zip"))

	expectCodes(t, http.StatusBadRequest, map[string]*httptest.ResponseRecorder{
		"no path":      h.post("/api/v1/files/import/pptx"),
		"not a pptx":   h.post("/api/v1/files/import/pptx?filePath=notes.txt"),
		"broken pptx":  h.post("/api/v1/files/import/pptx?filePath=Broken.pptx"),
		"climbing out": h.post("/api/v1/files/import/pptx?filePath=Broken.pptx&rootDir=../x"),
	})
	expectCodes(t, http.StatusNotFound, map[string]*httptest.ResponseRecorder{
		"missing": h.post("/api/v1/files/import/pptx?filePath=Missing.pptx"),
	})
	if names, want := h.names(t, ""), []string{"Broken.pptx", "notes.txt"}; !slices.Equal(names, want) {
		t.Errorf("a failed import left files behind: %v", names)
	}
}

func TestImportPptx_NeedsReadOnThePresentationAndWriteOnTheFolder(t *testing.T) {
	t.Parallel()
	h := newAccessHarness(t, false)
	writePptx(t, h.filesDir, "shared/Talk.pptx")
	writePptx(t, h.filesDir, "other/Talk.pptx")
	h.grant(t, "shared", accessutil.Read)
	h.grant(t, "mine", accessutil.Write)

	expectCodes(t, http.StatusForbidden, map[string]*httptest.ResponseRecorder{
		"read-only folder": h.post("/api/v1/files/import/pptx?filePath=shared/Talk.pptx"),
	})
	expectCodes(t, http.StatusNotFound, map[string]*httptest.ResponseRecorder{
		"unreadable presentation": h.post("/api/v1/files/import/pptx?filePath=other/Talk.pptx&rootDir=mine"),
	})

	got := importResponse(t, h.post("/api/v1/files/import/pptx?filePath=shared/Talk.pptx&rootDir=mine"))
	if got.Path != "mine/Talk.qslide" {
		t.Errorf("import = %+v", got)
	}
	// The caller owns what the import created.
	levels := h.levels(t)
	for _, p := range []string{"mine/Talk.qslide", "mine/Talk_media"} {
		if levels[accessutil.Canonical(p)] != accessutil.Owner.String() {
			t.Errorf("%s: level %q, want owner (rows %v)", p, levels[accessutil.Canonical(p)], levels)
		}
	}
}

// writePptxWithMedia rewrites the .pptx at rel with its one picture's bytes
// replaced by media.
func writePptxWithMedia(t *testing.T, filesDir, rel, media string) {
	t.Helper()
	full := filepath.Join(filesDir, filepath.FromSlash(rel))
	body, err := os.ReadFile(full)
	if err != nil {
		t.Fatal(err)
	}
	zr, err := zip.NewReader(bytes.NewReader(body), int64(len(body)))
	if err != nil {
		t.Fatal(err)
	}
	var out bytes.Buffer
	zw := zip.NewWriter(&out)
	for _, f := range zr.File {
		if f.Name != "ppt/media/image1.png" {
			if err := zw.Copy(f); err != nil {
				t.Fatal(err)
			}
			continue
		}
		w, err := zw.Create(f.Name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := io.WriteString(w, media); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	seedFile(t, filesDir, rel, out.Bytes())
}

// pptxDeck is a two-slide deck whose slides show the same picture.
const pptxDeck = `{"schemaVersion":1,"title":"Talk","slides":[
	{"id":"s1","elements":[{"id":"a","type":"image","frame":{"x":0,"y":0,"width":10,"height":10},"source":"dog.png"}]},
	{"id":"s2","elements":[{"id":"b","type":"image","frame":{"x":0,"y":0,"width":10,"height":10},"source":"dog.png"}],
	 "notes":"Thanks"}]}`

// seedPptx exports pptxDeck as a .pptx at rel under root.
func seedPptx(t *testing.T, root, rel string) {
	t.Helper()
	var pic bytes.Buffer
	if err := png.Encode(&pic, image.NewGray(image.Rect(0, 0, 2, 2))); err != nil {
		t.Fatal(err)
	}
	var out bytes.Buffer
	if _, err := pptxutil.ExportQslide(pptxutil.ExportQslideParams{
		Source: strings.NewReader(pptxDeck),
		Out:    &out,
		OpenImage: func(string) (io.ReadCloser, int64, error) {
			return io.NopCloser(bytes.NewReader(pic.Bytes())), int64(pic.Len()), nil
		},
	}); err != nil {
		t.Fatal(err)
	}
	writeTestFile(t, root, rel, out.Bytes())
}

func writeTestFile(t *testing.T, root, rel string, body []byte) {
	t.Helper()
	full := filepath.Join(root, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(full, body, 0o600); err != nil {
		t.Fatal(err)
	}
}

// importFixture is a files namespace and the event bus imports publish on.
type importFixture struct {
	root   string
	bus    *eventbus.Bus
	params files.ImportPptxParams
}

func newImportFixture(t *testing.T) importFixture {
	t.Helper()
	root := t.TempDir()
	fsys, err := vfstest.NewLocalVFS(root, "files")
	if err != nil {
		t.Fatal(err)
	}
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: "files", MountPath: "/"}, fsys); err != nil {
		t.Fatal(err)
	}
	bus := eventbus.New()
	return importFixture{root: root, bus: bus, params: files.ImportPptxParams{
		Ctx: context.Background(), Registry: registry, EventBus: bus,
	}}
}

// tree lists every file and folder under root, files-relative.
func (f importFixture) tree(t *testing.T) []string {
	t.Helper()
	var out []string
	err := filepath.WalkDir(f.root, func(p string, _ os.DirEntry, err error) error {
		if err != nil || p == f.root {
			return err
		}
		rel, _ := filepath.Rel(f.root, p)
		out = append(out, filepath.ToSlash(rel))
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	slices.Sort(out)
	return out
}

func TestImportPptxToQslideWritesThePresentationAndItsPictures(t *testing.T) {
	t.Parallel()
	f := newImportFixture(t)
	seedPptx(t, f.root, "decks/Talk.pptx")
	events, unsubscribe := f.bus.Subscribe("test")
	defer unsubscribe()

	params := f.params
	params.FilePath = "decks/Talk.pptx"
	params.RootDir = "decks"
	result, err := files.ImportPptxToQslide(params)
	if err != nil {
		t.Fatalf("import: %v", err)
	}
	if result.Path != "decks/Talk.qslide" || result.MediaDir != "decks/Talk_media" || !result.MediaDirCreated ||
		result.Slides != 2 || result.Pictures != 1 || len(result.Warnings) != 0 {
		t.Errorf("result = %+v", result)
	}
	if got, want := f.tree(t), []string{
		"decks", "decks/Talk.pptx", "decks/Talk.qslide", "decks/Talk_media",
		"decks/Talk_media/.trash", "decks/Talk_media/.trash/embedded-document-media",
		"decks/Talk_media/image1.png",
	}; !slices.Equal(got, want) {
		t.Errorf("tree = %v, want %v", got, want)
	}

	raw, err := os.ReadFile(filepath.Join(f.root, "decks", "Talk.qslide"))
	if err != nil {
		t.Fatal(err)
	}
	var doc struct {
		SchemaVersion int    `json:"schemaVersion"`
		Title         string `json:"title"`
		Slides        []struct {
			Elements []struct {
				Source string `json:"source"`
			} `json:"elements"`
			Notes string `json:"notes"`
		} `json:"slides"`
	}
	if err := json.Unmarshal(raw, &doc); err != nil {
		t.Fatalf("not a .qslide: %v\n%s", err, raw)
	}
	if doc.SchemaVersion != 1 || doc.Title != "Talk" || len(doc.Slides) != 2 || doc.Slides[1].Notes != "Thanks" {
		t.Errorf("presentation = %s", raw)
	}
	for _, s := range doc.Slides {
		if len(s.Elements) != 1 || s.Elements[0].Source != "decks/Talk_media/image1.png" {
			t.Errorf("slide elements = %+v", s.Elements)
		}
	}

	// The folder and the media folder are announced once each, after the
	// import finished.
	var paths []string
	timeout := time.After(time.Second)
	for len(paths) < 2 {
		select {
		case e := <-events:
			if e.Kind == eventbus.EventUpload {
				paths = append(paths, e.Path)
			}
		case <-timeout:
			t.Fatalf("events = %v, want the folder and the media folder", paths)
		}
	}
	if !slices.Equal(paths, []string{"decks", "decks/Talk_media"}) {
		t.Errorf("event paths = %v", paths)
	}

	// The ownership marker, not the presentation's current name or location,
	// keeps its pictures out of Photos. It is already durable before the first
	// photo listing, so deleting the deck cannot expose them.
	fsys, err := files.FilesVFS(params.Registry, "")
	if err != nil {
		t.Fatal(err)
	}
	if err := fsys.MkdirAll(params.Ctx, "archive"); err != nil {
		t.Fatal(err)
	}
	if err := fsys.Move(params.Ctx, result.Path, "archive/Renamed.qslide"); err != nil {
		t.Fatal(err)
	}
	if err := fsys.Delete(params.Ctx, "archive/Renamed.qslide", vfs.DeleteOptions{}); err != nil {
		t.Fatal(err)
	}
	loaded, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.System})
	if err != nil {
		t.Fatal(err)
	}
	photos, err := photos.ListPhotos(photos.ListPhotosParams{
		Ctx: params.Ctx, Registry: params.Registry, Access: loaded.Access, Limit: 50,
	})
	if err != nil {
		t.Fatal(err)
	}
	if photos.Total != 0 {
		t.Fatalf("after presentation rename, move and delete: photos = %+v, want none", photos.Photos)
	}
}

func TestImportPptxToQslideKeepsBoth(t *testing.T) {
	t.Parallel()
	f := newImportFixture(t)
	seedPptx(t, f.root, "Talk.pptx")
	params := f.params
	params.FilePath = "Talk.pptx"
	if _, err := files.ImportPptxToQslide(params); err != nil {
		t.Fatal(err)
	}
	result, err := files.ImportPptxToQslide(params)
	if err != nil {
		t.Fatal(err)
	}
	if result.Path != "Talk_(1).qslide" || result.MediaDirCreated ||
		!slices.Equal(result.Media, []string{"Talk_media/image1_(1).png"}) {
		t.Errorf("second import = %+v", result)
	}
	if got, want := f.tree(t), []string{
		"Talk.pptx", "Talk.qslide", "Talk_(1).qslide", "Talk_media", "Talk_media/.trash",
		"Talk_media/.trash/embedded-document-media", "Talk_media/image1.png", "Talk_media/image1_(1).png",
	}; !slices.Equal(got, want) {
		t.Errorf("tree = %v, want %v", got, want)
	}
}

func TestImportPptxToQslideLeavesNothingBehindWhenALaterSlideFails(t *testing.T) {
	t.Parallel()
	f := newImportFixture(t)
	seedPptx(t, f.root, "Talk.pptx")
	// Slide 2 inflates past the XML cap, after slide 1's picture is stored.
	full := filepath.Join(f.root, "Talk.pptx")
	body, err := os.ReadFile(full)
	if err != nil {
		t.Fatal(err)
	}
	zr, err := zip.NewReader(bytes.NewReader(body), int64(len(body)))
	if err != nil {
		t.Fatal(err)
	}
	var out bytes.Buffer
	zw := zip.NewWriter(&out)
	for _, part := range zr.File {
		if part.Name == "ppt/slides/slide2.xml" {
			w, _ := zw.Create(part.Name)
			_, _ = io.WriteString(w, "<p:sld>")
			for range pptxutil.MaxXMLPartBytes>>20 + 1 {
				_, _ = w.Write(bytes.Repeat([]byte(" "), 1<<20))
			}
			continue
		}
		if err := zw.Copy(part); err != nil {
			t.Fatal(err)
		}
	}
	_ = zw.Close()
	writeTestFile(t, f.root, "Talk.pptx", out.Bytes())

	params := f.params
	params.FilePath = "Talk.pptx"
	_, err = files.ImportPptxToQslide(params)
	var unsupported *files.UnsupportedError
	if !errors.As(err, &unsupported) {
		t.Fatalf("import = %v, want an UnsupportedError", err)
	}
	if got := f.tree(t); !slices.Equal(got, []string{"Talk.pptx"}) {
		t.Errorf("tree after a failed import = %v", got)
	}
}

func TestImportPptxToQslideRejectsOtherFiles(t *testing.T) {
	t.Parallel()
	f := newImportFixture(t)
	writeTestFile(t, f.root, "notes.txt", []byte("hello"))
	writeTestFile(t, f.root, "Broken.pptx", []byte("not a zip"))
	for _, p := range []string{"notes.txt", "Broken.pptx"} {
		params := f.params
		params.FilePath = p
		_, err := files.ImportPptxToQslide(params)
		var unsupported *files.UnsupportedError
		if !errors.As(err, &unsupported) {
			t.Errorf("%s: %v, want an UnsupportedError", p, err)
		}
	}
	params := f.params
	params.FilePath = "Missing.pptx"
	if _, err := files.ImportPptxToQslide(params); err == nil {
		t.Error("a missing file imported")
	}
	params.FilePath = "notes.txt"
	params.RootDir = "../outside"
	if _, err := files.ImportPptxToQslide(params); err == nil {
		t.Error("an import climbed out of the files root")
	}
	if got := f.tree(t); !slices.Equal(got, []string{"Broken.pptx", "notes.txt"}) {
		t.Errorf("tree = %v", got)
	}
}

func TestIsPptxPath(t *testing.T) {
	t.Parallel()
	for p, want := range map[string]bool{
		"a.pptx": true, "b.PPTX": true, "c.pptm": true, "d.ppsx": true, "e.ppt": false, "f.qslide": false,
	} {
		if got := files.IsPptxPath(p); got != want {
			t.Errorf("IsPptxPath(%q) = %v", p, got)
		}
	}
}

// withEmbeddedFont rewrites the .pptx at rel under root to embed font, the
// regular style of typeface Lato, as ppt/fonts/font1.fntdata.
func withEmbeddedFont(t *testing.T, root, rel string, font []byte) {
	t.Helper()
	full := filepath.Join(root, filepath.FromSlash(rel))
	body, err := os.ReadFile(full)
	if err != nil {
		t.Fatal(err)
	}
	zr, err := zip.NewReader(bytes.NewReader(body), int64(len(body)))
	if err != nil {
		t.Fatal(err)
	}
	var out bytes.Buffer
	zw := zip.NewWriter(&out)
	write := func(name string, data []byte) {
		w, err := zw.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write(data); err != nil {
			t.Fatal(err)
		}
	}
	for _, zf := range zr.File {
		rc, err := zf.Open()
		if err != nil {
			t.Fatal(err)
		}
		data, err := io.ReadAll(rc)
		rc.Close()
		if err != nil {
			t.Fatal(err)
		}
		switch zf.Name {
		case "ppt/presentation.xml":
			data = []byte(strings.Replace(string(data), "</p:presentation>",
				`<p:embeddedFontLst><p:embeddedFont><p:font typeface="Lato"/><p:regular r:id="rIdFont1"/>`+
					`</p:embeddedFont></p:embeddedFontLst></p:presentation>`, 1))
		case "ppt/_rels/presentation.xml.rels":
			data = []byte(strings.Replace(string(data), "</Relationships>",
				`<Relationship Id="rIdFont1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/font" `+
					`Target="fonts/font1.fntdata"/></Relationships>`, 1))
		}
		write(zf.Name, data)
	}
	write("ppt/fonts/font1.fntdata", font)
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	writeTestFile(t, root, rel, out.Bytes())
}

func minimalInstallableTTF() []byte {
	tables := []struct {
		tag  string
		size int
	}{
		{"OS/2", 96},
		{"cmap", 16},
		{"glyf", 16},
		{"head", 54},
		{"hhea", 36},
		{"loca", 8},
		{"maxp", 32},
	}
	// 7 tables: searchRange=64, entrySelector=2, rangeShift=48.
	out := []byte{0, 1, 0, 0, 0, 7, 0, 64, 0, 2, 0, 48}
	offset := uint32(12 + len(tables)*16)
	for _, tbl := range tables {
		out = append(out, tbl.tag...)
		out = append(out, 0, 0, 0, 0,
			byte(offset>>24), byte(offset>>16), byte(offset>>8), byte(offset),
			byte(tbl.size>>24), byte(tbl.size>>16), byte(tbl.size>>8), byte(tbl.size))
		offset += uint32((tbl.size + 3) &^ 3)
	}
	for _, tbl := range tables {
		padded := (tbl.size + 3) &^ 3
		out = append(out, make([]byte, padded)...)
	}
	return out
}

func TestImportPptxToQslideStoresAnInstallableEmbeddedFontBesideItsPictures(t *testing.T) {
	t.Parallel()
	f := newImportFixture(t)
	seedPptx(t, f.root, "decks/Talk.pptx")
	font := minimalInstallableTTF()
	withEmbeddedFont(t, f.root, "decks/Talk.pptx", font)

	params := f.params
	params.FilePath = "decks/Talk.pptx"
	params.RootDir = "decks"
	result, err := files.ImportPptxToQslide(params)
	if err != nil {
		t.Fatalf("import: %v", err)
	}
	if len(result.Warnings) != 0 || result.Fonts != 1 ||
		!slices.Contains(result.Media, "decks/Talk_media/Lato-Regular.ttf") {
		t.Errorf("result = %+v", result)
	}
	stored, err := os.ReadFile(filepath.Join(f.root, "decks", "Talk_media", "Lato-Regular.ttf"))
	if err != nil || !bytes.Equal(stored, font) {
		t.Errorf("stored font = %d bytes, err %v; want the %d embedded", len(stored), err, len(font))
	}
	raw, err := os.ReadFile(filepath.Join(f.root, "decks", "Talk.qslide"))
	if err != nil {
		t.Fatal(err)
	}
	var doc struct {
		Fonts []map[string]any `json:"fonts"`
	}
	if err := json.Unmarshal(raw, &doc); err != nil {
		t.Fatal(err)
	}
	want := []map[string]any{{"family": "Lato", "source": "decks/Talk_media/Lato-Regular.ttf"}}
	if !reflect.DeepEqual(doc.Fonts, want) {
		t.Errorf("fonts = %v, want %v", doc.Fonts, want)
	}
}
