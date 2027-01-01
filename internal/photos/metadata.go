package photos

// cspell:ignore IPTC

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/binary"
	"errors"
	"fmt"
	"github.com/andybalholm/brotli"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/videos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/bep/imagemeta"
	"hash/crc32"
	"io"
	"math"
	"net/http"
	"path"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strconv"
	"strings"
	"time"
)

// ErrInvalidRelPath reports a relative path that escapes the files directory it
// is resolved against. Callers map it to a 400.
var ErrInvalidRelPath = errors.New("invalid relPath")

// ExifSummary holds the EXIF fields exposed for a photo, formatted for display.
// All fields are pointers so that absent values are omitted from the JSON
// output.
type ExifSummary struct {
	DateTaken    *string  `json:"dateTaken,omitempty"`
	Make         *string  `json:"make,omitempty"`
	Model        *string  `json:"model,omitempty"`
	Lens         *string  `json:"lens,omitempty"`
	Aperture     *float64 `json:"aperture,omitempty"`
	ShutterSpeed *string  `json:"shutterSpeed,omitempty"`
	ISO          *int     `json:"iso,omitempty"`
	FocalLength  *float64 `json:"focalLength,omitempty"`
	Latitude     *float64 `json:"latitude,omitempty"`
	Longitude    *float64 `json:"longitude,omitempty"`
	// Place names where the photo was taken, "Paris, France" or
	// "Portland, Oregon, United States of America": the nearest
	// city or town to its GPS position, resolved on the Quark with no network
	// call (#4334). Absent without a position or with none within reach.
	Place *string `json:"place,omitempty"`
}

// AlbumRef is a minimal album reference for embedding in photo metadata.
// TakenDateInfo is the capture date a photo is shown and sorted by, and the
// camera's own when a person corrected it (#4174). Dates are RFC 3339 in the
// zone the photo was taken in, or in UTC when that is unknown.
type TakenDateInfo struct {
	// TakenAt is the date in use: the correction when there is one.
	TakenAt string `json:"takenAt"`
	// OffsetMinutes is TakenAt's time zone, minutes east of UTC; absent
	// when unknown.
	OffsetMinutes *int `json:"offsetMinutes,omitempty"`
	// Edited is true when TakenAt is a correction.
	Edited bool `json:"edited"`
	// OriginalTakenAt is the date before the correction, set only when
	// Edited: the one the file records, or the one a Takeout import pinned.
	// Absent when there is neither.
	OriginalTakenAt string `json:"originalTakenAt,omitempty"`
	// OriginalOffsetMinutes is OriginalTakenAt's time zone; absent when it
	// is unknown.
	OriginalOffsetMinutes *int `json:"originalOffsetMinutes,omitempty"`
}

type AlbumRef struct {
	ID   int64  `json:"id"`
	Name string `json:"name"`
}

// MetadataParams identifies the photo to describe and how to reach it.
type MetadataParams struct {
	// Ctx bounds the VFS and database calls.
	Ctx context.Context
	// Queries reads rotation, favorite, and album membership.
	Queries db.Querier
	// UserID is the account whose favorite and albums are reported.
	UserID int64
	// Registry holds one namespace per device; the photo is read through
	// Serial's.
	Registry vfs.Registry
	// Serial is the device serial the file belongs to, empty for local files.
	Serial string
	// RelPath is the photo's path relative to its files directory.
	RelPath string
	// Lensfun matches the photo's EXIF against the external lensfun XML
	// database (#4510); nil skips matching.
	Lensfun *LensfunSource
}

// MetadataResult is the full description of a single photo.
type MetadataResult struct {
	FileSize         int64
	MTime            int64
	Width            int
	Height           int
	RotationQuarters int64
	IsFavorite       bool
	// Exif is what the file says, with a location edit laid over it.
	Exif *ExifSummary
	// LocationOverridden is whether Exif's location was set or removed by
	// hand rather than read from the file (#4175).
	LocationOverridden bool
	// Date is the capture date in use and, when corrected, the original.
	// Nil for a photo with neither.
	Date               *TakenDateInfo
	Albums             []AlbumRef
	LivePhotoVideoPath string
	// OriginalPath is where the file the photo held before its first saved
	// edit is kept, on the same device. Empty for a photo never saved over.
	OriginalPath string
	// EditAdjustments are the adjustments an adjust save over the photo kept
	// as its instructions (#4656), nil for a photo with none.
	EditAdjustments *Adjustments
	// RawDevelopVersion is the digest of a saved non-destructive RAW
	// development recipe (#6028), empty when none is saved.
	RawDevelopVersion string
	// MotionVideo describes the video embedded in the photo's own file, nil
	// for a photo with none (#3502).
	MotionVideo *MotionVideoInfo
	// HDR is whether the photo carries a gain map an HDR screen can show
	// its highlights with (#4193).
	HDR bool
	// Projection says the photo is a panorama or a 360 photo, nil for a
	// flat one (#4192).
	Projection *ProjectionInfo
	// Caption is the caption typed onto the photo in Quark, empty for none
	// (#4176). It overrides EmbeddedCaption.
	Caption string
	// EmbeddedCaption is the caption the file itself carries, empty for
	// none. It is what the photo shows when Caption is empty.
	EmbeddedCaption string
	// LensProfile is the lensfun lens correction matched to the photo's EXIF,
	// nil when no profile matches (#4510).
	LensProfile *LensProfile
	// SoftErrors are lookups that failed without failing the request — the
	// fields they cover come back zero-valued. Callers log them.
	SoftErrors []error
}

// Metadata gathers everything the photo detail view needs: file stat, EXIF
// with any location edit laid over it,
// the server-side rotation, the account's favorite state and albums, the
// original kept from before a saved edit, whether it is HDR, whether it is a
// panorama or a 360 photo, its caption, and the Live Photo video companion or the video
// embedded in the photo itself.
//
// A missing file comes back as [storageutil.ErrPathNotFound] and a relPath that
// escapes its files directory as [ErrInvalidRelPath], so callers can map both to
// the right status code.
func Metadata(params MetadataParams) (MetadataResult, error) {
	fsys, err := vfs.FilesFS(params.Registry, params.Serial)
	if err != nil {
		return MetadataResult{}, fmt.Errorf("%w: %s", storageutil.ErrPathNotFound, params.RelPath)
	}
	stat, err := statPhoto(params, fsys)
	if err != nil {
		return MetadataResult{}, err
	}

	var rotationQuarters int64
	if rq, rotErr := params.Queries.GetPhotoRotation(
		params.Ctx,
		db.GetPhotoRotationParams{DeviceSerial: params.Serial, RelPath: params.RelPath},
	); rotErr == nil {
		rotationQuarters = rq
	} else if !errors.Is(rotErr, sql.ErrNoRows) {
		return MetadataResult{}, fmt.Errorf("get photo rotation: %w", rotErr)
	}

	softErrors := stat.softErrors

	// A capture date a Takeout import pinned (#4446) is the one shown: it is
	// the date the person corrected, and the file's own EXIF is left as is.
	if pinned, pinErr := params.Queries.GetPinnedPhotoTakenAt(params.Ctx, db.GetPinnedPhotoTakenAtParams{
		DeviceSerial: params.Serial, RelPath: accessutil.Canonical(params.RelPath),
	}); pinErr == nil && pinned.Valid {
		if stat.exif == nil {
			stat.exif = &ExifSummary{}
		}
		taken := pinned.Time.UTC().Format(time.RFC3339)
		stat.exif.DateTaken = &taken
		stat.cameraDate = &PhotoDate{TakenAt: pinned.Time.UTC()}
	} else if pinErr != nil && !errors.Is(pinErr, sql.ErrNoRows) {
		softErrors = append(softErrors, fmt.Errorf("read the pinned capture date of %q: %w", params.RelPath, pinErr))
	}

	exif, locationOverridden, err := applyLocationEdit(params.Ctx, params.Queries, params.Serial, params.RelPath, stat.exif)
	if err != nil {
		return MetadataResult{}, fmt.Errorf("get photo location edit: %w", err)
	}

	caption, captionErr := params.Queries.GetPhotoCaption(params.Ctx, db.GetPhotoCaptionParams{
		DeviceSerial: params.Serial, RelPath: accessutil.Canonical(params.RelPath),
	})
	if captionErr != nil && !errors.Is(captionErr, sql.ErrNoRows) {
		softErrors = append(softErrors, fmt.Errorf("read caption of %q: %w", params.RelPath, captionErr))
	}

	isFavorite, favErr := params.Queries.IsFavorite(
		params.Ctx,
		db.IsFavoriteParams{UserID: params.UserID, DeviceSerial: params.Serial, RelPath: params.RelPath},
	)
	if favErr != nil && !errors.Is(favErr, sql.ErrNoRows) {
		softErrors = append(softErrors, fmt.Errorf("check favorite for %q: %w", params.RelPath, favErr))
	}

	albums, albumsErr := params.Queries.ListAccessibleAlbumsContainingPhoto(
		params.Ctx,
		db.ListAccessibleAlbumsContainingPhotoParams{
			UserID:       params.UserID,
			DeviceSerial: params.Serial,
			RelPath:      params.RelPath,
		},
	)
	if albumsErr != nil {
		softErrors = append(softErrors, fmt.Errorf(
			"list albums containing photo %q for device %q: %w", params.RelPath, params.Serial, albumsErr,
		))
		albums = nil
	}
	albumRefs := make([]AlbumRef, 0, len(albums))
	for _, a := range albums {
		albumRefs = append(albumRefs, AlbumRef{ID: a.ID, Name: a.Name})
	}

	date, err := takenDateInfo(params, stat.cameraDate)
	if err != nil {
		return MetadataResult{}, err
	}

	liveVideoPath := FindLivePhotoVideo(params.Ctx, fsys, params.RelPath)

	original, originalErr := Original(OriginalParams{
		Ctx: params.Ctx, FS: fsys, Path: params.RelPath,
	})
	if originalErr != nil {
		softErrors = append(softErrors, fmt.Errorf("find the original of %q: %w", params.RelPath, originalErr))
	}
	// Instructions sit beside a kept original, so a photo without one has
	// no adjustments to read.
	var editAdjustments *Adjustments
	if original.Path != "" {
		var adjErr error
		if editAdjustments, adjErr = SavedAdjustments(params.Ctx, fsys, params.RelPath); adjErr != nil {
			softErrors = append(softErrors, fmt.Errorf("read the saved adjustments of %q: %w", params.RelPath, adjErr))
		}
	}
	var rawDevelopVersion string
	if IsRawFile(params.RelPath) {
		rawRecipe, rawErr := SavedRawDevelop(params.Ctx, fsys, params.RelPath)
		if rawErr != nil {
			softErrors = append(softErrors, fmt.Errorf("read the saved RAW recipe of %q: %w", params.RelPath, rawErr))
		} else if rawRecipe != nil {
			rawDevelopVersion = rawRecipe.Version()
		}
	}

	return MetadataResult{
		FileSize:           stat.size,
		MTime:              stat.mtime,
		Width:              stat.width,
		Height:             stat.height,
		RotationQuarters:   rotationQuarters,
		IsFavorite:         isFavorite,
		Exif:               exif,
		LocationOverridden: locationOverridden,
		Date:               date,
		Albums:             albumRefs,
		LivePhotoVideoPath: liveVideoPath,
		OriginalPath:       original.Path,
		EditAdjustments:    editAdjustments,
		RawDevelopVersion:  rawDevelopVersion,
		MotionVideo:        stat.motionVideo,
		HDR:                stat.hdr,
		Projection:         stat.projection,
		Caption:            caption,
		EmbeddedCaption:    stat.caption,
		LensProfile:        stat.lensProfile,
		SoftErrors:         softErrors,
	}, nil
}

// SaveRotationParams is the viewer rotation to persist for one photo.
type SaveRotationParams struct {
	// Ctx bounds the database write.
	Ctx context.Context
	// Queries writes the rotation record.
	Queries db.Querier
	// Serial is the device serial the file belongs to, empty for local files.
	Serial string
	// RelPath is the photo's path relative to its files directory.
	RelPath string
	// RotationQuarters is the rotation in 90° clockwise steps. Values outside
	// 0–3 are normalized; a normalized 0 removes the record.
	RotationQuarters int64
}

// SaveRotation persists the viewer rotation for a photo. No rotation is stored
// as no record, so the table only ever holds photos the user actually turned.
func SaveRotation(params SaveRotationParams) error {
	quarters := ((params.RotationQuarters % 4) + 4) % 4
	if quarters == 0 {
		// No rotation — remove the record to keep the table clean.
		return params.Queries.DeletePhotoRotation(params.Ctx, db.DeletePhotoRotationParams{
			DeviceSerial: params.Serial,
			RelPath:      params.RelPath,
		})
	}
	return params.Queries.UpsertPhotoRotation(params.Ctx, db.UpsertPhotoRotationParams{
		DeviceSerial:     params.Serial,
		RelPath:          params.RelPath,
		RotationQuarters: quarters,
	})
}

// photoStat is the part of the metadata that comes from the file itself.
type photoStat struct {
	size   int64
	mtime  int64
	width  int
	height int
	exif   *ExifSummary
	// cameraDate is the capture date before any correction here: the one
	// the file records, or the one a Takeout import pinned. Nil without one.
	cameraDate *PhotoDate
	// motionVideo is the video embedded in the file, nil without one.
	motionVideo *MotionVideoInfo
	// hdr is whether the file carries a gain map.
	hdr bool
	// projection is how the photo is projected, nil for a flat one.
	projection *ProjectionInfo
	// caption is the caption the file carries, empty without one.
	caption string
	// lensProfile is the matched lensfun correction, nil when none matched.
	lensProfile *LensProfile
	// softErrors are reads that failed and left a field above empty.
	softErrors []error
}

// statPhoto stats the photo on fsys, decodes its EXIF, and looks for a video
// and a gain map embedded in it. All three are best effort: a file that does not decode still
// reports its size and modification time.
func statPhoto(params MetadataParams, fsys vfs.VFS) (photoStat, error) {
	if accessutil.Canonical(params.RelPath) == "" {
		return photoStat{}, ErrInvalidRelPath
	}
	fi, err := fsys.Stat(params.Ctx, params.RelPath)
	switch {
	case errors.Is(err, vfs.ErrNotFound):
		return photoStat{}, fmt.Errorf("%w: %s", storageutil.ErrPathNotFound, params.RelPath)
	case errors.Is(err, vfs.ErrPermissionDenied):
		// A path that climbs out of the namespace.
		return photoStat{}, ErrInvalidRelPath
	case err != nil:
		return photoStat{}, err
	}
	stat := photoStat{size: fi.Size, mtime: fi.ModTime.Unix()}

	imgFormat := ImageFormatFromPath(params.RelPath)
	if imgFormat == 0 {
		return stat, nil
	}
	f, err := fsys.Open(params.Ctx, params.RelPath)
	if err != nil {
		return stat, nil
	}
	defer f.Close()
	if data, exifErr := DecodeExif(f, imgFormat); exifErr == nil && data != nil {
		stat.exif = SummarizeExif(data)
		if data.DateTaken != nil {
			stat.cameraDate = &PhotoDate{TakenAt: *data.DateTaken, OffsetMinutes: data.DateTakenOffset}
		}
		stat.width = data.Width
		stat.height = data.Height
		stat.projection = DetectProjection(data)
		stat.caption = data.Caption
		if params.Lensfun != nil {
			stat.lensProfile = params.Lensfun.Match(data)
		}
	}
	motionVideo, err := describeMotionVideo(params.Ctx, f, fi.Size, params.RelPath)
	if err != nil {
		stat.softErrors = append(stat.softErrors, fmt.Errorf("read embedded video of %q: %w", params.RelPath, err))
	}
	stat.motionVideo = motionVideo
	hdr, err := IsHDR(f, fi.Size)
	if err != nil {
		stat.softErrors = append(stat.softErrors, fmt.Errorf("look for a gain map in %q: %w", params.RelPath, err))
	}
	stat.hdr = hdr
	return stat, nil
}

// FindLivePhotoVideo finds the companion .mov (or .mp4) of an image on fsys,
// which marks an iPhone Live Photo, with one single-level listing of the
// image's folder. It returns the video's path, in relPath's folder, or "" if
// there is none.
//
// The sibling is found by listing the folder rather than by stat-ing
// candidate spellings. A stat loop reports the spelling it guessed, not the
// one stored: on a case-insensitive filesystem (macOS, Windows) stat of
// "photo.MOV" succeeds for a file actually named "photo.mov", so the client
// was handed a path that does not exist as spelled — and would 404 against a
// case-sensitive filesystem holding the same library.
func FindLivePhotoVideo(ctx context.Context, fsys vfs.VFS, relPath string) string {
	if !canHaveLiveVideo(relPath) {
		return ""
	}
	dir := path.Dir(accessutil.Canonical(relPath))
	if dir == "." {
		dir = ""
	}
	entries, err := fsys.List(ctx, dir, nil)
	if err != nil {
		return ""
	}
	name := liveVideoName(entries, path.Base(relPath))
	if name == "" {
		return ""
	}
	// Keep relPath's directory and swap in the real filename, so the
	// returned path is spelled exactly as it is stored.
	if d := path.Dir(relPath); d != "." && d != "/" {
		return path.Join(d, name)
	}
	return name
}

// canHaveLiveVideo reports whether an image is a kind an iPhone pairs with a
// Live Photo video: HEIC or JPEG.
func canHaveLiveVideo(name string) bool {
	switch strings.ToLower(path.Ext(name)) {
	case ".heic", ".heif", ".jpg", ".jpeg":
		return true
	}
	return false
}

// liveVideoName picks, from a folder's entries, the video sharing imageName's
// stem, ignoring case. A .mov comes before a .mp4: a Live Photo's companion
// is a .mov, and preferring it keeps the pick stable for a folder holding
// both. Within an extension the first name in byte order wins, whatever
// order the listing came in.
func liveVideoName(entries []vfs.FileInfo, imageName string) string {
	stem := strings.TrimSuffix(imageName, path.Ext(imageName))
	for _, want := range []string{".mov", ".mp4"} {
		pick := ""
		for _, e := range entries {
			ext := path.Ext(e.Name)
			if e.IsDir || !strings.EqualFold(ext, want) || !strings.EqualFold(strings.TrimSuffix(e.Name, ext), stem) {
				continue
			}
			if pick == "" || e.Name < pick {
				pick = e.Name
			}
		}
		if pick != "" {
			return pick
		}
	}
	return ""
}

// SummarizeExif formats decoded EXIF for display, rounding the numeric fields
// and rendering the shutter speed as a fraction. It returns nil when the photo
// carried none of the fields.
func SummarizeExif(data *ExifData) *ExifSummary {
	e := &ExifSummary{}
	empty := true

	if data.DateTaken != nil {
		s := data.DateTaken.Format(time.RFC3339)
		e.DateTaken = &s
		empty = false
	}
	if data.Make != "" {
		e.Make = &data.Make
		empty = false
	}
	if data.Model != "" {
		e.Model = &data.Model
		empty = false
	}
	if data.LensModel != "" {
		e.Lens = &data.LensModel
		empty = false
	}
	if data.Aperture != 0 {
		v := RoundTo(data.Aperture, 2)
		e.Aperture = &v
		empty = false
	}
	if data.ShutterSpeed[1] != 0 {
		n, d := data.ShutterSpeed[0], data.ShutterSpeed[1]
		var s string
		if n == 0 {
			s = "0"
		} else if d%n == 0 {
			s = fmt.Sprintf("1/%d", d/n)
		} else {
			s = fmt.Sprintf("%d/%d", n, d)
		}
		e.ShutterSpeed = &s
		empty = false
	}
	if data.ISO != 0 {
		e.ISO = &data.ISO
		empty = false
	}
	if data.FocalLength != 0 {
		v := RoundTo(data.FocalLength, 2)
		e.FocalLength = &v
		empty = false
	}
	if data.HasGPS {
		lat := RoundTo(data.Latitude, 6)
		lon := RoundTo(data.Longitude, 6)
		e.Latitude = &lat
		e.Longitude = &lon
		empty = false
		if lat, lon, ok := ValidPosition(data); ok {
			if place, ok := Nearest(lat, lon); ok {
				label := place.Label()
				e.Place = &label
			}
		}
	}

	if empty {
		return nil
	}
	return e
}

// RoundTo rounds v to the given number of decimal places.
func RoundTo(v float64, decimals int) float64 {
	factor := math.Pow(10, float64(decimals))
	return math.Round(v*factor) / factor
}

// ImageFormatFromPath returns the imagemeta.ImageFormat for a file path,
// or 0 if the format is not supported.
func ImageFormatFromPath(filePath string) imagemeta.ImageFormat {
	switch strings.ToLower(filepath.Ext(filePath)) {
	case ".jpg", ".jpeg":
		return imagemeta.JPEG
	case ".heic", ".heif":
		return imagemeta.HEIF
	case ".png":
		return imagemeta.PNG
	case ".webp":
		return imagemeta.WebP
	case ".tiff", ".tif":
		return imagemeta.TIFF
	case ".avif":
		return imagemeta.AVIF
	case ".jxl":
		return imagemeta.JXL
	case ".dng":
		return imagemeta.DNG
	case ".cr2":
		return imagemeta.CR2
	case ".nef":
		return imagemeta.NEF
	case ".arw":
		return imagemeta.ARW
	case ".orf":
		return imagemeta.TIFF
	case ".rw2":
		return imagemeta.TIFF
	default:
		return 0
	}
}

// decompressBrotli wraps a Brotli-compressed metadata box (such as a JPEG XL
// compressed EXIF or XMP box) for imagemeta.
func decompressBrotli(r io.Reader) io.Reader {
	return brotli.NewReader(r)
}

// DecodeExif extracts EXIF metadata from a ReadSeeker.
// The format must be provided (use ImageFormatFromPath).
// Returns nil if the format is unsupported or no EXIF data is found.
func DecodeExif(r io.ReadSeeker, format imagemeta.ImageFormat) (*ExifData, error) {
	if format == 0 {
		return nil, nil
	}

	var tags imagemeta.Tags
	result, err := imagemeta.Decode(imagemeta.Options{
		R:                r,
		ImageFormat:      format,
		Sources:          imagemeta.EXIF | imagemeta.XMP | imagemeta.IPTC | imagemeta.CONFIG,
		DecompressBrotli: decompressBrotli,
		HandleTag: func(info imagemeta.TagInfo) error {
			tags.Add(info)
			return nil
		},
	})
	if err != nil {
		if imagemeta.IsInvalidFormat(err) {
			return nil, nil
		}
		return nil, fmt.Errorf("decode metadata: %w", err)
	}

	exif := tags.EXIF()
	data := &ExifData{}
	empty := true

	if v, ok := exifUint16(exif, "Orientation"); ok {
		data.Orientation = int(v)
		empty = false
	}

	if t, err := tags.GetDateTime(); err == nil && !t.IsZero() {
		utc := t.UTC()
		data.DateTaken = &utc
		data.DateTakenOffset = exifOffset(exif)
		empty = false
	}

	if v, ok := exifString(exif, "Make"); ok {
		data.Make = v
		empty = false
	}
	if v, ok := exifString(exif, "Model"); ok {
		data.Model = v
		empty = false
	}
	if v, ok := exifString(exif, "LensModel"); ok {
		data.LensModel = v
		empty = false
	}

	if v, ok := exifString(exif, "UserComment"); ok {
		data.UserComment = v
		empty = false
	}

	if v, ok := exifFloat(exif, "FNumber"); ok {
		data.Aperture = v
		empty = false
	}

	if v, ok := exifRat(exif, "ExposureTime"); ok {
		data.ShutterSpeed = v
		empty = false
	}

	if v, ok := exifInt(exif, "ISO"); ok {
		data.ISO = int(v)
		empty = false
	}

	if v, ok := exifFloat(exif, "FocalLength"); ok {
		data.FocalLength = v
		empty = false
	}

	if lat, lon, err := tags.GetLatLong(); err == nil && (lat != 0 || lon != 0) {
		data.Latitude = lat
		data.Longitude = lon
		data.HasGPS = true
		empty = false
	}

	data.Width = result.ImageConfig.Width
	data.Height = result.ImageConfig.Height
	// For HEIC/HEIF and some other formats, imagemeta may not populate
	// ImageConfig dimensions. Fall back to EXIF PixelXDimension /
	// PixelYDimension tags which cameras always embed.
	if data.Width == 0 && data.Height == 0 {
		if v, ok := exifInt(exif, "PixelXDimension"); ok && v > 0 {
			data.Width = int(v)
		}
		if v, ok := exifInt(exif, "PixelYDimension"); ok && v > 0 {
			data.Height = int(v)
		}
	}
	if data.Width > 0 || data.Height > 0 {
		empty = false
	}

	if gpano, ok := readGPano(tags.XMP()); ok {
		data.GPano = gpano
		empty = false
	}

	if caption := readCaption(&tags); caption != "" {
		data.Caption = caption
		empty = false
	}

	if empty {
		return nil, nil
	}
	return data, nil
}

// GetOrientation extracts just the EXIF orientation from a ReadSeeker.
// Returns 1 (normal) if orientation cannot be determined.
func GetOrientation(r io.ReadSeeker, format imagemeta.ImageFormat) int {
	if format == 0 {
		return 1
	}

	orientation := 1
	// Best-effort: a decode failure just leaves the default orientation of 1.
	_, _ = imagemeta.Decode(imagemeta.Options{
		R:                r,
		ImageFormat:      format,
		Sources:          imagemeta.EXIF,
		DecompressBrotli: decompressBrotli,
		HandleTag: func(info imagemeta.TagInfo) error {
			if info.Tag == "Orientation" {
				if v, ok := info.Value.(uint16); ok {
					orientation = int(v)
					return imagemeta.ErrStopWalking
				}
			}
			return nil
		},
	})

	return orientation
}

// readGPano reads the Photo Sphere tags out of a photo's XMP, and whether it
// carried any of them. imagemeta keys an XMP tag by its local name alone, and
// these names belong to the GPano schema only.
func readGPano(xmp map[string]imagemeta.TagInfo) (GPano, bool) {
	g := GPano{}
	if v, ok := exifString(xmp, "ProjectionType"); ok {
		g.ProjectionType = strings.ToLower(v)
	}
	g.FullWidth = xmpInt(xmp, "FullPanoWidthPixels")
	g.FullHeight = xmpInt(xmp, "FullPanoHeightPixels")
	g.CroppedWidth = xmpInt(xmp, "CroppedAreaImageWidthPixels")
	g.CroppedHeight = xmpInt(xmp, "CroppedAreaImageHeightPixels")
	g.CroppedTop = xmpInt(xmp, "CroppedAreaTopPixels")
	return g, g != GPano{}
}

// xmpInt reads a whole-number XMP tag, which arrives as text, or 0 when it is
// missing, negative or not a number.
func xmpInt(xmp map[string]imagemeta.TagInfo, tag string) int {
	if s, ok := exifString(xmp, tag); ok {
		if v, err := strconv.Atoi(s); err == nil && v > 0 {
			return v
		}
		return 0
	}
	if v, ok := exifInt(xmp, tag); ok && v > 0 && v <= math.MaxInt32 {
		return int(v)
	}
	return 0
}

func exifString(exif map[string]imagemeta.TagInfo, tag string) (string, bool) {
	ti, ok := exif[tag]
	if !ok {
		return "", false
	}
	s, ok := ti.Value.(string)
	if !ok || s == "" {
		return "", false
	}
	return strings.TrimSpace(s), true
}

func exifFloat(exif map[string]imagemeta.TagInfo, tag string) (float64, bool) {
	ti, ok := exif[tag]
	if !ok {
		return 0, false
	}
	switch v := ti.Value.(type) {
	case float64:
		if math.IsNaN(v) || math.IsInf(v, 0) {
			return 0, false
		}
		return v, true
	case float32:
		return float64(v), true
	case interface{ Float64() float64 }:
		f := v.Float64()
		if math.IsNaN(f) || math.IsInf(f, 0) {
			return 0, false
		}
		return f, true
	case int:
		return float64(v), true
	case int64:
		return float64(v), true
	case uint16:
		return float64(v), true
	case uint32:
		return float64(v), true
	default:
		return 0, false
	}
}

func exifInt(exif map[string]imagemeta.TagInfo, tag string) (int64, bool) {
	ti, ok := exif[tag]
	if !ok {
		return 0, false
	}
	switch v := ti.Value.(type) {
	case int:
		return int64(v), true
	case int64:
		return v, true
	case uint16:
		return int64(v), true
	case uint32:
		return int64(v), true
	case float64:
		return int64(v), true
	default:
		return 0, false
	}
}

func exifUint16(exif map[string]imagemeta.TagInfo, tag string) (uint16, bool) {
	ti, ok := exif[tag]
	if !ok {
		return 0, false
	}
	switch v := ti.Value.(type) {
	case uint16:
		return v, true
	case int:
		return uint16(v), true
	case uint32:
		return uint16(v), true
	default:
		return 0, false
	}
}

func exifRat(exif map[string]imagemeta.TagInfo, tag string) ([2]int64, bool) {
	ti, ok := exif[tag]
	if !ok {
		return [2]int64{}, false
	}
	switch v := ti.Value.(type) {
	case float64:
		if v == 0 {
			return [2]int64{0, 1}, true
		}
		if v < 1 {
			denom := int64(math.Round(1.0 / v))
			return [2]int64{1, denom}, true
		}
		return [2]int64{int64(math.Round(v * 1000)), 1000}, true
	default:
		return [2]int64{}, false
	}
}

// MetadataPolicy is how much of a photo's EXIF a copy of it carries (#4209,
// #4177). Whatever the policy, the copy's orientation tag is 1, because its
// pixels are already upright, and it carries no maker note, embedded
// thumbnail or XMP: a maker note's offsets do not survive being moved, a
// thumbnail shows the photo as it was before an edit or a resize, and XMP can
// repeat the location this would have removed.
type MetadataPolicy string

const (
	// MetadataKeepAll keeps every EXIF tag but those every policy drops.
	MetadataKeepAll MetadataPolicy = "keep"
	// MetadataRemoveLocation drops the GPS tags.
	MetadataRemoveLocation MetadataPolicy = "remove-location"
	// MetadataRemoveLocationAndCamera drops the GPS tags and what names the
	// camera: its make, model, lens, serial numbers and owner.
	MetadataRemoveLocationAndCamera MetadataPolicy = "remove-location-camera"
)

// Valid reports whether p is one of the policies above.
func (p MetadataPolicy) Valid() bool {
	switch p {
	case MetadataKeepAll, MetadataRemoveLocation, MetadataRemoveLocationAndCamera:
		return true
	}
	return false
}

// MaxExifBytes is the most EXIF a copy carries: what one JPEG APP1 segment
// holds after its "Exif\0\0" header. A source's EXIF larger than this is not
// read, and a copy whose rewritten EXIF would be larger carries none.
const MaxExifBytes = 0xFFFF - 2 - 6

// ErrNoExif reports a source with no EXIF block [ReadExif] can find.
var ErrNoExif = errors.New("no EXIF")

// ReadExif returns the EXIF block of a JPEG, PNG or WebP read from the start
// of r: the TIFF structure, without the "Exif\0\0" header some formats put in
// front of it. It reads segment and chunk headers and seeks past the rest, so
// it costs the block itself and nothing else. A format it does not read, a
// source with no EXIF, and a block over [MaxExifBytes] are [ErrNoExif].
func ReadExif(r io.ReadSeeker, format imagemeta.ImageFormat) ([]byte, error) {
	if _, err := r.Seek(0, io.SeekStart); err != nil {
		return nil, err
	}
	var (
		block []byte
		err   error
	)
	switch format {
	case imagemeta.JPEG:
		block, err = jpegExif(r)
	case imagemeta.PNG:
		block, err = pngExif(r)
	case imagemeta.WebP:
		block, err = webpExif(r)
	default:
		return nil, ErrNoExif
	}
	if errors.Is(err, io.EOF) || errors.Is(err, io.ErrUnexpectedEOF) {
		return nil, ErrNoExif
	}
	if err != nil {
		return nil, err
	}
	return bytes.TrimPrefix(block, exifHeader), nil
}

// RewriteExifParams is an EXIF block to rewrite for a copy of its photo.
type RewriteExifParams struct {
	// Exif is the source's block, as [ReadExif] returns it.
	Exif   []byte
	Policy MetadataPolicy
	// Width and Height are the copy's, written to its pixel dimension tags.
	// Zero drops those tags instead.
	Width, Height int
}

// RewriteExif returns the EXIF block a copy of a photo carries under
// params.Policy, in the source's byte order. Tags are kept with their bytes
// as they were. A block it cannot parse is an error, and so is a result over
// [MaxExifBytes]; either way the copy should carry no EXIF.
func RewriteExif(params RewriteExifParams) ([]byte, error) {
	if !params.Policy.Valid() {
		return nil, fmt.Errorf("unknown metadata policy %q", params.Policy)
	}
	src, err := parseExif(params.Exif)
	if err != nil {
		return nil, err
	}

	ifd0 := src.keep(src.ifd0, params.Policy, ifd0Dropped)
	ifd0 = setShort(src.order, ifd0, tagOrientation, 1)
	var exifIFD, gpsIFD []exifEntry
	if src.exif != nil {
		exifIFD = src.keep(src.exif, params.Policy, exifDropped)
		if params.Width > 0 && params.Height > 0 {
			exifIFD = setLong(src.order, exifIFD, tagPixelXDimension, uint32(params.Width))
			exifIFD = setLong(src.order, exifIFD, tagPixelYDimension, uint32(params.Height))
		}
	}
	if src.gps != nil && params.Policy == MetadataKeepAll {
		gpsIFD = src.gps
	}

	// The sub-IFDs follow IFD0, so IFD0's size, pointers included, places them.
	if len(exifIFD) > 0 {
		ifd0 = setLong(src.order, ifd0, tagExifPointer, 0)
	}
	if len(gpsIFD) > 0 {
		ifd0 = setLong(src.order, ifd0, tagGPSPointer, 0)
	}
	if len(ifd0) == 0 {
		return nil, nil
	}
	exifAt := uint32(8 + ifdSize(ifd0))
	gpsAt := exifAt + uint32(ifdSize(exifIFD))
	if len(exifIFD) > 0 {
		ifd0 = setLong(src.order, ifd0, tagExifPointer, exifAt)
	}
	if len(gpsIFD) > 0 {
		ifd0 = setLong(src.order, ifd0, tagGPSPointer, gpsAt)
	}

	var out bytes.Buffer
	out.Write(src.header())
	writeIFD(&out, src.order, ifd0)
	writeIFD(&out, src.order, exifIFD)
	writeIFD(&out, src.order, gpsIFD)
	if out.Len() > MaxExifBytes {
		return nil, fmt.Errorf("rewritten EXIF is %d bytes, over %d", out.Len(), MaxExifBytes)
	}
	return out.Bytes(), nil
}

// The tags a rewrite reads or sets by number.
const (
	tagOrientation     = 0x0112
	tagExifPointer     = 0x8769
	tagGPSPointer      = 0x8825
	tagPixelXDimension = 0xA002
	tagPixelYDimension = 0xA003
)

// pngEnd is the type of the chunk that ends a PNG.
var pngEnd = string([]byte{0x49, 0x45, 0x4E, 0x44})

// exifHeader comes before the TIFF structure in a JPEG's APP1 segment, and
// some writers put it in front of a PNG's or WebP's EXIF as well.
var exifHeader = []byte("Exif\x00\x00")

// ifd0Dropped are the IFD0 tags no copy keeps: pointers rebuilt or left out,
// the layout of the source's own pixels and thumbnail, and blocks that are
// not EXIF.
var ifd0Dropped = map[uint16]bool{
	0x0100: true, 0x0101: true, // ImageWidth, ImageLength
	0x0103: true, 0x0106: true, 0x0115: true, 0x011C: true, // Compression, PhotometricInterpretation, SamplesPerPixel, PlanarConfiguration
	0x0102: true,                             // BitsPerSample
	0x0111: true, 0x0116: true, 0x0117: true, // StripOffsets, RowsPerStrip, StripByteCounts
	0x0142: true, 0x0143: true, 0x0144: true, 0x0145: true, // tile layout
	0x014A: true,               // SubIFDs
	0x0201: true, 0x0202: true, // JPEGInterchangeFormat, its length
	0x02BC:         true,                      // XMP
	0x83BB:         true,                      // press metadata
	0x8773:         true,                      // ICC profile
	tagExifPointer: true, tagGPSPointer: true, // rebuilt
	0xA005: true, // Interoperability pointer, which some writers put here
	0x927C: true, // MakerNote, which some writers put here
}

// exifDropped are the Exif IFD tags no copy keeps.
var exifDropped = map[uint16]bool{
	0x927C: true, // MakerNote
	0xA005: true, // Interoperability pointer
}

// exportCameraTags name the camera, in IFD0 or the Exif IFD: what
// [MetadataRemoveLocationAndCamera] removes besides the location.
var exportCameraTags = map[uint16]bool{
	0x010F: true, // Make
	0x0110: true, // Model
	0xC614: true, // UniqueCameraModel
	0xA420: true, // ImageUniqueID
	0xA430: true, // CameraOwnerName
	0xA431: true, // BodySerialNumber
	0xA432: true, // LensSpecification
	0xA433: true, // LensMake
	0xA434: true, // LensModel
	0xA435: true, // LensSerialNumber
}

// exifTypeSizes is the size of one value of each TIFF field type. A field of
// any other type is dropped, since its size is unknown.
var exifTypeSizes = map[uint16]int{
	1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8,
}

// maxIFDEntries bounds an IFD's entry count, which a corrupt block can claim
// to be anything up to 65535.
const maxIFDEntries = 1000

// exifOrder is a byte order that reads and appends: binary.LittleEndian or
// binary.BigEndian.
type exifOrder interface {
	binary.ByteOrder
	binary.AppendByteOrder
}

// exifEntry is one field of an IFD with its value's bytes, in the block's
// byte order.
type exifEntry struct {
	tag, typ uint16
	count    uint32
	value    []byte
}

// parsedExif is an EXIF block's three IFDs. exif and gps are nil when IFD0
// does not point at them.
type parsedExif struct {
	order           exifOrder
	ifd0, exif, gps []exifEntry
}

// header is a TIFF header in p's byte order whose IFD0 follows it.
func (p parsedExif) header() []byte {
	h := make([]byte, 8)
	if p.order == binary.BigEndian {
		copy(h, "MM")
	} else {
		copy(h, "II")
	}
	p.order.PutUint16(h[2:], 42)
	p.order.PutUint32(h[4:], 8)
	return h
}

// keep is entries without those every policy drops and those policy drops.
func (p parsedExif) keep(entries []exifEntry, policy MetadataPolicy, dropped map[uint16]bool) []exifEntry {
	kept := make([]exifEntry, 0, len(entries))
	for _, e := range entries {
		if dropped[e.tag] || (policy == MetadataRemoveLocationAndCamera && exportCameraTags[e.tag]) {
			continue
		}
		kept = append(kept, e)
	}
	return kept
}

// parseExif reads IFD0 of a TIFF-structured EXIF block, and the Exif and GPS
// IFDs it points at. The IFD after IFD0, which holds the thumbnail, is not
// read.
func parseExif(block []byte) (parsedExif, error) {
	var p parsedExif
	if len(block) < 8 {
		return p, errors.New("EXIF block is too short")
	}
	switch string(block[:2]) {
	case "II":
		p.order = binary.LittleEndian
	case "MM":
		p.order = binary.BigEndian
	default:
		return p, errors.New("EXIF block has no byte order")
	}
	if p.order.Uint16(block[2:]) != 42 {
		return p, errors.New("EXIF block is not TIFF")
	}
	var err error
	if p.ifd0, err = readExifIFD(block, p.order, p.order.Uint32(block[4:])); err != nil {
		return p, err
	}
	for _, e := range p.ifd0 {
		if (e.tag != tagExifPointer && e.tag != tagGPSPointer) || e.count != 1 || len(e.value) != 4 {
			continue
		}
		sub, err := readExifIFD(block, p.order, p.order.Uint32(e.value))
		if err != nil {
			return p, err
		}
		if e.tag == tagExifPointer {
			p.exif = sub
		} else {
			p.gps = sub
		}
	}
	return p, nil
}

// readExifIFD reads the IFD at offset off of block.
func readExifIFD(block []byte, order exifOrder, off uint32) ([]exifEntry, error) {
	if uint64(off)+2 > uint64(len(block)) {
		return nil, errors.New("EXIF IFD is out of range")
	}
	n := int(order.Uint16(block[off:]))
	if n > maxIFDEntries || int(off)+2+12*n > len(block) {
		return nil, errors.New("EXIF IFD is out of range")
	}
	entries := make([]exifEntry, 0, n)
	for i := range n {
		raw := block[int(off)+2+12*i:]
		e := exifEntry{tag: order.Uint16(raw), typ: order.Uint16(raw[2:]), count: order.Uint32(raw[4:])}
		size, ok := exifTypeSizes[e.typ]
		if !ok || uint64(e.count)*uint64(size) > MaxExifBytes {
			continue
		}
		length := int(e.count) * size
		if length <= 4 {
			e.value = bytes.Clone(raw[8 : 8+length])
		} else {
			at := order.Uint32(raw[8:])
			if uint64(at)+uint64(length) > uint64(len(block)) {
				continue
			}
			e.value = bytes.Clone(block[at : int(at)+length])
		}
		entries = append(entries, e)
	}
	return entries, nil
}

// setShort sets tag in entries to a single SHORT v, if entries has it.
func setShort(order exifOrder, entries []exifEntry, tag, v uint16) []exifEntry {
	for i := range entries {
		if entries[i].tag == tag {
			entries[i] = exifEntry{tag: tag, typ: 3, count: 1, value: order.AppendUint16(nil, v)}
		}
	}
	return entries
}

// setLong sets tag in entries to a single LONG v, adding it if entries does
// not have it.
func setLong(order exifOrder, entries []exifEntry, tag uint16, v uint32) []exifEntry {
	e := exifEntry{tag: tag, typ: 4, count: 1, value: order.AppendUint32(nil, v)}
	for i := range entries {
		if entries[i].tag == tag {
			entries[i] = e
			return entries
		}
	}
	return append(entries, e)
}

// ifdSize is how many bytes writeIFD writes for entries: the directory and
// the values too long to sit in it, each padded to an even length. An empty
// IFD is left out and costs nothing.
func ifdSize(entries []exifEntry) int {
	if len(entries) == 0 {
		return 0
	}
	size := 2 + 12*len(entries) + 4
	for _, e := range entries {
		if len(e.value) > 4 {
			size += len(e.value) + len(e.value)%2
		}
	}
	return size
}

// writeIFD appends an IFD of entries, sorted by tag as TIFF requires, to out,
// with its long values after it and no next IFD. It writes nothing for no
// entries.
func writeIFD(out *bytes.Buffer, order exifOrder, entries []exifEntry) {
	if len(entries) == 0 {
		return
	}
	sort.SliceStable(entries, func(i, j int) bool { return entries[i].tag < entries[j].tag })
	start := out.Len()
	data := uint32(start + 2 + 12*len(entries) + 4)
	var values bytes.Buffer
	dir := order.AppendUint16(nil, uint16(len(entries)))
	for _, e := range entries {
		dir = order.AppendUint16(dir, e.tag)
		dir = order.AppendUint16(dir, e.typ)
		dir = order.AppendUint32(dir, e.count)
		if len(e.value) <= 4 {
			field := make([]byte, 4)
			copy(field, e.value)
			dir = append(dir, field...)
			continue
		}
		dir = order.AppendUint32(dir, data+uint32(values.Len()))
		values.Write(e.value)
		if len(e.value)%2 == 1 {
			values.WriteByte(0)
		}
	}
	dir = order.AppendUint32(dir, 0)
	out.Write(dir)
	out.Write(values.Bytes())
}

// jpegExif finds the APP1 segment holding EXIF in a JPEG, stopping at the
// first scan.
func jpegExif(r io.ReadSeeker) ([]byte, error) {
	var soi [2]byte
	if _, err := io.ReadFull(r, soi[:]); err != nil {
		return nil, err
	}
	if soi != [2]byte{0xFF, 0xD8} {
		return nil, ErrNoExif
	}
	for {
		var marker [2]byte
		if _, err := io.ReadFull(r, marker[:]); err != nil {
			return nil, err
		}
		if marker[0] != 0xFF {
			return nil, ErrNoExif
		}
		switch m := marker[1]; {
		case m == 0xFF:
			// A fill byte: the marker is the next byte.
			if _, err := r.Seek(-1, io.SeekCurrent); err != nil {
				return nil, err
			}
			continue
		case m == 0xDA || m == 0xD9:
			return nil, ErrNoExif
		case m == 0x01 || (m >= 0xD0 && m <= 0xD7):
			continue
		}
		var size [2]byte
		if _, err := io.ReadFull(r, size[:]); err != nil {
			return nil, err
		}
		n := int64(binary.BigEndian.Uint16(size[:])) - 2
		if n < 0 {
			return nil, ErrNoExif
		}
		if marker[1] == 0xE1 && n >= int64(len(exifHeader)) {
			payload := make([]byte, n)
			if _, err := io.ReadFull(r, payload); err != nil {
				return nil, err
			}
			if bytes.HasPrefix(payload, exifHeader) {
				return payload, nil
			}
			continue
		}
		if _, err := r.Seek(n, io.SeekCurrent); err != nil {
			return nil, err
		}
	}
}

// pngExif finds the eXIf chunk of a PNG.
func pngExif(r io.ReadSeeker) ([]byte, error) {
	var sig [8]byte
	if _, err := io.ReadFull(r, sig[:]); err != nil {
		return nil, err
	}
	if string(sig[:]) != "\x89PNG\r\n\x1a\n" {
		return nil, ErrNoExif
	}
	for {
		var head [8]byte
		if _, err := io.ReadFull(r, head[:]); err != nil {
			return nil, err
		}
		n := int64(binary.BigEndian.Uint32(head[:4]))
		switch string(head[4:]) {
		case pngEnd:
			return nil, ErrNoExif
		case "eXIf":
			return readChunk(r, n)
		}
		if _, err := r.Seek(n+4, io.SeekCurrent); err != nil {
			return nil, err
		}
	}
}

// webpExif finds the EXIF chunk of a WebP.
func webpExif(r io.ReadSeeker) ([]byte, error) {
	var head [12]byte
	if _, err := io.ReadFull(r, head[:]); err != nil {
		return nil, err
	}
	if string(head[:4]) != "RIFF" || string(head[8:]) != "WEBP" {
		return nil, ErrNoExif
	}
	for {
		var chunk [8]byte
		if _, err := io.ReadFull(r, chunk[:]); err != nil {
			return nil, err
		}
		n := int64(binary.LittleEndian.Uint32(chunk[4:]))
		if string(chunk[:4]) == "EXIF" {
			return readChunk(r, n)
		}
		if _, err := r.Seek(n+n%2, io.SeekCurrent); err != nil {
			return nil, err
		}
	}
}

// readChunk reads the n bytes of an EXIF chunk, refusing one over
// [MaxExifBytes] plus a header.
func readChunk(r io.Reader, n int64) ([]byte, error) {
	if n > MaxExifBytes+int64(len(exifHeader)) {
		return nil, ErrNoExif
	}
	block := make([]byte, n)
	if _, err := io.ReadFull(r, block); err != nil {
		return nil, err
	}
	return block, nil
}

// StripOptions is an alias for usersettingsutil.StripOptions.
type StripOptions = usersettingsutil.StripOptions

// StripSource is what a stripped copy reads from: a file that seeks and reads
// at an offset, as a vfs.File does.
type StripSource interface {
	io.ReaderAt
}

// StrippedFile is a copy of a photo with metadata blanked. It is the same
// length as its source, so it serves Range requests, resumes, and fills a zip
// entry whose size was declared from the source's stat.
type StrippedFile interface {
	io.ReadSeeker
	io.ReaderAt
}

// StripMetadataParams names the photo to strip.
type StripMetadataParams struct {
	// Src is the stored file. It is only read.
	Src StripSource
	// Size is Src's length, from its stat.
	Size int64
	// Options says what goes.
	Options StripOptions
}

// StripMetadataResult is the copy to serve.
type StripMetadataResult struct {
	// Supported is false when the file is not a JPEG, PNG or WebP, which are
	// the formats the stripper can rewrite. File is then the source unchanged,
	// and the caller has to say that nothing was removed.
	Supported bool
	// File reads the copy: the source with every blanked range overlaid. It
	// reads through to Src, so the caller keeps Src open while File is in use.
	File StrippedFile
}

// ErrCannotStrip is returned, wrapping the cause, for a JPEG, PNG or WebP
// whose metadata the stripper could not walk: a truncated or malformed file.
// The copy cannot be vouched for, so the caller must not serve it as
// stripped.
var ErrCannotStrip error = serverutil.NewHttpError(http.StatusUnprocessableEntity, "location could not be removed from this photo")

// ErrTooMuchMetadata is returned for a photo whose metadata the stripper will
// not hold in memory: more segments, or more rewritten bytes, than any camera
// writes. Only a crafted file reaches it, and it arrives inside
// ErrCannotStrip.
var ErrTooMuchMetadata = errors.New("photo carries too much metadata to strip")

// StripMetadata plans a copy of a photo without the metadata opts names. It
// reads only the metadata segments, never the image data, and never
// rewrites the length of anything: tags are removed from their IFD in place
// and their values zeroed, XMP properties are overwritten with spaces, and a
// block that cannot be parsed is zeroed whole (or, in PNG and WebP, renamed
// to a chunk readers skip). The orientation tag and the pixels are kept, so
// the copy looks the same. Memory is bounded by the metadata, at most 64 KiB
// per JPEG segment and maxStripBytes in all.
//
// JPEG covers the secondary images an MPF index lists (an HDR gain map, a
// depth map). The video a motion photo appends after the JPEG is copied as
// it is: videos are out of scope for now.
func StripMetadata(params StripMetadataParams) (StripMetadataResult, error) {
	unchanged := StripMetadataResult{File: io.NewSectionReader(params.Src, 0, params.Size)}
	if !params.Options.Any() {
		return unchanged, nil
	}
	head := make([]byte, 12)
	n, err := params.Src.ReadAt(head, 0)
	if err != nil && !errors.Is(err, io.EOF) {
		return StripMetadataResult{}, fmt.Errorf("read photo header: %w", err)
	}
	head = head[:n]

	p := &stripPlanner{src: params.Src, size: params.Size, opts: params.Options}
	switch {
	case len(head) >= 3 && head[0] == 0xFF && head[1] == 0xD8 && head[2] == 0xFF:
		err = p.planJPEG(0, 0)
	case len(head) >= 8 && string(head[:8]) == pngSignature:
		err = p.planPNG()
	case len(head) >= 12 && string(head[:4]) == "RIFF" && string(head[8:12]) == "WEBP":
		err = p.planWebP()
	default:
		return unchanged, nil
	}
	if err != nil {
		return StripMetadataResult{}, fmt.Errorf("%w: %w", ErrCannotStrip, err)
	}
	return StripMetadataResult{
		Supported: true,
		File:      io.NewSectionReader(&patchedReaderAt{src: params.Src, patches: p.patches}, 0, params.Size),
	}, nil
}

// maxStripBytes bounds the rewritten bytes one photo's plan holds.
const maxStripBytes = 1 << 20

// maxStripBlocks bounds how many segments or chunks one photo's plan walks.
const maxStripBlocks = 4096

// patch overlays a range of the source: data when it is set, n zero bytes
// when it is not.
type patch struct {
	off  int64
	data []byte
	n    int64
}

func (p patch) len() int64 {
	if p.data != nil {
		return int64(len(p.data))
	}
	return p.n
}

// patchedReaderAt reads src with patches laid over it, later ones winning.
type patchedReaderAt struct {
	src     io.ReaderAt
	patches []patch
}

func (r *patchedReaderAt) ReadAt(b []byte, off int64) (int, error) {
	n, err := r.src.ReadAt(b, off)
	end := off + int64(n)
	for _, p := range r.patches {
		lo, hi := max(off, p.off), min(end, p.off+p.len())
		if lo >= hi {
			continue
		}
		dst := b[lo-off : hi-off]
		if p.data != nil {
			copy(dst, p.data[lo-p.off:hi-p.off])
		} else {
			clear(dst)
		}
	}
	return n, err
}

// stripPlanner collects the patches for one photo.
type stripPlanner struct {
	src     io.ReaderAt
	size    int64
	opts    StripOptions
	patches []patch
	bytes   int
	blocks  int
}

// read returns n bytes of the source at off, refusing a range past its end.
func (p *stripPlanner) read(off, n int64) ([]byte, error) {
	if off < 0 || n < 0 || off+n > p.size {
		return nil, fmt.Errorf("metadata at %d runs past the end of the file", off)
	}
	if p.bytes+int(n) > maxStripBytes {
		return nil, ErrTooMuchMetadata
	}
	b := make([]byte, n)
	if _, err := p.src.ReadAt(b, off); err != nil {
		return nil, fmt.Errorf("read metadata: %w", err)
	}
	return b, nil
}

// step counts one segment or chunk walked.
func (p *stripPlanner) step() error {
	p.blocks++
	if p.blocks > maxStripBlocks {
		return ErrTooMuchMetadata
	}
	return nil
}

// set overlays data at off.
func (p *stripPlanner) set(off int64, data []byte) error {
	p.bytes += len(data)
	if p.bytes > maxStripBytes {
		return ErrTooMuchMetadata
	}
	p.patches = append(p.patches, patch{off: off, data: data})
	return nil
}

// zero overlays n zero bytes at off.
func (p *stripPlanner) zero(off, n int64) {
	p.patches = append(p.patches, patch{off: off, n: n})
}

// stripTIFFBlock strips an EXIF TIFF structure held in b, reporting whether
// anything changed. A structure it cannot parse is zeroed whole, which drops
// every tag, orientation included: the location goes either way.
func (p *stripPlanner) stripTIFFBlock(b []byte) bool {
	orig := slices.Clone(b)
	if err := stripTIFF(b, p.opts); err != nil {
		clear(b)
	}
	return !slices.Equal(orig, b)
}

// TIFF tags the stripper knows.
const (
	tagGPSInfo = 0x8825
)

// cameraTags are the tags StripOptions.Camera removes, from IFD0 and the EXIF
// IFD alike.
var cameraTags = map[uint16]bool{
	0x010F: true, // Make
	0x0110: true, // Model
	0x927C: true, // MakerNote
	0xA430: true, // CameraOwnerName
	0xA431: true, // BodySerialNumber
	0xA432: true, // LensSpecification
	0xA433: true, // LensMake
	0xA434: true, // LensModel
	0xA435: true, // LensSerialNumber
	0xC62F: true, // CameraSerialNumber (DNG)
}

// tiffTypeSizes is the byte size of each TIFF field type.
var tiffTypeSizes = map[uint16]uint32{
	1: 1, 2: 1, 6: 1, 7: 1,
	3: 2, 8: 2,
	4: 4, 9: 4, 11: 4, 13: 4,
	5: 8, 10: 8, 12: 8,
}

// tiffBlock is a TIFF structure read whole: an EXIF segment or chunk.
type tiffBlock struct {
	b  []byte
	bo binary.ByteOrder
}

var errBadTIFF = errors.New("malformed TIFF structure")

func newTIFFBlock(b []byte) (tiffBlock, uint32, error) {
	if len(b) < 8 {
		return tiffBlock{}, 0, errBadTIFF
	}
	var bo binary.ByteOrder
	switch string(b[:2]) {
	case "II":
		bo = binary.LittleEndian
	case "MM":
		bo = binary.BigEndian
	default:
		return tiffBlock{}, 0, errBadTIFF
	}
	if bo.Uint16(b[2:4]) != 42 {
		return tiffBlock{}, 0, errBadTIFF
	}
	return tiffBlock{b: b, bo: bo}, bo.Uint32(b[4:8]), nil
}

// ifdEntry is one 12-byte IFD entry.
type ifdEntry struct {
	tag   uint16
	typ   uint16
	count uint32
	// value is the entry's last four bytes: the value itself, or its offset.
	value uint32
	raw   []byte
}

// valueRange returns where the entry's value sits out of line, or ok false
// when it fits in the entry.
func (e ifdEntry) valueRange(t tiffBlock) (off, n uint32, ok bool, err error) {
	size, known := tiffTypeSizes[e.typ]
	if !known {
		return 0, 0, false, errBadTIFF
	}
	total := uint64(size) * uint64(e.count)
	if total <= 4 {
		return 0, 0, false, nil
	}
	if uint64(e.value)+total > uint64(len(t.b)) {
		return 0, 0, false, errBadTIFF
	}
	return e.value, uint32(total), true, nil
}

// ifd reads the IFD at off: its entries and the offset of the next one.
func (t tiffBlock) ifd(off uint32) ([]ifdEntry, uint32, error) {
	if uint64(off)+2 > uint64(len(t.b)) {
		return nil, 0, errBadTIFF
	}
	n := uint32(t.bo.Uint16(t.b[off:]))
	end := uint64(off) + 2 + 12*uint64(n) + 4
	if end > uint64(len(t.b)) {
		return nil, 0, errBadTIFF
	}
	entries := make([]ifdEntry, n)
	for i := range entries {
		raw := t.b[off+2+12*uint32(i) : off+2+12*uint32(i)+12]
		entries[i] = ifdEntry{
			tag:   t.bo.Uint16(raw[0:2]),
			typ:   t.bo.Uint16(raw[2:4]),
			count: t.bo.Uint32(raw[4:8]),
			value: t.bo.Uint32(raw[8:12]),
			raw:   slices.Clone(raw),
		}
	}
	return entries, t.bo.Uint32(t.b[end-4:]), nil
}

// removeTags drops the entries drop selects from the IFD at off, zeroing
// their out-of-line values. The kept entries move up, the next-IFD offset
// follows them, and the freed bytes at the end are zeroed, so nothing moves
// that another offset points at.
func (t tiffBlock) removeTags(off uint32, drop func(ifdEntry) bool) error {
	entries, next, err := t.ifd(off)
	if err != nil {
		return err
	}
	kept := entries[:0:0]
	for _, e := range entries {
		if !drop(e) {
			kept = append(kept, e)
			continue
		}
		vOff, vLen, outOfLine, err := e.valueRange(t)
		if err != nil {
			return err
		}
		if outOfLine {
			clear(t.b[vOff : vOff+vLen])
		}
	}
	if len(kept) == len(entries) {
		return nil
	}
	region := t.b[off : off+2+12*uint32(len(entries))+4]
	clear(region)
	t.bo.PutUint16(region[0:2], uint16(len(kept)))
	for i, e := range kept {
		copy(region[2+12*i:], e.raw)
	}
	t.bo.PutUint32(region[2+12*len(kept):], next)
	return nil
}

// blankIFD zeroes the IFD at off and every out-of-line value it holds.
func (t tiffBlock) blankIFD(off uint32) error {
	entries, _, err := t.ifd(off)
	if err != nil {
		return err
	}
	for _, e := range entries {
		vOff, vLen, outOfLine, err := e.valueRange(t)
		if err != nil {
			return err
		}
		if outOfLine {
			clear(t.b[vOff : vOff+vLen])
		}
	}
	clear(t.b[off : off+2+12*uint32(len(entries))+4])
	return nil
}

// stripTIFF removes what opts names from the EXIF TIFF structure in b, in
// place and without changing its length. It walks IFD0 and the IFDs chained
// after it (the thumbnail's IFD1), and the EXIF IFD they point at.
func stripTIFF(b []byte, opts StripOptions) error {
	t, off, err := newTIFFBlock(b)
	if err != nil {
		return err
	}
	seen := map[uint32]bool{}
	for off != 0 {
		if seen[off] || len(seen) > 8 {
			return errBadTIFF
		}
		seen[off] = true
		entries, next, err := t.ifd(off)
		if err != nil {
			return err
		}
		for _, e := range entries {
			switch {
			case e.tag == tagGPSInfo && opts.Location:
				if err := t.blankIFD(e.value); err != nil {
					return err
				}
			case e.tag == tagExifIFD && opts.Camera:
				if err := t.removeTags(e.value, func(e ifdEntry) bool { return cameraTags[e.tag] }); err != nil {
					return err
				}
			}
		}
		if err := t.removeTags(off, func(e ifdEntry) bool {
			return (opts.Location && e.tag == tagGPSInfo) || (opts.Camera && cameraTags[e.tag])
		}); err != nil {
			return err
		}
		off = next
	}
	return nil
}

// xmpOpenTag matches the opening tag of an XMP property element, or a whole
// attribute, capturing its qualified name. Element and attribute forms are
// told apart by the first byte.
var (
	xmpElement   = regexp.MustCompile(`<([A-Za-z][\w.-]*:[A-Za-z][\w.-]*)[\s/>]`)
	xmpAttribute = regexp.MustCompile(`\s([A-Za-z][\w.-]*:[A-Za-z][\w.-]*)\s*=\s*("[^"]*"|'[^']*')`)
)

// xmpCameraNames are the XMP property names, without their prefix, that
// StripOptions.Camera removes: tiff:, exifEX: and aux: spell the EXIF camera
// tags this way.
var xmpCameraNames = map[string]bool{
	"Make": true, "Model": true, "SerialNumber": true, "InternalSerialNumber": true,
	"BodySerialNumber": true, "CameraOwnerName": true, "OwnerName": true,
	"Lens": true, "LensID": true, "LensInfo": true, "LensMake": true, "LensModel": true,
	"LensSerialNumber": true, "LensSpecification": true,
}

// xmpDrops reports whether the XMP property qualified goes under opts. Location
// is every property whose local name starts with GPS in any case, which
// covers exif:GPSLatitude and the drone vendors' GpsLatitude alike.
func xmpDrops(qualified string, opts StripOptions) bool {
	local := qualified[strings.IndexByte(qualified, ':')+1:]
	return (opts.Location && strings.HasPrefix(strings.ToLower(local), "gps")) ||
		(opts.Camera && xmpCameraNames[local])
}

// blankXMP overwrites the properties opts names in the XMP packet b with
// spaces, in place. Spaces stand where an attribute or an element was, which
// keeps the packet well-formed XML at the same length.
func blankXMP(b []byte, opts StripOptions) {
	for _, m := range xmpAttribute.FindAllSubmatchIndex(b, -1) {
		if xmpDrops(string(b[m[2]:m[3]]), opts) {
			fillSpaces(b[m[0]:m[1]])
		}
	}
	for pos := 0; pos < len(b); {
		m := xmpElement.FindSubmatchIndex(b[pos:])
		if m == nil {
			return
		}
		start, qualified := pos+m[0], string(b[pos+m[2]:pos+m[3]])
		pos += m[1]
		if !xmpDrops(qualified, opts) {
			continue
		}
		gt := indexFrom(b, ">", start)
		if gt < 0 {
			return
		}
		end := gt + 1
		if b[gt-1] != '/' {
			closing := "</" + qualified + ">"
			c := indexFrom(b, closing, end)
			if c < 0 {
				return
			}
			end = c + len(closing)
		}
		fillSpaces(b[start:end])
		pos = end
	}
}

func indexFrom(b []byte, s string, from int) int {
	i := strings.Index(string(b[from:]), s)
	if i < 0 {
		return -1
	}
	return from + i
}

func fillSpaces(b []byte) {
	for i := range b {
		b[i] = ' '
	}
}

// JPEG segment payload prefixes the stripper rewrites.
var (
	jpegExifPrefix   = []byte("Exif\x00\x00")
	jpegXMPPrefix    = []byte("http://ns.adobe.com/xap/1.0/\x00")
	jpegExtXMPPrefix = []byte("http://ns.adobe.com/xmp/extension/\x00")
	jpegMPFPrefix    = []byte("MPF\x00")
)

// tagMPEntry is the MPF index tag listing the images in a multi-picture JPEG.
const tagMPEntry = 0xB002

// maxMPFImages bounds how many secondary images an MPF index may name.
const maxMPFImages = 16

// planJPEG walks the marker segments of the JPEG starting at base, up to its
// first scan, and plans the rewrite of every EXIF and XMP segment. At depth 0
// it follows the MPF index into the secondary images, which carry EXIF of
// their own.
func (p *stripPlanner) planJPEG(base int64, depth int) error {
	soi, err := p.read(base, 2)
	if err != nil {
		return err
	}
	if soi[0] != 0xFF || soi[1] != 0xD8 {
		return fmt.Errorf("no JPEG at %d", base)
	}
	pos := base + 2
	for {
		if err := p.step(); err != nil {
			return err
		}
		hdr, err := p.read(pos, 2)
		if err != nil {
			return err
		}
		if hdr[0] != 0xFF {
			return fmt.Errorf("no JPEG marker at %d", pos)
		}
		marker := hdr[1]
		switch {
		case marker == 0xFF: // fill byte
			pos++
			continue
		case marker == 0xD9, marker == 0xDA: // end of image, start of scan
			return nil
		case marker == 0x01, marker >= 0xD0 && marker <= 0xD7: // no length
			pos += 2
			continue
		}
		lenBytes, err := p.read(pos+2, 2)
		if err != nil {
			return err
		}
		segLen := int64(binary.BigEndian.Uint16(lenBytes))
		if segLen < 2 {
			return fmt.Errorf("JPEG segment at %d has length %d", pos, segLen)
		}
		dataOff, dataLen := pos+4, segLen-2
		pos += 2 + segLen
		if marker != 0xE1 && (marker != 0xE2 || depth > 0) {
			continue
		}
		data, err := p.read(dataOff, dataLen)
		if err != nil {
			return err
		}
		switch {
		case marker == 0xE2 && bytes.HasPrefix(data, jpegMPFPrefix):
			if err := p.planMPF(data[len(jpegMPFPrefix):], dataOff+int64(len(jpegMPFPrefix))); err != nil {
				return err
			}
		case marker != 0xE1:
		case bytes.HasPrefix(data, jpegExifPrefix):
			if p.stripTIFFBlock(data[len(jpegExifPrefix):]) {
				if err := p.set(dataOff, data); err != nil {
					return err
				}
			}
		case bytes.HasPrefix(data, jpegXMPPrefix), bytes.HasPrefix(data, jpegExtXMPPrefix):
			orig := bytes.Clone(data)
			blankXMP(data, p.opts)
			if !bytes.Equal(orig, data) {
				if err := p.set(dataOff, data); err != nil {
					return err
				}
			}
		}
	}
}

// planMPF plans the secondary images an MPF index lists. mp is the MP
// header's TIFF structure, which sits at base in the file; image offsets
// count from it. An index it cannot read is skipped: the primary image is
// stripped either way, and a secondary image it cannot find is one no viewer
// can find either.
func (p *stripPlanner) planMPF(mp []byte, base int64) error {
	t, off, err := newTIFFBlock(mp)
	if err != nil {
		return nil
	}
	entries, _, err := t.ifd(off)
	if err != nil {
		return nil
	}
	for _, e := range entries {
		if e.tag != tagMPEntry {
			continue
		}
		vOff, vLen, outOfLine, err := e.valueRange(t)
		if err != nil || !outOfLine || vLen%16 != 0 || vLen/16 > maxMPFImages {
			return nil
		}
		for i := uint32(0); i < vLen/16; i++ {
			imgOff := t.bo.Uint32(mp[vOff+16*i+8:])
			if imgOff == 0 { // the primary image
				continue
			}
			if err := p.planJPEG(base+int64(imgOff), 1); err != nil {
				return err
			}
		}
	}
	return nil
}

const pngSignature = "\x89PNG\r\n\x1a\n"

// pngDeadChunk is the type a PNG chunk is renamed to when it has to go whole:
// ancillary, private and safe to copy, so every reader skips it.
var pngDeadChunk = []byte("quKr")

// pngRawProfiles are the text keywords under which ImageMagick and exiftool
// write EXIF or XMP as hex text.
var pngRawProfiles = map[string]bool{
	"Raw profile type exif": true,
	"Raw profile type APP1": true,
	"Raw profile type xmp":  true,
}

// planPNG plans the rewrite of a PNG's eXIf chunk and its XMP. A chunk whose
// data changes gets its CRC rewritten. A chunk that cannot be rewritten in
// place goes whole: renamed to pngDeadChunk, its data zeroed.
func (p *stripPlanner) planPNG() error {
	for pos := int64(len(pngSignature)); pos+12 <= p.size; {
		if err := p.step(); err != nil {
			return err
		}
		hdr, err := p.read(pos, 8)
		if err != nil {
			return err
		}
		length := int64(binary.BigEndian.Uint32(hdr[:4]))
		typ := string(hdr[4:8])
		dataOff := pos + 8
		if dataOff+length+4 > p.size {
			return errors.New("PNG chunk runs past the end of the file")
		}
		if typ == "IEND" {
			return nil
		}
		chunkPos := pos
		pos = dataOff + length + 4
		if typ != "eXIf" && typ != "iTXt" && typ != "tEXt" && typ != "zTXt" {
			continue
		}
		if typ != "eXIf" {
			kw, err := p.read(dataOff, min(length, 80))
			if err != nil {
				return err
			}
			keyword, _, _ := bytes.Cut(kw, []byte{0})
			switch {
			case pngRawProfiles[string(keyword)]:
				p.killPNGChunk(chunkPos, length)
				continue
			case typ != "iTXt" || string(keyword) != "XML:com.adobe.xmp":
				continue
			}
		}
		if length > maxStripBytes/2 {
			p.killPNGChunk(chunkPos, length)
			continue
		}
		data, err := p.read(dataOff, length)
		if err != nil {
			return err
		}
		orig := bytes.Clone(data)
		if typ == "eXIf" {
			if !p.stripTIFFBlock(data) {
				continue
			}
		} else if !p.blankPNGText(data) {
			p.killPNGChunk(chunkPos, length)
			continue
		}
		if bytes.Equal(orig, data) {
			continue
		}
		crc := crc32.NewIEEE()
		crc.Write(hdr[4:8])
		crc.Write(data)
		if err := p.set(dataOff, append(data, crc.Sum(nil)...)); err != nil {
			return err
		}
	}
	return nil
}

// blankPNGText blanks the XMP an iTXt chunk holds, in place. It returns false
// when the text is compressed, which cannot be rewritten at the same length.
func (p *stripPlanner) blankPNGText(data []byte) bool {
	// keyword \0 compression-flag compression-method language \0 translated \0 text
	_, rest, ok := bytes.Cut(data, []byte{0})
	if !ok || len(rest) < 2 || rest[0] != 0 {
		return false
	}
	_, rest, ok = bytes.Cut(rest[2:], []byte{0})
	if !ok {
		return false
	}
	_, text, ok := bytes.Cut(rest, []byte{0})
	if !ok {
		return false
	}
	blankXMP(text, p.opts)
	return true
}

// killPNGChunk renames the chunk at pos to pngDeadChunk and zeroes its data,
// writing the CRC the zeroed chunk needs.
func (p *stripPlanner) killPNGChunk(pos, length int64) {
	crc := crc32.Update(0, crc32.IEEETable, pngDeadChunk)
	zeros := make([]byte, 4096)
	for left := length; left > 0; left -= int64(len(zeros)) {
		crc = crc32.Update(crc, crc32.IEEETable, zeros[:min(left, int64(len(zeros)))])
	}
	p.patches = append(p.patches, patch{off: pos + 4, data: pngDeadChunk})
	p.zero(pos+8, length)
	p.patches = append(p.patches, patch{off: pos + 8 + length, data: binary.BigEndian.AppendUint32(nil, crc)})
}

// webpDeadChunk is the FourCC a WebP chunk is renamed to when it has to go
// whole. Readers skip chunks they do not know.
var webpDeadChunk = []byte("QKIL")

// planWebP plans the rewrite of a WebP's EXIF and XMP chunks.
func (p *stripPlanner) planWebP() error {
	for pos := int64(12); pos+8 <= p.size; {
		if err := p.step(); err != nil {
			return err
		}
		hdr, err := p.read(pos, 8)
		if err != nil {
			return err
		}
		length := int64(binary.LittleEndian.Uint32(hdr[4:8]))
		typ := string(hdr[:4])
		dataOff := pos + 8
		if dataOff+length > p.size {
			return errors.New("WebP chunk runs past the end of the file")
		}
		chunkPos := pos
		pos = dataOff + length + length%2
		if typ != "EXIF" && typ != "XMP " {
			continue
		}
		if length > maxStripBytes/2 {
			p.patches = append(p.patches, patch{off: chunkPos, data: webpDeadChunk})
			p.zero(dataOff, length)
			continue
		}
		data, err := p.read(dataOff, length)
		if err != nil {
			return err
		}
		orig := bytes.Clone(data)
		if typ == "EXIF" {
			// Some writers put JPEG's "Exif\0\0" in front of the TIFF header.
			p.stripTIFFBlock(bytes.TrimPrefix(data, jpegExifPrefix))
		} else {
			blankXMP(data, p.opts)
		}
		if !bytes.Equal(orig, data) {
			if err := p.set(dataOff, data); err != nil {
				return err
			}
		}
	}
	return nil
}

// MotionVideoMissing is the [MotionVideoInfo] reason for a photo whose
// metadata says it carries a video that is not in the file: an app that edited
// or shared the photo kept the note and dropped the video.
const MotionVideoMissing = "missing"

// ErrMotionVideoMissing is returned by [FindMotionVideo] for a photo that
// says it carries a video where no video is found.
var ErrMotionVideoMissing = errors.New("the photo names an embedded video that is not in the file")

// ErrNoMotionVideo is returned by [OpenMotionVideo] for a photo with no video
// embedded in it.
var ErrNoMotionVideo = errors.New("the photo has no embedded video")

// MotionVideo locates the video embedded in a motion photo, the kind an
// Android phone writes into the same file as the still. Both are in bytes;
// the zero value is a photo with none.
type MotionVideo struct {
	Offset int64
	Length int64
}

// MotionVideoInfo describes a motion photo's embedded video for the viewer.
type MotionVideoInfo struct {
	// Size is the video's length in bytes, zero when Reason is
	// [MotionVideoMissing].
	Size int64 `json:"size"`
	// DurationMs is the video's length in milliseconds.
	DurationMs int64 `json:"durationMs,omitempty"`
	// VideoCodec is the video's codec under ffprobe's name, such as "h264" or
	// "hevc", for a client to say what its player could not play.
	VideoCodec string `json:"videoCodec,omitempty"`
	// Reason is empty for a video the device read, and otherwise why it
	// cannot be played: "missing", or a videoutil.Reason ("damaged",
	// "unsupported_format").
	Reason string `json:"reason,omitempty" enum:"missing,damaged,unsupported_format"`
}

// Bounds on what the detector reads. None of them is a size a file declares:
// a file that asks for more is treated as holding no video.
const (
	// maxMotionSegments bounds the JPEG segments and ISO BMFF boxes walked.
	maxMotionSegments = 256
	// maxXMPBytes is the most a JPEG segment holds, which bounds an XMP packet.
	maxXMPBytes = 1 << 16
	// maxSEFDirBytes bounds the directory of a Samsung trailer.
	maxSEFDirBytes = 1 << 16
	// maxSEFNameBytes bounds the name of one entry in that trailer.
	maxSEFNameBytes = 64
)

// xmpSignature opens the JPEG APP1 segment that holds the XMP packet.
const xmpSignature = "http://ns.adobe.com/xap/1.0/\x00"

// sefMotionName names the trailer entry a Samsung phone keeps the video in.
const sefMotionName = "MotionPhoto_Data"

var (
	// microVideoOffsetPattern reads the older camera note: the video's
	// distance from the end of the file, as an attribute or an element.
	microVideoOffsetPattern = regexp.MustCompile(`MicroVideoOffset(?:\s*=\s*["']|>)(\d+)`)
	// motionPhotoPattern reads the flag both camera notes set on a photo that
	// carries a video.
	motionPhotoPattern = regexp.MustCompile(`(?:MotionPhoto|MicroVideo)(?:\s*=\s*["']|>)1`)
	// containerItemPattern picks out each entry of the newer note's list of
	// what follows the still in the file.
	containerItemPattern = regexp.MustCompile(`<[A-Za-z]+:Item\b[^>]*>`)
	itemMimePattern      = regexp.MustCompile(`:Mime\s*=\s*["']([^"']+)["']`)
	itemLengthPattern    = regexp.MustCompile(`:Length\s*=\s*["'](\d+)["']`)
)

// FindMotionVideo looks in the photo r, size bytes long and named relPath,
// for a video embedded beside the still. It reads the photo's headers and
// trailer only, a few kilobytes whatever the file's size, and changes
// nothing.
//
// Three layouts are read: the offset an Android camera notes in a JPEG's XMP
// (the video's distance from the end of the file, or the length of each part
// following the still), the box an Android camera appends to a HEIC, and the
// trailer a Samsung camera appends to either. Wherever one points has to
// start like an MP4 to count.
//
// A photo with no video is the zero MotionVideo and a nil error. One whose
// XMP names a video that is not where it says is [ErrMotionVideoMissing]. Any
// other error is a failed read.
func FindMotionVideo(r io.ReaderAt, size int64, relPath string) (MotionVideo, error) {
	if !canHaveLiveVideo(relPath) {
		return MotionVideo{}, nil
	}
	head := make([]byte, 12)
	if n, err := r.ReadAt(head, 0); err != nil && n < len(head) {
		if errors.Is(err, io.EOF) {
			return MotionVideo{}, nil
		}
		return MotionVideo{}, fmt.Errorf("read photo header: %w", err)
	}

	claimed := false
	switch {
	case head[0] == 0xFF && head[1] == 0xD8:
		xmp, err := jpegXMP(r, size)
		if err != nil {
			return MotionVideo{}, err
		}
		for _, noted := range xmpVideos(xmp, size) {
			if video, ok, err := mp4At(r, noted.Offset, noted.Length, size); err != nil || ok {
				return video, err
			}
		}
		claimed = motionPhotoPattern.Match(xmp)
	case string(head[4:8]) == "ftyp":
		if video, ok, err := heicMotionBox(r, size); err != nil || ok {
			return video, err
		}
	}
	if video, ok, err := sefMotionVideo(r, size); err != nil || ok {
		return video, err
	}
	if claimed {
		return MotionVideo{}, ErrMotionVideoMissing
	}
	return MotionVideo{}, nil
}

// OpenMotionVideoParams names a motion photo and how to reach it.
type OpenMotionVideoParams struct {
	// Ctx bounds the VFS calls.
	Ctx context.Context
	// Registry holds one namespace per device.
	Registry vfs.Registry
	// Serial is the device serial the file belongs to, empty for local files.
	Serial string
	// RelPath is the photo's path relative to its files directory.
	RelPath string
	// Lensfun matches the photo's EXIF against the external lensfun XML
	// database (#4510); nil skips matching.
	Lensfun *LensfunSource
}

// OpenMotionVideoResult is a motion photo's embedded video, open for reading.
type OpenMotionVideoResult struct {
	// Video reads the embedded video alone, from its first byte to its last,
	// at any offset. Closing it closes the photo it reads out of.
	Video vfs.File
	// Size is the video's length in bytes.
	Size int64
	// Name is a file name for the video: the photo's, ending in .mp4.
	Name string
	// ModTime is the photo's modification time.
	ModTime time.Time
}

// OpenMotionVideo opens the video embedded in the photo at RelPath, found
// again in the file itself rather than taken from what was recorded about it,
// so a file replaced since is never read at a stale offset. Nothing is
// copied: the result reads the video's bytes out of the photo.
//
// A missing photo is [storageutil.ErrPathNotFound], a relPath that escapes
// its files directory [ErrInvalidRelPath], a photo with no video
// [ErrNoMotionVideo], and one naming a video that is not there
// [ErrMotionVideoMissing]. The caller closes Video.
func OpenMotionVideo(params OpenMotionVideoParams) (OpenMotionVideoResult, error) {
	fsys, err := vfs.FilesFS(params.Registry, params.Serial)
	if err != nil {
		return OpenMotionVideoResult{}, fmt.Errorf("%w: %s", storageutil.ErrPathNotFound, params.RelPath)
	}
	if accessutil.Canonical(params.RelPath) == "" {
		return OpenMotionVideoResult{}, ErrInvalidRelPath
	}
	fi, err := fsys.Stat(params.Ctx, params.RelPath)
	if err == nil && fi.IsDir {
		err = vfs.ErrNotFound
	}
	var f vfs.File
	if err == nil {
		f, err = fsys.Open(params.Ctx, params.RelPath)
	}
	switch {
	case errors.Is(err, vfs.ErrNotFound):
		return OpenMotionVideoResult{}, fmt.Errorf("%w: %s", storageutil.ErrPathNotFound, params.RelPath)
	case errors.Is(err, vfs.ErrPermissionDenied):
		return OpenMotionVideoResult{}, ErrInvalidRelPath
	case err != nil:
		return OpenMotionVideoResult{}, err
	}
	video, err := FindMotionVideo(f, fi.Size, params.RelPath)
	if err == nil && video.Length == 0 {
		err = ErrNoMotionVideo
	}
	if err != nil {
		_ = f.Close()
		return OpenMotionVideoResult{}, err
	}
	name := path.Base(params.RelPath)
	return OpenMotionVideoResult{
		Video:   motionVideoFile{SectionReader: io.NewSectionReader(f, video.Offset, video.Length), photo: f},
		Size:    video.Length,
		Name:    strings.TrimSuffix(name, path.Ext(name)) + ".mp4",
		ModTime: fi.ModTime,
	}, nil
}

// motionVideoFile reads a motion photo's video out of the photo. It is a
// vfs.File, so the video path probes and serves it as it does a video file.
type motionVideoFile struct {
	*io.SectionReader
	photo io.Closer
}

// Close closes the photo the video is read out of.
func (f motionVideoFile) Close() error {
	return f.photo.Close()
}

// describeMotionVideo reports on the video embedded in the open photo f for
// [Metadata], probing it the way a video file is probed. A photo with no
// video is nil. A read that failed is an error, and the photo is then
// described without its video.
func describeMotionVideo(ctx context.Context, f vfs.File, size int64, relPath string) (*MotionVideoInfo, error) {
	video, err := FindMotionVideo(f, size, relPath)
	switch {
	case errors.Is(err, ErrMotionVideoMissing):
		return &MotionVideoInfo{Reason: MotionVideoMissing}, nil
	case err != nil:
		return nil, err
	case video.Length == 0:
		return nil, nil
	}
	info := &MotionVideoInfo{Size: video.Length}
	probed, err := videos.ProbeSource(ctx, videos.Source{
		// The photo stays the caller's to close.
		File: motionVideoFile{SectionReader: io.NewSectionReader(f, video.Offset, video.Length), photo: io.NopCloser(nil)},
		Size: video.Length,
		Name: path.Base(relPath) + ".mp4",
	})
	if err != nil {
		reason := videos.ReasonOf(err)
		if reason == videos.ReasonNone {
			return nil, err
		}
		info.Reason = string(reason)
		return info, nil
	}
	info.DurationMs = probed.Duration.Milliseconds()
	info.VideoCodec = probed.VideoCodec
	return info, nil
}

// readMotionVideoBytes is what photo_hashes records about the photo source:
// the size of its embedded video, 0 when it has none or names one that is
// missing. The second result is false when source could not be looked at, and
// nothing should be recorded.
func readMotionVideoBytes(source io.ReadSeeker, relPath string) (int64, bool) {
	r, ok := source.(io.ReaderAt)
	if !ok {
		return 0, false
	}
	size, err := source.Seek(0, io.SeekEnd)
	if err != nil {
		return 0, false
	}
	video, err := FindMotionVideo(r, size, relPath)
	if err != nil && !errors.Is(err, ErrMotionVideoMissing) {
		return 0, false
	}
	return video.Length, true
}

// readFullAt reads len(buf) bytes at offset, reporting false for a range that
// runs past the end of the file.
func readFullAt(r io.ReaderAt, buf []byte, offset, size int64) (bool, error) {
	if offset < 0 || offset+int64(len(buf)) > size {
		return false, nil
	}
	if n, err := r.ReadAt(buf, offset); n < len(buf) {
		if err == nil || errors.Is(err, io.EOF) {
			return false, nil
		}
		return false, fmt.Errorf("read photo: %w", err)
	}
	return true, nil
}

// mp4At reports the video at offset, length bytes long, when those bytes are
// inside the file and start with an MP4's file type box.
func mp4At(r io.ReaderAt, offset, length, size int64) (MotionVideo, bool, error) {
	if offset <= 0 || length < 8 || offset+length > size {
		return MotionVideo{}, false, nil
	}
	head := make([]byte, 8)
	ok, err := readFullAt(r, head, offset, size)
	if err != nil || !ok || string(head[4:8]) != "ftyp" {
		return MotionVideo{}, false, err
	}
	return MotionVideo{Offset: offset, Length: length}, true, nil
}

// jpegXMP returns the XMP packet of a JPEG, or nil when it has none, walking
// the segments ahead of the image data.
func jpegXMP(r io.ReaderAt, size int64) ([]byte, error) {
	offset := int64(2)
	header := make([]byte, 4)
	for range maxMotionSegments {
		ok, err := readFullAt(r, header, offset, size)
		if err != nil || !ok {
			return nil, err
		}
		marker := header[1]
		// Start of scan: the image data follows, and no metadata after it.
		if header[0] != 0xFF || marker == 0xDA || marker == 0xD9 {
			return nil, nil
		}
		length := int64(binary.BigEndian.Uint16(header[2:4]))
		if length < 2 {
			return nil, nil
		}
		if marker == 0xE1 && length-2 > int64(len(xmpSignature)) && length-2 <= maxXMPBytes {
			payload := make([]byte, length-2)
			ok, err := readFullAt(r, payload, offset+4, size)
			if err != nil || !ok {
				return nil, err
			}
			if bytes.HasPrefix(payload, []byte(xmpSignature)) {
				return payload[len(xmpSignature):], nil
			}
		}
		offset += 2 + length
	}
	return nil, nil
}

// xmpVideos returns where an XMP packet says the embedded video is, likeliest
// first. The newer note lists what follows the still, each part
// with its length and the last one ending the file, so a video starts its own
// length and every later part's ahead of the end. The older note gives the
// distance from the end outright, and its video runs to the end.
func xmpVideos(xmp []byte, size int64) []MotionVideo {
	var videos []MotionVideo
	items := containerItemPattern.FindAll(xmp, -1)
	fromEnd := int64(0)
	for i := len(items) - 1; i >= 0; i-- {
		length := int64(0)
		if m := itemLengthPattern.FindSubmatch(items[i]); m != nil {
			length, _ = strconv.ParseInt(string(m[1]), 10, 64)
		}
		fromEnd += length
		mime := itemMimePattern.FindSubmatch(items[i])
		if mime != nil && strings.HasPrefix(string(mime[1]), "video/") && length > 0 {
			videos = append(videos, MotionVideo{Offset: size - fromEnd, Length: length})
		}
	}
	if m := microVideoOffsetPattern.FindSubmatch(xmp); m != nil {
		if fromEnd, err := strconv.ParseInt(string(m[1]), 10, 64); err == nil && fromEnd > 0 {
			videos = append(videos, MotionVideo{Offset: size - fromEnd, Length: fromEnd})
		}
	}
	return videos
}

// heicMotionBox finds the top-level box an Android camera appends to a HEIC
// to hold its video.
func heicMotionBox(r io.ReaderAt, size int64) (MotionVideo, bool, error) {
	offset, length, ok, err := topLevelBox(r, size, "mpvd")
	if err != nil || !ok {
		return MotionVideo{}, false, err
	}
	return mp4At(r, offset, length, size)
}

// topLevelBox is where the contents of the first top-level box of type kind
// sit in the ISO media file r holds, and whether there is one among the first
// [maxMotionSegments].
func topLevelBox(r io.ReaderAt, size int64, kind string) (offset, length int64, found bool, err error) {
	header := make([]byte, 16)
	for range maxMotionSegments {
		ok, err := readFullAt(r, header[:8], offset, size)
		if err != nil || !ok {
			return 0, 0, false, err
		}
		boxSize := int64(binary.BigEndian.Uint32(header[:4]))
		headerSize := int64(8)
		switch boxSize {
		case 0:
			// The box runs to the end of the file.
			boxSize = size - offset
		case 1:
			ok, err := readFullAt(r, header[8:], offset+8, size)
			if err != nil || !ok {
				return 0, 0, false, err
			}
			boxSize = int64(binary.BigEndian.Uint64(header[8:]))
			headerSize = 16
		}
		if boxSize < headerSize || boxSize > size-offset {
			return 0, 0, false, nil
		}
		if string(header[4:8]) == kind {
			return offset + headerSize, boxSize - headerSize, true, nil
		}
		offset += boxSize
	}
	return 0, 0, false, nil
}

// sefMotionVideo finds the video in the trailer a Samsung camera appends to
// a photo. The trailer ends with a directory, itself followed by its length
// and the tag SEFT. Each directory entry gives its data's distance back from
// the directory and its size, and the data opens with the entry's name.
func sefMotionVideo(r io.ReaderAt, size int64) (MotionVideo, bool, error) {
	tail := make([]byte, 8)
	ok, err := readFullAt(r, tail, size-8, size)
	if err != nil || !ok || string(tail[4:]) != "SEFT" {
		return MotionVideo{}, false, err
	}
	dirLen := int64(binary.LittleEndian.Uint32(tail[:4]))
	if dirLen < 12 || dirLen > maxSEFDirBytes {
		return MotionVideo{}, false, nil
	}
	dirPos := size - 8 - dirLen
	dir := make([]byte, dirLen)
	ok, err = readFullAt(r, dir, dirPos, size)
	if err != nil || !ok || string(dir[:4]) != "SEFH" {
		return MotionVideo{}, false, err
	}
	count := int64(binary.LittleEndian.Uint32(dir[8:12]))
	for i := range count {
		entry := 12 + i*12
		if entry+12 > dirLen {
			break
		}
		back := int64(binary.LittleEndian.Uint32(dir[entry+4 : entry+8]))
		entrySize := int64(binary.LittleEndian.Uint32(dir[entry+8 : entry+12]))
		dataPos := dirPos - back
		head := make([]byte, 8)
		ok, err := readFullAt(r, head, dataPos, size)
		if err != nil {
			return MotionVideo{}, false, err
		}
		if !ok {
			continue
		}
		nameLen := int64(binary.LittleEndian.Uint32(head[4:]))
		if nameLen != int64(len(sefMotionName)) || nameLen > maxSEFNameBytes {
			continue
		}
		name := make([]byte, nameLen)
		ok, err = readFullAt(r, name, dataPos+8, size)
		if err != nil {
			return MotionVideo{}, false, err
		}
		if !ok || string(name) != sefMotionName {
			continue
		}
		return mp4At(r, dataPos+8+nameLen, entrySize-8-nameLen, dirPos)
	}
	return MotionVideo{}, false, nil
}

// ErrNoClip reports that a photo has no companion clip beside it, none the
// caller may read, and no video embedded in it.
var ErrNoClip = errors.New("photo has no companion clip")

// ErrNotAFolder reports that an export's destination is not a folder.
var ErrNotAFolder = errors.New("destination is not a folder")

// ExportClipParams names a photo and the folder its companion clip is copied
// into.
type ExportClipParams struct {
	Ctx context.Context
	// Registry holds one namespace per device; the copy is made in Serial's.
	Registry vfs.Registry
	// EventBus hears about the new file. Nil publishes nothing.
	EventBus *eventbus.Bus
	// Serial is the device the photo is on, empty for the internal drive. The
	// copy lands on the same device.
	Serial string
	// RelPath is the photo's path on that device.
	RelPath string
	// DestDir is the folder the copy goes into, which has to exist.
	DestDir string
	// ClipReadable says whether the caller may read the clip found beside the
	// photo. Nil allows it. A video embedded in the photo is not asked about:
	// it is the photo itself, which the caller has already checked.
	ClipReadable func(clipRelPath string) bool
}

// ExportClipResult is where the copy landed.
type ExportClipResult struct {
	// RelPath is the copy's path, with no leading slash.
	RelPath string
}

// ExportClip copies the companion clip of a paired photo into DestDir under
// the clip's own name, numbered when that name is taken. A motion photo, whose
// clip is embedded in the photo itself, has that video written out as
// <photo name>.mp4. Neither the photo nor its clip is changed, and a copy
// never replaces a file: each name is claimed by the write itself. A photo
// without a clip is [ErrNoClip], a destination that is a file
// [ErrNotAFolder], and a missing destination or a device with no namespace
// [vfs.ErrNotFound].
func ExportClip(params ExportClipParams) (ExportClipResult, error) {
	fsys, err := vfs.FilesFS(params.Registry, params.Serial)
	if err != nil {
		return ExportClipResult{}, err
	}
	var name string
	var write func(dest string) error
	if clip := FindLivePhotoVideo(params.Ctx, fsys, params.RelPath); clip != "" && (params.ClipReadable == nil || params.ClipReadable(clip)) {
		src := accessutil.Canonical(clip)
		name = path.Base(src)
		write = func(dest string) error { return fsys.Copy(params.Ctx, src, dest, vfs.CopyOptions{IfNoneMatch: "*"}) }
	} else {
		embedded, err := OpenMotionVideo(OpenMotionVideoParams{
			Ctx: params.Ctx, Registry: params.Registry, Serial: params.Serial, RelPath: params.RelPath,
		})
		if errors.Is(err, ErrNoMotionVideo) || errors.Is(err, ErrMotionVideoMissing) ||
			errors.Is(err, storageutil.ErrPathNotFound) || errors.Is(err, ErrInvalidRelPath) {
			return ExportClipResult{}, ErrNoClip
		}
		if err != nil {
			return ExportClipResult{}, err
		}
		defer embedded.Video.Close()
		name = embedded.Name
		write = func(dest string) error {
			// A refused name may have read some of the video already.
			if _, err := embedded.Video.Seek(0, io.SeekStart); err != nil {
				return err
			}
			return fsys.Write(params.Ctx, dest, embedded.Video, vfs.WriteOptions{IfNoneMatch: "*"})
		}
	}
	destDir := accessutil.Canonical(params.DestDir)
	if destDir != "" {
		info, err := fsys.Stat(params.Ctx, destDir)
		if err != nil {
			return ExportClipResult{}, err
		}
		if !info.IsDir {
			return ExportClipResult{}, ErrNotAFolder
		}
	}
	var dest string
	for n := 0; ; n++ {
		dest = path.Join(destDir, storageutil.NumberedName(name, n))
		err := write(dest)
		if err == nil {
			break
		}
		if !errors.Is(err, vfs.ErrConflict) {
			return ExportClipResult{}, err
		}
		if n >= maxCopyNames {
			return ExportClipResult{}, fmt.Errorf("no free name for the clip of %s: %w", params.RelPath, err)
		}
	}
	if params.EventBus != nil {
		params.EventBus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: dest, DeviceSerial: params.Serial})
	}
	return ExportClipResult{RelPath: dest}, nil
}

// exifOffset reads the time zone the capture date was recorded in, minutes
// east of UTC, from the offset tag that goes with the date imagemeta read:
// OffsetTimeOriginal beside DateTimeOriginal, else OffsetTime beside
// DateTime. "+05:30", "-04:00" and "Z" are understood; anything else is nil.
func exifOffset(exif map[string]imagemeta.TagInfo) *int {
	tag := "OffsetTimeOriginal"
	if _, ok := exif["DateTimeOriginal"]; !ok {
		tag = "OffsetTime"
	}
	v, ok := exifString(exif, tag)
	if !ok {
		return nil
	}
	return ParseOffset(v)
}

// takenDateInfo lays a photo's correction, if it has one, over the date its
// file records.
func takenDateInfo(params MetadataParams, camera *PhotoDate) (*TakenDateInfo, error) {
	override, err := DateOverride(params.Ctx, params.Queries, params.Serial, params.RelPath)
	if err != nil {
		return nil, err
	}
	switch {
	case override != nil:
		info := &TakenDateInfo{TakenAt: FormatPhotoDate(*override), OffsetMinutes: override.OffsetMinutes, Edited: true}
		if camera != nil {
			info.OriginalTakenAt = FormatPhotoDate(*camera)
			info.OriginalOffsetMinutes = camera.OffsetMinutes
		}
		return info, nil
	case camera != nil:
		return &TakenDateInfo{TakenAt: FormatPhotoDate(*camera), OffsetMinutes: camera.OffsetMinutes}, nil
	default:
		return nil, nil
	}
}
