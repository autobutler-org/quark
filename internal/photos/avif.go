package photos

// cspell:ignore irot imir ftyp avis gav1d

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"image"
	"io"

	"github.com/gen2brain/gav1d/avif"
)

// maxBufferedAVIFBytes is the largest AVIF read from a stream that cannot be
// read at an offset, which the decoder needs. A 48 MP phone photo is a few
// megabytes of AVIF; anything near this is not a photo.
const maxBufferedAVIFBytes = 64 << 20

// avifSniffBytes is how much of a file's start is read to tell an AVIF: the
// ftyp box, which names avif or avis among its first dozen brands.
const avifSniffBytes = 64

// isAVIFHeader reports whether head, the start of a file, is the ftyp box of
// an AVIF: avif (a still) or avis (a sequence) as its major brand or one of
// the compatible brands within head. Some encoders name mif1 as the major
// brand and avif only as compatible.
func isAVIFHeader(head []byte) bool {
	if len(head) < 12 || string(head[4:8]) != "ftyp" {
		return false
	}
	end := min(int(binary.BigEndian.Uint32(head[:4])), len(head))
	// The major brand is at 8, the minor version at 12, compatible brands
	// from 16.
	for at := 8; at+4 <= end; at += 4 {
		if at == 12 {
			continue
		}
		switch string(head[at : at+4]) {
		case "avif", "avis":
			return true
		}
	}
	return false
}

// isAVIFAt reports whether section holds an AVIF.
func isAVIFAt(section *io.SectionReader) bool {
	head := make([]byte, avifSniffBytes)
	n, _ := section.ReadAt(head, 0)
	return isAVIFHeader(head[:n])
}

// isAVIFStart reports whether rs holds an AVIF from start, and leaves it
// there.
func isAVIFStart(rs io.ReadSeeker, start int64) bool {
	head := make([]byte, avifSniffBytes)
	n, _ := io.ReadFull(rs, head)
	if _, err := rs.Seek(start, io.SeekStart); err != nil {
		return false
	}
	return isAVIFHeader(head[:n])
}

// bufferAVIF reads an AVIF from a source that cannot be read at an offset,
// up to [maxBufferedAVIFBytes]: the decoder addresses the file by range, and
// would otherwise read any stream whole, however long.
func bufferAVIF(r io.Reader) (*io.SectionReader, error) {
	data, err := io.ReadAll(io.LimitReader(r, maxBufferedAVIFBytes+1))
	if err != nil {
		return nil, fmt.Errorf("decode image: %w", err)
	}
	if len(data) > maxBufferedAVIFBytes {
		return nil, fmt.Errorf("%w: AVIF stream over %d bytes", ErrImageTooLarge, maxBufferedAVIFBytes)
	}
	return io.NewSectionReader(bytes.NewReader(data), 0, int64(len(data))), nil
}

// decodeAVIF decodes the AVIF in section, read in place, once its header
// fits the decode budget. It applies the image's irot and imir, so the
// result is upright, and bounds every frame it decodes (a grid tile, the
// alpha plane) to [MaxDecodePixels].
func decodeAVIF(section *io.SectionReader) (image.Image, error) {
	cfg, err := avif.DecodeConfig(section)
	if err != nil {
		return nil, fmt.Errorf("decode image header: %w", err)
	}
	if err := checkDecodeBudget(cfg); err != nil {
		return nil, err
	}
	// DecodeConfig left the section at its end.
	if _, err := section.Seek(0, io.SeekStart); err != nil {
		return nil, fmt.Errorf("decode image: %w", err)
	}
	img, err := avif.Decode(section, avif.Options{AutoRotate: true, FrameSizeLimit: MaxDecodePixels})
	if err != nil {
		return nil, fmt.Errorf("decode image: %w", err)
	}
	return img, nil
}
