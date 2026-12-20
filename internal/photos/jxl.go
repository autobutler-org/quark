package photos

import (
	"bytes"
	"errors"
	"fmt"
	"image"
	"io"

	"github.com/gen2brain/jxl"
)

// MaxJXLDecodePixels is the most pixels a JPEG XL photo is decoded at.
// gen2brain/jxl decodes into full-frame float32 planes plus an EPF restoration
// buffer (~28 bytes per pixel peak heap), so 24 MP bounds a decode to roughly
// 670 MiB on low-RAM ARM boards (#4653). Photos over the cap are refused as
// [ErrImageTooLarge] from the header alone, keeping client-side fallback.
const MaxJXLDecodePixels = 24_000_000

// maxBufferedJXLBytes is the largest JPEG XL input accepted: container files
// are read whole to parse their boxes, and streams are buffered up to this cap.
const maxBufferedJXLBytes = 64 << 20

// maxJXLFrames bounds how many internal codestream frames one JPEG XL decode
// may process. Still photos with LF, patch or progressive frames use a handful;
// anything past this is refused before chewing CPU.
const maxJXLFrames = 64

// jxlSniffBytes is the length of the JPEG XL container signature box. A bare
// codestream starts with the two bytes 0xFF 0x0A.
const jxlSniffBytes = 12

const jxlContainerSignature = "\x00\x00\x00\x0cJXL \x0d\x0a\x87\x0a"

// jxlDecodeSem serializes JPEG XL pixel decodes in-process so two large
// decodes cannot overlap their float32 working planes on a low-RAM board, on
// top of the server's iosemutil.Decode semaphore (#4653).
var jxlDecodeSem = make(chan struct{}, 1)

// isJXLHeader reports whether head, the start of a file, is either a bare
// JPEG XL codestream (0xFF 0x0A) or a JPEG XL ISOBMFF container signature box.
func isJXLHeader(head []byte) bool {
	if len(head) >= 2 && head[0] == 0xFF && head[1] == 0x0A {
		return true
	}
	return len(head) >= len(jxlContainerSignature) && string(head[:len(jxlContainerSignature)]) == jxlContainerSignature
}

// isJXLAt reports whether section holds a JPEG XL file.
func isJXLAt(section *io.SectionReader) bool {
	head := make([]byte, jxlSniffBytes)
	n, _ := section.ReadAt(head, 0)
	return isJXLHeader(head[:n])
}

// isJXLStart reports whether rs holds a JPEG XL file from start, and leaves it
// there.
func isJXLStart(rs io.ReadSeeker, start int64) bool {
	head := make([]byte, jxlSniffBytes)
	n, _ := io.ReadFull(rs, head)
	if _, err := rs.Seek(start, io.SeekStart); err != nil {
		return false
	}
	return isJXLHeader(head[:n])
}

// bufferJXL reads a JPEG XL from a source without [io.ReaderAt], up to
// [maxBufferedJXLBytes].
func bufferJXL(r io.Reader) (*io.SectionReader, error) {
	data, err := io.ReadAll(io.LimitReader(r, maxBufferedJXLBytes+1))
	if err != nil {
		return nil, fmt.Errorf("decode image: %w", err)
	}
	if len(data) > maxBufferedJXLBytes {
		return nil, fmt.Errorf("%w: JPEG XL stream over %d bytes", ErrImageTooLarge, maxBufferedJXLBytes)
	}
	return io.NewSectionReader(bytes.NewReader(data), 0, int64(len(data))), nil
}

// decodeJXLStream buffers a JPEG XL stream up to [maxBufferedJXLBytes] and
// decodes it through [decodeJXL].
func decodeJXLStream(r io.Reader) (image.Image, error) {
	section, err := bufferJXL(r)
	if err != nil {
		return nil, err
	}
	return decodeJXL(section)
}

// checkJXLDecodeBudget enforces both [MaxJXLDecodePixels] and the shared
// [MaxDecodeBytes] / [MaxDecodePixels] budget from the JPEG XL header.
func checkJXLDecodeBudget(cfg image.Config) error {
	if int64(cfg.Width)*int64(cfg.Height) > MaxJXLDecodePixels {
		return fmt.Errorf("%w: %d × %d JPEG XL is over %d pixels", ErrImageTooLarge, cfg.Width, cfg.Height, MaxJXLDecodePixels)
	}
	return checkDecodeBudget(cfg)
}

// decodeJXL decodes the JPEG XL in section once its input size and header
// dimensions fit [maxBufferedJXLBytes], [MaxJXLDecodePixels] and
// [MaxDecodeBytes]. The decoder applies the codestream's own orientation, so
// the result is upright.
func decodeJXL(section *io.SectionReader) (image.Image, error) {
	if section.Size() > maxBufferedJXLBytes {
		return nil, fmt.Errorf("%w: JPEG XL over %d bytes", ErrImageTooLarge, maxBufferedJXLBytes)
	}
	cfg, err := jxl.DecodeConfig(section)
	if err != nil {
		return nil, fmt.Errorf("decode image header: %w", err)
	}
	if err := checkJXLDecodeBudget(cfg); err != nil {
		return nil, err
	}
	if _, err := section.Seek(0, io.SeekStart); err != nil {
		return nil, fmt.Errorf("decode image: %w", err)
	}
	jxlDecodeSem <- struct{}{}
	defer func() { <-jxlDecodeSem }()
	img, err := jxl.Decode(section, jxl.Options{
		FrameSizeLimit: MaxJXLDecodePixels,
		MaxFrames:      maxJXLFrames,
	})
	if errors.Is(err, jxl.ErrFrameTooLarge) {
		return nil, fmt.Errorf("%w: %w", ErrImageTooLarge, err)
	}
	if err != nil {
		return nil, fmt.Errorf("decode image: %w", err)
	}
	return img, nil
}
