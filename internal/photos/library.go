package photos

// cspell:ignore IPTC Lightroom

import (
	"cmp"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/trash"
	"github.com/autobutler-org/quark/internal/videos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/pptxutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	// Register BMP decoder with image.Decode.
	_ "golang.org/x/image/bmp"
	_ "golang.org/x/image/tiff"
	_ "golang.org/x/image/webp"
	"image"
	// Register GIF decoder with image.Decode.
	_ "image/gif"
	"io"
	"log"
	"path"
	"path/filepath"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

// MarkDocumentMedia records that every media file beneath dir belongs to an
// embedded document rather than the photo library. The marker is kept inside
// a reserved hidden bookkeeping directory, so it moves with the media folder
// without surfacing as a user file.
func MarkDocumentMedia(ctx context.Context, fsys vfs.VFS, dir string) error {
	marker := documentMediaMarker(path.Clean(dir))
	if err := fsys.MkdirAll(ctx, path.Dir(marker)); err != nil {
		return fmt.Errorf("create document media marker directory: %w", err)
	}
	if err := fsys.Write(ctx, marker, strings.NewReader("1\n"), vfs.WriteOptions{}); err != nil {
		_ = fsys.Delete(ctx, marker, vfs.DeleteOptions{})
		return fmt.Errorf("write document media marker: %w", err)
	}
	return nil
}

// IsDocumentMedia reports whether relPath is beneath a directory marked by
// [MarkDocumentMedia]. It checks ancestors so a document importer may keep an
// internal hierarchy beneath one owned media directory.
func IsDocumentMedia(ctx context.Context, fsys vfs.VFS, relPath string) bool {
	for dir := path.Dir(path.Clean(relPath)); dir != "." && dir != "/"; dir = path.Dir(dir) {
		if _, err := fsys.Stat(ctx, documentMediaMarker(dir)); err == nil {
			return true
		}
	}
	return false
}

// IsHEICFile reports whether filePath names a HEIC or HEIF image. The device
// makes its thumbnail and preview (#4202), and the ones a client rendered
// stand in when it cannot.
func IsHEICFile(filePath string) bool {
	switch strings.ToLower(filepath.Ext(filePath)) {
	case ".heic", ".heif":
		return true
	}
	return false
}

// ExifData holds extracted EXIF fields in a format-agnostic way.
// Works for JPEG, HEIC/HEIF, PNG, WebP, TIFF, and RAW formats.
type ExifData struct {
	Orientation int
	DateTaken   *time.Time
	// DateTakenOffset is the time zone the camera recorded DateTaken in,
	// in minutes east of UTC, from OffsetTimeOriginal (or OffsetTime beside
	// DateTime). Nil when the file does not say (#4174).
	DateTakenOffset *int
	Make            string
	Model           string
	LensModel       string
	Aperture        float64
	ShutterSpeed    [2]int64 // numerator, denominator
	ISO             int
	FocalLength     float64
	Latitude        float64
	Longitude       float64
	HasGPS          bool
	Width           int
	Height          int
	// UserComment is EXIF UserComment, which iOS sets to "Screenshot" on a
	// screenshot (#4178).
	UserComment string
	// GPano holds the Google Photo Sphere XMP tags a panorama or a 360 photo
	// carries, zero-valued for a photo without them.
	GPano GPano
	// Caption is the description the file carries (#4176): XMP
	// dc:description, else IPTC Caption-Abstract, else EXIF
	// ImageDescription, the order Lightroom and Apple Photos keep them in
	// sync. A camera's placeholder ("OLYMPUS DIGITAL CAMERA") is not one.
	// Empty without one.
	Caption string
}

// GPano is the part of the Google Photo Sphere XMP schema (the GPano
// namespace) that says how a photo was projected: Google's phones, Insta360
// and Ricoh Theta cameras, and most phone panorama modes write it.
type GPano struct {
	// ProjectionType is GPano:ProjectionType, lowercased: "equirectangular"
	// for a photo sphere, "cylindrical" for some panoramas. Empty without
	// one.
	ProjectionType string
	// FullWidth and FullHeight are the size, in pixels, of the whole sphere
	// the image is a part of (GPano:FullPanoWidthPixels and
	// GPano:FullPanoHeightPixels).
	FullWidth  int
	FullHeight int
	// CroppedWidth, CroppedHeight and CroppedTop place the image inside that
	// sphere (GPano:CroppedAreaImageWidthPixels,
	// GPano:CroppedAreaImageHeightPixels and GPano:CroppedAreaTopPixels).
	CroppedWidth  int
	CroppedHeight int
	CroppedTop    int
}

// GenerateThumbnailParams contains parameters for generating a thumbnail
type GenerateThumbnailParams struct {
	FilePath string
	Width    uint
	Height   uint
}

// GenerateThumbnailResult contains the result of generating a thumbnail
type GenerateThumbnailResult struct {
	Thumbnail image.Image
	Format    string
	// DHash is the perceptual hash of the whole upright source image, taken
	// before the crop and before any user rotation, so every size tier and
	// every path to the same file agrees on it (#1666). Empty for video.
	DHash string
}

// ApplyRotation rotates img by quarters × 90° clockwise.
// Negative values are normalized: -1 → 3, -2 → 2, etc.
func ApplyRotation(img image.Image, quarters int64) image.Image {
	// The EXIF orientations that turn an image 0°, 90°, 180° and 270°
	// clockwise.
	return applyExifOrientation(img, [4]int{1, 6, 3, 8}[((quarters%4)+4)%4])
}

// GenerateThumbnailFromReader creates a thumbnail from a seekable source: EXIF
// is read back after the decode has consumed it. A vfs.File seeks, so a
// library photo is never buffered; holding the whole image to get a seek put
// a multi-hundred-megabyte TIFF on the heap per request (#1723).
// ext is the lowercase file extension (e.g. ".jpg") used for format detection.
// RAW and video files are not supported — a RAW goes through GenerateRawThumbnail.
func GenerateThumbnailFromReader(rs io.ReadSeeker, ext string, width, height uint) (*GenerateThumbnailResult, error) {
	fileType := storageutil.DetermineFileTypeFromPath("file" + ext)
	if fileType != storageutil.FileTypeImage {
		return nil, fmt.Errorf("GenerateThumbnailFromReader: unsupported file type for extension %q", ext)
	}

	img, format, err := DecodeImage(rs)
	if err != nil {
		return nil, fmt.Errorf("GenerateThumbnailFromReader: %w", err)
	}
	orientation := sourceOrientation(rs, ImageFormatFromPath("file"+ext))

	cropped, err := uprightThumbnail(img, orientation, width, height)
	if err != nil {
		return nil, fmt.Errorf("GenerateThumbnailFromReader: crop: %w", err)
	}
	return &GenerateThumbnailResult{Thumbnail: cropped, Format: format, DHash: uprightDHash(img, orientation)}, nil
}

// GenerateRawThumbnailParams names a camera RAW in a namespace and the
// thumbnail size to make of it.
type GenerateRawThumbnailParams struct {
	Ctx     context.Context
	FS      vfs.VFS
	RelPath string
	Width   uint
	Height  uint
	Recipe  *RawDevelopRecipe
}

// GenerateRawThumbnail creates a thumbnail of a camera RAW: developed with its
// saved non-destructive RawDevelopRecipe when present (#6028), or from the
// embedded preview it carries ([DecodeRaw]) otherwise, turned upright, with
// the dHash of the whole upright image.
func GenerateRawThumbnail(params GenerateRawThumbnailParams) (*GenerateThumbnailResult, error) {
	recipe := params.Recipe
	if recipe == nil && params.FS != nil {
		ctx := params.Ctx
		if ctx == nil {
			ctx = context.Background()
		}
		var err error
		recipe, err = SavedRawDevelop(ctx, params.FS, params.RelPath)
		if err != nil {
			return nil, fmt.Errorf("read saved RAW recipe: %w", err)
		}
	}
	if recipe != nil && !recipe.IsIdentity() {
		maxSide := max(PreviewLongEdge, int(max(params.Width, params.Height)))
		developed, err := DevelopRawImage(DevelopRawImageParams{
			Ctx:     params.Ctx,
			FS:      params.FS,
			RelPath: params.RelPath,
			Recipe:  *recipe,
			MaxSide: maxSide,
		})
		if err != nil {
			return nil, fmt.Errorf("failed to develop RAW file: %w", err)
		}
		thumbnail, err := uprightThumbnail(developed.Image, 1, params.Width, params.Height)
		if err != nil {
			return nil, fmt.Errorf("crop RAW thumbnail: %w", err)
		}
		return &GenerateThumbnailResult{
			Thumbnail: thumbnail,
			Format:    "jpeg",
			DHash:     uprightDHash(developed.Image, 1),
		}, nil
	}

	raw, err := DecodeRaw(DecodeRawParams{Ctx: params.Ctx, FS: params.FS, RelPath: params.RelPath})
	if err != nil {
		return nil, fmt.Errorf("failed to convert RAW file: %w", err)
	}
	thumbnail, err := uprightThumbnail(raw.Image, raw.Orientation, params.Width, params.Height)
	if err != nil {
		return nil, fmt.Errorf("crop RAW thumbnail: %w", err)
	}
	return &GenerateThumbnailResult{Thumbnail: thumbnail, Format: "jpeg", DHash: uprightDHash(raw.Image, raw.Orientation)}, nil
}

// GenerateThumbnailFromImage creates a thumbnail from an image that is
// already decoded and upright, such as a video's keyframe. It has no source
// format to report beyond the JPEG the thumbnail is cached as, and no DHash.
func GenerateThumbnailFromImage(img image.Image, width, height uint) (*GenerateThumbnailResult, error) {
	cropped, format, err := cropToFit(img, width, height)
	if err != nil {
		return nil, fmt.Errorf("failed to generate thumbnail: %w", err)
	}
	return &GenerateThumbnailResult{Thumbnail: cropped, Format: format}, nil
}

// GenerateThumbnail creates a thumbnail image from an image file, a camera
// RAW from its embedded preview. A video's frame goes through
// GenerateThumbnailFromImage instead.
func GenerateThumbnail(params GenerateThumbnailParams) (*GenerateThumbnailResult, error) {
	ext := strings.ToLower(filepath.Ext(params.FilePath))
	if storageutil.DetermineFileTypeFromPath("file"+ext) != storageutil.FileTypeImage {
		return nil, fmt.Errorf("unsupported file type for thumbnail: %s", ext)
	}

	img, orientation, format, err := decodeImageFile(params.FilePath)
	if err != nil {
		return nil, fmt.Errorf("failed to generate thumbnail: %w", err)
	}
	thumbnail, err := uprightThumbnail(img, orientation, params.Width, params.Height)
	if err != nil {
		return nil, fmt.Errorf("failed to generate thumbnail: %w", err)
	}

	return &GenerateThumbnailResult{
		Thumbnail: thumbnail,
		Format:    format,
		DHash:     uprightDHash(img, orientation),
	}, nil
}

// HostPath is the host path of relPath on fsys, for an external tool (dcraw,
// exiftool) that can only take a path. A namespace not backed by a
// host directory has none, and is [vfs.ErrNotFound] for a file an external
// tool would need.
func HostPath(ctx context.Context, fsys vfs.VFS, relPath string) (string, error) {
	pather, ok := fsys.(vfs.HostPather)
	if !ok {
		return "", fmt.Errorf("%w: %s has no host path", vfs.ErrNotFound, relPath)
	}
	return pather.HostPath(ctx, relPath)
}

const (
	FolderModeExclude       = usersettingsutil.FolderModeExclude
	FolderModeInclude       = usersettingsutil.FolderModeInclude
	MaxFolderRules          = usersettingsutil.MaxFolderRules
	MaxFolderRulePathBytes  = usersettingsutil.MaxFolderRulePathBytes
	PhotoFoldersSettingsKey = usersettingsutil.PhotoFoldersSettingsKey
)

var (
	ErrInvalidFolderFilter = usersettingsutil.ErrInvalidFolderFilter
	MoveFolderRules        = usersettingsutil.MoveFolderRules
)

type (
	FolderRule            = usersettingsutil.FolderRule
	FolderFilter          = usersettingsutil.FolderFilter
	MoveFolderRulesParams = usersettingsutil.MoveFolderRulesParams
	MoveFolderRulesResult = usersettingsutil.MoveFolderRulesResult
)

const defaultLimit = 50
const maxLimit = 200

// Sort field and order values ListPhotos and the album-items listing accept.
// An unrecognized value falls back to SortAdded / OrderDesc, the historical
// fixed order (#2509). SortTaken orders by the EXIF capture date, where one is
// known, and by the date added otherwise (#2592). SortSize orders by file
// size, for the storage view's biggest items (#4189).
const (
	SortAdded = "added"
	SortName  = "name"
	SortTaken = "taken"
	SortSize  = "size"

	OrderAsc  = "asc"
	OrderDesc = "desc"
)

// PhotoSummary is a photo or video file as the listing endpoints report it.
type PhotoSummary struct {
	RelPath  string `json:"relPath"`
	FileName string `json:"fileName"`
	Size     int64  `json:"size"`
	MTime    int64  `json:"mtime"`
	Serial   string `json:"serial"`
	// HasLiveVideo marks a photo that plays: a Live Photo with its companion
	// video beside it, or a motion photo with the video in its own file
	// (#3502), once that file has been looked at.
	HasLiveVideo bool `json:"hasLiveVideo,omitempty"`
	// TakenAt is the EXIF capture date in Unix seconds, set under SortTaken
	// for a photo whose date is known (#2592). A photo whose EXIF has not been
	// read yet is read by the listing itself, so a fresh upload carries its
	// date the first time it is listed (#3356).
	TakenAt int64 `json:"takenAt,omitempty"`
	// IsVideo marks a video, which the library lists beside its photos
	// (#3428). A Live Photo's companion video is not listed on its own; it
	// sets its photo's HasLiveVideo instead.
	IsVideo bool `json:"isVideo,omitempty"`
	// DurationMs is a video's length in milliseconds, read from its headers
	// for the page being returned. Zero for a photo, and for a video whose
	// container the device cannot parse.
	DurationMs int64 `json:"durationMs,omitempty"`
	// StackID names the RAW+JPEG pair or burst the photo belongs to, set
	// under Stacks for a photo in one (#4184). A stack's members arrive
	// together, its pick first, so a client draws the run as one tile.
	StackID string `json:"stackId,omitempty"`
	// StackKind is StackKindRaw or StackKindBurst, beside StackID.
	StackKind string `json:"stackKind,omitempty"`
	// Projection is ProjectionPanorama or ProjectionSphere for a photo whose
	// file has been read and found to be one, for the grid to mark (#4505).
	// Empty, and left out, for a flat photo and one not read yet.
	Projection string `json:"projection,omitempty" enum:"panorama,sphere"`
	// InSharedLibrary marks a photo in the household's shared library
	// (#4181), for a caller who is in it.
	InSharedLibrary bool `json:"inSharedLibrary,omitempty"`
}

// ListPhotosParams describes one page of the photo library.
type ListPhotosParams struct {
	// Ctx bounds the VFS listing.
	Ctx context.Context
	// Registry lists through the VFS, one namespace per device.
	Registry vfs.Registry
	// Serial restricts the listing to one device, empty for all of them.
	Serial string
	// Access drops the photos the caller cannot read, before sorting and
	// paging, so a page stays full and Total counts only what they can see.
	Access accessutil.Access
	// Sort is SortAdded (default), SortName or SortTaken; Order is OrderDesc
	// (default) or OrderAsc. Anything else is treated as the default for that
	// field.
	Sort  string
	Order string
	// Queries reads the capture dates SortTaken orders by, and records the
	// ones the listing reads, and reads which photos hold an embedded video and
	// which are panoramas. Nil sorts SortTaken by the date added alone and
	// marks no motion photo and no panorama.
	Queries db.Querier
	// Query keeps the photos whose file name, caption, or one of the
	// caller's own tags contains it, ignoring case ([SearchText]). Blank
	// keeps every photo. Total counts the matches, so a caller pages
	// the whole result with Offset and Limit (#3523).
	Query string
	// Offset and Limit page the sorted result.
	Offset int
	Limit  int
	// Index answers the listing from memory when one has been built; nil
	// walks the VFS.
	Index *indexutil.FileIndex
	// IncludeVideos lists videos beside the photos (#3428). It is opt-in so a
	// client that can only open an image, such as an app installed before
	// videos were listed, never gets one; the hashing backfill leaves it off
	// too, since a video has nothing to hash or read EXIF from.
	IncludeVideos bool
	// Visibility is the caller's archive and private collection (#3499). The
	// zero View hides nothing, which is what background work gets.
	Visibility visibilityutil.View
	// Collection picks what is listed: visibilityutil.CollectionLibrary (the
	// everyday library, without the caller's archived and private photos),
	// CollectionArchived or CollectionPrivate. The private collection needs
	// Visibility unlocked, or ListPhotos returns visibilityutil.ErrLocked.
	Collection string
	// Stacks marks the RAW+JPEG pairs and bursts (#4184) with StackID and
	// moves each stack's members together, pick first. Without Queries only
	// pairs are found: a burst needs the stored capture dates and dHashes.
	Stacks bool
	// Folders is the caller's choice of folders that feed Photos (#4172). Nil
	// lists every folder; the backfill and the library export pass nil, so
	// duplicates and exports still cover the whole drive.
	Folders *FolderFilter
	// SharedLibrary is the shared library the caller is in (#4181), which
	// sets InSharedLibrary on its photos. SharedOnly lists only those.
	SharedLibrary SharedLibrary
	SharedOnly    bool
	// AddedSince keeps only the photos added at or after it, by the same
	// date the SortAdded order uses, for the Recently added view (#4180).
	// Zero keeps every photo.
	AddedSince time.Time
	// Keep, when set, leaves out every photo it answers false for, before
	// sorting and paging, so Total counts only what it keeps. A rule-based
	// collection's rules are applied here (#3570).
	Keep func(PhotoSummary) bool
	// Kind keeps only the photos and videos that are this kind of media
	// (#4178), by [MediaKinds] over the name and type and what the backfill
	// stored from the headers. Zero keeps every one. A video kind lists
	// videos whatever IncludeVideos says.
	Kind MediaKind
	// SkipDurations leaves DurationMs unset, for a caller that reports no
	// duration and would otherwise have every video on its page probed.
	SkipDurations bool
	// TakenFrom and TakenTo, when either is set, keep only the photos taken
	// at or after TakenFrom and before TakenTo (#4830), by [TakenDates]
	// alone: no file is opened to read a date. A video counts by its date
	// added, the date the Taken sort orders it by. A photo whose capture
	// date has not been read yet is left out and counted in PendingDates.
	TakenFrom time.Time
	TakenTo   time.Time
}

// takenRange reports whether params asks for a capture-time range.
func (params ListPhotosParams) takenRange() bool {
	return !params.TakenFrom.IsZero() || !params.TakenTo.IsZero()
}

// ListPhotosResult is a page of photos plus the pagination metadata.
type ListPhotosResult struct {
	Photos []PhotoSummary
	Total  int
	Offset int
	Limit  int
	// PendingDates counts the photos, across the whole library, whose EXIF
	// has still not been read under SortTaken: this listing read as many as
	// it may, and they sort by their date added until a later one reads them
	// (#3356).
	PendingDates int
}

// ParsePagination reads the offset and limit query parameters, falling back to
// the defaults for anything missing or unparseable and clamping the page size
// to the maximum.
func ParsePagination(offsetRaw, limitRaw string) (offset, limit int) {
	offset = 0
	if parsed, err := strconv.Atoi(offsetRaw); err == nil && parsed >= 0 {
		offset = parsed
	}
	limit = defaultLimit
	if parsed, err := strconv.Atoi(limitRaw); err == nil && parsed > 0 {
		limit = parsed
	}
	return offset, min(limit, maxLimit)
}

// ParseSort reads the sort query parameter, falling back to SortAdded for
// anything unrecognized.
func ParseSort(raw string) string {
	switch raw {
	case SortName, SortTaken, SortSize:
		return raw
	}
	return SortAdded
}

// ParseAddedWithinDays reads the addedWithinDays query parameter into the
// AddedSince that many days before now. Missing, unparseable or not positive
// is the zero time, which keeps every photo.
func ParseAddedWithinDays(raw string, now time.Time) time.Time {
	days, err := strconv.Atoi(raw)
	if err != nil || days <= 0 {
		return time.Time{}
	}
	return now.AddDate(0, 0, -days)
}

// ErrInvalidTakenRange is a takenFrom or takenTo that is not RFC 3339, or a
// range that ends before it starts.
var ErrInvalidTakenRange = errors.New("takenFrom and takenTo must be RFC 3339 times, takenFrom before takenTo")

// ParseTakenRange reads the takenFrom and takenTo query parameters (#4830).
// Either may be blank, leaving that end open.
func ParseTakenRange(fromRaw, toRaw string) (from, to time.Time, err error) {
	parse := func(raw string) (time.Time, error) {
		if raw == "" {
			return time.Time{}, nil
		}
		at, err := time.Parse(time.RFC3339, raw)
		if err != nil {
			return time.Time{}, fmt.Errorf("%w: %q", ErrInvalidTakenRange, raw)
		}
		return at, nil
	}
	if from, err = parse(fromRaw); err != nil {
		return time.Time{}, time.Time{}, err
	}
	if to, err = parse(toRaw); err != nil {
		return time.Time{}, time.Time{}, err
	}
	if !from.IsZero() && !to.IsZero() && !from.Before(to) {
		return time.Time{}, time.Time{}, ErrInvalidTakenRange
	}
	return from, to, nil
}

// TakenDatesParams names where capture dates are stored.
type TakenDatesParams struct {
	Ctx     context.Context
	Queries db.Querier
}

// TakenDates maps every photo, keyed by device serial and canonical path,
// to the capture date in use: what the photo scan recorded (#2592), with
// every corrected date laid over it (#4174). It is the one place the two
// meet, so the Taken sort, month headers, albums, collections, stacks and
// exports all follow a correction. A photo missing from the map has no
// date, or has not been read yet.
func TakenDates(params TakenDatesParams) (map[DuplicatePhoto]time.Time,

	error) {
	rows, err := params.Queries.ListPhotoTakenAt(params.Ctx)
	if err != nil {
		return nil, fmt.Errorf("list capture dates: %w", err)
	}
	dates := make(map[DuplicatePhoto]time.Time, len(rows))
	for _, row := range rows {
		key := DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}
		dates[key] = row.TakenAt.Time
	}
	edits, err := params.Queries.ListPhotoDateEdits(params.Ctx)
	if err != nil {
		return nil, fmt.Errorf("list corrected capture dates: %w", err)
	}
	for _, row := range edits {
		dates[DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}] = row.TakenAt.Time
	}
	return dates, nil
}

// ParseOrder reads the order query parameter, falling back to OrderDesc for
// anything unrecognized.
func ParseOrder(raw string) string {
	if raw == OrderAsc {
		return OrderAsc
	}
	return OrderDesc
}

// eachLibraryFile calls visit for every file ListPhotos considers, with
// DeviceSerial set: from params.Index when there is one, under its read lock,
// and from a recursive VFS listing otherwise.
func eachLibraryFile(params ListPhotosParams, visit func(vfs.FileInfo)) error {
	if params.Index != nil {
		var serials map[string]bool
		if params.Serial != "" {
			serials = map[string]bool{params.Serial: true}
		}
		params.Index.SearchEach("", serials, func(f indexutil.IndexedFile) bool {
			if storageutil.IsBackupPath(f.RelPath) {
				return true
			}
			visit(vfs.FileInfo{
				Name: f.Name, Path: f.RelPath, Size: f.Size, ModTime: f.ModTime,
				MimeType: vfs.MimeTypeForName(f.Name), DeviceSerial: f.DeviceSerial,
			})
			return true
		})
		return nil
	}
	serialFilter := []string{}
	if params.Serial != "" {
		serialFilter = []string{params.Serial}
	}
	infos, err := vfs.ListDevices(vfs.ListDevicesParams{
		Ctx:      params.Ctx,
		Registry: params.Registry,
		Filter:   &vfs.ListFilter{Recursive: true, SerialFilter: serialFilter},
	})
	if err != nil {
		return err
	}
	for _, fi := range infos {
		if !fi.IsDir && !storageutil.IsBackupPath(fi.Path) {
			fi.DeviceSerial = deviceSerial(fi)
			visit(fi)
		}
	}
	return nil
}

// deviceSerial is the device a listed file is on, read from the namespace that
// listed it, which every namespace reports, and from the file's own device
// fields otherwise.
func deviceSerial(fi vfs.FileInfo) string {
	if serial, ok := vfs.FilesNamespaceSerial(fi.Namespace); ok {
		return serial
	}
	return fi.DeviceSerial
}

// liveVideoKey keys a file by device and its path without the extension,
// lowercased, so a photo finds its Live Photo video whatever case either
// extension is spelled in.
func liveVideoKey(serial, p string) DuplicatePhoto {
	canonical := accessutil.Canonical(p)
	return DuplicatePhoto{DeviceSerial: serial, RelPath: strings.ToLower(strings.TrimSuffix(canonical, path.Ext(canonical)))}
}

// sortPhotos orders photos by sortBy and order, defaulting to newest-first by
// modification time — the fixed order ListPhotos used before #2509 — for a
// zero-value or unrecognized sortBy/order. SortTaken orders by TakenAt,
// standing in the modification time for a photo without one.
func sortPhotos(photos []PhotoSummary, sortBy, order string) {
	ascending := order == OrderAsc
	if sortBy == SortName {
		sort.Slice(photos, func(i, j int) bool {
			ni := strings.ToLower(photos[i].FileName)
			nj := strings.ToLower(photos[j].FileName)
			if ascending {
				return ni < nj
			}
			return ni > nj
		})
		return
	}
	key := func(p PhotoSummary) int64 { return p.MTime }
	switch sortBy {
	case SortTaken:
		key = func(p PhotoSummary) int64 {
			if p.TakenAt != 0 {
				return p.TakenAt
			}
			return p.MTime
		}
	case SortSize:
		key = func(p PhotoSummary) int64 { return p.Size }
	}
	sort.SliceStable(photos, func(i, j int) bool {
		if ascending {
			return key(photos[i]) < key(photos[j])
		}
		return key(photos[i]) > key(photos[j])
	})
}

// ListPhotos returns one page of the photo library, sorted by Sort and Order.
// The library is every image and every video but a Live Photo's companion,
// when IncludeVideos asks for them (#3428). The pictures a PowerPoint import copied into the folder beside its .qslide
// are the presentation's, and are left out, and so is whatever Folders keeps out. Query narrows the page to photos whose file name, caption or tag contains that text, and
// Total counts those matches. AddedSince narrows it the same way to the photos added since then.
//
// With an Index the library is read from memory, so paging through the grid
// no longer walks every device on every request (#2759); without one it is
// walked through the VFS.
func ListPhotos(params ListPhotosParams) (ListPhotosResult, error) {
	if params.Collection == visibilityutil.CollectionPrivate && !params.Visibility.Unlocked() {
		return ListPhotosResult{}, visibilityutil.ErrLocked
	}
	allPhotos, pending, err := sortedLibrary(params)
	if err != nil {
		return ListPhotosResult{}, err
	}

	total := len(allPhotos)
	page := []PhotoSummary{}
	if params.Offset < total {
		page = allPhotos[params.Offset:min(params.Offset+params.Limit, total)]
	}
	if !params.SkipDurations {
		fillDurations(params, page)
	}
	return ListPhotosResult{
		Photos:       page,
		Total:        total,
		Offset:       params.Offset,
		Limit:        params.Limit,
		PendingDates: pending,
	}, nil
}

// sortedLibrary is the whole library ListPhotos pages through, in the order
// it pages it: libraryItems narrowed by Keep, dated under SortTaken, sorted,
// and with each stack's members moved together when params.Stacks asks.
// PhotoTimeline counts the same list, so the months it reports and the pages
// ListPhotos returns can never disagree (#4494). pending is fillTakenDates'
// count of photos still undated.
func sortedLibrary(params ListPhotosParams) (photos []PhotoSummary, pending int, err error) {
	if params.Kind&(MediaKindVideo|MediaKindSlowMotion) != 0 {
		params.IncludeVideos = true
	}
	if photos, err = libraryItems(params, false); err != nil {
		return nil, 0, err
	}
	if params.Keep != nil {
		photos = slices.DeleteFunc(photos, func(p PhotoSummary) bool { return !params.Keep(p) })
	}
	if params.Kind != 0 {
		kindsOf, err := mediaKindsOf(params)
		if err != nil {
			return nil, 0, err
		}
		photos = slices.DeleteFunc(photos, func(p PhotoSummary) bool {
			kinds, _ := kindsOf(p)
			return kinds&params.Kind == 0
		})
	}
	if params.takenRange() {
		if photos, pending, err = keepTakenWithin(params, photos); err != nil {
			return nil, 0, err
		}
	} else if params.Sort == SortTaken && params.Queries != nil {
		if pending, err = fillTakenDates(params, photos); err != nil {
			return nil, 0, err
		}
	}
	sortPhotos(photos, params.Sort, params.Order)
	if params.Stacks {
		if photos, err = stackPhotos(params, photos); err != nil {
			return nil, 0, err
		}
	}
	return photos, pending, nil
}

// libraryItems is every photo, and every video when params.IncludeVideos asks
// for them, that ListPhotos lists, unsorted and unpaged: the files the caller
// can read and that match params.Query, less a Live Photo's companion
// video and the pictures a presentation import copied out of a deck.
// withCompanions keeps a Live Photo's companion video too, as a video of its
// own: it is not listed, but it takes space all the same (#4189).
func libraryItems(params ListPhotosParams, withCompanions bool) ([]PhotoSummary, error) {
	// Every video is seen, to mark the photos that are Live Photos, and every
	// presentation, to leave out the pictures an import copied out of them: a
	// slide's diagrams and icons are not photos.
	liveVideos := map[DuplicatePhoto]bool{}
	livePhotos := map[DuplicatePhoto]bool{}
	slideMedia := map[DuplicatePhoto]bool{}
	var slides []DuplicatePhoto
	var candidates []PhotoSummary
	search, err := SearchText(SearchTextParams{
		Ctx: params.Ctx, Queries: params.Queries,
		UserID: params.Access.Principal().UserID, Query: params.Query,
	})
	if err != nil {
		return nil, err
	}
	err = eachLibraryFile(params, func(fi vfs.FileInfo) {
		serial := fi.DeviceSerial
		isVideo := strings.HasPrefix(fi.MimeType, "video/")
		if isVideo {
			liveVideos[liveVideoKey(serial, fi.Path)] = true
		} else if canHaveLiveVideo(fi.Name) {
			livePhotos[liveVideoKey(serial, fi.Path)] = true
		}
		for _, dir := range pptxutil.MediaDirsOf(fi.Path) {
			slideMedia[DuplicatePhoto{DeviceSerial: serial, RelPath: dir}] = true
		}
		if strings.EqualFold(path.Ext(fi.Path), ".qslide") {
			slides = append(slides, DuplicatePhoto{DeviceSerial: serial, RelPath: fi.Path})
		}
		listed := strings.HasPrefix(fi.MimeType, "image/") || (isVideo && params.IncludeVideos)
		inShared := params.SharedLibrary.Contains(serial, fi.Path)
		if !listed ||
			(params.SharedOnly && !inShared) ||
			!params.Folders.Keeps(serial, fi.Path) ||
			!params.Access.Check(serial, fi.Path, accessutil.Read).Readable ||
			!params.Visibility.InCollection(params.Collection, serial, fi.Path) ||
			!search.Matches(serial, fi.Path) ||
			(!params.AddedSince.IsZero() && fi.ModTime.Before(params.AddedSince)) {
			return
		}
		candidates = append(candidates, PhotoSummary{
			RelPath:  fi.Path,
			FileName: fi.Name,
			Size:     fi.Size,
			MTime:    fi.ModTime.Unix(),
			Serial:   serial,
			IsVideo:  isVideo,

			InSharedLibrary: inShared,
		})
	})
	if err != nil {
		return nil, err
	}
	motionPhotos, err := motionPhotoSet(params)
	if err != nil {
		return nil, err
	}
	projections, err := projectionsOf(params)
	if err != nil {
		return nil, err
	}
	adopted := adoptLegacyDocumentMedia(params.Ctx, params.Registry, slides)
	markerCache := map[DuplicatePhoto]bool{}
	// All three need every file seen first.
	var allPhotos []PhotoSummary
	for _, photo := range candidates {
		dir := DuplicatePhoto{DeviceSerial: photo.Serial, RelPath: path.Dir(photo.RelPath)}
		marked, checked := markerCache[dir]
		if !checked {
			if fsys, fsErr := vfs.FilesFS(params.Registry, photo.Serial); fsErr == nil {
				marked = IsDocumentMedia(params.Ctx, fsys, photo.RelPath)
			}
			markerCache[dir] = marked
		}
		if slideMedia[dir] || adopted[dir] || marked {
			continue
		}
		key := liveVideoKey(photo.Serial, photo.RelPath)
		if photo.IsVideo {
			// A Live Photo's video is part of its photo, not a clip of its own.
			if livePhotos[key] && !withCompanions {
				continue
			}
		} else {
			stored := DuplicatePhoto{DeviceSerial: photo.Serial, RelPath: accessutil.Canonical(photo.RelPath)}
			photo.HasLiveVideo = canHaveLiveVideo(photo.FileName) && (liveVideos[key] || motionPhotos[stored])
			photo.Projection = projections[stored]
		}
		allPhotos = append(allPhotos, photo)
	}
	return allPhotos, nil
}

// mediaKindsOf answers the media kinds of a listed photo or video: what
// [MediaKinds] makes of its name, type and Live Photo flag, with the kinds the
// backfill stored from its headers, and whether those were stored yet.
// Without Queries nothing is stored.
func mediaKindsOf(params ListPhotosParams) (func(PhotoSummary) (MediaKind, bool), error) {
	stored := map[DuplicatePhoto]MediaKind{}
	if params.Queries != nil {
		rows, err := params.Queries.ListPhotoMediaKinds(params.Ctx)
		if err != nil {
			return nil, fmt.Errorf("list media kinds: %w", err)
		}
		for _, row := range rows {
			stored[DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}] = MediaKind(row.MediaKinds)
		}
	}
	return func(p PhotoSummary) (MediaKind, bool) {
		kinds, read := stored[DuplicatePhoto{DeviceSerial: p.Serial, RelPath: accessutil.Canonical(p.RelPath)}]
		walked := MediaKinds(MediaFacts{
			RelPath: p.RelPath, MimeType: vfs.MimeTypeForName(p.FileName), HasLiveVideo: p.HasLiveVideo,
		})
		return kinds | walked, read
	}, nil
}

// stackPhotos marks the stacks among photos and moves each one's members
// together, pick first (#4184).
func stackPhotos(params ListPhotosParams, photos []PhotoSummary) ([]PhotoSummary, error) {
	var signals map[DuplicatePhoto]StackMember
	if params.Queries != nil {
		stored, err := StackSignals(StackSignalsParams{Ctx: params.Ctx, Queries: params.Queries})
		if err != nil {
			return nil, err
		}
		signals = stored
	}
	key := func(p PhotoSummary) DuplicatePhoto {
		return DuplicatePhoto{DeviceSerial: p.Serial, RelPath: accessutil.Canonical(p.RelPath)}
	}
	var members []StackMember
	for _, photo := range photos {
		if photo.IsVideo {
			continue
		}
		member := signals[key(photo)]
		member.Photo = key(photo)
		members = append(members, member)
	}
	stacks := GroupStacks(GroupStacksParams{Members: members}).Stacks
	for i, photo := range photos {
		if info, ok := stacks[key(photo)]; ok {
			photos[i].StackID, photos[i].StackKind = info.ID, info.Kind
		}
	}
	return OrderStacks(photos, key, stacks), nil
}

// motionPhotoSet is every photo recorded as holding an embedded video, empty
// without Queries.
func motionPhotoSet(params ListPhotosParams) (map[DuplicatePhoto]bool, error) {
	if params.Queries == nil {
		return nil, nil
	}
	rows, err := params.Queries.ListMotionPhotos(params.Ctx)
	if err != nil {
		return nil, fmt.Errorf("list motion photos: %w", err)
	}
	set := make(map[DuplicatePhoto]bool, len(rows))
	for _, row := range rows {
		set[DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}] = true
	}
	return set, nil
}

// projectionsOf is the projection of every photo recorded as a panorama or
// a 360 photo, empty without Queries.
func projectionsOf(params ListPhotosParams) (map[DuplicatePhoto]string, error) {
	if params.Queries == nil {
		return nil, nil
	}
	rows, err := params.Queries.ListProjectedPhotos(params.Ctx)
	if err != nil {
		return nil, fmt.Errorf("list projected photos: %w", err)
	}
	kinds := make(map[DuplicatePhoto]string, len(rows))
	for _, row := range rows {
		kinds[DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}] = row.Projection
	}
	return kinds, nil
}

// adoptLegacyDocumentMedia marks the old <stem>_media directories still
// referenced by presentations imported before durable ownership markers.
// References, unlike the deck's current path or name, survive a rename or
// move. A malformed deck or a marker write failure does not break Photos; the
// old name correlation remains as a fallback, and a later listing retries.
func adoptLegacyDocumentMedia(ctx context.Context, registry vfs.Registry, slides []DuplicatePhoto) map[DuplicatePhoto]bool {
	adopted := map[DuplicatePhoto]bool{}
	for _, slide := range slides {
		fsys, err := vfs.FilesFS(registry, slide.DeviceSerial)
		if err != nil {
			continue
		}
		source, err := fsys.Open(ctx, slide.RelPath)
		if err != nil {
			continue
		}
		title, references, readErr := pptxutil.ImageSources(source)
		source.Close()
		if readErr != nil {
			continue
		}
		for _, reference := range references {
			cleaned := path.Clean(strings.TrimLeft(strings.TrimSpace(reference), "/"))
			if cleaned == "." || cleaned == ".." || strings.HasPrefix(cleaned, "../") ||
				strings.HasPrefix(cleaned, "asset:") || strings.HasPrefix(cleaned, "part:") {
				continue
			}
			dir := path.Dir(cleaned)
			if title == "" || !strings.EqualFold(path.Base(dir), title+"_media") {
				continue
			}
			if info, statErr := fsys.Stat(ctx, cleaned); statErr != nil || info.IsDir {
				continue
			}
			key := DuplicatePhoto{DeviceSerial: slide.DeviceSerial, RelPath: dir}
			adopted[key] = true
			if err := MarkDocumentMedia(ctx, fsys, dir); err != nil {
				log.Printf("quark: photos: could not adopt document media %q (serial=%q): %v", dir, slide.DeviceSerial, err)
			}
		}
	}
	return adopted
}

// legacyDocumentSlides finds presentations for the duplicates path, which
// normally reads only hash rows and would otherwise never trigger adoption.
func legacyDocumentSlides(ctx context.Context, registry vfs.Registry) []DuplicatePhoto {
	infos, err := vfs.ListDevices(vfs.ListDevicesParams{
		Ctx: ctx, Registry: registry, Filter: &vfs.ListFilter{Recursive: true},
	})
	if err != nil {
		return nil
	}
	var slides []DuplicatePhoto
	for _, info := range infos {
		if !info.IsDir && !storageutil.IsBackupPath(info.Path) && strings.EqualFold(path.Ext(info.Path), ".qslide") {
			slides = append(slides, DuplicatePhoto{DeviceSerial: deviceSerial(info), RelPath: info.Path})
		}
	}
	return slides
}

// takenDatesPerList caps the EXIF headers one SortTaken listing reads, so a
// library copied in all at once is dated over a few listings rather than
// holding up the first one.
var takenDatesPerList = 200

// fillTakenDates sets TakenAt on every photo whose capture date is known, and
// reads the EXIF of up to takenDatesPerList photos never read before, newest
// first, recording what it finds (#3356). Until now a photo was dated only
// when its thumbnail rendered or the startup backfill reached it, so a fresh
// upload listed under its upload date. It returns how many photos are left
// unread. A photo that cannot be read is logged and not counted: the next
// listing tries it again, but a client waiting on the count never waits on a
// file that will not open.
func fillTakenDates(params ListPhotosParams, photos []PhotoSummary) (int, error) {
	taken, err := TakenDates(TakenDatesParams{Ctx: params.Ctx, Queries: params.Queries})
	if err != nil {
		return 0, err
	}
	states, err := params.Queries.ListPhotoHashStates(params.Ctx)
	if err != nil {
		return 0, fmt.Errorf("list photo hashes: %w", err)
	}
	stored := make(map[DuplicatePhoto]bool, len(states))
	checked := make(map[DuplicatePhoto]bool, len(states))
	for _, row := range states {
		key := DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}
		stored[key] = true
		checked[key] = row.TakenChecked
	}

	var unread []int
	for i, photo := range photos {
		// A video has no EXIF to read, and sorts by its date added unless it
		// is an ASF or AVI file, whose header carries a recorded date
		// (#6089).
		if photo.IsVideo && !videos.IsLegacyContainer(photo.RelPath) {
			continue
		}
		key := DuplicatePhoto{DeviceSerial: photo.Serial, RelPath: accessutil.Canonical(photo.RelPath)}
		if t, ok := taken[key]; ok {
			photos[i].TakenAt = t.Unix()
		} else if !checked[key] && !storageutil.IsTrashPath(key.RelPath) && !storageutil.IsBackupPath(key.RelPath) {
			unread = append(unread, i)
		}
	}
	// The newest are the likeliest to be what was just uploaded.
	sort.SliceStable(unread, func(a, b int) bool { return photos[unread[a]].MTime > photos[unread[b]].MTime })

	for n, i := range unread {
		if n == takenDatesPerList {
			return len(unread) - n, nil
		}
		if err := params.Ctx.Err(); err != nil {
			return 0, err
		}
		key := DuplicatePhoto{DeviceSerial: photos[i].Serial, RelPath: accessutil.Canonical(photos[i].RelPath)}
		at, err := recordTakenAt(params, key, stored[key])
		if err != nil {
			log.Printf("[photos] read capture date of %q (serial=%q): %v", key.RelPath, key.DeviceSerial, err)
			continue
		}
		if at.Valid {
			photos[i].TakenAt = at.Time.Unix()
		}
	}
	return 0, nil
}

// keepTakenWithin keeps the photos taken within params.TakenFrom and
// params.TakenTo, setting TakenAt on each, and counts the photos left out
// because their capture date has not been read yet (#4830). It reads only the
// dates already recorded, so asking about a span never opens a file; the
// photo index pass and Taken-sorted listings date the rest, and a later ask
// finds them. A video with no recorded date stored counts by its date added.
// Without Queries no photo is dated, so only videos can match.
func keepTakenWithin(params ListPhotosParams, photos []PhotoSummary) ([]PhotoSummary, int, error) {
	taken := map[DuplicatePhoto]time.Time{}
	checked := map[DuplicatePhoto]bool{}
	if params.Queries != nil {
		var err error
		if taken, err = TakenDates(TakenDatesParams{Ctx: params.Ctx, Queries: params.Queries}); err != nil {
			return nil, 0, err
		}
		states, err := params.Queries.ListPhotoHashStates(params.Ctx)
		if err != nil {
			return nil, 0, fmt.Errorf("list photo hashes: %w", err)
		}
		for _, row := range states {
			checked[DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}] = row.TakenChecked
		}
	}
	pending := 0
	kept := photos[:0]
	for _, photo := range photos {
		key := DuplicatePhoto{DeviceSerial: photo.Serial, RelPath: accessutil.Canonical(photo.RelPath)}
		at, ok := taken[key]
		switch {
		case ok:
		case photo.IsVideo:
			at = time.Unix(photo.MTime, 0)
		default:
			if !checked[key] {
				pending++
			}
			continue
		}
		if (!params.TakenFrom.IsZero() && at.Before(params.TakenFrom)) || (!params.TakenTo.IsZero() && !at.Before(params.TakenTo)) {
			continue
		}
		photo.TakenAt = at.Unix()
		kept = append(kept, photo)
	}
	return kept, pending, nil
}

// recordTakenAt reads one photo's capture date and GPS position through its
// device's namespace and stores them, on the photo's row when it has one and
// on a new row of its own otherwise. A new row holds no hashes; BackfillHashes fills them in, as
// it does for any photo missing them, and so too when a thumbnail stored this
// photo's hashes between the listing's read of the rows and this write.
func recordTakenAt(params ListPhotosParams, photo DuplicatePhoto, stored bool) (sql.NullTime, error) {
	fsys, err := vfs.FilesFS(params.Registry, photo.DeviceSerial)
	if err != nil {
		return sql.NullTime{}, err
	}
	f, err := fsys.Open(params.Ctx, photo.RelPath)
	if err != nil {
		return sql.NullTime{}, err
	}
	defer f.Close()
	facts, err := readExifFacts(f, photo.RelPath)
	if err != nil {
		return sql.NullTime{}, err
	}
	if stored {
		err = params.Queries.SetPhotoTakenAt(params.Ctx, facts.setParams(photo))
	} else {
		err = params.Queries.UpsertPhotoHash(params.Ctx, db.UpsertPhotoHashParams{
			DeviceSerial: photo.DeviceSerial, RelPath: photo.RelPath,
			TakenAt: facts.takenAt, Latitude: facts.latitude, Longitude: facts.longitude,
			TakenChecked: true, Projection: sql.NullString{String: facts.projection, Valid: true},
			MediaKinds: sql.NullInt64{Int64: int64(facts.kinds), Valid: true},
			Width:      sql.NullInt64{Int64: int64(facts.width), Valid: true},
			Height:     sql.NullInt64{Int64: int64(facts.height), Valid: true},
		})
	}
	if err != nil {
		return sql.NullTime{}, fmt.Errorf("store capture date: %w", err)
	}
	return facts.takenAt, nil
}

// fillDurations sets DurationMs on every video in page, read from its headers
// through its device's namespace. Only the page is probed, so a listing costs
// a few header reads per video it returns rather than one per video in the
// library. A video that cannot be read is logged and keeps a zero duration:
// it is still listed, and the viewer reports why it will not play.
func fillDurations(params ListPhotosParams, page []PhotoSummary) {
	for i, item := range page {
		if !item.IsVideo || params.Ctx.Err() != nil {
			continue
		}
		duration, err := probeDuration(params, item)
		if err != nil {
			log.Printf("[photos] read duration of %q (serial=%q): %v", item.RelPath, item.Serial, err)
			continue
		}
		page[i].DurationMs = duration.Milliseconds()
	}
}

// probeDuration reads one video's length from its headers, an ASF or AVI
// file's included (#6089).
func probeDuration(params ListPhotosParams, item PhotoSummary) (time.Duration, error) {
	fsys, err := vfs.FilesFS(params.Registry, item.Serial)
	if err != nil {
		return 0, err
	}
	src, err := videos.OpenSource(params.Ctx, videos.OpenSourceParams{FS: fsys, Path: item.RelPath})
	if err != nil {
		return 0, err
	}
	defer src.Close()
	info, err := videos.ProbeHeaders(params.Ctx, src)
	if err != nil {
		return 0, err
	}
	return info.Duration, nil
}

// MaxUTCOffsetMinutes bounds the UTC offset PhotoTimeline cuts months in: no
// time zone is further than 14 hours from UTC.
const MaxUTCOffsetMinutes = 14 * 60

// ErrTimelineNeedsDateSort is PhotoTimeline's answer under a sort that does
// not order by a date, whose months would split nothing meaningful.
var ErrTimelineNeedsDateSort = errors.New("a timeline needs sort=added or sort=taken")

// ErrInvalidUTCOffset is PhotoTimeline's answer to an offset further from
// UTC than any time zone.
var ErrInvalidUTCOffset = errors.New("utcOffset must be minutes east of UTC, within 14 hours")

// TimelineMonth is one month of the library's timeline: a calendar month and
// how many of the library's photos, in a row, fall in it.
type TimelineMonth struct {
	Year  int `json:"year"`
	Month int `json:"month"`
	Count int `json:"count"`
}

// PhotoTimelineParams names the library to count and the calendar to count
// it in.
type PhotoTimelineParams struct {
	// Library is the listing the timeline counts, exactly as ListPhotos
	// would list it. Its Offset and Limit are ignored: the timeline covers
	// every page.
	Library ListPhotosParams
	// UTCOffsetMinutes is the reader's offset east of UTC, so a photo taken
	// late on the 31st falls in the month the reader saw it in.
	UTCOffsetMinutes int
}

// PhotoTimelineResult is the library's months in the order ListPhotos pages
// them, and how many photos that is.
type PhotoTimelineResult struct {
	// Months is one entry per run of photos in the same month, in the sort's
	// order. Under a date sort each month comes once.
	Months []TimelineMonth
	// Total is the sum of the counts, and ListPhotos' Total for the same
	// library.
	Total int
	// PendingDates is ListPhotos' count of photos still undated under
	// SortTaken (#3356): until it is zero they count under their date added.
	PendingDates int
}

// PhotoTimeline counts the library's photos per month, in the order
// ListPhotos pages them (#4494), so a client can draw a scrubber over the
// whole library and fetch only the page that holds the month it jumps to.
//
// It reads the same sorted list as ListPhotos, so the photo at a given offset
// falls in the month the counts place it in. A photo is in the month of the
// date its sort orders by: its capture date under SortTaken, where known, and
// its date added otherwise. A stack's members, which the listing keeps
// together, all count in the month of the first of them, so a burst taken
// across midnight on the last of a month never splits its month in two.
func PhotoTimeline(params PhotoTimelineParams) (PhotoTimelineResult, error) {
	library := params.Library
	if library.Sort != SortAdded && library.Sort != SortTaken {
		return PhotoTimelineResult{}, ErrTimelineNeedsDateSort
	}
	if params.UTCOffsetMinutes < -MaxUTCOffsetMinutes || params.UTCOffsetMinutes > MaxUTCOffsetMinutes {
		return PhotoTimelineResult{}, ErrInvalidUTCOffset
	}
	if library.Collection == visibilityutil.CollectionPrivate && !library.Visibility.Unlocked() {
		return PhotoTimelineResult{}, visibilityutil.ErrLocked
	}
	photos, pending, err := sortedLibrary(library)
	if err != nil {
		return PhotoTimelineResult{}, err
	}

	zone := time.FixedZone("", params.UTCOffsetMinutes*60)
	months := []TimelineMonth{}
	var stackID string
	for _, photo := range photos {
		last := len(months) - 1
		if photo.StackID != "" && photo.StackID == stackID {
			months[last].Count++
			continue
		}
		stackID = photo.StackID
		at := photo.MTime
		if library.Sort == SortTaken && photo.TakenAt != 0 {
			at = photo.TakenAt
		}
		date := time.Unix(at, 0).In(zone)
		if last >= 0 && months[last].Year == date.Year() && months[last].Month == int(date.Month()) {
			months[last].Count++
			continue
		}
		months = append(months, TimelineMonth{Year: date.Year(), Month: int(date.Month()), Count: 1})
	}
	return PhotoTimelineResult{Months: months, Total: len(photos), PendingDates: pending}, nil
}

// NameMatches reports whether fileName contains query, ignoring case.
// A blank query matches every name, so a listing that was not searched stays
// the whole library. The match is the file's own name, not a directory on
// its path.
func NameMatches(fileName, query string) bool {
	query = strings.TrimSpace(query)
	if query == "" {
		return true
	}
	return strings.Contains(strings.ToLower(fileName), strings.ToLower(query))
}

// The kinds of stack the grid shows as one tile (#4184).
const (
	// StackKindRaw is a camera's RAW+JPEG pair: the same picture saved twice.
	StackKindRaw = "raw"
	// StackKindBurst is a run of frames taken within a second of each other
	// that look alike. A burst shot in RAW+JPEG is a burst.
	StackKindBurst = "burst"
)

// burstGap is the most time between two frames of one burst. Capture dates
// are often stored to the second, so frames a few hundred milliseconds apart
// can read a whole second apart.
const burstGap = time.Second

// burstThreshold is the Hamming distance under which two frames' dHashes look
// alike enough to be one burst: tighter than the duplicates page's default,
// since time already narrowed the candidates and two different photos taken
// a second apart must stay apart.
const burstThreshold = 8

// StackMember is one photo the grouping looks at, with the metadata it groups
// by. Videos are not members: a stack is of stills.
type StackMember struct {
	// Photo is the device serial and canonical path.
	Photo DuplicatePhoto
	// TakenAt is the EXIF capture date, zero when unknown. A photo without
	// one can still be half of a RAW+JPEG pair, but never a burst frame.
	TakenAt time.Time
	// DHash is the stored perceptual hash in hex, empty when unknown.
	DHash string
}

// StackInfo is where a photo stands in its stack.
type StackInfo struct {
	// ID names the stack: its first member's serial and path, joined by a
	// colon. It stays the same however the grid is sorted, so a client can
	// remember a stack it was told to unstack or the pick it chose.
	ID string
	// Kind is StackKindRaw or StackKindBurst.
	Kind string
	// Rank orders the stack's members, 0 for the photo its tile shows by
	// default: the first frame of a burst, the JPEG of a pair.
	Rank int
}

// GroupStacksParams is the photos to group.
type GroupStacksParams struct {
	Members []StackMember
}

// GroupStacksResult maps every photo in a stack of two or more to its place
// in it. A photo in no stack is absent.
type GroupStacksResult struct {
	Stacks map[DuplicatePhoto]StackInfo
}

// GroupStacks finds the RAW+JPEG pairs and bursts among Members (#4184), from
// metadata alone. A pair is a RAW file and a JPEG or HEIC in the same folder
// with the same name but for the extension. A burst is a run of photos in the
// same folder, each taken within burstGap of one before it and with a dHash
// within burstThreshold bits of that one's. Pairs and bursts that share a
// photo are one stack.
func GroupStacks(params GroupStacksParams) GroupStacksResult {
	members := params.Members
	parent := make([]int, len(members))
	for i := range parent {
		parent[i] = i
	}
	var find func(int) int
	find = func(i int) int {
		if parent[i] != i {
			parent[i] = find(parent[i])
		}
		return parent[i]
	}
	burst := map[int]bool{}
	union := func(a, b int, isBurst bool) {
		ra, rb := find(a), find(b)
		if ra != rb {
			parent[rb] = ra
			burst[ra] = burst[ra] || burst[rb]
		}
		if isBurst {
			burst[ra] = true
		}
	}

	// RAW+JPEG pairs: the same path but for the extension.
	pairs := map[DuplicatePhoto][]int{}
	for i, m := range members {
		if IsRawFile(m.Photo.RelPath) || canHaveLiveVideo(m.Photo.RelPath) {
			key := liveVideoKey(m.Photo.DeviceSerial, m.Photo.RelPath)
			pairs[key] = append(pairs[key], i)
		}
	}
	for _, group := range pairs {
		if slices.ContainsFunc(group, func(i int) bool { return IsRawFile(members[i].Photo.RelPath) }) &&
			slices.ContainsFunc(group, func(i int) bool { return !IsRawFile(members[i].Photo.RelPath) }) {
			for _, i := range group[1:] {
				union(group[0], i, false)
			}
		}
	}

	// Bursts: per folder, in capture order, each frame against the frames
	// taken up to burstGap before it. Looking back past the one just before
	// lets a burst shot in RAW+JPEG link JPEG to JPEG even when a RAW's hash,
	// made from its converted preview, sits a little further off.
	folders := map[DuplicatePhoto][]int{}
	for i, m := range members {
		if !m.TakenAt.IsZero() && m.DHash != "" {
			key := DuplicatePhoto{DeviceSerial: m.Photo.DeviceSerial, RelPath: strings.ToLower(path.Dir(m.Photo.RelPath))}
			folders[key] = append(folders[key], i)
		}
	}
	for _, frames := range folders {
		slices.SortFunc(frames, func(a, b int) int { return compareMembers(members[a], members[b]) })
		for n, b := range frames {
			for k := n - 1; k >= 0; k-- {
				a := frames[k]
				if members[b].TakenAt.Sub(members[a].TakenAt) > burstGap {
					break
				}
				if find(a) != find(b) && nearDuplicateHex(members[a].DHash, members[b].DHash, burstThreshold) {
					union(a, b, true)
				}
			}
		}
	}

	stacks := map[int][]int{}
	for i := range members {
		root := find(i)
		stacks[root] = append(stacks[root], i)
	}
	result := map[DuplicatePhoto]StackInfo{}
	for root, group := range stacks {
		if len(group) < 2 {
			continue
		}
		slices.SortFunc(group, func(a, b int) int { return compareMembers(members[a], members[b]) })
		// The pick leads: the first frame that is not a RAW, so a pair shows
		// its JPEG and a RAW+JPEG burst its first JPEG.
		if pick := slices.IndexFunc(group, func(i int) bool { return !IsRawFile(members[i].Photo.RelPath) }); pick > 0 {
			group = append([]int{group[pick]}, slices.Delete(slices.Clone(group), pick, pick+1)...)
		}
		first := slices.MinFunc(group, func(a, b int) int {
			return cmp.Compare(members[a].Photo.RelPath, members[b].Photo.RelPath)
		})
		kind := StackKindRaw
		if burst[root] {
			kind = StackKindBurst
		}
		id := members[first].Photo.DeviceSerial + ":" + members[first].Photo.RelPath
		for rank, i := range group {
			result[members[i].Photo] = StackInfo{ID: id, Kind: kind, Rank: rank}
		}
	}
	return GroupStacksResult{Stacks: result}
}

// compareMembers orders photos by capture date, an unknown one last, then by
// path.
func compareMembers(a, b StackMember) int {
	if a.TakenAt.IsZero() != b.TakenAt.IsZero() {
		if a.TakenAt.IsZero() {
			return 1
		}
		return -1
	}
	if c := a.TakenAt.Compare(b.TakenAt); c != 0 {
		return c
	}
	return cmp.Compare(a.Photo.RelPath, b.Photo.RelPath)
}

// StackSignalsParams names where the grouping's metadata is stored.
type StackSignalsParams struct {
	Ctx     context.Context
	Queries db.Querier
}

// StackSignalsResult is the capture date and dHash stored for every photo
// that has either, keyed by serial and canonical path.

// StackSignals reads the capture dates and dHashes the photo scan stored
// (#4184). It reads nothing from the photos themselves.
func StackSignals(params StackSignalsParams) (map[DuplicatePhoto]StackMember,
	error) {
	taken, err := TakenDates(TakenDatesParams(params))
	if err != nil {
		return nil, err
	}
	states, err := params.Queries.ListPhotoHashStates(params.Ctx)
	if err != nil {
		return nil, fmt.Errorf("list photo hashes: %w", err)
	}
	signals := make(map[DuplicatePhoto]StackMember, len(states))
	for _, row := range states {
		key := DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}
		signals[key] = StackMember{Photo: key, TakenAt: taken[key], DHash: row.Dhash.String}
	}
	return signals, nil
}

// OrderStacks moves every stack's members together, at the place its
// highest-ordered member holds in items, pick first and the rest in rank
// order (#4184). Everything else keeps its order. So a grid that pages
// through items finds a stack in one run, which a page break can only cut
// in two, and the client draws the run as one tile.
func OrderStacks[T any](items []T, key func(T) DuplicatePhoto, stacks map[DuplicatePhoto]StackInfo) []T {
	if len(stacks) == 0 {
		return items
	}
	members := map[string][]T{}
	for _, item := range items {
		if info, ok := stacks[key(item)]; ok {
			members[info.ID] = append(members[info.ID], item)
		}
	}
	ordered := make([]T, 0, len(items))
	for _, item := range items {
		info, ok := stacks[key(item)]
		if !ok {
			ordered = append(ordered, item)
			continue
		}
		run, pending := members[info.ID]
		if !pending {
			continue
		}
		delete(members, info.ID)
		slices.SortStableFunc(run, func(a, b T) int { return cmp.Compare(stacks[key(a)].Rank, stacks[key(b)].Rank) })
		ordered = append(ordered, run...)
	}
	return ordered
}

// MediaUsage is how much space photos and videos take on one drive.
type MediaUsage struct {
	// Serial names the drive, empty for the internal one.
	Serial     string `json:"serial"`
	PhotoBytes int64  `json:"photoBytes"`
	PhotoCount int    `json:"photoCount"`
	VideoBytes int64  `json:"videoBytes"`
	VideoCount int    `json:"videoCount"`
}

// AccountMediaUsage is the space photos and videos take in the folders one
// account or group owns, drive by drive.
type AccountMediaUsage struct {
	// Name is the account or group that owns the folders, empty for folders
	// nobody owns, which only an admin can reach.
	Name   string       `json:"name"`
	Drives []MediaUsage `json:"drives"`
}

// TrashUsage is how much one drive's trash holds, counting only what the
// caller can see in it.
type TrashUsage struct {
	Serial string `json:"serial"`
	Bytes  int64  `json:"bytes"`
	Count  int    `json:"count"`
}

// StorageUsageParams asks where a caller's photo and video space went.
type StorageUsageParams struct {
	Ctx context.Context
	// Registry lists through the VFS, one namespace per device, and reads
	// each device's trash.
	Registry vfs.Registry
	// Access counts only the files the caller can read. An admin's access
	// also splits the totals by owner.
	Access accessutil.Access
	// Queries reads which photos hold an embedded video, and, for an admin,
	// who owns each folder. Nil leaves Accounts empty.
	Queries db.Querier
	// Index answers from memory when one has been built; nil walks the VFS.
	Index *indexutil.FileIndex
}

// StorageUsageResult is where the space went.
type StorageUsageResult struct {
	// Drives totals what the caller can read, one entry per drive holding
	// any, ordered by serial so the internal drive comes first.
	Drives []MediaUsage
	// Accounts splits the same files by the owner of the folder each sits
	// in, for an admin only (#4189). Ordered by name, nobody's last.
	Accounts []AccountMediaUsage
	// Trash is what the caller can see in each drive's trash, one entry per
	// drive whose trash holds any. Like Drives, never nil.
	Trash []TrashUsage
}

// StorageUsage totals the space photos and videos take, for the Photos
// storage view (#4189). "Photos" is what ListPhotos lists; "videos" is every
// video in the same folders, a Live Photo's companion included, since it takes
// space even though it is not listed on its own. The trash is counted apart.
func StorageUsage(params StorageUsageParams) (StorageUsageResult, error) {
	items, err := libraryItems(ListPhotosParams{
		Ctx:           params.Ctx,
		Registry:      params.Registry,
		Access:        params.Access,
		Queries:       params.Queries,
		Index:         params.Index,
		IncludeVideos: true,
	}, true)
	if err != nil {
		return StorageUsageResult{}, err
	}

	result := StorageUsageResult{Drives: tallyMedia(items)}
	if params.Access.Principal().IsAdmin && params.Queries != nil {
		result.Accounts, err = usageByOwner(params.Ctx, params.Queries, items)
		if err != nil {
			return StorageUsageResult{}, err
		}
	}
	result.Trash, err = trashUsage(params)
	if err != nil {
		return StorageUsageResult{}, err
	}
	return result, nil
}

// tallyMedia sums items drive by drive, ordered by serial.
func tallyMedia(items []PhotoSummary) []MediaUsage {
	bySerial := map[string]*MediaUsage{}
	for _, item := range items {
		usage, ok := bySerial[item.Serial]
		if !ok {
			usage = &MediaUsage{Serial: item.Serial}
			bySerial[item.Serial] = usage
		}
		if item.IsVideo {
			usage.VideoBytes += item.Size
			usage.VideoCount++
		} else {
			usage.PhotoBytes += item.Size
			usage.PhotoCount++
		}
	}
	drives := make([]MediaUsage, 0, len(bySerial))
	for _, usage := range bySerial {
		drives = append(drives, *usage)
	}
	sort.Slice(drives, func(i, j int) bool { return drives[i].Serial < drives[j].Serial })
	return drives
}

// usageByOwner splits items by the owner of the folder each sits in: the
// owner row nearest it on the folder or any folder holding it, the earliest
// grant when a folder has two. Who can read a file plays no part.
func usageByOwner(ctx context.Context, queries db.Querier, items []PhotoSummary) ([]AccountMediaUsage, error) {
	rows, err := queries.ListPathOwners(ctx)
	if err != nil {
		return nil, fmt.Errorf("list path owners: %w", err)
	}
	owners := map[DuplicatePhoto]string{}
	for _, row := range rows {
		key := DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}
		if _, seen := owners[key]; !seen {
			owners[key] = row.Name
		}
	}

	byOwner := map[string][]PhotoSummary{}
	for _, item := range items {
		owner := folderOwner(owners, item.Serial, item.RelPath)
		byOwner[owner] = append(byOwner[owner], item)
	}
	accounts := make([]AccountMediaUsage, 0, len(byOwner))
	for name, owned := range byOwner {
		accounts = append(accounts, AccountMediaUsage{Name: name, Drives: tallyMedia(owned)})
	}
	sort.Slice(accounts, func(i, j int) bool {
		a, b := accounts[i].Name, accounts[j].Name
		if (a == "") != (b == "") {
			return b == ""
		}
		return a < b
	})
	return accounts, nil
}

// folderOwner is the owner of the folder holding relPath, read from the
// nearest folder up the tree that has an owner row, and empty when none does.
func folderOwner(owners map[DuplicatePhoto]string, serial, relPath string) string {
	dir := path.Dir(accessutil.Canonical(relPath))
	for {
		if dir == "." || dir == "/" {
			dir = ""
		}
		if name, ok := owners[DuplicatePhoto{DeviceSerial: serial, RelPath: dir}]; ok {
			return name
		}
		if dir == "" {
			return ""
		}
		dir = path.Dir(dir)
	}
}

// trashUsage totals what the caller can see in each device's trash. A
// namespace without a trash is skipped.
func trashUsage(params StorageUsageParams) ([]TrashUsage, error) {
	var serials []string
	for serial := range vfs.FilesNamespaces(params.Registry) {
		serials = append(serials, serial)
	}
	sort.Strings(serials)

	usage := []TrashUsage{}
	for _, serial := range serials {
		listed, err := trash.List(trash.ListParams{Device: trash.Device{
			Ctx: params.Ctx, Registry: params.Registry, Serial: serial,
		}})
		if errors.Is(err, trash.ErrNoTrash) {
			continue
		}
		if err != nil {
			return nil, fmt.Errorf("list trash (serial=%q): %w", serial, err)
		}
		visible := accessutil.VisibleTrash(accessutil.VisibleTrashParams{
			Access: params.Access, DeviceSerial: serial, Items: listed.Items,
		})
		total := TrashUsage{Serial: serial, Count: len(visible.Items)}
		for _, item := range visible.Items {
			total.Bytes += item.Size
		}
		if total.Count > 0 {
			usage = append(usage, total)
		}
	}
	return usage, nil
}

// Reasons a photo could not be indexed, reported in [IndexFailure.Reason].
const (
	// IndexFailureUndecodable is a photo no decoder here can read, so it has
	// a content hash but no perceptual one.
	IndexFailureUndecodable = "undecodable"
	// IndexFailureMissingConverter is a camera RAW photo with no embedded
	// preview, on a device with no RAW converter (dcraw or exiftool) installed.
	IndexFailureMissingConverter = "missing_converter"
	// IndexFailureTooLarge is an image whose header claims more than
	// [MaxDecodePixels] pixels.
	IndexFailureTooLarge = "too_large"
	// IndexFailureUnreadable is a photo that could not be opened, read, or
	// stored at all.
	IndexFailureUnreadable = "unreadable"
)

// MaxIndexFailures is the most failed photos [IndexStatusResult.Failures]
// lists. [IndexStatusResult.Failed] still counts every one.
const MaxIndexFailures = 500

// indexProgressInterval is the least time between two progress events.
const indexProgressInterval = 2 * time.Second

// IndexControl is the photo library index pass's in-memory state: whether it
// is running or paused, what it has counted, and what failed (#3556). The
// server keeps one on its dependency graph; [BackfillHashes] reports into it
// and waits on it between photos, and the status, pause and resume routes
// read and change it. Nothing here is stored: a restart forgets a pause, and
// the next pass skips what is already indexed.
type IndexControl struct {
	mu sync.Mutex
	// resumed is closed when a pause ends; nil while not paused.
	resumed      chan struct{}
	running      bool
	status       IndexStatusResult
	lastProgress time.Time
}

// NewIndexControl returns an index control that is idle and not paused.
func NewIndexControl() *IndexControl {
	return &IndexControl{}
}

// IndexFailure is one photo the index pass could not fully read.
type IndexFailure struct {
	Serial  string `json:"serial"`
	RelPath string `json:"relPath"`
	// Reason is one of the IndexFailure* constants.
	Reason string `json:"reason"`
}

// IndexStatusParams names the index control to report.
type IndexStatusParams struct {
	// Control is the server's index control. Nil reports an idle, empty index.
	Control *IndexControl
}

// IndexStatusResult is the photo library index's state on this device.
type IndexStatusResult struct {
	// Total is the photos in the library when the pass last listed it.
	Total int `json:"total"`
	// Hashed is the photos with both a perceptual and a content hash, which
	// duplicate detection needs.
	Hashed int `json:"hashed"`
	// DatesRead is the photos whose capture date has been read.
	DatesRead int `json:"datesRead"`
	// Failed is the photos the current or last pass could not fully read.
	Failed int `json:"failed"`
	// Failures lists the first [MaxIndexFailures] of them.
	Failures []IndexFailure `json:"failures"`
	// LastRunAt is when a pass last finished, nil if none has since start.
	LastRunAt *time.Time `json:"lastRunAt"`
	// Running is whether a pass is under way, paused or not.
	Running bool `json:"running"`
	// Paused is whether the pass is held, or will hold when it starts.
	Paused bool `json:"paused"`
}

// PauseIndexParams names the index control to pause.
type PauseIndexParams struct {
	Control *IndexControl
	// EventBus, when set, hears photo_index_changed.
	EventBus *eventbus.Bus
}

// ResumeIndexParams names the index control to resume.
type ResumeIndexParams struct {
	Control *IndexControl
	// EventBus, when set, hears photo_index_changed.
	EventBus *eventbus.Bus
}

// ErrNoIndexControl reports a pause or resume with no index control to act on.
var ErrNoIndexControl = errors.New("photo index control is not available")

// IndexStatus reports the photo library index: what it holds, what failed,
// and whether its pass is running or paused.
func IndexStatus(params IndexStatusParams) (IndexStatusResult, error) {
	if params.Control == nil {
		return IndexStatusResult{Failures: []IndexFailure{}}, nil
	}
	return params.Control.snapshot(), nil
}

// PauseIndex holds the index pass before its next photo, or before its first
// if it has not started. The photo being read finishes first. Pausing a
// paused pass changes nothing.
func PauseIndex(params PauseIndexParams) (IndexStatusResult, error) {
	c := params.Control
	if c == nil {
		return IndexStatusResult{}, ErrNoIndexControl
	}
	c.mu.Lock()
	if c.resumed == nil {
		c.resumed = make(chan struct{})
	}
	c.mu.Unlock()
	publishIndexChanged(params.EventBus)
	return c.snapshot(), nil
}

// ResumeIndex lets a paused index pass carry on from the photo it stopped
// before. Resuming a pass that is not paused changes nothing.
func ResumeIndex(params ResumeIndexParams) (IndexStatusResult, error) {
	c := params.Control
	if c == nil {
		return IndexStatusResult{}, ErrNoIndexControl
	}
	c.mu.Lock()
	if c.resumed != nil {
		close(c.resumed)
		c.resumed = nil
	}
	c.mu.Unlock()
	publishIndexChanged(params.EventBus)
	return c.snapshot(), nil
}

// publishIndexChanged tells open clients to fetch the index status again.
func publishIndexChanged(bus *eventbus.Bus) {
	if bus != nil {
		bus.Publish(eventbus.Event{Kind: eventbus.EventPhotoIndexChanged})
	}
}

func (c *IndexControl) snapshot() IndexStatusResult {
	c.mu.Lock()
	defer c.mu.Unlock()
	s := c.status
	s.Failures = append([]IndexFailure{}, c.status.Failures...)
	s.Running = c.running
	s.Paused = c.resumed != nil
	return s
}

// begin starts a pass over a library of total photos, hashed and dated of
// which are already indexed, forgetting the last pass's failures.
func (c *IndexControl) begin(total, hashed, dated int) {
	if c == nil {
		return
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	c.running = true
	c.lastProgress = time.Now()
	c.status.Total, c.status.Hashed, c.status.DatesRead = total, hashed, dated
	c.status.Failed, c.status.Failures = 0, nil
}

// indexed counts a photo newly hashed and newly dated, and reports whether
// enough time has passed since the last progress event for another.
func (c *IndexControl) indexed(hashed, dated bool) bool {
	if c == nil {
		return false
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if hashed {
		c.status.Hashed++
	}
	if dated {
		c.status.DatesRead++
	}
	return c.progressDue()
}

// failed counts a photo the pass could not fully read, and reports whether a
// progress event is due.
func (c *IndexControl) failed(f IndexFailure) bool {
	if c == nil {
		return false
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	c.status.Failed++
	if len(c.status.Failures) < MaxIndexFailures {
		c.status.Failures = append(c.status.Failures, f)
	}
	return c.progressDue()
}

// progressDue reports whether a progress event is due, and if so starts the
// next interval. c.mu is held.
func (c *IndexControl) progressDue() bool {
	if time.Since(c.lastProgress) < indexProgressInterval {
		return false
	}
	c.lastProgress = time.Now()
	return true
}

// finish ends the pass. A pass that ran to the end records its finish time;
// one stopped early by its context does not.
func (c *IndexControl) finish(completed bool) {
	if c == nil {
		return
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	c.running = false
	if completed {
		now := time.Now()
		c.status.LastRunAt = &now
	}
}

// waitWhilePaused returns once the pass is not paused, or with ctx's error
// when ctx ends first. It holds no IO slot while it waits.
func (c *IndexControl) waitWhilePaused(ctx context.Context) error {
	if c == nil {
		return ctx.Err()
	}
	for {
		c.mu.Lock()
		resumed := c.resumed
		c.mu.Unlock()
		if resumed == nil {
			return ctx.Err()
		}
		select {
		case <-resumed:
		case <-ctx.Done():
			return ctx.Err()
		}
	}
}

// BackfillHashesParams points the backfill at the photo library.
type BackfillHashesParams struct {
	Ctx     context.Context
	Queries db.Querier
	// Registry enumerates the library the way [ListPhotos] does, and each
	// photo is read through its device's namespace in it.
	Registry vfs.Registry
	// IOSemaphore, when set, is held while each photo is read. Photos are
	// read one at a time, so the pass takes at most one slot from requests.
	IOSemaphore *iosemutil.Semaphore
	// Control, when set, hears what the pass counts and holds it between
	// photos while paused (#3556).
	Control *IndexControl
	// EventBus, when set, hears photo_index_changed as the pass starts,
	// makes progress, and finishes.
	EventBus *eventbus.Bus
	// Index, when set, lists the library from memory instead of walking it.
	Index *indexutil.FileIndex
	// Warm, when set, hears every library photo outside the trash once the
	// pass is done, hashed by it or not, so its grid thumbnail can be
	// generated ahead of the first request (#4219). It may block.
	Warm func(DuplicatePhoto)
}

// BackfillHashesResult counts what the backfill did.
type BackfillHashesResult struct {
	// Scanned is the photos in the library.
	Scanned int
	// Hashed is the photos that had no complete row and now have one.
	Hashed int
	// Dated is the photos whose hashes were complete but whose capture date
	// had never been read (#2592), or which had never been looked at for an
	// embedded video (#3502), a panorama projection (#4505) or its media
	// kinds (#4178), and now have been.
	Dated int
	// Videos is the videos whose frame rate, upright size, or content hash was
	// read and stored (#4178, #4736), each with a row of its own. They are not
	// counted in Scanned or the index status, which are about photos.
	Videos int
	// Failed is the photos that could not be read or stored, or that no
	// decoder here could give a perceptual hash.
	Failed int
}

// BackfillHashes hashes every library photo that has no photo_hashes row, or
// a row missing its dHash or content hash, and leaves every complete row
// alone. A complete row whose capture date was never read — every row a
// device stored before #2592 — has its EXIF read, and nothing re-hashed; so
// has one never looked at for an embedded video (#3502) or read for its
// projection (#4505), its media kinds (#4178) or its caption (#4176). Every
// video, a Live Photo's companion included, gains a row with no dHash holding
// its SHA-256 content hash (#4736) and the media kinds its container header
// gives it, slow motion among them. Photos only used to be hashed when their
// thumbnail was generated, and never by content, so a library whose thumbnails
// were already cached had nothing for [ListDuplicates] to group (#1666). It is
// idempotent: once everything is hashed a run costs one library listing and
// one query, and a pass stopped part way picks up where it left off.
//
// A photo that cannot be decoded keeps the dHash it already had, which a
// client may have sent with its thumbnail, and gains a content hash. Without
// one it is counted failed, with its reason in the [IndexControl].
// ponytail: failures live in memory, so such a photo is read again on every
// run; record them if a library of those shows up.
func BackfillHashes(params BackfillHashesParams) (BackfillHashesResult, error) {
	system, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.System})
	if err != nil {
		return BackfillHashesResult{}, err
	}
	items, err := libraryItems(ListPhotosParams{
		Ctx: params.Ctx, Registry: params.Registry,
		Access: system.Access, Index: params.Index,
		IncludeVideos: true,
	}, true)
	if err != nil {
		return BackfillHashesResult{}, fmt.Errorf("list photos: %w", err)
	}
	rows, err := params.Queries.ListPhotoHashStates(params.Ctx)
	if err != nil {
		return BackfillHashesResult{}, fmt.Errorf("list photo hashes: %w", err)
	}
	complete := map[DuplicatePhoto]bool{}
	hasContentHash := map[DuplicatePhoto]bool{}
	dated := map[DuplicatePhoto]bool{}
	motionChecked := map[DuplicatePhoto]bool{}
	projected := map[DuplicatePhoto]bool{}
	kindsRead := map[DuplicatePhoto]bool{}
	captioned := map[DuplicatePhoto]bool{}
	knownDHash := map[DuplicatePhoto]string{}
	for _, row := range rows {
		key := DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}
		complete[key] = row.Dhash.Valid && row.HasContentHash
		hasContentHash[key] = row.HasContentHash
		dated[key] = row.TakenChecked
		motionChecked[key] = row.MotionChecked
		// A row read for its kinds before sizes were stored (#4540) is
		// read again once for its size.
		projected[key] = row.ProjectionChecked && row.KindsChecked && row.SizeChecked
		kindsRead[key] = row.KindsChecked && row.SizeChecked
		captioned[key] = row.CaptionChecked
		knownDHash[key] = row.Dhash.String
	}

	var todo, listed []DuplicatePhoto
	var videos []videoBackfill
	scanned, total, hashed, datesRead := 0, 0, 0, 0
	for _, photo := range items {
		key := DuplicatePhoto{DeviceSerial: photo.Serial, RelPath: accessutil.Canonical(photo.RelPath)}
		if !photo.IsVideo {
			scanned++
		}
		if storageutil.IsTrashPath(key.RelPath) || storageutil.IsBackupPath(key.RelPath) {
			continue
		}
		if photo.IsVideo {
			if !kindsRead[key] || !hasContentHash[key] {
				videos = append(videos, videoBackfill{
					video:        key,
					needsKinds:   !kindsRead[key],
					needsContent: !hasContentHash[key],
				})
			}
			continue
		}
		total++
		listed = append(listed, key)
		if complete[key] {
			hashed++
		}
		if dated[key] {
			datesRead++
		}
		if !complete[key] || !dated[key] || !motionChecked[key] || !projected[key] || !captioned[key] {
			todo = append(todo, key)
		}
	}
	params.Control.begin(total, hashed, datesRead)
	publishIndexChanged(params.EventBus)
	result := BackfillHashesResult{Scanned: scanned}
	err = backfillPhotos(params, todo, complete, dated, projected, captioned, knownDHash, &result)
	if err == nil {
		err = backfillVideos(params, videos, &result)
	}
	params.Control.finish(err == nil)
	publishIndexChanged(params.EventBus)
	if err == nil && params.Warm != nil {
		for _, photo := range listed {
			params.Warm(photo)
		}
	}
	return result, err
}

// backfillPhotos indexes each photo in todo, waiting out a pause before each
// one, and counts what happened in result.
func backfillPhotos(
	params BackfillHashesParams, todo []DuplicatePhoto,
	complete, dated, projected, captioned map[DuplicatePhoto]bool, knownDHash map[DuplicatePhoto]string,
	result *BackfillHashesResult,
) error {
	for _, key := range todo {
		// Checked between photos, with no IO slot held, so a paused pass
		// leaves every slot to requests.
		if err := params.Control.waitWhilePaused(params.Ctx); err != nil {
			return err
		}
		var err error
		failure := ""
		hashedNow, datedNow := false, false
		if complete[key] {
			err = backfillHeaders(params, key, headerState{dated: dated[key], projected: projected[key], captioned: captioned[key]})
			datedNow = err == nil && !dated[key]
		} else {
			var decodeErr error
			decodeErr, err = backfillPhoto(params, key, knownDHash[key])
			if err == nil {
				hashedNow, datedNow = decodeErr == nil, !dated[key]
			}
			if decodeErr != nil {
				log.Printf("[photo-hashes] %q (serial=%q): no perceptual hash: %v", key.RelPath, key.DeviceSerial, decodeErr)
				failure = indexFailureReason(key.RelPath, decodeErr)
			}
		}
		if err != nil {
			log.Printf("[photo-hashes] %q (serial=%q): %v", key.RelPath, key.DeviceSerial, err)
			failure = IndexFailureUnreadable
		}
		switch {
		case failure != "":
			result.Failed++
		case complete[key]:
			result.Dated++
		default:
			result.Hashed++
		}
		progress := params.Control.indexed(hashedNow, datedNow)
		if failure != "" {
			progress = params.Control.failed(IndexFailure{
				Serial: key.DeviceSerial, RelPath: key.RelPath, Reason: failure,
			}) || progress
		}
		if progress {
			publishIndexChanged(params.EventBus)
		}
	}
	return nil
}

// indexFailureReason names why relPath would not decode. A camera RAW is
// missing a converter only when it has no embedded preview to decode instead.
func indexFailureReason(relPath string, decodeErr error) string {
	switch {
	case errors.Is(decodeErr, ErrImageTooLarge):
		return IndexFailureTooLarge
	case IsRawFile(relPath) && (errors.Is(decodeErr, ErrNoRawPreview) || errors.Is(decodeErr, errNoRawConverter)) &&
		!IsRawConverterAvailable():
		return IndexFailureMissingConverter
	default:
		return IndexFailureUndecodable
	}
}

// backfillPhoto hashes one photo under the IO semaphore, keeping dhash when
// the file will not decode. decodeErr is why the photo still has no dHash
// once its content hash is stored; err is why nothing was stored.
func backfillPhoto(params BackfillHashesParams, photo DuplicatePhoto, dhash string) (decodeErr, err error) {
	release, err := acquireBackfillSlot(params)
	if err != nil {
		return nil, err
	}
	defer release()
	fsys, err := vfs.FilesFS(params.Registry, photo.DeviceSerial)
	if err != nil {
		return nil, err
	}
	f, err := fsys.Open(params.Ctx, photo.RelPath)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	decoded, decodeErr := DHashSource(params.Ctx, fsys, photo.RelPath, f)
	if decodeErr == nil {
		dhash = decoded
	}
	if _, err := StorePhotoHashes(StorePhotoHashesParams{
		Ctx: params.Ctx, Queries: params.Queries,
		Serial: photo.DeviceSerial, RelPath: photo.RelPath,
		DHash: dhash, Source: f,
	}); err != nil {
		return nil, err
	}
	if dhash != "" {
		return nil, nil
	}
	return decodeErr, nil
}

// backfillHeaders reads what one already-hashed photo's headers hold, under
// the IO semaphore: its capture date and GPS position, its projection, media
// kinds and size, and its caption, each unless state says it was read before,
// and the size of a video embedded in it. Only the EXIF header and the file's
// trailer are read, not the whole file.
func backfillHeaders(params BackfillHashesParams, photo DuplicatePhoto, state headerState) error {
	release, err := acquireBackfillSlot(params)
	if err != nil {
		return err
	}
	defer release()
	fsys, err := vfs.FilesFS(params.Registry, photo.DeviceSerial)
	if err != nil {
		return err
	}
	f, err := fsys.Open(params.Ctx, photo.RelPath)
	if err != nil {
		return err
	}
	defer f.Close()
	if !state.dated || !state.projected || !state.captioned {
		facts, err := readExifFacts(f, photo.RelPath)
		if err != nil {
			return err
		}
		if !state.dated {
			if err := params.Queries.SetPhotoTakenAt(params.Ctx, facts.setParams(photo)); err != nil {
				return err
			}
		}
		if !state.projected {
			if err := params.Queries.SetPhotoProjection(params.Ctx, db.SetPhotoProjectionParams{
				Projection:   sql.NullString{String: facts.projection, Valid: true},
				DeviceSerial: photo.DeviceSerial, RelPath: photo.RelPath,
			}); err != nil {
				return err
			}
			if err := params.Queries.SetPhotoMediaKinds(params.Ctx, db.SetPhotoMediaKindsParams{
				MediaKinds:   sql.NullInt64{Int64: int64(facts.kinds), Valid: true},
				Width:        sql.NullInt64{Int64: int64(facts.width), Valid: true},
				Height:       sql.NullInt64{Int64: int64(facts.height), Valid: true},
				DeviceSerial: photo.DeviceSerial, RelPath: photo.RelPath,
			}); err != nil {
				return err
			}
		}
		if !state.captioned {
			if err := params.Queries.SetPhotoEmbeddedCaption(params.Ctx, db.SetPhotoEmbeddedCaptionParams{
				EmbeddedCaption: sql.NullString{String: facts.caption, Valid: true},
				DeviceSerial:    photo.DeviceSerial, RelPath: photo.RelPath,
			}); err != nil {
				return err
			}
		}
	}
	motionVideoBytes, ok := readMotionVideoBytes(f, photo.RelPath)
	if !ok {
		return fmt.Errorf("look for an embedded video in %q", photo.RelPath)
	}
	return params.Queries.SetPhotoMotionVideo(params.Ctx, db.SetPhotoMotionVideoParams{
		MotionVideoBytes: sql.NullInt64{Int64: motionVideoBytes, Valid: true},
		DeviceSerial:     photo.DeviceSerial, RelPath: photo.RelPath,
	})
}

type videoBackfill struct {
	video        DuplicatePhoto
	needsKinds   bool
	needsContent bool
}

// backfillVideos stores the media kinds and SHA-256 content hash of each video
// in todo, one at a time under the IO semaphore, waiting out a pause before
// each one. A video whose container will not parse is stored with the kinds
// its name and type give it, so it is not read again on every pass.
func backfillVideos(params BackfillHashesParams, todo []videoBackfill, result *BackfillHashesResult) error {
	for _, item := range todo {
		if err := params.Control.waitWhilePaused(params.Ctx); err != nil {
			return err
		}
		if err := backfillVideo(params, item); err != nil {
			log.Printf("[photo-hashes] %q (serial=%q): %v", item.video.RelPath, item.video.DeviceSerial, err)
			continue
		}
		result.Videos++
	}
	return nil
}

// backfillVideo reads one video's container header (for media kinds and upright
// size) and streams its bytes for a SHA-256 content hash, storing whichever
// fields were missing with no perceptual dHash. The row's capture date is left
// unread: a video sorts by its date added, and an ASF or AVI file's recorded
// date is read by a listing sorted by date taken (#6089).
func backfillVideo(params BackfillHashesParams, item videoBackfill) error {
	release, err := acquireBackfillSlot(params)
	if err != nil {
		return err
	}
	defer release()
	fsys, err := vfs.FilesFS(params.Registry, item.video.DeviceSerial)
	if err != nil {
		return err
	}
	upsert := db.UpsertPhotoHashParams{
		DeviceSerial: item.video.DeviceSerial,
		RelPath:      item.video.RelPath,
	}
	if item.needsKinds {
		facts := MediaFacts{RelPath: item.video.RelPath, MimeType: vfs.MimeTypeForName(item.video.RelPath)}
		var width, height int
		src, err := videos.OpenSource(params.Ctx, videos.OpenSourceParams{FS: fsys, Path: item.video.RelPath})
		if err != nil {
			return err
		}
		if info, probeErr := videos.ProbeHeaders(params.Ctx, src); probeErr == nil {
			facts.FrameRate = info.Framerate
			width, height = info.Width, info.Height
			// A quarter turn plays a portrait video upright (#4540).
			if info.Rotation == 90 || info.Rotation == 270 {
				width, height = height, width
			}
		}
		_ = src.Close()
		upsert.MediaKinds = sql.NullInt64{Int64: int64(MediaKinds(facts)), Valid: true}
		upsert.Width = sql.NullInt64{Int64: int64(width), Valid: true}
		upsert.Height = sql.NullInt64{Int64: int64(height), Valid: true}
	}
	if item.needsContent {
		f, err := fsys.Open(params.Ctx, item.video.RelPath)
		if err != nil {
			return err
		}
		defer f.Close()
		h := sha256.New()
		if _, err := io.Copy(h, f); err != nil {
			return fmt.Errorf("hash video: %w", err)
		}
		upsert.ContentHash = sql.NullString{String: hex.EncodeToString(h.Sum(nil)), Valid: true}
	}
	return params.Queries.UpsertPhotoHash(params.Ctx, upsert)
}

// acquireBackfillSlot waits for the IO semaphore, when there is one, and
// returns its release.
func acquireBackfillSlot(params BackfillHashesParams) (func(), error) {
	sem := params.IOSemaphore
	if sem == nil {
		return func() {}, nil
	}
	// Wait as long as it takes: requests come first.
	for !sem.AcquireDefault(params.Ctx) {
		if err := params.Ctx.Err(); err != nil {
			return nil, err
		}
	}
	return sem.Release, nil
}

const documentMediaMarkerName = "embedded-document-media"

func documentMediaMarker(dir string) string {
	return path.Join(dir, storageutil.TrashPathPrefix, documentMediaMarkerName)
}
