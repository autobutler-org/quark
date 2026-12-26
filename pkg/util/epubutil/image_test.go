package epubutil_test

// cspell:ignore epubutil oebps moby

import (
	"bytes"
	"errors"
	"io"
	"os"
	"reflect"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/epubutil"
)

// imagesOPF lists, beside epub3OPF's JPEG cover, an SVG (which can carry
// script), a stylesheet, a PNG the package does not hold, a PNG that climbs
// out of the package, and a WebP named in upper case.
var imagesOPF = strings.Replace(epub3OPF, `</manifest>`, `<item id="svg" href="images/map.svg" media-type="image/svg+xml"/>
<item id="css" href="style.css" media-type="text/css"/>
<item id="gone" href="images/gone.png" media-type="image/png"/>
<item id="out" href="../../x.png" media-type="image/png"/>
<item id="web" href="images/plate.webp" media-type="IMAGE/WEBP"/>
</manifest>`, 1)

func imagesEPUB(t testing.TB, extra ...string) []byte {
	return buildEPUB(t, append([]string{"META-INF/container.xml", containerXML, "OEBPS/content.opf", imagesOPF,
		"OEBPS/text/ch1.xhtml", "<html/>", "OEBPS/images/cover art.jpg", "JPEG!", "OEBPS/images/map.svg", "<svg><script/></svg>",
		"OEBPS/style.css", "p{}", "OEBPS/images/plate.webp", "WEBP!"}, extra...)...)
}

func TestImagesAreTheManifestsRasterPictures(t *testing.T) {
	t.Parallel()
	b := mustOpen(t, imagesEPUB(t))
	want := []epubutil.Image{
		{Part: "OEBPS/images/cover art.jpg", MediaType: "image/jpeg", Size: 5},
		{Part: "OEBPS/images/plate.webp", MediaType: "image/webp", Size: 5},
	}
	if !reflect.DeepEqual(b.Images, want) {
		t.Errorf("images %+v, want %+v", b.Images, want)
	}
}

func readImage(t *testing.T, data []byte, book *epubutil.Book, part string) (epubutil.ImageResult, string, error) {
	t.Helper()
	res, err := epubutil.OpenImage(epubutil.ImageParams{Source: bytes.NewReader(data), Size: int64(len(data)), Book: book, Part: part})
	if err != nil {
		return res, "", err
	}
	defer res.Reader.Close()
	got, err := io.ReadAll(res.Reader)
	return res, string(got), err
}

func TestOpenImage(t *testing.T) {
	t.Parallel()
	data := imagesEPUB(t)
	b := mustOpen(t, data)
	res, got, err := readImage(t, data, b, "oebps/IMAGES/cover art.jpg")
	if err != nil || got != "JPEG!" || res.Image.MediaType != "image/jpeg" {
		t.Fatalf("cover = %q %+v %v", got, res.Image, err)
	}
	for _, part := range []string{"OEBPS/images/map.svg", "OEBPS/style.css", "OEBPS/content.opf", "OEBPS/images/gone.png", "x.png", ""} {
		if _, _, err := readImage(t, data, b, part); !errors.Is(err, epubutil.ErrNoImage) {
			t.Errorf("%q: err %v, want ErrNoImage", part, err)
		}
	}
}

func TestOpenImageRefusesAProtectedBook(t *testing.T) {
	t.Parallel()
	data := imagesEPUB(t, "META-INF/rights.xml", "<rights/>")
	b := mustOpen(t, data)
	if _, _, err := readImage(t, data, b, "OEBPS/images/cover art.jpg"); !errors.Is(err, epubutil.ErrProtected) {
		t.Errorf("err %v, want ErrProtected", err)
	}
}

func TestMobyDickCoverIsAnImage(t *testing.T) {
	t.Parallel()
	data, err := os.ReadFile("../../../datalinks/example/data/files/books/moby-dick.epub")
	if err != nil {
		t.Fatal(err)
	}
	b := mustOpen(t, data)
	img, ok := b.Image(b.Cover)
	if !ok || img.MediaType != "image/png" || img.Size != 70103 {
		t.Fatalf("cover image %+v %v; images %+v", img, ok, b.Images)
	}
	_, got, err := readImage(t, data, b, b.Cover)
	if err != nil || len(got) != 70103 || !strings.HasPrefix(got, "\x89PNG") {
		t.Errorf("cover read %d bytes: %v", len(got), err)
	}
}
