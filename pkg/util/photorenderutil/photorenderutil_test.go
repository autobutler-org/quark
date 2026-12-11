package photorenderutil

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"io"
	"math"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// copyRenderer draws the photo unchanged, through Photo.At.
type copyRenderer struct{ p *Photo }

func (c copyRenderer) Render(dst *image.RGBA) {
	for y := dst.Rect.Min.Y; y < dst.Rect.Max.Y; y++ {
		for x := dst.Rect.Min.X; x < dst.Rect.Max.X; x++ {
			dst.SetRGBA(x, y, c.p.At(x, y))
		}
	}
}

func unchanged(p *Photo) (Output, error) {
	w, h := p.Size()
	return Output{Width: w, Height: h, Renderer: copyRenderer{p}}, nil
}

func gradient(w, h int) *image.RGBA {
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			img.SetRGBA(x, y, color.RGBA{R: uint8(x * 255 / w), G: uint8(y * 255 / h), B: 90, A: 255})
		}
	}
	return img
}

// Fill bytes that mark the pictures an EXIF block carries.
var (
	thumbMark = bytes.Repeat([]byte{0xab}, 40)
	noteMark  = bytes.Repeat([]byte{0xcd}, 24)
)

// exifBlock is a little-endian EXIF block with an orientation, a maker note
// and an IFD1 thumbnail, each filled with its mark.
func exifBlock(orientation uint16) []byte {
	le := binary.LittleEndian
	var b bytes.Buffer
	put16 := func(v uint16) { _ = binary.Write(&b, le, v) }
	put32 := func(v uint32) { _ = binary.Write(&b, le, v) }
	entry := func(tag, typ uint16, count, value uint32) {
		put16(tag)
		put16(typ)
		put32(count)
		put32(value)
	}
	const ifd0, exifIFD, ifd1 = 8, 8 + 2 + 2*12 + 4, 8 + 2 + 2*12 + 4 + 2 + 12 + 4
	const note = ifd1 + 2 + 2*12 + 4
	const thumb = note + 24
	b.WriteString("II")
	put16(42)
	put32(ifd0)
	put16(2)
	entry(0x0112, 3, 1, uint32(orientation))
	entry(tagExifIFD, 4, 1, exifIFD)
	put32(ifd1)
	put16(1)
	entry(tagMakerNote, 7, 24, note)
	put32(0)
	put16(2)
	entry(tagThumbnailOffset, 4, 1, thumb)
	entry(tagThumbnailLength, 4, 1, 40)
	put32(0)
	b.Write(noteMark)
	b.Write(thumbMark)
	return b.Bytes()
}

// exifJPEG encodes img as a JPEG with exifBlock spliced in after its SOI.
func exifJPEG(t *testing.T, img image.Image, orientation uint16) []byte {
	t.Helper()
	var enc bytes.Buffer
	if err := jpeg.Encode(&enc, img, &jpeg.Options{Quality: 95}); err != nil {
		t.Fatal(err)
	}
	payload := append([]byte(exifHeader), exifBlock(orientation)...)
	seg := []byte{0xff, 0xe1, 0, 0}
	binary.BigEndian.PutUint16(seg[2:], uint16(len(payload)+2))
	out := append([]byte{0xff, 0xd8}, seg...)
	out = append(out, payload...)
	return append(out, enc.Bytes()[2:]...)
}

func meanDiff(a, b image.Image) float64 {
	var sum, n float64
	for y := a.Bounds().Min.Y; y < a.Bounds().Max.Y; y++ {
		for x := a.Bounds().Min.X; x < a.Bounds().Max.X; x++ {
			ar, ag, ab, _ := a.At(x, y).RGBA()
			br, bg, bb, _ := b.At(x, y).RGBA()
			for _, d := range []int{int(ar>>8) - int(br>>8), int(ag>>8) - int(bg>>8), int(ab>>8) - int(bb>>8)} {
				sum += float64(max(d, -d))
				n++
			}
		}
	}
	return sum / n
}

func TestPNGRoundTripsExactly(t *testing.T) {
	src := gradient(37, 23)
	var in, out bytes.Buffer
	if err := png.Encode(&in, src); err != nil {
		t.Fatal(err)
	}
	p, err := Decode(bytes.NewReader(in.Bytes()), "a.png")
	if err != nil {
		t.Fatal(err)
	}
	o, _ := unchanged(p)
	res, err := Encode(EncodeParams{Photo: p, Output: o, Dest: &out})
	if err != nil {
		t.Fatal(err)
	}
	if res.Format != "png" || res.Width != 37 || res.Height != 23 {
		t.Fatalf("result = %+v", res)
	}
	got, err := png.Decode(&out)
	if err != nil {
		t.Fatal(err)
	}
	if d := meanDiff(src, got); d != 0 {
		t.Fatalf("PNG changed by %v", d)
	}
}

// TestSampleReadsBetweenPixelCenters checks Photo.Sample against Photo.At:
// a pixel's center reads that pixel, a point between centers blends them,
// and a point past the edge reads the edge.
func TestSampleReadsBetweenPixelCenters(t *testing.T) {
	var in bytes.Buffer
	if err := png.Encode(&in, gradient(8, 6)); err != nil {
		t.Fatal(err)
	}
	p, err := Decode(bytes.NewReader(in.Bytes()), "a.png")
	if err != nil {
		t.Fatal(err)
	}
	px := func(x, y int) [4]float64 {
		c := p.At(x, y)
		return [4]float64{float64(c.R), float64(c.G), float64(c.B), float64(c.A)}
	}
	mid := func(a, b [4]float64) [4]float64 {
		return [4]float64{(a[0] + b[0]) / 2, (a[1] + b[1]) / 2, (a[2] + b[2]) / 2, (a[3] + b[3]) / 2}
	}
	for name, c := range map[string]struct {
		x, y float64
		want [4]float64
	}{
		"a center":         {3.5, 2.5, px(3, 2)},
		"between columns":  {4, 2.5, mid(px(3, 2), px(4, 2))},
		"between rows":     {3.5, 3, mid(px(3, 2), px(3, 3))},
		"past the corner":  {-5, -5, px(0, 0)},
		"past the far end": {100, 100, px(7, 5)},
		"NaN":              {math.NaN(), 1, [4]float64{}},
	} {
		if got := p.Sample(c.x, c.y); got != c.want {
			t.Errorf("%s: Sample(%v, %v) = %v, want %v", name, c.x, c.y, got, c.want)
		}
	}
}

// TestJPEGKeepsItsFrameAndScrubsItsPictures renders a JPEG stored on its
// side (orientation 6) through the upright view: the result is stored the
// same way with the same orientation, and its EXIF no longer carries the
// thumbnail or the maker note.
func TestJPEGKeepsItsFrameAndScrubsItsPictures(t *testing.T) {
	for _, orientation := range []uint16{1, 3, 6, 8} {
		src := gradient(64, 40)
		data := exifJPEG(t, src, orientation)
		p, err := Decode(bytes.NewReader(data), "a.jpg")
		if err != nil {
			t.Fatal(err)
		}
		w, h := p.Size()
		if swapsAxes(int(orientation)) != (w == 40) {
			t.Fatalf("orientation %d: upright size %d × %d", orientation, w, h)
		}
		o, _ := unchanged(p)
		var out bytes.Buffer
		res, err := Encode(EncodeParams{Photo: p, Output: o, Dest: &out})
		if err != nil {
			t.Fatal(err)
		}
		if res.Format != "jpeg" || res.Width != 64 || res.Height != 40 {
			t.Fatalf("orientation %d: result = %+v", orientation, res)
		}
		encoded := out.Bytes()
		if got := photoutil.GetOrientation(bytes.NewReader(encoded), photoutil.ImageFormatFromPath("a.jpg")); got != int(orientation) {
			t.Fatalf("orientation = %d, want %d", got, orientation)
		}
		if bytes.Contains(encoded, thumbMark) || bytes.Contains(encoded, noteMark) {
			t.Fatalf("orientation %d: the EXIF thumbnail or maker note survived", orientation)
		}
		got, err := jpeg.Decode(bytes.NewReader(encoded))
		if err != nil {
			t.Fatal(err)
		}
		if d := meanDiff(src, got); d > 3 {
			t.Fatalf("orientation %d: stored pixels moved, mean difference %v", orientation, d)
		}
	}
}

func TestScrubExifUnlinksTheThumbnail(t *testing.T) {
	block := exifBlock(1)
	scrubExif(block)
	if bytes.Contains(block, thumbMark) || bytes.Contains(block, noteMark) {
		t.Fatal("marks survived")
	}
	_, next, ok := readIFD(block, binary.LittleEndian, 8)
	if !ok || binary.LittleEndian.Uint32(block[next:]) != 0 {
		t.Fatal("IFD1 is still linked")
	}
	// A block it cannot follow is left alone rather than read out of range.
	for _, bad := range [][]byte{nil, []byte("II*\x00\xff\xff\xff\xff"), []byte("XX*\x00\x08\x00\x00\x00")} {
		scrubExif(bad)
	}
}

func TestDecodeRefusesWhatItCannotRead(t *testing.T) {
	_, err := Decode(bytes.NewReader([]byte("not an image")), "a.heic")
	if !errors.Is(err, ErrUnsupportedImage) {
		t.Fatalf("Decode = %v, want ErrUnsupportedImage", err)
	}
}

func readAll(t *testing.T, fsys vfs.VFS, p string) []byte {
	t.Helper()
	f, err := fsys.Open(context.Background(), p)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = f.Close() }()
	b, err := io.ReadAll(f)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func TestSaveKeepsTheOriginalForRevert(t *testing.T) {
	ctx := context.Background()
	fsys, err := vfstest.NewLocalVFS(t.TempDir(), "files")
	if err != nil {
		t.Fatal(err)
	}
	original := exifJPEG(t, gradient(30, 20), 1)
	if err := fsys.Write(ctx, "Trip/a.jpg", bytes.NewReader(original), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	store := photoeditutil.NewStore()
	darken := func(p *Photo) (Output, error) {
		w, h := p.Size()
		return Output{Width: w, Height: h, Renderer: rendererFunc(func(dst *image.RGBA) {
			for i := range dst.Pix {
				dst.Pix[i] = 0
			}
		})}, nil
	}
	res, err := Save(SaveParams{Ctx: ctx, FS: fsys, Store: store, Path: "Trip/a.jpg", Prepare: darken})
	if err != nil || res.Path != "Trip/a.jpg" {
		t.Fatalf("Save = %+v, %v", res, err)
	}
	if bytes.Equal(readAll(t, fsys, "Trip/a.jpg"), original) {
		t.Fatal("the photo did not change")
	}
	if _, err := store.Revert(photoeditutil.RevertParams{Ctx: ctx, FS: fsys, Path: "Trip/a.jpg"}); err != nil {
		t.Fatal(err)
	}
	if sha256.Sum256(readAll(t, fsys, "Trip/a.jpg")) != sha256.Sum256(original) {
		t.Fatal("Revert did not restore the original bytes")
	}

	copied, err := Save(SaveParams{Ctx: ctx, FS: fsys, Store: store, Path: "Trip/a.jpg", AsCopy: true, Prepare: darken})
	if err != nil || copied.Path != "Trip/a (edited).jpg" {
		t.Fatalf("Save as copy = %+v, %v", copied, err)
	}
	if !bytes.Equal(readAll(t, fsys, "Trip/a.jpg"), original) {
		t.Fatal("Save as copy changed the photo")
	}

	failing := func(*Photo) (Output, error) { return Output{}, errors.New("refused") }
	if _, err := Save(SaveParams{Ctx: ctx, FS: fsys, Store: store, Path: "Trip/a.jpg", Prepare: failing}); err == nil {
		t.Fatal("a refused edit saved")
	}
	if _, err := Save(SaveParams{Ctx: ctx, FS: fsys, Store: store, Path: "Trip/none.jpg", Prepare: darken}); !errors.Is(err, photoeditutil.ErrNotFound) {
		t.Fatalf("Save of a missing photo = %v, want ErrNotFound", err)
	}
}

type rendererFunc func(dst *image.RGBA)

func (f rendererFunc) Render(dst *image.RGBA) { f(dst) }

// cspell:ignore photorenderutil photoretouchutil
