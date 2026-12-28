package photos

// cspell:ignore irot imir ispe

import (
	"bytes"
	"errors"
	"image"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"testing"
)

// avifCorpus is the plain AVIF in the format corpus: 320x212, 8-bit 4:4:4.
var avifCorpus = filepath.Join(formatCorpusDir, "avif", "photo.avif")

// avifRotatedCorpus is the same photo stored on its side (212x320) with an
// irot that turns it upright and an EXIF Orientation 6 that says the same.
var avifRotatedCorpus = filepath.Join(formatCorpusDir, "avif", "irot-3-exif-6.avif")

func readCorpus(t *testing.T, path string) []byte {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return data
}

// streamAndSeekable is the same bytes as a reader that seeks and reads at an
// offset, and as one that does neither, the two shapes DecodeImage is given.
func streamAndSeekable(data []byte) map[string]func() io.Reader {
	return map[string]func() io.Reader{
		"seekable": func() io.Reader { return bytes.NewReader(data) },
		"stream":   func() io.Reader { return io.MultiReader(bytes.NewReader(data)) },
	}
}

func TestDecodeImage_AVIF(t *testing.T) {
	t.Parallel()
	data := readCorpus(t, avifCorpus)
	for name, open := range streamAndSeekable(data) {
		t.Run(name, func(t *testing.T) {
			img, format, err := DecodeImage(open())
			if err != nil {
				t.Fatalf("DecodeImage: %v", err)
			}
			if format != "avif" {
				t.Errorf("format = %q, want avif", format)
			}
			if got := img.Bounds().Size(); got != (image.Point{X: 320, Y: 212}) {
				t.Errorf("size = %v, want 320x212", got)
			}
		})
	}
}

// TestDecodeImage_AVIFAppliesIrotOnly turns a rotated AVIF upright once: by
// its irot, which the decoder applies, and not again by the EXIF orientation
// it also carries, which for AVIF as for HEIC is informational (#1798).
func TestDecodeImage_AVIFAppliesIrotOnly(t *testing.T) {
	t.Parallel()
	for name, open := range streamAndSeekable(readCorpus(t, avifRotatedCorpus)) {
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

// TestGenerateThumbnail_AVIF makes a thumbnail and a dHash of each corpus
// AVIF through both thumbnail paths, and the rotated one hashes as the
// upright one does, so duplicates find them.
func TestGenerateThumbnail_AVIF(t *testing.T) {
	t.Parallel()
	hashes := map[string]uint64{}
	for _, path := range []string{avifCorpus, avifRotatedCorpus} {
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
			fromReader, err := GenerateThumbnailFromReader(f, ".avif", 64, 64)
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
	// The two are separate lossy encodes of one photo, so they are near but
	// not equal. Turned a quarter they would be far apart.
	if d := HammingDistance(hashes[avifCorpus], hashes[avifRotatedCorpus]); d > 6 {
		t.Errorf("rotated AVIF dHash is %d bits from the upright one, want <= 6", d)
	}
}

// TestDecode_AVIFOrientationIsOne is the editor's decode: the irot is
// already applied, so the EXIF orientation is not kept to apply again.
func TestDecode_AVIFOrientationIsOne(t *testing.T) {
	t.Parallel()
	loaded, err := Decode(bytes.NewReader(readCorpus(t, avifRotatedCorpus)), "photo.avif")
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

// oversizeAVIF is the corpus AVIF with its ispe box claiming width × height,
// which is what the decoder sizes its buffers from.
func oversizeAVIF(t *testing.T, width, height uint32) []byte {
	t.Helper()
	data := bytes.Clone(readCorpus(t, avifCorpus))
	at := bytes.Index(data, []byte("ispe"))
	if at < 0 {
		t.Fatal("corpus AVIF has no ispe box")
	}
	// ispe: type, version and flags (4 bytes), then width and height.
	dims := data[at+8 : at+16]
	dims[0], dims[1], dims[2], dims[3] = byte(width>>24), byte(width>>16), byte(width>>8), byte(width)
	dims[4], dims[5], dims[6], dims[7] = byte(height>>24), byte(height>>16), byte(height>>8), byte(height)
	return data
}

func TestDecodeImage_AVIFRefusesPixelsOverTheCap(t *testing.T) {
	t.Parallel()
	for name, open := range streamAndSeekable(oversizeAVIF(t, bombSide, bombSide)) {
		t.Run(name, func(t *testing.T) {
			if _, _, err := DecodeImage(open()); !errors.Is(err, ErrImageTooLarge) {
				t.Fatalf("DecodeImage = %v, want ErrImageTooLarge", err)
			}
		})
	}
}

// TestDecodeImage_AVIFStreamIsBounded: an AVIF that cannot be read at an
// offset is buffered to be parsed, and only up to maxBufferedAVIFBytes.
func TestDecodeImage_AVIFStreamIsBounded(t *testing.T) {
	t.Parallel()
	head := readCorpus(t, avifCorpus)[:12]
	stream := io.MultiReader(bytes.NewReader(head), io.LimitReader(zeros{}, maxBufferedAVIFBytes))
	if _, _, err := DecodeImage(stream); !errors.Is(err, ErrImageTooLarge) {
		t.Fatalf("DecodeImage = %v, want ErrImageTooLarge", err)
	}
}

// zeros reads as an endless run of zero bytes.
type zeros struct{}

func (zeros) Read(p []byte) (int, error) {
	clear(p)
	return len(p), nil
}
