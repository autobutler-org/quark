package photoutil_test

import (
	"bytes"
	"encoding/binary"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"math/rand/v2"
	"os"
	"path/filepath"
	"runtime"
	"runtime/debug"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/bep/imagemeta"
)

// fixtureTag is one TIFF directory entry; data is its value, little-endian.
type fixtureTag struct {
	id, typ uint16
	count   uint32
	data    []byte
}

func asciiFixtureTag(id uint16, s string) fixtureTag {
	v := append([]byte(s), 0)
	return fixtureTag{id: id, typ: 2, count: uint32(len(v)), data: v}
}

func shortFixtureTag(id, v uint16) fixtureTag {
	return fixtureTag{id: id, typ: 3, count: 1, data: binary.LittleEndian.AppendUint16(nil, v)}
}

func rationalFixtureTag(id uint16, pairs ...uint32) fixtureTag {
	var data []byte
	for _, v := range pairs {
		data = binary.LittleEndian.AppendUint32(data, v)
	}
	return fixtureTag{id: id, typ: 5, count: uint32(len(pairs) / 2), data: data}
}

// cameraExifBlock is what a phone writes: make, model and orientation in
// IFD0; capture date, lens, body serial and a maker note in the Exif IFD;
// and a location in the GPS IFD, 47°36'N 122°19'W.
func cameraExifBlock(orientation uint16) []byte {
	ifd0 := []fixtureTag{
		asciiFixtureTag(0x010F, "Acme"), asciiFixtureTag(0x0110, "Acme One"), shortFixtureTag(0x0112, orientation),
	}
	exif := []fixtureTag{
		asciiFixtureTag(0x9003, "2024:05:06 07:08:09"),
		{id: 0x927C, typ: 7, count: 8, data: []byte("NOTEBOOK")},
		asciiFixtureTag(0xA431, "SN-12345"),
		asciiFixtureTag(0xA434, "Acme 24mm"),
	}
	gps := []fixtureTag{
		asciiFixtureTag(0x0001, "N"), rationalFixtureTag(0x0002, 47, 1, 36, 1, 0, 1),
		asciiFixtureTag(0x0003, "W"), rationalFixtureTag(0x0004, 122, 1, 19, 1, 0, 1),
	}
	size := func(n int) uint32 { return uint32(2 + 12*n + 4) }
	exifAt := 8 + size(len(ifd0)+2)
	gpsAt := exifAt + size(len(exif))
	cursor := gpsAt + size(len(gps))
	pointer := func(id uint16, at uint32) fixtureTag {
		return fixtureTag{id: id, typ: 4, count: 1, data: binary.LittleEndian.AppendUint32(nil, at)}
	}
	ifd0 = append(ifd0, pointer(0x8769, exifAt), pointer(0x8825, gpsAt))

	var dirs, extra bytes.Buffer
	for _, ifd := range [][]fixtureTag{ifd0, exif, gps} {
		_ = binary.Write(&dirs, binary.LittleEndian, uint16(len(ifd)))
		for _, tag := range ifd {
			for _, field := range []any{tag.id, tag.typ, tag.count} {
				_ = binary.Write(&dirs, binary.LittleEndian, field)
			}
			if len(tag.data) <= 4 {
				dirs.Write(append(tag.data, make([]byte, 4-len(tag.data))...))
				continue
			}
			_ = binary.Write(&dirs, binary.LittleEndian, cursor)
			extra.Write(tag.data)
			cursor += uint32(len(tag.data))
		}
		_ = binary.Write(&dirs, binary.LittleEndian, uint32(0))
	}
	block := append([]byte("II*\x00\x08\x00\x00\x00"), dirs.Bytes()...)
	return append(block, extra.Bytes()...)
}

// withExif splices an APP1 segment holding block in after a JPEG's SOI.
func withExif(jpg, block []byte) []byte {
	payload := append([]byte("Exif\x00\x00"), block...)
	segment := binary.BigEndian.AppendUint16([]byte{0xFF, 0xE1}, uint16(len(payload)+2))
	segment = append(segment, payload...)
	return append(append(append([]byte{}, jpg[:2]...), segment...), jpg[2:]...)
}

// landscapeJPEG is a w × h JPEG, red on the left half and blue on the right.
func landscapeJPEG(t *testing.T, w, h int) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			c := color.RGBA{B: 255, A: 255}
			if x < w/2 {
				c = color.RGBA{R: 255, A: 255}
			}
			img.SetRGBA(x, y, c)
		}
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, &jpeg.Options{Quality: 95}); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// exifTags reads every EXIF tag of an encoded image, by name.
func exifTags(t *testing.T, encoded []byte, format imagemeta.ImageFormat) map[string]any {
	t.Helper()
	tags := map[string]any{}
	_, err := imagemeta.Decode(imagemeta.Options{
		R: bytes.NewReader(encoded), ImageFormat: format, Sources: imagemeta.EXIF,
		HandleTag: func(info imagemeta.TagInfo) error {
			tags[info.Tag] = info.Value
			return nil
		},
	})
	if err != nil && !imagemeta.IsInvalidFormat(err) {
		t.Fatalf("read EXIF: %v", err)
	}
	return tags
}

func render(t *testing.T, src []byte, params photoutil.RenderParams) ([]byte, photoutil.RenderResult) {
	t.Helper()
	var out bytes.Buffer
	params.Src = bytes.NewReader(src)
	params.Dst = &out
	result, err := photoutil.Render(params)
	if err != nil {
		t.Fatalf("render: %v", err)
	}
	return out.Bytes(), result
}

// Each policy keeps what it promises and drops what it promises, in a JPEG
// and in a PNG, and every one of them leaves the photo upright with no maker
// note.
func TestRenderMetadataPolicies(t *testing.T) {
	src := withExif(landscapeJPEG(t, 40, 20), cameraExifBlock(1))
	for _, format := range []photoutil.RenderFormat{photoutil.RenderJPEG, photoutil.RenderPNG} {
		metaFormat := imagemeta.JPEG
		if format == photoutil.RenderPNG {
			metaFormat = imagemeta.PNG
		}
		for _, tc := range []struct {
			policy                       photoutil.MetadataPolicy
			wantLocation, wantCameraTags bool
		}{
			{photoutil.MetadataKeepAll, true, true},
			{photoutil.MetadataRemoveLocation, false, true},
			{photoutil.MetadataRemoveLocationAndCamera, false, false},
		} {
			t.Run(string(format)+"/"+string(tc.policy), func(t *testing.T) {
				out, _ := render(t, src, photoutil.RenderParams{Format: format, Metadata: tc.policy})
				tags := exifTags(t, out, metaFormat)
				if _, ok := tags["DateTimeOriginal"]; !ok {
					t.Errorf("capture date dropped; tags = %v", tags)
				}
				_, hasLat := tags["GPSLatitude"]
				if hasLat != tc.wantLocation {
					t.Errorf("GPSLatitude present = %v, want %v", hasLat, tc.wantLocation)
				}
				for _, tag := range []string{"Make", "Model", "LensModel", "SerialNumber"} {
					if _, ok := tags[tag]; ok != tc.wantCameraTags {
						t.Errorf("%s present = %v, want %v", tag, ok, tc.wantCameraTags)
					}
				}
				if _, ok := tags["MakerNoteApple"]; ok {
					t.Error("maker note kept")
				}
				if o, ok := tags["Orientation"]; ok && o != uint16(1) {
					t.Errorf("orientation = %v, want 1", o)
				}
				if w := tags["ExifImageWidth"]; w != uint32(40) {
					t.Errorf("ExifImageWidth = %v, want 40", w)
				}
			})
		}
	}
}

// A photo stored sideways (orientation 6) and turned a further quarter by the
// viewer comes out upside down from how it is stored, at the asked long edge,
// with its orientation reset.
func TestRenderTurnsAndScales(t *testing.T) {
	src := withExif(landscapeJPEG(t, 400, 200), cameraExifBlock(6))
	out, result := render(t, src, photoutil.RenderParams{
		Format: photoutil.RenderJPEG, LongEdge: 100, Metadata: photoutil.MetadataKeepAll,
	})
	if result.Width != 50 || result.Height != 100 {
		t.Fatalf("rendered %d × %d, want 50 × 100", result.Width, result.Height)
	}
	img, err := jpeg.Decode(bytes.NewReader(out))
	if err != nil {
		t.Fatal(err)
	}
	// Orientation 6 turns the stored left (red) half to the top.
	if r, _, b, _ := img.At(25, 10).RGBA(); r <= b {
		t.Error("top of the upright photo is not red")
	}
	if o := exifTags(t, out, imagemeta.JPEG)["Orientation"]; o != uint16(1) {
		t.Errorf("orientation = %v, want 1", o)
	}

	_, turned := render(t, src, photoutil.RenderParams{Format: photoutil.RenderPNG, RotationQuarters: 1})
	if turned.Width != 400 || turned.Height != 200 {
		t.Fatalf("turned render is %d × %d, want 400 × 200", turned.Width, turned.Height)
	}
}

// A render never upscales: a long edge over the photo's keeps its size.
func TestRenderNeverUpscales(t *testing.T) {
	_, result := render(t, landscapeJPEG(t, 40, 20), photoutil.RenderParams{Format: photoutil.RenderJPEG, LongEdge: 2048})
	if result.Width != 40 || result.Height != 20 {
		t.Fatalf("rendered %d × %d, want 40 × 20", result.Width, result.Height)
	}
}

// PNG is lossless: an 8-bit source at its own size comes back pixel for
// pixel, transparency and all.
func TestRenderPNGIsLossless(t *testing.T) {
	rng := rand.New(rand.NewPCG(1, 2))
	src := image.NewNRGBA(image.Rect(0, 0, 37, 23))
	for i := range src.Pix {
		src.Pix[i] = uint8(rng.UintN(256))
	}
	var encoded bytes.Buffer
	if err := png.Encode(&encoded, src); err != nil {
		t.Fatal(err)
	}
	out, _ := render(t, encoded.Bytes(), photoutil.RenderParams{Format: photoutil.RenderPNG})
	got, err := png.Decode(bytes.NewReader(out))
	if err != nil {
		t.Fatal(err)
	}
	for y := range 23 {
		for x := range 37 {
			if want := src.NRGBAAt(x, y); color.NRGBAModel.Convert(got.At(x, y)) != want {
				t.Fatalf("pixel (%d, %d) = %v, want %v", x, y, got.At(x, y), want)
			}
		}
	}
}

// A transparent PNG exported to JPEG lies on white, not black.
func TestRenderJPEGFlattensOntoWhite(t *testing.T) {
	var encoded bytes.Buffer
	if err := png.Encode(&encoded, image.NewNRGBA(image.Rect(0, 0, 16, 16))); err != nil {
		t.Fatal(err)
	}
	out, _ := render(t, encoded.Bytes(), photoutil.RenderParams{Format: photoutil.RenderJPEG})
	img, err := jpeg.Decode(bytes.NewReader(out))
	if err != nil {
		t.Fatal(err)
	}
	if r, g, b, _ := img.At(8, 8).RGBA(); r < 0xF000 || g < 0xF000 || b < 0xF000 {
		t.Fatalf("transparent pixel rendered as %v, want white", img.At(8, 8))
	}
}

// A file that is not an image fails before a byte is written.
func TestRenderRefusesWhatItCannotDecode(t *testing.T) {
	var out bytes.Buffer
	_, err := photoutil.Render(photoutil.RenderParams{
		Src: bytes.NewReader([]byte("not an image")), Format: photoutil.RenderJPEG, Dst: &out,
	})
	if err == nil || out.Len() != 0 {
		t.Fatalf("err = %v with %d bytes written, want an error and nothing written", err, out.Len())
	}
}

// RewriteExif drops a location and refuses a block that is not TIFF.
func TestRewriteExif(t *testing.T) {
	if _, err := photoutil.RewriteExif(photoutil.RewriteExifParams{Exif: []byte("nonsense"), Policy: photoutil.MetadataKeepAll}); err == nil {
		t.Error("rewrote a block that is not TIFF")
	}
	out, err := photoutil.RewriteExif(photoutil.RewriteExifParams{Exif: cameraExifBlock(3), Policy: photoutil.MetadataRemoveLocation})
	if err != nil {
		t.Fatal(err)
	}
	if bytes.Contains(out, []byte{0x25, 0x88}) {
		t.Error("rewritten block still points at a GPS IFD")
	}
}

// gpsOnlyExifBlock is a TIFF EXIF block whose IFD0 holds only a GPS pointer.
func gpsOnlyExifBlock() []byte {
	le := binary.LittleEndian
	tiff := []byte("II*\x00\x08\x00\x00\x00")
	// IFD0: 1 entry (GPS pointer to offset 26), next IFD = 0.
	tiff = le.AppendUint16(tiff, 1)
	tiff = append(le.AppendUint32(le.AppendUint16(le.AppendUint16(tiff, 0x8825), 4), 1), le.AppendUint32(nil, 26)...)
	tiff = le.AppendUint32(tiff, 0)
	// GPS IFD at 26: GPSLatitudeRef "N", GPSLatitude 47/1 0/1 0/1 at 56.
	tiff = le.AppendUint16(tiff, 2)
	tiff = append(le.AppendUint32(le.AppendUint16(le.AppendUint16(tiff, 0x0001), 2), 2), 'N', 0, 0, 0)
	tiff = le.AppendUint32(le.AppendUint32(le.AppendUint16(le.AppendUint16(tiff, 0x0002), 5), 3), 56)
	tiff = le.AppendUint32(tiff, 0)
	for _, v := range []uint32{47, 1, 0, 1, 0, 1} {
		tiff = le.AppendUint32(tiff, v)
	}
	return tiff
}

// makerNoteOnlyExifSubIFD is a TIFF EXIF block whose IFD0 has Orientation and
// an Exif IFD pointer whose sub-IFD holds only a dropped MakerNote tag.
func makerNoteOnlyExifSubIFD() []byte {
	le := binary.LittleEndian
	tiff := []byte("II*\x00\x08\x00\x00\x00")
	// IFD0 at 8: Orientation (short=1) + Exif pointer (offset 8+2+24+4 = 38).
	tiff = le.AppendUint16(tiff, 2)
	tiff = append(le.AppendUint32(le.AppendUint16(le.AppendUint16(tiff, 0x0112), 3), 1), 1, 0, 0, 0)
	tiff = append(le.AppendUint32(le.AppendUint16(le.AppendUint16(tiff, 0x8769), 4), 1), le.AppendUint32(nil, 38)...)
	tiff = le.AppendUint32(tiff, 0)
	// Exif IFD at 38: MakerNote (0x927C, 4 bytes inline).
	tiff = le.AppendUint16(tiff, 1)
	tiff = append(le.AppendUint32(le.AppendUint16(le.AppendUint16(tiff, 0x927C), 7), 4), 'N', 'O', 'T', 'E')
	tiff = le.AppendUint32(tiff, 0)
	return tiff
}

// A GPS-only EXIF block under MetadataRemoveLocation leaves nothing to keep,
// so RewriteExif returns nil and Render emits no APP1 or eXIf segment; a
// sub-IFD emptied by tag dropping emits no dangling pointer.
func TestRewriteExifEmptyIFDs(t *testing.T) {
	gpsOnly := gpsOnlyExifBlock()
	rewritten, err := photoutil.RewriteExif(photoutil.RewriteExifParams{
		Exif: gpsOnly, Policy: photoutil.MetadataRemoveLocation, Width: 40, Height: 20,
	})
	if err != nil || len(rewritten) != 0 {
		t.Fatalf("GPS-only rewrite = (%d bytes, %v), want (nil, nil)", len(rewritten), err)
	}

	src := withExif(landscapeJPEG(t, 40, 20), gpsOnly)
	for _, tc := range []struct {
		format     photoutil.RenderFormat
		metaFormat imagemeta.ImageFormat
		marker     []byte
	}{
		{photoutil.RenderJPEG, imagemeta.JPEG, []byte("Exif\x00\x00")},
		{photoutil.RenderPNG, imagemeta.PNG, []byte("eXIf")},
	} {
		t.Run(string(tc.format), func(t *testing.T) {
			out, _ := render(t, src, photoutil.RenderParams{
				Format: tc.format, Metadata: photoutil.MetadataRemoveLocation,
			})
			if _, err := photoutil.ReadExif(bytes.NewReader(out), tc.metaFormat); err != photoutil.ErrNoExif {
				t.Errorf("ReadExif = %v, want ErrNoExif", err)
			}
			if bytes.Contains(out, tc.marker) {
				t.Errorf("output still contains %q segment", tc.marker)
			}
		})
	}

	// Emptied Exif sub-IFD must not leave a dangling pointer in IFD0.
	noSub, err := photoutil.RewriteExif(photoutil.RewriteExifParams{
		Exif: makerNoteOnlyExifSubIFD(), Policy: photoutil.MetadataKeepAll,
	})
	if err != nil {
		t.Fatalf("makerNote-only rewrite: %v", err)
	}
	if _, err := photoutil.RewriteExif(photoutil.RewriteExifParams{
		Exif: noSub, Policy: photoutil.MetadataKeepAll,
	}); err != nil {
		t.Fatalf("re-parsing rewritten block failed (dangling pointer): %v", err)
	}
}

// High-aspect-ratio panoramas keep at least 1 pixel on the short side when
// scaled down to a small long edge.
func TestRenderHighAspectRatio(t *testing.T) {
	for _, tc := range []struct {
		name string
		w, h int
	}{
		{"wide", 2000, 50},
		{"tall", 50, 2000},
	} {
		t.Run(tc.name, func(t *testing.T) {
			src := landscapeJPEG(t, tc.w, tc.h)
			out, result := render(t, src, photoutil.RenderParams{
				Format: photoutil.RenderJPEG, LongEdge: 16, Metadata: photoutil.MetadataRemoveLocation,
			})
			if result.Width < 1 || result.Height < 1 || max(result.Width, result.Height) != 16 {
				t.Fatalf("rendered %d × %d, want long edge 16 and both sides >= 1", result.Width, result.Height)
			}
			cfg, err := jpeg.DecodeConfig(bytes.NewReader(out))
			if err != nil || cfg.Width != result.Width || cfg.Height != result.Height {
				t.Fatalf("decoded %+v, %v; want %d × %d", cfg, err, result.Width, result.Height)
			}
		})
	}
}

// heapSampler records the most heap in use while a render runs.
type heapSampler struct {
	mu   sync.Mutex
	peak uint64
}

func (s *heapSampler) sample() {
	var m runtime.MemStats
	runtime.ReadMemStats(&m)
	s.mu.Lock()
	s.peak = max(s.peak, m.HeapAlloc)
	s.mu.Unlock()
}

func (s *heapSampler) Write(p []byte) (int, error) {
	s.sample()
	return len(p), nil
}

// renderHeapLimit is what exporting a 64 MP JPEG may add to the heap: its
// decode (92 MiB of 4:2:0 YCbCr), the box-reduced copy (27 MiB) and the
// Lanczos pass's scratch, with room for the encoder. It measures about
// 130 MiB, well under the 256 MiB a full-size RGBA copy alone would cost.
const renderHeapLimit = 160 << 20

// A 64 MP photo, the most a decode admits, exports to 2048 px within
// renderHeapLimit, like #1705's 4 GiB zip.
func TestRenderLargePhotoHeap(t *testing.T) {
	if testing.Short() {
		t.Skip("encodes a 64 MP photo")
	}
	const side = 8000
	src := image.NewYCbCr(image.Rect(0, 0, side, side), image.YCbCrSubsampleRatio420)
	for i := range src.Y {
		src.Y[i] = uint8(i)
	}
	path := filepath.Join(t.TempDir(), "large.jpg")
	file, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	if err := jpeg.Encode(file, src, &jpeg.Options{Quality: 80}); err != nil {
		t.Fatal(err)
	}
	if err := file.Close(); err != nil {
		t.Fatal(err)
	}
	src = nil
	file, err = os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()

	// The server runs under a memory limit (memutil), which collects garbage
	// as the heap nears it, so what bounds a device is the live heap. A low
	// GOGC makes the sampled heap track the live heap the same way, instead
	// of the twice-live the default lets garbage reach.
	defer debug.SetGCPercent(debug.SetGCPercent(10))
	runtime.GC()
	var before runtime.MemStats
	runtime.ReadMemStats(&before)
	sampler := &heapSampler{}
	done := make(chan struct{})
	go func() {
		tick := time.NewTicker(5 * time.Millisecond)
		defer tick.Stop()
		for {
			select {
			case <-done:
				return
			case <-tick.C:
				sampler.sample()
			}
		}
	}()
	result, err := photoutil.Render(photoutil.RenderParams{
		Src: file, Format: photoutil.RenderJPEG, LongEdge: 2048, Dst: sampler, Metadata: photoutil.MetadataKeepAll,
	})
	close(done)
	if err != nil {
		t.Fatal(err)
	}
	if result.Width != 2048 || result.Height != 2048 {
		t.Fatalf("rendered %d × %d, want 2048 × 2048", result.Width, result.Height)
	}
	grew := int64(sampler.peak) - int64(before.HeapAlloc)
	t.Logf("heap grew %d MiB", grew>>20)
	if grew > renderHeapLimit {
		t.Fatalf("heap grew %d MiB, over %d MiB", grew>>20, renderHeapLimit>>20)
	}
}
