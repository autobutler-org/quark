package fileutil

import (
	"archive/zip"
	"context"
	"errors"
	"fmt"
	"image"
	"image/jpeg"
	"io"
	"path"
	"path/filepath"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"

	// Register the BMP, TIFF and WebP decoders with image.Decode.
	_ "golang.org/x/image/bmp"
	_ "golang.org/x/image/tiff"
	_ "golang.org/x/image/webp"
)

// jpegQuality is the encoder quality every download-time conversion uses.
const jpegQuality = 92

// DownloadKind says how a download has to be answered: the source decides,
// the handler writes.
type DownloadKind string

const (
	// DownloadFolder zips a directory and streams the archive.
	DownloadFolder DownloadKind = "folder"
	// DownloadRawPreview streams the JPEG preview a camera RAW carries as it
	// is: it is already upright, so there is nothing to decode.
	DownloadRawPreview DownloadKind = "raw-preview"
	// DownloadRawJPEG decodes a camera RAW's preview, turns it upright and
	// re-encodes it, or converts a RAW with no preview through dcraw or
	// exiftool ([DecodeRaw]).
	DownloadRawJPEG DownloadKind = "raw-jpeg"
	// DownloadJPEG decodes the source image and re-encodes it as JPEG. HEIC is
	// never converted: the device has no decoder for it (#2382).
	DownloadJPEG DownloadKind = "jpeg"
	// DownloadContents serves the file as it is on disk.
	DownloadContents DownloadKind = "contents"
)

// OpenVFSDownloadParams resolves a download against one device's files
// namespace.
type OpenVFSDownloadParams struct {
	// Ctx bounds the stat.
	Ctx context.Context
	// FS is the files namespace of the device the request names.
	FS vfs.VFS
	// FilePath is the requested path inside the namespace.
	FilePath string
	// WantsJPEG asks for an image to come back as JPEG. A HEIC comes back as
	// it is either way.
	WantsJPEG bool
}

// OpenVFSDownloadResult is a resolved VFS download. The stream itself is
// opened by the caller, which for a conversion happens after the IO semaphore
// is in hand. The one exception is a RAW preview served as it is, which only
// reads the file's headers to find it.
type OpenVFSDownloadResult struct {
	// Kind says how the response is produced.
	Kind DownloadKind
	// Info is the stat the response headers are built from.
	Info vfs.FileInfo
	// FileName is the name the client is offered in Content-Disposition.
	FileName string
	// ContentType is the type to serve, empty for a folder.
	ContentType string
	// Preview reads a RAW's embedded JPEG, set for DownloadRawPreview only.
	// The caller closes it, which closes the file it reads from.
	Preview io.ReadCloser
	// PreviewLength is the length of Preview in bytes.
	PreviewLength int64
}

// OpenVFSDownload resolves a download through the VFS layer.
func OpenVFSDownload(params OpenVFSDownloadParams) (OpenVFSDownloadResult, error) {
	fi, err := params.FS.Stat(params.Ctx, params.FilePath)
	if err != nil {
		return OpenVFSDownloadResult{}, notFound(err)
	}

	if fi.IsDir {
		return OpenVFSDownloadResult{
			Kind:     DownloadFolder,
			Info:     fi,
			FileName: fi.Name + ".zip",
		}, nil
	}

	mimeType := fi.MimeType
	if mimeType == "" {
		mimeType = "application/octet-stream"
	}

	if params.WantsJPEG && photoutil.IsRawFile(params.FilePath) {
		result := OpenVFSDownloadResult{
			Kind:        DownloadRawJPEG,
			Info:        fi,
			FileName:    JPEGFileName(params.FilePath),
			ContentType: "image/jpeg",
		}
		f, err := params.FS.Open(params.Ctx, params.FilePath)
		if err != nil {
			return OpenVFSDownloadResult{}, notFound(err)
		}
		preview, err := photoutil.RawPreview(photoutil.RawPreviewParams{Source: f, Size: fi.Size})
		if err != nil || preview.Orientation > 1 {
			// No preview to serve as it is: DecodeRaw turns it upright, or
			// falls back to a converter.
			f.Close()
			return result, nil
		}
		result.Kind = DownloadRawPreview
		result.Preview = struct {
			io.Reader
			io.Closer
		}{preview.Preview, f}
		result.PreviewLength = preview.Length
		return result, nil
	}

	if params.WantsJPEG && strings.HasPrefix(mimeType, "image/") && !photoutil.IsHEICFile(params.FilePath) {
		return OpenVFSDownloadResult{
			Kind:        DownloadJPEG,
			Info:        fi,
			FileName:    JPEGFileName(params.FilePath),
			ContentType: "image/jpeg",
		}, nil
	}

	return OpenVFSDownloadResult{
		Kind:        DownloadContents,
		Info:        fi,
		FileName:    fi.Name,
		ContentType: mimeType,
	}, nil
}

// JPEGFileName is the name a converted image is offered under: the source name
// with its extension replaced by .jpg.
func JPEGFileName(filePath string) string {
	ext := strings.ToLower(filepath.Ext(filePath))
	return strings.TrimSuffix(filepath.Base(filePath), ext) + ".jpg"
}

// ZipVFSDir streams a zip of a VFS directory onto w. Entry paths are stored
// under a top-level folder named root, followed by the path relative to
// basePath, so the archive unpacks as the folder the client asked for rather
// than the whole path to it or its loose contents.
//
// Only entries access can read go in. The walk does not descend into a
// symlinked folder, but it does list a symlinked file, and opening it follows
// the link — so a link inside a shared folder would otherwise carry whatever
// it points at into the archive (#1903). Nor does any photo view says is not
// servable: the caller's own private photos while their collection is locked
// (#3499).
//
// Each entry is stored or deflated as ZipMethod says. Nothing is buffered
// beyond the zip writer's own: the archive goes onto w as it is built, and
// entries over 4 GiB, or archives past 65,535 entries, get zip64 records. The
// listing leaves out the names the storage layer keeps for itself
// (storageutil.IsInternalName), so they never reach the archive either.
//
// strip says what every photo in the archive loses (#4177). Stripping keeps
// each file's length, so the size declared from its stat still holds. A
// photo whose type cannot be stripped goes in unchanged, one the stripper
// cannot walk is left out, and the archive ends with StripNoticeName naming
// both.
func ZipVFSDir(ctx context.Context, fsys vfs.VFS, basePath string, root string, access accessutil.Access, view visibilityutil.View, strip photoutil.StripOptions, w io.Writer) error {
	zipWriter := newFolderZipWriter(w)
	defer zipWriter.Close()
	buf := make([]byte, zipCopyBuffer)

	// fsys is one device's namespace, so Open and the listing agree on the
	// device. Listing every device put a file only on a USB drive in the
	// archive and then failed to open it, cutting the archive short (#2638).
	entries, err := fsys.List(ctx, basePath, &vfs.ListFilter{Recursive: true})
	if err != nil {
		return fmt.Errorf("failed to list folder: %w", err)
	}
	var notice StripNotice
	for _, entry := range entries {
		if entry.IsDir || !access.Check(entry.DeviceSerial, entry.Path, accessutil.Read).Readable ||
			!view.Servable(entry.DeviceSerial, entry.Path) {
			continue
		}
		// Compute a relative path inside the zip (trim the base filePath prefix).
		// Entry paths come back in the VFS's one form, so the base is
		// trimmed in that form too.
		rel := strings.TrimPrefix(entry.Path, accessutil.Canonical(basePath))
		rel = path.Join(root, strings.TrimPrefix(rel, "/"))
		r, err := OpenStripped(OpenStrippedParams{Ctx: ctx, FS: fsys, FilePath: entry.Path, Info: entry, Options: strip})
		if err != nil && !errors.Is(err, photoutil.ErrCannotStrip) {
			return fmt.Errorf("failed to open %s: %w", entry.Path, err)
		}
		if !notice.Record(rel, r, err) {
			continue
		}
		zw, err := zipWriter.CreateHeader(&zip.FileHeader{
			Name:               rel,
			Method:             ZipMethod(entry.Name, entry.MimeType, entry.Size),
			Modified:           entry.ModTime,
			UncompressedSize64: uint64(max(entry.Size, 0)),
		})
		if err != nil {
			r.Source.Close()
			return fmt.Errorf("failed to create zip entry %s: %w", rel, err)
		}
		if _, err := copyEntry(zw, r.File, buf); err != nil {
			r.Source.Close()
			return fmt.Errorf("failed to write zip entry %s: %w", rel, err)
		}
		r.Source.Close()
	}
	return notice.Write(zipWriter)
}

// DecodeRaw decodes the camera RAW at filePath on fsys for re-encoding: its
// embedded preview turned upright, or, for one with no preview, what dcraw
// or exiftool makes of it. A preview over photoutil's decode budget is
// photoutil.ErrImageTooLarge.
func DecodeRaw(ctx context.Context, fsys vfs.VFS, filePath string) (image.Image, error) {
	raw, err := photoutil.DecodeRaw(photoutil.DecodeRawParams{Ctx: ctx, FS: fsys, RelPath: filePath})
	if err != nil {
		return nil, fmt.Errorf("failed to convert RAW to JPEG: %w", err)
	}
	return raw.Upright(), nil
}

// DecodeImage decodes an image stream for re-encoding, refusing one over
// photoutil's decode budget with photoutil.ErrImageTooLarge before decoding
// it. An oversized TIFF read from a file comes back at
// photoutil.LargeImageLongSide on its long side. A source that seeks is
// turned upright by its EXIF orientation, which the re-encoded copy would
// otherwise lose. Importing this package registers the BMP, TIFF and WebP
// decoders alongside the standard library's; there is no HEIC decoder
// (#2382).
func DecodeImage(r io.Reader) (image.Image, error) {
	img, err := photoutil.DecodeImageUpright(r)
	if err != nil {
		return nil, fmt.Errorf("failed to decode image: %w", err)
	}
	return img, nil
}

// EncodeJPEG writes img onto w as JPEG. It is called after the response
// headers are committed, so its error is only ever worth logging.
func EncodeJPEG(w io.Writer, img image.Image) error {
	return jpeg.Encode(w, img, &jpeg.Options{Quality: jpegQuality})
}
