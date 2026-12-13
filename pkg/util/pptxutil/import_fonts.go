package pptxutil

// cspell:ignore fntdata sfnt OTTO ttcf EUDC mtxutil

import (
	"bytes"
	"encoding/binary"
	"errors"
	"io"
	"slices"
	"strings"
	"unicode"

	"github.com/autobutler-org/quark/pkg/util/mtxutil"
)

// relFont is the relationship from the presentation to an embedded font part.
const relFont = "/font"

// MaxFontBytes is the largest embedded font part an import reads. A larger one
// is left out with a warning.
const MaxFontBytes = 32 << 20 // 32 MiB

// maxFontHeadBytes bounds what reading a font holds in memory before it is
// streamed on: an EOT header, or the start of a TrueType or OpenType font up
// to the end of its OS/2 table's embedding permissions. Fonts write that table
// among the first few, so a font whose permissions lie past this is one whose
// license cannot be checked, and is left out.
const maxFontHeadBytes = 256 << 10 // 256 KiB

// fontFate is why an embedded font did not come across; fontStored is one
// that did.
type fontFate int

const (
	fontStored fontFate = iota
	// fontNotCarried is a font that could not be read, was missing or past
	// the limits, or that the caller does not store.
	fontNotCarried
	// fontRestricted is a font whose embedding permissions do not let it be
	// installed or edited with.
	fontRestricted
)

// fontStyles are the styles an embeddedFont can carry, in the order the
// .qslide lists them.
var fontStyles = []struct {
	suffix       string
	bold, italic bool
	ref          func(xEmbeddedFont) string
}{
	{"Regular", false, false, func(f xEmbeddedFont) string { return f.Regular.RelID }},
	{"Bold", true, false, func(f xEmbeddedFont) string { return f.Bold.RelID }},
	{"Italic", false, true, func(f xEmbeddedFont) string { return f.Italic.RelID }},
	{"BoldItalic", true, true, func(f xEmbeddedFont) string { return f.BoldItalic.RelID }},
}

// readFonts stores the fonts the presentation embeds whose licenses allow it,
// through StoreFont, and warns by name about every typeface with a style that
// did not come across. Without StoreFont, no font is read.
func (im *importer) readFonts(embedded []xEmbeddedFont, rels map[string]partRel) ([]outFont, error) {
	var fonts []outFont
	failed := map[fontFate][]string{}
	fail := func(fate fontFate, typeface string) {
		if !slices.Contains(failed[fate], typeface) {
			failed[fate] = append(failed[fate], typeface)
		}
	}
	stored := map[string]string{}
	fates := map[string]fontFate{}
	for _, f := range embedded {
		typeface := strings.TrimSpace(f.Font.Typeface)
		carried := false
		for _, style := range fontStyles {
			id := style.ref(f)
			if id == "" {
				continue
			}
			rel, ok := rels[id]
			if im.params.StoreFont == nil || typeface == "" || !ok || rel.Part == "" ||
				!strings.HasSuffix(rel.Type, relFont) || !im.a.Has(rel.Part) {
				fail(fontNotCarried, typeface)
				continue
			}
			key := strings.ToLower(rel.Part)
			ref, seen := stored[key]
			fate := fates[key]
			if !seen {
				var err error
				ref, fate, err = im.storeFont(rel.Part, fontFileStem(typeface)+"-"+style.suffix)
				if err != nil {
					return nil, err
				}
				stored[key], fates[key] = ref, fate
			}
			if fate != fontStored {
				fail(fate, typeface)
				continue
			}
			carried = true
			fonts = append(fonts, outFont{Family: typeface, Bold: style.bold, Italic: style.italic, Source: ref})
		}
		if !carried && !slices.Contains(failed[fontRestricted], typeface) {
			fail(fontNotCarried, typeface)
		}
	}
	for _, fate := range []fontFate{fontNotCarried, fontRestricted} {
		if typefaces := failed[fate]; len(typefaces) > 0 {
			im.result.Warnings = append(im.result.Warnings, ImportWarning{Message: fontsWarning(fate, typefaces)})
		}
	}
	im.result.Fonts = len(fonts)
	return fonts, nil
}

// fontsWarning says why the fonts of typefaces did not come across.
func fontsWarning(fate fontFate, typefaces []string) string {
	named := slices.DeleteFunc(slices.Clone(typefaces), func(s string) bool { return s == "" })
	names := ""
	switch n := len(named); {
	case n == 1:
		names = " (" + named[0] + ")"
	case n > 1:
		names = " (" + strings.Join(named[:n-1], ", ") + " and " + named[n-1] + ")"
	}
	if fate == fontRestricted {
		return "Embedded fonts" + names + " were not carried over because their licenses do not allow it, so text may look different."
	}
	return "Embedded fonts" + names + " were not carried over, so text may look different."
}

// fontFileStem is a typeface's name as a file name: its letters and digits.
func fontFileStem(typeface string) string {
	stem := strings.Map(func(r rune) rune {
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			return r
		}
		return -1
	}, typeface)
	if stem == "" {
		return "Font"
	}
	return stem
}

// storeFont streams one font part to StoreFont when its format can be read
// and its license allows it. It returns the stored reference, or why the font
// was left out.
func (im *importer) storeFont(part, stem string) (string, fontFate, error) {
	declared, ok := im.a.DeclaredSize(part)
	if !ok || declared > MaxFontBytes || im.mediaBytes+declared > MaxMediaBytes {
		return "", fontNotCarried, nil
	}
	rc, err := im.a.PartLimited(part, MaxFontBytes)
	if err != nil {
		return "", fontNotCarried, wrapPackage(err)
	}
	defer rc.Close()
	counted := &countingReader{r: rc}
	font, ext, fate, err := openFont(counted)
	switch {
	case counted.err != nil:
		return "", fontNotCarried, fontReadError(counted.err)
	case err != nil || fate != fontStored:
		return "", fate, nil
	}
	// A compressed font stores larger than it reads, so the budget counts
	// what is stored.
	stored := &countingReader{r: font}
	ref, err := im.params.StoreFont(part, stem+"."+ext, stored)
	im.mediaBytes += stored.n
	switch {
	case counted.err != nil:
		return "", fontNotCarried, fontReadError(counted.err)
	case err != nil:
		return "", fontNotCarried, err
	}
	return ref, fontStored, nil
}

// fontReadError fails the import when the package's whole budget ran out, and
// otherwise lets the one font be left out.
func fontReadError(err error) error {
	if strings.Contains(err.Error(), "unpacks to more than") {
		return wrapPackage(err)
	}
	return nil
}

// errBadFont is a font part this cannot read.
var errBadFont = errors.New("pptxutil: unreadable font")

// The EOT header fields read, at their offsets: the sizes, version and flags,
// fsType, and the magic number that marks the format.
const (
	eotFixedBytes      = 36
	eotMagic           = 0x504C
	eotFlagCompressed  = 0x4
	eotFlagXOREncrypt  = 0x10000000
	eotXORKey          = 0x50
	sfntTableDirBytes  = 12
	sfntTableRecBytes  = 16
	sfntMaxTables      = 1024
	os2FsTypeOffset    = 8
	fsTypeBitmapOnly   = 0x0200
	fsTypeUsageMask    = 0x000F
	fsTypeEditable     = 0x0008
	eotVersion1        = 0x00010000
	eotVersion2        = 0x00020001
	eotVersion22       = 0x00020002
	sfntVersionTrue    = 0x00010000
	sfntVersionOTTO    = 0x4F54544F // "OTTO"
	sfntVersionAppleTT = 0x74727565 // "true"
)

// openFont reads an embedded font part: a TrueType or OpenType font as it
// is, or one wrapped in an Embedded OpenType header, plain, XOR-encrypted or
// compressed with MicroType Express, which is what PowerPoint and Google
// Slides write. It returns the font, streamed, with its file extension, once
// both its embedding permissions — the EOT header's and the font's own OS/2
// table's — allow it. A restricted, preview-and-print or bitmap-only font is
// [fontRestricted]; a part in any other format, one that does not
// decompress, or whose permissions cannot be found, is errBadFont.
func openFont(r io.Reader) (io.Reader, string, fontFate, error) {
	head := make([]byte, eotFixedBytes)
	if _, err := io.ReadFull(r, head); err != nil {
		return nil, "", fontNotCarried, errBadFont
	}
	if isSfnt(head) {
		return openSfnt(io.MultiReader(bytes.NewReader(head), r))
	}
	if binary.LittleEndian.Uint16(head[34:36]) != eotMagic {
		return nil, "", fontNotCarried, errBadFont
	}
	eotSize := int64(binary.LittleEndian.Uint32(head[0:4]))
	dataSize := int64(binary.LittleEndian.Uint32(head[4:8]))
	version := binary.LittleEndian.Uint32(head[8:12])
	flags := binary.LittleEndian.Uint32(head[12:16])
	headerSize := eotSize - dataSize
	if (version != eotVersion1 && version != eotVersion2 && version != eotVersion22) ||
		dataSize <= 0 || dataSize > MaxFontBytes || headerSize < eotFixedBytes || headerSize > maxFontHeadBytes {
		return nil, "", fontNotCarried, errBadFont
	}
	if !embeddingAllowed(binary.LittleEndian.Uint16(head[32:34])) {
		return nil, "", fontRestricted, nil
	}
	// The font data is the last thing an EOT holds, in every version.
	if _, err := io.CopyN(io.Discard, r, headerSize-eotFixedBytes); err != nil {
		return nil, "", fontNotCarried, errBadFont
	}
	data := io.LimitReader(r, dataSize)
	if flags&eotFlagXOREncrypt != 0 {
		data = xorReader{r: data, key: eotXORKey}
	}
	if flags&eotFlagCompressed != 0 {
		// MicroType Express cannot be streamed: its three blocks are read
		// side by side and the font's directory comes after its tables. Both
		// the compressed data and the font are held to MaxFontBytes.
		compressed, err := io.ReadAll(data)
		if err != nil {
			return nil, "", fontNotCarried, errBadFont
		}
		font, err := mtxutil.Decode(compressed, MaxFontBytes)
		if err != nil {
			return nil, "", fontNotCarried, errBadFont
		}
		data = bytes.NewReader(font)
	}
	return openSfnt(data)
}

// isSfnt reports whether head starts a single TrueType or OpenType font. A
// collection (ttcf) is not one.
func isSfnt(head []byte) bool {
	switch binary.BigEndian.Uint32(head[0:4]) {
	case sfntVersionTrue, sfntVersionOTTO, sfntVersionAppleTT:
		return true
	}
	return false
}

// openSfnt reads a TrueType or OpenType font's table directory and its OS/2
// table up to fsType, and returns the whole font, streamed, once fsType
// allows it.
func openSfnt(r io.Reader) (io.Reader, string, fontFate, error) {
	head := make([]byte, sfntTableDirBytes)
	if _, err := io.ReadFull(r, head); err != nil || !isSfnt(head) {
		return nil, "", fontNotCarried, errBadFont
	}
	ext := "ttf"
	if binary.BigEndian.Uint32(head[0:4]) == sfntVersionOTTO {
		ext = "otf"
	}
	tables := int(binary.BigEndian.Uint16(head[4:6]))
	if tables == 0 || tables > sfntMaxTables {
		return nil, "", fontNotCarried, errBadFont
	}
	head = append(head, make([]byte, tables*sfntTableRecBytes)...)
	if _, err := io.ReadFull(r, head[sfntTableDirBytes:]); err != nil {
		return nil, "", fontNotCarried, errBadFont
	}
	end := int64(-1)
	for i := range tables {
		rec := head[sfntTableDirBytes+i*sfntTableRecBytes:]
		if string(rec[0:4]) == "OS/2" && binary.BigEndian.Uint32(rec[12:16]) >= os2FsTypeOffset+2 {
			end = int64(binary.BigEndian.Uint32(rec[8:12])) + os2FsTypeOffset + 2
		}
	}
	if end < int64(len(head))+2 || end > maxFontHeadBytes {
		return nil, "", fontNotCarried, errBadFont
	}
	grown := make([]byte, end)
	copy(grown, head)
	if _, err := io.ReadFull(r, grown[len(head):]); err != nil {
		return nil, "", fontNotCarried, errBadFont
	}
	if !embeddingAllowed(binary.BigEndian.Uint16(grown[end-2:])) {
		return nil, "", fontRestricted, nil
	}
	return io.MultiReader(bytes.NewReader(grown), r), ext, fontStored, nil
}

// embeddingAllowed reads an OS/2 fsType and allows only what lets the font be
// used to edit the deck: installable (no usage bits) or editable embedding,
// with outlines. Restricted, preview-and-print, bitmap-only and reserved
// values are refused, as the license may not allow a font to be taken out of
// the document and used in an editor.
func embeddingAllowed(fsType uint16) bool {
	if fsType&fsTypeBitmapOnly != 0 {
		return false
	}
	usage := fsType & fsTypeUsageMask
	return usage == 0 || usage&fsTypeEditable != 0
}

// xorReader decrypts an XOR-encrypted EOT's font data.
type xorReader struct {
	r   io.Reader
	key byte
}

func (x xorReader) Read(p []byte) (int, error) {
	n, err := x.r.Read(p)
	for i := range p[:n] {
		p[i] ^= x.key
	}
	return n, err
}
