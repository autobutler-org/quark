package pptxutil

// cspell:ignore fntdata odttf sfnt OTTO ttcf EUDC mtxutil subsetting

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

// Embedded font bounds. Every limit is enforced against bytes actually read
// and decoded, never only against sizes declared in zip or font headers.
const (
	// MaxFontBytes is the largest embedded font face an import reads or
	// stores. A larger one is left out with a warning.
	MaxFontBytes = 16 << 20 // 16 MiB
	// MaxCompressedFontBytes caps compressed MicroType Express input held in
	// memory before decoding, keeping peak MTX memory bounded.
	MaxCompressedFontBytes = 8 << 20 // 8 MiB
	// MaxFontsBytes caps the total font bytes stored for one presentation.
	MaxFontsBytes = 64 << 20 // 64 MiB
	// MaxEmbeddedFaces caps the number of embedded font faces processed per
	// presentation (8 families × 4 styles).
	MaxEmbeddedFaces = 32
)

// Package-level copies of the font limits so internal tests can shrink them
// without building multi-megabyte fixtures.
var (
	maxFontBytes           int64 = MaxFontBytes
	maxCompressedFontBytes int64 = MaxCompressedFontBytes
	maxFontsBytes          int64 = MaxFontsBytes
	maxEmbeddedFaces             = MaxEmbeddedFaces
)

// maxFontHeadBytes bounds what single-pass font inspection holds in memory
// before streaming on: an EOT header, or the start of a TrueType or OpenType
// font up to the end of its OS/2 table's embedding permissions. Fonts whose
// OS/2 table lies past this fall back to a two-pass check that discards
// forward to OS/2 without buffering, then reopens to stream.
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
	ref          func(xEmbeddedFont) xFontRef
}{
	{"Regular", false, false, func(f xEmbeddedFont) xFontRef { return f.Regular }},
	{"Bold", true, false, func(f xEmbeddedFont) xFontRef { return f.Bold }},
	{"Italic", false, true, func(f xEmbeddedFont) xFontRef { return f.Italic }},
	{"BoldItalic", true, true, func(f xEmbeddedFont) xFontRef { return f.BoldItalic }},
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
	faces := 0
	for _, f := range embedded {
		typeface := strings.TrimSpace(f.Font.Typeface)
		carried := false
		for _, style := range fontStyles {
			fontRef := style.ref(f)
			if fontRef.RelID == "" {
				continue
			}
			rel, ok := rels[fontRef.RelID]
			if im.params.StoreFont == nil || typeface == "" || !ok || rel.Part == "" ||
				!strings.HasSuffix(rel.Type, relFont) || !im.a.Has(rel.Part) {
				fail(fontNotCarried, typeface)
				continue
			}
			if faces >= maxEmbeddedFaces {
				fail(fontNotCarried, typeface)
				continue
			}
			faces++
			key := strings.ToLower(rel.Part) + "\x00" + strings.ToLower(strings.TrimSpace(fontRef.FontKey))
			ref, seen := stored[key]
			fate := fates[key]
			if !seen {
				var err error
				ref, fate, err = im.storeFont(rel.Part, fontFileStem(typeface)+"-"+style.suffix, fontRef.FontKey)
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
func (im *importer) storeFont(part, stem, fontKey string) (string, fontFate, error) {
	if im.fontsBytes >= maxFontsBytes || im.mediaBytes >= MaxMediaBytes {
		return "", fontNotCarried, nil
	}
	remaining := min(maxFontBytes, maxFontsBytes-im.fontsBytes, MaxMediaBytes-im.mediaBytes)
	declared, ok := im.a.DeclaredSize(part)
	if !ok || declared > maxFontBytes || declared > remaining+maxFontHeadBytes {
		return "", fontNotCarried, nil
	}
	ct, err := im.readContentTypes()
	if err != nil {
		return "", fontNotCarried, err
	}
	key, obfuscated, keyOK := fontObfuscationKey(part, fontKey, ct)
	if !keyOK {
		return "", fontNotCarried, nil
	}
	var lastRC io.ReadCloser
	var countedErr error
	defer func() {
		if lastRC != nil {
			_ = lastRC.Close()
		}
	}()
	openStream := func() (io.Reader, error) {
		if lastRC != nil {
			_ = lastRC.Close()
			lastRC = nil
		}
		rc, err := im.a.PartLimited(part, maxFontBytes)
		if err != nil {
			if countedErr == nil {
				countedErr = err
			}
			return nil, err
		}
		lastRC = rc
		return &errCaptureReader{r: rc, err: &countedErr}, nil
	}
	opts := fontOpenOptions{
		obfuscated:         obfuscated,
		key:                key,
		maxBytes:           remaining,
		maxCompressedBytes: maxCompressedFontBytes,
		maxHeadBytes:       maxFontHeadBytes,
	}
	font, ext, fate, err := openFont(openStream, opts)
	switch {
	case countedErr != nil:
		return "", fontNotCarried, fontReadError(countedErr)
	case err != nil || fate != fontStored:
		return "", fate, nil
	}
	// A compressed font stores larger than it reads, and a zip entry's
	// declared size can lie, so cap and count the bytes actually stored.
	limited := &limitErrReader{r: font, remaining: remaining}
	stored := &countingReader{r: limited}
	ref, err := im.params.StoreFont(part, stem+"."+ext, stored)
	switch {
	case countedErr != nil:
		return "", fontNotCarried, fontReadError(countedErr)
	case limited.exceeded:
		return "", fontNotCarried, nil
	case err != nil:
		return "", fontNotCarried, err
	}
	im.fontsBytes += stored.n
	im.mediaBytes += stored.n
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

// The EOT and sfnt constants: header sizes, magic numbers, flags, and OS/2
// fsType permission masks.
const (
	eotFixedBytes      = 36
	eotMagic           = 0x504C
	eotFlagCompressed  = 0x4
	eotFlagXOREncrypt  = 0x10000000
	eotXORKey          = 0x50
	sfntTableDirBytes  = 12
	sfntTableRecBytes  = 16
	sfntMaxTables      = 128
	os2FsTypeOffset    = 8
	fsTypeReservedMask = 0xFCF1 // bits 0, 4-7, 10-15
	fsTypeBitmapOnly   = 0x0200 // bit 9
	fsTypeUsageMask    = 0x000F // bits 0-3
	fsTypeEditable     = 0x0008 // bit 3
	eotVersion1        = 0x00010000
	eotVersion2        = 0x00020001
	eotVersion22       = 0x00020002
	sfntVersionTrue    = 0x00010000
	sfntVersionOTTO    = 0x4F54544F // "OTTO"
	sfntVersionAppleTT = 0x74727565 // "true"
)

// fontOpenOptions configures how openFont decodes and bounds a font stream.
type fontOpenOptions struct {
	obfuscated         bool
	key                [16]byte
	maxBytes           int64
	maxCompressedBytes int64
	maxHeadBytes       int64
}

func (o fontOpenOptions) limits() (maxBytes, maxCompressed, maxHead int64) {
	maxBytes = o.maxBytes
	if maxBytes <= 0 {
		maxBytes = maxFontBytes
	}
	maxCompressed = o.maxCompressedBytes
	if maxCompressed <= 0 {
		maxCompressed = maxCompressedFontBytes
	}
	maxHead = o.maxHeadBytes
	if maxHead <= 0 {
		maxHead = maxFontHeadBytes
	}
	return maxBytes, maxCompressed, maxHead
}

// openFont reads an embedded font part: a plain TrueType or OpenType font, an
// ECMA-376 Part 2 §14.2.9 GUID-XOR obfuscated font (ODTTF), or one wrapped in
// an Embedded OpenType header — plain, XOR-encrypted, or compressed with
// MicroType Express. It returns the font, streamed, with its file extension,
// once its structure is valid and its embedding permissions — both the EOT
// header's (when present) and the font's own OS/2 table's — allow it. A
// restricted, preview-and-print, bitmap-only, or ambiguous-license font is
// [fontRestricted]; a part in any other format, one that does not decompress,
// or one that fails validation is errBadFont.
func openFont(openStream func() (io.Reader, error), opts fontOpenOptions) (io.Reader, string, fontFate, error) {
	maxBytes, maxCompressed, maxHead := opts.limits()
	r, err := openStream()
	if err != nil {
		return nil, "", fontNotCarried, err
	}
	if opts.obfuscated {
		reopen := func() (io.Reader, error) {
			r2, err := openStream()
			if err != nil {
				return nil, err
			}
			return &odttfReader{r: r2, key: opts.key}, nil
		}
		return openSfnt(&odttfReader{r: r, key: opts.key}, reopen, opts)
	}
	head := make([]byte, eotFixedBytes)
	if _, err := io.ReadFull(r, head); err != nil {
		return nil, "", fontNotCarried, errBadFont
	}
	if isSfnt(head) {
		return openSfnt(io.MultiReader(bytes.NewReader(head), r), openStream, opts)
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
		dataSize <= 0 || headerSize < eotFixedBytes || headerSize > maxHead {
		return nil, "", fontNotCarried, errBadFont
	}
	if flags&eotFlagCompressed != 0 {
		if dataSize > maxCompressed {
			return nil, "", fontNotCarried, errBadFont
		}
	} else if dataSize > maxBytes {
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
		// side by side and the font's directory comes after its tables.
		// Compressed input is held to maxCompressed and decoded output to
		// maxBytes.
		compressed, err := io.ReadAll(io.LimitReader(data, maxCompressed))
		if err != nil {
			return nil, "", fontNotCarried, errBadFont
		}
		font, err := mtxutil.Decode(compressed, int(maxBytes))
		if err != nil {
			return nil, "", fontNotCarried, errBadFont
		}
		reopen := func() (io.Reader, error) {
			return bytes.NewReader(font), nil
		}
		return openSfnt(bytes.NewReader(font), reopen, opts)
	}
	reopen := func() (io.Reader, error) {
		r2, err := openStream()
		if err != nil {
			return nil, err
		}
		if _, err := io.CopyN(io.Discard, r2, headerSize); err != nil {
			return nil, errBadFont
		}
		d := io.LimitReader(r2, dataSize)
		if flags&eotFlagXOREncrypt != 0 {
			d = xorReader{r: d, key: eotXORKey}
		}
		return d, nil
	}
	return openSfnt(data, reopen, opts)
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

// openSfnt validates a TrueType or OpenType font's table directory and checks
// its OS/2 fsType, returning the whole font, streamed, once fsType allows it.
// When OS/2 lies past maxHead, it discards forward without buffering to check
// fsType and then calls reopen to stream from byte 0.
func openSfnt(r io.Reader, reopen func() (io.Reader, error), opts fontOpenOptions) (io.Reader, string, fontFate, error) {
	maxBytes, _, maxHead := opts.limits()
	head := make([]byte, sfntTableDirBytes)
	if _, err := io.ReadFull(r, head); err != nil || !isSfnt(head) {
		return nil, "", fontNotCarried, errBadFont
	}
	tables := int(binary.BigEndian.Uint16(head[4:6]))
	if tables == 0 || tables > sfntMaxTables {
		return nil, "", fontNotCarried, errBadFont
	}
	head = append(head, make([]byte, tables*sfntTableRecBytes)...)
	if _, err := io.ReadFull(r, head[sfntTableDirBytes:]); err != nil {
		return nil, "", fontNotCarried, errBadFont
	}
	ext, os2End, err := parseSfntDirectory(head, maxBytes)
	if err != nil {
		return nil, "", fontNotCarried, err
	}
	if os2End <= maxHead {
		var buf bytes.Buffer
		buf.Write(head)
		if _, err := io.CopyN(&buf, r, os2End-int64(len(head))); err != nil {
			return nil, "", fontNotCarried, errBadFont
		}
		grown := buf.Bytes()
		if !embeddingAllowed(binary.BigEndian.Uint16(grown[os2End-2:])) {
			return nil, "", fontRestricted, nil
		}
		return io.MultiReader(bytes.NewReader(grown), r), ext, fontStored, nil
	}
	if reopen == nil {
		return nil, "", fontNotCarried, errBadFont
	}
	skip := (os2End - 2) - int64(len(head))
	if _, err := io.CopyN(io.Discard, r, skip); err != nil {
		return nil, "", fontNotCarried, errBadFont
	}
	var fsBuf [2]byte
	if _, err := io.ReadFull(r, fsBuf[:]); err != nil {
		return nil, "", fontNotCarried, errBadFont
	}
	if !embeddingAllowed(binary.BigEndian.Uint16(fsBuf[:])) {
		return nil, "", fontRestricted, nil
	}
	r2, err := reopen()
	if err != nil {
		return nil, "", fontNotCarried, err
	}
	return r2, ext, fontStored, nil
}

// embeddingAllowed reads an OS/2 fsType and allows only what lets the font be
// used to edit the deck: installable (0x0000) or editable (0x0008), with
// optional no-subsetting (0x0100) and outlines. Restricted, preview-and-print,
// bitmap-only, multi-bit usage combinations (such as 0x000A), and reserved
// bits (0x0001, 0x00F0, 0xFC00) are refused so Quark fails closed whenever a
// font's license is restrictive or unclear.
func embeddingAllowed(fsType uint16) bool {
	if fsType&(fsTypeReservedMask|fsTypeBitmapOnly) != 0 {
		return false
	}
	usage := fsType & fsTypeUsageMask
	return usage == 0 || usage == fsTypeEditable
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
