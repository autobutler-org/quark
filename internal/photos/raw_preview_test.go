package photos

// cspell:ignore IFDs MRM PRVW THMB ftyp moov crx RAF MRW TTW CMT1 Jpg SOF SOI FUJIFILMCCD IIRO IIRS CNCV

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"runtime/debug"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// tinyJPEG encodes a w × h JPEG, its top-left pixel red and the rest blue,
// so a turned image can be told from an upright one.
func tinyJPEG(t *testing.T, w, h int) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			img.Set(x, y, color.RGBA{B: 255, A: 255})
		}
	}
	for y := range h / 2 {
		for x := range w / 2 {
			img.Set(x, y, color.RGBA{R: 255, A: 255})
		}
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, &jpeg.Options{Quality: 95}); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// withExifOrientation puts an APP1 EXIF segment carrying orientation right
// after a JPEG's SOI.
func withExifOrientation(jpg []byte, orientation uint16) []byte {
	tiff := []byte("II*\x00\x08\x00\x00\x00\x01\x00")
	tiff = binary.LittleEndian.AppendUint16(tiff, tiffTagOrientation)
	tiff = binary.LittleEndian.AppendUint16(tiff, 3)
	tiff = binary.LittleEndian.AppendUint32(tiff, 1)
	tiff = binary.LittleEndian.AppendUint16(tiff, orientation)
	tiff = append(tiff, 0, 0, 0, 0, 0, 0)
	payload := append([]byte("Exif\x00\x00"), tiff...)
	out := []byte{0xFF, 0xD8, 0xFF, 0xE1}
	out = binary.BigEndian.AppendUint16(out, uint16(len(payload)+2))
	out = append(out, payload...)
	return append(out, jpg[2:]...)
}

// rawEntry is one inline TIFF directory entry.
type rawEntry struct {
	tag, typ uint16
	count    uint32
	value    uint32
}

// tiffFile builds a TIFF-shaped RAW: blobs and directories are appended and
// their offsets returned, and setIFD0 points the header at a directory.
type tiffFile struct {
	order interface {
		binary.ByteOrder
		binary.AppendByteOrder
	}
	b []byte
}

func newTIFFFile(order interface {
	binary.ByteOrder
	binary.AppendByteOrder
}, magic string) *tiffFile {
	return &tiffFile{order: order, b: append([]byte(magic), 0, 0, 0, 0)}
}

func (f *tiffFile) put(data []byte) uint32 {
	off := uint32(len(f.b))
	f.b = append(f.b, data...)
	if len(f.b)%2 == 1 {
		f.b = append(f.b, 0)
	}
	return off
}

func (f *tiffFile) ifd(next uint32, entries ...rawEntry) uint32 {
	off := uint32(len(f.b))
	f.b = f.order.AppendUint16(f.b, uint16(len(entries)))
	for _, e := range entries {
		f.b = f.order.AppendUint16(f.b, e.tag)
		f.b = f.order.AppendUint16(f.b, e.typ)
		f.b = f.order.AppendUint32(f.b, e.count)
		if e.typ == 3 && e.count == 1 {
			f.b = f.order.AppendUint16(f.b, uint16(e.value))
			f.b = append(f.b, 0, 0)
		} else {
			f.b = f.order.AppendUint32(f.b, e.value)
		}
	}
	f.b = f.order.AppendUint32(f.b, next)
	return off
}

func (f *tiffFile) setIFD0(off uint32) []byte {
	f.order.PutUint32(f.b[4:], off)
	return f.b
}

// jpegAt is the pair of entries that points at a JPEG.
func jpegAt(off uint32, data []byte) []rawEntry {
	return []rawEntry{{tiffTagJPEGOffset, 4, 1, off}, {tiffTagJPEGLength, 4, 1, uint32(len(data))}}
}

func orientationEntry(o uint32) rawEntry { return rawEntry{tiffTagOrientation, 3, 1, o} }

// box is one ISO-BMFF box.
func box(typ string, body ...[]byte) []byte {
	payload := bytes.Join(body, nil)
	out := binary.BigEndian.AppendUint32(nil, uint32(8+len(payload)))
	return append(append(out, typ...), payload...)
}

// cr3JPEGBox is a THMB or PRVW box: the JPEG's length at byte 20, the JPEG at 24.
func cr3JPEGBox(typ string, jpg []byte) []byte {
	head := make([]byte, 12)
	return box(typ, head, binary.BigEndian.AppendUint32(nil, uint32(len(jpg))), jpg)
}

// previewOf runs RawPreview over data and reads the preview it found.
func previewOf(t *testing.T, data []byte) (RawPreviewResult, []byte) {
	t.Helper()
	got, err := RawPreview(RawPreviewParams{Source: bytes.NewReader(data), Size: int64(len(data))})
	if err != nil {
		t.Fatalf("RawPreview: %v", err)
	}
	body, err := io.ReadAll(got.Preview)
	if err != nil {
		t.Fatal(err)
	}
	return got, body
}

func expectPreview(t *testing.T, data, want []byte, orientation int) {
	t.Helper()
	got, body := previewOf(t, data)
	if !bytes.Equal(body, want) {
		t.Errorf("preview is %d bytes at %d, want the %d-byte JPEG", len(body), got.Offset, len(want))
	}
	if got.Offset != int64(bytes.Index(data, want)) || got.Length != int64(len(want)) {
		t.Errorf("offset, length = %d, %d; want %d, %d", got.Offset, got.Length, bytes.Index(data, want), len(want))
	}
	if got.Orientation != orientation {
		t.Errorf("orientation = %d, want %d", got.Orientation, orientation)
	}
}

// A CR2/NEF-shaped TIFF: a small thumbnail in IFD0, a bigger preview as a
// one-strip JPEG in a SubIFD, and the sensor data as a lossless JPEG in
// another. The bigger preview wins and the lossless one is never picked.
func TestRawPreview_TIFFWithSubIFD(t *testing.T) {
	t.Parallel()
	small, big := tinyJPEG(t, 8, 6), tinyJPEG(t, 32, 24)
	// A lossless JPEG claiming far more pixels: SOI then SOF3.
	lossless := []byte{0xFF, 0xD8, 0xFF, 0xC3, 0x00, 0x0B, 0x08, 0x10, 0x00, 0x10, 0x00, 0x01, 0x01, 0x11, 0x00}
	f := newTIFFFile(binary.LittleEndian, "II*\x00")
	smallAt, bigAt, losslessAt := f.put(small), f.put(big), f.put(lossless)
	sensor := f.ifd(0, rawEntry{tiffTagCompression, 3, 1, 7},
		rawEntry{tiffTagStripOffsets, 4, 1, losslessAt}, rawEntry{tiffTagStripByteCounts, 4, 1, uint32(len(lossless))})
	preview := f.ifd(0, rawEntry{tiffTagCompression, 3, 1, 6},
		rawEntry{tiffTagStripOffsets, 4, 1, bigAt}, rawEntry{tiffTagStripByteCounts, 4, 1, uint32(len(big))})
	subs := f.put(binary.LittleEndian.AppendUint32(binary.LittleEndian.AppendUint32(nil, sensor), preview))
	ifd0 := f.ifd(0, append(jpegAt(smallAt, small), orientationEntry(6), rawEntry{tiffTagSubIFDs, 4, 2, subs})...)
	expectPreview(t, f.setIFD0(ifd0), big, 6)
}

func TestRawPreview_BigEndianTIFF(t *testing.T) {
	t.Parallel()
	jpg := tinyJPEG(t, 16, 12)
	f := newTIFFFile(binary.BigEndian, "MM\x00*")
	at := f.put(jpg)
	expectPreview(t, f.setIFD0(f.ifd(0, append(jpegAt(at, jpg), orientationEntry(3))...)), jpg, 3)
}

// The preview in IFD1, the next directory in IFD0's chain.
func TestRawPreview_IFDChain(t *testing.T) {
	t.Parallel()
	jpg := tinyJPEG(t, 16, 12)
	f := newTIFFFile(binary.LittleEndian, "II*\x00")
	at := f.put(jpg)
	ifd1 := f.ifd(0, jpegAt(at, jpg)...)
	expectPreview(t, f.setIFD0(f.ifd(ifd1, orientationEntry(1))), jpg, 1)
}

func TestRawPreview_ORFHeaders(t *testing.T) {
	t.Parallel()
	jpg := tinyJPEG(t, 16, 12)
	for _, magic := range []string{"IIRO", "IIRS"} {
		f := newTIFFFile(binary.LittleEndian, magic)
		at := f.put(jpg)
		expectPreview(t, f.setIFD0(f.ifd(0, append(jpegAt(at, jpg), orientationEntry(8))...)), jpg, 8)
	}
}

// RW2 keeps its preview in JpgFromRaw (0x002E), UNDEFINED bytes at an offset.
func TestRawPreview_RW2JpgFromRaw(t *testing.T) {
	t.Parallel()
	jpg := tinyJPEG(t, 16, 12)
	f := newTIFFFile(binary.LittleEndian, "IIU\x00")
	at := f.put(jpg)
	ifd0 := f.ifd(0, rawEntry{rw2TagJpgFromRaw, 7, uint32(len(jpg)), at}, orientationEntry(1))
	expectPreview(t, f.setIFD0(ifd0), jpg, 1)
}

// RAF has no orientation of its own here, so the preview's EXIF gives it.
func TestRawPreview_RAF(t *testing.T) {
	t.Parallel()
	jpg := withExifOrientation(tinyJPEG(t, 16, 12), 8)
	data := make([]byte, 160)
	copy(data, "FUJIFILMCCD-RAW 0201FF129502")
	binary.BigEndian.PutUint32(data[84:], uint32(len(data)))
	binary.BigEndian.PutUint32(data[88:], uint32(len(jpg)))
	data = append(data, jpg...)
	expectPreview(t, data, jpg, 8)
}

// MRW's TIFF sits in its TTW block, its offsets counted from the block.
func TestRawPreview_MRW(t *testing.T) {
	t.Parallel()
	jpg := tinyJPEG(t, 16, 12)
	f := newTIFFFile(binary.BigEndian, "MM\x00*")
	at := f.put(jpg)
	tiff := f.setIFD0(f.ifd(0, append(jpegAt(at, jpg), orientationEntry(6))...))

	blocks := append([]byte("\x00PRD"), binary.BigEndian.AppendUint32(nil, 8)...)
	blocks = append(blocks, make([]byte, 8)...)
	blocks = append(blocks, "\x00TTW"...)
	blocks = binary.BigEndian.AppendUint32(blocks, uint32(len(tiff)))
	blocks = append(blocks, tiff...)
	data := append([]byte("\x00MRM"), binary.BigEndian.AppendUint32(nil, uint32(len(blocks)))...)
	data = append(data, blocks...)
	data = append(data, make([]byte, 64)...) // the sensor data
	expectPreview(t, data, jpg, 6)
}

// CR3: THMB and the CMT1 TIFF inside moov's Canon uuid box, PRVW in its own
// uuid box. PRVW, the bigger, wins; CMT1 gives the orientation.
func TestRawPreview_CR3(t *testing.T) {
	t.Parallel()
	thumb, prvw := tinyJPEG(t, 8, 6), tinyJPEG(t, 32, 24)
	cmt := newTIFFFile(binary.LittleEndian, "II*\x00")
	cmt1 := cmt.setIFD0(cmt.ifd(0, orientationEntry(8)))
	data := bytes.Join([][]byte{
		box("ftyp", []byte("crx \x00\x00\x00\x01crx isom")),
		box("moov", box("uuid", cr3CanonUUID, box("CNCV", []byte("CanonCR3_001/00.09.00/00.00.00")),
			box("CMT1", cmt1), cr3JPEGBox("THMB", thumb))),
		box("uuid", cr3PreviewUUID, make([]byte, 8), cr3JPEGBox("PRVW", prvw)),
		box("mdat", make([]byte, 32)),
	}, nil)
	expectPreview(t, data, prvw, 8)
}

// A preview found is the image DecodeRaw returns, turned upright on request.
func TestDecodeRaw_FromNamespace(t *testing.T) {
	t.Setenv("PATH", t.TempDir())
	jpg := tinyJPEG(t, 16, 12)
	f := newTIFFFile(binary.LittleEndian, "II*\x00")
	at := f.put(jpg)
	data := f.setIFD0(f.ifd(0, append(jpegAt(at, jpg), orientationEntry(6))...))
	ctx := context.Background()
	fsys := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	if err := fsys.Write(ctx, "photo.cr2", bytes.NewReader(data), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	raw, err := DecodeRaw(DecodeRawParams{Ctx: ctx, FS: fsys, RelPath: "photo.cr2"})
	if err != nil {
		t.Fatalf("DecodeRaw: %v", err)
	}
	if b := raw.Image.Bounds(); b.Dx() != 16 || b.Dy() != 12 || raw.Orientation != 6 {
		t.Errorf("decoded %v orientation %d, want 16×12 orientation 6", b, raw.Orientation)
	}
	if b := raw.Upright().Bounds(); b.Dx() != 12 || b.Dy() != 16 {
		t.Errorf("upright is %v, want 12×16", b)
	}
	thumb, err := GenerateRawThumbnail(GenerateRawThumbnailParams{Ctx: ctx, FS: fsys, RelPath: "photo.cr2", Width: 6, Height: 8})
	if err != nil || thumb.DHash == "" {
		t.Fatalf("GenerateRawThumbnail: %v, dhash %q", err, thumb.DHash)
	}
}

// A RAW with no preview and no tool on PATH fails the way it always has: the
// same error, and the same index reason.
func TestDecodeRaw_NoPreviewNoTool(t *testing.T) {
	t.Setenv("PATH", t.TempDir())
	if IsRawConverterAvailable() {
		t.Fatal("IsRawConverterAvailable() = true with empty PATH, want false")
	}
	path := filepath.Join(t.TempDir(), "photo.cr2")
	if err := os.WriteFile(path, []byte("not a RAW file, and no preview in it"), 0o600); err != nil {
		t.Fatal(err)
	}
	_, err := DHashFile(path)
	if err == nil || !strings.Contains(err.Error(), "no RAW converter available (install dcraw or exiftool)") {
		t.Fatalf("DHashFile = %v, want the missing-converter error", err)
	}
	if got := indexFailureReason("photo.cr2", err); got != IndexFailureMissingConverter {
		t.Errorf("reason = %q, want %q", got, IndexFailureMissingConverter)
	}
	if got := indexFailureReason("photo.cr2", errors.New("decode RAW preview: corrupt")); got != IndexFailureUndecodable {
		t.Errorf("reason for a broken preview = %q, want %q", got, IndexFailureUndecodable)
	}
}

// Malformed files are errors, never panics, and none costs more than a few
// KiB.
func TestRawPreview_Malformed(t *testing.T) {
	jpg := tinyJPEG(t, 16, 12)
	valid := func() []byte {
		f := newTIFFFile(binary.LittleEndian, "II*\x00")
		at := f.put(jpg)
		return f.setIFD0(f.ifd(0, jpegAt(at, jpg)...))
	}()

	loop := newTIFFFile(binary.LittleEndian, "II*\x00")
	loop.put(make([]byte, 8))
	self := uint32(len(loop.b))
	loopData := loop.setIFD0(loop.ifd(self, orientationEntry(1)))

	absurd := newTIFFFile(binary.LittleEndian, "II*\x00")
	absurd.b = binary.LittleEndian.AppendUint16(absurd.b, 0xFFFF)
	absurd.b = append(absurd.b, make([]byte, 64)...)
	absurdData := absurd.setIFD0(8)

	pastEnd := newTIFFFile(binary.LittleEndian, "II*\x00")
	pastEndData := pastEnd.setIFD0(pastEnd.ifd(0, rawEntry{tiffTagJPEGOffset, 4, 1, 0x7FFFFFF0}, rawEntry{tiffTagJPEGLength, 4, 1, 4096}))

	zero := newTIFFFile(binary.LittleEndian, "II*\x00")
	zeroAt := zero.put(jpg)
	zeroData := zero.setIFD0(zero.ifd(0, rawEntry{tiffTagJPEGOffset, 4, 1, zeroAt}, rawEntry{tiffTagJPEGLength, 4, 1, 0}))

	cr3Huge := append(box("ftyp", []byte("crx ")), binary.BigEndian.AppendUint32(nil, 0xFFFFFF00)...)
	cr3Huge = append(cr3Huge, "moov"...)
	cr3Huge = append(cr3Huge, make([]byte, 32)...)

	cases := map[string][]byte{
		"truncated":         valid[:len(valid)-len(jpg)/2],
		"truncated IFD":     valid[:len(valid)-6],
		"offset past end":   pastEndData,
		"IFD loop":          loopData,
		"absurd entries":    absurdData,
		"zero-length":       zeroData,
		"too short":         valid[:10],
		"unknown container": bytes.Repeat([]byte("x"), 64),
		"RAF past end":      append([]byte("FUJIFILMCCD-RAW "), make([]byte, 100)...),
		"MRW no TTW":        append([]byte("\x00MRM\x00\x00\x00\x08\x00PRD\x00\x00\x00\x00"), make([]byte, 16)...),
		"CR3 box too big":   cr3Huge,
	}
	// Fill in the RAF's offset to point past the end.
	binary.BigEndian.PutUint32(cases["RAF past end"][84:], 1<<30)
	binary.BigEndian.PutUint32(cases["RAF past end"][88:], 1<<20)

	for name, data := range cases {
		t.Run(name, func(t *testing.T) {
			src := bytes.NewReader(data)
			var before, after runtime.MemStats
			runtime.ReadMemStats(&before)
			_, err := RawPreview(RawPreviewParams{Source: src, Size: int64(len(data))})
			runtime.ReadMemStats(&after)
			if !errors.Is(err, ErrNoRawPreview) {
				t.Errorf("err = %v, want ErrNoRawPreview", err)
			}
			if n := after.TotalAlloc - before.TotalAlloc; n > 8<<10 {
				t.Errorf("allocated %d bytes", n)
			}
		})
	}
}

// A 100 MiB RAW whose preview sits at the very end is read in place: finding
// and copying out the preview costs a few hundred KiB, not the file (#1705).
func TestRawPreview_LargeFileStreams(t *testing.T) {
	const size = 100 << 20
	jpg := tinyJPEG(t, 64, 48)
	path := filepath.Join(t.TempDir(), "big.nef")
	f, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	head := newTIFFFile(binary.LittleEndian, "II*\x00")
	at := uint32(size - len(jpg))
	header := head.setIFD0(head.ifd(0, jpegAt(at, jpg)...))
	if _, err := f.WriteAt(header, 0); err != nil {
		t.Fatal(err)
	}
	if _, err := f.WriteAt(jpg, int64(at)); err != nil {
		t.Fatal(err)
	}

	defer debug.SetMemoryLimit(debug.SetMemoryLimit(16 << 20))
	runtime.GC()
	var before, after runtime.MemStats
	runtime.ReadMemStats(&before)
	got, err := RawPreview(RawPreviewParams{Source: f, Size: size})
	if err != nil {
		t.Fatalf("RawPreview: %v", err)
	}
	n, err := io.Copy(io.Discard, got.Preview)
	runtime.ReadMemStats(&after)
	if err != nil || n != int64(len(jpg)) || got.Offset != int64(at) {
		t.Fatalf("copied %d bytes from %d (%v), want %d from %d", n, got.Offset, err, len(jpg), at)
	}
	if alloc := after.TotalAlloc - before.TotalAlloc; alloc > 1<<20 {
		t.Errorf("finding and reading the preview allocated %d bytes", alloc)
	}
}
