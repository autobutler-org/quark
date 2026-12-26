package pptxutil

// cspell:ignore fntdata odttf obfuscatedFont sfnt sfont OTTO ttcf glyf loca hhea maxp cmap mtxutil Lato Montserrat Roboto

import (
	"archive/zip"
	"bytes"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math/bits"
	"os"
	"runtime"
	"strings"
	"testing"
)

type sfntTableSpec struct {
	tag  string
	body []byte
}

// buildTestSfnt builds a structurally valid sfnt font with the given magic
// and tables laid out sequentially without overlap.
func buildTestSfnt(magic uint32, tables []sfntTableSpec) []byte {
	n := uint16(len(tables))
	var entrySel, searchRange, rangeShift uint16
	if n > 0 {
		entrySel = uint16(bits.Len16(n) - 1)
		searchRange = uint16(1<<entrySel) * 16
		rangeShift = n*16 - searchRange
	}
	var b bytes.Buffer
	_ = binary.Write(&b, binary.BigEndian, magic)
	_ = binary.Write(&b, binary.BigEndian, [4]uint16{n, searchRange, entrySel, rangeShift})
	offset := uint32(12 + int(n)*16)
	for _, tbl := range tables {
		b.WriteString(tbl.tag)
		_ = binary.Write(&b, binary.BigEndian, [3]uint32{0, offset, uint32(len(tbl.body))})
		offset += uint32((len(tbl.body) + 3) &^ 3)
	}
	for _, tbl := range tables {
		b.Write(tbl.body)
		if rem := len(tbl.body) & 3; rem != 0 {
			b.Write(make([]byte, 4-rem))
		}
	}
	return b.Bytes()
}

func makeValidTTF(fsType uint16) []byte {
	os2 := make([]byte, 96)
	binary.BigEndian.PutUint16(os2[8:], fsType)
	return buildTestSfnt(sfntVersionTrue, []sfntTableSpec{
		{"OS/2", os2},
		{"cmap", make([]byte, 16)},
		{"glyf", bytes.Repeat([]byte("glyf"), 32)},
		{"head", make([]byte, 54)},
		{"hhea", make([]byte, 36)},
		{"loca", make([]byte, 8)},
		{"maxp", make([]byte, 32)},
	})
}

func makeValidOTF(fsType uint16, cffTag string) []byte {
	os2 := make([]byte, 96)
	binary.BigEndian.PutUint16(os2[8:], fsType)
	return buildTestSfnt(sfntVersionOTTO, []sfntTableSpec{
		{cffTag, bytes.Repeat([]byte("cff!"), 32)},
		{"OS/2", os2},
		{"cmap", make([]byte, 16)},
		{"head", make([]byte, 54)},
		{"hhea", make([]byte, 36)},
		{"maxp", make([]byte, 32)},
	})
}

// makeLateOS2TTF places a large glyf table ahead of OS/2 so OS/2 lies past
// maxFontHeadBytes (256 KiB), exercising the two-pass lookup.
func makeLateOS2TTF(fsType uint16) []byte {
	os2 := make([]byte, 96)
	binary.BigEndian.PutUint16(os2[8:], fsType)
	return buildTestSfnt(sfntVersionTrue, []sfntTableSpec{
		{"cmap", make([]byte, 16)},
		{"glyf", bytes.Repeat([]byte("ABCD"), (maxFontHeadBytes/4)+1024)},
		{"head", make([]byte, 54)},
		{"hhea", make([]byte, 36)},
		{"loca", make([]byte, 8)},
		{"maxp", make([]byte, 32)},
		{"OS/2", os2},
	})
}

// obfuscateODTTF applies ECMA-376 Part 2 §14.2.9 GUID-XOR obfuscation to font.
func obfuscateODTTF(t testing.TB, font []byte, guid string) []byte {
	t.Helper()
	key, ok := parseFontGUID(guid)
	if !ok {
		t.Fatalf("bad test GUID %q", guid)
	}
	out := bytes.Clone(font)
	for i := range min(len(out), 32) {
		out[i] ^= key[i&15]
	}
	return out
}

func wrapEOT(font []byte, fsType uint16, flags uint32) []byte {
	header := make([]byte, 82)
	binary.LittleEndian.PutUint32(header[0:], uint32(len(header)+len(font)))
	binary.LittleEndian.PutUint32(header[4:], uint32(len(font)))
	binary.LittleEndian.PutUint32(header[8:], eotVersion22)
	binary.LittleEndian.PutUint32(header[12:], flags)
	binary.LittleEndian.PutUint16(header[32:], fsType)
	binary.LittleEndian.PutUint16(header[34:], eotMagic)
	data := bytes.Clone(font)
	if flags&eotFlagXOREncrypt != 0 {
		for i := range data {
			data[i] ^= eotXORKey
		}
	}
	return append(header, data...)
}

func realRobotoTTF(t testing.TB) []byte {
	t.Helper()
	b, err := os.ReadFile("../mtxutil/testdata/Roboto-Regular-latin.ttf")
	if err != nil {
		t.Fatal(err)
	}
	return b
}

// patchSfntFsType returns a copy of a real sfnt font with OS/2 fsType set.
func patchSfntFsType(t testing.TB, font []byte, fsType uint16) []byte {
	t.Helper()
	out := bytes.Clone(font)
	n := int(binary.BigEndian.Uint16(out[4:6]))
	for i := range n {
		rec := out[12+16*i:]
		if string(rec[0:4]) == "OS/2" {
			off := binary.BigEndian.Uint32(rec[8:12])
			binary.BigEndian.PutUint16(out[off+os2FsTypeOffset:], fsType)
			return out
		}
	}
	t.Fatal("OS/2 table not found in fixture font")
	return nil
}

type fontPartSpec struct {
	typeface string
	part     string // relative to ppt/, e.g. "fonts/{GUID}.odttf"
	fontKey  string // optional fontKey attribute
	data     []byte
}

func buildFontDeckZip(t testing.TB, contentTypesXML string, parts ...fontPartSpec) []byte {
	t.Helper()
	const ns = `xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" ` +
		`xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" ` +
		`xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"`
	const relNS = `http://schemas.openxmlformats.org/officeDocument/2006/relationships/`

	var list, rels strings.Builder
	list.WriteString(`<p:embeddedFontLst>`)
	rels.WriteString(`<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">`)
	for i, p := range parts {
		id := fmt.Sprintf("rId%d", 100+i)
		keyAttr := ""
		if p.fontKey != "" {
			keyAttr = fmt.Sprintf(` fontKey="%s"`, p.fontKey)
		}
		fmt.Fprintf(&list, `<p:embeddedFont><p:font typeface="%s"/><p:regular r:id="%s"%s/></p:embeddedFont>`,
			p.typeface, id, keyAttr)
		fmt.Fprintf(&rels, `<Relationship Id="%s" Type="%sfont" Target="%s"/>`, id, relNS, p.part)
	}
	list.WriteString(`</p:embeddedFontLst>`)
	rels.WriteString(`</Relationships>`)

	entries := map[string][]byte{
		"_rels/.rels": []byte(`<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">` +
			`<Relationship Id="rId1" Type="` + relNS + `officeDocument" Target="ppt/presentation.xml"/></Relationships>`),
		"ppt/presentation.xml": []byte(`<p:presentation ` + ns + `><p:sldIdLst/>` +
			`<p:sldSz cx="12192000" cy="6858000"/>` + list.String() + `</p:presentation>`),
		"ppt/_rels/presentation.xml.rels": []byte(rels.String()),
	}
	if contentTypesXML != "" {
		entries["[Content_Types].xml"] = []byte(contentTypesXML)
	}
	for _, p := range parts {
		entries["ppt/"+p.part] = p.data
	}

	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for name, body := range entries {
		w, err := zw.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write(body); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func runFontImport(t testing.TB, body []byte) (map[string][]byte, ImportPptxResult, map[string]any, error) {
	t.Helper()
	stored := map[string][]byte{}
	var out bytes.Buffer
	res, err := ImportPptx(ImportPptxParams{
		Source: bytes.NewReader(body),
		Size:   int64(len(body)),
		Out:    &out,
		StoreFont: func(_, name string, r io.Reader) (string, error) {
			b, err := io.ReadAll(r)
			if err != nil {
				return "", err
			}
			ref := "fonts/" + name
			stored[ref] = b
			return ref, nil
		},
	})
	if err != nil {
		return stored, res, nil, err
	}
	var doc map[string]any
	if err := json.Unmarshal(out.Bytes(), &doc); err != nil {
		t.Fatalf("unmarshal .qslide: %v", err)
	}
	return stored, res, doc, nil
}

func TestParseFontGUID(t *testing.T) {
	t.Parallel()
	// ECMA-376 Part 2 §14.2.9 canonical example.
	key, ok := parseFontGUID("{001B70DC-AA60-4AD5-90EC-18A0948E1EAE}")
	if !ok {
		t.Fatal("canonical GUID rejected")
	}
	want := [16]byte{0xAE, 0x1E, 0x8E, 0x94, 0xA0, 0x18, 0xEC, 0x90, 0xD5, 0x4A, 0x60, 0xAA, 0xDC, 0x70, 0x1B, 0x00}
	if key != want {
		t.Errorf("key = %x, want %x", key, want)
	}
	for _, valid := range []string{
		"001B70DC-AA60-4AD5-90EC-18A0948E1EAE",
		"001b70dcaa604ad590ec18a0948e1eae",
		"{001b70dcaa604ad590ec18a0948e1eae}",
	} {
		got, ok := parseFontGUID(valid)
		if !ok || got != want {
			t.Errorf("parseFontGUID(%q) = (%x, %v), want (%x, true)", valid, got, ok, want)
		}
	}
	for _, bad := range []string{
		"",
		"font1",
		"{001B70DC-AA60-4AD5-90EC-18A0948E1EAE",
		"001B70DC-AA60-4AD5-90EC-18A0948E1EA",
		"001B70DC-AA60-4AD5-90EC-18A0948E1EAG",
		"001B70DCAA60-4AD5-90EC-18A0948E1EAE-",
	} {
		if _, ok := parseFontGUID(bad); ok {
			t.Errorf("parseFontGUID(%q) succeeded, want false", bad)
		}
	}
}

func TestImportDeobfuscatesODTTFEmbeddedFonts(t *testing.T) {
	t.Parallel()
	roboto := realRobotoTTF(t)
	otf := makeValidOTF(0x0008, "CFF ")
	const guid = "001B70DC-AA60-4AD5-90EC-18A0948E1EAE"

	t.Run("Content_Types Override with braced GUID .fntdata", func(t *testing.T) {
		ct := `<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">` +
			`<Override PartName="/ppt/fonts/{` + guid + `}.fntdata" ` +
			`ContentType="application/vnd.openxmlformats-officedocument.obfuscatedFont"/></Types>`
		body := buildFontDeckZip(t, ct, fontPartSpec{
			typeface: "Roboto",
			part:     "fonts/{" + guid + "}.fntdata",
			data:     obfuscateODTTF(t, roboto, guid),
		})
		stored, res, _, err := runFontImport(t, body)
		if err != nil {
			t.Fatal(err)
		}
		if res.Fonts != 1 || len(res.Warnings) != 0 {
			t.Fatalf("res = %+v, want 1 font and 0 warnings", res)
		}
		if !bytes.Equal(stored["fonts/Roboto-Regular.ttf"], roboto) {
			t.Errorf("deobfuscated Roboto does not match original fixture")
		}
	})

	t.Run("Content_Types Default for .odttf extension", func(t *testing.T) {
		ct := `<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">` +
			`<Default Extension="odttf" ContentType="application/vnd.openxmlformats-officedocument.obfuscatedFont"/></Types>`
		body := buildFontDeckZip(t, ct, fontPartSpec{
			typeface: "Lato",
			part:     "fonts/" + guid + ".odttf",
			data:     obfuscateODTTF(t, otf, guid),
		})
		stored, res, _, err := runFontImport(t, body)
		if err != nil {
			t.Fatal(err)
		}
		if res.Fonts != 1 || len(res.Warnings) != 0 {
			t.Fatalf("res = %+v", res)
		}
		if !bytes.Equal(stored["fonts/Lato-Regular.otf"], otf) {
			t.Errorf("deobfuscated OTF does not match original")
		}
	})

	t.Run(".odttf extension with 32-hex basename and no Content_Types", func(t *testing.T) {
		plainGUID := strings.ReplaceAll(guid, "-", "")
		body := buildFontDeckZip(t, "", fontPartSpec{
			typeface: "Roboto",
			part:     "fonts/" + plainGUID + ".odttf",
			data:     obfuscateODTTF(t, roboto, guid),
		})
		stored, res, _, err := runFontImport(t, body)
		if err != nil {
			t.Fatal(err)
		}
		if res.Fonts != 1 || len(res.Warnings) != 0 {
			t.Fatalf("res = %+v", res)
		}
		if !bytes.Equal(stored["fonts/Roboto-Regular.ttf"], roboto) {
			t.Errorf("deobfuscated Roboto does not match original")
		}
	})

	t.Run("fontKey attribute fallback", func(t *testing.T) {
		ct := `<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">` +
			`<Override PartName="/ppt/fonts/font1.fntdata" ` +
			`ContentType="application/vnd.openxmlformats-officedocument.obfuscatedFont"/></Types>`
		body := buildFontDeckZip(t, ct, fontPartSpec{
			typeface: "Roboto",
			part:     "fonts/font1.fntdata",
			fontKey:  "{" + guid + "}",
			data:     obfuscateODTTF(t, roboto, guid),
		})
		stored, res, _, err := runFontImport(t, body)
		if err != nil {
			t.Fatal(err)
		}
		if res.Fonts != 1 || len(res.Warnings) != 0 {
			t.Fatalf("res = %+v", res)
		}
		if !bytes.Equal(stored["fonts/Roboto-Regular.ttf"], roboto) {
			t.Errorf("deobfuscated Roboto via fontKey does not match original")
		}
	})

	t.Run("ODTTF wrong key or missing GUID is refused", func(t *testing.T) {
		ct := `<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">` +
			`<Override PartName="/ppt/fonts/font1.fntdata" ` +
			`ContentType="application/vnd.openxmlformats-officedocument.obfuscatedFont"/></Types>`
		body := buildFontDeckZip(t, ct,
			fontPartSpec{
				typeface: "WrongKey",
				part:     "fonts/11111111-2222-3333-4444-555555555555.odttf",
				data:     obfuscateODTTF(t, roboto, guid),
			},
			fontPartSpec{
				typeface: "NoKey",
				part:     "fonts/font1.fntdata",
				data:     obfuscateODTTF(t, roboto, guid),
			},
		)
		stored, res, _, err := runFontImport(t, body)
		if err != nil {
			t.Fatal(err)
		}
		if res.Fonts != 0 || len(stored) != 0 || len(res.Warnings) != 1 {
			t.Errorf("stored=%d res=%+v, want 0 fonts and 1 warning", len(stored), res)
		}
	})
}

func TestImportRefusesRestrictedRealFontAndForgedEOT(t *testing.T) {
	t.Parallel()
	roboto := realRobotoTTF(t)
	restricted := patchSfntFsType(t, roboto, 0x0002)
	ambiguous := patchSfntFsType(t, roboto, 0x000A)
	const guid = "A5714641-4E53-4210-9F5E-142031215928"

	body := buildFontDeckZip(t, "",
		fontPartSpec{typeface: "RestrictedRaw", part: "fonts/r1.fntdata", data: restricted},
		fontPartSpec{typeface: "RestrictedODTTF", part: "fonts/" + guid + ".odttf", data: obfuscateODTTF(t, restricted, guid)},
		fontPartSpec{typeface: "ForgedEOT", part: "fonts/r2.fntdata", data: wrapEOT(restricted, 0x0000, 0)},
		fontPartSpec{typeface: "RestrictedEOT", part: "fonts/r3.fntdata", data: wrapEOT(roboto, 0x0002, 0)},
		fontPartSpec{typeface: "Ambiguous", part: "fonts/r4.fntdata", data: ambiguous},
	)
	stored, res, _, err := runFontImport(t, body)
	if err != nil {
		t.Fatal(err)
	}
	if res.Fonts != 0 || len(stored) != 0 {
		t.Fatalf("restricted fonts were stored: count=%d files=%d", res.Fonts, len(stored))
	}
	if len(res.Warnings) != 1 || !strings.Contains(res.Warnings[0].Message, "don't allow copying") {
		t.Errorf("warnings = %+v, want one license warning", res.Warnings)
	}
	for _, name := range []string{"RestrictedRaw", "RestrictedODTTF", "ForgedEOT", "RestrictedEOT", "Ambiguous"} {
		if !strings.Contains(res.Warnings[0].Message, name) {
			t.Errorf("warning %q missing %q", res.Warnings[0].Message, name)
		}
	}
}

func TestParseSfntDirectoryRejectsCorruptFonts(t *testing.T) {
	t.Parallel()
	validTTF := makeValidTTF(0)
	validOTF := makeValidOTF(0, "CFF ")
	validOTF2 := makeValidOTF(0, "CFF2")
	for _, okFont := range [][]byte{validTTF, validOTF, validOTF2} {
		n := int(binary.BigEndian.Uint16(okFont[4:6]))
		head := okFont[:12+16*n]
		if _, _, err := parseSfntDirectory(head, MaxFontBytes); err != nil {
			t.Fatalf("valid font rejected: %v", err)
		}
	}

	makeCase := func(magic uint32, tables []sfntTableSpec) []byte {
		b := buildTestSfnt(magic, tables)
		n := int(binary.BigEndian.Uint16(b[4:6]))
		return b[:12+16*n]
	}

	baseTables := func(skip string) []sfntTableSpec {
		all := []sfntTableSpec{
			{"OS/2", make([]byte, 96)},
			{"cmap", make([]byte, 16)},
			{"glyf", make([]byte, 16)},
			{"head", make([]byte, 54)},
			{"hhea", make([]byte, 36)},
			{"loca", make([]byte, 8)},
			{"maxp", make([]byte, 32)},
		}
		var out []sfntTableSpec
		for _, tbl := range all {
			if tbl.tag != skip {
				out = append(out, tbl)
			}
		}
		return out
	}

	// Build a directory with 129 tables (> sfntMaxTables).
	tooMany := make([]sfntTableSpec, sfntMaxTables+1)
	for i := range tooMany {
		tooMany[i] = sfntTableSpec{fmt.Sprintf("T%03d", i), make([]byte, 4)}
	}
	tooManyHead := makeCase(sfntVersionTrue, tooMany)

	// Overlapping tables (out-of-order directory entries).
	overlap := bytes.Clone(validTTF[:12+16*7])
	// Point table 1's offset inside table 0's body.
	t0Off := binary.BigEndian.Uint32(overlap[12+8 : 12+12])
	binary.BigEndian.PutUint32(overlap[12+16+8:12+16+12], t0Off+4)

	// Offset before headerEnd.
	beforeHdr := bytes.Clone(validTTF[:12+16*7])
	binary.BigEndian.PutUint32(beforeHdr[12+8:12+12], 8)

	// uint32 overflow on offset + length.
	overflow := bytes.Clone(validTTF[:12+16*7])
	binary.BigEndian.PutUint32(overflow[12+16+8:12+16+12], 0xFFFFFFF0)
	binary.BigEndian.PutUint32(overflow[12+16+12:12+16+16], 0x20)

	// Table end past MaxFontBytes.
	pastMax := bytes.Clone(validTTF[:12+16*7])
	binary.BigEndian.PutUint32(pastMax[12+16+8:12+16+12], uint32(MaxFontBytes))
	binary.BigEndian.PutUint32(pastMax[12+16+12:12+16+16], 16)

	// Bad searchRange / entrySelector / rangeShift.
	badSearch := bytes.Clone(validTTF[:12+16*7])
	binary.BigEndian.PutUint16(badSearch[6:8], 99)

	// Non-ASCII tag.
	badTag := bytes.Clone(validTTF[:12+16*7])
	badTag[12+16] = 0x01

	// Duplicate tag.
	dupTag := bytes.Clone(validTTF[:12+16*7])
	copy(dupTag[12+16:12+20], "OS/2")

	// TrueType collection (ttcf).
	ttcf := bytes.Clone(validTTF[:12+16*7])
	copy(ttcf[0:4], "ttcf")

	// Short OS/2 (< 10 bytes).
	shortOS2 := makeCase(sfntVersionTrue, []sfntTableSpec{
		{"OS/2", make([]byte, 9)},
		{"cmap", make([]byte, 16)},
		{"glyf", make([]byte, 16)},
		{"head", make([]byte, 54)},
		{"hhea", make([]byte, 36)},
		{"loca", make([]byte, 8)},
		{"maxp", make([]byte, 32)},
	})

	// OTTO missing CFF / CFF2.
	ottoNoCFF := makeCase(sfntVersionOTTO, []sfntTableSpec{
		{"OS/2", make([]byte, 96)},
		{"cmap", make([]byte, 16)},
		{"head", make([]byte, 54)},
		{"hhea", make([]byte, 36)},
		{"maxp", make([]byte, 32)},
	})

	for name, head := range map[string][]byte{
		"empty":          nil,
		"ttcf":           ttcf,
		"tooManyTables":  tooManyHead,
		"overlap":        overlap,
		"beforeHeader":   beforeHdr,
		"uint32Overflow": overflow,
		"badSearchRange": badSearch,
		"nonASCIITag":    badTag,
		"duplicateTag":   dupTag,
		"shortOS2":       shortOS2,
		"missingHead":    makeCase(sfntVersionTrue, baseTables("head")),
		"missingHhea":    makeCase(sfntVersionTrue, baseTables("hhea")),
		"missingMaxp":    makeCase(sfntVersionTrue, baseTables("maxp")),
		"missingCmap":    makeCase(sfntVersionTrue, baseTables("cmap")),
		"missingOS2":     makeCase(sfntVersionTrue, baseTables("OS/2")),
		"missingGlyf":    makeCase(sfntVersionTrue, baseTables("glyf")),
		"missingLoca":    makeCase(sfntVersionTrue, baseTables("loca")),
		"ottoMissingCFF": ottoNoCFF,
	} {
		if _, _, err := parseSfntDirectory(head, MaxFontBytes); !errors.Is(err, errBadFont) {
			t.Errorf("%s: err = %v, want errBadFont", name, err)
		}
	}
	if _, _, err := parseSfntDirectory(pastMax, MaxFontBytes); !errors.Is(err, ErrTooLarge) {
		t.Errorf("pastMaxFont: err = %v, want ErrTooLarge", err)
	}
}

func TestImportTwoPassOS2PastHeadCap(t *testing.T) {
	lateOK := makeLateOS2TTF(0x0008)
	lateRestricted := makeLateOS2TTF(0x0002)
	const guid = "001B70DC-AA60-4AD5-90EC-18A0948E1EAE"

	t.Run("plain, ODTTF, EOT plain, and EOT XOR all stream cleanly", func(t *testing.T) {
		body := buildFontDeckZip(t, "",
			fontPartSpec{typeface: "PlainLate", part: "fonts/p1.fntdata", data: lateOK},
			fontPartSpec{typeface: "OdttfLate", part: "fonts/" + guid + ".odttf", data: obfuscateODTTF(t, lateOK, guid)},
			fontPartSpec{typeface: "EotPlainLate", part: "fonts/p3.fntdata", data: wrapEOT(lateOK, 0x0008, 0)},
			fontPartSpec{typeface: "EotXorLate", part: "fonts/p4.fntdata", data: wrapEOT(lateOK, 0x0008, eotFlagXOREncrypt)},
		)
		stored, res, _, err := runFontImport(t, body)
		if err != nil {
			t.Fatal(err)
		}
		if res.Fonts != 4 || len(res.Warnings) != 0 {
			t.Fatalf("res = %+v, want 4 fonts and 0 warnings", res)
		}
		for _, name := range []string{"PlainLate", "OdttfLate", "EotPlainLate", "EotXorLate"} {
			if got := stored["fonts/"+name+"-Regular.ttf"]; !bytes.Equal(got, lateOK) {
				t.Errorf("%s: stored %d bytes, want %d matching lateOK", name, len(got), len(lateOK))
			}
		}
	})

	t.Run("restricted late OS/2 does not open pass 2", func(t *testing.T) {
		opens := 0
		openStream := func() (io.Reader, error) {
			opens++
			return bytes.NewReader(lateRestricted), nil
		}
		_, _, fate, err := openFont(openStream, fontOpenOptions{})
		if err != nil || fate != fontRestricted {
			t.Fatalf("fate=%v err=%v, want fontRestricted", fate, err)
		}
		if opens != 1 {
			t.Errorf("opens = %d, want 1 (restricted font must not reopen)", opens)
		}
	})

	t.Run("two-pass charges both passes to MaxImportBytes", func(t *testing.T) {
		saved := archiveLimits
		// Enough for Pass 1 (~265 KiB) + XML, not enough for Pass 2 (~265 KiB again).
		archiveLimits.MaxTotalBytes = int64(len(lateOK)) + 64<<10
		t.Cleanup(func() { archiveLimits = saved })

		body := buildFontDeckZip(t, "", fontPartSpec{
			typeface: "LateBudget",
			part:     "fonts/p1.fntdata",
			data:     lateOK,
		})
		_, _, _, err := runFontImport(t, body)
		if !errors.Is(err, ErrTooLarge) {
			t.Errorf("err = %v, want ErrTooLarge when pass 2 exhausts MaxImportBytes", err)
		}
	})
}

func TestImportFontCaps(t *testing.T) {
	const tooLarge = "too large to bring in"
	t.Run("MaxEmbeddedFaces caps processed faces at 32", func(t *testing.T) {
		font := makeValidTTF(0)
		parts := make([]fontPartSpec, MaxEmbeddedFaces+2)
		for i := range parts {
			parts[i] = fontPartSpec{
				typeface: fmt.Sprintf("Family%02d", i+1),
				part:     fmt.Sprintf("fonts/f%02d.fntdata", i+1),
				data:     font,
			}
		}
		body := buildFontDeckZip(t, "", parts...)
		stored, res, _, err := runFontImport(t, body)
		if err != nil {
			t.Fatal(err)
		}
		if res.Fonts != MaxEmbeddedFaces || len(stored) != MaxEmbeddedFaces {
			t.Errorf("stored=%d res.Fonts=%d, want %d", len(stored), res.Fonts, MaxEmbeddedFaces)
		}
		if len(res.Warnings) != 1 || !strings.Contains(res.Warnings[0].Message, tooLarge) ||
			!strings.Contains(res.Warnings[0].Message, "Family33") ||
			!strings.Contains(res.Warnings[0].Message, "Family34") {
			t.Errorf("warnings = %+v, want Family33 and Family34 named", res.Warnings)
		}
	})

	t.Run("MaxFontsBytes caps total stored font bytes per deck", func(t *testing.T) {
		font := makeValidTTF(0)
		saved := maxFontsBytes
		maxFontsBytes = int64(len(font)*2 + len(font)/2)
		t.Cleanup(func() { maxFontsBytes = saved })

		body := buildFontDeckZip(t, "",
			fontPartSpec{typeface: "One", part: "fonts/f1.fntdata", data: font},
			fontPartSpec{typeface: "Two", part: "fonts/f2.fntdata", data: font},
			fontPartSpec{typeface: "Three", part: "fonts/f3.fntdata", data: font},
		)
		stored, res, _, err := runFontImport(t, body)
		if err != nil {
			t.Fatal(err)
		}
		if res.Fonts != 2 || len(stored) != 2 {
			t.Errorf("stored=%d res.Fonts=%d, want 2", len(stored), res.Fonts)
		}
		want := "The font Three is too large to bring in, so text set in it may look different."
		if len(res.Warnings) != 1 || res.Warnings[0].Message != want {
			t.Errorf("warnings = %+v, want %q", res.Warnings, want)
		}
	})

	t.Run("MaxCompressedFontBytes rejects oversized MTX header without reading", func(t *testing.T) {
		// EOT claiming 8 MiB + 1 byte of compressed MTX data, backed by only 16 bytes.
		hdr := make([]byte, 82)
		dataSize := uint32(MaxCompressedFontBytes + 1)
		binary.LittleEndian.PutUint32(hdr[0:], uint32(len(hdr))+dataSize)
		binary.LittleEndian.PutUint32(hdr[4:], dataSize)
		binary.LittleEndian.PutUint32(hdr[8:], eotVersion22)
		binary.LittleEndian.PutUint32(hdr[12:], eotFlagCompressed)
		binary.LittleEndian.PutUint16(hdr[32:], 0)
		binary.LittleEndian.PutUint16(hdr[34:], eotMagic)
		part := append(hdr, make([]byte, 16)...)

		body := buildFontDeckZip(t, "", fontPartSpec{
			typeface: "HugeMTX",
			part:     "fonts/huge.fntdata",
			data:     part,
		})
		stored, res, _, err := runFontImport(t, body)
		if err != nil {
			t.Fatal(err)
		}
		if res.Fonts != 0 || len(stored) != 0 || len(res.Warnings) != 1 ||
			!strings.Contains(res.Warnings[0].Message, tooLarge) {
			t.Errorf("stored=%d res=%+v, want 0 fonts and 1 too-large warning", len(stored), res)
		}
	})

	t.Run("font inflating past MaxFontBytes is skipped cleanly", func(t *testing.T) {
		// A valid sfnt header followed by compressible padding that exceeds a shrunk maxFontBytes.
		font := makeValidTTF(0)
		padded := append(bytes.Clone(font), make([]byte, 64<<10)...)
		savedFont := maxFontBytes
		maxFontBytes = int64(len(font) + 1024)
		t.Cleanup(func() { maxFontBytes = savedFont })

		body := buildFontDeckZip(t, "", fontPartSpec{
			typeface: "Oversized",
			part:     "fonts/big.fntdata",
			data:     padded,
		})
		stored, res, _, err := runFontImport(t, body)
		if err != nil {
			t.Fatal(err)
		}
		if res.Fonts != 0 || len(stored) != 0 || len(res.Warnings) != 1 ||
			!strings.Contains(res.Warnings[0].Message, tooLarge) {
			t.Errorf("stored=%d res=%+v, want 0 fonts and 1 too-large warning", len(stored), res)
		}
	})

	t.Run("trailing bytes past remaining MaxFontsBytes are aborted by limitErrReader", func(t *testing.T) {
		// Directory tables fit within remaining, but trailing bytes push the
		// stream over maxFontsBytes; limitErrReader must reject without storing.
		font := makeValidTTF(0)
		padded := append(bytes.Clone(font), bytes.Repeat([]byte("Z"), 4096)...)
		saved := maxFontsBytes
		maxFontsBytes = int64(len(font) + 1024)
		t.Cleanup(func() { maxFontsBytes = saved })

		body := buildFontDeckZip(t, "", fontPartSpec{
			typeface: "TrailingOverCap",
			part:     "fonts/trail.fntdata",
			data:     padded,
		})
		stored, res, _, err := runFontImport(t, body)
		if err != nil {
			t.Fatal(err)
		}
		if res.Fonts != 0 || len(stored) != 0 || len(res.Warnings) != 1 ||
			!strings.Contains(res.Warnings[0].Message, tooLarge) {
			t.Errorf("stored=%d res=%+v, want 0 fonts and 1 too-large warning", len(stored), res)
		}
	})

	t.Run("oversized Content_Types.xml fails with ErrTooLarge", func(t *testing.T) {
		font := makeValidTTF(0)
		var ct strings.Builder
		ct.WriteString(`<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">`)
		for range 100 {
			ct.WriteString(`<Default Extension="x" ContentType="y"/>`)
		}
		ct.WriteString(`</Types>`)
		saved := archiveLimits
		archiveLimits.MaxElements = 50
		t.Cleanup(func() { archiveLimits = saved })

		body := buildFontDeckZip(t, ct.String(), fontPartSpec{
			typeface: "Roboto",
			part:     "fonts/f1.fntdata",
			data:     font,
		})
		_, _, _, err := runFontImport(t, body)
		if !errors.Is(err, ErrTooLarge) {
			t.Errorf("err = %v, want ErrTooLarge", err)
		}
	})
}

// TestImportRefusesOneGiBDeclaredFontWithoutAllocating proves that a zip
// bomb-shaped font part declaring 1 GiB is skipped without allocating anywhere
// near its declared size.
func TestImportRefusesOneGiBDeclaredFontWithoutAllocating(t *testing.T) {
	base := buildFontDeckZip(t, "", fontPartSpec{
		typeface: "ZipBombFont",
		part:     "fonts/bomb.fntdata",
		data:     []byte("placeholder"),
	})
	// Rebuild the zip replacing ppt/fonts/bomb.fntdata with a raw entry that
	// declares 1 GiB uncompressed while holding 16 bytes.
	zr, err := zip.NewReader(bytes.NewReader(base), int64(len(base)))
	if err != nil {
		t.Fatal(err)
	}
	var out bytes.Buffer
	zw := zip.NewWriter(&out)
	for _, f := range zr.File {
		if f.Name == "ppt/fonts/bomb.fntdata" {
			w, err := zw.CreateRaw(&zip.FileHeader{
				Name:               f.Name,
				Method:             zip.Store,
				UncompressedSize64: 1 << 30, // 1 GiB declared
				CompressedSize64:   16,
			})
			if err != nil {
				t.Fatal(err)
			}
			_, _ = w.Write(make([]byte, 16))
			continue
		}
		if err := zw.Copy(f); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	bombZip := out.Bytes()

	var before, after runtime.MemStats
	runtime.GC()
	runtime.ReadMemStats(&before)
	stored, res, _, err := runFontImport(t, bombZip)
	runtime.ReadMemStats(&after)
	if err != nil {
		t.Fatalf("import failed: %v", err)
	}
	if res.Fonts != 0 || len(stored) != 0 {
		t.Errorf("bomb font stored: res=%+v stored=%d", res, len(stored))
	}
	if len(res.Warnings) != 1 || !strings.Contains(res.Warnings[0].Message, "ZipBombFont") {
		t.Errorf("warnings = %+v, want ZipBombFont warning", res.Warnings)
	}
	allocated := after.TotalAlloc - before.TotalAlloc
	const maxAllowedAlloc = 16 << 20 // 16 MiB — orders of magnitude below 1 GiB
	if allocated > maxAllowedAlloc {
		t.Errorf("allocated %d bytes for a 1 GiB declared font part, want < %d", allocated, maxAllowedAlloc)
	}
}
