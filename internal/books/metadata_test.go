package books

// cspell:ignore rootfile rootfiles oebps metas moby idref itemref relators Brontë Tolkien epubutil

import (
	"archive/zip"
	"bytes"
	"context"
	"errors"
	"io"
	"os"
	"path"
	"reflect"
	"strings"
	"testing"
	"testing/iotest"

	"github.com/autobutler-org/quark/pkg/util/epubutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

const containerXML = `<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>`

// epub3OPF refines its creator and series the EPUB 3 way and names its
// cover with properties="cover-image".
const epub3OPF = `<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:title id="t">The Fellowship of the Ring</dc:title>
<meta refines="#t" property="file-as">Fellowship of the Ring, The</meta>
<dc:creator id="c1">J. R. R. Tolkien</dc:creator>
<meta refines="#c1" property="file-as">Tolkien, J. R. R.</meta>
<meta refines="#c1" property="role" scheme="marc:relators">aut</meta>
<dc:creator id="c2">Alan Lee</dc:creator>
<meta refines="#c2" property="role" scheme="marc:relators">ill</meta>
<dc:language>en-GB</dc:language>
<meta property="belongs-to-collection" id="s">The Lord of the Rings</meta>
<meta refines="#s" property="collection-type">series</meta>
<meta refines="#s" property="group-position">1</meta>
</metadata>
<manifest>
<item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
<item id="img" href="images/cover%20art.jpg" media-type="image/jpeg" properties="cover-image"/>
</manifest>
<spine><itemref idref="ch1"/></spine>
</package>`

// epub2OPF uses opf:file-as, Calibre's series metas, the EPUB 2 cover meta,
// and the legacy dc-metadata wrapper.
const epub2OPF = `<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" xmlns:opf="http://www.idpf.org/2007/opf" version="2.0">
<metadata><dc-metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:title>Moby
  Dick</dc:title>
<dc:creator opf:file-as="Melville, Herman" opf:role="aut">Herman Melville</dc:creator>
<dc:language>en</dc:language>
</dc-metadata>
<meta name="cover" content="cov"/>
<meta name="calibre:series" content="Sea Stories"/>
<meta name="calibre:series_index" content="2.5"/>
</metadata>
<manifest><item id="cov" href="../cover.png" media-type="image/png"/></manifest>
</package>`

// sidecarOPFDoc is a Calibre metadata.opf.
const sidecarOPFDoc = `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" unique-identifier="uuid_id" version="2.0">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">
<dc:title>Jane Eyre</dc:title>
<dc:creator opf:file-as="Brontë, Charlotte" opf:role="aut">Charlotte Brontë</dc:creator>
<dc:language>eng</dc:language>
<meta name="calibre:title_sort" content="Jane Eyre"/>
</metadata>
<guide><reference type="cover" title="Cover" href="cover.jpg"/></guide>
</package>`

// buildEPUB zips name/content pairs.
func buildEPUB(t testing.TB, parts ...string) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for i := 0; i+1 < len(parts); i += 2 {
		w, err := zw.Create(parts[i])
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write([]byte(parts[i+1])); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func epub3(t testing.TB) []byte {
	return buildEPUB(t, "mimetype", "application/epub+zip", "META-INF/container.xml", containerXML,
		"OEBPS/content.opf", epub3OPF, "OEBPS/images/cover art.jpg", "JPEG!")
}

// put writes files into a fresh namespace.
func put(t *testing.T, files map[string][]byte) vfs.VFS {
	t.Helper()
	fsys := vfstest.NewMemVFS("files")
	ctx := context.Background()
	for p, data := range files {
		if dir := path.Dir(p); dir != "." {
			if err := fsys.MkdirAll(ctx, dir); err != nil {
				t.Fatal(err)
			}
		}
		if err := fsys.Write(ctx, p, bytes.NewReader(data), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	return fsys
}

func read(t *testing.T, fsys vfs.VFS, p string) Metadata {
	t.Helper()
	m, err := ReadMetadata(context.Background(), fsys, p)
	if err != nil {
		t.Fatal(err)
	}
	return m
}

func TestReadMetadataEPUB3(t *testing.T) {
	t.Parallel()
	data := epub3(t)
	wantHash, err := PartialMD5(bytes.NewReader(data))
	if err != nil {
		t.Fatal(err)
	}
	fsys := put(t, map[string][]byte{"books/fellowship.epub": data})
	got := read(t, fsys, "books/fellowship.epub")
	want := Metadata{
		Title:        "The Fellowship of the Ring",
		SortTitle:    "Fellowship of the Ring, The",
		Authors:      []Author{{Name: "J. R. R. Tolkien", SortName: "Tolkien, J. R. R."}},
		Series:       "The Lord of the Rings",
		SeriesIndex:  1,
		Language:     "en-GB",
		Format:       FormatEPUB,
		Cover:        Cover{Kind: CoverPackage, Path: "OEBPS/images/cover art.jpg"},
		KOReaderHash: wantHash,
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got  %+v\nwant %+v", got, want)
	}
	cover, err := ReadCover(context.Background(), fsys, "books/fellowship.epub", got.Cover)
	if err != nil || string(cover) != "JPEG!" {
		t.Fatalf("cover %q, %v", cover, err)
	}
}

func TestReadMetadataEPUB2(t *testing.T) {
	t.Parallel()
	data := buildEPUB(t, "META-INF/container.xml", containerXML, "OEBPS/content.opf", epub2OPF, "cover.png", "PNG")
	wantHash, err := PartialMD5(bytes.NewReader(data))
	if err != nil {
		t.Fatal(err)
	}
	got := read(t, put(t, map[string][]byte{"moby.epub": data}), "moby.epub")
	want := Metadata{
		Title:        "Moby Dick",
		SortTitle:    "Moby Dick",
		Authors:      []Author{{Name: "Herman Melville", SortName: "Melville, Herman"}},
		Series:       "Sea Stories",
		SeriesIndex:  2.5,
		Language:     "en",
		Format:       FormatEPUB,
		Cover:        Cover{Kind: CoverPackage, Path: "cover.png"},
		KOReaderHash: wantHash,
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got  %+v\nwant %+v", got, want)
	}
}

// TestReadMetadataMobyDickFixture reads the repository's sample EPUB.
func TestReadMetadataMobyDickFixture(t *testing.T) {
	t.Parallel()
	data, err := os.ReadFile("../../datalinks/example/data/files/books/moby-dick.epub")
	if err != nil {
		t.Fatal("fixture missing:", err)
	}
	got := read(t, put(t, map[string][]byte{"moby-dick.epub": data}), "moby-dick.epub")
	if got.Title == "moby-dick" || len(got.Authors) == 0 || got.Authors[0].SortName != "Melville, Herman" {
		t.Fatalf("got %+v", got)
	}
}

// TestReadMetadataCalibreFolder takes the sidecar over the book, and the
// sidecar cover, in a folder that holds one book in two formats.
func TestReadMetadataCalibreFolder(t *testing.T) {
	t.Parallel()
	dir := "Calibre/Charlotte Bronte/Jane Eyre (12)/"
	fsys := put(t, map[string][]byte{
		dir + "Jane Eyre - Charlotte Bronte.epub": epub3(t),
		dir + "Jane Eyre - Charlotte Bronte.pdf":  infoPDF("<< /Title (Scan0001) >>"),
		dir + "metadata.opf":                      []byte(sidecarOPFDoc),
		dir + "cover.jpg":                         []byte("JFIF"),
	})
	for _, name := range []string{"Jane Eyre - Charlotte Bronte.epub", "Jane Eyre - Charlotte Bronte.pdf"} {
		got := read(t, fsys, dir+name)
		if got.Title != "Jane Eyre" || got.SortTitle != "Jane Eyre" || len(got.Authors) != 1 ||
			got.Authors[0] != (Author{Name: "Charlotte Brontë", SortName: "Brontë, Charlotte"}) || got.Language != "eng" {
			t.Fatalf("%s: got %+v", name, got)
		}
		if got.Cover != (Cover{Kind: CoverSidecar, Path: dir + "cover.jpg"}) {
			t.Fatalf("%s: cover %+v", name, got.Cover)
		}
		cover, err := ReadCover(context.Background(), fsys, dir+name, got.Cover)
		if err != nil || string(cover) != "JFIF" {
			t.Fatalf("%s: cover %q, %v", name, cover, err)
		}
	}
	// The PDF keeps its own page count under the sidecar's title.
	if got := read(t, fsys, dir+"Jane Eyre - Charlotte Bronte.pdf"); got.PageCount != 3 || got.Format != FormatPDF {
		t.Fatalf("got %+v", got)
	}
}

// TestReadMetadataSidecarIgnoredInASharedFolder passes over a metadata.opf
// in a folder of several books: it cannot say which one it describes.
func TestReadMetadataSidecarIgnoredInASharedFolder(t *testing.T) {
	t.Parallel()
	fsys := put(t, map[string][]byte{
		"Downloads/fellowship.epub": epub3(t),
		"Downloads/other.pdf":       infoPDF("<< /Title (Other) >>"),
		"Downloads/metadata.opf":    []byte(sidecarOPFDoc),
		"Downloads/cover.jpg":       []byte("JFIF"),
	})
	got := read(t, fsys, "Downloads/fellowship.epub")
	if got.Title != "The Fellowship of the Ring" || got.Cover.Kind != CoverPackage {
		t.Fatalf("got %+v", got)
	}
}

func TestReadMetadataPDF(t *testing.T) {
	t.Parallel()
	files := map[string][]byte{
		"a.pdf":         infoPDF("<< /Title (The Old Man and the Sea) /Author (Ernest Hemingway; Someone Else) >>"),
		"no-info.pdf":   buildPDF([]string{"<< /Pages 2 0 R >>", "<< /Count 2 >>"}, ""),
		"encrypted.pdf": buildPDF([]string{"<< /Pages 2 0 R >>", "<< /Count 2 >>", "<< /Title (x) >>"}, "/Info 3 0 R /Encrypt 3 0 R"),
		"truncated.pdf": infoPDF("<< /Title (Gone) >>")[:200],
	}
	fsys := put(t, files)
	wantAHash, err := PartialMD5(bytes.NewReader(files["a.pdf"]))
	if err != nil {
		t.Fatal(err)
	}
	got := read(t, fsys, "a.pdf")
	want := Metadata{
		Title:        "The Old Man and the Sea",
		SortTitle:    "Old Man and the Sea, The",
		Authors:      []Author{{Name: "Ernest Hemingway", SortName: "Hemingway, Ernest"}, {Name: "Someone Else", SortName: "Else, Someone"}},
		Format:       FormatPDF,
		PageCount:    3,
		KOReaderHash: wantAHash,
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got  %+v\nwant %+v", got, want)
	}
	if got := read(t, fsys, "no-info.pdf"); got.Title != "no-info" || got.PageCount != 2 {
		t.Fatalf("no info: got %+v", got)
	}
	for _, name := range []string{"encrypted", "truncated"} {
		wantHash, err := PartialMD5(bytes.NewReader(files[name+".pdf"]))
		if err != nil {
			t.Fatal(err)
		}
		if got := read(t, fsys, name+".pdf"); !reflect.DeepEqual(got, Metadata{Title: name, SortTitle: name, Format: FormatPDF, KOReaderHash: wantHash}) {
			t.Fatalf("%s: got %+v", name, got)
		}
	}
}

// TestReadMetadataFallsBackToTheFileName covers books whose content is not
// what their name says, or that are damaged.
func TestReadMetadataFallsBackToTheFileName(t *testing.T) {
	t.Parallel()
	entityBomb := `<?xml version="1.0"?><!DOCTYPE package [<!ENTITY a "aaaaaaaaaa"><!ENTITY b "&a;&a;&a;&a;&a;&a;&a;&a;">]>
<package><metadata><dc:title xmlns:dc="http://purl.org/dc/elements/1.1/">&b;</dc:title></metadata></package>`
	epub := epub3(t)
	fsys := put(t, map[string][]byte{
		"The Hobbit.epub":   []byte("%PDF-1.4 not a zip"),
		"A Tale.pdf":        epub,
		"Truncated.epub":    epub[:len(epub)-30],
		"Entities.epub":     buildEPUB(t, "META-INF/container.xml", containerXML, "OEBPS/content.opf", entityBomb),
		"No container.epub": buildEPUB(t, "OEBPS/content.opf", epub3OPF),
	})
	for name, want := range map[string][2]string{
		"The Hobbit.epub":   {"The Hobbit", "Hobbit, The"},
		"A Tale.pdf":        {"A Tale", "Tale, A"},
		"Truncated.epub":    {"Truncated", "Truncated"},
		"Entities.epub":     {"Entities", "Entities"},
		"No container.epub": {"No container", "No container"},
	} {
		got := read(t, fsys, name)
		if got.Title != want[0] || got.SortTitle != want[1] || got.Authors != nil || got.Cover.Kind != CoverNone {
			t.Errorf("%s: got %+v", name, got)
		}
	}
}

func TestReadMetadataErrors(t *testing.T) {
	t.Parallel()
	fsys := put(t, map[string][]byte{"notes.txt": []byte("hi")})
	if _, err := ReadMetadata(context.Background(), fsys, "notes.txt"); !errors.Is(err, ErrNotABook) {
		t.Fatalf("txt: %v", err)
	}
	if _, err := ReadMetadata(context.Background(), fsys, "missing.epub"); err == nil {
		t.Fatal("a missing book read without error")
	}
	if _, err := ReadCover(context.Background(), fsys, "x.epub", Cover{}); !errors.Is(err, ErrNoCover) {
		t.Fatalf("no cover: %v", err)
	}
}

func TestReadCoverTooLarge(t *testing.T) {
	t.Parallel()
	big := make([]byte, MaxCoverBytes+1)
	fsys := put(t, map[string][]byte{
		"b.epub":    buildEPUB(t, "cover.jpg", string(big)),
		"cover.jpg": big,
	})
	for _, c := range []Cover{{Kind: CoverPackage, Path: "cover.jpg"}, {Kind: CoverSidecar, Path: "cover.jpg"}} {
		if _, err := ReadCover(context.Background(), fsys, "b.epub", c); !errors.Is(err, ErrCoverTooLarge) {
			t.Fatalf("%s: %v", c.Kind, err)
		}
	}
}

func TestFieldsAreCapped(t *testing.T) {
	t.Parallel()
	long := string(bytes.Repeat([]byte("é"), maxFieldBytes))
	opf := `<package><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>` + long + `</dc:title><dc:language>` + long + `</dc:language></metadata></package>`
	got := read(t, put(t, map[string][]byte{"x.epub": buildEPUB(t, "META-INF/container.xml", containerXML, "OEBPS/content.opf", opf)}), "x.epub")
	if len(got.Title) > maxFieldBytes || len(got.Title) < maxFieldBytes-1 || len(got.Language) > epubutil.MaxLanguageBytes {
		t.Fatalf("title %d bytes, language %d bytes", len(got.Title), len(got.Language))
	}
}

func TestSortForms(t *testing.T) {
	t.Parallel()
	for in, want := range map[string]string{
		"The Hobbit": "Hobbit, The", "An Essay": "Essay, An", "a tale": "tale, a", "Theory": "Theory", "The": "The", "Anna": "Anna",
	} {
		if got := sortTitle(in); got != want {
			t.Errorf("sortTitle(%q) = %q, want %q", in, got, want)
		}
	}
	for in, want := range map[string]string{
		"Herman Melville": "Melville, Herman", "Plato": "Plato", "Melville, Herman": "Melville, Herman",
		"Martin Luther King Jr.": "King, Martin Luther, Jr.",
	} {
		if got := sortName(in); got != want {
			t.Errorf("sortName(%q) = %q, want %q", in, got, want)
		}
	}
}

// TestReadMetadataPublication reads the publisher, publication date,
// description and identifiers from an OPF.
func TestReadMetadataPublication(t *testing.T) {
	t.Parallel()
	opf := `<?xml version="1.0"?>
<package xmlns="http://www.idpf.org/2007/opf" xmlns:opf="http://www.idpf.org/2007/opf" version="2.0">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:title>Kindred</dc:title>
<dc:publisher>Doubleday</dc:publisher>
<dc:date opf:event="modification">2020-01-01</dc:date>
<dc:date>1979-06</dc:date>
<dc:description>&lt;p&gt;A time-travel novel.&lt;/p&gt;</dc:description>
<dc:identifier opf:scheme="ISBN">9780385137935</dc:identifier>
<dc:identifier>urn:uuid:1234</dc:identifier>
</metadata>
</package>`
	data := buildEPUB(t, "META-INF/container.xml", containerXML, "OEBPS/content.opf", opf)
	got := read(t, put(t, map[string][]byte{"kindred.epub": data}), "kindred.epub")
	if got.Publisher != "Doubleday" || got.Published != "1979-06" || got.Description != "A time-travel novel." ||
		!reflect.DeepEqual(got.Identifiers, []string{"isbn:9780385137935", "urn:uuid:1234"}) {
		t.Fatalf("got %+v", got)
	}

	// A description is capped at MaxDescriptionBytes, not maxFieldBytes.
	long := strings.Repeat("word ", 2000)
	data = buildEPUB(t, "META-INF/container.xml", containerXML, "OEBPS/content.opf",
		strings.Replace(opf, "&lt;p&gt;A time-travel novel.&lt;/p&gt;", long, 1))
	got = read(t, put(t, map[string][]byte{"kindred.epub": data}), "kindred.epub")
	if n := len(got.Description); n <= maxFieldBytes || n > epubutil.MaxDescriptionBytes {
		t.Fatalf("description is %d bytes", n)
	}
}

type stepRead struct {
	data string
	err  error
}

type scriptedReader struct {
	steps []stepRead
}

func (r *scriptedReader) Read(p []byte) (int, error) {
	if len(r.steps) == 0 {
		return 0, io.EOF
	}
	step := r.steps[0]
	r.steps = r.steps[1:]
	n := copy(p, step.data)
	return n, step.err
}

func TestReadBounded(t *testing.T) {
	t.Parallel()
	boom := errors.New("boom")

	t.Run("exact and under limit", func(t *testing.T) {
		payload := bytes.Repeat([]byte("a"), 1024)
		for _, tc := range []struct {
			name  string
			r     io.Reader
			limit int64
			want  []byte
		}{
			{"empty zero limit", bytes.NewReader(nil), 0, nil},
			{"empty positive limit", bytes.NewReader(nil), 10, nil},
			{"under limit", bytes.NewReader([]byte("hello")), 10, []byte("hello")},
			{"exact limit single read", bytes.NewReader(payload), int64(len(payload)), payload},
			{"exact limit one byte reads", iotest.OneByteReader(bytes.NewReader(payload)), int64(len(payload)), payload},
			{"zero-byte read before EOF", &scriptedReader{steps: []stepRead{
				{data: "ab"},
				{data: ""},
				{data: "cd"},
				{data: ""},
				{err: io.EOF},
			}}, 4, []byte("abcd")},
		} {
			t.Run(tc.name, func(t *testing.T) {
				got, overflow, err := readBounded(tc.r, tc.limit)
				if err != nil || overflow {
					t.Fatalf("got overflow=%v err=%v, want false nil", overflow, err)
				}
				if !bytes.Equal(got, tc.want) {
					t.Fatalf("got %d bytes, want %d bytes", len(got), len(tc.want))
				}
				if tc.limit > 0 && int64(cap(got)) > tc.limit {
					t.Fatalf("cap %d exceeded limit %d", cap(got), tc.limit)
				}
			})
		}
	})

	t.Run("overflow", func(t *testing.T) {
		payload := bytes.Repeat([]byte("b"), 1025)
		for _, tc := range []struct {
			name  string
			r     io.Reader
			limit int64
		}{
			{"negative limit", bytes.NewReader(nil), -1},
			{"zero limit non-empty", bytes.NewReader([]byte("x")), 0},
			{"one byte past limit", bytes.NewReader(payload), 1024},
			{"one byte past limit with EOF", &scriptedReader{steps: []stepRead{
				{data: "abcd"},
				{data: "e", err: io.EOF},
			}}, 4},
		} {
			t.Run(tc.name, func(t *testing.T) {
				got, overflow, err := readBounded(tc.r, tc.limit)
				if err != nil || !overflow {
					t.Fatalf("got overflow=%v err=%v, want true nil", overflow, err)
				}
				if tc.limit >= 0 && int64(cap(got)) > tc.limit {
					t.Fatalf("cap %d exceeded limit %d", cap(got), tc.limit)
				}
			})
		}
	})

	t.Run("read errors", func(t *testing.T) {
		for _, tc := range []struct {
			name  string
			r     io.Reader
			limit int64
		}{
			{"before limit", &scriptedReader{steps: []stepRead{{data: "ab", err: boom}}}, 4},
			{"at probe", &scriptedReader{steps: []stepRead{{data: "abcd"}, {err: boom}}}, 4},
			{"at probe with byte and error", &scriptedReader{steps: []stepRead{{data: "abcd"}, {data: "e", err: boom}}}, 4},
		} {
			t.Run(tc.name, func(t *testing.T) {
				_, overflow, err := readBounded(tc.r, tc.limit)
				if !errors.Is(err, boom) || overflow {
					t.Fatalf("got overflow=%v err=%v, want false %v", overflow, err, boom)
				}
			})
		}
	})
}
