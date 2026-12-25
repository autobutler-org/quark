// Package storageutil is the storage layer beneath the VFS: detecting and mounting USB drives and their partitions,
// device status and roles, the trash, reading and extracting archives, and the file operations the services call.
package storageutil

// cspell:ignore trolltech

import (
	"errors"
	"fmt"
	"io/fs"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"golang.org/x/text/cases"
	"golang.org/x/text/unicode/norm"
)

type FileType string

var ErrPathNotFound = errors.New("path not found")

const (
	FileTypeAudio     FileType = "audio"
	FileTypeCB7       FileType = "cb7"
	FileTypeCBR       FileType = "cbr"
	FileTypeCBT       FileType = "cbt"
	FileTypeCBZ       FileType = "cbz"
	FileTypeDocx      FileType = "docx"
	FileTypeEpub      FileType = "epub"
	FileTypeFB2       FileType = "fb2"
	FileTypeFolder    FileType = "folder"
	FileTypeGeneric   FileType = "generic"
	FileTypeImage     FileType = "image"
	FileTypeMobi      FileType = "mobi"
	FileTypePDF       FileType = "pdf"
	FileTypeQdoc      FileType = "qdoc"
	FileTypeQsheet    FileType = "qsheet"
	FileTypeQslide    FileType = "qslide"
	FileTypeSlideshow FileType = "slideshow"
	FileTypeSvg       FileType = "svg"
	FileTypeVideo     FileType = "video"
	FileTypeXlsx      FileType = "xlsx"
	FileTypeSpacer    FileType = "spacer"
	FileTypeArchive   FileType = "archive"
	FileTypeText      FileType = "text"
	FileTypeCode      FileType = "code"
)

// rawImageMIMETypes is the one list of camera RAW extensions, each with its
// MIME type: the shared-mime-info name where there is one. DetermineFileTypeFromPath,
// IsRawImageExtension and ImageMIMETypeFromExtension all read it, so a RAW
// format cannot be an image to one of them and unknown to another (#4200).
var rawImageMIMETypes = map[string]string{
	".raw": "image/x-raw",
	".cr2": "image/x-canon-cr2",
	".cr3": "image/x-canon-cr3",
	".nef": "image/x-nikon-nef",
	".nrw": "image/x-nikon-nrw",
	".arw": "image/x-sony-arw",
	".srf": "image/x-sony-srf",
	".sr2": "image/x-sony-sr2",
	".orf": "image/x-olympus-orf",
	".rw2": "image/x-panasonic-rw2",
	".pef": "image/x-pentax-pef",
	".dng": "image/x-adobe-dng",
	".raf": "image/x-fuji-raf",
	".rwl": "image/x-leica-rwl",
	".x3f": "image/x-sigma-x3f",
	".3fr": "image/x-hasselblad-3fr",
	".iiq": "image/x-phaseone-iiq",
	".erf": "image/x-epson-erf",
	".mrw": "image/x-minolta-mrw",
	".srw": "image/x-samsung-srw",
	".kdc": "image/x-kodak-kdc",
	".dcr": "image/x-kodak-dcr",
	".mos": "image/x-leaf-mos",
}

// rasterImageMIMETypes is every other raster image extension, each with its
// MIME type. SVG is not here: it is XML, and has a file type of its own.
var rasterImageMIMETypes = map[string]string{
	".jpg":  "image/jpeg",
	".jpeg": "image/jpeg",
	".png":  "image/png",
	".gif":  "image/gif",
	".webp": "image/webp",
	".bmp":  "image/bmp",
	".tiff": "image/tiff",
	".tif":  "image/tiff",
	".heic": "image/heic",
	".heif": "image/heic",
	".avif": "image/avif",
	".jxl":  "image/jxl",
}

// RawImageExtensions returns every camera RAW extension, lowercase with its
// dot, sorted.
func RawImageExtensions() []string {
	return slices.Sorted(maps.Keys(rawImageMIMETypes))
}

// RasterImageExtensions returns every raster image extension that is not
// camera RAW, lowercase with its dot, sorted. With RawImageExtensions it is
// everything DetermineFileTypeFromPath calls an image.
func RasterImageExtensions() []string {
	return slices.Sorted(maps.Keys(rasterImageMIMETypes))
}

// ImageMIMETypeFromExtension returns the image/ MIME type of an image
// extension, with or without its dot and in any case, or
// application/octet-stream for anything else.
func ImageMIMETypeFromExtension(extension string) string {
	normalizedExt := strings.TrimSpace(strings.ToLower(extension))
	if normalizedExt != "" && !strings.HasPrefix(normalizedExt, ".") {
		normalizedExt = "." + normalizedExt
	}
	if normalizedExt == ".svg" {
		return "image/svg+xml"
	}
	if mimeType, ok := rasterImageMIMETypes[normalizedExt]; ok {
		return mimeType
	}
	if mimeType, ok := rawImageMIMETypes[normalizedExt]; ok {
		return mimeType
	}
	return "application/octet-stream"
}

// IsRawImageExtension reports whether an extension, dot included and in any
// case, is a camera RAW format.
func IsRawImageExtension(extension string) bool {
	_, ok := rawImageMIMETypes[strings.TrimSpace(strings.ToLower(extension))]
	return ok
}

func AudioMIMETypeFromExtension(extension string) string {
	normalizedExt := strings.TrimSpace(strings.ToLower(extension))
	if normalizedExt == "" {
		return "application/octet-stream"
	}
	if !strings.HasPrefix(normalizedExt, ".") {
		normalizedExt = "." + normalizedExt
	}

	switch normalizedExt {
	case ".mp3":
		return "audio/mpeg"
	case ".wav":
		return "audio/wav"
	case ".flac":
		return "audio/flac"
	case ".aac":
		return "audio/aac"
	case ".ogg":
		return "audio/ogg"
	case ".m4a", ".m4b":
		return "audio/mp4"
	case ".wma":
		return "audio/x-ms-wma"
	case ".opus":
		return "audio/opus"
	default:
		return "application/octet-stream"
	}
}

// videoMIMETypes is every video extension, each with its MIME type. A host's
// mime.types is not asked: Debian's names .ts a Qt translation file
// (text/vnd.trolltech.linguist), which hid an MPEG-TS video from everything
// that looks for video/ (#3413).
var videoMIMETypes = map[string]string{
	".mp4":  "video/mp4",
	".m4v":  "video/x-m4v",
	".webm": "video/webm",
	".ogv":  "video/ogg",
	".avi":  "video/x-msvideo",
	".mov":  "video/quicktime",
	".mkv":  "video/x-matroska",
	".wmv":  "video/x-ms-wmv",
	".flv":  "video/x-flv",
	".3gp":  "video/3gpp",
	".3g2":  "video/3gpp2",
	".mpeg": "video/mpeg",
	".mpg":  "video/mpeg",
	".ts":   "video/mp2t",
}

// VideoMIMETypeFromExtension returns the video/ MIME type of a video
// extension, dot included and in any case, or "" for anything else.
func VideoMIMETypeFromExtension(extension string) string {
	return videoMIMETypes[strings.TrimSpace(strings.ToLower(extension))]
}

func DetermineFileTypeFromPath(filePath string) FileType {
	// Empty string or "/" represents a folder
	if filePath == "" || filePath == "/" {
		return FileTypeFolder
	}

	if strings.HasSuffix(strings.ToLower(filePath), ".fb2.zip") {
		return FileTypeFB2
	}

	ext := strings.ToLower(filepath.Ext(filePath))
	if IsRawImageExtension(ext) || rasterImageMIMETypes[ext] != "" {
		return FileTypeImage
	}
	if videoMIMETypes[ext] != "" {
		return FileTypeVideo
	}
	switch ext {
	case ".pdf":
		return FileTypePDF
	// Presentation formats: PowerPoint (.pptx, .pptm, .ppsx) opens in the
	// read-only presentation viewer (#3268); .odp is classified as a slideshow
	// (#3275) and stays on the generic viewer with document properties until
	// backend ODP slide preview (#3274) lands. Legacy binary .ppt has no reader,
	// so it stays generic.
	case ".pptx", ".pptm", ".ppsx", ".odp":
		return FileTypeSlideshow
	// SVG is XML, not a raster codec: it cannot be decoded, resized into a
	// thumbnail, or converted to JPEG the way the formats below can, so it
	// gets its own type rather than reaching those paths and failing (#1806).
	case ".svg":
		return FileTypeSvg
	case ".mp3", ".wav", ".flac", ".aac", ".ogg", ".m4a", ".m4b", ".wma", ".opus":
		return FileTypeAudio
	case ".epub":
		return FileTypeEpub
	case ".cbz":
		return FileTypeCBZ
	case ".fb2", ".fbz":
		return FileTypeFB2
	case ".mobi", ".azw3", ".azw":
		return FileTypeMobi
	case ".cbr":
		return FileTypeCBR
	case ".cb7":
		return FileTypeCB7
	case ".cbt":
		return FileTypeCBT
	case ".qdoc":
		return FileTypeQdoc
	case ".qsheet":
		return FileTypeQsheet
	case ".qslide":
		return FileTypeQslide
	// Every format the read-only document viewer opens (#3265).
	case ".docx", ".docm", ".odt", ".rtf":
		return FileTypeDocx
	// .xlsm is the same OOXML package as .xlsx with macros attached, so it
	// reads identically. .xls is deliberately absent: the legacy binary
	// format is not OOXML and needs a different parser entirely (#1741).
	case ".xlsx", ".xlsm":
		return FileTypeXlsx
	case ".zip", ".rar", ".tar", ".gz", ".tgz", ".7z",
		".bz2", ".tbz2", ".tbz", ".xz", ".txz", ".zst", ".tzst",
		".jar", ".apk", ".whl":
		return FileTypeArchive
	case ".txt", ".md", ".markdown", ".rst", ".log", ".env":
		return FileTypeText
	case ".json", ".yaml", ".yml", ".toml", ".xml", ".ini", ".cfg", ".conf",
		// Web
		".html", ".htm", ".css", ".scss", ".sass", ".less",
		// JavaScript / TypeScript (.ts is MPEG transport stream — stays as video)
		".js", ".mjs", ".cjs", ".jsx", ".tsx",
		// Go
		".go",
		// Systems languages
		".c", ".h", ".cpp", ".cc", ".cxx", ".hpp", ".cs", ".rs", ".zig",
		// JVM
		".java", ".kt", ".kts", ".scala", ".groovy",
		// Scripting
		".py", ".rb", ".php", ".lua", ".perl", ".pl",
		// Shell
		".sh", ".bash", ".zsh", ".fish",
		// Mobile
		".swift", ".dart", ".m",
		// Data / query
		".sql", ".graphql", ".gql",
		// Config / infra
		".tf", ".hcl", ".dockerfile", ".makefile",
		// Lisp family
		".lisp", ".cl", ".scm", ".clj", ".cljs", ".ex", ".exs", ".erl", ".hrl":
		return FileTypeCode
	default:
		// The path alone cannot say whether it names a folder: callers pass
		// VFS-relative names, which mean nothing to the process working
		// directory (#3720). A caller with a FileInfo checks IsDir first.
		return FileTypeGeneric
	}
}

// IsComicFileType reports whether ft is a comic book archive format
// (.cbz, .cbr, .cb7, or .cbt).
func IsComicFileType(ft FileType) bool {
	return ft == FileTypeCBZ || ft == FileTypeCBR || ft == FileTypeCB7 || ft == FileTypeCBT
}

// IsBookFileType reports whether ft is a book or comic format that belongs to
// the Books library and app grant (PDF, EPUB, FB2, Kindle, CBZ, CBR, CB7, or CBT).
func IsBookFileType(ft FileType) bool {
	return ft == FileTypePDF || ft == FileTypeEpub || ft == FileTypeFB2 || ft == FileTypeMobi || IsComicFileType(ft)
}

func GetFolderSize(dir string) (int64, error) {
	var size int64
	err := filepath.Walk(dir, func(_ string, info fs.FileInfo, err error) error {
		if err != nil {
			return err // coverage: ignore - requires filesystem permission errors during walk
		}
		if !info.IsDir() {
			size += info.Size()
		}
		return nil
	})
	if err != nil {
		return 0, fmt.Errorf("error calculating folder size for %s: %w", dir, err) // coverage: ignore - requires filesystem permission errors during walk
	}
	return size, nil
}

// WriteTempPrefix starts the name of the temp file a write streams into before
// it is renamed over its destination. The temp sits in the destination's own
// directory so the rename is atomic, which is why listings must skip it (#1828).
const WriteTempPrefix = ".vfs-write-"

// ProbeTempPrefix starts the name of temporary files created by [ProbeDisk]
// (#2968). Each probe uses a unique name so concurrent probes on a shared
// mount never collide, and listings skip them.
const ProbeTempPrefix = ".quark-probe-"

// ChatAttachmentsDirName is the directory in the data directory, beside
// files, that holds the ciphertext of every file sent in chat, one folder per
// channel.
const ChatAttachmentsDirName = "chat-attachments"

// AvatarsDirName is the hidden directory at the root of the shared files
// directory that holds durable user profile pictures (#2968).
const AvatarsDirName = ".quark-avatars"

// EmojiDirName is the hidden directory at the root of the shared files
// directory that holds the household's chat emoji (#5366).
const EmojiDirName = ".quark-emoji"

// ClientThumbnailsDirName is the hidden directory at the root of the shared
// files directory that holds client-rendered thumbnails and previews that the
// server cannot regenerate (#2968).
const ClientThumbnailsDirName = ".quark-client-thumbnails"

// VersionsDirName is the hidden directory beside a versioned file that holds
// its earlier copies, one store per file name (#1173). See
// docs/architecture/versions.md.
const VersionsDirName = ".quark-versions"

// OriginalsDirName is the hidden directory beside an edited photo that holds
// the file as it was before its first saved edit, under the photo's own name
// (#4163). See docs/architecture/photo-edits.md.
const OriginalsDirName = ".quark-originals"

// VersionPolicyFileName is the file inside a folder's VersionsDirName that
// holds the folder's own version retention (#4713). The name is reserved, so
// no file can have a store that collides with it. See
// docs/architecture/versions.md.
const VersionPolicyFileName = ".quark-version-policy.json"

// PhotoPresetsFileName is the hidden file in an account's home that holds its
// saved photo edit presets (#4205). See docs/architecture/photo-edits.md.
const PhotoPresetsFileName = ".quark-photo-presets.json"

// PhotoSignatureFileName is the hidden file in an account's home that holds
// the signature its markup editor places on photos (#4642). See
// docs/architecture/photo-edits.md.
const PhotoSignatureFileName = ".quark-photo-signature.json"

// GDriveCheckpointFileName is the append-only JSONL checkpoint file stored
// inside a Google Drive import folder so interrupted transfers resume cleanly
// (#3985). Listings and backups skip it; deleting the import folder removes it.
const GDriveCheckpointFileName = ".quark-gdrive-checkpoint.jsonl"

// UploadStagingDirName is the hidden directory under the files root where
// resumable uploads stage partial files when backed by a shared database so
// multiple instances share one staging area on the same filesystem (#2967).
// It is not backed up: partial uploads are ephemeral until committed.
const UploadStagingDirName = ".quark-uploads"

// IsBackedUpInternalName reports whether an internal directory holds files a
// backup must copy even though every listing hides it: a kept original is the
// only copy of the camera's bytes (#4163), and avatars, chat emoji and client-rendered
// thumbnails cannot be regenerated from the user's files alone (#2968). A
// version store is not: it is history that retention prunes anyway.
func IsBackedUpInternalName(name string) bool {
	return name == OriginalsDirName || name == AvatarsDirName || name == EmojiDirName || name == ClientThumbnailsDirName
}

// IsInternalName reports whether a directory entry is Quark's own bookkeeping
// rather than user content: the old hidden trash, a file's version store or
// a folder's version retention, an edited photo's kept original, durable avatars,
// chat emoji or client-rendered thumbnails, an account's photo presets or saved signature, a
// Google Drive import checkpoint, the shared upload staging directory, a disk
// probe temp, or a write still in flight. The trash itself sits beside FilesDir
// now (#2173), but trashed items are still addressed as `.trash/...`, so the
// name stays reserved, and an old trash is hidden until its first use moves it
// out. Every other dotfile is the user's — a `.env` they uploaded must stay
// visible.
func IsInternalName(name string) bool {
	return name == TrashPathPrefix ||
		name == VersionsDirName ||
		name == VersionPolicyFileName ||
		name == OriginalsDirName ||
		name == AvatarsDirName ||
		name == EmojiDirName ||
		name == ClientThumbnailsDirName ||
		name == PhotoPresetsFileName ||
		name == PhotoSignatureFileName ||
		name == GDriveCheckpointFileName ||
		name == UploadStagingDirName ||
		strings.HasPrefix(name, WriteTempPrefix) ||
		strings.HasPrefix(name, ProbeTempPrefix)
}

// NumberedName is fileName with _(n) before its extension: NumberedName("a.txt",
// 2) is "a_(2).txt". n of zero is fileName itself, so a caller can count from
// zero over every name an upload may take. A name that is all extension
// (".env") gets "file" as its stem.
//
// The stem is shortened, never the number or the extension, so a numbered name
// stays within MaxFileNameBytes when fileName does.
func NumberedName(fileName string, n int) string {
	if n == 0 {
		return fileName
	}
	ext := filepath.Ext(fileName)
	stem := strings.TrimSuffix(fileName, ext)
	if stem == "" {
		stem = "file"
	}
	suffix := fmt.Sprintf("_(%d)%s", n, ext)
	return shortenStem(stem, MaxFileNameBytes-len(suffix)) + suffix
}

// MaxFileNameBytes is the longest file name, in bytes, that every drive Quark
// writes to can hold: ext4 and exFAT alike.
const MaxFileNameBytes = 255

// SafeFileName is fileName made safe for every drive an upload can land on
// (#4212). It is converted to Unicode NFC, the characters a FAT or exFAT
// drive refuses (: * ? " < > | \ and control characters) become _, trailing
// dots and spaces are trimmed, and a name over MaxFileNameBytes loses the end
// of its stem, keeping its extension. A name with nothing left is "file". A
// dotfile (".env") keeps its name.
func SafeFileName(fileName string) string {
	cleaned := strings.Map(func(r rune) rune {
		if r < ' ' || r == 0x7f || strings.ContainsRune(unsafeNameChars, r) {
			return '_'
		}
		return r
	}, norm.NFC.String(fileName))
	cleaned = strings.TrimRight(cleaned, ". ")
	if cleaned == "" {
		return "file"
	}
	if len(cleaned) <= MaxFileNameBytes {
		return cleaned
	}
	ext := filepath.Ext(cleaned)
	if len(ext) >= MaxFileNameBytes/2 {
		// An "extension" this long is part of the name: shorten the whole.
		ext = ""
	}
	stem := strings.TrimSuffix(cleaned, ext)
	return shortenStem(stem, MaxFileNameBytes-len(ext)) + ext
}

// FoldName is the key two file names are compared by when an upload looks for
// a collision (#4212): Unicode NFC, then case-folded. IMG_0001.heic and
// IMG_0001.HEIC fold alike, and so do the NFD name an iPhone sends and its
// NFC form, because an exFAT drive holds only one of each.
func FoldName(fileName string) string {
	return cases.Fold().String(norm.NFC.String(fileName))
}

// SetupFilesDir prepares the system storage root. Called once on startup.
func SetupFilesDir() error {
	return setupFilesDirIn(GetDataDir())
}

// InitializeDeviceDataDir creates the quark data directory structure on a device
func InitializeDeviceDataDir(mountPoint string) error {
	dataDir := GetDataDirForDevice(mountPoint)
	filesDir := ConstructFilesDir(dataDir)

	if err := os.MkdirAll(filesDir, 0755); err != nil {
		return err // coverage: ignore - requires filesystem permission errors
	}

	return nil
}

func FindUsbDeviceBySerial(serial string) (UsbDevice, error) {
	usbDevices, err := ListUsbDevices(true)
	if err != nil {
		return nil, err
	}
	for _, device := range usbDevices {
		if device.GetSerial() == serial {
			return device, nil
		}
	}
	return nil, fmt.Errorf("USB device with serial %q not found", serial)
}

// SafeJoin joins base with the provided path segments and returns an error if
// the resulting path would escape the base directory (path traversal guard).
func SafeJoin(base string, parts ...string) (string, error) {
	return safeJoin(base, parts...)
}

// ResolvePending follows the symlinks on p, a path lexically inside base that
// need not exist yet, and returns where it really lands: the deepest ancestor
// that exists is resolved and the components that do not are appended, so a
// file about to be created resolves to the directory it will land in. It
// reports false when p runs through a link that resolves to nothing, since a
// write through a dangling link lands wherever the link points. base must
// exist; the walk stops there.
func ResolvePending(base, p string) (string, bool) {
	return resolvePending(filepath.Clean(base), filepath.Clean(p), filepath.EvalSymlinks)
}
