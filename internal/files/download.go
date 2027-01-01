package files

// cspell:ignore archiveutil

import (
	"archive/zip"
	"bufio"
	"compress/flate"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/archiveutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	// Register BMP decoder with image.Decode.
	_ "golang.org/x/image/bmp"
	_ "golang.org/x/image/tiff"
	_ "golang.org/x/image/webp"
	"image"
	"image/jpeg"
	"io"
	"log/slog"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"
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
	// never converted: the client asking for a JPEG copy makes it, with the
	// photo's EXIF (#4188), and a viewer shows the preview thumbnail (#4202).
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
	// RawRecipe is the saved non-destructive RAW development recipe to apply
	// when re-encoding a camera RAW as JPEG (#6028), nil when none is saved.
	RawRecipe *photos.RawDevelopRecipe
}

// OpenVFSDownload resolves a download through the VFS layer.
func OpenVFSDownload(params OpenVFSDownloadParams) (OpenVFSDownloadResult, error) {
	fi, err := params.FS.Stat(params.Ctx, params.FilePath)
	if storageutil.IsDeviceIO(err) {
		return OpenVFSDownloadResult{}, err
	}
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

	if params.WantsJPEG && photos.IsRawFile(params.FilePath) {
		result := OpenVFSDownloadResult{
			Kind:        DownloadRawJPEG,
			Info:        fi,
			FileName:    JPEGFileName(params.FilePath),
			ContentType: "image/jpeg",
		}
		if recipe, recErr := photos.SavedRawDevelop(params.Ctx, params.FS, params.FilePath); recErr == nil && recipe != nil {
			result.RawRecipe = recipe
			return result, nil
		}
		f, err := params.FS.Open(params.Ctx, params.FilePath)
		if storageutil.IsDeviceIO(err) {
			return OpenVFSDownloadResult{}, err
		}
		if err != nil {
			return OpenVFSDownloadResult{}, notFound(err)
		}
		preview, err := photos.RawPreview(photos.RawPreviewParams{Source: f, Size: fi.Size})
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

	if params.WantsJPEG && strings.HasPrefix(mimeType, "image/") && !photos.IsHEICFile(params.FilePath) {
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
func ZipVFSDir(ctx context.Context, fsys vfs.VFS, basePath string, root string, access accessutil.Access, view visibilityutil.View, strip photos.StripOptions, w io.Writer) error {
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
		if err != nil && !errors.Is(err, photos.ErrCannotStrip) {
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
	raw, err := photos.DecodeRaw(photos.DecodeRawParams{Ctx: ctx, FS: fsys, RelPath: filePath})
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
// decoders alongside the standard library's.
func DecodeImage(r io.Reader) (image.Image, error) {
	img, err := photos.DecodeImageUpright(r)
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

// MetadataRemovedHeader is the response header a download that was asked to
// strip a photo answers with: "true" when what was asked went, "false" when
// the file went out unchanged because its type cannot be stripped yet (#4177).
// A download that strips nothing sends no header.
const MetadataRemovedHeader = "X-Quark-Metadata-Removed"

// StripNoticeName is the file a zip ends with when some photo in it kept its
// metadata, naming each one.
const StripNoticeName = "location-not-removed.txt"

// CarriesLocation reports whether a file is a photo or video, the kinds that
// carry a location. Only those are offered to the stripper, and only those
// count as kept when it cannot rewrite them.
func CarriesLocation(name, mimeType string) bool {
	return strings.HasPrefix(mimeType, "image/") || strings.HasPrefix(mimeType, "video/") || photos.IsRawFile(name)
}

// OpenStrippedParams names a file to serve as a copy leaving the Quark.
type OpenStrippedParams struct {
	Ctx      context.Context
	FS       vfs.VFS
	FilePath string
	// Info is the file's stat, from the same namespace.
	Info vfs.FileInfo
	// Options says what the copy loses.
	Options photos.StripOptions
}

// OpenStrippedResult is the copy to serve. The stored file is only read.
type OpenStrippedResult struct {
	// File reads the copy, the same length as the stored file.
	File photos.StrippedFile
	// Source is the stored file File reads through. Closing it is the
	// caller's.
	Source io.Closer
	// Attempted is true when Options removes something and the file is a
	// photo or video, so the response says whether it went.
	Attempted bool
	// Removed is true when what Options names was removed. Attempted and not
	// Removed is a type the stripper cannot rewrite yet (HEIC, TIFF, RAW, a
	// video): the copy is the stored file unchanged.
	Removed bool
}

// OpenStripped opens a file for download with the metadata Options names
// overlaid away. A JPEG, PNG or WebP the stripper cannot walk is
// photoutil.ErrCannotStrip: serving it unchanged would carry the location the
// caller asked to remove.
func OpenStripped(params OpenStrippedParams) (OpenStrippedResult, error) {
	f, err := params.FS.Open(params.Ctx, params.FilePath)
	if storageutil.IsDeviceIO(err) {
		return OpenStrippedResult{}, err
	}
	if err != nil {
		return OpenStrippedResult{}, notFound(err)
	}
	result := OpenStrippedResult{File: f, Source: f}
	if !params.Options.Any() || !CarriesLocation(params.Info.Name, params.Info.MimeType) {
		return result, nil
	}
	stripped, err := photos.StripMetadata(photos.StripMetadataParams{
		Src:     f,
		Size:    params.Info.Size,
		Options: params.Options,
	})
	if err != nil {
		f.Close()
		return OpenStrippedResult{}, err
	}
	result.File = stripped.File
	result.Attempted = true
	result.Removed = stripped.Supported
	return result, nil
}

// StripNotice collects, while a zip is built, the photos that went in with
// their metadata and the ones left out because it could not be removed.
type StripNotice struct {
	// Kept are entry names whose type cannot be stripped yet; they went in
	// unchanged.
	Kept []string
	// Omitted are entry names left out: a JPEG, PNG or WebP the stripper
	// could not walk.
	Omitted []string
}

// Record files the outcome of OpenStripped for the zip entry name and
// reports whether the entry goes in. A photo the stripper could not walk
// (photoutil.ErrCannotStrip) is left out; one whose type it cannot rewrite
// goes in unchanged. Both are named in the notice. Any other error is the
// caller's to handle before calling Record.
func (n *StripNotice) Record(name string, opened OpenStrippedResult, err error) bool {
	switch {
	case errors.Is(err, photos.ErrCannotStrip):
		n.Omitted = append(n.Omitted, name)
		return false
	case opened.Attempted && !opened.Removed:
		n.Kept = append(n.Kept, name)
	}
	return true
}

// Write ends a zip with StripNoticeName when any photo is in it, and writes
// nothing when every photo was stripped.
func (n *StripNotice) Write(zw *zip.Writer) error {
	if len(n.Kept) == 0 && len(n.Omitted) == 0 {
		return nil
	}
	w, err := zw.CreateHeader(&zip.FileHeader{Name: StripNoticeName, Method: zip.Deflate, Modified: time.Now()})
	if err != nil {
		return fmt.Errorf("failed to create %s: %w", StripNoticeName, err)
	}
	var b strings.Builder
	if len(n.Kept) > 0 {
		b.WriteString("Location could not be removed from this file type, so these files still carry it:\n\n")
		for _, name := range n.Kept {
			b.WriteString(name + "\n")
		}
	}
	if len(n.Omitted) > 0 {
		if b.Len() > 0 {
			b.WriteString("\n")
		}
		b.WriteString("Location could not be removed from these photos, so they were left out:\n\n")
		for _, name := range n.Omitted {
			b.WriteString(name + "\n")
		}
	}
	_, err = io.WriteString(w, b.String())
	return err
}

// ArchiveLimits bounds what Quark reads out of an archive. A zero field
// takes its value from [DefaultArchiveLimits].
type ArchiveLimits = archiveutil.Limits

// DefaultArchiveLimits are the limits every archive operation applies unless
// its Params say otherwise.
func DefaultArchiveLimits() ArchiveLimits { return archiveutil.DefaultLimits() }

// ArchiveLimit names the field of [ArchiveLimits] an archive tripped.
type ArchiveLimit = archiveutil.Limit

// The limits an [ArchiveLimitError] can name.
const (
	ArchiveLimitEntries    = archiveutil.LimitEntries
	ArchiveLimitEntryBytes = archiveutil.LimitEntryBytes
	ArchiveLimitTotalBytes = archiveutil.LimitTotalBytes
	ArchiveLimitDepth      = archiveutil.LimitDepth
)

// ArchiveLimitError reports an archive refused for tripping one of its
// [ArchiveLimits]. It always arrives inside an [UnsupportedError].
type ArchiveLimitError = archiveutil.LimitError

// UnsafeArchiveEntryError reports an archive refused because an entry's name
// climbs out of it (Zip Slip). It arrives inside an [UnsupportedError].
type UnsafeArchiveEntryError = archiveutil.UnsafeEntryError

// EncryptedArchiveError reports an archive, or an entry in one, that needs a
// password. It arrives inside an [UnsupportedError].
type EncryptedArchiveError = archiveutil.EncryptedError

// ListArchiveParams lists one level inside an archive. Nothing is extracted:
// only the entry headers are read.
type ListArchiveParams struct {
	// Ctx bounds the read.
	Ctx context.Context
	// Registry holds the namespace of the device Serial names.
	Registry vfs.Registry
	// Limits bounds the walk; the zero value is [DefaultArchiveLimits].
	Limits ArchiveLimits
	// FilePath is the archive, relative to the device files directory.
	FilePath string
	// SubPath is the virtual directory inside the archive, empty for its root.
	SubPath string
	// Serial identifies the device, empty for the internal one.
	Serial string
}

// ListArchiveResult is the direct children of the requested level.

// ListArchive returns the direct children of SubPath inside the archive at
// FilePath, folders first, as virtual paths the client passes back to list
// deeper.
func ListArchive(params ListArchiveParams) ([]FileNode,

	error) {
	archive, err := openFilesArchive(params.Ctx, params.Registry, params.Serial, params.FilePath, params.Limits)
	if err != nil {
		return nil, err
	}
	defer archive.Close()

	sub := archiveutil.EntryName(params.SubPath)
	prefix := ""
	if sub != "" {
		prefix = sub + "/"
	}
	// The virtual path the client passes back as filePath to list deeper.
	virtualDir := path.Join(filepath.ToSlash(params.FilePath), sub)

	seen := make(map[string]struct{})
	result := []FileNode{}
	err = archive.Walk(params.Ctx, func(e archiveutil.Entry) error {
		rel, ok := strings.CutPrefix(e.Name, prefix)
		if !ok || rel == "" {
			return nil
		}
		// Only the direct child: anything deeper names a folder, which the
		// archive may only imply.
		childName, _, deeper := strings.Cut(rel, "/")
		if _, exists := seen[childName]; exists {
			return nil
		}
		seen[childName] = struct{}{}

		node := FileNode{
			Name:         childName,
			IsDir:        e.IsDir || deeper,
			DirPath:      path.Join(virtualDir, childName),
			FullPath:     path.Join(virtualDir, childName),
			DeviceSerial: params.Serial,
		}
		if !deeper {
			// A folder the archive only implies has no size or time of its
			// own; this entry's belong to something inside it.
			node.Size = max(e.Size, 0)
			node.CompressedSize = e.CompressedSize
			node.ModifiedAt = archiveEntryTime(e.ModTime)
		}
		if !node.IsDir {
			node.FileType = string(storageutil.DetermineFileTypeFromPath(childName))
		}
		result = append(result, node)
		return nil
	})
	if err != nil {
		return nil, mapArchiveError(err)
	}

	slices.SortStableFunc(result, func(a, b FileNode) int {
		if a.IsDir != b.IsDir {
			if a.IsDir {
				return -1
			}
			return 1
		}
		return strings.Compare(strings.ToLower(a.Name), strings.ToLower(b.Name))
	})
	return result, nil
}

// archiveEntryTime is an entry's modification time, or the zero time when the
// archive does not really say. A zip entry written without one reads back as
// 1979-11-30, the DOS date zero, so anything before the DOS epoch counts as
// unset rather than as a date to show.
func archiveEntryTime(t time.Time) time.Time {
	if t.Year() < 1980 {
		return time.Time{}
	}
	return t
}

// OpenArchiveEntryParams reads one entry out of an archive without extracting
// anything.
type OpenArchiveEntryParams struct {
	// Ctx bounds the read.
	Ctx context.Context
	// Registry holds the namespace of the device Serial names.
	Registry vfs.Registry
	// Limits bounds the walk and the entry's stream; the zero value is
	// [DefaultArchiveLimits].
	Limits ArchiveLimits
	// ArchivePath is the archive, relative to the device files directory.
	ArchivePath string
	// EntryPath is the entry inside the archive.
	EntryPath string
	// Serial identifies the device, empty for the internal one.
	Serial string
	// WantsJPEG asks for an image entry to come back as JPEG.
	WantsJPEG bool
}

// OpenArchiveEntryResult is the entry's stream. The caller closes the reader.
type OpenArchiveEntryResult struct {
	// Reader streams the decompressed entry.
	Reader io.ReadCloser
	// Size is the entry's length, negative when the archive does not say.
	Size int64
	// Kind is DownloadJPEG when the entry has to be converted, otherwise
	// DownloadContents.
	Kind DownloadKind
	// FileName is the name the client is offered in Content-Disposition.
	FileName string
	// ContentType is the type to serve.
	ContentType string
}

// OpenArchiveEntry opens a single entry inside an archive for streaming, and
// says whether it has to be converted to JPEG on the way out.
func OpenArchiveEntry(params OpenArchiveEntryParams) (OpenArchiveEntryResult, error) {
	entry, err := openArchiveEntryStream(params)
	if err != nil {
		return OpenArchiveEntryResult{}, err
	}

	// A RAW's preview is found by reading the file at offsets, and an entry
	// is only a stream, so RAW entries are served as they are (#1851).
	// HEIC entries are too, as a HEIC file is.
	if params.WantsJPEG &&
		storageutil.DetermineFileTypeFromPath(params.EntryPath) == storageutil.FileTypeImage &&
		!photos.IsRawFile(params.EntryPath) && !photos.IsHEICFile(params.EntryPath) {
		entry.Kind = DownloadJPEG
		entry.FileName = JPEGFileName(params.EntryPath)
		entry.ContentType = "image/jpeg"
		return entry, nil
	}

	entry.Kind = DownloadContents
	entry.FileName = filepath.Base(params.EntryPath)
	entry.ContentType = "application/octet-stream"
	return entry, nil
}

// FindArchiveParams asks whether a files path names an entry inside an archive.
type FindArchiveParams struct {
	// Ctx bounds the stat.
	Ctx context.Context
	// Registry holds the namespace of the device Serial names.
	Registry vfs.Registry
	// FilePath is the requested path, relative to the device files directory.
	FilePath string
	// Serial identifies the device, empty for the internal one.
	Serial string
}

// FindArchiveResult is the archive and entry a files path names.
type FindArchiveResult struct {
	// Found is false when no folder segment of the path is an archive file.
	Found bool
	// ArchivePath is the archive, relative to the device files directory.
	ArchivePath string
	// EntryPath is the entry inside the archive.
	EntryPath string
	// ModTime and Size are the archive's.
	ModTime time.Time
	Size    int64
}

// FindArchive reports whether a files path names an entry inside an archive:
// "a/photos.zip/pics/red.png" is the entry "pics/red.png" of "a/photos.zip"
// when that is a file. A folder only named like an archive does not count, nor
// does a path that does not exist. The archive is stat-ed rather than opened,
// so a cache keyed on its modification time stays cheap to check.
func FindArchive(params FindArchiveParams) (FindArchiveResult, error) {
	segments := strings.Split(strings.Trim(filepath.ToSlash(params.FilePath), "/"), "/")
	for i, segment := range segments[:len(segments)-1] {
		// path.Ext of "x.tar.gz" is ".gz", which is in the set as well.
		if !slices.Contains(storageutil.SupportedArchiveExts(), strings.ToLower(path.Ext(segment))) {
			continue
		}
		archivePath := strings.Join(segments[:i+1], "/")
		info, err := statFilesPath(params, archivePath)
		if err != nil || info == nil {
			return FindArchiveResult{}, err
		}
		if info.IsDir {
			continue
		}
		return FindArchiveResult{
			Found:       true,
			ArchivePath: archivePath,
			EntryPath:   strings.Join(segments[i+1:], "/"),
			ModTime:     info.ModTime,
			Size:        info.Size,
		}, nil
	}
	return FindArchiveResult{}, nil
}

// statFilesPath stats a files path on the namespace of the device the request
// names. A path that does not resolve — on a device that is not attached, too
// — is nil with no error; the caller's own lookup of the full path reports it.
func statFilesPath(params FindArchiveParams, filePath string) (*vfs.FileInfo, error) {
	fsys, err := FilesVFS(params.Registry, params.Serial)
	var notFound *NotFoundError
	if errors.As(err, &notFound) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	info, err := fsys.Stat(params.Ctx, filePath)
	if errors.Is(err, vfs.ErrNotFound) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("failed to stat %s: %w", filePath, err)
	}
	return &info, nil
}

// openArchiveEntryStream finds an entry and opens its decompressed stream.
// The stream reads out of the archive, so the archive closes with it.
func openArchiveEntryStream(params OpenArchiveEntryParams) (OpenArchiveEntryResult, error) {
	archive, err := openFilesArchive(params.Ctx, params.Registry, params.Serial, params.ArchivePath, params.Limits)
	if err != nil {
		return OpenArchiveEntryResult{}, err
	}

	want := archiveutil.EntryName(params.EntryPath)
	var found *OpenArchiveEntryResult
	err = archive.Walk(params.Ctx, func(e archiveutil.Entry) error {
		if want == "" || e.Name != want {
			return nil
		}
		if e.IsDir || e.IsLink {
			return notFoundf("entry %q is not a file", params.EntryPath)
		}
		if e.Size > archive.Limits().MaxEntryBytes {
			return mapArchiveError(archive.EntryTooLarge(e.Name))
		}
		rc, err := e.Open()
		if err != nil {
			return mapArchiveError(err)
		}
		// The first bytes are read here, before the caller commits to a
		// status: a password the entry needs, or a corrupt stream, is an
		// error the handler can still answer rather than a cut-off body.
		capped := mapArchiveErrorReader{r: archive.CapReader(rc, e.Name, false)}
		buffered := bufio.NewReader(capped)
		if _, err := buffered.Peek(1); err != nil && !errors.Is(err, io.EOF) {
			rc.Close()
			return err
		}
		found = &OpenArchiveEntryResult{Reader: entryReader{Reader: buffered, entry: rc, archive: archive}, Size: e.Size}
		// A streamed format can only be read from where the walk stands, so
		// the walk stops here and leaves the stream on this entry.
		return errEntryFound
	})
	if found != nil {
		return *found, nil
	}
	archive.Close()
	if err != nil {
		return OpenArchiveEntryResult{}, mapArchiveError(err)
	}
	return OpenArchiveEntryResult{}, notFoundf("entry %q not found in archive", params.EntryPath)
}

// errEntryFound stops a walk at the entry being opened.
var errEntryFound = errors.New("entry found")

// entryReader reads a streaming entry, capped at the entry limit, and keeps
// the archive open behind it until the entry closes.
type entryReader struct {
	io.Reader
	entry   io.Closer
	archive io.Closer
}

func (e entryReader) Close() error {
	err := e.entry.Close()
	if cerr := e.archive.Close(); err == nil {
		err = cerr
	}
	return err
}

// ExtractArchiveParams extracts an archive beside itself.
type ExtractArchiveParams struct {
	// Ctx bounds the extraction: a multi-gigabyte archive takes minutes, and
	// it stops when the caller goes away.
	Ctx context.Context
	// Registry holds the namespace of the device Serial names.
	Registry vfs.Registry
	// EventBus is told about the item that appeared. Nil publishes nothing.
	EventBus *eventbus.Bus
	// Limits bounds the walk and every byte written; the zero value is
	// [DefaultArchiveLimits].
	Limits ArchiveLimits
	// FilePath is the archive, relative to the device files directory.
	FilePath string
	// Serial identifies the device, empty for the internal one.
	Serial string
}

// ExtractArchiveResult reports what an extraction made.

// CreatedPath is the new item, files-relative: the folder the archive's
// entries landed in, or the file a bare compressed stream decompressed to.
// It is named after the archive, numbered when that name is taken, so it
// is always new.

// ExtractArchive extracts the archive at FilePath into a new folder beside it
// named after the archive, or decompresses a bare compressed stream (a .gz
// that holds no tar) to a new file beside it. Every entry streams out of the
// archive and back in through VFS.Write. The folder is filled under a hidden
// name and moved into place once every entry is in it, so an extraction that
// fails partway leaves nothing behind under a name a user would see.
func ExtractArchive(params ExtractArchiveParams) (string,

	error) {
	fsys, err := FilesVFS(params.Registry, params.Serial)
	if err != nil {
		return "", err
	}
	archive, err := openArchive(params.Ctx, fsys, params.FilePath, params.Limits)
	if err != nil {
		return "", err
	}
	defer archive.Close()

	dir := path.Dir(filepath.ToSlash(params.FilePath))
	stem := storageutil.ArchiveStem(params.FilePath)
	kind := eventbus.EventNewFolder
	var created string
	if archive.IsDecompressor() {
		kind = eventbus.EventUpload
		created, err = decompressInto(params.Ctx, fsys, archive, dir, stem)
	} else {
		created, err = extractInto(params.Ctx, fsys, archive, dir, stem)
	}
	if err != nil {
		return "", err
	}

	if params.EventBus != nil {
		params.EventBus.Publish(eventbus.Event{Kind: kind, Path: created, DeviceSerial: params.Serial})
	}
	return created, nil
}

// extractInto extracts every entry of archive into a hidden folder in dir and
// moves it to the first free name taken from stem once it is complete. The
// hidden folder is removed when anything fails.
func extractInto(ctx context.Context, fsys vfs.VFS, archive *archiveutil.Archive, dir, stem string) (string, error) {
	staging := path.Join(dir, storageutil.WriteTempPrefix+"extract-"+rand.Text())
	if err := fsys.MkdirAll(ctx, staging); err != nil {
		return "", fmt.Errorf("failed to create destination directory: %w", err)
	}

	err := archive.Walk(ctx, func(e archiveutil.Entry) error {
		// A link can point anywhere, out of the folder included.
		if e.IsLink {
			return nil
		}
		dest := path.Join(staging, e.Name)
		if e.IsDir {
			return fsys.MkdirAll(ctx, dest)
		}
		if err := fsys.MkdirAll(ctx, path.Dir(dest)); err != nil {
			return fmt.Errorf("failed to create parent directory for %s: %w", e.Name, err)
		}
		return writeEntry(ctx, fsys, archive, dest, e)
	})
	err = mapArchiveError(err)
	var created string
	if err == nil {
		created, err = freeName(ctx, fsys, dir, stem)
	}
	if err == nil {
		err = fsys.Move(ctx, staging, created)
	}
	if err != nil {
		// The caller may have gone away, which is what stopped the walk; the
		// half-filled folder is removed regardless.
		if delErr := fsys.Delete(context.WithoutCancel(ctx), staging, vfs.DeleteOptions{Recursive: true}); delErr != nil {
			slog.Error("extract: could not remove a failed extraction", "path", staging, "err", delErr)
		}
		return "", err
	}
	return created, nil
}

// decompressInto writes a bare compressed stream to the first free name in dir
// taken from stem. VFS.Write lands it under that name only once it is whole.
func decompressInto(ctx context.Context, fsys vfs.VFS, archive *archiveutil.Archive, dir, stem string) (string, error) {
	created, err := freeName(ctx, fsys, dir, stem)
	if err != nil {
		return "", err
	}
	err = mapArchiveError(archive.Walk(ctx, func(e archiveutil.Entry) error {
		return writeEntry(ctx, fsys, archive, created, e)
	}))
	if err != nil {
		return "", err
	}
	return created, nil
}

// writeEntry streams one entry of archive to dest, refusing it when it is
// over the entry limit or takes the extraction over the total one. The
// declared size turns away an honest oversized entry outright; CapReader
// refuses one whose header lied, and since VFS.Write only lands a complete
// stream, nothing is left at dest either way. IfNoneMatch keeps a
// decompressed file from replacing one that appeared after its name was
// chosen.
func writeEntry(ctx context.Context, fsys vfs.VFS, archive *archiveutil.Archive, dest string, e archiveutil.Entry) error {
	if e.Size > archive.Limits().MaxEntryBytes {
		return mapArchiveError(archive.EntryTooLarge(e.Name))
	}
	rc, err := e.Open()
	if err != nil {
		return mapArchiveError(err)
	}
	defer rc.Close()
	capped := mapArchiveErrorReader{r: archive.CapReader(rc, e.Name, true)}
	if err := fsys.Write(ctx, dest, capped, vfs.WriteOptions{IfNoneMatch: "*"}); err != nil {
		return fmt.Errorf("failed to write %s: %w", e.Name, mapArchiveError(err))
	}
	return nil
}

// freeName returns dir/name, or the first numbered name beside it that nothing
// occupies.
func freeName(ctx context.Context, fsys vfs.VFS, dir, name string) (string, error) {
	for n := 0; ; n++ {
		p := path.Join(dir, storageutil.NumberedName(name, n))
		_, err := fsys.Stat(ctx, p)
		if errors.Is(err, vfs.ErrNotFound) {
			return p, nil
		}
		if err != nil {
			return "", fmt.Errorf("failed to stat %s: %w", p, err)
		}
	}
}

// openFilesArchive opens the archive at p in the files namespace of the device
// serial names. A device that is not attached is a [NotFoundError].
func openFilesArchive(ctx context.Context, registry vfs.Registry, serial, p string, limits ArchiveLimits) (*archiveutil.Archive, error) {
	fsys, err := FilesVFS(registry, serial)
	if err != nil {
		return nil, err
	}
	return openArchive(ctx, fsys, p, limits)
}

// openArchive opens the archive at p in fsys and identifies its format. A
// name Quark does not read as an archive, or content no format matches, is an
// [UnsupportedError]; a path that cannot be opened is a [NotFoundError].
func openArchive(ctx context.Context, fsys vfs.VFS, p string, limits ArchiveLimits) (*archiveutil.Archive, error) {
	archive, err := archiveutil.Open(ctx, fsys, p, limits)
	if err != nil {
		if !storageutil.IsSupportedArchive(p) {
			return nil, mapArchiveError(err)
		}
		var unsupported *archiveutil.UnsupportedError
		if errors.As(err, &unsupported) {
			return nil, mapArchiveError(err)
		}
		if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrIsDirectory) || errors.Is(err, vfs.ErrPermissionDenied) {
			return nil, notFound(fmt.Errorf("file not found: %s: %w", p, err))
		}
		return nil, mapArchiveError(err)
	}
	return archive, nil
}

// mapArchiveError translates archiveutil's [archiveutil.UnsupportedError] into
// this package's [UnsupportedError] while preserving any wrapped error
// (such as [EncryptedArchiveError], [ArchiveLimitError], or
// [UnsafeArchiveEntryError]).
func mapArchiveError(err error) error {
	if err == nil {
		return nil
	}
	var unsupported *UnsupportedError
	if errors.As(err, &unsupported) {
		return unsupported
	}
	var missing *NotFoundError
	if errors.As(err, &missing) {
		return missing
	}
	var archUnsupported *archiveutil.UnsupportedError
	if errors.As(err, &archUnsupported) {
		return &UnsupportedError{Err: archUnsupported.Err}
	}
	return err
}

type mapArchiveErrorReader struct {
	r io.Reader
}

func (m mapArchiveErrorReader) Read(p []byte) (int, error) {
	n, err := m.r.Read(p)
	if err != nil && !errors.Is(err, io.EOF) {
		err = mapArchiveError(err)
	}
	return n, err
}

// encryptedOr turns err into an [EncryptedArchiveError] naming name when it
// says a password is needed, and returns it unchanged otherwise.
func encryptedOr(name string, err error) error {
	return mapArchiveError(archiveutil.EncryptedOr(name, err))
}

// zipStoreBelow is the size under which an entry is stored whatever its type:
// deflate saves a handful of bytes on a file this small and costs a
// compressor reset per entry.
const zipStoreBelow = 256

// zipStoredExtensions are formats that are already compressed, so deflating
// them in a folder zip spends a core and saves nothing (#2757). This is the
// one list: ZipMethod reads it for both folder zips.
var zipStoredExtensions = map[string]bool{
	// Images.
	".jpg": true, ".jpeg": true, ".png": true, ".webp": true, ".heic": true, ".heif": true, ".gif": true, ".avif": true, ".jxl": true,
	// Video.
	".mp4": true, ".m4v": true, ".mov": true, ".mkv": true, ".webm": true, ".avi": true,
	// Audio.
	".mp3": true, ".aac": true, ".m4a": true, ".flac": true, ".ogg": true, ".opus": true,
	// Archives.
	".zip": true, ".gz": true, ".tgz": true, ".7z": true, ".rar": true, ".xz": true, ".bz2": true, ".zst": true,
	// Documents that are themselves zip containers or compressed streams.
	".pdf": true, ".docx": true, ".xlsx": true, ".pptx": true, ".odt": true, ".ods": true, ".odp": true, ".epub": true,
}

// zipStoredMIMETypes catches a compressed file whose name does not say so.
// Matched as a prefix, so "image/jpeg" also covers parameters after it.
var zipStoredMIMETypes = []string{
	"image/jpeg", "image/png", "image/webp", "image/heic", "image/heif", "image/gif", "image/avif", "image/jxl",
	"video/", "audio/",
	"application/zip", "application/gzip", "application/x-7z-compressed", "application/vnd.rar",
	"application/x-xz", "application/x-bzip2", "application/zstd", "application/pdf",
	"application/vnd.openxmlformats-officedocument.", "application/vnd.oasis.opendocument.", "application/epub+zip",
}

// ZipMethod is the compression a folder zip uses for an entry: zip.Store for
// an already-compressed format, by extension or MIME type, and for a file
// under 256 bytes; zip.Deflate, at the fastest level, for everything else.
func ZipMethod(name string, mimeType string, size int64) uint16 {
	if size < zipStoreBelow || zipStoredExtensions[strings.ToLower(filepath.Ext(name))] {
		return zip.Store
	}
	mimeType = strings.ToLower(mimeType)
	for _, prefix := range zipStoredMIMETypes {
		if strings.HasPrefix(mimeType, prefix) {
			return zip.Store
		}
	}
	return zip.Deflate
}

// zipCopyBuffer is the one copy buffer a folder zip reuses for every entry.
const zipCopyBuffer = 32 << 10

// copyEntry copies an entry's contents through buf. The reader is wrapped so
// an *os.File's WriteTo cannot bypass buf and allocate its own per entry,
// which for 5,000 small files was 160 MB of garbage per archive.
func copyEntry(dst io.Writer, src io.Reader, buf []byte) (int64, error) {
	return io.CopyBuffer(dst, struct{ io.Reader }{src}, buf)
}

// fastFlateWriters pools BestSpeed compressors across entries and archives,
// as archive/zip does for its default-level one: a flate.Writer is ~600 KiB.
var fastFlateWriters sync.Pool

// pooledFlateWriter returns its compressor to fastFlateWriters on Close.
type pooledFlateWriter struct {
	*flate.Writer
}

func (w pooledFlateWriter) Close() error {
	err := w.Writer.Close()
	fastFlateWriters.Put(w.Writer)
	return err
}

// newFolderZipWriter is a zip.Writer onto w whose Deflate is flate.BestSpeed:
// a folder download is bound by how fast it compresses, not by bytes saved.
func newFolderZipWriter(w io.Writer) *zip.Writer {
	zw := zip.NewWriter(w)
	zw.RegisterCompressor(zip.Deflate, func(out io.Writer) (io.WriteCloser, error) {
		if fw, ok := fastFlateWriters.Get().(*flate.Writer); ok {
			fw.Reset(out)
			return pooledFlateWriter{fw}, nil
		}
		fw, err := flate.NewWriter(out, flate.BestSpeed)
		if err != nil {
			return nil, err
		}
		return pooledFlateWriter{fw}, nil
	})
	return zw
}

// MaxPaths is the most paths one selection may name.
const MaxPaths = 2000

// SkippedListName is the name of the entry that lists what was left out,
// numbered like any other entry when a selected file already has it.
const SkippedListName = "skipped.txt"

// ErrNoPaths is a selection that names nothing.
var ErrNoPaths = errors.New("select at least one file to download")

// ErrTooManyPaths is a selection over MaxPaths.
var ErrTooManyPaths = fmt.Errorf("a download can hold at most %d files", MaxPaths)

// Path is one selected file: its path in the files namespace of the device
// Serial names, "" for the internal drive.
type Path struct {
	Serial   string `json:"serial"`
	FilePath string `json:"filePath"`
}

// Validate reports whether a selection is one ZipSelection takes: at least
// one path and at most MaxPaths.
func Validate(paths []Path) error {
	switch {
	case len(paths) == 0:
		return ErrNoPaths
	case len(paths) > MaxPaths:
		return ErrTooManyPaths
	}
	return nil
}

// SelectionKey is the stand-in file path a download token for this selection
// is bound to: "selection:" and the SHA-256 of the paths in order. The
// download presents the paths again and must hash to the same key, so a
// token cannot be spent on any other selection.
func SelectionKey(paths []Path) string {
	// Marshaling a slice of string-only structs cannot fail.
	encoded, _ := json.Marshal(paths)
	sum := sha256.Sum256(encoded)
	return "selection:" + hex.EncodeToString(sum[:])
}

// ZipSelectionParams is the selection to zip, who is asking, and where the
// archive goes.
type ZipSelectionParams struct {
	Ctx context.Context
	// Registry holds the files namespace of every attached device.
	Registry vfs.Registry
	// Access is the caller's: every path is checked against it for read.
	Access accessutil.Access
	// Visibility leaves out the caller's own private photos while their
	// collection is locked (#3499); they are listed in skipped.txt as any
	// unreadable path is.
	Visibility visibilityutil.View
	Paths      []Path
	// Writer receives the archive as it is built.
	Writer io.Writer
	// Strip is what every photo in the archive loses (#4177). A photo whose
	// type cannot be stripped goes in unchanged, one the stripper cannot walk
	// is left out, and the archive ends with fileutil.StripNoticeName naming
	// both.
	Strip photos.StripOptions
}

// ZipSelectionResult is what the archive ended up holding.
type ZipSelectionResult struct {
	// Entries is how many selected files the archive holds, not counting the
	// skipped list.
	Entries int
	// Skipped is every path left out, in selection order.
	Skipped []Path
}

// ZipSelection writes the selected files onto Writer as one zip, then a
// skipped.txt naming anything left out. A file that cannot be read is
// skipped; an error is returned only when the archive itself cannot be
// written, as when the client goes away or a read fails partway through a
// file, and the archive is then incomplete.
func ZipSelection(params ZipSelectionParams) (ZipSelectionResult, error) {
	zw := newSelectionZipWriter(params.Writer)
	z := selectionZip{
		ctx:      params.Ctx,
		registry: params.Registry,
		access:   params.Access,
		view:     params.Visibility,
		zw:       zw,
		buf:      make([]byte, copyBuffer),
		names:    entryNames{taken: map[string]bool{}},
		seen:     map[Path]bool{},
		strip:    params.Strip,
	}
	for _, p := range params.Paths {
		if err := z.add(p); err != nil {
			_ = zw.Close()
			return z.result, err
		}
	}
	if err := z.writeSkipped(); err != nil {
		_ = zw.Close()
		return z.result, err
	}
	if err := z.notice.Write(zw); err != nil {
		_ = zw.Close()
		return z.result, err
	}
	if err := zw.Close(); err != nil {
		return z.result, fmt.Errorf("failed to finish zip: %w", err)
	}
	return z.result, nil
}

// copyBuffer is the one buffer a selection zip copies every entry through.
const copyBuffer = 32 << 10

// selectionZip is one archive being built.
type selectionZip struct {
	ctx      context.Context
	registry vfs.Registry
	access   accessutil.Access
	view     visibilityutil.View
	zw       *zip.Writer
	buf      []byte
	names    entryNames
	// seen holds every path already added or skipped, so a path selected
	// twice is zipped once.
	seen   map[Path]bool
	result ZipSelectionResult
	// strip is what every photo loses, and notice records the ones whose
	// metadata could not be removed.
	strip  photos.StripOptions
	notice StripNotice
}

// entryNames hands out entry names no other entry in the archive has.
type entryNames struct {
	// taken holds every name given out, lowercased: an archive extracted on a
	// case-insensitive disk would otherwise overwrite one with another.
	taken map[string]bool
}

// skippedHeader opens the skipped list.
const skippedHeader = "These items could not be added to this zip. They may have been moved or deleted, " +
	"or you may not have access to them. Folders are not included.\n\n"

// isPhotoOrVideoPath reports whether filePath is a non-trash image or video
// path that may be served read-only through a shared photo album (#1952).
func isPhotoOrVideoPath(filePath string) bool {
	rel := accessutil.Canonical(filePath)
	if rel == "" || storageutil.IsTrashPath(rel) {
		return false
	}
	fileType := storageutil.DetermineFileTypeFromPath(rel)
	return fileType == storageutil.FileTypeImage || fileType == storageutil.FileTypeVideo
}

// add zips one selected file, or records it as skipped.
func (z *selectionZip) add(p Path) error {
	if err := z.ctx.Err(); err != nil {
		return err
	}
	key := Path{Serial: p.Serial, FilePath: accessutil.Canonical(p.FilePath)}
	if z.seen[key] {
		return nil
	}
	z.seen[key] = true

	readable := z.access.Check(p.Serial, p.FilePath, accessutil.Read).Readable ||
		(isPhotoOrVideoPath(p.FilePath) && z.access.CanReadSharedAlbumPhoto(p.Serial, p.FilePath))
	if !readable || !z.view.Servable(p.Serial, p.FilePath) {
		z.skip(p)
		return nil
	}
	fsys, err := FilesVFS(z.registry, p.Serial)
	if err != nil {
		z.skip(p)
		return nil
	}
	info, err := fsys.Stat(z.ctx, p.FilePath)
	if err != nil || info.IsDir {
		z.skip(p)
		return nil
	}
	r, err := OpenStripped(OpenStrippedParams{Ctx: z.ctx, FS: fsys, FilePath: p.FilePath, Info: info, Options: z.strip})
	if err != nil && !errors.Is(err, photos.ErrCannotStrip) {
		z.skip(p)
		return nil
	}
	name := z.names.claim(path.Base(key.FilePath))
	if !z.notice.Record(name, r, err) {
		return nil
	}
	defer r.Source.Close()

	w, err := z.zw.CreateHeader(&zip.FileHeader{
		Name:               name,
		Method:             ZipMethod(info.Name, info.MimeType, info.Size),
		Modified:           info.ModTime,
		UncompressedSize64: uint64(max(info.Size, 0)),
	})
	if err != nil {
		return fmt.Errorf("failed to create zip entry %s: %w", name, err)
	}
	// The reader is wrapped so a WriteTo cannot bypass buf and allocate its
	// own per entry.
	if _, err := io.CopyBuffer(w, struct{ io.Reader }{r.File}, z.buf); err != nil {
		return fmt.Errorf("failed to write zip entry %s: %w", name, err)
	}
	z.result.Entries++
	return nil
}

func (z *selectionZip) skip(p Path) {
	z.result.Skipped = append(z.result.Skipped, p)
}

// writeSkipped ends the archive with the list of what was left out, when
// anything was.
func (z *selectionZip) writeSkipped() error {
	if len(z.result.Skipped) == 0 {
		return nil
	}
	name := z.names.claim(SkippedListName)
	w, err := z.zw.CreateHeader(&zip.FileHeader{Name: name, Method: zip.Deflate, Modified: time.Now()})
	if err != nil {
		return fmt.Errorf("failed to create %s: %w", name, err)
	}
	if _, err := io.WriteString(w, skippedHeader); err != nil {
		return fmt.Errorf("failed to write %s: %w", name, err)
	}
	for _, p := range z.result.Skipped {
		line := p.FilePath
		if p.Serial != "" {
			line = p.Serial + ": " + line
		}
		if _, err := io.WriteString(w, line+"\n"); err != nil {
			return fmt.Errorf("failed to write %s: %w", name, err)
		}
	}
	return nil
}

// claim returns name, or name numbered " (1)", " (2)", ... before its
// extension when an earlier entry has it, and marks the result taken.
func (n entryNames) claim(name string) string {
	stem, ext := name, path.Ext(name)
	if ext != name {
		stem = strings.TrimSuffix(name, ext)
	} else {
		ext = ""
	}
	candidate := name
	for i := 1; n.taken[strings.ToLower(candidate)]; i++ {
		candidate = fmt.Sprintf("%s (%d)%s", stem, i, ext)
	}
	n.taken[strings.ToLower(candidate)] = true
	return candidate
}

// newSelectionZipWriter is a zip.Writer onto w whose Deflate runs at the
// fastest level: a selection download is bound by how fast it compresses, not
// by bytes saved. Photos and video are stored and never reach it.
func newSelectionZipWriter(w io.Writer) *zip.Writer {
	zw := zip.NewWriter(w)
	zw.RegisterCompressor(zip.Deflate, pooledCompressor)
	return zw
}

// flateWriters pools compressors across entries and archives: a flate.Writer
// is ~600 KiB, and a selection of 2,000 documents would otherwise make one
// per entry.

func pooledCompressor(out io.Writer) (io.WriteCloser, error) {
	if fw, ok := fastFlateWriters.Get().(*flate.Writer); ok {
		fw.Reset(out)
		return pooledFlateWriter{fw}, nil
	}
	fw, err := flate.NewWriter(out, flate.BestSpeed)
	if err != nil {
		return nil, err
	}
	return pooledFlateWriter{fw}, nil
}
