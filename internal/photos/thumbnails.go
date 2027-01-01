package photos

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/internal/videos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/sprocket/pkg/sprocket"
	"github.com/gin-gonic/gin"
	"image"
	"image/jpeg"
	// Register JPEG decoder with image.Decode.
	_ "image/jpeg"
	"image/png"
	"io"
	"io/fs"
	"log"
	"log/slog"
	"mime/multipart"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Immutable is the Cache-Control for a URL whose v matches the current
// version. private keeps a shared cache from ever storing a user's picture.
const Immutable = "private, max-age=31536000, immutable"

// Revalidate is the Cache-Control for every other request: the client may
// store the response but must revalidate it by ETag before each use.
const Revalidate = "no-cache"

// Version is a photo or video thumbnail's version as clients write it in v:
// the source file's mtime in Unix seconds and its saved rotation in quarter
// turns, as in "1700000000.1". A Live Photo showing a key photo the caller
// sees (#4159) adds that choice's version, as in "1700000000.1.k9f2c", and a
// camera RAW photo with a saved development recipe (#6028) adds ".r<version>",
// since the thumbnail changes with it. The photo listing carries all of them.
func Version(srcModTime time.Time, rotationQuarters int64, keyFrame, rawDevelop string) string {
	v := fmt.Sprintf("%d.%d", srcModTime.Unix(), rotationQuarters)
	if keyFrame != "" {
		v += ".k" + keyFrame
	}
	if rawDevelop != "" {
		v += ".r" + rawDevelop
	}
	return v
}

// AvatarVersion is the version of a profile picture or a household emoji as
// clients write it in v: its avatarUpdatedAt or updatedAt, the stored file's mtime in Unix milliseconds.
func AvatarVersion(updatedAt time.Time) string {
	return strconv.FormatInt(updatedAt.UnixMilli(), 10)
}

// CacheControl is the Cache-Control for a response to a request whose v was
// requested, when the picture's version is now current. An empty current
// means the response has no version a client could name.
func CacheControl(requested, current string) string {
	if requested != "" && requested == current {
		return Immutable
	}
	return Revalidate
}

// Rotation reads the saved rotation of the photo at params.RelPath on the
// device params.Serial, in quarter turns; a photo never rotated is 0.
func Rotation(params RotationParams) (

	// RotationParams names the photo [Rotation] reads.

	// RotationResult is the photo's saved rotation.

	// Quarters is the clockwise rotation in quarter turns, 0 to 3.
	int64, error) {
	quarters, err := params.Queries.GetPhotoRotation(params.Ctx, db.GetPhotoRotationParams{
		DeviceSerial: params.Serial,
		RelPath:      params.RelPath,
	})
	if errors.Is(err, sql.ErrNoRows) {
		return 0, nil
	}
	if err != nil {
		return 0, fmt.Errorf("get photo rotation: %w", err)
	}
	return quarters, nil
}

type RotationParams struct {
	Ctx     context.Context
	Queries db.Querier
	Serial  string
	RelPath string
}

// cacheVersion is bumped whenever the thumbnail generation algorithm
// changes, so that stale cached thumbnails are automatically regenerated.
// v3: HEIC/HEIF thumbnails were rotated twice, once by libheif and once from
// the EXIF tag (#1798). The already-sideways entries are only rewritten when
// the key moves, because a cache entry newer than its source is a hit.
const cacheVersion = "v3"

// CacheDir returns the path to the thumbnail cache directory, creating it if
// it doesn't exist.
func CacheDir() (string, error) {
	dir := filepath.Join(storageutil.GetStateDir(), storageutil.CacheDirName, "thumbnails")
	if err := os.MkdirAll(dir, 0755); err != nil {
		return "", fmt.Errorf("failed to create thumbnail cache directory: %w", err)
	}
	return dir, nil
}

// CacheKey computes a SHA-256 hex digest of the given serial, file path,
// rotation, and size so that each combination produces a distinct cache entry.
// srcModTime and srcSize name the version of the file the entry is made from,
// so other bytes at the same path never find it, even when they are older than
// the entry, as a file moved there or a backup that keeps the date a photo was
// taken is (#3413). Zero names no version.
func CacheKey(serial, filePath string, rotationQuarters int64, size Size, srcModTime time.Time, srcSize int64) string {
	var modTime int64
	if !srcModTime.IsZero() {
		modTime = srcModTime.UnixNano()
	}
	h := sha256.Sum256([]byte(fmt.Sprintf("%s:%s/%s:r%d:s%s:m%d:b%d", cacheVersion, serial, filePath, rotationQuarters, size, modTime, srcSize)))
	return fmt.Sprintf("%x", h)
}

// Prepare resolves a thumbnail request to its cache entry: the user's
// server-side rotation, the target dimensions, and whether the entry on disk
// is still newer than the source. Rotation and size are part of the key, so
// each combination gets its own entry.
//
// The preview tier is the exception: it is the file as its EXIF orientation
// shows it, without the user's rotation, so it stands in for the original
// bytes in the viewer, which turns either by that rotation itself (#4220).
func Prepare(params PrepareParams) (PrepareResult, error) {
	var rotationQuarters int64
	if params.Size != SizePreview {
		rq, err := params.Queries.GetPhotoRotation(
			context.Background(),
			db.GetPhotoRotationParams{DeviceSerial: params.Serial, RelPath: params.RelPath},
		)
		switch {
		case err == nil:
			rotationQuarters = rq
		case !errors.Is(err, sql.ErrNoRows):
			return PrepareResult{}, fmt.Errorf("get photo rotation: %w", err)
		}
	}

	dir, err := CacheDir()
	if err != nil {
		return PrepareResult{}, err
	}
	filePath := params.FilePath
	rawVersion := params.RawDevelopVersion
	if rawVersion == "" && params.FS != nil && IsRawFile(params.RelPath) {
		ctx := params.Ctx
		if ctx == nil {
			ctx = context.Background()
		}
		recipe, recErr := SavedRawDevelop(ctx, params.FS, params.RelPath)
		if recErr != nil {
			return PrepareResult{}, recErr
		}
		if recipe != nil {
			rawVersion = recipe.Version()
		}
	}
	if rawVersion != "" {
		filePath += "#raw:" + rawVersion
	}
	cachedPath := filepath.Join(dir, CacheKey(params.Serial, filePath, rotationQuarters, params.Size, params.SrcModTime, params.SrcSize))
	width, height := Dimensions(params.Size)

	result := PrepareResult{
		CachedPath:       cachedPath,
		RotationQuarters: rotationQuarters,
		Width:            width,
		Height:           height,
	}
	if cachedInfo, cacheErr := os.Stat(cachedPath); cacheErr == nil {
		result.CachedModTime = cachedInfo.ModTime()
		if rawVersion != "" {
			result.Hit = !cachedInfo.ModTime().Before(params.SrcModTime)
		} else {
			result.Hit = cachedInfo.ModTime().After(params.SrcModTime)
		}
	}
	return result, nil
}

// statCached is the modification time of the cache entry at cachedPath, and
// whether there is one.
func statCached(cachedPath string) (time.Time, bool) {
	info, err := os.Stat(cachedPath)
	if err != nil {
		return time.Time{}, false
	}
	return info.ModTime(), true
}

// OpenCached opens a committed cache entry for the caller to stream. It hands
// back the *os.File rather than the bytes so the response can be served with
// http.ServeContent, which brings Content-Length and range support along and
// keeps the entry off the heap (#1723). The caller owns the file.
func OpenCached(cachedPath string) (*os.File, error) {
	f, err := os.Open(cachedPath)
	if err != nil {
		return nil, fmt.Errorf("failed to read cached thumbnail: %w", err)
	}
	return f, nil
}

// writeCache encodes img and commits it to cachedPath through a temporary
// file, so a reader never sees a half-written thumbnail. It returns the
// committed entry's modification time, which the ETag is derived from.
// quality is the JPEG quality, unused for a PNG.
func writeCache(cachedPath string, img image.Image, encodePNG bool, quality int) (time.Time, error) {
	// A unique temporary file per writer: concurrent first requests for one
	// thumbnail each commit it, and a shared path made all but one fail.
	// Using WriteTempPrefix ensures crash leftovers inside shared hidden dirs
	// (such as .quark-avatars) are reaped automatically (#2968).
	f, err := os.CreateTemp(filepath.Dir(cachedPath), storageutil.WriteTempPrefix+filepath.Base(cachedPath)+".*")
	if err != nil {
		return time.Time{}, fmt.Errorf("failed to create cache file: %w", err)
	}
	tmpPath := f.Name()

	if encodePNG {
		err = png.Encode(f, img)
	} else {
		err = jpeg.Encode(f, img, &jpeg.Options{Quality: quality})
	}
	if err == nil {
		err = f.Sync()
	}
	closeErr := f.Close()
	if err == nil {
		err = closeErr
	}
	if err != nil {
		os.Remove(tmpPath)
		return time.Time{}, fmt.Errorf("failed to encode thumbnail to cache: %w", err)
	}

	if err := os.Rename(tmpPath, cachedPath); err != nil {
		os.Remove(tmpPath)
		return time.Time{}, fmt.Errorf("failed to commit cache file: %w", err)
	}
	_ = storageutil.SyncDir(filepath.Dir(cachedPath))

	info, err := os.Stat(cachedPath)
	if err != nil {
		return time.Time{}, err
	}
	return info.ModTime(), nil
}

// cacheEncoding is how a thumbnail of target height whose source has the
// extension ext is encoded: a PNG stays a PNG in the square tiers, and the
// preview tier, whose height is 0, is a smaller JPEG.
func cacheEncoding(ext string, height uint) (encodePNG bool, quality int) {
	if height == 0 {
		return false, thumbPreviewQuality
	}
	return ext == ".png", gridQuality
}

// sizeClient keys the thumbnail a client uploaded. It is the source the
// served tiers are resized from, not a tier itself.
const sizeClient Size = "client"

// sizeClientPreview keys the screen-sized rendition a client uploaded for a
// file the device could not decode (#4470). It is served as the file's
// [SizePreview] as it is, never resized.
const sizeClientPreview Size = "client-preview"

// sizeClientPeaks keys the waveform peaks a client measured for an audio
// file (#4929), served as its [SizePeaks] as they are.
const sizeClientPeaks Size = "client-peaks"

// MaxClientPeaks is the most peaks a client may upload for one file, one
// byte each: more than a phone or a desktop player has pixels to draw.
const MaxClientPeaks = 1024

// maxClientThumbnailEdge is the longest side an uploaded thumbnail may have:
// generous against the 400 clients send, tight enough to refuse a full-size
// photo passed off as a thumbnail.
const maxClientThumbnailEdge = 1024

// NeedsClientRender reports whether a file is one a client may have to render
// a thumbnail for: video, whose H.264 and HEVC frames the device does not
// decode, a 3D model, which the device does not draw, a PDF, whose pages it
// does not render (#4888), and a HEIC, which the device decodes itself
// (#4202) unless it is damaged or too large. The device answers a missing
// thumbnail for these with clientRender set, so a client knows to render one
// and PUT it.
func NeedsClientRender(name string) bool {
	return IsHEICFile(name) || IsModel(name) || IsPDF(name) || storageutil.DetermineFileTypeFromPath(name) == storageutil.FileTypeVideo
}

// IsModel reports whether a file is a 3D model a client renders a thumbnail
// for (#3227): STL, OBJ or PLY, the formats a model viewer reads from the
// file alone.
func IsModel(name string) bool {
	switch strings.ToLower(filepath.Ext(name)) {
	case ".stl", ".obj", ".ply":
		return true
	}
	return false
}

// TakesClientThumbnail reports whether a client may attach a thumbnail to a
// file: a photo, a video, a 3D model, or a PDF, whose thumbnail is its first
// page (#4888).
func TakesClientThumbnail(name string) bool {
	fileType := storageutil.DetermineFileTypeFromPath(name)
	return fileType == storageutil.FileTypeImage || fileType == storageutil.FileTypeVideo || IsModel(name) || IsPDF(name)
}

// TakesClientPreview reports whether a client may attach a screen-sized
// rendition to a file (#4470): a HEIC or a video, whose preview the device
// cannot always make itself. A photo it can decode has its preview made from the
// file, and a 3D model or a PDF has no preview.
func TakesClientPreview(name string) bool {
	return NeedsClientRender(name) && !IsModel(name) && !IsPDF(name)
}

// ClientRenderReason says why the device could not render a video's
// thumbnail, given the error [Generate] returned, so a client that cannot
// render it either can tell the user (#3559): [ClientRenderUnsupported] for a
// codec the device has no decoder for, a file that may well play elsewhere,
// and [ClientRenderUnreadable] for one that does not parse as a video. Any
// other failure, and every one for a photo, is "" because it says neither.
func ClientRenderReason(err error) string {
	switch {
	case errors.Is(err, videos.ErrNoDecoder):
		return ClientRenderUnsupported
	case errors.Is(err, sprocket.ErrCorrupt),
		errors.Is(err, sprocket.ErrUnsupportedContainer),
		errors.Is(err, sprocket.ErrNoVideo):
		return ClientRenderUnreadable
	}
	return ""
}

// ClientThumbnailsDir returns the shared directory that holds client-rendered
// thumbnails and previews (for HEIC, video, 3D models, PDFs) inside the shared
// files root, creating it if missing (#2968). Unlike server-generated size
// tiers in [CacheDir], the server cannot regenerate these, so they belong on
// the shared mount.
func ClientThumbnailsDir() (string, error) {
	dir := clientThumbnailsDirPath()
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return "", fmt.Errorf("failed to create client thumbnails directory: %w", err)
	}
	return dir, nil
}

func clientThumbnailsDirPath() string {
	return filepath.Join(storageutil.ConstructFilesDir(storageutil.GetDataDir()), storageutil.ClientThumbnailsDirName)
}

func clientImageKey(serial, relPath string, size Size, srcModTime time.Time, srcSize int64) string {
	canonical := strings.TrimPrefix(path.Clean("/"+filepath.ToSlash(relPath)), "/")
	return CacheKey(serial, canonical, 0, size, srcModTime, srcSize)
}

// clientImagePath is where the picture or peaks a client uploaded for a file is
// stored on the shared files mount, size naming which one: [sizeClient],
// [sizeClientPreview] or [sizeClientPeaks]. The path is spelled the way the
// photo tables key it, so the upload and every request find the same entry
// whatever slashes they carry. srcModTime and srcSize are the file's, so a
// cached entry is only ever found for the bytes it was made from (#3413).
func clientImagePath(serial, relPath string, size Size, srcModTime time.Time, srcSize int64) (string, error) {
	dir, err := ClientThumbnailsDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(dir, clientImageKey(serial, relPath, size, srcModTime, srcSize)), nil
}

// legacyClientImagePath is the pre-#2968 path inside the local thumbnail cache.
func legacyClientImagePath(serial, relPath string, size Size, srcModTime time.Time, srcSize int64) string {
	return filepath.Join(storageutil.GetDataDir(), "cache", "thumbnails", clientImageKey(serial, relPath, size, srcModTime, srcSize))
}

// findClientImage locates a client-uploaded thumbnail or preview, checking the
// shared client thumbnails directory first and transparently falling back to
// the legacy local cache directory (#2968).
func findClientImage(serial, relPath string, size Size, srcModTime time.Time, srcSize int64) (string, fs.FileInfo, bool, error) {
	key := clientImageKey(serial, relPath, size, srcModTime, srcSize)
	candidates := []string{
		filepath.Join(clientThumbnailsDirPath(), key),
		filepath.Join(storageutil.GetDataDir(), "cache", "thumbnails", key),
	}
	for _, p := range candidates {
		info, err := os.Stat(p)
		if err == nil {
			return p, info, true, nil
		}
		if !errors.Is(err, os.ErrNotExist) {
			return "", nil, false, err
		}
	}
	return "", nil, false, nil
}

// clientImageLimits bound a picture a client uploads.
type clientImageLimits struct {
	// what names the picture in an error: "thumbnail" or "preview".
	what string
	// maxBytes and maxEdge bound its size on disk and its longer side.
	maxBytes int64
	maxEdge  int
	// allowPNG takes a PNG as well as a JPEG.
	allowPNG bool
}

// storeClientImage streams reader into a temporary file beside target,
// checks it against limits, hands its path to check when that is not nil,
// flushes to disk, and commits it to target, replacing any picture stored before.
// Nothing is held in memory but the image header.
func storeClientImage(target string, reader io.Reader, limits clientImageLimits, check func(tmpPath string) error) error {
	return storeClientFile(target, reader, limits.what, limits.maxBytes, func(tmp *os.File, _ int64) error {
		cfg, format, err := image.DecodeConfig(tmp)
		if err != nil || (format != "jpeg" && (format != "png" || !limits.allowPNG)) {
			if limits.allowPNG {
				return fmt.Errorf("%w: %s is not a JPEG or PNG", ErrInvalidThumbnail, limits.what)
			}
			return fmt.Errorf("%w: %s is not a JPEG", ErrInvalidThumbnail, limits.what)
		}
		if cfg.Width <= 0 || cfg.Height <= 0 || cfg.Width > limits.maxEdge || cfg.Height > limits.maxEdge {
			return fmt.Errorf("%w: %s %dx%d is over %d on a side",
				ErrInvalidThumbnail, limits.what, cfg.Width, cfg.Height, limits.maxEdge)
		}
		if check != nil {
			return check(tmp.Name())
		}
		return nil
	})
}

// storeClientFile streams reader into a temporary file beside target,
// refusing more than maxBytes, hands the file, rewound, and its length to
// check, flushes to disk, and commits it to target, replacing whatever was
// stored before. what names it in an error.
func storeClientFile(target string, reader io.Reader, what string, maxBytes int64, check func(tmp *os.File, n int64) error) error {
	tmp, err := os.CreateTemp(filepath.Dir(target), storageutil.WriteTempPrefix+filepath.Base(target)+".*")
	if err != nil {
		return fmt.Errorf("create %s temp file: %w", what, err)
	}
	tmpPath := tmp.Name()
	committed := false
	defer func() {
		tmp.Close()
		if !committed {
			os.Remove(tmpPath)
		}
	}()

	n, err := io.Copy(tmp, io.LimitReader(reader, maxBytes+1))
	if err != nil {
		return fmt.Errorf("write %s: %w", what, err)
	}
	if n > maxBytes {
		return fmt.Errorf("%w: %s larger than %d bytes", ErrInvalidThumbnail, what, maxBytes)
	}
	if _, err := tmp.Seek(0, io.SeekStart); err != nil {
		return fmt.Errorf("rewind %s: %w", what, err)
	}
	if err := check(tmp, n); err != nil {
		return err
	}

	if err := tmp.Sync(); err != nil {
		return fmt.Errorf("sync %s: %w", what, err)
	}
	if err := tmp.Close(); err != nil {
		return fmt.Errorf("close %s: %w", what, err)
	}
	if err := os.Rename(tmpPath, target); err != nil {
		return fmt.Errorf("commit %s: %w", what, err)
	}
	_ = storageutil.SyncDir(filepath.Dir(target))
	committed = true
	return nil
}

// StoreClientPreview validates a screen-sized rendition a client made of a
// HEIC or a video (#4470), a JPEG whose long edge is at most
// [PreviewLongEdge], and stores it in the shared client thumbnails directory,
// replacing any earlier one. It is streamed to disk, never held in memory.
func StoreClientPreview(params StoreClientPreviewParams) (string, error) {
	if !TakesClientPreview(params.RelPath) {
		return "", ErrNoClientPreview
	}
	target, err := clientImagePath(params.Serial, params.RelPath, sizeClientPreview, params.SourceModTime, params.SourceSize)
	if err != nil {
		return "", err
	}
	limits := clientImageLimits{what: "preview", maxBytes: MaxClientPreviewBytes, maxEdge: PreviewLongEdge}
	if err := storeClientImage(target, params.Reader, limits, nil); err != nil {
		return "", err
	}
	_ = os.Remove(legacyClientImagePath(params.Serial, params.RelPath, sizeClientPreview, params.SourceModTime, params.SourceSize))
	return target, nil
}

// FromClientPreview finds the rendition a client uploaded for a file to be
// served as its preview. Found is false when there is none, or when the file
// is newer than it and it shows content the file no longer has.
func FromClientPreview(params FromClientPreviewParams) (FromClientThumbnailResult, error) {
	return fromClientFile(params, sizeClientPreview)
}

// fromClientFile finds what a client uploaded for a file, size naming which
// one: [sizeClientPreview] or [sizeClientPeaks]. Found is false when there is
// none, or when it is older than the file.
func fromClientFile(params FromClientPreviewParams, size Size) (FromClientThumbnailResult, error) {
	source, info, found, err := findClientImage(params.Serial, params.RelPath, size, params.SourceModTime, params.SourceSize)
	if err != nil {
		return FromClientThumbnailResult{}, fmt.Errorf("stat client %s: %w", size, err)
	}
	if !found || info.ModTime().Before(params.SourceModTime) {
		return FromClientThumbnailResult{}, nil
	}
	return FromClientThumbnailResult{Found: true, CachedPath: source, CachedModTime: info.ModTime()}, nil
}

// TakesClientPeaks reports whether a client may attach waveform peaks to a
// file (#4929): any audio file the music library knows. The device decodes
// no audio (#2378), so a waveform is only ever one a client measured.
func TakesClientPeaks(name string) bool {
	return music.IsAudioPath(name)
}

// StoreClientPeaks validates the waveform peaks a client measured for an
// audio file (#4929), between 1 and [MaxClientPeaks] bytes, one per stretch
// of the recording, each the loudest sample in it from 0 (silence) to 255
// (full scale), and caches them, replacing any stored before. They are
// streamed to disk, never held in memory.
func StoreClientPeaks(params StoreClientPreviewParams) (string, error) {
	if !TakesClientPeaks(params.RelPath) {
		return "", ErrNoClientPeaks
	}
	target, err := clientImagePath(params.Serial, params.RelPath, sizeClientPeaks, params.SourceModTime, params.SourceSize)
	if err != nil {
		return "", err
	}
	err = storeClientFile(target, params.Reader, "peaks", MaxClientPeaks, func(_ *os.File, n int64) error {
		if n == 0 {
			return fmt.Errorf("%w: peaks are empty", ErrInvalidThumbnail)
		}
		return nil
	})
	if err != nil {
		return "", err
	}
	_ = os.Remove(legacyClientImagePath(params.Serial, params.RelPath, sizeClientPeaks, params.SourceModTime, params.SourceSize))
	return target, nil
}

// FromClientPeaks finds the waveform peaks a client uploaded for an audio
// file. Found is false when there are none, or when the file is newer than
// they are.
func FromClientPeaks(params FromClientPreviewParams) (FromClientThumbnailResult, error) {
	return fromClientFile(params, sizeClientPeaks)
}

// StoreClientThumbnail validates a thumbnail a client rendered, a JPEG or a
// PNG, and caches it as the source of the file's size tiers, replacing any
// earlier one. A photo's thumbnail is hashed for near-duplicate detection on
// the way in.
func StoreClientThumbnail(params StoreClientThumbnailParams) (

	// Hashed whole, not cropped to a tier, the way the device hashes a
	// photo it decodes itself.

	// FromClientThumbnail serves a size tier resized from the thumbnail a client
	// uploaded for the file. The tier is cached under its usual key and counts as
	// stale once the file or its client thumbnail is newer than it. Resizing a
	// 400px JPEG is cheap, so this does not wait on the IO semaphore generation
	// does.

	// A thumbnail older than its file shows content the file no longer has.

	// StoreClientThumbnails attaches the "thumbnail" part of a multipart body to
	// a photo, video or 3D model the caller may write.

	// The photo is read for its content hash.

	// decodeClientThumbnail decodes a client thumbnail and crops it to a tier.

	// PrepareCover resolves a track's cover thumbnail to its cache entry. The
	// entry is keyed by the picture's hash and the size, not the track's path, so
	// every track of an album shares one entry per size, and since the key is the
	// content, an entry that exists is a hit. A track the library has no row for,
	// or whose row names no cover, is [ErrNoCover].

	// GenerateCover renders a track's cover from the source [PrepareCover]
	// found: the picture embedded in the track, re-read through audiotagutil's
	// bounded tag reader, or the image beside it in its folder, streamed through
	// the namespace. The picture must still hash to the key the library recorded,
	// since other tracks share the entry; one that does not is [ErrNoCover] until
	// the library rereads the track. A picture that will not decode is
	// [ErrUnsupportedSource].

	// openCover opens the cover params.CoverSource names, checked against
	// params.CoverKey, with the extension that names its format and a func that
	// releases it.

	// openEmbeddedCover reads the picture embedded in the track. It is at most
	// audiotagutil.MaxTagBytes, a bound the tag reader holds it to, so it is
	// held whole.

	// openFolderCover opens the folder image at coverPath, hashes it as it
	// streams by, and rewinds it for decoding. One larger than
	// audiotagutil.MaxTagBytes was passed over by the scan, so it is no cover.

	// coverCacheKey is the cache entry of a cover at a size: the picture's hash,
	// not any one track's path.

	// Generate renders the thumbnail of a file in a namespace and commits it to
	// the cache. It is the one generation path for a library file: an image is
	// decoded from the namespace through [GenerateFromReader], which stores its
	// hashes; a camera RAW gets its thumbnail from the JPEG preview it carries, read
	// from the namespace, and hashed there too; a video's representative keyframe is decoded
	// in-process from its host path, capped to the tier's longer side, and then
	// cropped the same way a photo is.

	// Apply server-side rotation so the cached thumbnail matches the
	// orientation the user has set.

	// GenerateFromReader renders the thumbnail for an already-open source stream
	// and commits it to the cache. A source it cannot decode comes back as
	// [ErrUnsupportedSource].

	// BufferSource holds a source that cannot seek, such as an archive entry, in
	// memory so [GenerateFromReader] can take it. It reads at most
	// [MaxBufferedSourceBytes]; a larger source is [ErrUnsupportedSource] rather
	// than a truncated image.

	// storeHashes records a photo's hashes for duplicate detection. A failure is
	// logged rather than returned: it must not cost the caller its thumbnail.

	// videoThumbnail produces the cropped thumbnail image of a video from its
	// keyframe, which the decoder reads by host path.

	// videoFrame decodes a representative frame of a video: the keyframe nearest
	// 2s in, or nearest a tenth of the way through a video too short for that to
	// land inside it. width and height are the thumbnail tier; the frame's longer
	// side is capped to the larger of the two before it is cropped. A codec the
	// device has no decoder for comes back as [videoutil.ErrNoDecoder].

	// SemaphoreClass is the kind of work generating the thumbnail for the file at
	// path is, so the caller holds that class's semaphore: a keyframe decode for
	// a video, a RAW preview decode (or conversion) for a camera RAW, and an image decode for
	// everything else.

	// Size represents the supported thumbnail size tiers.

	// 96×96  – grid icons / file browser
	// 240×240 – card previews
	// 400×400 – detail view (legacy default)
	// SizePreview is the whole photo, uncropped, its long edge scaled down
	// to [PreviewLongEdge]: what the viewer shows full screen before, and
	// usually instead of, the original (#4220). It is always a JPEG.

	// PreviewLongEdge is the long edge of a [SizePreview] thumbnail, in pixels:
	// sharp on a phone or laptop screen, a few hundred KB as a JPEG.

	// The JPEG qualities the cache encodes at: the square tiers, and the preview,
	// which is large enough that a little less quality saves a lot of bytes.

	// The reasons [ClientRenderReason] gives.

	// ClientRenderUnsupported is a video whose codec the device cannot decode.

	// ClientRenderUnreadable is a video file that does not parse as one.

	// ErrInvalidThumbnail reports an uploaded thumbnail that is not a JPEG or PNG, is
	// larger than [MaxClientThumbnailBytes], or is bigger on a side than a
	// thumbnail needs to be.

	// ErrNotMedia reports a thumbnail a client sent for a file that is not a
	// photo, a video or a 3D model. A track's cover comes from the track, never a
	// client.

	// ErrNoCover reports a track with no cover art: no library row, a row that
	// names no cover, or a picture that no longer matches the row.

	// ErrNoThumbnail reports a thumbnail upload with no "thumbnail" part in it.

	// ErrSourceNotFound reports a thumbnail sent for a file that is not there.

	// MaxClientThumbnailBytes is the largest thumbnail a client may upload. One
	// with a 400px long edge is a few tens of KB.

	// ErrUnsupportedSource reports a source the thumbnail pipeline cannot decode —
	// an unknown format, a truncated file.

	// MaxBufferedSourceBytes caps a source that cannot seek, such as an archive
	// entry. Decoding reads EXIF back out of the stream, so [BufferSource] holds
	// such a source in memory whole.
	// ponytail: a larger entry gets no thumbnail; spool it to a temp file if big
	// scans inside archives need one.

	// PrepareParams describes a thumbnail request far enough to locate its cache
	// entry: which file, at which size, and how stale the entry may be.

	// Queries reads the user's server-side rotation for the photo.

	// Serial is the device serial the file belongs to, empty for local files.

	// RelPath is the path used for database lookups (no leading slash).

	// FilePath is the raw request path, used for the cache key.

	// Size is the requested size tier.

	// SrcModTime is the source file's modification time; a cache entry older
	// than it is stale.

	// PrepareResult is everything needed to either serve the cache entry or
	// regenerate it.

	// PrepareCoverParams names a track's cover thumbnail.

	// Queries reads the track's row in the music library.

	// Serial and RelPath name the track.

	// Size is the requested size tier.

	// PrepareCoverResult is the cover's cache entry and where its picture comes
	// from.

	// CoverSource is "embedded" or "folder:<name>", as the library stored it.

	// CoverKey is the hex sha256 of the picture.

	// GenerateCoverParams renders a track's cover into its cache entry.

	// Ctx bounds the namespace reads.

	// FS is the namespace of the device the track is on.

	// RelPath is the track's path in FS.

	// CoverSource and CoverKey are from [PrepareCoverResult].

	// Width and Height are the target dimensions.

	// CachedPath is where the encoded thumbnail is committed.

	// GenerateParams renders the thumbnail of a file in a namespace. An image is
	// decoded from the namespace; a camera RAW is decoded from the JPEG preview it
	// carries, read from the namespace, and a video has a representative keyframe decoded from its host
	// path, which fails with videoutil.ErrNoDecoder for any codec but AV1 and VP8.

	// Ctx bounds the namespace reads and the video probe.

	// Queries stores a photo's hashes for duplicate detection. Nil skips them.

	// FS is the namespace of the device the file is on.

	// Serial and RelPath name the file: RelPath is its path in FS, and both
	// key the photo's hashes.

	// Ext is the lowercase source extension, which picks the cache encoding.

	// IsVideo selects the keyframe decode.

	// Width and Height are the target dimensions.

	// RotationQuarters applies the user's server-side rotation.

	// CachedPath is where the encoded thumbnail is committed.

	// GenerateFromReaderParams renders a thumbnail from an already-open stream: a
	// library image [Generate] opened, an archive entry, an avatar. Video and RAW
	// sources are not supported here.

	// Queries stores the photo's hashes for duplicate detection. Nil skips
	// them, as an archive entry does: it is not a library photo.

	// Serial and RelPath identify the photo the hashes belong to.

	// Reader is the source image. Decoding reads EXIF back out of it, so it
	// seeks: a vfs.File does, and [BufferSource] makes a bounded stream that.

	// Ext is the lowercase source extension, used for format detection.

	// Width and Height are the target dimensions.

	// RotationQuarters applies the user's server-side rotation.

	// CachedPath is where the encoded thumbnail is committed.

	// GenerateResult reports the committed cache entry.

	// StoreClientThumbnailParams is a thumbnail a client rendered for a file: a
	// JPEG, long edge 400, rotation applied.

	// Queries stores a photo's hashes for duplicate detection. Nil skips them.

	// Serial and RelPath name the file, as a request spells them.

	// Source is the file the thumbnail is of, already open, streamed for its
	// content hash. Nil stores only the perceptual hash.

	// Reader is the JPEG or PNG, read to EOF or one byte past the size limit.

	// SkipHash skips the perceptual hash, which only photos are compared by:
	// set for a video or a 3D model.

	// StoreClientThumbnailResult reports the stored thumbnail.

	string, error) {
	target, err := clientImagePath(params.Serial, params.RelPath, sizeClient, params.SourceModTime, params.SourceSize)
	if err != nil {
		return "", err
	}
	limits := clientImageLimits{what: "thumbnail", maxBytes: MaxClientThumbnailBytes, maxEdge: maxClientThumbnailEdge, allowPNG: true}
	var hash func(string) error
	if !params.SkipHash && params.Queries != nil {
		hash = func(tmpPath string) error {
			// Hashed whole, not cropped to a tier, the way the device hashes
			// a photo it decodes itself.
			dhash, err := DHashFile(tmpPath)
			if err != nil {
				return fmt.Errorf("%w: %w", ErrInvalidThumbnail, err)
			}
			_, err = StorePhotoHashes(StorePhotoHashesParams{
				Ctx: context.Background(), Queries: params.Queries,
				Serial: params.Serial, RelPath: params.RelPath, DHash: dhash, Source: params.Source,
			})
			return err
		}
	}
	if err := storeClientImage(target, params.Reader, limits, hash); err != nil {
		return "", err
	}
	_ = os.Remove(legacyClientImagePath(params.Serial, params.RelPath, sizeClient, params.SourceModTime, params.SourceSize))
	return target, nil
}

func FromClientThumbnail(params FromClientThumbnailParams) (FromClientThumbnailResult, error) {
	source, info, found, err := findClientImage(params.Serial, params.RelPath, sizeClient, params.SourceModTime, params.SourceSize)
	if err != nil {
		return FromClientThumbnailResult{}, fmt.Errorf("stat client thumbnail: %w", err)
	}
	if !found || info.ModTime().Before(params.SourceModTime) {
		return FromClientThumbnailResult{}, nil
	}

	prepared, err := Prepare(PrepareParams{
		Queries:    params.Queries,
		Serial:     params.Serial,
		RelPath:    params.RelPath,
		FilePath:   params.FilePath,
		Size:       params.Size,
		SrcModTime: params.SourceModTime,
		SrcSize:    params.SourceSize,
	})
	if err != nil {
		return FromClientThumbnailResult{}, err
	}
	// The tier is keyed by the file's version, as a generated one is, and is
	// stale once the client sends a newer thumbnail for that version.
	if prepared.Hit && prepared.CachedModTime.After(info.ModTime()) {
		return FromClientThumbnailResult{Found: true, CachedPath: prepared.CachedPath, CachedModTime: prepared.CachedModTime}, nil
	}

	thumb, err := decodeClientThumbnail(source, prepared.Width, prepared.Height)
	if err != nil {
		return FromClientThumbnailResult{}, err
	}
	if prepared.RotationQuarters != 0 {
		thumb = ApplyRotation(thumb, prepared.RotationQuarters)
	}
	_, quality := cacheEncoding("", prepared.Height)
	modTime, err := writeCache(prepared.CachedPath, thumb, false, quality)
	if err != nil {
		return FromClientThumbnailResult{}, err
	}
	return FromClientThumbnailResult{Found: true, CachedPath: prepared.CachedPath, CachedModTime: modTime}, nil
}

func StoreClientThumbnails(params StoreClientThumbnailsParams) error {
	if !TakesClientThumbnail(params.RelPath) && !TakesClientPeaks(params.RelPath) {
		return ErrNotMedia
	}
	ctx := context.Background()
	fsys, err := vfs.FilesFS(params.Registry, params.Serial)
	if err != nil {
		return fmt.Errorf("%w: %w", ErrSourceNotFound, err)
	}
	info, err := fsys.Stat(ctx, params.RelPath)
	if err != nil || info.IsDir {
		return ErrSourceNotFound
	}
	documentMedia := IsDocumentMedia(ctx, fsys, params.RelPath)

	source, err := fsys.Open(ctx, params.RelPath)
	if err != nil {
		return fmt.Errorf("open photo to hash it: %w", err)
	}
	defer source.Close()

	// Either part may come alone, and at least one must; each is streamed
	// to disk as it is read (#4470).
	stored := false
	for {
		part, err := params.Reader.NextPart()
		if errors.Is(err, io.EOF) {
			if !stored {
				return ErrNoThumbnail
			}
			return nil
		}
		if err != nil {
			return fmt.Errorf("%w: %w", ErrInvalidThumbnail, err)
		}
		switch part.FormName() {
		case "thumbnail":
			if !TakesClientThumbnail(params.RelPath) {
				part.Close()
				return ErrNotMedia
			}
			_, err = StoreClientThumbnail(StoreClientThumbnailParams{
				Queries:       params.Queries,
				Serial:        params.Serial,
				RelPath:       params.RelPath,
				SourceModTime: info.ModTime,
				SourceSize:    info.Size,
				Source:        source,
				Reader:        part,
				SkipHash:      documentMedia || storageutil.DetermineFileTypeFromPath(params.RelPath) != storageutil.FileTypeImage,
			})
		case "preview":
			_, err = StoreClientPreview(StoreClientPreviewParams{
				Serial:        params.Serial,
				RelPath:       params.RelPath,
				SourceModTime: info.ModTime,
				SourceSize:    info.Size,
				Reader:        part,
			})
		case "peaks":
			_, err = StoreClientPeaks(StoreClientPreviewParams{
				Serial:        params.Serial,
				RelPath:       params.RelPath,
				SourceModTime: info.ModTime,
				SourceSize:    info.Size,
				Reader:        part,
			})
		default:
			part.Close()
			continue
		}
		part.Close()
		if err != nil {
			return err
		}
		stored = true
	}
}

func decodeClientThumbnail(file string, width, height uint) (image.Image, error) {
	f, err := os.Open(file)
	if err != nil {
		return nil, fmt.Errorf("open client thumbnail: %w", err)
	}
	defer f.Close()
	result, err := GenerateThumbnailFromReader(f, ".jpg", width, height)
	if err != nil {
		return nil, fmt.Errorf("resize client thumbnail: %w", err)
	}
	return result.Thumbnail, nil
}

func PrepareCover(params PrepareCoverParams) (PrepareCoverResult, error) {
	row, err := params.Queries.GetMusicTrack(params.Ctx, db.GetMusicTrackParams{
		Serial: params.Serial, RelPath: params.RelPath,
	})
	if errors.Is(err, sql.ErrNoRows) || (err == nil && (row.CoverSource == "" || row.CoverKey == "")) {
		return PrepareCoverResult{}, ErrNoCover
	}
	if err != nil {
		return PrepareCoverResult{}, fmt.Errorf("get music track: %w", err)
	}

	dir, err := CacheDir()
	if err != nil {
		return PrepareCoverResult{}, err
	}
	width, height := Dimensions(params.Size)
	result := PrepareCoverResult{
		CachedPath:  filepath.Join(dir, coverCacheKey(row.CoverKey, params.Size)),
		CoverSource: row.CoverSource,
		CoverKey:    row.CoverKey,
		Width:       width,
		Height:      height,
	}
	if cachedInfo, cacheErr := os.Stat(result.CachedPath); cacheErr == nil {
		result.CachedModTime = cachedInfo.ModTime()
		result.Hit = true
	}
	return result, nil
}

func GenerateCover(params GenerateCoverParams) (GenerateResult, error) {
	source, ext, closeSource, err := openCover(params)
	if err != nil {
		return GenerateResult{}, err
	}
	defer closeSource()
	result, err := GenerateThumbnailFromReader(source, ext, params.Width, params.Height)
	if err != nil {
		return GenerateResult{}, fmt.Errorf("%w: %w", ErrUnsupportedSource, err)
	}
	_, quality := cacheEncoding("", params.Height)
	modTime, err := writeCache(params.CachedPath, result.Thumbnail, false, quality)
	if err != nil {
		return GenerateResult{}, err
	}
	return GenerateResult{CachedModTime: modTime}, nil
}

func openCover(params GenerateCoverParams) (io.ReadSeeker, string, func(), error) {
	switch {
	case params.CoverSource == "embedded":
		return openEmbeddedCover(params)
	case strings.HasPrefix(params.CoverSource, "folder:"):
		name := strings.TrimPrefix(params.CoverSource, "folder:")
		if name == "" || strings.ContainsAny(name, `/\`) {
			return nil, "", nil, ErrNoCover
		}
		return openFolderCover(params, path.Join(path.Dir(params.RelPath), name))
	}
	return nil, "", nil, ErrNoCover
}

func openEmbeddedCover(params GenerateCoverParams) (io.ReadSeeker, string, func(), error) {
	info, err := params.FS.Stat(params.Ctx, params.RelPath)
	if errors.Is(err, vfs.ErrNotFound) {
		return nil, "", nil, ErrNoCover
	}
	if err != nil {
		return nil, "", nil, err
	}
	f, err := params.FS.Open(params.Ctx, params.RelPath)
	if err != nil {
		return nil, "", nil, fmt.Errorf("open %s: %w", params.RelPath, err)
	}
	defer f.Close()
	picture, err := music.ReadPicture(music.ReadPictureParams{File: f, Size: info.Size})
	if errors.Is(err, music.ErrNoPicture) {
		return nil, "", nil, ErrNoCover
	}
	if err != nil {
		return nil, "", nil, fmt.Errorf("%w: %w", ErrUnsupportedSource, err)
	}
	sum := sha256.Sum256(picture.Data)
	if hex.EncodeToString(sum[:]) != params.CoverKey {
		return nil, "", nil, ErrNoCover
	}
	ext := ".jpg"
	if picture.MIMEType == "image/png" {
		ext = ".png"
	}
	return bytes.NewReader(picture.Data), ext, func() {}, nil
}

func openFolderCover(params GenerateCoverParams, coverPath string) (io.ReadSeeker, string, func(), error) {
	f, err := params.FS.Open(params.Ctx, coverPath)
	if errors.Is(err, vfs.ErrNotFound) {
		return nil, "", nil, ErrNoCover
	}
	if err != nil {
		return nil, "", nil, fmt.Errorf("open %s: %w", coverPath, err)
	}
	h := sha256.New()
	n, err := io.Copy(h, io.LimitReader(f, music.MaxTagBytes+1))
	if err == nil {
		_, err = f.Seek(0, io.SeekStart)
	}
	if err != nil {
		f.Close()
		return nil, "", nil, fmt.Errorf("read %s: %w", coverPath, err)
	}
	if n > music.MaxTagBytes || hex.EncodeToString(h.Sum(nil)) != params.CoverKey {
		f.Close()
		return nil, "", nil, ErrNoCover
	}
	return f, strings.ToLower(path.Ext(coverPath)), func() { f.Close() }, nil
}

func coverCacheKey(coverKey string, size Size) string {
	h := sha256.Sum256([]byte(fmt.Sprintf("%s:cover:%s:s%s", cacheVersion, coverKey, size)))
	return fmt.Sprintf("%x", h)
}

func Generate(params GenerateParams) (GenerateResult, error) {
	documentMedia := IsDocumentMedia(params.Ctx, params.FS, params.RelPath)
	if !params.IsVideo && !IsRawFile(params.RelPath) {
		source, err := params.FS.Open(params.Ctx, params.RelPath)
		if err != nil {
			return GenerateResult{}, fmt.Errorf("open %s: %w", params.RelPath, err)
		}
		defer source.Close()
		queries := params.Queries
		if documentMedia {
			queries = nil
		}
		return GenerateFromReader(GenerateFromReaderParams{
			Queries:          queries,
			Serial:           params.Serial,
			RelPath:          params.RelPath,
			Reader:           source,
			Ext:              params.Ext,
			Width:            params.Width,
			Height:           params.Height,
			RotationQuarters: params.RotationQuarters,
			CachedPath:       params.CachedPath,
		})
	}

	var result *GenerateThumbnailResult
	var err error
	if params.IsVideo {
		result, err = videoThumbnail(params)
	} else {
		result, err = GenerateRawThumbnail(GenerateRawThumbnailParams{
			Ctx: params.Ctx, FS: params.FS, RelPath: params.RelPath,
			Width: params.Width, Height: params.Height,
		})
	}
	if err != nil {
		return GenerateResult{}, err
	}

	if params.RotationQuarters != 0 {
		result.Thumbnail = ApplyRotation(result.Thumbnail, params.RotationQuarters)
	}

	if !params.IsVideo && params.Queries != nil && !documentMedia {
		if source, err := params.FS.Open(params.Ctx, params.RelPath); err != nil {
			slog.Warn("thumbnail: could not open photo to hash it", "path", params.RelPath, "err", err)
		} else {
			storeHashes(params.Queries, params.Serial, params.RelPath, result.DHash, source)
			source.Close()
		}
	}

	_, quality := cacheEncoding(params.Ext, params.Height)
	modTime, err := writeCache(params.CachedPath, result.Thumbnail, false, quality)
	if err != nil {
		return GenerateResult{}, err
	}
	return GenerateResult{CachedModTime: modTime}, nil
}

func GenerateFromReader(params GenerateFromReaderParams) (GenerateResult, error) {
	result, err := GenerateThumbnailFromReader(params.Reader, params.Ext, params.Width, params.Height)
	if err != nil {
		return GenerateResult{}, fmt.Errorf("%w: %w", ErrUnsupportedSource, err)
	}

	if params.RotationQuarters != 0 {
		result.Thumbnail = ApplyRotation(result.Thumbnail, params.RotationQuarters)
	}

	if params.Queries != nil {
		storeHashes(params.Queries, params.Serial, params.RelPath, result.DHash, params.Reader)
	}

	encodePNG, quality := cacheEncoding(params.Ext, params.Height)
	modTime, err := writeCache(params.CachedPath, result.Thumbnail, encodePNG, quality)
	if err != nil {
		return GenerateResult{}, err
	}
	return GenerateResult{CachedModTime: modTime}, nil
}

func BufferSource(r io.Reader) (io.ReadSeeker, error) {
	data, err := io.ReadAll(io.LimitReader(r, MaxBufferedSourceBytes+1))
	if err != nil {
		return nil, err
	}
	if int64(len(data)) > MaxBufferedSourceBytes {
		return nil, fmt.Errorf("%w: source is over %d bytes", ErrUnsupportedSource, MaxBufferedSourceBytes)
	}
	return bytes.NewReader(data), nil
}

func storeHashes(queries db.Querier, serial, relPath, dhash string, source io.ReadSeeker) {
	if _, err := StorePhotoHashes(StorePhotoHashesParams{
		Ctx: context.Background(), Queries: queries,
		Serial: serial, RelPath: relPath, DHash: dhash, Source: source,
	}); err != nil {
		slog.Warn("thumbnail: could not store photo hashes", "path", relPath, "serial", serial, "err", err)
	}
}

func videoThumbnail(params GenerateParams) (*GenerateThumbnailResult, error) {
	hostPath, err := HostPath(params.Ctx, params.FS, params.RelPath)
	if err != nil {
		return nil, err
	}
	frame, err := videoFrame(params.Ctx, hostPath, params.Width, params.Height)
	if err != nil {
		return nil, err
	}
	return GenerateThumbnailFromImage(frame, params.Width, params.Height)
}

func videoFrame(ctx context.Context, videoPath string, width, height uint) (image.Image, error) {
	at := 2 * time.Second
	if info, err := videos.Probe(ctx, videoPath); err == nil {
		at = min(at, info.Duration/10)
	}
	frame, err := videos.Keyframe(videos.KeyframeParams{
		Source:       videoPath,
		At:           at,
		MaxDimension: int(max(width, height)),
	})
	if err != nil {
		return nil, fmt.Errorf("decode video frame: %w", err)
	}
	return frame, nil
}

func SemaphoreClass(path string, isVideo bool) iosemutil.Class {
	switch {
	case isVideo:
		return iosemutil.Video
	case IsRawFile(path):
		return iosemutil.Raw
	}
	return iosemutil.Decode
}

type Size string

const (
	SizeSm Size = "sm"
	SizeMd Size = "md"
	SizeLg Size = "lg"

	SizePreview Size = "preview"

	// SizePeaks is an audio file's waveform (#4929): the peaks a client
	// measured and uploaded, served as they were sent.
	SizePeaks Size = "peaks"
)

const PreviewLongEdge = 2048

const (
	gridQuality         = 85
	thumbPreviewQuality = 82
)

const (
	ClientRenderUnsupported = "unsupported"

	ClientRenderUnreadable = "unreadable"
)

var ErrInvalidThumbnail = errors.New("invalid thumbnail")

var ErrNotMedia = errors.New("only photos, videos, 3D models and PDFs take a client thumbnail, and only audio takes peaks")

// ErrNoCover reports a track or a book with no cover: no library row, a row
// that names no cover, or a picture no longer where or what the row says.
var ErrNoCover = errors.New("no cover art")

// ErrNoThumbnail reports a thumbnail upload with no "thumbnail", "preview"
// or "peaks" part in it.
var ErrNoThumbnail = errors.New(`send the thumbnail as a "thumbnail" part, the preview as a "preview" part or a waveform as a "peaks" part`)

// ErrNoClientPreview reports a preview a client sent for a file whose
// preview the device makes itself, or which has none: only a HEIC or a video
// takes one.
var ErrNoClientPreview = errors.New("only a HEIC or a video takes a client preview")

// ErrNoClientPeaks reports waveform peaks a client sent for a file that is
// not audio.
var ErrNoClientPeaks = errors.New("only an audio file takes waveform peaks")

var ErrSourceNotFound = errors.New("file not found")

const MaxClientThumbnailBytes int64 = 2 << 20

// MaxClientPreviewBytes is the largest preview a client may upload. A JPEG
// with a 2048px long edge is a few hundred KB; this leaves room for a busy
// one at a high quality.
const MaxClientPreviewBytes int64 = 8 << 20

var ErrUnsupportedSource = errors.New("unsupported thumbnail source")

const MaxBufferedSourceBytes int64 = 64 << 20

type PrepareParams struct {
	Ctx context.Context

	Queries db.Querier

	FS vfs.VFS

	Serial string

	RelPath string

	FilePath string

	Size Size

	// RawDevelopVersion, when already known, keys the cache entry for a
	// camera RAW photo's saved development recipe (#6028). When empty and FS
	// is set, Prepare checks SavedRawDevelop for RAW paths automatically.
	RawDevelopVersion string

	// SrcModTime and SrcSize are the version of the file the entry is made
	// from, part of its key. An entry not newer than SrcModTime is stale.
	SrcModTime time.Time
	SrcSize    int64
}

type PrepareResult struct {
	CachedPath       string
	CachedModTime    time.Time
	Hit              bool
	RotationQuarters int64
	Width            uint
	Height           uint
}

type PrepareCoverParams struct {
	Ctx context.Context

	Queries db.Querier

	Serial  string
	RelPath string

	Size Size
}

type PrepareCoverResult struct {
	CachedPath    string
	CachedModTime time.Time
	Hit           bool

	CoverSource string

	CoverKey string
	Width    uint
	Height   uint
}

type GenerateCoverParams struct {
	Ctx context.Context

	FS vfs.VFS

	RelPath string

	CoverSource string
	CoverKey    string

	Width  uint
	Height uint

	CachedPath string
}

type GenerateParams struct {
	Ctx context.Context

	Queries db.Querier

	FS vfs.VFS

	Serial  string
	RelPath string

	Ext string

	IsVideo bool

	Width  uint
	Height uint

	RotationQuarters int64

	CachedPath string
}

type GenerateFromReaderParams struct {
	Queries db.Querier

	Serial  string
	RelPath string

	Reader io.ReadSeeker

	Ext string

	Width  uint
	Height uint

	RotationQuarters int64

	CachedPath string
}

type GenerateResult struct {
	CachedModTime time.Time
}

type StoreClientThumbnailParams struct {
	Queries db.Querier

	Serial  string
	RelPath string
	// SourceModTime and SourceSize are the file's as the thumbnail was
	// stored, the version it is found for.
	SourceModTime time.Time
	SourceSize    int64

	Source io.ReadSeeker

	Reader io.Reader

	SkipHash bool
}

// StoreClientPreviewParams is a screen-sized rendition a client made of a
// HEIC or a video: a JPEG, long edge at most [PreviewLongEdge], the file's
// orientation applied and the user's rotation not, as the preview tier is.
type StoreClientPreviewParams struct {
	// Serial and RelPath name the file, as a request spells them.
	Serial  string
	RelPath string
	// SourceModTime and SourceSize are the file's as the preview was stored,
	// the version it is found for.
	SourceModTime time.Time
	SourceSize    int64
	// Reader is the JPEG, read to EOF or one byte past the size limit.
	Reader io.Reader
}

// FromClientPreviewParams asks for the preview a client uploaded for a file.
type FromClientPreviewParams struct {
	// Serial and RelPath identify the file.
	Serial  string
	RelPath string
	// SourceModTime and SourceSize are the file's. A preview stored for
	// another version of the file, or older than it, is ignored.
	SourceModTime time.Time
	SourceSize    int64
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
	// SourceModTime and SourceSize are the file's. A thumbnail stored for
	// another version of the file, or older than it, is ignored.
	SourceModTime time.Time
	SourceSize    int64
	Size          Size
}

// FromClientThumbnailResult is the tier to serve. Found is false when the
// file has no fresh client thumbnail.
type FromClientThumbnailResult struct {
	Found         bool
	CachedPath    string
	CachedModTime time.Time
}

// StoreClientThumbnailsParams attaches the "thumbnail", "preview" and
// "peaks" parts of a multipart body to an existing file. Other parts are
// skipped.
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
	case SizePeaks:
		return SizePeaks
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

// ServeVersioned serves a stored picture whose version is its modification
// time: the ETag comes from it, a matching If-None-Match gets 304, and a v
// query parameter naming the current version makes the response cacheable as
// immutable ([CacheControl]).
func ServeVersioned(c *gin.Context, file io.ReadSeeker, updatedAt time.Time, contentType string) {
	etag := ETagFromModTime(updatedAt)
	c.Header("ETag", etag)
	c.Header("Cache-Control", CacheControl(c.Query("v"), AvatarVersion(updatedAt)))
	c.Header("Content-Type", contentType)
	if c.GetHeader("If-None-Match") == etag {
		c.Status(http.StatusNotModified)
		return
	}
	http.ServeContent(c.Writer, c.Request, "", updatedAt, file)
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

// warmQueueSize bounds the photos waiting for their grid tier. A caller with
// more waits for room: the backfill and the event watcher each run on a
// goroutine of their own, and the bus queues a watcher's events meanwhile.
const warmQueueSize = 1024

// warmYieldInterval is how long the warmer waits before it looks again at a
// semaphore whose free slots requests may need.
const warmYieldInterval = 100 * time.Millisecond

// NewWarmer returns a Warmer with an empty queue. Nothing is generated until
// [Warmer.Run] is running.
func NewWarmer(params WarmerParams) *Warmer {
	return &Warmer{
		params:  params,
		queue:   make(chan WarmItem, warmQueueSize),
		pending: map[WarmItem]bool{},
	}
}

// Warms reports whether a [Warmer] takes the file at name: a photo the device
// decodes itself, a HEIC among them (#4202) and a camera RAW from the preview
// it carries. Video, 3D models and PDFs are a client's to render
// ([NeedsClientRender]), and nothing in the trash or a backup run is warmed.
func Warms(name string) bool {
	canonical := accessutil.Canonical(name)
	switch {
	case storageutil.IsTrashPath(canonical), storageutil.IsBackupPath(canonical),
		storageutil.DetermineFileTypeFromPath(canonical) != storageutil.FileTypeImage:
		return false
	}
	return true
}

// Enqueue queues item's grid tier, waiting for room in the queue until ctx is
// done. It reports whether the item was queued: false for a file [Warms]
// refuses, one already waiting, or a ctx that ended first.
func (w *Warmer) Enqueue(ctx context.Context, item WarmItem) bool {
	item.RelPath = accessutil.Canonical(item.RelPath)
	if !Warms(item.RelPath) {
		return false
	}
	w.mu.Lock()
	if w.pending[item] {
		w.mu.Unlock()
		return false
	}
	w.pending[item] = true
	w.mu.Unlock()
	select {
	case w.queue <- item:
		return true
	case <-ctx.Done():
		w.forget(item)
		return false
	}
}

// Run generates the queued grid tiers one at a time until ctx is done. A
// failure is logged and the photo left for its first request to try again.
func (w *Warmer) Run(ctx context.Context) {
	for {
		select {
		case <-ctx.Done():
			return
		case item := <-w.queue:
			// Forgotten before it is warmed, so a write landing meanwhile
			// queues the photo again rather than leaving a stale thumbnail.
			w.forget(item)
			if _, err := w.warm(ctx, item); err != nil && ctx.Err() == nil {
				log.Printf("[thumbnail-warmer] %q (serial=%q): %v", item.RelPath, item.Serial, err)
			}
		}
	}
}

// Watch queues the photos each upload, new folder and move lands, walking a
// folder the event names, until ctx is done. It subscribes before it returns;
// a nil bus watches nothing.
func (w *Warmer) Watch(ctx context.Context, bus *eventbus.Bus) {
	if bus == nil {
		return
	}
	events, unsubscribe := bus.Subscribe("thumbnail-warmer")
	go func() {
		<-ctx.Done()
		unsubscribe()
	}()
	go func() {
		for evt := range events {
			switch evt.Kind {
			case eventbus.EventUpload, eventbus.EventNewFolder:
				w.enqueuePath(ctx, evt.DeviceSerial, evt.Path)
			case eventbus.EventMove:
				// The cache is keyed by path, so a moved photo has no
				// thumbnail at its new one.
				w.enqueuePath(ctx, evt.DeviceSerial, evt.NewPath)
			}
		}
	}()
}

// forget drops item from the set of photos waiting.
func (w *Warmer) forget(item WarmItem) {
	w.mu.Lock()
	delete(w.pending, item)
	w.mu.Unlock()
}

// enqueuePath queues the file at relPath on serial's device, or every file
// under it when it is a folder. A device or path that is gone is skipped.
func (w *Warmer) enqueuePath(ctx context.Context, serial, relPath string) {
	relPath = accessutil.Canonical(relPath)
	if storageutil.IsTrashPath(relPath) || storageutil.IsBackupPath(relPath) {
		return
	}
	fsys, err := vfs.FilesFS(w.params.Registry, serial)
	if err != nil {
		return
	}
	info, err := fsys.Stat(ctx, relPath)
	if err != nil {
		return
	}
	if !info.IsDir {
		w.Enqueue(ctx, WarmItem{Serial: serial, RelPath: relPath})
		return
	}
	err = vfs.Walk(ctx, fsys, relPath, func(fi vfs.FileInfo) error {
		if fi.IsDir && storageutil.IsBackupPath(fi.Path) {
			return fs.SkipDir
		}
		if !fi.IsDir {
			w.Enqueue(ctx, WarmItem{Serial: serial, RelPath: fi.Path})
		}
		return ctx.Err()
	})
	if err != nil && ctx.Err() == nil && !errors.Is(err, vfs.ErrNotFound) {
		log.Printf("[thumbnail-warmer] walk %q (serial=%q): %v", relPath, serial, err)
	}
}

// warm generates item's grid tier the way GET /thumbnails/<path> would, under
// the same cache key, and reports whether it rendered one. A file that is
// gone, or whose tier is already fresh, or that has a fresh client thumbnail
// the tier is resized from, renders nothing. A HEIC is rendered whether or not
// a client sent a thumbnail, which is only its fallback (#4202).
func (w *Warmer) warm(ctx context.Context, item WarmItem) (bool, error) {
	fsys, err := vfs.FilesFS(w.params.Registry, item.Serial)
	if err != nil {
		return false, nil
	}
	info, err := fsys.Stat(ctx, item.RelPath)
	if errors.Is(err, vfs.ErrNotFound) || (err == nil && info.IsDir) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	// The handler's wildcard keeps the leading slash, and the key with it.
	filePath := "/" + item.RelPath
	var rawVersion string
	if IsRawFile(item.RelPath) {
		if recipe, recErr := SavedRawDevelop(ctx, fsys, item.RelPath); recErr == nil && recipe != nil {
			rawVersion = recipe.Version()
		}
	}
	if !IsHEICFile(item.RelPath) && rawVersion == "" {
		client, err := FromClientThumbnail(FromClientThumbnailParams{
			Queries: w.params.Queries, Serial: item.Serial, RelPath: item.RelPath,
			FilePath: filePath, SourceModTime: info.ModTime, SourceSize: info.Size, Size: SizeLg,
		})
		if err == nil && client.Found {
			return false, nil
		}
	}
	prepared, err := Prepare(PrepareParams{
		Ctx: ctx, Queries: w.params.Queries, FS: fsys, Serial: item.Serial, RelPath: item.RelPath,
		FilePath: filePath, Size: SizeLg, RawDevelopVersion: rawVersion,
		SrcModTime: info.ModTime, SrcSize: info.Size,
	})
	if err != nil || prepared.Hit {
		return false, err
	}
	release, err := w.acquire(ctx, SemaphoreClass(item.RelPath, false))
	if err != nil {
		return false, err
	}
	defer release()
	if _, err := Generate(GenerateParams{
		Ctx: ctx, Queries: w.params.Queries, FS: fsys,
		Serial: item.Serial, RelPath: item.RelPath,
		Ext:   strings.ToLower(filepath.Ext(item.RelPath)),
		Width: prepared.Width, Height: prepared.Height,
		RotationQuarters: prepared.RotationQuarters,
		CachedPath:       prepared.CachedPath,
	}); err != nil {
		return false, err
	}
	return true, nil
}

// acquire takes a slot of class's semaphore at low priority: only while a
// request could still take another, unless the class has one slot alone.
// It waits as long as that takes, and returns the slot's release.
func (w *Warmer) acquire(ctx context.Context, class iosemutil.Class) (func(), error) {
	sem := w.params.IOSemaphore.For(class)
	if sem == nil {
		return func() {}, nil
	}
	spare := min(2, sem.Cap())
	for {
		if sem.Available() >= spare && sem.Acquire(ctx, warmYieldInterval) {
			return sem.Release, nil
		}
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-time.After(warmYieldInterval):
		}
	}
}
