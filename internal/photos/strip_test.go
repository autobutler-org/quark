package photos_test

// cspell:ignore xpacket xmpmeta Cehi Hzre Tczkc

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"hash/crc32"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"testing"

	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/bep/imagemeta"
)

// tiffEntry is one IFD entry of a fixture. ifd, when set, makes it a LONG
// pointing at that IFD (by index) instead of carrying val.
type tiffEntry struct {
	tag   uint16
	typ   uint16
	count uint32
	val   []byte
	ifd   int
}

// buildTIFF lays out tables (IFD0 first) and their out-of-line values.
func buildTIFF(bo binary.ByteOrder, tables [][]tiffEntry) []byte {
	offs := make([]int, len(tables))
	off := 8
	for i, ifd := range tables {
		offs[i] = off
		off += 2 + 12*len(ifd) + 4
	}
	b := make([]byte, off)
	if bo == binary.LittleEndian {
		copy(b, "II")
	} else {
		copy(b, "MM")
	}
	bo.PutUint16(b[2:], 42)
	bo.PutUint32(b[4:], 8)
	var data []byte
	for i, ifd := range tables {
		p := offs[i]
		bo.PutUint16(b[p:], uint16(len(ifd)))
		for j, e := range ifd {
			q := p + 2 + 12*j
			bo.PutUint16(b[q:], e.tag)
			bo.PutUint16(b[q+2:], e.typ)
			bo.PutUint32(b[q+4:], e.count)
			switch {
			case e.ifd > 0:
				bo.PutUint32(b[q+8:], uint32(offs[e.ifd]))
			case len(e.val) <= 4:
				copy(b[q+8:q+12], e.val)
			default:
				bo.PutUint32(b[q+8:], uint32(off+len(data)))
				data = append(data, e.val...)
				if len(data)%2 == 1 {
					data = append(data, 0)
				}
			}
		}
	}
	return append(b, data...)
}

func ascii(s string) tiffEntry {
	return tiffEntry{typ: 2, count: uint32(len(s) + 1), val: append([]byte(s), 0)}
}

func rationals(bo binary.ByteOrder, pairs ...uint32) []byte {
	b := make([]byte, 4*len(pairs))
	for i, v := range pairs {
		bo.PutUint32(b[4*i:], v)
	}
	return b
}

func withTag(tag uint16, e tiffEntry) tiffEntry {
	e.tag = tag
	return e
}

// fixtureEXIF is an EXIF block with an orientation of 6, a camera, a lens, a
// serial number and a GPS position of 47°36'N 122°19'W.
func fixtureEXIF(bo binary.ByteOrder) []byte {
	orientation := make([]byte, 2)
	bo.PutUint16(orientation, 6)
	return buildTIFF(bo, [][]tiffEntry{
		{
			withTag(0x010F, ascii("FixtureCorp")),
			withTag(0x0110, ascii("Model X100")),
			{tag: 0x0112, typ: 3, count: 1, val: orientation},
			{tag: 0x8769, typ: 4, count: 1, ifd: 1},
			{tag: 0x8825, typ: 4, count: 1, ifd: 2},
		},
		{
			withTag(0xA431, ascii("SERIAL123456")),
			withTag(0xA434, ascii("Fixture 35mm F1.4")),
		},
		{
			{tag: 0x0001, typ: 2, count: 2, val: []byte("N\x00")},
			{tag: 0x0002, typ: 5, count: 3, val: rationals(bo, 47, 1, 36, 1, 0, 1)},
			{tag: 0x0003, typ: 2, count: 2, val: []byte("W\x00")},
			{tag: 0x0004, typ: 5, count: 3, val: rationals(bo, 122, 1, 19, 1, 0, 1)},
		},
	})
}

const fixtureXMP = `<?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>` +
	`<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">` +
	`<rdf:Description rdf:about="" xmlns:exif="http://ns.adobe.com/exif/1.0/" xmlns:tiff="http://ns.adobe.com/tiff/1.0/"` +
	` exif:GPSLatitude="47,36.0N" tiff:Make="FixtureCorp" tiff:Orientation="6">` +
	`<exif:GPSLongitude>122,19.0W</exif:GPSLongitude><tiff:Model>Model X100</tiff:Model>` +
	`</rdf:Description></rdf:RDF></x:xmpmeta><?xpacket end="w"?>`

// fixturePixels is a small image with enough structure that a changed pixel
// would show.
func fixturePixels() image.Image {
	img := image.NewRGBA(image.Rect(0, 0, 32, 16))
	for y := range 16 {
		for x := range 32 {
			img.Set(x, y, color.RGBA{uint8(x * 8), uint8(y * 16), 128, 255})
		}
	}
	return img
}

func jpegSegment(marker byte, payload []byte) []byte {
	seg := []byte{0xFF, marker, 0, 0}
	binary.BigEndian.PutUint16(seg[2:], uint16(len(payload)+2))
	return append(seg, payload...)
}

// fixtureJPEG is a JPEG carrying fixtureEXIF and fixtureXMP.
func fixtureJPEG(t *testing.T, bo binary.ByteOrder) []byte {
	t.Helper()
	var enc bytes.Buffer
	if err := jpeg.Encode(&enc, fixturePixels(), &jpeg.Options{Quality: 90}); err != nil {
		t.Fatal(err)
	}
	out := []byte{0xFF, 0xD8}
	out = append(out, jpegSegment(0xE1, append([]byte("Exif\x00\x00"), fixtureEXIF(bo)...))...)
	out = append(out, jpegSegment(0xE1, append([]byte("http://ns.adobe.com/xap/1.0/\x00"), fixtureXMP...))...)
	return append(out, enc.Bytes()[2:]...)
}

func pngChunk(typ string, data []byte) []byte {
	c := binary.BigEndian.AppendUint32(nil, uint32(len(data)))
	c = append(c, typ...)
	c = append(c, data...)
	crc := crc32.NewIEEE()
	crc.Write([]byte(typ))
	crc.Write(data)
	return append(c, crc.Sum(nil)...)
}

// fixturePNG is a PNG carrying fixtureEXIF in eXIf and fixtureXMP in iTXt.
func fixturePNG(t *testing.T) []byte {
	t.Helper()
	var enc bytes.Buffer
	if err := png.Encode(&enc, fixturePixels()); err != nil {
		t.Fatal(err)
	}
	b := enc.Bytes()
	ihdrEnd := 8 + 8 + 13 + 4
	out := append([]byte{}, b[:ihdrEnd]...)
	out = append(out, pngChunk("eXIf", fixtureEXIF(binary.BigEndian))...)
	out = append(out, pngChunk("iTXt", append([]byte("XML:com.adobe.xmp\x00\x00\x00\x00\x00"), fixtureXMP...))...)
	return append(out, b[ihdrEnd:]...)
}

func riffChunk(typ string, data []byte) []byte {
	c := append([]byte(typ), binary.LittleEndian.AppendUint32(nil, uint32(len(data)))...)
	c = append(c, data...)
	if len(data)%2 == 1 {
		c = append(c, 0)
	}
	return c
}

// fixtureWebP is a WebP container carrying fixtureEXIF and fixtureXMP beside
// an opaque image chunk.
func fixtureWebP() []byte {
	vp8x := make([]byte, 10)
	vp8x[0] = 0x08 | 0x04 // EXIF and XMP present
	body := []byte("WEBP")
	body = append(body, riffChunk("VP8X", vp8x)...)
	body = append(body, riffChunk("VP8L", []byte("not really pixels, kept as they are"))...)
	body = append(body, riffChunk("EXIF", fixtureEXIF(binary.LittleEndian))...)
	body = append(body, riffChunk("XMP ", []byte(fixtureXMP))...)
	return append(append([]byte("RIFF"), binary.LittleEndian.AppendUint32(nil, uint32(len(body)))...), body...)
}

func strip(t *testing.T, src []byte, opts photos.StripOptions) []byte {
	t.Helper()
	result, err := photos.StripMetadata(photos.StripMetadataParams{
		Src:     bytes.NewReader(src),
		Size:    int64(len(src)),
		Options: opts,
	})
	if err != nil {
		t.Fatalf("StripMetadata: %v", err)
	}
	if !result.Supported {
		t.Fatal("StripMetadata reported the fixture unsupported")
	}
	out, err := io.ReadAll(result.File)
	if err != nil {
		t.Fatal(err)
	}
	if len(out) != len(src) {
		t.Fatalf("stripped copy is %d bytes, source %d: stripping must keep the length", len(out), len(src))
	}
	return out
}

// exifOf reads b's EXIF through the same decoder the library index uses.
func exifOf(t *testing.T, b []byte, format imagemeta.ImageFormat) *photos.ExifData {
	t.Helper()
	data, err := photos.DecodeExif(bytes.NewReader(b), format)
	if err != nil {
		t.Fatalf("DecodeExif: %v", err)
	}
	if data == nil {
		return &photos.ExifData{}
	}
	return data
}

// exiftoolTags returns every tag exiftool finds in b, or nil when exiftool
// is not installed, which fails the test in CI (testkit.LookTool). It is the
// independent check the ticket asks for; DecodeExif is the one that always runs.
func exiftoolTags(t *testing.T, b []byte, name string) map[string]any {
	t.Helper()
	tool := testkit.LookTool(t, "exiftool", "make setup/test-tools")
	if tool == "" {
		return nil
	}
	p := filepath.Join(t.TempDir(), name)
	if err := os.WriteFile(p, b, 0o600); err != nil {
		t.Fatal(err)
	}
	out, err := exec.Command(tool, "-j", "-G", "-a", p).Output()
	if err != nil {
		t.Fatalf("exiftool: %v", err)
	}
	var tags []map[string]any
	if err := json.Unmarshal(out, &tags); err != nil || len(tags) != 1 {
		t.Fatalf("exiftool output: %v %s", err, out)
	}
	return tags[0]
}

func assertNoLocation(t *testing.T, b []byte, format imagemeta.ImageFormat, name string) {
	t.Helper()
	if exifOf(t, b, format).HasGPS {
		t.Error("DecodeExif still finds a GPS position")
	}
	for _, leak := range []string{"47,36.0N", "122,19.0W", "GPSLatitude", "GPSLongitude"} {
		if bytes.Contains(b, []byte(leak)) {
			t.Errorf("copy still contains %q", leak)
		}
	}
	for key := range exiftoolTags(t, b, name) {
		if bytes.Contains([]byte(key), []byte("GPS")) {
			t.Errorf("exiftool still finds %s", key)
		}
	}
}

func TestStripMetadata_JPEGLosesLocationAndKeepsTheRest(t *testing.T) {
	t.Parallel()
	for _, bo := range []binary.ByteOrder{binary.LittleEndian, binary.BigEndian} {
		t.Run(bo.String(), func(t *testing.T) {
			src := fixtureJPEG(t, bo)
			before := exifOf(t, src, imagemeta.JPEG)
			if !before.HasGPS || before.Make != "FixtureCorp" {
				t.Fatalf("fixture is not what it claims: %+v", before)
			}
			if tags := exiftoolTags(t, src, "source.jpg"); tags != nil && tags["EXIF:GPSLatitude"] == nil {
				t.Fatalf("exiftool finds no GPS in the fixture: %v", tags)
			}

			out := strip(t, src, photos.StripOptions{Location: true})
			assertNoLocation(t, out, imagemeta.JPEG, "photo.jpg")

			after := exifOf(t, out, imagemeta.JPEG)
			if after.Orientation != 6 {
				t.Errorf("orientation = %d, want 6 kept", after.Orientation)
			}
			if after.Make != "FixtureCorp" || after.Model != "Model X100" || after.LensModel != "Fixture 35mm F1.4" {
				t.Errorf("camera details went with the location: %+v", after)
			}
			if !bytes.Contains(out, []byte("SERIAL123456")) {
				t.Error("serial number went with the location")
			}
			assertSamePixels(t, src, out)
		})
	}
}

func TestStripMetadata_JPEGCameraOptionRemovesCameraDetails(t *testing.T) {
	t.Parallel()
	src := fixtureJPEG(t, binary.LittleEndian)
	out := strip(t, src, photos.StripOptions{Location: true, Camera: true})
	assertNoLocation(t, out, imagemeta.JPEG, "photo.jpg")
	after := exifOf(t, out, imagemeta.JPEG)
	if after.Make != "" || after.Model != "" || after.LensModel != "" {
		t.Errorf("camera details kept: %+v", after)
	}
	for _, leak := range []string{"FixtureCorp", "Model X100", "SERIAL123456", "Fixture 35mm"} {
		if bytes.Contains(out, []byte(leak)) {
			t.Errorf("copy still contains %q", leak)
		}
	}
	if after.Orientation != 6 {
		t.Errorf("orientation = %d, want 6 kept", after.Orientation)
	}
	assertSamePixels(t, src, out)
}

func TestStripMetadata_CameraAloneKeepsLocation(t *testing.T) {
	t.Parallel()
	src := fixtureJPEG(t, binary.BigEndian)
	out := strip(t, src, photos.StripOptions{Camera: true})
	after := exifOf(t, out, imagemeta.JPEG)
	if !after.HasGPS {
		t.Error("location went though only camera details were asked")
	}
	if after.Make != "" {
		t.Errorf("make kept: %q", after.Make)
	}
}

func TestStripMetadata_NothingAskedIsByteIdentical(t *testing.T) {
	t.Parallel()
	src := fixtureJPEG(t, binary.LittleEndian)
	result, err := photos.StripMetadata(photos.StripMetadataParams{Src: bytes.NewReader(src), Size: int64(len(src))})
	if err != nil {
		t.Fatal(err)
	}
	out, _ := io.ReadAll(result.File)
	if !bytes.Equal(out, src) {
		t.Error("a copy with nothing to strip differs from the stored file")
	}
}

func TestStripMetadata_LeavesTheSourceUntouched(t *testing.T) {
	t.Parallel()
	src := fixtureJPEG(t, binary.LittleEndian)
	stored := bytes.Clone(src)
	strip(t, src, photos.StripOptions{Location: true, Camera: true})
	if !bytes.Equal(src, stored) {
		t.Error("stripping wrote to the stored bytes")
	}
}

func TestStripMetadata_RandomAccessMatchesASequentialRead(t *testing.T) {
	t.Parallel()
	src := fixtureJPEG(t, binary.LittleEndian)
	full := strip(t, src, photos.StripOptions{Location: true})
	result, err := photos.StripMetadata(photos.StripMetadataParams{
		Src: bytes.NewReader(src), Size: int64(len(src)), Options: photos.StripOptions{Location: true},
	})
	if err != nil {
		t.Fatal(err)
	}
	// Every window, including ones that start or end inside a patched range,
	// reads what the whole copy holds there.
	for _, w := range [][2]int{{0, 7}, {5, 40}, {20, 90}, {100, 300}, {len(src) - 50, len(src)}} {
		buf := make([]byte, w[1]-w[0])
		if _, err := result.File.Seek(int64(w[0]), io.SeekStart); err != nil {
			t.Fatal(err)
		}
		if _, err := io.ReadFull(result.File, buf); err != nil {
			t.Fatal(err)
		}
		if !bytes.Equal(buf, full[w[0]:w[1]]) {
			t.Errorf("bytes %d-%d differ from the sequential read", w[0], w[1])
		}
	}
}

func TestStripMetadata_PNG(t *testing.T) {
	t.Parallel()
	src := fixturePNG(t)
	if !exifOf(t, src, imagemeta.PNG).HasGPS {
		t.Fatal("fixture carries no GPS")
	}
	out := strip(t, src, photos.StripOptions{Location: true})
	assertNoLocation(t, out, imagemeta.PNG, "photo.png")
	if got := exifOf(t, out, imagemeta.PNG); got.Orientation != 6 || got.Make != "FixtureCorp" {
		t.Errorf("PNG lost more than its location: %+v", got)
	}
	// image/png checks every chunk's CRC, so a decode proves they were
	// rewritten.
	assertSamePixels(t, src, out)
}

func TestStripMetadata_PNGCompressedXMPGoesWhole(t *testing.T) {
	t.Parallel()
	var enc bytes.Buffer
	if err := png.Encode(&enc, fixturePixels()); err != nil {
		t.Fatal(err)
	}
	b := enc.Bytes()
	ihdrEnd := 8 + 8 + 13 + 4
	// Compression flag 1: the text is not GPS-readable without inflating it,
	// so the chunk has to go.
	src := append(append(append([]byte{}, b[:ihdrEnd]...),
		pngChunk("iTXt", append([]byte("XML:com.adobe.xmp\x00\x01\x00\x00\x00"), "GPSLatitude compressed"...))...),
		b[ihdrEnd:]...)
	out := strip(t, src, photos.StripOptions{Location: true})
	if bytes.Contains(out, []byte("GPSLatitude")) || bytes.Contains(out, []byte("iTXt")) {
		t.Error("compressed XMP chunk survived")
	}
	assertSamePixels(t, src, out)
}

func TestStripMetadata_WebP(t *testing.T) {
	t.Parallel()
	src := fixtureWebP()
	out := strip(t, src, photos.StripOptions{Location: true})
	for _, leak := range []string{"47,36.0N", "122,19.0W", "GPSLatitude", "GPSLongitude"} {
		if bytes.Contains(out, []byte(leak)) {
			t.Errorf("copy still contains %q", leak)
		}
	}
	if !bytes.Contains(out, []byte("not really pixels, kept as they are")) {
		t.Error("image chunk changed")
	}
	// The EXIF chunk still parses, with orientation and camera but no GPS.
	i := bytes.Index(out, []byte("EXIF"))
	n := int(binary.LittleEndian.Uint32(out[i+4:]))
	exif := out[i+8 : i+8+n]
	jpegWrapped := append([]byte{0xFF, 0xD8}, jpegSegment(0xE1, append([]byte("Exif\x00\x00"), exif...))...)
	jpegWrapped = append(jpegWrapped, 0xFF, 0xD9)
	got := exifOf(t, jpegWrapped, imagemeta.JPEG)
	if got.HasGPS || got.Orientation != 6 || got.Make != "FixtureCorp" {
		t.Errorf("WebP EXIF after strip: %+v", got)
	}
}

func TestStripMetadata_OtherFormatsAreUnsupportedAndUnchanged(t *testing.T) {
	t.Parallel()
	for name, src := range map[string][]byte{
		"heic": append([]byte("\x00\x00\x00\x18ftyp"+"heic"), make([]byte, 64)...),
		"tiff": append([]byte("II*\x00"), make([]byte, 64)...),
		"text": []byte("hello"),
	} {
		t.Run(name, func(t *testing.T) {
			result, err := photos.StripMetadata(photos.StripMetadataParams{
				Src: bytes.NewReader(src), Size: int64(len(src)), Options: photos.StripOptions{Location: true},
			})
			if err != nil {
				t.Fatal(err)
			}
			if result.Supported {
				t.Error("reported supported")
			}
			out, _ := io.ReadAll(result.File)
			if !bytes.Equal(out, src) {
				t.Error("an unsupported file changed")
			}
		})
	}
}

func TestStripMetadata_MalformedEXIFIsZeroedWhole(t *testing.T) {
	t.Parallel()
	// A GPS pointer past the end of the block: the block cannot be walked, so
	// all of it goes rather than any of it staying.
	exif := fixtureEXIF(binary.LittleEndian)
	exif = exif[:len(exif)-20]
	src := []byte{0xFF, 0xD8}
	src = append(src, jpegSegment(0xE1, append([]byte("Exif\x00\x00"), exif...))...)
	var enc bytes.Buffer
	_ = jpeg.Encode(&enc, fixturePixels(), nil)
	src = append(src, enc.Bytes()[2:]...)
	out := strip(t, src, photos.StripOptions{Location: true})
	start := 2 + 4 + 6
	if !bytes.Equal(out[start:start+len(exif)], make([]byte, len(exif))) {
		t.Error("malformed EXIF was not zeroed")
	}
	assertSamePixels(t, src, out)
}

func TestStripMetadata_TruncatedJPEGCannotBeStripped(t *testing.T) {
	t.Parallel()
	src := fixtureJPEG(t, binary.LittleEndian)[:40]
	_, err := photos.StripMetadata(photos.StripMetadataParams{
		Src: bytes.NewReader(src), Size: int64(len(src)), Options: photos.StripOptions{Location: true},
	})
	if err == nil {
		t.Fatal("a JPEG cut off inside its EXIF was stripped")
	}
}

func TestStripMetadata_MPFSecondaryImageIsStrippedToo(t *testing.T) {
	t.Parallel()
	primary := fixtureJPEG(t, binary.BigEndian)
	secondary := fixtureJPEG(t, binary.LittleEndian)
	// MP index: one IFD with MPEntry naming two images. Offsets count from
	// the MP header, which sits 8 bytes into the APP2 segment.
	entries := make([]byte, 32)
	mpf := buildTIFF(binary.BigEndian, [][]tiffEntry{{{tag: 0xB002, typ: 7, count: 32, val: entries}}})
	app2 := jpegSegment(0xE2, append([]byte("MPF\x00"), mpf...))
	src := append(append([]byte{0xFF, 0xD8}, app2...), primary[2:]...)
	mpHeader := 2 + 4 + 4
	secondaryAt := len(src) - mpHeader
	// The entries are the last 32 bytes of mpf.
	entryOff := mpHeader + len(mpf) - 32
	binary.BigEndian.PutUint32(src[entryOff+16+8:], uint32(secondaryAt))
	src = append(src, secondary...)

	out := strip(t, src, photos.StripOptions{Location: true})
	if exifOf(t, out[len(src)-len(secondary):], imagemeta.JPEG).HasGPS {
		t.Error("the secondary image kept its GPS")
	}
	if exifOf(t, out, imagemeta.JPEG).HasGPS {
		t.Error("the primary image kept its GPS")
	}
}

// TestStripMetadata_LargeJPEGStreamsInBoundedMemory strips a 40 MiB JPEG and
// reads the copy through a small buffer: the heap it costs is the metadata,
// not the file.
func TestStripMetadata_LargeJPEGStreamsInBoundedMemory(t *testing.T) {
	const size = 40 << 20
	head := fixtureJPEG(t, binary.LittleEndian)
	src := &largeJPEG{head: head, size: size}

	runtime.GC()
	var before runtime.MemStats
	runtime.ReadMemStats(&before)

	result, err := photos.StripMetadata(photos.StripMetadataParams{
		Src: src, Size: size, Options: photos.StripOptions{Location: true, Camera: true},
	})
	if err != nil {
		t.Fatal(err)
	}
	n, err := io.CopyBuffer(io.Discard, struct{ io.Reader }{result.File}, make([]byte, 32<<10))
	if err != nil || n != size {
		t.Fatalf("copied %d bytes, err %v", n, err)
	}

	var after runtime.MemStats
	runtime.ReadMemStats(&after)
	if grew := after.TotalAlloc - before.TotalAlloc; grew > 4<<20 {
		t.Errorf("stripping a %d MiB photo allocated %d KiB", size>>20, grew>>10)
	}
}

// largeJPEG is a JPEG of size bytes that exists only as its header: the rest
// reads as filler, so the test holds no 40 MiB buffer of its own.
type largeJPEG struct {
	head []byte
	size int64
}

func (l *largeJPEG) ReadAt(p []byte, off int64) (int, error) {
	if off >= l.size {
		return 0, io.EOF
	}
	n := 0
	for n < len(p) && off+int64(n) < l.size {
		pos := off + int64(n)
		if pos < int64(len(l.head)) {
			p[n] = l.head[pos]
		} else {
			p[n] = 0x55
		}
		n++
	}
	if n < len(p) {
		return n, io.EOF
	}
	return n, nil
}

func assertSamePixels(t *testing.T, a, b []byte) {
	t.Helper()
	imgA, _, err := image.Decode(bytes.NewReader(a))
	if err != nil {
		t.Fatalf("decode source: %v", err)
	}
	imgB, _, err := image.Decode(bytes.NewReader(b))
	if err != nil {
		t.Fatalf("decode stripped copy: %v", err)
	}
	if imgA.Bounds() != imgB.Bounds() {
		t.Fatalf("bounds %v != %v", imgA.Bounds(), imgB.Bounds())
	}
	for y := imgA.Bounds().Min.Y; y < imgA.Bounds().Max.Y; y++ {
		for x := imgA.Bounds().Min.X; x < imgA.Bounds().Max.X; x++ {
			if imgA.At(x, y) != imgB.At(x, y) {
				t.Fatalf("pixel %d,%d differs", x, y)
			}
		}
	}
}
