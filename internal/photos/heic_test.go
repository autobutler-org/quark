package photos

// cspell:ignore irot ispe moov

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

	"github.com/gen2brain/heic"
)

// heicCorpus is the plain HEIC in the format corpus: 320x212, 8-bit 4:2:0.
var heicCorpus = filepath.Join(formatCorpusDir, "heic", "photo.heic")

// heicRotatedCorpus is the same photo stored on its side (212x320) with an
// irot that turns it upright and an EXIF Orientation 6 that says the same, as
// an iPhone portrait photo has both.
var heicRotatedCorpus = filepath.Join(formatCorpusDir, "heic", "irot-3-exif-6.heic")

// eachHEICDecoder runs test with the embedded decoder and, on a machine that
// has it, with the system's libheif.
func eachHEICDecoder(t *testing.T, test func(t *testing.T)) {
	t.Helper()
	was := heic.ForceWasmMode
	t.Cleanup(func() { heic.ForceWasmMode = was })
	for name, embedded := range map[string]bool{"libheif": false, "embedded": true} {
		t.Run(name, func(t *testing.T) {
			if err := heic.Dynamic(); !embedded && err != nil {
				t.Skipf("no libheif here: %v", err)
			}
			heic.ForceWasmMode = embedded
			test(t)
		})
	}
}

// TestDecodeImage_HEIC decodes each corpus HEIC upright once: by its irot,
// which the decoder applies, and not again by the EXIF orientation (#1798).
func TestDecodeImage_HEIC(t *testing.T) {
	eachHEICDecoder(t, func(t *testing.T) {
		for _, path := range []string{heicCorpus, heicRotatedCorpus} {
			for name, open := range streamAndSeekable(readCorpus(t, path)) {
				t.Run(filepath.Base(path)+"/"+name, func(t *testing.T) {
					_, format, err := DecodeImage(open())
					if err != nil || format != "heic" {
						t.Fatalf("DecodeImage = %q, %v, want heic", format, err)
					}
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
	})
}

// TestGenerateThumbnail_HEIC: a HEIC's thumbnail and dHash are those of the
// PNG it was encoded from, so duplicates finds an export beside its HEIC.
func TestGenerateThumbnail_HEIC(t *testing.T) {
	hashOf := func(t *testing.T, path string) uint64 {
		t.Helper()
		f, err := os.Open(path)
		if err != nil {
			t.Fatal(err)
		}
		defer func() { _ = f.Close() }()
		result, err := GenerateThumbnailFromReader(f, filepath.Ext(path), 64, 64)
		if err != nil {
			t.Fatalf("GenerateThumbnailFromReader(%s): %v", path, err)
		}
		if got := result.Thumbnail.Bounds().Size(); got != (image.Point{X: 64, Y: 64}) {
			t.Errorf("%s: thumbnail = %v, want 64x64", path, got)
		}
		hash, err := strconv.ParseUint(result.DHash, 16, 64)
		if err != nil {
			t.Fatalf("dHash %q: %v", result.DHash, err)
		}
		return hash
	}
	want := hashOf(t, filepath.Join(formatCorpusDir, "png", "photo.png"))
	eachHEICDecoder(t, func(t *testing.T) {
		for _, path := range []string{heicCorpus, heicRotatedCorpus} {
			if d := HammingDistance(hashOf(t, path), want); d > 6 {
				t.Errorf("%s: dHash is %d bits from the PNG's, want <= 6", path, d)
			}
		}
	})
}

// resizedHEIC is the corpus HEIC with every ispe box claiming width × height.
func resizedHEIC(t *testing.T, width, height uint32) []byte {
	t.Helper()
	data := bytes.Clone(readCorpus(t, heicCorpus))
	found := false
	for at := 0; ; {
		next := bytes.Index(data[at:], []byte("ispe"))
		if next < 0 {
			break
		}
		at += next + 4
		// ispe: version and flags (4 bytes), then width and height.
		binary.BigEndian.PutUint32(data[at+4:], width)
		binary.BigEndian.PutUint32(data[at+8:], height)
		found = true
	}
	if !found {
		t.Fatal("corpus HEIC has no ispe box")
	}
	return data
}

// TestDecodeImage_HEICRefusesPixelsOverTheCap: libheif sizes its buffers from
// ispe, and the embedded decoder from the coded picture, which it takes fewer
// pixels of because it keeps several copies.
func TestDecodeImage_HEICRefusesPixelsOverTheCap(t *testing.T) {
	flat := readCorpus(t, filepath.Join(formatCorpusDir, "heic", "flat-30mp.heic"))
	eachHEICDecoder(t, func(t *testing.T) {
		data := flat
		if !heic.ForceWasmMode {
			img, _, err := DecodeImage(bytes.NewReader(flat))
			if err != nil || img.Bounds().Size() != (image.Point{X: 6000, Y: 5000}) {
				t.Fatalf("30 MP with libheif: %v, want it decoded", err)
			}
			data = resizedHEIC(t, 9000, 8000)
		}
		for name, open := range streamAndSeekable(data) {
			t.Run(name, func(t *testing.T) {
				if _, _, err := DecodeImage(open()); !errors.Is(err, ErrImageTooLarge) {
					t.Fatalf("DecodeImage = %v, want ErrImageTooLarge", err)
				}
			})
		}
	})
}

// TestDecodeImage_HEICInputIsBounded: a HEIC is held whole to be parsed, and
// only up to maxBufferedHEICBytes, streamed or not.
func TestDecodeImage_HEICInputIsBounded(t *testing.T) {
	t.Parallel()
	head := readCorpus(t, heicCorpus)[:28]
	stream := io.MultiReader(bytes.NewReader(head), io.LimitReader(zeros{}, maxBufferedHEICBytes))
	if _, _, err := DecodeImage(stream); !errors.Is(err, ErrImageTooLarge) {
		t.Errorf("stream: DecodeImage = %v, want ErrImageTooLarge", err)
	}
	path := filepath.Join(t.TempDir(), "big.heic")
	if err := os.WriteFile(path, head, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Truncate(path, maxBufferedHEICBytes+1); err != nil {
		t.Fatal(err)
	}
	f, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = f.Close() }()
	if _, _, err := DecodeImage(f); !errors.Is(err, ErrImageTooLarge) {
		t.Errorf("file: DecodeImage = %v, want ErrImageTooLarge", err)
	}
}

// TestDecodeImage_HEICRefusesSequences: the decoder would hold every frame of
// an image sequence at once to return the first.
func TestDecodeImage_HEICRefusesSequences(t *testing.T) {
	t.Parallel()
	data := append(readCorpus(t, heicCorpus), box("moov", make([]byte, 32))...)
	for name, open := range streamAndSeekable(data) {
		t.Run(name, func(t *testing.T) {
			if _, _, err := DecodeImage(open()); !errors.Is(err, errHEICSequence) {
				t.Fatalf("DecodeImage = %v, want errHEICSequence", err)
			}
		})
	}
}

// TestDecodeImage_HEICDamaged: a damaged HEIC is an error, never a panic: the
// warmer decodes outside any request, where a panic ends the server.
func TestDecodeImage_HEICDamaged(t *testing.T) {
	photo := readCorpus(t, heicCorpus)
	// A top-level box whose 64-bit size overflows the end of the file.
	huge := append(bytes.Clone(photo), 0, 0, 0, 1, 'f', 'r', 'e', 'e', 0x7f, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff)
	eachHEICDecoder(t, func(t *testing.T) {
		for name, data := range map[string][]byte{
			"header only": photo[:28],
			"cut short":   photo[:200],
		} {
			if _, _, err := DecodeImage(bytes.NewReader(data)); err == nil {
				t.Errorf("%s: decoded, want an error", name)
			}
		}
		// Whether it decodes is the decoder's to say.
		_, _, _ = DecodeImage(bytes.NewReader(huge))
	})
}
