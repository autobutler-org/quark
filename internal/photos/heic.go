package photos

// cspell:ignore ftyp heix heim heis hevx hevm hevs moov

import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"image"
	"io"
	"slices"

	"github.com/gen2brain/heic"
)

// maxBufferedHEICBytes is the largest HEIC decoded: the decoder parses the
// file in memory. A 48 MP phone photo is under ten megabytes; anything near
// this is not a photo.
const maxBufferedHEICBytes = 64 << 20

// maxEmbeddedHEICPixels is the most pixels a HEIC is decoded at without
// libheif. The embedded decoder runs as WebAssembly and holds the picture
// several times over as RGBA: a 12 MP photo peaks near 450 MB and a 48 MP one
// over 1.5 GB, where libheif takes 75 and 180. 16 MP admits an iPhone's 12 MP
// photos and leaves larger ones to a client.
const maxEmbeddedHEICPixels = 16_000_000

// heicBrands are the ftyp brands of an HEVC-coded HEIF, still or sequence.
var heicBrands = []string{"heic", "heix", "heim", "heis", "hevc", "hevx", "hevm", "hevs", "msf1"}

// errHEICSequence is a HEIC that holds an image sequence: the decoder would
// decode every frame into memory to return the first.
var errHEICSequence = errors.New("HEIC image sequences are not decoded")

// heicDecodeSem runs one HEIC decode at a time, on top of the server's
// iosemutil.Decode semaphore, so two 48 MP photos never sit in memory
// together on a low-RAM board. libheif spreads one decode over the cores.
var heicDecodeSem = make(chan struct{}, 1)

// isHEICHeader reports whether head, the start of a file, is the ftyp box of
// a HEIC. An AVIF can carry msf1 too, so ask [isAVIFHeader] first.
func isHEICHeader(head []byte) bool {
	if len(head) < 12 || string(head[4:8]) != "ftyp" {
		return false
	}
	end := min(int(binary.BigEndian.Uint32(head[:4])), len(head))
	// The major brand is at 8, the minor version at 12, compatible brands
	// from 16.
	for at := 8; at+4 <= end; at += 4 {
		if at != 12 && slices.Contains(heicBrands, string(head[at:at+4])) {
			return true
		}
	}
	return false
}

// isHEICAt reports whether section holds a HEIC.
func isHEICAt(section *io.SectionReader) bool {
	head := make([]byte, avifSniffBytes)
	n, _ := section.ReadAt(head, 0)
	return isHEICHeader(head[:n])
}

// isHEICStart reports whether rs holds a HEIC from start, and leaves it there.
func isHEICStart(rs io.ReadSeeker, start int64) bool {
	head := make([]byte, avifSniffBytes)
	n, _ := io.ReadFull(rs, head)
	if _, err := rs.Seek(start, io.SeekStart); err != nil {
		return false
	}
	return isHEICHeader(head[:n])
}

// heicPixelCap is the most pixels the HEIC decoder in use here may be given.
func heicPixelCap() int64 {
	if heic.ForceWasmMode || heic.Dynamic() != nil {
		return maxEmbeddedHEICPixels
	}
	return MaxDecodePixels
}

// decodeHEIC decodes the HEIC r holds, once its size and header fit
// [maxBufferedHEICBytes], [heicPixelCap] and the decode budget. The decoder is
// the system's libheif when it is installed, and one built into the binary
// otherwise (#4202). It applies the image's irot and imir, so the result is
// upright. A damaged file is an error, never a panic: the thumbnail warmer
// decodes outside any request, where a panic would end the server.
func decodeHEIC(r io.Reader) (img image.Image, err error) {
	defer func() {
		if p := recover(); p != nil {
			img, err = nil, fmt.Errorf("decode image: damaged HEIC: %v", p)
		}
	}()

	if section, ok := r.(*io.SectionReader); ok && section.Size() > maxBufferedHEICBytes {
		return nil, fmt.Errorf("%w: HEIC over %d bytes", ErrImageTooLarge, maxBufferedHEICBytes)
	}
	data, err := io.ReadAll(io.LimitReader(r, maxBufferedHEICBytes+1))
	if err != nil {
		return nil, fmt.Errorf("decode image: %w", err)
	}
	if len(data) > maxBufferedHEICBytes {
		return nil, fmt.Errorf("%w: HEIC over %d bytes", ErrImageTooLarge, maxBufferedHEICBytes)
	}
	if _, _, sequence, err := topLevelBox(bytes.NewReader(data), int64(len(data)), "moov"); err != nil || sequence {
		return nil, errors.Join(errHEICSequence, err)
	}

	heicDecodeSem <- struct{}{}
	defer func() { <-heicDecodeSem }()
	cfg, err := heic.DecodeConfig(bytes.NewReader(data))
	if err != nil {
		return nil, fmt.Errorf("decode image header: %w", err)
	}
	if limit := heicPixelCap(); int64(cfg.Width)*int64(cfg.Height) > limit {
		return nil, fmt.Errorf("%w: %d × %d HEIC is over %d pixels", ErrImageTooLarge, cfg.Width, cfg.Height, limit)
	}
	if err := checkDecodeBudget(cfg); err != nil {
		return nil, err
	}
	img, err = heic.Decode(bytes.NewReader(data))
	if err != nil {
		return nil, fmt.Errorf("decode image: %w", err)
	}
	return img, nil
}
