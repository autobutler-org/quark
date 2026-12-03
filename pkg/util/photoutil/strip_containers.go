package photoutil

// cspell:ignore IEND QKIL

import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"hash/crc32"
)

// JPEG segment payload prefixes the stripper rewrites.
var (
	jpegExifPrefix   = []byte("Exif\x00\x00")
	jpegXMPPrefix    = []byte("http://ns.adobe.com/xap/1.0/\x00")
	jpegExtXMPPrefix = []byte("http://ns.adobe.com/xmp/extension/\x00")
	jpegMPFPrefix    = []byte("MPF\x00")
)

// tagMPEntry is the MPF index tag listing the images in a multi-picture JPEG.
const tagMPEntry = 0xB002

// maxMPFImages bounds how many secondary images an MPF index may name.
const maxMPFImages = 16

// planJPEG walks the marker segments of the JPEG starting at base, up to its
// first scan, and plans the rewrite of every EXIF and XMP segment. At depth 0
// it follows the MPF index into the secondary images, which carry EXIF of
// their own.
func (p *stripPlanner) planJPEG(base int64, depth int) error {
	soi, err := p.read(base, 2)
	if err != nil {
		return err
	}
	if soi[0] != 0xFF || soi[1] != 0xD8 {
		return fmt.Errorf("no JPEG at %d", base)
	}
	pos := base + 2
	for {
		if err := p.step(); err != nil {
			return err
		}
		hdr, err := p.read(pos, 2)
		if err != nil {
			return err
		}
		if hdr[0] != 0xFF {
			return fmt.Errorf("no JPEG marker at %d", pos)
		}
		marker := hdr[1]
		switch {
		case marker == 0xFF: // fill byte
			pos++
			continue
		case marker == 0xD9, marker == 0xDA: // end of image, start of scan
			return nil
		case marker == 0x01, marker >= 0xD0 && marker <= 0xD7: // no length
			pos += 2
			continue
		}
		lenBytes, err := p.read(pos+2, 2)
		if err != nil {
			return err
		}
		segLen := int64(binary.BigEndian.Uint16(lenBytes))
		if segLen < 2 {
			return fmt.Errorf("JPEG segment at %d has length %d", pos, segLen)
		}
		dataOff, dataLen := pos+4, segLen-2
		pos += 2 + segLen
		if marker != 0xE1 && (marker != 0xE2 || depth > 0) {
			continue
		}
		data, err := p.read(dataOff, dataLen)
		if err != nil {
			return err
		}
		switch {
		case marker == 0xE2 && bytes.HasPrefix(data, jpegMPFPrefix):
			if err := p.planMPF(data[len(jpegMPFPrefix):], dataOff+int64(len(jpegMPFPrefix))); err != nil {
				return err
			}
		case marker != 0xE1:
		case bytes.HasPrefix(data, jpegExifPrefix):
			if p.stripTIFFBlock(data[len(jpegExifPrefix):]) {
				if err := p.set(dataOff, data); err != nil {
					return err
				}
			}
		case bytes.HasPrefix(data, jpegXMPPrefix), bytes.HasPrefix(data, jpegExtXMPPrefix):
			orig := bytes.Clone(data)
			blankXMP(data, p.opts)
			if !bytes.Equal(orig, data) {
				if err := p.set(dataOff, data); err != nil {
					return err
				}
			}
		}
	}
}

// planMPF plans the secondary images an MPF index lists. mp is the MP
// header's TIFF structure, which sits at base in the file; image offsets
// count from it. An index it cannot read is skipped: the primary image is
// stripped either way, and a secondary image it cannot find is one no viewer
// can find either.
func (p *stripPlanner) planMPF(mp []byte, base int64) error {
	t, off, err := newTIFFBlock(mp)
	if err != nil {
		return nil
	}
	entries, _, err := t.ifd(off)
	if err != nil {
		return nil
	}
	for _, e := range entries {
		if e.tag != tagMPEntry {
			continue
		}
		vOff, vLen, outOfLine, err := e.valueRange(t)
		if err != nil || !outOfLine || vLen%16 != 0 || vLen/16 > maxMPFImages {
			return nil
		}
		for i := uint32(0); i < vLen/16; i++ {
			imgOff := t.bo.Uint32(mp[vOff+16*i+8:])
			if imgOff == 0 { // the primary image
				continue
			}
			if err := p.planJPEG(base+int64(imgOff), 1); err != nil {
				return err
			}
		}
	}
	return nil
}

const pngSignature = "\x89PNG\r\n\x1a\n"

// pngDeadChunk is the type a PNG chunk is renamed to when it has to go whole:
// ancillary, private and safe to copy, so every reader skips it.
var pngDeadChunk = []byte("quKr")

// pngRawProfiles are the text keywords under which ImageMagick and exiftool
// write EXIF or XMP as hex text.
var pngRawProfiles = map[string]bool{
	"Raw profile type exif": true,
	"Raw profile type APP1": true,
	"Raw profile type xmp":  true,
}

// planPNG plans the rewrite of a PNG's eXIf chunk and its XMP. A chunk whose
// data changes gets its CRC rewritten. A chunk that cannot be rewritten in
// place goes whole: renamed to pngDeadChunk, its data zeroed.
func (p *stripPlanner) planPNG() error {
	for pos := int64(len(pngSignature)); pos+12 <= p.size; {
		if err := p.step(); err != nil {
			return err
		}
		hdr, err := p.read(pos, 8)
		if err != nil {
			return err
		}
		length := int64(binary.BigEndian.Uint32(hdr[:4]))
		typ := string(hdr[4:8])
		dataOff := pos + 8
		if dataOff+length+4 > p.size {
			return errors.New("PNG chunk runs past the end of the file")
		}
		if typ == "IEND" {
			return nil
		}
		chunkPos := pos
		pos = dataOff + length + 4
		if typ != "eXIf" && typ != "iTXt" && typ != "tEXt" && typ != "zTXt" {
			continue
		}
		if typ != "eXIf" {
			kw, err := p.read(dataOff, min(length, 80))
			if err != nil {
				return err
			}
			keyword, _, _ := bytes.Cut(kw, []byte{0})
			switch {
			case pngRawProfiles[string(keyword)]:
				p.killPNGChunk(chunkPos, length)
				continue
			case typ != "iTXt" || string(keyword) != "XML:com.adobe.xmp":
				continue
			}
		}
		if length > maxStripBytes/2 {
			p.killPNGChunk(chunkPos, length)
			continue
		}
		data, err := p.read(dataOff, length)
		if err != nil {
			return err
		}
		orig := bytes.Clone(data)
		if typ == "eXIf" {
			if !p.stripTIFFBlock(data) {
				continue
			}
		} else if !p.blankPNGText(data) {
			p.killPNGChunk(chunkPos, length)
			continue
		}
		if bytes.Equal(orig, data) {
			continue
		}
		crc := crc32.NewIEEE()
		crc.Write(hdr[4:8])
		crc.Write(data)
		if err := p.set(dataOff, append(data, crc.Sum(nil)...)); err != nil {
			return err
		}
	}
	return nil
}

// blankPNGText blanks the XMP an iTXt chunk holds, in place. It returns false
// when the text is compressed, which cannot be rewritten at the same length.
func (p *stripPlanner) blankPNGText(data []byte) bool {
	// keyword \0 compression-flag compression-method language \0 translated \0 text
	_, rest, ok := bytes.Cut(data, []byte{0})
	if !ok || len(rest) < 2 || rest[0] != 0 {
		return false
	}
	_, rest, ok = bytes.Cut(rest[2:], []byte{0})
	if !ok {
		return false
	}
	_, text, ok := bytes.Cut(rest, []byte{0})
	if !ok {
		return false
	}
	blankXMP(text, p.opts)
	return true
}

// killPNGChunk renames the chunk at pos to pngDeadChunk and zeroes its data,
// writing the CRC the zeroed chunk needs.
func (p *stripPlanner) killPNGChunk(pos, length int64) {
	crc := crc32.Update(0, crc32.IEEETable, pngDeadChunk)
	zeros := make([]byte, 4096)
	for left := length; left > 0; left -= int64(len(zeros)) {
		crc = crc32.Update(crc, crc32.IEEETable, zeros[:min(left, int64(len(zeros)))])
	}
	p.patches = append(p.patches, patch{off: pos + 4, data: pngDeadChunk})
	p.zero(pos+8, length)
	p.patches = append(p.patches, patch{off: pos + 8 + length, data: binary.BigEndian.AppendUint32(nil, crc)})
}

// webpDeadChunk is the FourCC a WebP chunk is renamed to when it has to go
// whole. Readers skip chunks they do not know.
var webpDeadChunk = []byte("QKIL")

// planWebP plans the rewrite of a WebP's EXIF and XMP chunks.
func (p *stripPlanner) planWebP() error {
	for pos := int64(12); pos+8 <= p.size; {
		if err := p.step(); err != nil {
			return err
		}
		hdr, err := p.read(pos, 8)
		if err != nil {
			return err
		}
		length := int64(binary.LittleEndian.Uint32(hdr[4:8]))
		typ := string(hdr[:4])
		dataOff := pos + 8
		if dataOff+length > p.size {
			return errors.New("WebP chunk runs past the end of the file")
		}
		chunkPos := pos
		pos = dataOff + length + length%2
		if typ != "EXIF" && typ != "XMP " {
			continue
		}
		if length > maxStripBytes/2 {
			p.patches = append(p.patches, patch{off: chunkPos, data: webpDeadChunk})
			p.zero(dataOff, length)
			continue
		}
		data, err := p.read(dataOff, length)
		if err != nil {
			return err
		}
		orig := bytes.Clone(data)
		if typ == "EXIF" {
			// Some writers put JPEG's "Exif\0\0" in front of the TIFF header.
			p.stripTIFFBlock(bytes.TrimPrefix(data, jpegExifPrefix))
		} else {
			blankXMP(data, p.opts)
		}
		if !bytes.Equal(orig, data) {
			if err := p.set(dataOff, data); err != nil {
				return err
			}
		}
	}
	return nil
}
