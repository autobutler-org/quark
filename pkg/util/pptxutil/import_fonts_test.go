package pptxutil_test

// cspell:words fntdata sfnt sfont glyf subsetting Lato Montserrat Familjen Grotesk mtxutil

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"os"
	"reflect"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/mtxutil"
	"github.com/autobutler-org/quark/pkg/util/pptxutil"
)

// sfntFont is a minimal TrueType font: a table directory with one OS/2 table
// whose fsType is fsType, then some glyph bytes so the font has a body to
// stream.
func sfntFont(fsType uint16) []byte {
	var b bytes.Buffer
	b.Write([]byte{0, 1, 0, 0}) // sfnt version 1.0
	_ = binary.Write(&b, binary.BigEndian, [4]uint16{1, 16, 0, 0})
	b.WriteString("OS/2")
	_ = binary.Write(&b, binary.BigEndian, [3]uint32{0, 28, 96})
	os2 := make([]byte, 96)
	binary.BigEndian.PutUint16(os2[8:], fsType)
	b.Write(os2)
	b.Write(bytes.Repeat([]byte("glyf"), 64))
	return b.Bytes()
}

// eotFont wraps font in an Embedded OpenType 2.2 header, as PowerPoint writes
// one, with fsType in the header and flags set; an XOR-encrypted one carries
// its font data encrypted.
func eotFont(font []byte, fsType uint16, flags uint32) []byte {
	header := make([]byte, 82)
	binary.LittleEndian.PutUint32(header[0:], uint32(len(header)+len(font)))
	binary.LittleEndian.PutUint32(header[4:], uint32(len(font)))
	binary.LittleEndian.PutUint32(header[8:], 0x00020002)
	binary.LittleEndian.PutUint32(header[12:], flags)
	binary.LittleEndian.PutUint16(header[32:], fsType)
	binary.LittleEndian.PutUint16(header[34:], 0x504C)
	data := bytes.Clone(font)
	if flags&0x10000000 != 0 {
		for i := range data {
			data[i] ^= 0x50
		}
	}
	return append(header, data...)
}

// withFonts embeds each typeface's regular style, the font part's bytes, in
// the deck: an embeddedFontLst entry, a presentation relationship and the
// part in ppt/fonts.
func withFonts(b pptxBuilder, fonts ...[2]string) {
	var list, rels strings.Builder
	list.WriteString(`<p:embeddedFontLst>`)
	for i, f := range fonts {
		id := fmt.Sprintf("rId%d", 100+i)
		part := fmt.Sprintf("fonts/font%d.fntdata", i+1)
		fmt.Fprintf(&list, `<p:embeddedFont><p:font typeface="%s"/><p:regular r:id="%s"/></p:embeddedFont>`, f[0], id)
		fmt.Fprintf(&rels, `<Relationship Id="%s" Type="%sfont" Target="%s"/>`, id, relNS, part)
		b["ppt/"+part] = f[1]
	}
	list.WriteString(`</p:embeddedFontLst>`)
	b["ppt/presentation.xml"] = strings.Replace(b["ppt/presentation.xml"], `</p:presentation>`,
		list.String()+`</p:presentation>`, 1)
	b["ppt/_rels/presentation.xml.rels"] = strings.Replace(b["ppt/_rels/presentation.xml.rels"], `</Relationships>`,
		rels.String()+`</Relationships>`, 1)
}

func TestImportStoresAnEmbeddedFontItsLicenseAllows(t *testing.T) {
	font := sfntFont(0x0008) // editable
	b := deck(``)
	withFonts(b, [2]string{"Lato", string(font)})
	store := &mediaStore{}
	doc, result := importPptx(t, b.zip(t), store)
	if len(result.Warnings) != 0 {
		t.Errorf("warnings = %v, want none", result.Warnings)
	}
	if result.Fonts != 1 {
		t.Errorf("Fonts = %d, want 1", result.Fonts)
	}
	want := []any{map[string]any{"family": "Lato", "source": "pics/Lato-Regular.ttf"}}
	if got := doc["fonts"]; !reflect.DeepEqual(got, want) {
		t.Errorf("fonts = %s, want %s", asJSON(got), asJSON(want))
	}
	if got := store.files["pics/Lato-Regular.ttf"]; !bytes.Equal(got, font) {
		t.Errorf("stored font differs from the embedded one: %d bytes, want %d", len(got), len(font))
	}
}

func TestImportLeavesOutARestrictedEmbeddedFont(t *testing.T) {
	b := deck(``)
	withFonts(b, [2]string{"Montserrat", string(sfntFont(0x0002))})
	store := &mediaStore{}
	doc, result := importPptx(t, b.zip(t), store)
	want := []pptxutil.ImportWarning{{Message: "Embedded fonts (Montserrat) were not carried over because their " +
		"licenses do not allow it, so text may look different."}}
	if !reflect.DeepEqual(result.Warnings, want) {
		t.Errorf("warnings = %v, want %v", result.Warnings, want)
	}
	if _, ok := doc["fonts"]; ok || len(store.files) != 0 {
		t.Errorf("a restricted font was stored: fonts = %s, files = %d", asJSON(doc["fonts"]), len(store.files))
	}
}

func TestImportReadsEmbeddingPermissions(t *testing.T) {
	for _, tc := range []struct {
		name   string
		fsType uint16
		stored bool
	}{
		{"installable", 0x0000, true},
		{"editable", 0x0008, true},
		{"restricted and editable takes the less restrictive", 0x000A, true},
		{"no subsetting is fine", 0x0100, true},
		{"restricted", 0x0002, false},
		{"preview and print only", 0x0004, false},
		{"reserved", 0x0001, false},
		{"bitmap only", 0x0200, false},
	} {
		b := deck(``)
		withFonts(b, [2]string{"Lato", string(sfntFont(tc.fsType))})
		doc, _ := importPptx(t, b.zip(t), &mediaStore{})
		if _, stored := doc["fonts"]; stored != tc.stored {
			t.Errorf("%s (fsType %#04x): stored = %v, want %v", tc.name, tc.fsType, stored, tc.stored)
		}
	}
}

func TestImportUnwrapsAnEmbeddedOpenTypeFont(t *testing.T) {
	font := sfntFont(0)
	for _, tc := range []struct {
		name  string
		flags uint32
	}{
		{"plain", 0},
		{"XOR-encrypted", 0x10000000},
	} {
		b := deck(``)
		withFonts(b, [2]string{"Lato", string(eotFont(font, 0, tc.flags))})
		store := &mediaStore{}
		_, result := importPptx(t, b.zip(t), store)
		if len(result.Warnings) != 0 || result.Fonts != 1 {
			t.Errorf("%s: fonts = %d, warnings = %v", tc.name, result.Fonts, result.Warnings)
		}
		if got := store.files["pics/Lato-Regular.ttf"]; !bytes.Equal(got, font) {
			t.Errorf("%s: stored font is not the wrapped one", tc.name)
		}
	}
}

// compressedFontPart is a font part from a deck Google Slides exported: Roboto
// in an Embedded OpenType header, compressed with MicroType Express (flags
// 0x4), as PowerPoint and Google Slides embed every font.
func compressedFontPart(t *testing.T) []byte {
	t.Helper()
	part, err := os.ReadFile("../mtxutil/testdata/Roboto-Regular.fntdata")
	if err != nil {
		t.Fatal(err)
	}
	return part
}

func TestImportDecompressesAnEmbeddedFont(t *testing.T) {
	part := compressedFontPart(t)
	header := binary.LittleEndian.Uint32(part[0:4]) - binary.LittleEndian.Uint32(part[4:8])
	want, err := mtxutil.Decode(part[header:], pptxutil.MaxFontBytes)
	if err != nil {
		t.Fatal(err)
	}
	mtx := bytes.Clone(part[header:])
	for _, tc := range []struct {
		name string
		part []byte
	}{
		{"compressed", part},
		{"compressed and XOR-encrypted", eotFont(mtx, 0, 0x10000004)},
	} {
		b := deck(``)
		withFonts(b, [2]string{"Roboto", string(tc.part)})
		store := &mediaStore{}
		doc, result := importPptx(t, b.zip(t), store)
		if len(result.Warnings) != 0 || result.Fonts != 1 {
			t.Errorf("%s: fonts = %d, warnings = %v", tc.name, result.Fonts, result.Warnings)
		}
		wantFonts := []any{map[string]any{"family": "Roboto", "source": "pics/Roboto-Regular.ttf"}}
		if got := doc["fonts"]; !reflect.DeepEqual(got, wantFonts) {
			t.Errorf("%s: fonts = %s, want %s", tc.name, asJSON(got), asJSON(wantFonts))
		}
		if got := store.files["pics/Roboto-Regular.ttf"]; !bytes.Equal(got, want) {
			t.Errorf("%s: stored font is not the decompressed one: %d bytes, want %d", tc.name, len(got), len(want))
		}
	}
}

// A compressed font still answers to its license, and one that does not
// decompress is named like any other font that could not be read.
func TestImportLeavesOutACompressedFontItCannotUse(t *testing.T) {
	part := compressedFontPart(t)
	restricted := bytes.Clone(part)
	binary.LittleEndian.PutUint16(restricted[32:], 0x0002)
	header := binary.LittleEndian.Uint32(part[0:4]) - binary.LittleEndian.Uint32(part[4:8])
	truncated := bytes.Clone(part[:len(part)/2])
	binary.LittleEndian.PutUint32(truncated[0:], uint32(len(truncated)))
	binary.LittleEndian.PutUint32(truncated[4:], uint32(len(truncated))-header)
	b := deck(``)
	withFonts(b,
		[2]string{"Familjen Grotesk", string(eotFont(sfntFont(0), 0, 0x4))},
		[2]string{"Lato", string(sfntFont(0))},
		[2]string{"Roboto Light", string(restricted)},
		[2]string{"Montserrat", string(truncated)},
		[2]string{"Broken", "not a font at all"},
	)
	doc, result := importPptx(t, b.zip(t), &mediaStore{})
	want := []pptxutil.ImportWarning{
		{Message: "Embedded fonts (Familjen Grotesk, Montserrat and Broken) were not carried over, so text may look different."},
		{Message: "Embedded fonts (Roboto Light) were not carried over because their licenses do not allow it, so text may look different."},
	}
	if !reflect.DeepEqual(result.Warnings, want) {
		t.Errorf("warnings = %v, want %v", result.Warnings, want)
	}
	wantFonts := []any{map[string]any{"family": "Lato", "source": "pics/Lato-Regular.ttf"}}
	if got := doc["fonts"]; !reflect.DeepEqual(got, wantFonts) {
		t.Errorf("fonts = %s, want %s", asJSON(got), asJSON(wantFonts))
	}
}

func TestImportStoresEachStyleOfAnEmbeddedFont(t *testing.T) {
	b := deck(``)
	embedFonts(b, "Lato")
	rels := ""
	for i, style := range []string{"regular", "bold", "italic", "boldItalic"} {
		part := "fonts/Lato-" + style + ".fntdata"
		rels += fmt.Sprintf(`<Relationship Id="rId%d" Type="%sfont" Target="%s"/>`, 29+i, relNS, part)
		b["ppt/"+part] = string(sfntFont(0))
	}
	b["ppt/_rels/presentation.xml.rels"] = strings.Replace(b["ppt/_rels/presentation.xml.rels"], `</Relationships>`,
		rels+`</Relationships>`, 1)
	doc, result := importPptx(t, b.zip(t), &mediaStore{})
	if len(result.Warnings) != 0 {
		t.Errorf("warnings = %v, want none", result.Warnings)
	}
	want := []any{
		map[string]any{"family": "Lato", "source": "pics/Lato-Regular.ttf"},
		map[string]any{"family": "Lato", "bold": true, "source": "pics/Lato-Bold.ttf"},
		map[string]any{"family": "Lato", "italic": true, "source": "pics/Lato-Italic.ttf"},
		map[string]any{"family": "Lato", "bold": true, "italic": true, "source": "pics/Lato-BoldItalic.ttf"},
	}
	if got := doc["fonts"]; !reflect.DeepEqual(got, want) {
		t.Errorf("fonts = %s, want %s", asJSON(got), asJSON(want))
	}
}
