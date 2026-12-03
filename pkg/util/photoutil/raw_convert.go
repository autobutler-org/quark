package photoutil

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"image"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"time"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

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

// IsRawConverterAvailable returns true if at least one RAW conversion
// tool is on the PATH. Only a RAW with no embedded preview needs one.
func IsRawConverterAvailable() bool {
	for _, cmd := range []string{"dcraw", "exiftool"} {
		if _, err := exec.LookPath(cmd); err == nil {
			return true
		}
	}
	return false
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
