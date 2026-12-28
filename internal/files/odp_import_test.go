package files_test

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"image"
	"image/png"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/odputil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// seedOdp writes a two-slide .odp at rel under root whose slides both show
// Pictures/image1.png and whose second slide carries speaker notes "Thanks".
func seedOdp(t *testing.T, root, rel string) {
	t.Helper()
	var pic bytes.Buffer
	if err := png.Encode(&pic, image.NewGray(image.Rect(0, 0, 2, 2))); err != nil {
		t.Fatal(err)
	}
	frame := `<draw:frame svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="4cm">` +
		`<draw:image xlink:href="Pictures/image1.png"/></draw:frame>`
	notes := `<presentation:notes><draw:frame presentation:class="notes" svg:width="5cm" svg:height="5cm">` +
		`<draw:text-box><text:p>Thanks</text:p></draw:text-box></draw:frame></presentation:notes>`
	pages := `<draw:page draw:name="p1" draw:master-page-name="Default">` + frame + `</draw:page>` +
		`<draw:page draw:name="p2" draw:master-page-name="Default">` + frame + notes + `</draw:page>`
	writeTestFile(t, root, rel, buildOdpBytes(t, pages, "", map[string][]byte{
		"Pictures/image1.png": pic.Bytes(),
	}))
}

func odpParams(f importFixture, filePath, rootDir string) files.ImportOdpParams {
	return files.ImportOdpParams{
		Ctx:      f.params.Ctx,
		Registry: f.params.Registry,
		EventBus: f.params.EventBus,
		FilePath: filePath,
		RootDir:  rootDir,
		Serial:   f.params.Serial,
	}
}

func TestImportOdpToQslideWritesThePresentationAndItsPictures(t *testing.T) {
	t.Parallel()
	f := newImportFixture(t)
	seedOdp(t, f.root, "decks/Talk.odp")
	events, unsubscribe := f.bus.Subscribe("test")
	defer unsubscribe()

	params := odpParams(f, "decks/Talk.odp", "decks")
	result, err := files.ImportOdpToQslide(params)
	if err != nil {
		t.Fatalf("import: %v", err)
	}
	if result.Path != "decks/Talk.qslide" || result.MediaDir != "decks/Talk_media" || !result.MediaDirCreated ||
		result.Slides != 2 || result.Pictures != 1 || len(result.Warnings) != 0 {
		t.Errorf("result = %+v", result)
	}
	if got, want := f.tree(t), []string{
		"decks", "decks/Talk.odp", "decks/Talk.qslide", "decks/Talk_media",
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

	// Extracted pictures stay out of Photos even if the .qslide is deleted.
	fsys, err := files.FilesVFS(params.Registry, "")
	if err != nil {
		t.Fatal(err)
	}
	if err := fsys.Delete(params.Ctx, result.Path, vfs.DeleteOptions{}); err != nil {
		t.Fatal(err)
	}
	loaded, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.System})
	if err != nil {
		t.Fatal(err)
	}
	listed, err := photos.ListPhotos(photos.ListPhotosParams{
		Ctx: params.Ctx, Registry: params.Registry, Access: loaded.Access, Limit: 50,
	})
	if err != nil {
		t.Fatal(err)
	}
	if listed.Total != 0 {
		t.Fatalf("after presentation delete: photos = %+v, want none", listed.Photos)
	}
}

func TestImportOdpToQslideKeepsBoth(t *testing.T) {
	t.Parallel()
	f := newImportFixture(t)
	seedOdp(t, f.root, "Talk.odp")
	params := odpParams(f, "Talk.odp", "")
	if _, err := files.ImportOdpToQslide(params); err != nil {
		t.Fatal(err)
	}
	result, err := files.ImportOdpToQslide(params)
	if err != nil {
		t.Fatal(err)
	}
	if result.Path != "Talk_(1).qslide" || result.MediaDirCreated ||
		!slices.Equal(result.Media, []string{"Talk_media/image1_(1).png"}) {
		t.Errorf("second import = %+v", result)
	}
}

func TestImportOdpToQslideLeavesNothingBehindWhenALaterSlideFails(t *testing.T) {
	t.Parallel()
	f := newImportFixture(t)
	var pic bytes.Buffer
	if err := png.Encode(&pic, image.NewGray(image.Rect(0, 0, 2, 2))); err != nil {
		t.Fatal(err)
	}
	// Slide 1 stores its picture, then slide 2 nests groups past MaxGroupDepth.
	deep := strings.Repeat(`<draw:g>`, odputil.MaxGroupDepth+2) +
		`<draw:rect svg:width="1cm" svg:height="1cm"/>` +
		strings.Repeat(`</draw:g>`, odputil.MaxGroupDepth+2)
	pages := `<draw:page draw:name="p1" draw:master-page-name="Default">` +
		`<draw:frame svg:width="4cm" svg:height="4cm"><draw:image xlink:href="Pictures/image1.png"/></draw:frame>` +
		`</draw:page><draw:page draw:name="p2" draw:master-page-name="Default">` + deep + `</draw:page>`
	writeTestFile(t, f.root, "Talk.odp", buildOdpBytes(t, pages, "", map[string][]byte{
		"Pictures/image1.png": pic.Bytes(),
	}))

	_, err := files.ImportOdpToQslide(odpParams(f, "Talk.odp", ""))
	var unsupported *files.UnsupportedError
	if !errors.As(err, &unsupported) {
		t.Fatalf("import = %v, want an UnsupportedError", err)
	}
	if got := f.tree(t); !slices.Equal(got, []string{"Talk.odp"}) {
		t.Errorf("tree after a failed import = %v", got)
	}
}

func TestImportOdpToQslideRejectsEncryptedAndOtherFiles(t *testing.T) {
	t.Parallel()
	f := newImportFixture(t)
	writeTestFile(t, f.root, "notes.txt", []byte("hello"))
	writeTestFile(t, f.root, "Broken.odp", []byte("not a zip"))
	writeTestFile(t, f.root, "Encrypted.odp", buildOdpBytes(
		t,
		`<draw:page draw:name="p1" draw:master-page-name="Default"/>`,
		`<manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"><manifest:encryption-data/></manifest:file-entry>`,
		nil,
	))

	for _, p := range []string{"notes.txt", "Broken.odp", "Encrypted.odp"} {
		_, err := files.ImportOdpToQslide(odpParams(f, p, ""))
		var unsupported *files.UnsupportedError
		if !errors.As(err, &unsupported) {
			t.Errorf("%s: %v, want an UnsupportedError", p, err)
		}
		if p == "Encrypted.odp" && !errors.Is(err, odputil.ErrEncrypted) {
			t.Errorf("Encrypted.odp: %v, want errors.Is(_, odputil.ErrEncrypted)", err)
		}
	}
	if _, err := files.ImportOdpToQslide(odpParams(f, "Missing.odp", "")); err == nil {
		t.Error("a missing file imported")
	}
	p := odpParams(f, "Broken.odp", "../outside")
	if _, err := files.ImportOdpToQslide(p); err == nil {
		t.Error("an import climbed out of the files root")
	}
	if got := f.tree(t); !slices.Equal(got, []string{"Broken.odp", "Encrypted.odp", "notes.txt"}) {
		t.Errorf("tree = %v", got)
	}
}

func TestImportOdpToQslideStopsWhenCanceled(t *testing.T) {
	t.Parallel()
	f := newImportFixture(t)
	seedOdp(t, f.root, "Talk.odp")
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	params := odpParams(f, "Talk.odp", "")
	params.Ctx = ctx
	if _, err := files.ImportOdpToQslide(params); err == nil {
		t.Error("a canceled import succeeded")
	}
}

func TestIsOdpPath(t *testing.T) {
	t.Parallel()
	for p, want := range map[string]bool{
		"a.odp": true, "b.ODP": true, "c.otp": false, "d.pptx": false, "e.qslide": false,
	} {
		if got := files.IsOdpPath(p); got != want {
			t.Errorf("IsOdpPath(%q) = %v, want %v", p, got, want)
		}
	}
}
