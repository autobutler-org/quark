package photorenderutil

import (
	"bufio"
	"bytes"
	"encoding/binary"
	"io"
)

// jpegMetadata reads the segments of a JPEG worth keeping on its edited
// version: JFIF, EXIF, the ICC color profile, and comments. XMP is left out,
// because a motion photo's XMP points at a video the new file does not
// carry, and so are the multi-picture index (whose extra images follow the
// old encoding) and Adobe's color transform, which describe the old
// encoding. The EXIF is scrubbed of the pictures it carries of the photo as
// it was. It reads up to the first scan, and keeps at most maxMetadataBytes.
func jpegMetadata(r io.Reader) ([]byte, error) {
	br := bufio.NewReader(r)
	var soi [2]byte
	if _, err := io.ReadFull(br, soi[:]); err != nil || soi != [2]byte{0xff, 0xd8} {
		return nil, nil
	}
	var out bytes.Buffer
	for {
		b, err := br.ReadByte()
		if err != nil {
			return out.Bytes(), nil
		}
		if b != 0xff {
			continue
		}
		marker, err := br.ReadByte()
		for err == nil && marker == 0xff {
			marker, err = br.ReadByte()
		}
		if err != nil || marker == 0xda || marker == 0xd9 {
			return out.Bytes(), nil
		}
		if marker == 0x01 || (marker >= 0xd0 && marker <= 0xd8) {
			continue
		}
		var lenBuf [2]byte
		if _, err := io.ReadFull(br, lenBuf[:]); err != nil {
			return out.Bytes(), nil
		}
		n := int(binary.BigEndian.Uint16(lenBuf[:])) - 2
		if n < 0 {
			return out.Bytes(), nil
		}
		payload := make([]byte, n)
		if _, err := io.ReadFull(br, payload); err != nil {
			return out.Bytes(), nil
		}
		if !keepSegment(marker, payload) || out.Len()+n+4 > maxMetadataBytes {
			continue
		}
		if marker == 0xe1 {
			scrubExif(payload[len(exifHeader):])
		}
		out.Write([]byte{0xff, marker})
		out.Write(lenBuf[:])
		out.Write(payload)
	}
}

// exifHeader opens an APP1 segment that holds EXIF.
const exifHeader = "Exif\x00\x00"

// keepSegment reports whether a JPEG segment is metadata the edited photo
// keeps.
func keepSegment(marker byte, payload []byte) bool {
	switch marker {
	case 0xe0:
		return bytes.HasPrefix(payload, []byte("JFIF\x00"))
	case 0xe1:
		return bytes.HasPrefix(payload, []byte(exifHeader))
	case 0xe2:
		return bytes.HasPrefix(payload, []byte("ICC_PROFILE\x00"))
	case 0xfe:
		return true
	}
	return false
}

// EXIF tags scrubExif reads.
const (
	tagExifIFD         = 0x8769
	tagMakerNote       = 0x927c
	tagThumbnailOffset = 0x0201
	tagThumbnailLength = 0x0202
	tagStripOffsets    = 0x0111
	tagStripByteCounts = 0x0117
)

// scrubExif blanks, in place, the pictures an EXIF block (a TIFF structure)
// carries of the photo as it was: the thumbnail in IFD1, which is unlinked,
// and the maker note, where cameras keep a preview of their own. Left in,
// they would show what an edit removed, such as a blurred face. Everything
// else, the date taken and the orientation among it, is kept. A block it
// cannot follow is left as it is past the point it stopped.
func scrubExif(tiff []byte) {
	if len(tiff) < 8 {
		return
	}
	var order binary.ByteOrder
	switch string(tiff[:2]) {
	case "II":
		order = binary.LittleEndian
	case "MM":
		order = binary.BigEndian
	default:
		return
	}
	ifd0 := int(order.Uint32(tiff[4:8]))
	entries, next, ok := readIFD(tiff, order, ifd0)
	if !ok {
		return
	}
	for _, e := range entries {
		if e.tag != tagExifIFD {
			continue
		}
		exif, _, ok := readIFD(tiff, order, int(e.value))
		if !ok {
			continue
		}
		for _, x := range exif {
			if x.tag == tagMakerNote && x.count > 4 {
				blank(tiff, int(x.value), int(x.count))
			}
		}
	}
	ifd1 := int(order.Uint32(tiff[next : next+4]))
	if ifd1 == 0 {
		return
	}
	thumb, _, ok := readIFD(tiff, order, ifd1)
	if ok {
		values := map[uint16]uint32{}
		for _, e := range thumb {
			if e.count == 1 {
				values[e.tag] = e.value
			}
		}
		blank(tiff, int(values[tagThumbnailOffset]), int(values[tagThumbnailLength]))
		blank(tiff, int(values[tagStripOffsets]), int(values[tagStripByteCounts]))
	}
	order.PutUint32(tiff[next:next+4], 0)
}

// ifdEntry is one entry of a TIFF directory. value is the entry's value when
// it fits in four bytes, and the offset of its data otherwise.
type ifdEntry struct {
	tag   uint16
	count uint32
	value uint32
}

// readIFD reads the directory at off, and where the offset of the next one
// is stored.
func readIFD(tiff []byte, order binary.ByteOrder, off int) (entries []ifdEntry, next int, ok bool) {
	if off < 8 || off+2 > len(tiff) {
		return nil, 0, false
	}
	n := int(order.Uint16(tiff[off : off+2]))
	next = off + 2 + 12*n
	if next+4 > len(tiff) {
		return nil, 0, false
	}
	for i := range n {
		e := tiff[off+2+12*i:]
		typ := order.Uint16(e[2:4])
		count := order.Uint32(e[4:8])
		value := order.Uint32(e[8:12])
		if typ == 3 && count == 1 {
			// A SHORT is stored in the first two bytes of the value field.
			value = uint32(order.Uint16(e[8:10]))
		}
		entries = append(entries, ifdEntry{tag: order.Uint16(e[0:2]), count: count, value: value})
	}
	return entries, next, true
}

// blank zeroes n bytes of tiff from off, when they lie inside it.
func blank(tiff []byte, off, n int) {
	if off < 8 || n <= 0 || off > len(tiff) || n > len(tiff)-off {
		return
	}
	clear(tiff[off : off+n])
}

// spliceAfterSOI passes the first two bytes written, a JPEG's SOI marker,
// through to w, then writes insert, then everything else.
func spliceAfterSOI(w io.Writer, insert []byte) io.Writer {
	seen := 0
	return writerFunc(func(p []byte) (int, error) {
		if seen >= 2 || len(insert) == 0 {
			seen += len(p)
			return w.Write(p)
		}
		head := min(2-seen, len(p))
		if _, err := w.Write(p[:head]); err != nil {
			return 0, err
		}
		seen += head
		if seen == 2 {
			if _, err := w.Write(insert); err != nil {
				return head, err
			}
		}
		n, err := w.Write(p[head:])
		seen += n
		return head + n, err
	})
}

// cspell:ignore photorenderutil photoretouchutil
