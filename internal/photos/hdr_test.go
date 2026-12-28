// cspell:words hdrgainmap hdrgm iinf infe tmap auxC iprp ipco ftyp MPF xmpmeta avif

package photos_test

import (
	"bytes"
	"encoding/binary"
	"testing"

	"github.com/autobutler-org/quark/internal/photos"
)

// segment is one JPEG marker segment.
func segment(marker byte, payload []byte) []byte {
	out := []byte{0xFF, marker, 0, 0}
	binary.BigEndian.PutUint16(out[2:], uint16(len(payload)+2))
	return append(out, payload...)
}

// afterSOI puts segments into a JPEG straight after its start-of-image
// marker, where a camera writes its metadata.
func afterSOI(jpeg []byte, segments ...[]byte) []byte {
	out := append([]byte{}, jpeg[:2]...)
	for _, s := range segments {
		out = append(out, s...)
	}
	return append(out, jpeg[2:]...)
}

// isoGainMapSegment is the APP2 segment of an ISO 21496-1 gain map.
func isoGainMapSegment() []byte {
	return segment(0xE2, append([]byte("urn:iso:std:iso:ts:21496:-1\x00"), 0, 0, 0, 0))
}

// xmpSegment is an APP1 segment holding an XMP packet whose description
// carries attrs.
func xmpSegment(attrs string) []byte {
	return segment(0xE1, []byte("http://ns.adobe.com/xap/1.0/\x00"+
		`<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF><rdf:Description `+attrs+`/></rdf:RDF></x:xmpmeta>`))
}

// withSecondImage writes the layout a phone uses for a gain map in a JPEG:
// the primary image, an APP2 Multi-Picture index right after its
// start-of-image marker listing the second image, and the second image
// appended after it. primarySegments go in after the index.
func withSecondImage(primary, second []byte, primarySegments ...[]byte) []byte {
	const indexLen = 4 + 4 + 8 + 2 + 12 + 4 + 32 // segment header, "MPF\0", TIFF header, IFD, entries
	rest := afterSOI(primary, primarySegments...)
	primaryLen := len(rest) + indexLen
	// Offsets count from the TIFF header, right after "MPF\0".
	tiffStart := 2 + 4 + 4
	tiff := []byte("MM\x00\x2a")
	tiff = binary.BigEndian.AppendUint32(tiff, 8)
	tiff = binary.BigEndian.AppendUint16(tiff, 1)
	tiff = binary.BigEndian.AppendUint16(tiff, 0xB002)
	tiff = binary.BigEndian.AppendUint16(tiff, 7)
	tiff = binary.BigEndian.AppendUint32(tiff, 32)
	tiff = binary.BigEndian.AppendUint32(tiff, 8+2+12+4)
	tiff = binary.BigEndian.AppendUint32(tiff, 0)
	for _, image := range []struct{ size, offset int }{
		{primaryLen, 0}, {len(second), primaryLen - tiffStart},
	} {
		tiff = binary.BigEndian.AppendUint32(tiff, 0)
		tiff = binary.BigEndian.AppendUint32(tiff, uint32(image.size))
		tiff = binary.BigEndian.AppendUint32(tiff, uint32(image.offset))
		tiff = binary.BigEndian.AppendUint32(tiff, 0)
	}
	index := segment(0xE2, append([]byte("MPF\x00"), tiff...))
	if len(index) != indexLen {
		panic("the Multi-Picture index is not the length the offsets assume")
	}
	out := append([]byte{}, rest[:2]...)
	out = append(out, index...)
	out = append(out, rest[2:]...)
	return append(out, second...)
}

// heif is a HEIC or AVIF whose meta box holds meta.
func heif(brand string, meta []byte) []byte {
	out := box("ftyp", []byte(brand+"\x00\x00\x00\x00mif1"+brand))
	out = append(out, box("meta", meta)...)
	return append(out, box("mdat", make([]byte, 256))...)
}

// appleHEICMeta is the meta box of an iPhone HEIC: its gain map is an
// auxiliary image whose auxC property names Apple's HDR gain map type.
func appleHEICMeta() []byte {
	auxC := box("auxC", append([]byte{0, 0, 0, 0}, "urn:com:apple:photo:2020:aux:hdrgainmap\x00"...))
	return append([]byte{0, 0, 0, 0}, box("iprp", box("ipco", auxC))...)
}

// infe is an item info entry of the given version and item type.
func infe(version byte, itemType string) []byte {
	payload := []byte{version, 0, 0, 0}
	if version == 3 {
		payload = append(payload, 0, 0, 0, 2)
	} else {
		payload = append(payload, 0, 2)
	}
	payload = append(payload, 0, 0)
	payload = append(payload, itemType...)
	return box("infe", append(payload, 0))
}

// isoHEIFMeta is the meta box of a HEIF with the listed items.
func isoHEIFMeta(items ...[]byte) []byte {
	iinf := []byte{0, 0, 0, 0, 0, byte(len(items))}
	for _, item := range items {
		iinf = append(iinf, item...)
	}
	return append([]byte{0, 0, 0, 0}, box("iinf", iinf)...)
}

// TestIsHDR: each gain map layout a phone or editor writes is recognized, and
// a photo without one, or whose metadata is damaged, is not.
func TestIsHDR(t *testing.T) {
	t.Parallel()
	still := photoJPEG(t, 1)
	gainMap := photoJPEG(t, 2)
	ultraHDRPrimary := xmpSegment(`xmlns:hdrgm="http://ns.adobe.com/hdr-gain-map/1.0/" hdrgm:Version="1.0"`)
	ultraHDRGainMap := afterSOI(gainMap, xmpSegment(`xmlns:hdrgm="http://ns.adobe.com/hdr-gain-map/1.0/" hdrgm:Version="1.0" hdrgm:GainMapMax="2.3"`))
	appleGainMap := afterSOI(gainMap, xmpSegment(`xmlns:HDRGainMap="http://ns.apple.com/HDRGainMap/1.0/" HDRGainMap:HDRGainMapVersion="65536"`))
	cut := withSecondImage(still, appleGainMap)
	cut = cut[:len(cut)-len(appleGainMap)+10]

	cases := []struct {
		name string
		data []byte
		want bool
	}{
		{name: "Pixel Ultra HDR JPEG", data: withSecondImage(still, ultraHDRGainMap, ultraHDRPrimary), want: true},
		{name: "Ultra HDR noted only on the gain map", data: withSecondImage(still, ultraHDRGainMap), want: true},
		{name: "Ultra HDR motion photo, container note", data: containerJPEG(still, motionClip(t), gainMap), want: true},
		{name: "iPhone JPEG, Apple gain map", data: withSecondImage(still, appleGainMap), want: true},
		{name: "ISO 21496-1 JPEG", data: withSecondImage(still, afterSOI(gainMap, isoGainMapSegment()), isoGainMapSegment()), want: true},
		{name: "ISO 21496-1 noted only on the gain map", data: withSecondImage(still, afterSOI(gainMap, isoGainMapSegment())), want: true},
		{name: "iPhone HEIC, Apple gain map", data: heif("heic", appleHEICMeta()), want: true},
		{name: "ISO 21496-1 HEIC", data: heif("heic", isoHEIFMeta(infe(2, "hvc1"), infe(2, "tmap"))), want: true},
		{name: "ISO 21496-1 AVIF, 32-bit item ids", data: heif("avif", isoHEIFMeta(infe(3, "av01"), infe(3, "tmap"))), want: true},
		{name: "plain JPEG", data: still},
		{name: "JPEG with other XMP", data: afterSOI(still, xmpSegment(`xmp:Rating="5"`))},
		{name: "motion photo without a gain map", data: containerJPEG(still, motionClip(t), nil)},
		{name: "JPEG with a plain second image", data: withSecondImage(still, gainMap)},
		{name: "second image cut off", data: cut},
		{name: "plain HEIC", data: heif("heic", isoHEIFMeta(infe(2, "hvc1"), infe(2, "Exif")))},
		{name: "PNG", data: []byte("\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR")},
		{name: "empty", data: nil},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got, err := photos.IsHDR(bytes.NewReader(tc.data), int64(len(tc.data)))
			if err != nil {
				t.Fatal(err)
			}
			if got != tc.want {
				t.Fatalf("IsHDR = %v, want %v", got, tc.want)
			}
		})
	}
}

// TestMetadata_HDR: the photo's metadata says HDR for a photo carrying a gain
// map and not for a plain one, read from files in a library (#4193).
func TestMetadata_HDR(t *testing.T) {
	t.Parallel()
	ultraHDR := withSecondImage(photoJPEG(t, 1),
		afterSOI(photoJPEG(t, 2), xmpSegment(`xmlns:hdrgm="http://ns.adobe.com/hdr-gain-map/1.0/" hdrgm:Version="1.0"`)))
	params := backfillLibrary(t, map[string][]byte{
		"trip/PXL_1.jpg": ultraHDR, "trip/plain.jpg": photoJPEG(t, 3),
	})
	for relPath, want := range map[string]bool{"trip/PXL_1.jpg": true, "trip/plain.jpg": false} {
		result, err := photos.Metadata(photos.MetadataParams{
			Ctx: params.Ctx, Queries: params.Queries, Registry: params.Registry, Serial: "USB-PHOTOS", RelPath: relPath,
		})
		if err != nil {
			t.Fatal(err)
		}
		if len(result.SoftErrors) > 0 {
			t.Fatalf("soft errors for %s: %v", relPath, result.SoftErrors)
		}
		if result.Width == 0 {
			t.Fatalf("%s: the still was not read", relPath)
		}
		if result.HDR != want {
			t.Fatalf("%s: HDR = %v, want %v", relPath, result.HDR, want)
		}
	}
}
