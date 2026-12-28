package photos

// cspell:ignore jxlc ftyp

import (
	"bytes"
	"encoding/binary"
	"errors"
	"image"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"testing"

	"github.com/bep/imagemeta"
)

// jxlCorpus is the plain bare-codestream JPEG XL in the format corpus: 320x212.
var jxlCorpus = filepath.Join(formatCorpusDir, "jxl", "photo.jxl")

// jxlRotatedCorpus is the same photo stored on its side (212x320) in a JPEG XL
// container with codestream orientation 6 and EXIF Orientation 6.
var jxlRotatedCorpus = filepath.Join(formatCorpusDir, "jxl", "orientation-6.jxl")

// oversizeJXLCodestream builds a minimal valid bare JPEG XL codestream header
// claiming side × side pixels (side must be in [1, 8192] or [1, 262144]).
func oversizeJXLCodestream(side uint32) []byte {
	// LSB-first bit stream after the 0xFF 0x0A codestream signature:
	//   small=0 (1b)
	//   height selector=2 (2b, 18-bit value, up to 262144)
	//   height-1 (18b)
	//   ratio=1 (3b, aspect 1:1 -> width == height)
	//   imageMetadata.allDefault=1 (1b)
	//   customTransformData.allDefault=1 (1b)
	var bits uint64
	pos := uint(0)
	put := func(v uint64, n uint) {
		bits |= v << pos
		pos += n
	}
	put(0, 1) // small = false
	put(2, 2) // 18-bit selector
	put(uint64(side-1), 18)
	put(1, 3) // ratio 1:1
	put(1, 1) // imageMetadata.allDefault
	put(1, 1) // customTransformData.allDefault
	out := []byte{0xFF, 0x0A}
	for n := (pos + 7) / 8; n > 0; n-- {
		out = append(out, byte(bits))
		bits >>= 8
	}
	return out
}

// oversizeJXLContainer wraps an oversize JPEG XL codestream in the standard
// ISOBMFF JPEG XL container (signature + ftyp + jxlc).
func oversizeJXLContainer(side uint32) []byte {
	cs := oversizeJXLCodestream(side)
	var buf bytes.Buffer
	buf.WriteString(jxlContainerSignature)
	// ftyp box: size=20, type="ftyp", major="jxl ", version=0, compat="jxl "
	_ = binary.Write(&buf, binary.BigEndian, uint32(20))
	buf.WriteString("ftyp")
	buf.WriteString("jxl \x00\x00\x00\x00jxl ")
	// jxlc box
	_ = binary.Write(&buf, binary.BigEndian, uint32(8+len(cs)))
	buf.WriteString("jxlc")
	buf.Write(cs)
	return buf.Bytes()
}

func TestDecodeImage_JXL(t *testing.T) {
	t.Parallel()
	data := readCorpus(t, jxlCorpus)
	for name, open := range streamAndSeekable(data) {
		t.Run(name, func(t *testing.T) {
			img, format, err := DecodeImage(open())
			if err != nil {
				t.Fatalf("DecodeImage: %v", err)
			}
			if format != "jxl" {
				t.Errorf("format = %q, want jxl", format)
			}
			if got := img.Bounds().Size(); got != (image.Point{X: 320, Y: 212}) {
				t.Errorf("size = %v, want 320x212", got)
			}
		})
	}
}

// TestDecodeImage_JXLAppliesOrientationOnce turns a rotated JPEG XL upright
// once: by its codestream orientation, which the decoder applies, and not
// again by the EXIF orientation it also carries (#4653).
func TestDecodeImage_JXLAppliesOrientationOnce(t *testing.T) {
	t.Parallel()
	for name, open := range streamAndSeekable(readCorpus(t, jxlRotatedCorpus)) {
		t.Run(name, func(t *testing.T) {
			img, err := DecodeImageUpright(open())
			if err != nil {
				t.Fatalf("DecodeImageUpright: %v", err)
			}
			if got := img.Bounds().Size(); got != (image.Point{X: 320, Y: 212}) {
				t.Errorf("size = %v, want 320x212 upright", got)
			}
		})
	}
}

// TestGenerateThumbnail_JXL makes a thumbnail and a dHash of each corpus JPEG
// XL through both thumbnail paths, and the rotated one hashes as the upright
// one does so duplicates find them.
func TestGenerateThumbnail_JXL(t *testing.T) {
	t.Parallel()
	hashes := map[string]uint64{}
	for _, path := range []string{jxlCorpus, jxlRotatedCorpus} {
		t.Run(filepath.Base(path), func(t *testing.T) {
			fromFile, err := GenerateThumbnail(GenerateThumbnailParams{FilePath: path, Width: 64, Height: 64})
			if err != nil {
				t.Fatalf("GenerateThumbnail: %v", err)
			}
			f, err := os.Open(path)
			if err != nil {
				t.Fatal(err)
			}
			defer func() { _ = f.Close() }()
			fromReader, err := GenerateThumbnailFromReader(f, ".jxl", 64, 64)
			if err != nil {
				t.Fatalf("GenerateThumbnailFromReader: %v", err)
			}
			for name, result := range map[string]*GenerateThumbnailResult{"file": fromFile, "reader": fromReader} {
				if got := result.Thumbnail.Bounds().Size(); got != (image.Point{X: 64, Y: 64}) {
					t.Errorf("%s: thumbnail = %v, want 64x64", name, got)
				}
				if result.DHash == "" {
					t.Errorf("%s: no dHash", name)
				}
			}
			if fromFile.DHash != fromReader.DHash {
				t.Errorf("dHash from file %s != from reader %s", fromFile.DHash, fromReader.DHash)
			}
			hash, err := strconv.ParseUint(fromFile.DHash, 16, 64)
			if err != nil {
				t.Fatalf("dHash %q: %v", fromFile.DHash, err)
			}
			hashes[path] = hash
		})
	}
	if d := HammingDistance(hashes[jxlCorpus], hashes[jxlRotatedCorpus]); d > 6 {
		t.Errorf("rotated JXL dHash is %d bits from the upright one, want <= 6", d)
	}
}

// TestDecode_JXLOrientationIsOne checks the editor's decode: the codestream
// orientation is already applied, so the EXIF orientation is not kept to apply
// again.
func TestDecode_JXLOrientationIsOne(t *testing.T) {
	t.Parallel()
	loaded, err := Decode(bytes.NewReader(readCorpus(t, jxlRotatedCorpus)), "photo.jxl")
	if err != nil {
		t.Fatalf("Decode: %v", err)
	}
	if loaded.orientation != 1 {
		t.Errorf("orientation = %d, want 1", loaded.orientation)
	}
	if loaded.srcW != 320 || loaded.srcH != 212 {
		t.Errorf("size = %dx%d, want 320x212", loaded.srcW, loaded.srcH)
	}
}

// TestDecodeExif_JXL verifies EXIF metadata is read for JPEG XL while
// sourceOrientation still returns 1 so the EXIF orientation is never applied
// on top of the codestream's own orientation.
func TestDecodeExif_JXL(t *testing.T) {
	t.Parallel()
	if got := ImageFormatFromPath("photo.jxl"); got != imagemeta.JXL {
		t.Fatalf("ImageFormatFromPath(photo.jxl) = %v, want imagemeta.JXL", got)
	}
	data := readCorpus(t, jxlRotatedCorpus)
	exif, err := DecodeExif(bytes.NewReader(data), imagemeta.JXL)
	if err != nil {
		t.Fatalf("DecodeExif: %v", err)
	}
	if exif == nil || exif.Orientation != 6 {
		t.Errorf("DecodeExif orientation = %+v, want Orientation 6", exif)
	}
	if got := sourceOrientation(bytes.NewReader(data), imagemeta.JXL); got != 1 {
		t.Errorf("sourceOrientation = %d, want 1", got)
	}
}

// TestDecodeImage_JXLRefusesPixelsOverTheCap checks that both bare-codestream
// and container JPEG XL headers over MaxJXLDecodePixels (24 MP) are rejected
// before pixel decoding.
func TestDecodeImage_JXLRefusesPixelsOverTheCap(t *testing.T) {
	t.Parallel()
	cases := map[string][]byte{
		"codestream-25mp": oversizeJXLCodestream(5000),
		"container-25mp":  oversizeJXLContainer(5000),
		"codestream-81mp": oversizeJXLCodestream(bombSide),
		"container-81mp":  oversizeJXLContainer(bombSide),
	}
	for shape, data := range cases {
		for mode, open := range streamAndSeekable(data) {
			t.Run(shape+"/"+mode, func(t *testing.T) {
				if _, _, err := DecodeImage(open()); !errors.Is(err, ErrImageTooLarge) {
					t.Fatalf("DecodeImage = %v, want ErrImageTooLarge", err)
				}
			})
		}
	}
}

// TestDecodeImage_JXLInputIsBounded checks that both a stream and a seekable
// ReaderAt over maxBufferedJXLBytes (64 MiB) are rejected as ErrImageTooLarge.
func TestDecodeImage_JXLInputIsBounded(t *testing.T) {
	t.Parallel()
	t.Run("stream", func(t *testing.T) {
		head := []byte(jxlContainerSignature)
		stream := io.MultiReader(bytes.NewReader(head), io.LimitReader(zeros{}, maxBufferedJXLBytes))
		if _, _, err := DecodeImage(stream); !errors.Is(err, ErrImageTooLarge) {
			t.Fatalf("DecodeImage = %v, want ErrImageTooLarge", err)
		}
	})
	t.Run("readerAt", func(t *testing.T) {
		ra := &jxlHugeReaderAt{head: []byte(jxlContainerSignature)}
		section := io.NewSectionReader(ra, 0, maxBufferedJXLBytes+1)
		if _, _, err := DecodeImage(section); !errors.Is(err, ErrImageTooLarge) {
			t.Fatalf("DecodeImage = %v, want ErrImageTooLarge", err)
		}
	})
}

// jxlHugeReaderAt serves head at offset 0 and zeros everywhere after, without
// allocating a multi-megabyte backing slice.
type jxlHugeReaderAt struct {
	head []byte
}

func (r *jxlHugeReaderAt) ReadAt(p []byte, off int64) (int, error) {
	clear(p)
	if off < int64(len(r.head)) {
		copy(p, r.head[off:])
	}
	return len(p), nil
}

func TestDecodeImage_JXLSerializesDecodes(t *testing.T) {
	t.Parallel()
	if cap(jxlDecodeSem) != 1 {
		t.Errorf("cap(jxlDecodeSem) = %d, want 1", cap(jxlDecodeSem))
	}
}
