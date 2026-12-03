// Package thumbnailutil generates and caches image and video thumbnails, and
// the cover art of music tracks, on disk. It owns everything between "which file, which size" and "here are the
// cached bytes": the size tiers, the cache key and directory, thumbnail
// rendering (including the keyframe decoded out of an AV1 or VP8 video), and
// the perceptual hash that photo deduplication reads back out of the database.
//
// A thumbnail a client rendered and uploaded (#2379) is kept in the same
// cache and comes first: the size tiers are resized from it, and generating
// from the file is the fallback. A file the device cannot decode itself
// (H.264, HEVC or VP9 video, HEIC, a 3D model) is answered with [NeedsClientRender] so a client
// can render one and upload it.
//
// A track's thumbnail is its cover art (#2982): the picture embedded in it,
// or the cover image in its folder, whichever the music library recorded.
// [PrepareCover] keys the cache entry by the picture's hash, so the tracks of
// an album share one entry per size, and [GenerateCover] renders it.
//
// A library photo's grid tier ([SizeLg]) is generated ahead of the first
// request (#4219): a [Warmer] queues the photos an upload, a move or the
// startup backfill names and renders them one at a time, off the request
// path, yielding the decode semaphore to requests. [Warms] says which files
// it takes.
//
// HTTP concerns — ETag negotiation, status codes, the IO semaphore — stay with
// the caller, which asks [SemaphoreClass] which semaphore to hold; [ETagFromModTime] and [ContentTypeForExt] are here only because
// they are derived from the cache entry the service produced.
package thumbnailutil

import (
	"context"
	"errors"
	"fmt"
	"io"
	"mime/multipart"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// SemaphoreClass is the kind of work generating the thumbnail for the file at
// path is, so the caller holds that class's semaphore: a keyframe decode for
// a video, a RAW preview decode (or conversion) for a camera RAW, and an image decode for
// everything else.
func SemaphoreClass(path string, isVideo bool) iosemutil.Class {
	switch {
	case isVideo:
		return iosemutil.Video
	case photoutil.IsRawFile(path):
		return iosemutil.Raw
	}
	return iosemutil.Decode
}

// Size represents the supported thumbnail size tiers.
type Size string

const (
	SizeSm Size = "sm" // 96×96  – grid icons / file browser
	SizeMd Size = "md" // 240×240 – card previews
	SizeLg Size = "lg" // 400×400 – detail view (legacy default)
	// SizePreview is the whole photo, uncropped, its long edge scaled down
	// to [PreviewLongEdge]: what the viewer shows full screen before, and
	// usually instead of, the original (#4220). It is always a JPEG.
	SizePreview Size = "preview"
)

// PreviewLongEdge is the long edge of a [SizePreview] thumbnail, in pixels:
// sharp on a phone or laptop screen, a few hundred KB as a JPEG.
const PreviewLongEdge = 2048

// The JPEG qualities the cache encodes at: the square tiers, and the preview,
// which is large enough that a little less quality saves a lot of bytes.
const (
	gridQuality    = 85
	previewQuality = 82
)

// The reasons [ClientRenderReason] gives.
const (
	// ClientRenderUnsupported is a video whose codec the device cannot decode.
	ClientRenderUnsupported = "unsupported"
	// ClientRenderUnreadable is a video file that does not parse as one.
	ClientRenderUnreadable = "unreadable"
)

// ErrInvalidThumbnail reports an uploaded thumbnail that is not a JPEG or PNG, is
// larger than [MaxClientThumbnailBytes], or is bigger on a side than a
// thumbnail needs to be.
var ErrInvalidThumbnail = errors.New("invalid thumbnail")

// ErrNotMedia reports a thumbnail a client sent for a file that is not a
// photo, a video or a 3D model. A track's cover comes from the track, never a
// client.
var ErrNotMedia = errors.New("only photos, videos and 3D models have thumbnails")

// ErrNoCover reports a track with no cover art: no library row, a row that
// names no cover, or a picture that no longer matches the row.
var ErrNoCover = errors.New("track has no cover art")

// ErrNoThumbnail reports a thumbnail upload with no "thumbnail" part in it.
var ErrNoThumbnail = errors.New(`send the thumbnail as a "thumbnail" part`)

// ErrSourceNotFound reports a thumbnail sent for a file that is not there.
var ErrSourceNotFound = errors.New("file not found")

// MaxClientThumbnailBytes is the largest thumbnail a client may upload. One
// with a 400px long edge is a few tens of KB.
const MaxClientThumbnailBytes int64 = 2 << 20

// ErrUnsupportedSource reports a source the thumbnail pipeline cannot decode —
// an unknown format, a truncated file.
var ErrUnsupportedSource = errors.New("unsupported thumbnail source")

// MaxBufferedSourceBytes caps a source that cannot seek, such as an archive
// entry. Decoding reads EXIF back out of the stream, so [BufferSource] holds
// such a source in memory whole.
// ponytail: a larger entry gets no thumbnail; spool it to a temp file if big
// scans inside archives need one.
const MaxBufferedSourceBytes int64 = 64 << 20

// PrepareParams describes a thumbnail request far enough to locate its cache
// entry: which file, at which size, and how stale the entry may be.
type PrepareParams struct {
	// Queries reads the user's server-side rotation for the photo.
	Queries db.Querier
	// Serial is the device serial the file belongs to, empty for local files.
	Serial string
	// RelPath is the path used for database lookups (no leading slash).
	RelPath string
	// FilePath is the raw request path, used for the cache key.
	FilePath string
	// Size is the requested size tier.
	Size Size
	// SrcModTime is the source file's modification time; a cache entry older
	// than it is stale.
	SrcModTime time.Time
}

// PrepareResult is everything needed to either serve the cache entry or
// regenerate it.
type PrepareResult struct {
	CachedPath       string
	CachedModTime    time.Time
	Hit              bool
	RotationQuarters int64
	Width            uint
	Height           uint
}

// PrepareCoverParams names a track's cover thumbnail.
type PrepareCoverParams struct {
	Ctx context.Context
	// Queries reads the track's row in the music library.
	Queries db.Querier
	// Serial and RelPath name the track.
	Serial  string
	RelPath string
	// Size is the requested size tier.
	Size Size
}

// PrepareCoverResult is the cover's cache entry and where its picture comes
// from.
type PrepareCoverResult struct {
	CachedPath    string
	CachedModTime time.Time
	Hit           bool
	// CoverSource is "embedded" or "folder:<name>", as the library stored it.
	CoverSource string
	// CoverKey is the hex sha256 of the picture.
	CoverKey string
	Width    uint
	Height   uint
}

// GenerateCoverParams renders a track's cover into its cache entry.
type GenerateCoverParams struct {
	// Ctx bounds the namespace reads.
	Ctx context.Context
	// FS is the namespace of the device the track is on.
	FS vfs.VFS
	// RelPath is the track's path in FS.
	RelPath string
	// CoverSource and CoverKey are from [PrepareCoverResult].
	CoverSource string
	CoverKey    string
	// Width and Height are the target dimensions.
	Width  uint
	Height uint
	// CachedPath is where the encoded thumbnail is committed.
	CachedPath string
}

// GenerateParams renders the thumbnail of a file in a namespace. An image is
// decoded from the namespace; a camera RAW is decoded from the JPEG preview it
// carries, read from the namespace, and a video has a representative keyframe decoded from its host
// path, which fails with videoutil.ErrNoDecoder for any codec but AV1 and VP8.
type GenerateParams struct {
	// Ctx bounds the namespace reads and the video probe.
	Ctx context.Context
	// Queries stores a photo's hashes for duplicate detection. Nil skips them.
	Queries db.Querier
	// FS is the namespace of the device the file is on.
	FS vfs.VFS
	// Serial and RelPath name the file: RelPath is its path in FS, and both
	// key the photo's hashes.
	Serial  string
	RelPath string
	// Ext is the lowercase source extension, which picks the cache encoding.
	Ext string
	// IsVideo selects the keyframe decode.
	IsVideo bool
	// Width and Height are the target dimensions.
	Width  uint
	Height uint
	// RotationQuarters applies the user's server-side rotation.
	RotationQuarters int64
	// CachedPath is where the encoded thumbnail is committed.
	CachedPath string
}

// GenerateFromReaderParams renders a thumbnail from an already-open stream: a
// library image [Generate] opened, an archive entry, an avatar. Video and RAW
// sources are not supported here.
type GenerateFromReaderParams struct {
	// Queries stores the photo's hashes for duplicate detection. Nil skips
	// them, as an archive entry does: it is not a library photo.
	Queries db.Querier
	// Serial and RelPath identify the photo the hashes belong to.
	Serial  string
	RelPath string
	// Reader is the source image. Decoding reads EXIF back out of it, so it
	// seeks: a vfs.File does, and [BufferSource] makes a bounded stream that.
	Reader io.ReadSeeker
	// Ext is the lowercase source extension, used for format detection.
	Ext string
	// Width and Height are the target dimensions.
	Width  uint
	Height uint
	// RotationQuarters applies the user's server-side rotation.
	RotationQuarters int64
	// CachedPath is where the encoded thumbnail is committed.
	CachedPath string
}

// GenerateResult reports the committed cache entry.
type GenerateResult struct {
	CachedModTime time.Time
}

// StoreClientThumbnailParams is a thumbnail a client rendered for a file: a
// JPEG, long edge 400, rotation applied.
type StoreClientThumbnailParams struct {
	// Queries stores a photo's hashes for duplicate detection. Nil skips them.
	Queries db.Querier
	// Serial and RelPath name the file, as a request spells them.
	Serial  string
	RelPath string
	// Source is the file the thumbnail is of, already open, streamed for its
	// content hash. Nil stores only the perceptual hash.
	Source io.ReadSeeker
	// Reader is the JPEG or PNG, read to EOF or one byte past the size limit.
	Reader io.Reader
	// SkipHash skips the perceptual hash, which only photos are compared by:
	// set for a video or a 3D model.
	SkipHash bool
}

// StoreClientThumbnailResult reports the stored thumbnail.
type StoreClientThumbnailResult struct {
	CachedPath string
}

// FromClientThumbnailParams asks for a size tier of a file, resized from the
// thumbnail a client uploaded for it.
type FromClientThumbnailParams struct {
	// Queries reads the user's rotation for the photo.
	Queries db.Querier
	// Serial and RelPath identify the file.
	Serial  string
	RelPath string
	// FilePath is the raw request path, used for the tier's cache key.
	FilePath string
	// SourceModTime is the file's modification time. A thumbnail older than
	// the file is stale and ignored.
	SourceModTime time.Time
	Size          Size
}

// FromClientThumbnailResult is the tier to serve. Found is false when the
// file has no fresh client thumbnail.
type FromClientThumbnailResult struct {
	Found         bool
	CachedPath    string
	CachedModTime time.Time
}

// StoreClientThumbnailsParams attaches the "thumbnail" part of a multipart
// body to an existing file. Other parts are skipped.
type StoreClientThumbnailsParams struct {
	Queries db.Querier
	// Registry holds one namespace per device; the file is found in Serial's.
	Registry vfs.Registry
	// Serial and RelPath name the file, as the request did.
	Serial  string
	RelPath string
	Reader  *multipart.Reader
}

// StoreClientThumbnailsResult reports the stored thumbnail.
type StoreClientThumbnailsResult struct{}

// WarmerParams configures a [Warmer].
type WarmerParams struct {
	// Queries reads each photo's rotation and stores its hashes.
	Queries db.Querier
	// Registry holds one files namespace per device; a photo is read
	// through its device's.
	Registry vfs.Registry
	// IOSemaphore, when set, is the semaphore set requests hold; each
	// generation holds the class [SemaphoreClass] names, and only while a
	// request could still take another slot of it.
	IOSemaphore *iosemutil.Semaphore
}

// WarmItem names a file whose grid tier a [Warmer] generates.
type WarmItem struct {
	// Serial is the device, empty for the internal drive.
	Serial string
	// RelPath is the file's path in the device's namespace.
	RelPath string
}

// Warmer generates the grid tier of library photos in the background, one at
// a time, so the first grid view of a fresh upload is served from the cache
// (#4219). [NewWarmer] makes one, [Warmer.Run] works its queue, and
// [Warmer.Enqueue] and [Warmer.Watch] fill it.
type Warmer struct {
	params  WarmerParams
	queue   chan WarmItem
	mu      sync.Mutex
	pending map[WarmItem]bool
}

// ParseSize parses the ?size= query parameter, defaulting to lg.
func ParseSize(raw string) Size {
	switch Size(raw) {
	case SizeSm:
		return SizeSm
	case SizeMd:
		return SizeMd
	case SizePreview:
		return SizePreview
	default:
		return SizeLg
	}
}

// Dimensions returns the pixel dimensions for a given size tier. The preview
// tier's height is 0: it is fit within [PreviewLongEdge] rather than cropped
// to a square.
func Dimensions(size Size) (width, height uint) {
	switch size {
	case SizePreview:
		return PreviewLongEdge, 0
	case SizeSm:
		return 96, 96
	case SizeMd:
		return 240, 240
	default: // SizeLg and any unknown value
		return 400, 400
	}
}

// ETagFromModTime returns a quoted ETag string derived from a file's
// modification time.
func ETagFromModTime(t time.Time) string {
	return fmt.Sprintf(`"%x"`, t.UnixNano())
}

// ContentType returns the MIME type of a size tier of a thumbnail whose source
// has the extension ext: the preview tier is always a JPEG.
func ContentType(ext string, size Size) string {
	if size == SizePreview {
		return "image/jpeg"
	}
	return ContentTypeForExt(ext)
}

// ContentTypeForExt returns the MIME type for a thumbnail based on its source
// file extension.
func ContentTypeForExt(ext string) string {
	switch ext {
	case ".png":
		return "image/png"
	case ".jpg", ".jpeg":
		return "image/jpeg"
	default:
		return "image/jpeg"
	}
}
