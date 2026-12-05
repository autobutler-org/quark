// cspell:words hdrgainmap hdrgm iinf infe tmap auxC iprp ipco MPF ftyp

package photoutil

import (
	"bytes"
	"encoding/binary"
	"io"
)

// Bounds on what [IsHDR] reads. None of them is a size a file declares: a
// file that asks for more is treated as holding no gain map.
const (
	// maxHDRImages bounds the images of a JPEG's Multi-Picture index looked
	// into, the primary included. A gain map is the second.
	maxHDRImages = 4
	// maxHDRSegmentBytes is the most a JPEG segment holds.
	maxHDRSegmentBytes = 1 << 16
	// maxHDRMetaBytes bounds the HEIF meta box read whole. An iPhone's is a few
	// tens of kilobytes, tile grid included.
	maxHDRMetaBytes = 4 << 20
)

// The markers a gain map leaves in a photo's metadata.
var (
	// ultraHDRNamespace is the XMP namespace of Android's Ultra HDR (Adobe's
	// gain map), written into the primary image and the gain map both.
	ultraHDRNamespace = []byte("http://ns.adobe.com/hdr-gain-map/1.0/")
	// ultraHDRVersion is the same note under its usual prefix, for a packet
	// that declares the namespace somewhere this read did not reach.
	ultraHDRVersion = []byte("hdrgm:Version")
	// gainMapItem is the newer Android container note naming a gain map among
	// the parts that follow the still.
	gainMapItem = []byte(`Item:Semantic="GainMap"`)
	// appleGainMapNamespace is the XMP namespace of the gain map an iPhone
	// writes after the primary image of a JPEG.
	appleGainMapNamespace = []byte("http://ns.apple.com/HDRGainMap/1.0/")
	// appleGainMapAux is the auxiliary image type an iPhone gives the gain map
	// in a HEIC.
	appleGainMapAux = []byte("urn:com:apple:photo:2020:aux:hdrgainmap")
	// isoGainMapSignature opens the APP2 segment of an ISO 21496-1 gain map,
	// in the primary image and the gain map both.
	isoGainMapSignature = []byte("urn:iso:std:iso:ts:21496:-1\x00")
	// mpfSignature opens the APP2 segment of a JPEG's Multi-Picture index.
	mpfSignature = []byte("MPF\x00")
)

// IsHDR reports whether the photo r, size bytes long, carries a gain map: a
// second image telling an HDR screen how much brighter each part of the photo
// should be. It recognizes Android's Ultra HDR, Apple's HDR gain map and the
// ISO 21496-1 gain map, in a JPEG and in a HEIC or AVIF.
//
// Only the metadata is read: the segments ahead of each JPEG image's data,
// or a HEIF's meta box, whatever the file's size. A file in any other format
// is not HDR, and an error is a failed read.
func IsHDR(r io.ReaderAt, size int64) (bool, error) {
	head := make([]byte, 12)
	if ok, err := readFullAt(r, head, 0, size); err != nil || !ok {
		return false, err
	}
	switch {
	case head[0] == 0xFF && head[1] == 0xD8:
		return jpegHasGainMap(r, size)
	case string(head[4:8]) == "ftyp":
		return heifHasGainMap(r, size)
	}
	return false, nil
}

// jpegHasGainMap looks for a gain map's note in the primary image of a JPEG,
// then in each further image its Multi-Picture index lists. An iPhone notes
// its gain map only on the gain map itself.
func jpegHasGainMap(r io.ReaderAt, size int64) (bool, error) {
	found, others, err := jpegImageNotesGainMap(r, 0, size)
	if err != nil || found {
		return found, err
	}
	for i, offset := range others {
		if i+1 >= maxHDRImages {
			break
		}
		found, _, err := jpegImageNotesGainMap(r, offset, size)
		if err != nil || found {
			return found, err
		}
	}
	return false, nil
}

// jpegImageNotesGainMap walks the segments ahead of the image data of the
// JPEG image starting at offset, and reports whether one notes a gain map.
// It also returns the offsets of the other images a Multi-Picture index in
// this image lists.
func jpegImageNotesGainMap(r io.ReaderAt, offset, size int64) (bool, []int64, error) {
	soi := make([]byte, 2)
	if ok, err := readFullAt(r, soi, offset, size); err != nil || !ok || soi[0] != 0xFF || soi[1] != 0xD8 {
		return false, nil, err
	}
	var others []int64
	pos := offset + 2
	header := make([]byte, 4)
	for range maxMotionSegments {
		ok, err := readFullAt(r, header, pos, size)
		if err != nil || !ok {
			return false, others, err
		}
		marker := header[1]
		// Start of scan: the image data follows, and no metadata after it.
		if header[0] != 0xFF || marker == 0xDA || marker == 0xD9 {
			return false, others, nil
		}
		length := int64(binary.BigEndian.Uint16(header[2:4]))
		if length < 2 {
			return false, others, nil
		}
		if (marker == 0xE1 || marker == 0xE2) && length-2 <= maxHDRSegmentBytes {
			payload := make([]byte, length-2)
			ok, err := readFullAt(r, payload, pos+4, size)
			if err != nil || !ok {
				return false, others, err
			}
			switch {
			case marker == 0xE1 && bytes.HasPrefix(payload, []byte(xmpSignature)):
				if xmpNotesGainMap(payload) {
					return true, others, nil
				}
			case bytes.HasPrefix(payload, isoGainMapSignature):
				return true, others, nil
			case bytes.HasPrefix(payload, mpfSignature):
				// The index's offsets count from the byte after its signature.
				others = mpfImageOffsets(payload[len(mpfSignature):], pos+4+int64(len(mpfSignature)))
			}
		}
		pos += 2 + length
	}
	return false, others, nil
}

// xmpNotesGainMap reports whether an XMP packet carries a gain map's note.
func xmpNotesGainMap(xmp []byte) bool {
	for _, marker := range [][]byte{ultraHDRNamespace, ultraHDRVersion, gainMapItem, appleGainMapNamespace} {
		if bytes.Contains(xmp, marker) {
			return true
		}
	}
	return false
}

// mpfImageOffsets reads a Multi-Picture index, the TIFF structure tiff that
// starts at base in the file, and returns where each image after the first
// starts. A malformed index lists none.
func mpfImageOffsets(tiff []byte, base int64) []int64 {
	if len(tiff) < 8 {
		return nil
	}
	var order binary.ByteOrder
	switch string(tiff[:2]) {
	case "II":
		order = binary.LittleEndian
	case "MM":
		order = binary.BigEndian
	default:
		return nil
	}
	ifd := int64(order.Uint32(tiff[4:8]))
	if ifd+2 > int64(len(tiff)) {
		return nil
	}
	count := int64(order.Uint16(tiff[ifd:]))
	for i := range count {
		entry := ifd + 2 + i*12
		if entry+12 > int64(len(tiff)) {
			return nil
		}
		// MPEntry: sixteen bytes per image, its offset the third word.
		if order.Uint16(tiff[entry:]) != 0xB002 {
			continue
		}
		n := int64(order.Uint32(tiff[entry+4:])) / 16
		at := int64(order.Uint32(tiff[entry+8:]))
		var offsets []int64
		for j := range min(n, maxHDRImages) {
			e := at + j*16
			if e+16 > int64(len(tiff)) {
				break
			}
			// The first image is the primary, at offset zero.
			if off := int64(order.Uint32(tiff[e+8:])); off > 0 {
				offsets = append(offsets, base+off)
			}
		}
		return offsets
	}
	return nil
}

// heifHasGainMap reads the meta box of a HEIC or AVIF and reports whether it
// holds a gain map: an iPhone's auxiliary image, or an ISO 21496-1 tone map
// item.
func heifHasGainMap(r io.ReaderAt, size int64) (bool, error) {
	offset := int64(0)
	header := make([]byte, 16)
	for range maxMotionSegments {
		ok, err := readFullAt(r, header[:8], offset, size)
		if err != nil || !ok {
			return false, err
		}
		boxSize := int64(binary.BigEndian.Uint32(header[:4]))
		headerSize := int64(8)
		switch boxSize {
		case 0:
			boxSize = size - offset
		case 1:
			ok, err := readFullAt(r, header[8:], offset+8, size)
			if err != nil || !ok {
				return false, err
			}
			boxSize = int64(binary.BigEndian.Uint64(header[8:]))
			headerSize = 16
		}
		if boxSize < headerSize || offset+boxSize > size {
			return false, nil
		}
		if string(header[4:8]) == "meta" {
			if boxSize-headerSize > maxHDRMetaBytes {
				return false, nil
			}
			meta := make([]byte, boxSize-headerSize)
			if ok, err := readFullAt(r, meta, offset+headerSize, size); err != nil || !ok {
				return false, err
			}
			return bytes.Contains(meta, appleGainMapAux) || hasToneMapItem(meta), nil
		}
		offset += boxSize
	}
	return false, nil
}

// hasToneMapItem reports whether a meta box lists an item of type tmap, the
// ISO 21496-1 gain map. Each item is an infe box: version 2 gives the item a
// 16-bit id and version 3 a 32-bit one, then a 16-bit protection index, then
// the item's type.
func hasToneMapItem(meta []byte) bool {
	for rest := meta; ; {
		i := bytes.Index(rest, []byte("infe"))
		if i < 0 {
			return false
		}
		box := rest[i+4:]
		rest = box
		if len(box) < 4 {
			return false
		}
		typeAt := 0
		switch box[0] {
		case 2:
			typeAt = 4 + 2 + 2
		case 3:
			typeAt = 4 + 4 + 2
		default:
			continue
		}
		if len(box) >= typeAt+4 && string(box[typeAt:typeAt+4]) == "tmap" {
			return true
		}
	}
}
