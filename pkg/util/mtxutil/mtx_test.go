package mtxutil

// cspell:ignore fntdata fpgm glyf GPOS hhea hmtx loca maxp mtxutil ppem sfnt

import (
	"bytes"
	"encoding/binary"
	"errors"
	"maps"
	"os"
	"reflect"
	"slices"
	"testing"

	"golang.org/x/image/font"
	"golang.org/x/image/font/sfnt"
	"golang.org/x/image/math/fixed"
)

const testLimit = 32 << 20

// fixtureMTX is the MicroType Express data inside the real deck's font part:
// the part less its Embedded OpenType header.
func fixtureMTX(t testing.TB) []byte {
	t.Helper()
	part, err := os.ReadFile("testdata/Roboto-Regular.fntdata")
	if err != nil {
		t.Fatal(err)
	}
	header := binary.LittleEndian.Uint32(part[0:4]) - binary.LittleEndian.Uint32(part[4:8])
	return part[header:]
}

// sfntTables reads a font's table directory and checks each table's
// checksum and the font's.
func sfntTables(t *testing.T, font []byte) map[string][]byte {
	t.Helper()
	tables := map[string][]byte{}
	n := int(binary.BigEndian.Uint16(font[4:6]))
	for i := range n {
		rec := font[12+16*i:]
		tag := string(rec[0:4])
		off, size := binary.BigEndian.Uint32(rec[8:12]), binary.BigEndian.Uint32(rec[12:16])
		data := font[off : off+size]
		padded := font[off : off+(size+3)&^3]
		if tag == "head" {
			padded = slices.Clone(padded)
			binary.BigEndian.PutUint32(padded[8:], 0)
		}
		if got, want := checkSum(padded), binary.BigEndian.Uint32(rec[4:8]); got != want {
			t.Errorf("table %q checksum = %#x, directory says %#x", tag, got, want)
		}
		tables[tag] = data
	}
	if sum := checkSum(font); sum != checkSumMagic {
		t.Errorf("font checksum = %#x, want %#x", sum, checkSumMagic)
	}
	return tables
}

// glyphInstructions returns a simple glyph's instructions, and false for a
// composite or empty glyph.
func glyphInstructions(tables map[string][]byte, glyph int) ([]byte, bool) {
	loca, glyf := tables["loca"], tables["glyf"]
	var start, end int
	if binary.BigEndian.Uint16(tables["head"][headIndexToLoc:]) == 0 {
		start, end = 2*int(binary.BigEndian.Uint16(loca[2*glyph:])), 2*int(binary.BigEndian.Uint16(loca[2*glyph+2:]))
	} else {
		start, end = int(binary.BigEndian.Uint32(loca[4*glyph:])), int(binary.BigEndian.Uint32(loca[4*glyph+4:]))
	}
	g := glyf[start:end]
	if len(g) == 0 || int16(binary.BigEndian.Uint16(g)) < 0 {
		return nil, false
	}
	at := 10 + 2*int(binary.BigEndian.Uint16(g))
	n := int(binary.BigEndian.Uint16(g[at:]))
	return g[at+2 : at+2+n], true
}

// The decoded font is the one Google Fonts serves: every character the
// served Latin subset has is drawn with the same outline, advance and
// hinting, and the hinting programs are byte for byte the same.
func TestDecodeMatchesTheOriginalFont(t *testing.T) {
	t.Parallel()
	decoded, err := Decode(fixtureMTX(t), testLimit)
	if err != nil {
		t.Fatalf("Decode: %v", err)
	}
	original, err := os.ReadFile("testdata/Roboto-Regular-latin.ttf")
	if err != nil {
		t.Fatal(err)
	}
	decodedTables, originalTables := sfntTables(t, decoded), sfntTables(t, original)
	if got, want := slices.Sorted(maps.Keys(decodedTables)), slices.Sorted(maps.Keys(originalTables)); !slices.Equal(got, want) {
		t.Errorf("tables = %q, want %q", got, want)
	}
	for _, tag := range []string{"cvt ", "fpgm", "prep", "gasp"} {
		if !bytes.Equal(decodedTables[tag], originalTables[tag]) {
			t.Errorf("table %q differs from the original", tag)
		}
	}

	df, err := sfnt.Parse(decoded)
	if err != nil {
		t.Fatalf("parse decoded font: %v", err)
	}
	of, err := sfnt.Parse(original)
	if err != nil {
		t.Fatal(err)
	}
	if df.NumGlyphs() != 1036 {
		t.Errorf("NumGlyphs = %d, want 1036", df.NumGlyphs())
	}
	ppem := fixed.Int26_6(df.UnitsPerEm())
	var db, ob sfnt.Buffer
	compared, hinted := 0, 0
	for r := rune(0x20); r < 0x2200; r++ {
		og, _ := of.GlyphIndex(&ob, r)
		if og == 0 {
			continue
		}
		dg, err := df.GlyphIndex(&db, r)
		if err != nil || dg == 0 {
			t.Errorf("U+%04X: in the original, not in the decoded font", r)
			continue
		}
		compared++
		ds, err := df.LoadGlyph(&db, dg, ppem, nil)
		if err != nil {
			t.Errorf("U+%04X: load decoded glyph: %v", r, err)
			continue
		}
		ds = slices.Clone(ds)
		orig, _ := of.LoadGlyph(&ob, og, ppem, nil)
		if !reflect.DeepEqual(ds, orig) {
			t.Errorf("U+%04X: outline differs from the original", r)
		}
		da, _ := df.GlyphAdvance(&db, dg, ppem, font.HintingNone)
		oa, _ := of.GlyphAdvance(&ob, og, ppem, font.HintingNone)
		if da != oa {
			t.Errorf("U+%04X: advance = %v, want %v", r, da, oa)
		}
		di, dok := glyphInstructions(decodedTables, int(dg))
		oi, ook := glyphInstructions(originalTables, int(og))
		if dok != ook || !bytes.Equal(di, oi) {
			t.Errorf("U+%04X: instructions differ from the original", r)
		}
		if len(di) > 0 {
			hinted++
		}
	}
	if compared < 200 || hinted < 100 {
		t.Errorf("compared %d characters, %d of them hinted; the fixture should give more", compared, hinted)
	}
}

// OS/2, where a reader checks the license, comes first among the tables
// after head, hhea and maxp, however large the tables sorted before it are.
func TestDecodeWritesTheLicenseTableEarly(t *testing.T) {
	t.Parallel()
	decoded, err := Decode(fixtureMTX(t), testLimit)
	if err != nil {
		t.Fatal(err)
	}
	n := int(binary.BigEndian.Uint16(decoded[4:6]))
	offsets := map[string]uint32{}
	for i := range n {
		rec := decoded[12+16*i:]
		offsets[string(rec[0:4])] = binary.BigEndian.Uint32(rec[8:12])
	}
	if offsets["OS/2"] > 1024 || offsets["OS/2"] > offsets["GPOS"] {
		t.Errorf("OS/2 at %d, GPOS at %d: OS/2 should come first", offsets["OS/2"], offsets["GPOS"])
	}
}

func TestDecodeHoldsToTheLimit(t *testing.T) {
	t.Parallel()
	mtx := fixtureMTX(t)
	full, err := Decode(mtx, testLimit)
	if err != nil {
		t.Fatal(err)
	}
	for _, limit := range []int{0, 1024, len(full) - 1} {
		if _, err := Decode(mtx, limit); !errors.Is(err, ErrTooLarge) {
			t.Errorf("limit %d: err = %v, want ErrTooLarge", limit, err)
		}
	}
}

// checkDecodeFails decodes input that must be refused, and fails the test on
// a panic, a success, or an error that is neither sentinel.
func checkDecodeFails(t *testing.T, name string, data []byte) {
	t.Helper()
	font, err := Decode(data, testLimit)
	switch {
	case err == nil:
		t.Errorf("%s: decoded %d bytes, want an error", name, len(font))
	case !errors.Is(err, ErrMalformed) && !errors.Is(err, ErrTooLarge):
		t.Errorf("%s: err = %v, want ErrMalformed or ErrTooLarge", name, err)
	}
}

func TestDecodeRefusesTruncatedInput(t *testing.T) {
	t.Parallel()
	mtx := fixtureMTX(t)
	for n := 0; n < len(mtx); n += 1 + n/16 {
		checkDecodeFails(t, "truncated", mtx[:n])
	}
	// Every block cut short, with the offsets moved to match.
	for block := range 3 {
		data := slices.Clone(mtx)
		u24 := func(b []byte) int { return int(b[0])<<16 | int(b[1])<<8 | int(b[2]) }
		put24 := func(b []byte, v int) { b[0], b[1], b[2] = byte(v>>16), byte(v>>8), byte(v) }
		offsets := []int{mtxHeaderBytes, u24(data[4:7]), u24(data[7:10]), len(data)}
		cut := (offsets[block+1] - offsets[block]) / 2
		data = slices.Delete(data, offsets[block+1]-cut, offsets[block+1])
		for i := block + 1; i < 3; i++ {
			offsets[i] -= cut
		}
		put24(data[4:7], offsets[1])
		put24(data[7:10], offsets[2])
		checkDecodeFails(t, "block cut short", data)
	}
}

// Corrupt input may still decode to something, but never panics, and an
// error is always one of the two sentinels.
func TestDecodeSurvivesCorruptInput(t *testing.T) {
	t.Parallel()
	mtx := fixtureMTX(t)
	for i := mtxHeaderBytes; i < len(mtx); i += 1 + i/32 {
		data := slices.Clone(mtx)
		data[i] ^= 0x5A
		font, err := Decode(data, testLimit)
		if err != nil && !errors.Is(err, ErrMalformed) && !errors.Is(err, ErrTooLarge) {
			t.Errorf("byte %d flipped: err = %v", i, err)
		}
		if len(font) > testLimit {
			t.Errorf("byte %d flipped: %d bytes, past the limit", i, len(font))
		}
	}
}

func TestDecodeRefusesABadHeader(t *testing.T) {
	t.Parallel()
	mtx := fixtureMTX(t)
	for name, edit := range map[string]func([]byte){
		"version":                  func(b []byte) { b[0] = 2 },
		"second block before head": func(b []byte) { b[4], b[5], b[6] = 0, 0, 3 },
		"blocks out of order":      func(b []byte) { copy(b[7:10], []byte{0, 0, 20}) },
		"third block past the end": func(b []byte) { b[7] = 0xFF },
	} {
		data := slices.Clone(mtx)
		edit(data)
		checkDecodeFails(t, name, data)
	}
	checkDecodeFails(t, "empty", nil)
}

// A block that claims a huge output in a few bytes is refused without
// allocating what it claims.
func TestLZDecodeRefusesAnInflatedClaim(t *testing.T) {
	t.Parallel()
	// No run-length bit, then 0xFFFFFF as the 24-bit length.
	block := []byte{0x7F, 0xFF, 0xFF, 0x80}
	if _, err := lzDecode(block, 1<<20); !errors.Is(err, ErrTooLarge) {
		t.Errorf("err = %v, want ErrTooLarge", err)
	}
	if _, err := lzDecode(block, 1<<25); !errors.Is(err, ErrMalformed) {
		t.Errorf("err = %v, want ErrMalformed", err)
	}
}

func FuzzDecode(f *testing.F) {
	mtx := fixtureMTX(f)
	f.Add(mtx)
	f.Add(mtx[:len(mtx)/2])
	f.Add([]byte{3, 0, 0, 0, 0, 0, 10, 0, 0, 10})
	f.Fuzz(func(t *testing.T, data []byte) {
		font, err := Decode(data, 1<<20)
		if err != nil && !errors.Is(err, ErrMalformed) && !errors.Is(err, ErrTooLarge) {
			t.Errorf("err = %v", err)
		}
		if len(font) > 1<<20 {
			t.Errorf("%d bytes, past the limit", len(font))
		}
	})
}

// FuzzBuildSfnt mutates the decompressed CTF blocks, which reach the table
// and glyph rebuilding that mutating compressed bytes seldom gets to.
func FuzzBuildSfnt(f *testing.F) {
	mtx := fixtureMTX(f)
	u24 := func(b []byte) int { return int(b[0])<<16 | int(b[1])<<8 | int(b[2]) }
	offset2, offset3 := u24(mtx[4:7]), u24(mtx[7:10])
	var blocks [3][]byte
	for i, span := range [3][2]int{{mtxHeaderBytes, offset2}, {offset2, offset3}, {offset3, len(mtx)}} {
		block, err := lzDecode(mtx[span[0]:span[1]], testLimit)
		if err != nil {
			f.Fatal(err)
		}
		blocks[i] = block
	}
	f.Add(blocks[0], blocks[1], blocks[2])
	f.Fuzz(func(t *testing.T, b1, b2, b3 []byte) {
		font, err := buildSfnt(b1, b2, b3, 1<<20)
		if err != nil && !errors.Is(err, ErrMalformed) && !errors.Is(err, ErrTooLarge) {
			t.Errorf("err = %v", err)
		}
		if len(font) > 1<<20 {
			t.Errorf("%d bytes, past the limit", len(font))
		}
	})
}
