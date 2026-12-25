package pptxutil

// cspell:ignore fntdata odttf obfuscatedFont sfnt OTTO glyf loca hhea maxp cmap

import (
	"cmp"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"io"
	"math"
	"math/bits"
	"path"
	"slices"
	"strings"
)

// obfuscatedFontContentType is the OPC content type for ECMA-376 Part 2
// §14.2.9 GUID-XOR obfuscated fonts.
const obfuscatedFontContentType = "application/vnd.openxmlformats-officedocument.obfuscatedfont"

// contentTypes maps OPC part names and file extensions from [Content_Types].xml
// to lowercased media types.
type contentTypes struct {
	defaults  map[string]string
	overrides map[string]string
}

// readContentTypes parses [Content_Types].xml once per import. A package
// without one returns an empty table rather than an error.
func (im *importer) readContentTypes() (*contentTypes, error) {
	if im.types != nil {
		return im.types, nil
	}
	ct := &contentTypes{
		defaults:  map[string]string{},
		overrides: map[string]string{},
	}
	if !im.a.Has("[Content_Types].xml") {
		im.types = ct
		return ct, nil
	}
	var doc xContentTypes
	if err := decodeXML(im.a, "[Content_Types].xml", &doc); err != nil {
		return nil, err
	}
	normalizeType := func(s string) string {
		if semi := strings.IndexByte(s, ';'); semi >= 0 {
			s = s[:semi]
		}
		return strings.ToLower(strings.TrimSpace(s))
	}
	for _, d := range doc.Defaults {
		ext := strings.ToLower(strings.TrimPrefix(strings.TrimSpace(d.Extension), "."))
		if ext != "" {
			ct.defaults[ext] = normalizeType(d.ContentType)
		}
	}
	for _, o := range doc.Overrides {
		part := strings.ToLower(strings.TrimPrefix(strings.TrimSpace(o.PartName), "/"))
		if part != "" {
			ct.overrides[part] = normalizeType(o.ContentType)
		}
	}
	im.types = ct
	return ct, nil
}

// of returns the OPC media type declared for part, checking exact overrides
// before extension defaults.
func (ct *contentTypes) of(part string) string {
	if ct == nil {
		return ""
	}
	key := strings.ToLower(strings.TrimPrefix(part, "/"))
	if t, ok := ct.overrides[key]; ok {
		return t
	}
	ext := strings.ToLower(strings.TrimPrefix(path.Ext(part), "."))
	if ext != "" {
		return ct.defaults[ext]
	}
	return ""
}

// isObfuscatedFont reports whether [Content_Types].xml declares part as an
// ECMA-376 obfuscated font.
func (ct *contentTypes) isObfuscatedFont(part string) bool {
	return ct.of(part) == obfuscatedFontContentType
}

// fontObfuscationKey decides whether part is GUID-XOR obfuscated (per
// [Content_Types].xml, its .odttf extension, or a fallback fontKey attribute)
// and resolves the 16-byte reversed-GUID key. When obfuscated is true and ok
// is false, the part was declared obfuscated but carried no valid GUID.
func fontObfuscationKey(part, fontKey string, ct *contentTypes) (key [16]byte, obfuscated, ok bool) {
	isOdttf := strings.EqualFold(path.Ext(part), ".odttf")
	isCT := ct != nil && ct.isObfuscatedFont(part)
	hasKey := strings.TrimSpace(fontKey) != ""
	if !isCT && !isOdttf && !hasKey {
		return key, false, true
	}
	base := path.Base(part)
	stem := strings.TrimSuffix(base, path.Ext(base))
	if k, valid := parseFontGUID(stem); valid {
		return k, true, true
	}
	if k, valid := parseFontGUID(fontKey); valid {
		return k, true, true
	}
	return key, true, false
}

// parseFontGUID parses an ECMA-376 font obfuscation GUID (with or without
// surrounding braces, 8-4-4-4-12 hyphenated or 32 plain hex digits) and
// returns the 16-byte XOR key in reversed byte order per ECMA-376 Part 2
// §14.2.9.
func parseFontGUID(s string) ([16]byte, bool) {
	var key [16]byte
	s = strings.TrimSpace(s)
	if strings.HasPrefix(s, "{") && strings.HasSuffix(s, "}") {
		s = s[1 : len(s)-1]
	}
	var hexStr string
	switch len(s) {
	case 32:
		hexStr = s
	case 36:
		if s[8] != '-' || s[13] != '-' || s[18] != '-' || s[23] != '-' {
			return key, false
		}
		hexStr = s[0:8] + s[9:13] + s[14:18] + s[19:23] + s[24:36]
	default:
		return key, false
	}
	var raw [16]byte
	if _, err := hex.Decode(raw[:], []byte(hexStr)); err != nil {
		return key, false
	}
	for i := range 16 {
		key[i] = raw[15-i]
	}
	return key, true
}

// odttfReader deobfuscates an ECMA-376 Part 2 §14.2.9 font stream on the fly
// by XORing bytes 0..15 and 16..31 with the reversed 16-byte GUID key and
// leaving bytes 32..EOF untouched.
type odttfReader struct {
	r   io.Reader
	key [16]byte
	pos int
}

func (o *odttfReader) Read(p []byte) (int, error) {
	n, err := o.r.Read(p)
	if o.pos < 32 {
		end := min(n, 32-o.pos)
		for i := range end {
			p[i] ^= o.key[(o.pos+i)&15]
		}
		o.pos += end
	}
	return n, err
}

// parseSfntDirectory validates a TrueType or OpenType font's offset table and
// table directory before any table data is read or streamed:
//   - sfnt magic (0x00010000, "true", or "OTTO")
//   - table count in 1..sfntMaxTables with matching searchRange, entrySelector,
//     and rangeShift
//   - unique 4-byte printable ASCII table tags
//   - every table's [offset, offset+length) starts at or after the directory,
//     does not overflow uint32, and does not overlap any other table; one
//     that ends past maxBytes is [ErrTooLarge]
//   - required core tables (head, hhea, maxp, cmap, OS/2 with >= 10 bytes;
//     glyf+loca for TrueType or CFF /CFF2 for OTTO) are present
//
// It returns the file extension ("ttf" or "otf") and the byte offset
// immediately past the OS/2 table's fsType field.
func parseSfntDirectory(head []byte, maxBytes int64) (ext string, os2End int64, err error) {
	if maxBytes <= 0 || len(head) < sfntTableDirBytes {
		return "", 0, errBadFont
	}
	version := binary.BigEndian.Uint32(head[0:4])
	ext = "ttf"
	switch version {
	case sfntVersionTrue, sfntVersionAppleTT:
	case sfntVersionOTTO:
		ext = "otf"
	default:
		return "", 0, errBadFont
	}
	tables := int(binary.BigEndian.Uint16(head[4:6]))
	if tables == 0 || tables > sfntMaxTables || len(head) != sfntTableDirBytes+tables*sfntTableRecBytes {
		return "", 0, errBadFont
	}
	searchRange := binary.BigEndian.Uint16(head[6:8])
	entrySelector := binary.BigEndian.Uint16(head[8:10])
	rangeShift := binary.BigEndian.Uint16(head[10:12])
	entrySel := uint16(bits.Len(uint(tables)) - 1)
	wantSearchRange := uint16(1<<entrySel) * sfntTableRecBytes
	wantRangeShift := uint16(tables)*sfntTableRecBytes - wantSearchRange
	if searchRange != wantSearchRange || entrySelector != entrySel || rangeShift != wantRangeShift {
		return "", 0, errBadFont
	}

	headerEnd := uint64(len(head))
	type tableSpan struct {
		start, end uint64
	}
	spans := make([]tableSpan, 0, tables)
	seen := make(map[string]struct{}, tables)
	os2End = -1

	for i := range tables {
		rec := head[sfntTableDirBytes+i*sfntTableRecBytes:]
		for _, b := range rec[0:4] {
			if b < 0x20 || b > 0x7E {
				return "", 0, errBadFont
			}
		}
		tag := string(rec[0:4])
		if _, dup := seen[tag]; dup {
			return "", 0, errBadFont
		}
		seen[tag] = struct{}{}

		off := uint64(binary.BigEndian.Uint32(rec[8:12]))
		length := uint64(binary.BigEndian.Uint32(rec[12:16]))
		end := off + length
		if off < headerEnd || end > math.MaxUint32 {
			return "", 0, errBadFont
		}
		if end > uint64(maxBytes) {
			return "", 0, ErrTooLarge
		}
		spans = append(spans, tableSpan{start: off, end: end})
		if tag == "OS/2" {
			if length < os2FsTypeOffset+2 {
				return "", 0, errBadFont
			}
			os2End = int64(off) + os2FsTypeOffset + 2
		}
	}

	slices.SortFunc(spans, func(a, b tableSpan) int {
		if a.start != b.start {
			return cmp.Compare(a.start, b.start)
		}
		return cmp.Compare(a.end, b.end)
	})
	for i := 1; i < len(spans); i++ {
		if spans[i].start < spans[i-1].end {
			return "", 0, errBadFont
		}
	}

	for _, req := range []string{"head", "hhea", "maxp", "cmap", "OS/2"} {
		if _, ok := seen[req]; !ok {
			return "", 0, errBadFont
		}
	}
	if version == sfntVersionOTTO {
		_, hasCFF := seen["CFF "]
		_, hasCFF2 := seen["CFF2"]
		if !hasCFF && !hasCFF2 {
			return "", 0, errBadFont
		}
	} else {
		_, hasGlyf := seen["glyf"]
		_, hasLoca := seen["loca"]
		if !hasGlyf || !hasLoca {
			return "", 0, errBadFont
		}
	}
	if os2End < int64(headerEnd)+os2FsTypeOffset+2 {
		return "", 0, errBadFont
	}
	return ext, os2End, nil
}

// errCaptureReader records the first non-EOF error from r so a package or
// part budget error stays visible even when a consumer wraps or discards it.
type errCaptureReader struct {
	r   io.Reader
	err *error
}

func (e *errCaptureReader) Read(p []byte) (int, error) {
	n, err := e.r.Read(p)
	if err != nil && *e.err == nil && !errors.Is(err, io.EOF) && !errors.Is(err, io.ErrUnexpectedEOF) {
		*e.err = err
	}
	return n, err
}

// limitErrReader passes up to remaining bytes from r and fails with
// [ErrTooLarge] if r yields any byte past that cap.
type limitErrReader struct {
	r         io.Reader
	remaining int64
	exceeded  bool
}

func (l *limitErrReader) Read(p []byte) (int, error) {
	if l.remaining <= 0 {
		var probe [1]byte
		n, err := l.r.Read(probe[:])
		if n > 0 {
			l.exceeded = true
			return 0, ErrTooLarge
		}
		return 0, err
	}
	if int64(len(p)) > l.remaining {
		p = p[:l.remaining]
	}
	n, err := l.r.Read(p)
	l.remaining -= int64(n)
	return n, err
}
