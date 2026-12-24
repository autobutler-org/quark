package photos

// cspell:ignore irot imir

import (
	"bufio"
	"bytes"
	"compress/zlib"
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"github.com/KononK/resize"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/bep/imagemeta"
	"golang.org/x/image/tiff"
	"golang.org/x/image/tiff/lzw"
	"hash/crc32"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"time"
)

// MaxDecodePixels is the most pixels any image other than a TIFF is decoded
// at. A decoder sizes its pixel buffer from the header alone, so a few
// hundred bytes of PNG claiming 16k × 16k ask for a gigabyte (#2762). 64 MP
// admits a 48 MP phone photo with room to spare and costs at most 256 MiB of
// 8-bit RGBA.
const MaxDecodePixels = 64_000_000

// MaxDecodeBytes is the most memory a full decode may ask for, counted from
// the header: four bytes a pixel, eight when samples are 16-bit. It is what
// [MaxDecodePixels] of 8-bit RGBA costs, and it also stops a 16-bit image
// under the pixel cap from taking twice that (#4199).
const MaxDecodeBytes = 256 << 20

// LargeImageLongSide is the long side, in pixels, an oversized TIFF is
// rendered at. It is the TIFF's thumbnail source, its hash source, and its
// full view.
const LargeImageLongSide = 4096

// MaxStreamedPixels bounds the TIFF an oversized decode will stream through:
// a few kilobytes of compressed TIFF can claim a terapixel, and streaming
// costs CPU in proportion to the pixels even when memory stays flat.
const MaxStreamedPixels = 4_000_000_000

// ErrImageTooLarge reports an image whose header claims more than
// [MaxDecodePixels] pixels or [MaxDecodeBytes] of decoded pixels, and that
// cannot be rendered smaller instead. It is refused before any pixel is
// decoded.
var ErrImageTooLarge error = serverutil.NewHttpError(http.StatusRequestEntityTooLarge, "image is too large to decode")

// DecodeImage decodes an image after checking from its header alone that it
// fits [MaxDecodePixels] and [MaxDecodeBytes]. Every full decode of a user's
// image goes through here.
//
// A TIFF from a source that reads at an offset (a vfs.File, an os.File, a
// bytes.Reader) is read in place, never buffered. One over the byte budget
// is not refused: it decodes from a reduced-resolution directory the file
// already has, or else streams row by row or tile by tile into an image of
// at most [LargeImageLongSide] on its long side. Only a TIFF the streaming
// decoder cannot read (JPEG compression, separate planes, CMYK, floating
// point, …) is [ErrImageTooLarge].
//
// An AVIF is read in place from a source that reads at an offset. From a
// stream it is buffered to be parsed, up to [maxBufferedAVIFBytes], and one
// larger is [ErrImageTooLarge]. The decoder applies the AVIF's own rotation
// and mirror (irot, imir), so the result is upright.
//
// A JPEG XL is read in place from a source that reads at an offset and
// buffered up to [maxBufferedJXLBytes] from a stream. Its header is checked
// against [MaxJXLDecodePixels] and [MaxDecodeBytes] before decoding, and the
// decoder applies the codestream's own orientation so the result is upright.
//
// A HEIC is held in memory to be parsed, up to [maxBufferedHEICBytes], and
// comes out upright as an AVIF does ([decodeHEIC]).
//
// A seekable r is rewound after the header is read. A stream is replayed from
// the bytes the header read consumed, which for JPEG, PNG, GIF, WebP and BMP
// is the header; the TIFF decoder reads a stream whole either way.
func DecodeImage(r io.Reader) (image.Image, string, error) {
	var head bytes.Buffer
	rs, seekable := r.(io.ReadSeeker)
	var start int64
	var configSource io.Reader
	if seekable {
		var err error
		if start, err = rs.Seek(0, io.SeekCurrent); err != nil {
			return nil, "", fmt.Errorf("decode image: %w", err)
		}
		if ra, ok := r.(io.ReaderAt); ok {
			section, err := sectionFrom(ra, rs, start)
			if err != nil {
				return nil, "", err
			}
			if img, handled, err := decodeTIFFAt(section); handled {
				return img, "tiff", err
			}
			if isAVIFAt(section) {
				img, err := decodeAVIF(section)
				return img, "avif", err
			}
			if isHEICAt(section) {
				img, err := decodeHEIC(section)
				return img, "heic", err
			}
			if isJXLAt(section) {
				img, err := decodeJXL(section)
				return img, "jxl", err
			}
		} else if isAVIFStart(rs, start) {
			section, err := bufferAVIF(rs)
			if err != nil {
				return nil, "", err
			}
			img, err := decodeAVIF(section)
			return img, "avif", err
		} else if isHEICStart(rs, start) {
			img, err := decodeHEIC(rs)
			return img, "heic", err
		} else if isJXLStart(rs, start) {
			img, err := decodeJXLStream(rs)
			return img, "jxl", err
		}
		configSource = rs
	} else {
		buffered := bufio.NewReader(r)
		peek, _ := buffered.Peek(max(avifSniffBytes, jxlSniffBytes))
		if isAVIFHeader(peek) {
			section, err := bufferAVIF(buffered)
			if err != nil {
				return nil, "", err
			}
			img, err := decodeAVIF(section)
			return img, "avif", err
		}
		if isHEICHeader(peek) {
			img, err := decodeHEIC(buffered)
			return img, "heic", err
		}
		if isJXLHeader(peek) {
			img, err := decodeJXLStream(buffered)
			return img, "jxl", err
		}
		r = buffered
		configSource = io.TeeReader(r, &head)
	}

	cfg, _, err := image.DecodeConfig(configSource)
	if err != nil {
		return nil, "", fmt.Errorf("decode image header: %w", err)
	}
	if err := checkDecodeBudget(cfg); err != nil {
		return nil, "", err
	}

	source := io.MultiReader(&head, r)
	if seekable {
		if _, err := rs.Seek(start, io.SeekStart); err != nil {
			return nil, "", fmt.Errorf("decode image: %w", err)
		}
		source = rs
	}
	img, format, err := image.Decode(source)
	if err != nil {
		return nil, "", fmt.Errorf("decode image: %w", err)
	}
	return img, format, nil
}

// checkDecodeBudget is [ErrImageTooLarge] for an image whose header, cfg,
// claims more than [MaxDecodePixels] pixels or [MaxDecodeBytes] of them.
func checkDecodeBudget(cfg image.Config) error {
	if int64(cfg.Width)*int64(cfg.Height) > MaxDecodePixels {
		return fmt.Errorf("%w: %d × %d is over %d pixels", ErrImageTooLarge, cfg.Width, cfg.Height, MaxDecodePixels)
	}
	if n := decodedBytes(cfg); n > MaxDecodeBytes {
		return fmt.Errorf("%w: %d × %d decodes to %d bytes, over %d", ErrImageTooLarge, cfg.Width, cfg.Height, n, MaxDecodeBytes)
	}
	return nil
}

// sectionFrom is what ra holds from start to its end, rs left at start.
func sectionFrom(ra io.ReaderAt, rs io.Seeker, start int64) (*io.SectionReader, error) {
	end, err := rs.Seek(0, io.SeekEnd)
	if err == nil {
		_, err = rs.Seek(start, io.SeekStart)
	}
	if err != nil {
		return nil, fmt.Errorf("decode image: %w", err)
	}
	return io.NewSectionReader(ra, start, end-start), nil
}

// DecodeImageUpright decodes r as [DecodeImage] does and, when r seeks,
// turns the result upright by the EXIF orientation of its format. It is for
// an image re-encoded for a client, which carries no EXIF to turn it by.
func DecodeImageUpright(r io.Reader) (image.Image, error) {
	img, format, err := DecodeImage(r)
	if err != nil {
		return nil, err
	}
	rs, ok := r.(io.ReadSeeker)
	if !ok {
		return img, nil
	}
	formats := map[string]imagemeta.ImageFormat{
		"jpeg": imagemeta.JPEG,
		"png":  imagemeta.PNG,
		"webp": imagemeta.WebP,
		"tiff": imagemeta.TIFF,
	}
	if orientation := sourceOrientation(rs, formats[format]); orientation > 1 {
		return applyExifOrientation(img, orientation), nil
	}
	return img, nil
}

// decodedBytes is what decoding an image of cfg costs: eight bytes a pixel
// for a 16-bit color model, four otherwise.
func decodedBytes(cfg image.Config) int64 {
	perPixel := int64(4)
	switch cfg.ColorModel {
	case color.RGBA64Model, color.NRGBA64Model:
		perPixel = 8
	}
	return int64(cfg.Width) * int64(cfg.Height) * perPixel
}

// decodeTIFFAt decodes a TIFF held in section, reporting handled false
// when the source is not a TIFF. Within [MaxDecodeBytes] it is x/image's
// decoder, reading in place; over it, the large-image path.
func decodeTIFFAt(section *io.SectionReader) (image.Image, bool, error) {
	head := make([]byte, 4)
	if _, err := section.ReadAt(head, 0); err != nil || !isTIFFHeader(head) {
		return nil, false, nil
	}
	layout, err := readTIFFLayout(section, section.Size())
	if err != nil {
		return nil, true, fmt.Errorf("decode image header: %w", err)
	}
	if layout.dirs[0].decodedBytes() <= MaxDecodeBytes {
		img, err := tiff.Decode(section)
		if err != nil {
			return nil, true, fmt.Errorf("decode image: %w", err)
		}
		return img, true, nil
	}
	ifd, err := layout.largeTIFFSource(MaxDecodeBytes, LargeImageLongSide)
	if err != nil {
		return nil, true, err
	}
	img, err := decodeTIFFStreamed(section, layout.order, ifd, LargeImageLongSide)
	if err != nil {
		return nil, true, fmt.Errorf("decode image: %w", err)
	}
	return img, true, nil
}

// rawToolTimeout bounds each converter. A conversion runs while its request
// holds an IO-semaphore slot, so a tool that hangs on a malformed file would
// otherwise keep that slot until the server restarts (#2752).
const rawToolTimeout = 30 * time.Second

// errNoRawConverter is a RAW with no preview Quark can read itself when
// neither dcraw nor exiftool could convert it either.
var errNoRawConverter = errors.New("no RAW converter available (install dcraw or exiftool)")

// DecodeRawParams names a camera RAW in a namespace.
type DecodeRawParams struct {
	// Ctx bounds the open and, for a file with no preview, the host-path lookup.
	Ctx context.Context
	// FS is the namespace holding the file.
	FS vfs.VFS
	// RelPath is the file's path inside FS.
	RelPath string
}

// DecodeRawResult is a RAW's decoded preview, as stored.
type DecodeRawResult struct {
	// Image is the preview's pixels, not yet turned upright.
	Image image.Image
	// Orientation is the EXIF orientation that turns Image upright.
	Orientation int
}

// Upright is the preview turned by its orientation.
func (r DecodeRawResult) Upright() image.Image {
	return applyExifOrientation(r.Image, r.Orientation)
}

// DecodeRaw decodes the JPEG preview a camera RAW carries, read in place from
// the namespace by [RawPreview]. Only a file with no preview goes to dcraw,
// then exiftool, by its host path; a namespace with no host path has no
// fallback.
func DecodeRaw(params DecodeRawParams) (DecodeRawResult, error) {
	f, err := params.FS.Open(params.Ctx, params.RelPath)
	if err != nil {
		return DecodeRawResult{}, err
	}
	defer f.Close()
	size, err := f.Seek(0, io.SeekEnd)
	if err != nil {
		return DecodeRawResult{}, fmt.Errorf("size %s: %w", params.RelPath, err)
	}
	img, orientation, err := decodeRaw(f, size, func() (string, error) {
		return HostPath(params.Ctx, params.FS, params.RelPath)
	})
	if err != nil {
		return DecodeRawResult{}, err
	}
	return DecodeRawResult{Image: img, Orientation: orientation}, nil
}

// decodeRaw decodes the preview of the RAW held at ra, or, when it has none,
// converts the file at hostPath with an external tool. A preview that is
// found but will not decode is that decode's error: the tools would extract
// the same preview.
func decodeRaw(ra io.ReaderAt, size int64, hostPath func() (string, error)) (image.Image, int, error) {
	preview, err := RawPreview(RawPreviewParams{Source: ra, Size: size})
	if err == nil {
		img, _, err := DecodeImage(preview.Preview)
		if err != nil {
			return nil, 0, fmt.Errorf("decode RAW preview: %w", err)
		}
		return img, preview.Orientation, nil
	}
	path, pathErr := hostPath()
	if pathErr != nil {
		return nil, 0, fmt.Errorf("%w: %w", err, pathErr)
	}
	img, err := RawToJPEG(path)
	if err != nil {
		return nil, 0, err
	}
	return img, 1, nil
}

// RawToJPEG converts a camera RAW file with an external tool, for one with no
// embedded preview [RawPreview] can find. Tries dcraw first, then exiftool,
// each for at most rawToolTimeout.
func RawToJPEG(filePath string) (image.Image, error) {
	for _, convert := range []func(context.Context, string) (image.Image, error){rawViaDcraw, rawViaExiftool} {
		ctx, cancel := context.WithTimeout(context.Background(), rawToolTimeout)
		img, err := convert(ctx, filePath)
		cancel()
		if err == nil {
			return img, nil
		}
	}

	return nil, errNoRawConverter
}

// IsRawFile checks whether a file path has a camera RAW extension.
func IsRawFile(filePath string) bool {
	return storageutil.IsRawImageExtension(filepath.Ext(filePath))
}

// FindRawConverter searches PATH for a supported camera RAW converter
// (dcraw or exiftool) and returns its name and resolved path.
func FindRawConverter() (name, path string, ok bool) {
	for _, cmd := range []string{"dcraw", "exiftool"} {
		if p, err := exec.LookPath(cmd); err == nil {
			return cmd, p, true
		}
	}
	return "", "", false
}

// IsRawConverterAvailable returns true if at least one RAW conversion
// tool is on the PATH. Only a RAW with no embedded preview needs one.
func IsRawConverterAvailable() bool {
	_, _, ok := FindRawConverter()
	return ok
}

// rawViaDcraw extracts the embedded JPEG preview using dcraw -c -e.
func rawViaDcraw(ctx context.Context, filePath string) (image.Image, error) {
	dcraw, err := exec.LookPath("dcraw")
	if err != nil {
		return nil, fmt.Errorf("dcraw not found")
	}

	cmd := rawTool(ctx, dcraw, "-c", "-e", filePath)
	out, err := cmd.Output()
	if err != nil {
		return nil, fmt.Errorf("dcraw: %w", err)
	}

	img, _, err := DecodeImage(bytes.NewReader(out))
	if err != nil {
		return nil, fmt.Errorf("decode dcraw output: %w", err)
	}
	return img, nil
}

// rawViaExiftool extracts the embedded preview using exiftool.
func rawViaExiftool(ctx context.Context, filePath string) (image.Image, error) {
	exiftool, err := exec.LookPath("exiftool")
	if err != nil {
		return nil, fmt.Errorf("exiftool not found")
	}

	tmpDir, err := os.MkdirTemp("", "quark-raw-*")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(tmpDir)

	previewPath := filepath.Join(tmpDir, "preview.jpg")
	cmd := rawTool(ctx, exiftool, "-b", "-PreviewImage", "-w!", previewPath, filePath)
	if err := cmd.Run(); err != nil {
		return nil, fmt.Errorf("exiftool: %w", err)
	}

	// exiftool writes to <basename>.jpg in tmpDir
	matches, _ := filepath.Glob(filepath.Join(tmpDir, "*.jpg"))
	if len(matches) == 0 {
		return nil, fmt.Errorf("exiftool produced no preview")
	}

	f, err := os.Open(matches[0])
	if err != nil {
		return nil, err
	}
	defer f.Close()

	img, _, err := DecodeImage(f)
	if err != nil {
		return nil, fmt.Errorf("decode exiftool output: %w", err)
	}
	return img, nil
}

// rawTool is exec.CommandContext with a WaitDelay, so a tool whose child keeps
// the output pipe open cannot hold Output open after the tool is killed.
func rawTool(ctx context.Context, name string, args ...string) *exec.Cmd {
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.WaitDelay = time.Second
	return cmd
}

// FindRawSensorDecoder searches PATH for a camera RAW sensor decoder that
// streams 16-bit linear PPM from sensor data (#4208): LibRaw's dcraw_emu
// first, then legacy dcraw.
func FindRawSensorDecoder() (name, binPath string, ok bool) {
	for _, cmd := range []string{"dcraw_emu", "dcraw"} {
		if p, err := exec.LookPath(cmd); err == nil {
			return cmd, p, true
		}
	}
	return "", "", false
}

// rawSensorDecodeOptions controls how the external RAW sensor decoder runs.
type rawSensorDecodeOptions struct {
	// HalfSize asks for half-resolution demosaicing (-h), cutting CPU and
	// pixel volume by 4x for fast previews and auto-develop analysis.
	HalfSize bool
	// AutoWB uses whole-image white balance averaging (-a) instead of the
	// camera's as-shot multipliers (-w).
	AutoWB bool
	// RebuildHighlights enables highlight channel reconstruction (-H 5)
	// instead of highlight blending (-H 2).
	RebuildHighlights bool
}

// limitedBytes captures at most limit bytes of stderr for diagnostics without
// letting a noisy child process allocate unbounded memory.
type limitedBytes struct {
	buf   bytes.Buffer
	limit int
}

func (l *limitedBytes) Write(p []byte) (int, error) {
	if rem := l.limit - l.buf.Len(); rem > 0 {
		_, _ = l.buf.Write(p[:min(len(p), rem)])
	}
	return len(p), nil
}

// rawSensorProcess streams 16-bit linear PPM output from dcraw_emu or dcraw.
type rawSensorProcess struct {
	tool   string
	cmd    *exec.Cmd
	cancel context.CancelFunc
	stdout io.ReadCloser
	stderr limitedBytes
}

// startRawSensorDecode launches dcraw_emu (or dcraw) to demosaic hostPath
// into a streaming 16-bit linear sRGB PPM on stdout. The caller must call
// Close when finished reading or on any early error.
func startRawSensorDecode(ctx context.Context, hostPath string, opts rawSensorDecodeOptions) (*rawSensorProcess, error) {
	tool, binPath, ok := FindRawSensorDecoder()
	if !ok {
		return nil, errNoRawConverter
	}
	args := rawSensorArgs(tool, hostPath, opts)
	procCtx, cancel := context.WithCancel(ctx)
	cmd := rawTool(procCtx, binPath, args...)
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		cancel()
		return nil, fmt.Errorf("%s stdout pipe: %w", tool, err)
	}
	proc := &rawSensorProcess{
		tool:   tool,
		cmd:    cmd,
		cancel: cancel,
		stdout: stdout,
		stderr: limitedBytes{limit: 4096},
	}
	cmd.Stderr = &proc.stderr
	if err := cmd.Start(); err != nil {
		cancel()
		return nil, fmt.Errorf("start %s: %w", tool, err)
	}
	return proc, nil
}

// rawSensorArgs builds the CLI flags for streaming 16-bit linear PPM out of
// dcraw_emu or dcraw. Kept pure so unit tests can verify flag choices directly.
func rawSensorArgs(tool, hostPath string, opts rawSensorDecodeOptions) []string {
	wbFlag := "-w"
	if opts.AutoWB {
		wbFlag = "-a"
	}
	highlightMode := "2"
	if opts.RebuildHighlights {
		highlightMode = "5"
	}
	args := []string{"-4", wbFlag, "-H", highlightMode, "-o", "1"}
	if opts.HalfSize {
		args = append(args, "-h")
	} else {
		args = append(args, "-q", "3")
	}
	if tool == "dcraw_emu" {
		args = append(args, "-Z", "-", hostPath)
	} else {
		args = append(args, "-c", hostPath)
	}
	return args
}

// Stdout returns the streaming PPM output pipe.
func (p *rawSensorProcess) Stdout() io.Reader {
	return p.stdout
}

// Abort kills the external decoder early (for example on a decode-budget
// refusal) and reaps the child process.
func (p *rawSensorProcess) Abort() {
	if p == nil {
		return
	}
	p.cancel()
	_ = p.stdout.Close()
	_ = p.cmd.Wait()
}

// Wait drains completion of the decoder process and returns any exit error.
func (p *rawSensorProcess) Wait() error {
	if p == nil {
		return nil
	}
	defer p.cancel()
	_ = p.stdout.Close()
	if err := p.cmd.Wait(); err != nil {
		msg := string(bytes.TrimSpace(p.stderr.buf.Bytes()))
		if msg != "" {
			return fmt.Errorf("%s: %w (%s)", p.tool, err, msg)
		}
		return fmt.Errorf("%s: %w", p.tool, err)
	}
	return nil
}

// ErrNoRawPreview reports a camera RAW in which no embedded JPEG preview
// could be found: an unknown container, a malformed one, or one that carries
// no preview Go can decode.
var ErrNoRawPreview = errors.New("no embedded preview in RAW file")

// RawPreviewParams names a camera RAW file to find the embedded preview of.
type RawPreviewParams struct {
	// Source reads the file at an offset: a vfs.File or an os.File.
	Source io.ReaderAt
	// Size is the file's length in bytes, from Stat.
	Size int64
}

// RawPreviewResult is the largest JPEG preview a RAW file carries.
type RawPreviewResult struct {
	// Preview reads the JPEG in place inside Source; nothing is copied.
	Preview *io.SectionReader
	// Offset is where the JPEG starts in the file.
	Offset int64
	// Length is the JPEG's length in bytes.
	Length int64
	// Orientation is the EXIF orientation that turns the preview upright: the
	// RAW's own (TIFF IFD0, or CR3's CMT1), else the preview's EXIF, else 1.
	Orientation int
}

// The bounds every container walk keeps to, so a malformed file costs an
// error rather than a loop, a panic or a large allocation.
const (
	maxRawIFDs       = 64
	maxRawIFDEntries = 4096
	maxRawSubIFDs    = 64
	maxRawBoxDepth   = 64
	maxRawBoxes      = 4096
	maxRawMRWBlocks  = 64
	maxJPEGSegments  = 256
)

// The TIFF tags a RAW preview is found by, beyond those tiff_large.go names.
const (
	tiffTagJPEGOffset = 0x0201 // JPEGInterchangeFormat
	tiffTagJPEGLength = 0x0202 // JPEGInterchangeFormatLength
	rw2TagJpgFromRaw  = 0x002E // Panasonic RW2 JpgFromRaw
)

// The two Canon CR3 uuid boxes: the one inside moov holding THMB and the
// CMT1 TIFF, and the top-level one holding PRVW.
var (
	cr3CanonUUID   = []byte{0x85, 0xc0, 0xb6, 0x87, 0x82, 0x0f, 0x11, 0xe0, 0x81, 0x11, 0xf4, 0xce, 0x46, 0x2b, 0x6a, 0x48}
	cr3PreviewUUID = []byte{0xea, 0xf4, 0x2b, 0x5e, 0x1c, 0x98, 0x4b, 0x88, 0xb9, 0xfb, 0xb7, 0xdc, 0x40, 0x6e, 0x4d, 0x16}
)

// RawPreview finds the largest JPEG preview embedded in a camera RAW file,
// picking the container by its magic bytes rather than its extension: TIFF
// and its ORF and RW2 variants (CR2, NEF, ARW, DNG, PEF, ...), Fujifilm RAF,
// Minolta MRW and Canon CR3. Of several previews the one with the most pixels
// wins, then the one with the most bytes. Only the headers are read; the
// preview stays in Source and Preview reads it in place. A file with no
// preview, or one too malformed to walk, is [ErrNoRawPreview].
func RawPreview(params RawPreviewParams) (RawPreviewResult, error) {
	if params.Source == nil || params.Size < 16 {
		return RawPreviewResult{}, fmt.Errorf("%w: file is too short", ErrNoRawPreview)
	}
	var head [16]byte
	if _, err := params.Source.ReadAt(head[:], 0); err != nil {
		return RawPreviewResult{}, fmt.Errorf("%w: %w", ErrNoRawPreview, err)
	}
	s := &rawScan{ra: params.Source, size: params.Size}
	var err error
	switch {
	case isRawTIFFHeader(head[:]):
		err = s.tiff(0, params.Size)
	case bytes.HasPrefix(head[:], []byte("FUJIFILMCCD-RAW")):
		err = s.raf()
	case bytes.HasPrefix(head[:], []byte("\x00MRM")):
		err = s.mrw()
	case bytes.Equal(head[4:8], []byte("ftyp")):
		err = s.bmff(0, params.Size, 0)
	default:
		return RawPreviewResult{}, fmt.Errorf("%w: unrecognized container", ErrNoRawPreview)
	}

	best, ok := s.best()
	if !ok {
		if err != nil {
			return RawPreviewResult{}, fmt.Errorf("%w: %w", ErrNoRawPreview, err)
		}
		return RawPreviewResult{}, ErrNoRawPreview
	}
	preview := io.NewSectionReader(params.Source, best.offset, best.length)
	orientation := s.orientation
	if orientation == 0 {
		orientation = GetOrientation(preview, imagemeta.JPEG)
		if _, err := preview.Seek(0, io.SeekStart); err != nil {
			return RawPreviewResult{}, err
		}
	}
	return RawPreviewResult{Preview: preview, Offset: best.offset, Length: best.length, Orientation: orientation}, nil
}

// rawScan collects preview candidates out of one RAW file.
type rawScan struct {
	ra   io.ReaderAt
	size int64
	// orientation is the container's EXIF orientation, 0 until one is read.
	orientation int
	candidates  []rawCandidate
}

// rawCandidate is a byte range that may hold a JPEG preview.
type rawCandidate struct {
	offset, length int64
}

// rawTIFF walks the directories of one TIFF held at base in the file. Every
// offset inside it counts from base.
type rawTIFF struct {
	scan  *rawScan
	base  int64
	size  int64
	order binary.ByteOrder
	seen  map[int64]bool
	dirs  int
}

// isRawTIFFHeader reports whether head starts with a TIFF header or one of
// the variants camera makers use: Olympus ORF's IIRO and IIRS, and
// Panasonic RW2's IIU.
func isRawTIFFHeader(head []byte) bool {
	if isTIFFHeader(head) {
		return true
	}
	for _, magic := range []string{"IIRO", "IIRS", "IIU\x00"} {
		if bytes.HasPrefix(head, []byte(magic)) {
			return true
		}
	}
	return false
}

// readAt reads len(buf) bytes at off, refusing a range outside the file
// before reading it.
func (s *rawScan) readAt(buf []byte, off int64) error {
	if off < 0 || off > s.size-int64(len(buf)) {
		return fmt.Errorf("range %d+%d is outside the %d-byte file", off, len(buf), s.size)
	}
	_, err := s.ra.ReadAt(buf, off)
	return err
}

// add records a candidate the file can hold.
func (s *rawScan) add(offset, length int64) {
	if offset > 0 && length > 0 && offset <= s.size-length {
		s.candidates = append(s.candidates, rawCandidate{offset: offset, length: length})
	}
}

// best is the candidate holding a JPEG Go decodes with the most pixels, then
// the most bytes.
func (s *rawScan) best() (rawCandidate, bool) {
	var best rawCandidate
	var bestPixels int64 = -1
	for _, c := range s.candidates {
		pixels, ok := s.jpegPixels(c)
		if !ok {
			continue
		}
		if pixels > bestPixels || (pixels == bestPixels && c.length > best.length) {
			best, bestPixels = c, pixels
		}
	}
	return best, bestPixels >= 0
}

// jpegPixels reads the frame header of the JPEG c holds. It reports false
// for a range that does not start with a JPEG SOI, or whose frame is one Go
// cannot decode: a lossless JPEG is how many RAWs store the sensor data
// itself, not a preview.
func (s *rawScan) jpegPixels(c rawCandidate) (int64, bool) {
	var b [9]byte
	if err := s.readAt(b[:2], c.offset); err != nil || b[0] != 0xFF || b[1] != 0xD8 {
		return 0, false
	}
	pos, end := c.offset+2, c.offset+c.length
	for range maxJPEGSegments {
		if pos+4 > end || s.readAt(b[:4], pos) != nil || b[0] != 0xFF {
			return 0, false
		}
		switch marker := b[1]; {
		case marker == 0xFF: // fill byte
			pos++
			continue
		case marker == 0xC0 || marker == 0xC1 || marker == 0xC2: // baseline, extended, progressive
			if pos+9 > end || s.readAt(b[:9], pos) != nil {
				return 0, false
			}
			h, w := int64(binary.BigEndian.Uint16(b[5:])), int64(binary.BigEndian.Uint16(b[7:]))
			return w * h, w > 0 && h > 0
		case marker >= 0xC3 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC,
			marker == 0xD9, marker == 0xDA:
			// A frame Go has no decoder for, or the image ended or its
			// scan began with no frame header.
			return 0, false
		}
		n := int64(binary.BigEndian.Uint16(b[2:]))
		if n < 2 {
			return 0, false
		}
		pos += 2 + n
	}
	return 0, false
}

// tiff walks the TIFF held at base for length bytes: IFD0's chain and the
// SubIFDs of each directory, taking the orientation from IFD0.
func (s *rawScan) tiff(base, length int64) error {
	var head [8]byte
	if err := s.readAt(head[:], base); err != nil {
		return fmt.Errorf("tiff header: %w", err)
	}
	t := &rawTIFF{scan: s, base: base, size: length, seen: map[int64]bool{}}
	switch string(head[:2]) {
	case "II":
		t.order = binary.LittleEndian
	case "MM":
		t.order = binary.BigEndian
	default:
		return errors.New("tiff header: no byte-order mark")
	}
	return t.walk(int64(t.order.Uint32(head[4:])), 0, true)
}

// walk reads the directory chain starting at off. A broken directory ends
// its chain and is reported; candidates found before it are kept.
func (t *rawTIFF) walk(off int64, depth int, ifd0 bool) error {
	var errs []error
	for off != 0 && !t.seen[off] {
		if t.dirs >= maxRawIFDs {
			return errors.Join(append(errs, fmt.Errorf("more than %d directories", maxRawIFDs))...)
		}
		t.seen[off] = true
		t.dirs++
		next, subs, err := t.readIFD(off, ifd0)
		if err != nil {
			return errors.Join(append(errs, err)...)
		}
		ifd0 = false
		if depth < 4 {
			for _, sub := range subs {
				if err := t.walk(sub, depth+1, false); err != nil {
					errs = append(errs, err)
				}
			}
		}
		off = next
	}
	return errors.Join(errs...)
}

// readIFD reads the directory at off, records its preview candidates, and
// returns the offsets of the next directory and its SubIFDs.
func (t *rawTIFF) readIFD(off int64, ifd0 bool) (int64, []int64, error) {
	if off < 0 || off > t.size-2 {
		return 0, nil, fmt.Errorf("tiff directory at %d is outside the file", off)
	}
	var countBuf [2]byte
	if err := t.scan.readAt(countBuf[:], t.base+off); err != nil {
		return 0, nil, fmt.Errorf("tiff directory at %d: %w", off, err)
	}
	n := int64(t.order.Uint16(countBuf[:]))
	if n > maxRawIFDEntries {
		return 0, nil, fmt.Errorf("tiff directory at %d claims %d entries", off, n)
	}
	if off+2+n*12 > t.size {
		return 0, nil, fmt.Errorf("tiff directory at %d runs past the end", off)
	}
	// The next-directory offset is optional at the very end of the file.
	withNext := off+2+n*12+4 <= t.size
	buf := make([]byte, n*12, n*12+4)
	if withNext {
		buf = buf[:n*12+4]
	}
	if err := t.scan.readAt(buf, t.base+off+2); err != nil {
		return 0, nil, fmt.Errorf("tiff directory at %d: %w", off, err)
	}

	var compression, stripOffset, stripLength, jpegOffset, jpegLength int64
	var subs []int64
	for i := range n {
		e := buf[i*12 : i*12+12]
		tag, typ, count, value := t.order.Uint16(e), t.order.Uint16(e[2:]), int64(t.order.Uint32(e[4:])), e[8:12]
		switch tag {
		case tiffTagOrientation:
			if v, ok := t.scalar(typ, count, value); ok && ifd0 && v >= 1 && v <= 8 {
				t.scan.orientation = int(v)
			}
		case tiffTagCompression:
			compression, _ = t.scalar(typ, count, value)
		case tiffTagStripOffsets, tiffTagTileOffsets:
			stripOffset, _ = t.scalar(typ, count, value)
		case tiffTagStripByteCounts, tiffTagTileByteCounts:
			stripLength, _ = t.scalar(typ, count, value)
		case tiffTagJPEGOffset:
			jpegOffset, _ = t.scalar(typ, count, value)
		case tiffTagJPEGLength:
			jpegLength, _ = t.scalar(typ, count, value)
		case rw2TagJpgFromRaw:
			if typ == 7 && count > 4 { // UNDEFINED bytes stored at an offset
				t.add(int64(t.order.Uint32(value)), count)
			}
		case tiffTagSubIFDs:
			subs = t.offsets(typ, count, value)
		}
	}
	t.add(jpegOffset, jpegLength)
	if compression == 6 || compression == 7 {
		t.add(stripOffset, stripLength)
	}
	var next int64
	if withNext {
		next = int64(t.order.Uint32(buf[n*12:]))
	}
	return next, subs, nil
}

// add records a candidate at an offset inside this TIFF.
func (t *rawTIFF) add(offset, length int64) {
	if offset > 0 && length > 0 && offset <= t.size-length {
		t.scan.add(t.base+offset, length)
	}
}

// scalar reads a single SHORT or LONG value stored inline. A list (several
// strips or tiles) is not one, and has no single preview in it.
func (t *rawTIFF) scalar(typ uint16, count int64, value []byte) (int64, bool) {
	if count != 1 {
		return 0, false
	}
	switch typ {
	case 3: // SHORT
		return int64(t.order.Uint16(value)), true
	case 4, 13: // LONG, IFD
		return int64(t.order.Uint32(value)), true
	}
	return 0, false
}

// offsets reads the SubIFDs list, at most maxRawSubIFDs of it.
func (t *rawTIFF) offsets(typ uint16, count int64, value []byte) []int64 {
	if typ != 4 && typ != 13 || count < 1 {
		return nil
	}
	count = min(count, maxRawSubIFDs)
	data := value
	if count > 1 {
		at := int64(t.order.Uint32(value))
		if at < 0 || at > t.size-count*4 {
			return nil
		}
		data = make([]byte, count*4)
		if t.scan.readAt(data, t.base+at) != nil {
			return nil
		}
	}
	out := make([]int64, count)
	for i := range out {
		out[i] = int64(t.order.Uint32(data[i*4:]))
	}
	return out
}

// raf reads a Fujifilm RAF's fixed header: the JPEG's offset and length sit
// at byte 84, big-endian.
func (s *rawScan) raf() error {
	var b [8]byte
	if err := s.readAt(b[:], 84); err != nil {
		return fmt.Errorf("raf header: %w", err)
	}
	s.add(int64(binary.BigEndian.Uint32(b[:])), int64(binary.BigEndian.Uint32(b[4:])))
	return nil
}

// mrw walks a Minolta MRW's header blocks to the TTW block, which holds a
// TIFF whose offsets count from the block's start.
func (s *rawScan) mrw() error {
	var b [8]byte
	if err := s.readAt(b[:], 0); err != nil {
		return fmt.Errorf("mrw header: %w", err)
	}
	end := 8 + int64(binary.BigEndian.Uint32(b[4:]))
	if end > s.size {
		return fmt.Errorf("mrw header runs past the end")
	}
	pos := int64(8)
	for range maxRawMRWBlocks {
		if pos+8 > end {
			break
		}
		if err := s.readAt(b[:], pos); err != nil {
			return fmt.Errorf("mrw block at %d: %w", pos, err)
		}
		length := int64(binary.BigEndian.Uint32(b[4:]))
		if length > end-pos-8 {
			return fmt.Errorf("mrw block at %d runs past the header", pos)
		}
		if string(b[:4]) == "\x00TTW" {
			return s.tiff(pos+8, length)
		}
		pos += 8 + length
	}
	return errors.New("mrw: no TTW block")
}

// bmff walks the ISO-BMFF boxes between off and end, the way a Canon CR3 is
// laid out: moov's Canon uuid box holds THMB and the CMT1 TIFF, and a
// top-level uuid box holds PRVW.
func (s *rawScan) bmff(off, end int64, depth int) error {
	if depth > maxRawBoxDepth {
		return fmt.Errorf("boxes nested over %d deep", maxRawBoxDepth)
	}
	for boxes := 0; off+8 <= end; boxes++ {
		if boxes >= maxRawBoxes {
			return fmt.Errorf("more than %d boxes", maxRawBoxes)
		}
		var b [16]byte
		if err := s.readAt(b[:8], off); err != nil {
			return fmt.Errorf("box at %d: %w", off, err)
		}
		size, typ, body := int64(binary.BigEndian.Uint32(b[:])), string(b[4:8]), off+8
		switch size {
		case 0: // to the end
			size = end - off
		case 1: // 64-bit size follows
			if err := s.readAt(b[8:16], off+8); err != nil {
				return fmt.Errorf("box at %d: %w", off, err)
			}
			large := binary.BigEndian.Uint64(b[8:16])
			if large > uint64(end-off) {
				return fmt.Errorf("box at %d runs past its parent", off)
			}
			size, body = int64(large), off+16
		}
		if size < body-off || size > end-off {
			return fmt.Errorf("box at %d has size %d", off, size)
		}
		boxEnd := off + size
		var err error
		switch typ {
		case "moov":
			err = s.bmff(body, boxEnd, depth+1)
		case "uuid":
			err = s.cr3UUID(body, boxEnd, depth)
		case "THMB", "PRVW":
			// Both carry the JPEG's length at byte 20 and the JPEG at 24.
			var n [4]byte
			if off+24 <= boxEnd && s.readAt(n[:], off+20) == nil {
				if length := int64(binary.BigEndian.Uint32(n[:])); length <= boxEnd-off-24 {
					s.add(off+24, length)
				}
			}
		case "CMT1":
			err = s.tiff(body, boxEnd-body)
		}
		if err != nil {
			return err
		}
		off = boxEnd
	}
	return nil
}

// cr3UUID walks the children of a uuid box Canon writes, skipping any other.
func (s *rawScan) cr3UUID(body, end int64, depth int) error {
	var id [16]byte
	if body+16 > end {
		return nil
	}
	if err := s.readAt(id[:], body); err != nil {
		return fmt.Errorf("uuid box at %d: %w", body, err)
	}
	switch {
	case bytes.Equal(id[:], cr3CanonUUID):
		return s.bmff(body+16, end, depth+1)
	case bytes.Equal(id[:], cr3PreviewUUID):
		// Eight bytes of header come between the uuid and the PRVW box.
		return s.bmff(body+24, end, depth+1)
	}
	return nil
}

// The TIFF tags the large-image path reads.
const (
	tiffTagNewSubfileType  = 254
	tiffTagImageWidth      = 256
	tiffTagImageLength     = 257
	tiffTagBitsPerSample   = 258
	tiffTagCompression     = 259
	tiffTagPhotometric     = 262
	tiffTagStripOffsets    = 273
	tiffTagOrientation     = 274
	tiffTagSamplesPerPixel = 277
	tiffTagRowsPerStrip    = 278
	tiffTagStripByteCounts = 279
	tiffTagPlanarConfig    = 284
	tiffTagPredictor       = 317
	tiffTagTileWidth       = 322
	tiffTagTileLength      = 323
	tiffTagTileOffsets     = 324
	tiffTagTileByteCounts  = 325
	tiffTagSubIFDs         = 330
	tiffTagExtraSamples    = 338
	tiffTagSampleFormat    = 339
)

// The compressions the streaming decoder reads.
const (
	tiffCompressionNone        = 1
	tiffCompressionLZW         = 5
	tiffCompressionDeflate     = 8
	tiffCompressionPackBits    = 32773
	tiffCompressionDeflateOld  = 32946
	tiffPhotometricWhiteIsZero = 0
	tiffPhotometricBlackIsZero = 1
	tiffPhotometricRGB         = 2
)

const (
	// maxTIFFDirectories bounds how many directories a file's chains are walked for.
	maxTIFFDirectories = 64
	// maxTIFFArrayBytes bounds one tag's value, such as a strip offset table.
	maxTIFFArrayBytes = 64 << 20
	// maxTIFFChunkBytes bounds one decoded row or tile, the only part of the
	// source the streaming decoder holds at once.
	maxTIFFChunkBytes = 64 << 20
)

// tiffIFD is one image file directory: the parts of it the large-image path
// needs to pick a directory and stream it.
type tiffIFD struct {
	width, height   int64
	newSubfileType  uint64
	bitsPerSample   []uint64
	samplesPerPixel int
	photometric     int64
	compression     int64
	predictor       int64
	planarConfig    int64
	sampleFormat    []uint64
	extraSamples    []uint64
	rowsPerStrip    int64
	stripOffsets    []uint64
	stripByteCounts []uint64
	tileWidth       int64
	tileLength      int64
	tileOffsets     []uint64
	tileByteCounts  []uint64
	subIFDs         []uint64
}

// tiffLayout is a TIFF's byte order and every directory in IFD0's chain and
// its SubIFDs, IFD0 first.
type tiffLayout struct {
	order binary.ByteOrder
	dirs  []tiffIFD
}

// tiffParser reads directories out of a TIFF held at ra.
type tiffParser struct {
	ra    io.ReaderAt
	size  int64
	order binary.ByteOrder
}

// tiffEntry is one directory entry as stored: its value is inline in raw
// when it fits in four bytes, and at offset otherwise.
type tiffEntry struct {
	typ    uint16
	count  uint32
	raw    [4]byte
	offset uint32
}

// isTIFFHeader reports whether head starts with a TIFF byte-order mark and
// magic number.
func isTIFFHeader(head []byte) bool {
	return len(head) >= 4 && (bytes.Equal(head[:4], []byte("II*\x00")) || bytes.Equal(head[:4], []byte("MM\x00*")))
}

// readTIFFLayout reads the header and walks IFD0's chain and the SubIFDs
// (tag 0x014A) of each directory in it. A broken directory after IFD0 ends
// the walk rather than failing it: IFD0 alone is still an image.
func readTIFFLayout(ra io.ReaderAt, size int64) (*tiffLayout, error) {
	var head [8]byte
	if _, err := ra.ReadAt(head[:], 0); err != nil {
		return nil, fmt.Errorf("tiff header: %w", err)
	}
	p := &tiffParser{ra: ra, size: size}
	switch string(head[:2]) {
	case "II":
		p.order = binary.LittleEndian
	case "MM":
		p.order = binary.BigEndian
	default:
		return nil, errors.New("tiff header: no byte-order mark")
	}
	if p.order.Uint16(head[2:]) != 42 {
		return nil, errors.New("tiff header: not a classic TIFF")
	}

	layout := &tiffLayout{order: p.order}
	seen := map[int64]bool{}
	var walk func(off int64, depth int) error
	walk = func(off int64, depth int) error {
		for off != 0 && len(layout.dirs) < maxTIFFDirectories && !seen[off] {
			seen[off] = true
			ifd, next, err := p.readIFD(off)
			if err != nil {
				return err
			}
			layout.dirs = append(layout.dirs, ifd)
			if depth == 0 {
				for _, sub := range ifd.subIFDs {
					_ = walk(int64(sub), 1)
				}
			}
			off = next
		}
		return nil
	}
	if err := walk(int64(p.order.Uint32(head[4:])), 0); err != nil && len(layout.dirs) == 0 {
		return nil, err
	}
	if len(layout.dirs) == 0 {
		return nil, errors.New("tiff: no image directory")
	}
	return layout, nil
}

// readIFD reads the directory at off and the offset of the next one.
func (p *tiffParser) readIFD(off int64) (tiffIFD, int64, error) {
	var countBuf [2]byte
	if _, err := p.ra.ReadAt(countBuf[:], off); err != nil {
		return tiffIFD{}, 0, fmt.Errorf("tiff directory at %d: %w", off, err)
	}
	n := int64(p.order.Uint16(countBuf[:]))
	buf := make([]byte, n*12+4)
	if _, err := p.ra.ReadAt(buf, off+2); err != nil {
		return tiffIFD{}, 0, fmt.Errorf("tiff directory at %d: %w", off, err)
	}
	entries := make(map[uint16]tiffEntry, n)
	for i := range n {
		e := buf[i*12 : i*12+12]
		entry := tiffEntry{typ: p.order.Uint16(e[2:]), count: p.order.Uint32(e[4:]), offset: p.order.Uint32(e[8:])}
		copy(entry.raw[:], e[8:12])
		entries[p.order.Uint16(e)] = entry
	}
	next := int64(p.order.Uint32(buf[n*12:]))

	ifd := tiffIFD{
		samplesPerPixel: 1,
		compression:     tiffCompressionNone,
		predictor:       1,
		planarConfig:    1,
		photometric:     -1,
	}
	one := func(tag uint16, into *int64) error {
		v, err := p.values(entries, tag)
		if err == nil && len(v) > 0 {
			*into = int64(v[0])
		}
		return err
	}
	list := func(tag uint16, into *[]uint64) error {
		v, err := p.values(entries, tag)
		*into = v
		return err
	}
	var spp int64 = 1
	err := errors.Join(
		one(tiffTagImageWidth, &ifd.width),
		one(tiffTagImageLength, &ifd.height),
		one(tiffTagCompression, &ifd.compression),
		one(tiffTagPhotometric, &ifd.photometric),
		one(tiffTagSamplesPerPixel, &spp),
		one(tiffTagRowsPerStrip, &ifd.rowsPerStrip),
		one(tiffTagPlanarConfig, &ifd.planarConfig),
		one(tiffTagPredictor, &ifd.predictor),
		one(tiffTagTileWidth, &ifd.tileWidth),
		one(tiffTagTileLength, &ifd.tileLength),
		list(tiffTagBitsPerSample, &ifd.bitsPerSample),
		list(tiffTagSampleFormat, &ifd.sampleFormat),
		list(tiffTagExtraSamples, &ifd.extraSamples),
		list(tiffTagStripOffsets, &ifd.stripOffsets),
		list(tiffTagStripByteCounts, &ifd.stripByteCounts),
		list(tiffTagTileOffsets, &ifd.tileOffsets),
		list(tiffTagTileByteCounts, &ifd.tileByteCounts),
		list(tiffTagSubIFDs, &ifd.subIFDs),
	)
	if err != nil {
		return tiffIFD{}, 0, fmt.Errorf("tiff directory at %d: %w", off, err)
	}
	if v, _ := p.values(entries, tiffTagNewSubfileType); len(v) > 0 {
		ifd.newSubfileType = v[0]
	}
	if ifd.width <= 0 || ifd.height <= 0 {
		return tiffIFD{}, 0, fmt.Errorf("tiff directory at %d: no image dimensions", off)
	}
	if spp < 1 || spp > 16 {
		return tiffIFD{}, 0, fmt.Errorf("tiff directory at %d: %d samples per pixel", off, spp)
	}
	ifd.samplesPerPixel = int(spp)
	if len(ifd.bitsPerSample) == 0 {
		ifd.bitsPerSample = []uint64{1}
	}
	if ifd.rowsPerStrip <= 0 || ifd.rowsPerStrip > ifd.height {
		ifd.rowsPerStrip = ifd.height
	}
	return ifd, next, nil
}

// values reads an unsigned integer tag as a list. A missing tag is an empty
// list, not an error.
func (p *tiffParser) values(entries map[uint16]tiffEntry, tag uint16) ([]uint64, error) {
	e, ok := entries[tag]
	if !ok {
		return nil, nil
	}
	var width int64
	switch e.typ {
	case 1, 7: // BYTE, UNDEFINED
		width = 1
	case 3: // SHORT
		width = 2
	case 4, 13: // LONG, IFD
		width = 4
	default:
		return nil, fmt.Errorf("tag %d has type %d", tag, e.typ)
	}
	n := int64(e.count) * width
	if n > maxTIFFArrayBytes || n > p.size {
		return nil, fmt.Errorf("tag %d holds %d bytes", tag, n)
	}
	data := e.raw[:]
	if n > 4 {
		data = make([]byte, n)
		if _, err := p.ra.ReadAt(data, int64(e.offset)); err != nil {
			return nil, fmt.Errorf("tag %d: %w", tag, err)
		}
	}
	out := make([]uint64, e.count)
	for i := range out {
		switch width {
		case 1:
			out[i] = uint64(data[i])
		case 2:
			out[i] = uint64(p.order.Uint16(data[i*2:]))
		default:
			out[i] = uint64(p.order.Uint32(data[i*4:]))
		}
	}
	return out, nil
}

// bits is the directory's sample depth, or 0 when its samples differ.
func (ifd *tiffIFD) bits() uint64 {
	for _, b := range ifd.bitsPerSample[1:] {
		if b != ifd.bitsPerSample[0] {
			return 0
		}
	}
	return ifd.bitsPerSample[0]
}

// decodedBytes is what a full decode of the directory costs: four bytes a
// pixel, or eight when its samples are deeper than 8 bits.
func (ifd *tiffIFD) decodedBytes() int64 {
	perPixel := int64(4)
	for _, b := range ifd.bitsPerSample {
		if b > 8 {
			perPixel = 8
		}
	}
	return ifd.width * ifd.height * perPixel
}

func (ifd *tiffIFD) tiled() bool { return ifd.tileWidth > 0 || ifd.tileLength > 0 }

// unsupported says why the streaming decoder cannot read the directory, or ""
// when it can.
func (ifd *tiffIFD) unsupported() string {
	switch ifd.compression {
	case tiffCompressionNone, tiffCompressionLZW, tiffCompressionDeflate, tiffCompressionDeflateOld, tiffCompressionPackBits:
	case 6, 7:
		return "JPEG compression is not supported"
	default:
		return fmt.Sprintf("compression %d is not supported", ifd.compression)
	}
	if ifd.planarConfig != 1 {
		return "planar configuration 2 (separate planes) is not supported"
	}
	for _, f := range ifd.sampleFormat {
		switch f {
		case 1:
		case 3:
			return "floating-point samples are not supported"
		default:
			return fmt.Sprintf("sample format %d is not supported", f)
		}
	}
	if b := ifd.bits(); b != 8 && b != 16 {
		return fmt.Sprintf("%v bits per sample is not supported", ifd.bitsPerSample)
	}
	if ifd.predictor != 1 && ifd.predictor != 2 {
		return fmt.Sprintf("predictor %d is not supported", ifd.predictor)
	}
	spp := ifd.samplesPerPixel
	switch ifd.photometric {
	case tiffPhotometricWhiteIsZero, tiffPhotometricBlackIsZero:
		if spp != 1 && spp != 2 {
			return fmt.Sprintf("grayscale with %d samples per pixel is not supported", spp)
		}
	case tiffPhotometricRGB:
		if spp != 3 && spp != 4 {
			return fmt.Sprintf("RGB with %d samples per pixel is not supported", spp)
		}
	case 3:
		return "palette color is not supported"
	case 5:
		return "CMYK is not supported"
	case 6:
		return "YCbCr is not supported"
	default:
		return fmt.Sprintf("photometric interpretation %d is not supported", ifd.photometric)
	}
	if ifd.tiled() && (ifd.tileWidth <= 0 || ifd.tileLength <= 0) {
		return "a tiled image needs both tile dimensions"
	}
	if ifd.chunkBytes() > maxTIFFChunkBytes {
		return "a row or tile is too large"
	}
	return ""
}

// chunkBytes is the size of the unit the decoder holds at once: one tile, or
// one row of a strip.
func (ifd *tiffIFD) chunkBytes() int64 {
	sampleBytes := int64(ifd.bits() / 8)
	if ifd.tiled() {
		return ifd.tileWidth * ifd.tileLength * int64(ifd.samplesPerPixel) * sampleBytes
	}
	return ifd.width * int64(ifd.samplesPerPixel) * sampleBytes
}

// largeTIFFSource picks the directory to stream an over-budget TIFF from:
// the largest reduced-resolution directory (NewSubfileType bit 0) that fits
// budget and whose long side is at least longSide, or else IFD0 itself.
func (l *tiffLayout) largeTIFFSource(budget int64, longSide int64) (tiffIFD, error) {
	full := l.dirs[0]
	var best *tiffIFD
	for i := 1; i < len(l.dirs); i++ {
		c := &l.dirs[i]
		if c.newSubfileType&1 == 0 || c.decodedBytes() > budget || max(c.width, c.height) < longSide || c.unsupported() != "" {
			continue
		}
		if best == nil || c.width*c.height > best.width*best.height {
			best = c
		}
	}
	if best != nil {
		return *best, nil
	}
	if reason := full.unsupported(); reason != "" {
		return tiffIFD{}, fmt.Errorf("%w: %d × %d TIFF: %s", ErrImageTooLarge, full.width, full.height, reason)
	}
	if full.width*full.height > MaxStreamedPixels {
		return tiffIFD{}, fmt.Errorf("%w: %d × %d TIFF is over %d pixels", ErrImageTooLarge, full.width, full.height, MaxStreamedPixels)
	}
	return full, nil
}

// decodeTIFFStreamed decodes ifd one row (strips) or one tile at a time and
// box-filters it into an image whose long side is at most longSide. It holds
// the output, one row or tile, and the few output rows still being summed;
// never the whole source.
func decodeTIFFStreamed(ra io.ReaderAt, order binary.ByteOrder, ifd tiffIFD, longSide int64) (image.Image, error) {
	if reason := ifd.unsupported(); reason != "" {
		return nil, fmt.Errorf("tiff: %s", reason)
	}
	outW, outH := ifd.width, ifd.height
	if long := max(outW, outH); long > longSide {
		outW = max(1, ifd.width*longSide/long)
		outH = max(1, ifd.height*longSide/long)
	}
	assoc := len(ifd.extraSamples) > 0 && ifd.extraSamples[0] == 1
	sink := newBoxSink(ifd.width, ifd.height, outW, outH, ifd.samplesPerPixel, assoc)
	s := &tiffStream{ra: ra, order: order, ifd: ifd, sink: sink, sampleBytes: int(ifd.bits() / 8)}
	var err error
	if ifd.tiled() {
		err = s.readTiles()
	} else {
		err = s.readStrips()
	}
	if err != nil {
		return nil, fmt.Errorf("tiff: %w", err)
	}
	return sink.out, nil
}

// tiffStream carries one streamed decode.
type tiffStream struct {
	ra          io.ReaderAt
	order       binary.ByteOrder
	ifd         tiffIFD
	sink        *boxSink
	sampleBytes int
	zr          io.ReadCloser
}

func (s *tiffStream) readStrips() error {
	ifd := s.ifd
	strips := (ifd.height + ifd.rowsPerStrip - 1) / ifd.rowsPerStrip
	if int64(len(ifd.stripOffsets)) < strips || int64(len(ifd.stripByteCounts)) < strips {
		return fmt.Errorf("%d strips listed, %d needed", min(len(ifd.stripOffsets), len(ifd.stripByteCounts)), strips)
	}
	row := make([]byte, ifd.chunkBytes())
	for i := range strips {
		r, err := s.open(ifd.stripOffsets[i], ifd.stripByteCounts[i])
		if err != nil {
			return err
		}
		end := min((i+1)*ifd.rowsPerStrip, ifd.height)
		for y := i * ifd.rowsPerStrip; y < end; y++ {
			if _, err := io.ReadFull(r, row); err != nil {
				return fmt.Errorf("strip %d row %d: %w", i, y, err)
			}
			s.undoPredictor(row)
			s.sink.addSpan(y, 0, row, ifd.width, s.sampleBytes, s.order, ifd.photometric == tiffPhotometricWhiteIsZero)
		}
		s.sink.finishRows(end)
	}
	return nil
}

func (s *tiffStream) readTiles() error {
	ifd := s.ifd
	across := (ifd.width + ifd.tileWidth - 1) / ifd.tileWidth
	down := (ifd.height + ifd.tileLength - 1) / ifd.tileLength
	if int64(len(ifd.tileOffsets)) < across*down || int64(len(ifd.tileByteCounts)) < across*down {
		return fmt.Errorf("%d tiles listed, %d needed", min(len(ifd.tileOffsets), len(ifd.tileByteCounts)), across*down)
	}
	tile := make([]byte, ifd.chunkBytes())
	rowBytes := ifd.tileWidth * int64(ifd.samplesPerPixel) * int64(s.sampleBytes)
	for ty := range down {
		for tx := range across {
			i := ty*across + tx
			r, err := s.open(ifd.tileOffsets[i], ifd.tileByteCounts[i])
			if err != nil {
				return err
			}
			if _, err := io.ReadFull(r, tile); err != nil {
				return fmt.Errorf("tile %d: %w", i, err)
			}
			x0 := tx * ifd.tileWidth
			span := min(ifd.tileWidth, ifd.width-x0)
			for ry := range ifd.tileLength {
				y := ty*ifd.tileLength + ry
				if y >= ifd.height {
					break
				}
				row := tile[ry*rowBytes : (ry+1)*rowBytes]
				s.undoPredictor(row)
				s.sink.addSpan(y, x0, row, span, s.sampleBytes, s.order, ifd.photometric == tiffPhotometricWhiteIsZero)
			}
		}
		s.sink.finishRows(min((ty+1)*ifd.tileLength, ifd.height))
	}
	return nil
}

// open returns the decompressed bytes of the strip or tile stored at off.
func (s *tiffStream) open(off, n uint64) (io.Reader, error) {
	section := io.NewSectionReader(s.ra, int64(off), int64(n))
	switch s.ifd.compression {
	case tiffCompressionLZW:
		return lzw.NewReader(section, lzw.MSB, 8), nil
	case tiffCompressionDeflate, tiffCompressionDeflateOld:
		if s.zr == nil {
			zr, err := zlib.NewReader(section)
			if err != nil {
				return nil, fmt.Errorf("deflate: %w", err)
			}
			s.zr = zr
			return zr, nil
		}
		if err := s.zr.(zlib.Resetter).Reset(section, nil); err != nil {
			return nil, fmt.Errorf("deflate: %w", err)
		}
		return s.zr, nil
	case tiffCompressionPackBits:
		return &packBitsReader{r: bufio.NewReader(section)}, nil
	default:
		return section, nil
	}
}

// undoPredictor reverses horizontal differencing (predictor 2) on one row.
func (s *tiffStream) undoPredictor(row []byte) {
	if s.ifd.predictor != 2 {
		return
	}
	ch := s.ifd.samplesPerPixel
	if s.sampleBytes == 1 {
		for i := ch; i < len(row); i++ {
			row[i] += row[i-ch]
		}
		return
	}
	for i := ch; i < len(row)/2; i++ {
		s.order.PutUint16(row[i*2:], s.order.Uint16(row[i*2:])+s.order.Uint16(row[(i-ch)*2:]))
	}
}

// packBitsReader decodes a PackBits stream: a header byte n, then n+1
// literal bytes when n is 0–127, or one byte repeated 1-n times when n is
// -127 to -1. -128 is a no-op.
type packBitsReader struct {
	r       *bufio.Reader
	literal int
	repeat  int
	b       byte
}

func (p *packBitsReader) Read(out []byte) (int, error) {
	n := 0
	for n < len(out) {
		switch {
		case p.literal > 0:
			k, err := io.ReadFull(p.r, out[n:n+min(p.literal, len(out)-n)])
			n += k
			p.literal -= k
			if err != nil {
				return n, err
			}
		case p.repeat > 0:
			k := min(p.repeat, len(out)-n)
			for i := range k {
				out[n+i] = p.b
			}
			n += k
			p.repeat -= k
		default:
			h, err := p.r.ReadByte()
			if err != nil {
				return n, err
			}
			switch hdr := int8(h); {
			case hdr >= 0:
				p.literal = int(hdr) + 1
			case hdr != -128:
				if p.b, err = p.r.ReadByte(); err != nil {
					return n, err
				}
				p.repeat = 1 - int(hdr)
			}
		}
	}
	return n, nil
}

// boxSink averages source pixels into an output image, each output pixel the
// mean of the block of source pixels that maps onto it. Source rows arrive in
// order, in spans; only the output rows still being summed are held.
type boxSink struct {
	srcW, srcH, outW, outH int64
	ch                     int
	// pending holds the sums for output rows base, base+1, ….
	pending [][]uint64
	free    [][]uint64
	base    int64
	out     image.Image
	// is16 is set from the first span: samples are scaled down at flush.
	is16 bool
}

func newBoxSink(srcW, srcH, outW, outH int64, ch int, assoc bool) *boxSink {
	b := &boxSink{srcW: srcW, srcH: srcH, outW: outW, outH: outH, ch: ch}
	rect := image.Rect(0, 0, int(outW), int(outH))
	switch {
	case ch == 1:
		b.out = image.NewGray(rect)
	case ch == 3 || assoc:
		b.out = image.NewRGBA(rect)
	default:
		b.out = image.NewNRGBA(rect)
	}
	return b
}

// rowStart is the first source row that maps onto output row oy.
func (b *boxSink) rowStart(oy int64) int64 { return (oy*b.srcH + b.outH - 1) / b.outH }

// colStart is the first source column that maps onto output column ox.
func (b *boxSink) colStart(ox int64) int64 { return (ox*b.srcW + b.outW - 1) / b.outW }

// row returns the sums for output row oy, starting it if it is new.
func (b *boxSink) row(oy int64) []uint64 {
	for int64(len(b.pending)) <= oy-b.base {
		var r []uint64
		if n := len(b.free); n > 0 {
			r = b.free[n-1]
			b.free = b.free[:n-1]
			clear(r)
		} else {
			r = make([]uint64, b.outW*int64(b.ch))
		}
		b.pending = append(b.pending, r)
	}
	return b.pending[oy-b.base]
}

// addSpan adds count pixels of source row y, starting at column x0, from
// samples stored at sampleBytes each in order.
func (b *boxSink) addSpan(y, x0 int64, samples []byte, count int64, sampleBytes int, order binary.ByteOrder, invert bool) {
	b.is16 = sampleBytes == 2
	sums := b.row(y * b.outH / b.srcH)
	ch := int64(b.ch)
	var maxV uint64 = 255
	if b.is16 {
		maxV = 65535
	}
	for i := range count {
		o := (x0 + i) * b.outW / b.srcW * ch
		for c := range ch {
			var v uint64
			if sampleBytes == 1 {
				v = uint64(samples[i*ch+c])
			} else {
				v = uint64(order.Uint16(samples[(i*ch+c)*2:]))
			}
			if invert && c == 0 {
				v = maxV - v
			}
			sums[o+c] += v
		}
	}
}

// finishRows writes out every output row whose source rows all come before
// srcEnd.
func (b *boxSink) finishRows(srcEnd int64) {
	for len(b.pending) > 0 {
		if next := b.rowStart(b.base + 1); next > srcEnd {
			return
		}
		b.flush(b.base, b.pending[0])
		b.free = append(b.free, b.pending[0])
		b.pending = b.pending[1:]
		b.base++
	}
}

// flush writes the averages of output row oy into the output image.
func (b *boxSink) flush(oy int64, sums []uint64) {
	rows := uint64(b.rowStart(oy+1) - b.rowStart(oy))
	ch := int64(b.ch)
	var shift uint
	if b.is16 {
		shift = 8
	}
	px := make([]uint8, 4)
	for ox := range b.outW {
		n := rows * uint64(b.colStart(ox+1)-b.colStart(ox))
		for c := range ch {
			px[c] = uint8(sums[ox*ch+c] / n >> shift)
		}
		switch img := b.out.(type) {
		case *image.Gray:
			img.Pix[oy*int64(img.Stride)+ox] = px[0]
		case *image.RGBA:
			copy(img.Pix[oy*int64(img.Stride)+ox*4:], expand(px, b.ch))
		case *image.NRGBA:
			copy(img.Pix[oy*int64(img.Stride)+ox*4:], expand(px, b.ch))
		}
	}
}

// expand turns gray, gray+alpha, RGB or RGBA samples into RGBA in place.
func expand(px []uint8, ch int) []uint8 {
	switch ch {
	case 2:
		px[3], px[1], px[2] = px[1], px[0], px[0]
	case 3:
		px[3] = 255
	}
	return px
}

// Bounds on what [IsHDR] reads. None of them is a size a file declares: a
// file that asks for more is treated as holding no gain map.
const (
	// maxHDRImages bounds the images of a JPEG's Multi-Picture index looked
	// into, the primary included. A gain map is the second.
	maxHDRImages = 4
	// maxHDRSegmentBytes is the most a JPEG segment holds.
	maxHDRSegmentBytes = 1 << 16
	// maxHDRMetaBytes bounds the HEIF meta box read whole. An iPhone's is a few
	// tens of kilobytes, tile grid included.
	maxHDRMetaBytes = 4 << 20
)

// The markers a gain map leaves in a photo's metadata.
var (
	// ultraHDRNamespace is the XMP namespace of Android's Ultra HDR (Adobe's
	// gain map), written into the primary image and the gain map both.
	ultraHDRNamespace = []byte("http://ns.adobe.com/hdr-gain-map/1.0/")
	// ultraHDRVersion is the same note under its usual prefix, for a packet
	// that declares the namespace somewhere this read did not reach.
	ultraHDRVersion = []byte("hdrgm:Version")
	// gainMapItem is the newer Android container note naming a gain map among
	// the parts that follow the still.
	gainMapItem = []byte(`Item:Semantic="GainMap"`)
	// appleGainMapNamespace is the XMP namespace of the gain map an iPhone
	// writes after the primary image of a JPEG.
	appleGainMapNamespace = []byte("http://ns.apple.com/HDRGainMap/1.0/")
	// appleGainMapAux is the auxiliary image type an iPhone gives the gain map
	// in a HEIC.
	appleGainMapAux = []byte("urn:com:apple:photo:2020:aux:hdrgainmap")
	// isoGainMapSignature opens the APP2 segment of an ISO 21496-1 gain map,
	// in the primary image and the gain map both.
	isoGainMapSignature = []byte("urn:iso:std:iso:ts:21496:-1\x00")
	// mpfSignature opens the APP2 segment of a JPEG's Multi-Picture index.
	mpfSignature = []byte("MPF\x00")
)

// IsHDR reports whether the photo r, size bytes long, carries a gain map: a
// second image telling an HDR screen how much brighter each part of the photo
// should be. It recognizes Android's Ultra HDR, Apple's HDR gain map and the
// ISO 21496-1 gain map, in a JPEG and in a HEIC or AVIF.
//
// Only the metadata is read: the segments ahead of each JPEG image's data,
// or a HEIF's meta box, whatever the file's size. A file in any other format
// is not HDR, and an error is a failed read.
func IsHDR(r io.ReaderAt, size int64) (bool, error) {
	head := make([]byte, 12)
	if ok, err := readFullAt(r, head, 0, size); err != nil || !ok {
		return false, err
	}
	switch {
	case head[0] == 0xFF && head[1] == 0xD8:
		return jpegHasGainMap(r, size)
	case string(head[4:8]) == "ftyp":
		return heifHasGainMap(r, size)
	}
	return false, nil
}

// jpegHasGainMap looks for a gain map's note in the primary image of a JPEG,
// then in each further image its Multi-Picture index lists. An iPhone notes
// its gain map only on the gain map itself.
func jpegHasGainMap(r io.ReaderAt, size int64) (bool, error) {
	found, others, err := jpegImageNotesGainMap(r, 0, size)
	if err != nil || found {
		return found, err
	}
	for i, offset := range others {
		if i+1 >= maxHDRImages {
			break
		}
		found, _, err := jpegImageNotesGainMap(r, offset, size)
		if err != nil || found {
			return found, err
		}
	}
	return false, nil
}

// jpegImageNotesGainMap walks the segments ahead of the image data of the
// JPEG image starting at offset, and reports whether one notes a gain map.
// It also returns the offsets of the other images a Multi-Picture index in
// this image lists.
func jpegImageNotesGainMap(r io.ReaderAt, offset, size int64) (bool, []int64, error) {
	soi := make([]byte, 2)
	if ok, err := readFullAt(r, soi, offset, size); err != nil || !ok || soi[0] != 0xFF || soi[1] != 0xD8 {
		return false, nil, err
	}
	var others []int64
	pos := offset + 2
	header := make([]byte, 4)
	for range maxMotionSegments {
		ok, err := readFullAt(r, header, pos, size)
		if err != nil || !ok {
			return false, others, err
		}
		marker := header[1]
		// Start of scan: the image data follows, and no metadata after it.
		if header[0] != 0xFF || marker == 0xDA || marker == 0xD9 {
			return false, others, nil
		}
		length := int64(binary.BigEndian.Uint16(header[2:4]))
		if length < 2 {
			return false, others, nil
		}
		if (marker == 0xE1 || marker == 0xE2) && length-2 <= maxHDRSegmentBytes {
			payload := make([]byte, length-2)
			ok, err := readFullAt(r, payload, pos+4, size)
			if err != nil || !ok {
				return false, others, err
			}
			switch {
			case marker == 0xE1 && bytes.HasPrefix(payload, []byte(xmpSignature)):
				if xmpNotesGainMap(payload) {
					return true, others, nil
				}
			case bytes.HasPrefix(payload, isoGainMapSignature):
				return true, others, nil
			case bytes.HasPrefix(payload, mpfSignature):
				// The index's offsets count from the byte after its signature.
				others = mpfImageOffsets(payload[len(mpfSignature):], pos+4+int64(len(mpfSignature)))
			}
		}
		pos += 2 + length
	}
	return false, others, nil
}

// xmpNotesGainMap reports whether an XMP packet carries a gain map's note.
func xmpNotesGainMap(xmp []byte) bool {
	for _, marker := range [][]byte{ultraHDRNamespace, ultraHDRVersion, gainMapItem, appleGainMapNamespace} {
		if bytes.Contains(xmp, marker) {
			return true
		}
	}
	return false
}

// mpfImageOffsets reads a Multi-Picture index, the TIFF structure tiff that
// starts at base in the file, and returns where each image after the first
// starts. A malformed index lists none.
func mpfImageOffsets(tiff []byte, base int64) []int64 {
	if len(tiff) < 8 {
		return nil
	}
	var order binary.ByteOrder
	switch string(tiff[:2]) {
	case "II":
		order = binary.LittleEndian
	case "MM":
		order = binary.BigEndian
	default:
		return nil
	}
	ifd := int64(order.Uint32(tiff[4:8]))
	if ifd+2 > int64(len(tiff)) {
		return nil
	}
	count := int64(order.Uint16(tiff[ifd:]))
	for i := range count {
		entry := ifd + 2 + i*12
		if entry+12 > int64(len(tiff)) {
			return nil
		}
		// MPEntry: sixteen bytes per image, its offset the third word.
		if order.Uint16(tiff[entry:]) != 0xB002 {
			continue
		}
		n := int64(order.Uint32(tiff[entry+4:])) / 16
		at := int64(order.Uint32(tiff[entry+8:]))
		var offsets []int64
		for j := range min(n, maxHDRImages) {
			e := at + j*16
			if e+16 > int64(len(tiff)) {
				break
			}
			// The first image is the primary, at offset zero.
			if off := int64(order.Uint32(tiff[e+8:])); off > 0 {
				offsets = append(offsets, base+off)
			}
		}
		return offsets
	}
	return nil
}

// heifHasGainMap reads the meta box of a HEIC or AVIF and reports whether it
// holds a gain map: an iPhone's auxiliary image, or an ISO 21496-1 tone map
// item.
func heifHasGainMap(r io.ReaderAt, size int64) (bool, error) {
	offset := int64(0)
	header := make([]byte, 16)
	for range maxMotionSegments {
		ok, err := readFullAt(r, header[:8], offset, size)
		if err != nil || !ok {
			return false, err
		}
		boxSize := int64(binary.BigEndian.Uint32(header[:4]))
		headerSize := int64(8)
		switch boxSize {
		case 0:
			boxSize = size - offset
		case 1:
			ok, err := readFullAt(r, header[8:], offset+8, size)
			if err != nil || !ok {
				return false, err
			}
			boxSize = int64(binary.BigEndian.Uint64(header[8:]))
			headerSize = 16
		}
		if boxSize < headerSize || offset+boxSize > size {
			return false, nil
		}
		if string(header[4:8]) == "meta" {
			if boxSize-headerSize > maxHDRMetaBytes {
				return false, nil
			}
			meta := make([]byte, boxSize-headerSize)
			if ok, err := readFullAt(r, meta, offset+headerSize, size); err != nil || !ok {
				return false, err
			}
			return bytes.Contains(meta, appleGainMapAux) || hasToneMapItem(meta), nil
		}
		offset += boxSize
	}
	return false, nil
}

// hasToneMapItem reports whether a meta box lists an item of type tmap, the
// ISO 21496-1 gain map. Each item is an infe box: version 2 gives the item a
// 16-bit id and version 3 a 32-bit one, then a 16-bit protection index, then
// the item's type.
func hasToneMapItem(meta []byte) bool {
	for rest := meta; ; {
		i := bytes.Index(rest, []byte("infe"))
		if i < 0 {
			return false
		}
		box := rest[i+4:]
		rest = box
		if len(box) < 4 {
			return false
		}
		typeAt := 0
		switch box[0] {
		case 2:
			typeAt = 4 + 2 + 2
		case 3:
			typeAt = 4 + 4 + 2
		default:
			continue
		}
		if len(box) >= typeAt+4 && string(box[typeAt:typeAt+4]) == "tmap" {
			return true
		}
	}
}

// RenderFormat is a format [Render] encodes.
type RenderFormat string

const (
	// RenderJPEG is baseline JPEG, at RenderParams.Quality.
	RenderJPEG RenderFormat = "jpeg"
	// RenderPNG is lossless PNG.
	RenderPNG RenderFormat = "png"
)

// Extension is the file extension, dot included, a copy in f is named with.
func (f RenderFormat) Extension() string {
	if f == RenderPNG {
		return ".png"
	}
	return ".jpg"
}

// ContentType is f's MIME type.
func (f RenderFormat) ContentType() string {
	if f == RenderPNG {
		return "image/png"
	}
	return "image/jpeg"
}

// DefaultRenderQuality is the JPEG quality a render asks for when it names
// none.
const DefaultRenderQuality = 90

// RenderParams is a photo to render anew.
type RenderParams struct {
	// Src is the photo, read from its start. It is decoded through [DecodeImage], so it is bounded
	// by [MaxDecodePixels], and its EXIF is read from it in place.
	Src io.ReadSeeker
	// RotationQuarters is the turn, in quarters clockwise, the viewer shows
	// the photo with on top of its EXIF orientation (photo_rotations).
	RotationQuarters int64
	// LongEdge caps the long edge, in pixels, of the result. Zero, or a value
	// at or over the photo's own, keeps its size: a render never upscales.
	LongEdge int
	Format   RenderFormat
	// Quality is the JPEG quality, 1 to 100; zero is [DefaultRenderQuality].
	// PNG ignores it.
	Quality int
	// Metadata is how much of the photo's EXIF the result carries.
	Metadata MetadataPolicy
	// Dst receives the encoded result as it is encoded.
	Dst io.Writer
}

// RenderResult describes what was rendered.
type RenderResult struct {
	Width, Height int
}

// ErrRenderNotStarted wraps a failure that happened before [Render] wrote a
// byte to Dst: the photo could not be read or decoded.
var ErrRenderNotStarted = errors.New("nothing was written")

// Render decodes a photo, turns it upright by its EXIF orientation and its
// viewer rotation, scales it down to LongEdge, and encodes it to Dst with the
// EXIF params.Metadata allows. The result's orientation tag is 1.
//
// The decode is the only full-size buffer. The scale reads the photo as it
// is stored, averaging it down by a whole factor in place before the Lanczos
// pass, and turning it costs a copy of the scaled result only; at its own
// size a turned photo is read through a view, never copied. A failure before
// the first byte reaches Dst also wraps [ErrRenderNotStarted].
func Render(params RenderParams) (RenderResult, error) {
	if params.Format != RenderJPEG && params.Format != RenderPNG {
		return RenderResult{}, fmt.Errorf("%w: cannot encode %q", ErrRenderNotStarted, params.Format)
	}
	img, format, err := DecodeImage(params.Src)
	if err != nil {
		return RenderResult{}, errors.Join(ErrRenderNotStarted, err)
	}
	formats := map[string]imagemeta.ImageFormat{
		"jpeg": imagemeta.JPEG,
		"png":  imagemeta.PNG,
		"webp": imagemeta.WebP,
		"tiff": imagemeta.TIFF,
	}
	orientation := composeOrientation(sourceOrientation(params.Src, formats[format]), params.RotationQuarters)

	b := img.Bounds()
	if long := max(b.Dx(), b.Dy()); params.LongEdge > 0 && long > params.LongEdge {
		if k := min(long/params.LongEdge, min(b.Dx(), b.Dy())); k >= 2 {
			img = boxReduce(img, k)
			b = img.Bounds()
		}
		img = fitLongEdge(img, uint(b.Dx()), uint(b.Dy()), uint(params.LongEdge))
		img = applyExifOrientation(img, orientation)
	} else if orientation > 1 {
		img = orientedView{src: img, orientation: orientation}
	}
	result := RenderResult{Width: img.Bounds().Dx(), Height: img.Bounds().Dy()}

	var exif []byte
	if block, err := ReadExif(params.Src, formats[format]); err == nil {
		// A block that does not parse is left out rather than failing the render.
		exif, _ = RewriteExif(RewriteExifParams{
			Exif: block, Policy: params.Metadata, Width: result.Width, Height: result.Height,
		})
	}

	if params.Format == RenderPNG {
		dst := params.Dst
		if len(exif) > 0 {
			// The eXIf chunk follows the signature and IHDR, the first 33 bytes.
			dst = &insertWriter{w: params.Dst, after: 8 + 25, insert: pngChunk("eXIf", exif)}
		}
		err = png.Encode(dst, img)
	} else {
		quality := params.Quality
		if quality == 0 {
			quality = DefaultRenderQuality
		}
		dst := params.Dst
		if len(exif) > 0 {
			// The APP1 segment follows the SOI marker, the first 2 bytes.
			dst = &insertWriter{w: params.Dst, after: 2, insert: jpegApp1(exif)}
		}
		err = jpeg.Encode(dst, onWhite(img), &jpeg.Options{Quality: min(max(quality, 1), 100)})
	}
	if err != nil {
		return RenderResult{}, fmt.Errorf("encode %s: %w", params.Format, err)
	}
	return result, nil
}

// boxReduce averages each k × k block of img into one pixel, reading img in
// place. The Lanczos scale that follows copies its source whole, three bytes
// a pixel, so this first step is what keeps a large photo's scale to a
// fraction of its decode (#4209). The k-1 rows and columns at most that do
// not fill a block are left out.
func boxReduce(img image.Image, k int) *image.RGBA {
	b := img.Bounds()
	w, h := b.Dx()/k, b.Dy()/k
	out := image.NewRGBA(image.Rect(0, 0, w, h))
	sums := make([]uint64, 4*w)
	n := uint64(k * k)
	for oy := range h {
		clear(sums)
		for y := oy * k; y < oy*k+k; y++ {
			for x := range w * k {
				r, g, bl, a := img.At(b.Min.X+x, b.Min.Y+y).RGBA()
				i := 4 * (x / k)
				sums[i] += uint64(r >> 8)
				sums[i+1] += uint64(g >> 8)
				sums[i+2] += uint64(bl >> 8)
				sums[i+3] += uint64(a >> 8)
			}
		}
		row := out.Pix[oy*out.Stride:]
		for i, sum := range sums {
			row[i] = uint8(sum / n)
		}
	}
	return out
}

// composeOrientation is the one EXIF orientation that does what orientation
// does followed by quarters turns clockwise.
func composeOrientation(orientation int, quarters int64) int {
	if orientation < 1 || orientation > 8 {
		orientation = 1
	}
	quarters = ((quarters % 4) + 4) % 4
	if quarters == 0 {
		return orientation
	}
	// Each orientation moves the corners of a 2 × 3 image somewhere
	// different, so following them names the composite.
	const w, h = 2, 3
	moved := func(o, x, y int) (int, int) {
		ux, uy := uprightCoord(o, w, h, x, y)
		uw, uh := w, h
		if swapsAxes(o) {
			uw, uh = h, w
		}
		for range quarters {
			ux, uy = uprightCoord(6, uw, uh, ux, uy)
			uw, uh = uh, uw
		}
		return ux, uy
	}
	for candidate := 1; candidate <= 8; candidate++ {
		same := true
		for y := range h {
			for x := range w {
				cx, cy := uprightCoord(candidate, w, h, x, y)
				mx, my := moved(orientation, x, y)
				same = same && cx == mx && cy == my
			}
		}
		if same {
			return candidate
		}
	}
	return orientation
}

// orientedView is src turned upright by an EXIF orientation, read in place.
type orientedView struct {
	src         image.Image
	orientation int
}

func (v orientedView) ColorModel() color.Model { return v.src.ColorModel() }

func (v orientedView) Bounds() image.Rectangle {
	b := v.src.Bounds()
	if swapsAxes(v.orientation) {
		return image.Rect(0, 0, b.Dy(), b.Dx())
	}
	return image.Rect(0, 0, b.Dx(), b.Dy())
}

// At reads the source pixel the orientation puts at (x, y). Orientations 6
// and 8 undo each other; every other one is its own inverse.
func (v orientedView) At(x, y int) color.Color {
	inverse := v.orientation
	switch inverse {
	case 6:
		inverse = 8
	case 8:
		inverse = 6
	}
	b := v.Bounds()
	sx, sy := uprightCoord(inverse, b.Dx(), b.Dy(), x, y)
	sb := v.src.Bounds()
	return v.src.At(sb.Min.X+sx, sb.Min.Y+sy)
}

// Opaque lets the PNG encoder ask the source rather than scan every pixel.
func (v orientedView) Opaque() bool {
	o, ok := v.src.(interface{ Opaque() bool })
	return ok && o.Opaque()
}

// onWhite is img with any transparency laid over white, which JPEG, having
// no alpha, would otherwise lay over black. An opaque image is returned as it
// is, so the JPEG encoder keeps its fast paths.
func onWhite(img image.Image) image.Image {
	if o, ok := img.(interface{ Opaque() bool }); ok && o.Opaque() {
		return img
	}
	return whiteBacked{img}
}

// whiteBacked is an image over a white background.
type whiteBacked struct{ image.Image }

func (w whiteBacked) ColorModel() color.Model { return color.RGBAModel }

func (w whiteBacked) At(x, y int) color.Color {
	r, g, b, a := w.Image.At(x, y).RGBA()
	return color.RGBA64{
		R: uint16(r + 0xFFFF - a), G: uint16(g + 0xFFFF - a), B: uint16(b + 0xFFFF - a), A: 0xFFFF,
	}
}

// insertWriter passes the first after bytes written to it through to w, then
// insert, then everything else.
type insertWriter struct {
	w       io.Writer
	after   int
	insert  []byte
	written int
}

func (iw *insertWriter) Write(p []byte) (int, error) {
	if iw.insert == nil {
		return iw.w.Write(p)
	}
	head := min(len(p), iw.after-iw.written)
	n, err := iw.w.Write(p[:head])
	iw.written += n
	if err != nil || head == len(p) && iw.written < iw.after {
		return n, err
	}
	if _, err := iw.w.Write(iw.insert); err != nil {
		return n, err
	}
	iw.insert = nil
	rest, err := iw.w.Write(p[head:])
	return n + rest, err
}

// pngChunk is a PNG chunk of type kind holding data.
func pngChunk(kind string, data []byte) []byte {
	chunk := binary.BigEndian.AppendUint32(nil, uint32(len(data)))
	chunk = append(chunk, kind...)
	chunk = append(chunk, data...)
	return binary.BigEndian.AppendUint32(chunk, crc32.ChecksumIEEE(chunk[4:]))
}

// jpegApp1 is a JPEG APP1 segment holding the EXIF block exif.
func jpegApp1(exif []byte) []byte {
	segment := []byte{0xFF, 0xE1}
	segment = binary.BigEndian.AppendUint16(segment, uint16(2+len(exifHeader)+len(exif)))
	segment = append(segment, exifHeader...)
	return append(segment, exif...)
}

// sourceOrientation is the EXIF orientation to apply to an image decoded from
// r, read from the start of r, because the decode has already consumed it.
//
// It is the one place that decision is made, because whether orientation
// *should* be applied depends on the decoder. [decodeHEIC] applies a HEIC's
// own transforms, and its EXIF tag is informational: applying the tag on top
// turned iPhone portrait photos sideways (#1798). AVIF is the same container: [decodeAVIF] applies its
// irot and imir, and its EXIF tag is never applied on top (#4201). JPEG XL is
// the same again: [decodeJXL] applies the codestream's orientation, so its
// EXIF tag is never applied on top (#4653). Every other decoder registered
// here — Go's JPEG, PNG and GIF, x/image's BMP, TIFF and WebP — ignores
// orientation, so those still need it applied.
func sourceOrientation(r io.ReadSeeker, format imagemeta.ImageFormat) int {
	if format == 0 || format == imagemeta.HEIF || format == imagemeta.AVIF || format == imagemeta.JXL {
		return 1
	}
	if _, err := r.Seek(0, io.SeekStart); err != nil {
		return 1
	}
	return GetOrientation(r, format)
}

// uprightThumbnail scales and center-crops a decoded source to width × height
// as it will look once its EXIF orientation is applied, and applies the
// orientation to the thumbnail rather than to the source (#2762). Rotating
// the source first cost a second full-size RGBA and most of the CPU of a
// portrait thumbnail.
func uprightThumbnail(img image.Image, orientation int, width, height uint) (image.Image, error) {
	if swapsAxes(orientation) {
		width, height = height, width
	}
	thumb, _, err := cropToFit(img, width, height)
	if err != nil {
		return nil, err
	}
	return applyExifOrientation(thumb, orientation), nil
}

// swapsAxes reports whether an EXIF orientation turns the image a quarter,
// so that its upright width is the source's height.
func swapsAxes(orientation int) bool {
	return orientation >= 5 && orientation <= 8
}

// uprightCoord maps the pixel at (x, y) of a w × h source, counted from its
// origin, to where an EXIF orientation puts it in the upright image.
// http://sylvana.net/jpegcrop/exif_orientation.html
func uprightCoord(orientation, w, h, x, y int) (int, int) {
	switch orientation {
	case 2:
		return w - 1 - x, y
	case 3:
		return w - 1 - x, h - 1 - y
	case 4:
		return x, h - 1 - y
	case 5:
		return y, x
	case 6:
		return h - 1 - y, x
	case 7:
		return h - 1 - y, w - 1 - x
	case 8:
		return y, w - 1 - x
	}
	return x, y
}

// applyExifOrientation transforms an image by an EXIF orientation value. The
// result starts at the origin whatever img's bounds are, because cropToFit
// hands back a SubImage that does not.
func applyExifOrientation(img image.Image, orientation int) image.Image {
	if orientation < 2 || orientation > 8 {
		return img
	}
	b := img.Bounds()
	w, h := b.Dx(), b.Dy()
	out := image.NewRGBA(image.Rect(0, 0, w, h))
	if swapsAxes(orientation) {
		out = image.NewRGBA(image.Rect(0, 0, h, w))
	}
	for y := range h {
		for x := range w {
			ux, uy := uprightCoord(orientation, w, h, x, y)
			out.Set(ux, uy, img.At(b.Min.X+x, b.Min.Y+y))
		}
	}
	return out
}

// cropToFit scales and center-crops an image to the target dimensions. A
// zero width or height asks for the whole image instead, uncropped, its long
// edge scaled down to the other dimension and never up (#4220).
func cropToFit(img image.Image, width, height uint) (image.Image, string, error) {
	bounds := img.Bounds()
	srcW := uint(bounds.Dx())
	srcH := uint(bounds.Dy())

	if srcW == 0 || srcH == 0 {
		return nil, "", fmt.Errorf("source image has zero dimensions")
	}
	if width == 0 || height == 0 {
		return fitLongEdge(img, srcW, srcH, max(width, height)), "jpeg", nil
	}

	var scaledW, scaledH uint
	if srcW*height > srcH*width {
		scaledH = height
		scaledW = srcW * height / srcH
	} else {
		scaledW = width
		scaledH = srcH * width / srcW
	}

	scaled := resize.Resize(scaledW, scaledH, img, resize.Lanczos3)

	scaledBounds := scaled.Bounds()
	x0 := (scaledBounds.Dx() - int(width)) / 2
	y0 := (scaledBounds.Dy() - int(height)) / 2

	type subImager interface {
		SubImage(r image.Rectangle) image.Image
	}
	if si, ok := scaled.(subImager); ok {
		return si.SubImage(image.Rect(x0, y0, x0+int(width), y0+int(height))), "jpeg", nil
	}

	cropped := image.NewRGBA(image.Rect(0, 0, int(width), int(height)))
	for y := 0; y < int(height); y++ {
		for x := 0; x < int(width); x++ {
			cropped.Set(x, y, scaled.At(x0+x, y0+y))
		}
	}
	return cropped, "jpeg", nil
}

// fitLongEdge scales a srcW x srcH image so its long edge is at most
// longEdge, keeping its aspect ratio. A smaller image is returned as it is,
// and the short edge of a sliver never rounds down to nothing.
func fitLongEdge(img image.Image, srcW, srcH, longEdge uint) image.Image {
	if max(srcW, srcH) <= longEdge {
		return img
	}
	// Zero has resize work the short edge out from the aspect ratio.
	var shortEdge uint
	if 2*min(srcW, srcH)*longEdge < max(srcW, srcH) {
		shortEdge = 1
	}
	if srcW >= srcH {
		return resize.Resize(longEdge, shortEdge, img, resize.Lanczos3)
	}
	return resize.Resize(shortEdge, longEdge, img, resize.Lanczos3)
}

// maxCopyNames bounds how many "_copy_<n>" names [CopyPhoto] tries before it
// gives up on finding a free one.
const maxCopyNames = 100

// CopyPhotoParams names the photo to duplicate.
type CopyPhotoParams struct {
	Ctx context.Context
	// Registry holds one namespace per device; the copy is made in Serial's.
	Registry vfs.Registry
	// EventBus hears about the new file. Nil publishes nothing.
	EventBus *eventbus.Bus
	// Serial is the device the photo is on, empty for the internal drive.
	Serial string
	// RelPath is the photo's path on that device.
	RelPath string
}

// CopyPhotoResult is where the copy landed.

// RelPath is the copy's path, beside the original, with no leading slash.

// CopyPhoto duplicates a photo beside the original as "<name>_copy<ext>",
// numbered when that name is taken, through its device's namespace. A copy
// never replaces a file: each name is claimed by the write itself, so two
// copies at once land under two names. A missing photo, or a device with no
// namespace, is [vfs.ErrNotFound].
func CopyPhoto(params CopyPhotoParams) (string,

	error) {
	fsys, err := vfs.FilesFS(params.Registry, params.Serial)
	if err != nil {
		return "", err
	}
	src := accessutil.Canonical(params.RelPath)
	ext := path.Ext(src)
	stem := src[:len(src)-len(ext)]
	dest := stem + "_copy" + ext
	for i := 2; ; i++ {
		err := fsys.Copy(params.Ctx, src, dest, vfs.CopyOptions{IfNoneMatch: "*"})
		if err == nil {
			break
		}
		if !errors.Is(err, vfs.ErrConflict) {
			return "", err
		}
		if i > maxCopyNames {
			return "", fmt.Errorf("no free name for a copy of %s: %w", params.RelPath, err)
		}
		dest = fmt.Sprintf("%s_copy_%d%s", stem, i, ext)
	}
	if params.EventBus != nil {
		params.EventBus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: dest, DeviceSerial: params.Serial})
	}
	return dest, nil
}
