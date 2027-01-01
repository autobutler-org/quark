package photos

import (
	"cmp"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/trash"
	"github.com/autobutler-org/quark/internal/videos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"image"
	"io"
	"log"
	"math/bits"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"
)

// StorePhotoHashesParams names a photo and the hashes duplicate detection
// compares it by.
type StorePhotoHashesParams struct {
	Ctx     context.Context
	Queries db.Querier
	// Serial and RelPath name the photo, spelled any way a request spells it.
	Serial  string
	RelPath string
	// DHash is the perceptual hash, from [GenerateThumbnailResult.DHash] or
	// [DHashFile]. Empty stores none.
	DHash string
	// Source is the photo file. It is rewound and streamed to the end for the
	// SHA-256, its EXIF read for the capture date, projection and caption,
	// and its headers for an embedded video. Nil stores no content hash and
	// keeps whatever capture date, projection, caption and embedded video
	// were stored before.
	Source io.ReadSeeker
}

// StorePhotoHashesResult reports what was stored.

// ContentHash is the hex SHA-256 of Source, empty without one.

// StorePhotoHashes records a photo's perceptual and content hashes, replacing
// any earlier ones. It is the one writer of photo_hashes: the thumbnail paths
// and [BackfillHashes] all come through here, so the row is keyed the way
// [ListDuplicates], its existence check, and the access checks spell the path.
// A trashed photo is never listed as a duplicate, so it is not stored.
//
// The photo's capture date rides along (#2592): the thumbnail paths already
// hold the file open, so a new photo is dated the first time it renders. So
// does the size of a video embedded in it (#3502), when Source can be read at
// an offset, whether it is a panorama or a 360 photo (#4505), and the
// caption its file carries, for search (#4176).
func StorePhotoHashes(params StorePhotoHashesParams) (string,

	error) {
	relPath := accessutil.Canonical(params.RelPath)
	if storageutil.IsTrashPath(relPath) || storageutil.IsBackupPath(relPath) {
		return "", nil
	}
	content := ""
	var facts exifFacts
	var motionVideoBytes sql.NullInt64
	var fileSize sql.NullInt64
	var fileMtime sql.NullTime
	if params.Source != nil {
		var err error
		if facts, err = readExifFacts(params.Source, relPath); err != nil {
			return "", err
		}
		motionVideoBytes.Int64, motionVideoBytes.Valid = readMotionVideoBytes(params.Source, relPath)
		if _, err := params.Source.Seek(0, io.SeekStart); err != nil {
			return "", fmt.Errorf("rewind photo: %w", err)
		}
		h := sha256.New()
		n, err := io.Copy(h, params.Source)
		if err != nil {
			return "", fmt.Errorf("hash photo: %w", err)
		}
		content = hex.EncodeToString(h.Sum(nil))
		fileSize = sql.NullInt64{Int64: n, Valid: true}
		if statSource, ok := params.Source.(interface{ Stat() (os.FileInfo, error) }); ok {
			if info, err := statSource.Stat(); err == nil {
				fileMtime = sql.NullTime{Time: info.ModTime().UTC(), Valid: true}
			}
		}
	}
	if err := params.Queries.UpsertPhotoHash(params.Ctx, db.UpsertPhotoHashParams{
		DeviceSerial: params.Serial,
		RelPath:      relPath,
		Dhash:        sql.NullString{String: params.DHash, Valid: params.DHash != ""},
		ContentHash:  sql.NullString{String: content, Valid: content != ""},
		TakenAt:      facts.takenAt,
		Latitude:     facts.latitude,
		Longitude:    facts.longitude,
		TakenChecked: params.Source != nil,

		MotionVideoBytes: motionVideoBytes,
		Projection:       sql.NullString{String: facts.projection, Valid: params.Source != nil},
		MediaKinds:       sql.NullInt64{Int64: int64(facts.kinds), Valid: params.Source != nil},
		EmbeddedCaption:  sql.NullString{String: facts.caption, Valid: params.Source != nil},
		Width:            sql.NullInt64{Int64: int64(facts.width), Valid: params.Source != nil},
		Height:           sql.NullInt64{Int64: int64(facts.height), Valid: params.Source != nil},
		FileSize:         fileSize,
		FileMtime:        fileMtime,
	}); err != nil {
		return "", fmt.Errorf("store photo hashes: %w", err)
	}
	if content != "" {
		bumpPhotoHashEpochQuietly(params.Ctx, params.Queries)
	}
	return content, nil
}

// StoreContentHashParams names a file and its verified SHA-256 content hash.
type StoreContentHashParams struct {
	Ctx     context.Context
	Queries db.Querier
	// FS, when set, checks whether RelPath belongs to embedded document media,
	// which stays out of the photo library index, and reads the size and
	// modified time stored with the hash. Without it only a photo's or video's
	// hash is stored.
	FS vfs.VFS
	// Serial and RelPath name the file, spelled any way a request spells it.
	Serial  string
	RelPath string
	// ContentHash is the SHA-256 content hash in 64 lowercase hex characters.
	ContentHash string
	// Replaced reports that this write overwrote an existing file at RelPath,
	// so any earlier perceptual hash and header metadata for the old bytes are
	// dropped before recording ContentHash.
	Replaced bool
}

// InPhotoIndex reports whether the hash of relPath is kept in photo_hashes: it
// is a photo or video, and not one a document owns. Every other file's is kept
// in file_hashes (#5577).
func InPhotoIndex(ctx context.Context, fsys vfs.VFS, relPath string) bool {
	switch storageutil.DetermineFileTypeFromPath(relPath) {
	case storageutil.FileTypeImage, storageutil.FileTypeVideo:
		return fsys == nil || !IsDocumentMedia(ctx, fsys, relPath)
	}
	return false
}

// StoreContentHash records a file's verified SHA-256 content hash without
// re-reading the file. A photo's or video's goes in photo_hashes (#4736),
// keeping any perceptual hash and metadata already stored unless Replaced is
// set. Any other file's goes in file_hashes with the size and modified time FS
// reports (#5577), where the photo library never looks. Trashed files,
// backups, and invalid hashes are ignored.
func StoreContentHash(params StoreContentHashParams) error {
	if params.Queries == nil || !isSHA256Hex(params.ContentHash) {
		return nil
	}
	relPath := accessutil.Canonical(params.RelPath)
	if relPath == "" || storageutil.IsTrashPath(relPath) || storageutil.IsBackupPath(relPath) {
		return nil
	}
	if !InPhotoIndex(params.Ctx, params.FS, relPath) {
		return storeFileHash(params, relPath)
	}
	var fileSize sql.NullInt64
	var fileMtime sql.NullTime
	if params.FS != nil {
		if info, err := params.FS.Stat(params.Ctx, relPath); err == nil {
			fileSize = sql.NullInt64{Int64: info.Size, Valid: true}
			fileMtime = sql.NullTime{Time: info.ModTime.UTC(), Valid: true}
		}
	}
	if params.Replaced {
		if err := params.Queries.DeletePhotoHash(params.Ctx, db.DeletePhotoHashParams{
			DeviceSerial: params.Serial,
			RelPath:      relPath,
		}); err != nil {
			return fmt.Errorf("drop replaced photo hashes: %w", err)
		}
	}
	if err := params.Queries.UpsertPhotoHash(params.Ctx, db.UpsertPhotoHashParams{
		DeviceSerial: params.Serial,
		RelPath:      relPath,
		ContentHash:  sql.NullString{String: params.ContentHash, Valid: true},
		FileSize:     fileSize,
		FileMtime:    fileMtime,
	}); err != nil {
		return fmt.Errorf("store content hash: %w", err)
	}
	bumpPhotoHashEpochQuietly(params.Ctx, params.Queries)
	return nil
}

// storeFileHash records the hash of a file the photo library does not index.
// An empty file is not worth recognizing, and one that cannot be read back is
// left for the background pass.
func storeFileHash(params StoreContentHashParams, relPath string) error {
	if params.FS == nil {
		return nil
	}
	info, err := params.FS.Stat(params.Ctx, relPath)
	if err != nil || info.IsDir || info.Size == 0 {
		return nil
	}
	if err := params.Queries.UpsertFileHash(params.Ctx, db.UpsertFileHashParams{
		DeviceSerial: params.Serial,
		RelPath:      relPath,
		ContentHash:  params.ContentHash,
		FileSize:     info.Size,
		ModTime:      info.ModTime.UnixNano(),
	}); err != nil {
		return fmt.Errorf("store file hash: %w", err)
	}
	return nil
}

// readExifFacts reads a photo's EXIF capture date and GPS position, its
// projection, its media kinds, its caption and its upright size from source,
// spelled as relPath for its format. A photo with no date or no position, or EXIF that will not decode, has none: it sorts by its other
// date, stays off the map, and is not read again. Only a failure to rewind
// the file is an error. An ASF or AVI video's header stands in for EXIF
// (#6089).
func readExifFacts(source io.ReadSeeker, relPath string) (exifFacts, error) {
	if videos.IsLegacyContainer(relPath) {
		return readLegacyVideoFacts(source, relPath)
	}
	if _, err := source.Seek(0, io.SeekStart); err != nil {
		return exifFacts{}, fmt.Errorf("rewind photo: %w", err)
	}
	exif, err := DecodeExif(source, ImageFormatFromPath(relPath))
	if err != nil {
		exif = nil
	}
	facts := exifFacts{kinds: MediaKinds(MediaFacts{RelPath: relPath, MimeType: vfs.MimeTypeForName(relPath), Exif: exif})}
	if exif == nil {
		return facts, nil
	}
	facts.width, facts.height = exif.Width, exif.Height
	if swapsAxes(exif.Orientation) {
		facts.width, facts.height = facts.height, facts.width
	}
	if exif.DateTaken != nil {
		facts.takenAt = sql.NullTime{Time: *exif.DateTaken, Valid: true}
	}
	if lat, lon, ok := ValidPosition(exif); ok {
		facts.latitude = sql.NullFloat64{Float64: lat, Valid: true}
		facts.longitude = sql.NullFloat64{Float64: lon, Valid: true}
	}
	if projection := DetectProjection(exif); projection != nil {
		facts.projection = projection.Kind
	}
	facts.caption = exif.Caption
	return facts, nil
}

// readLegacyVideoFacts reads what an ASF or AVI video's header says in
// place of EXIF (#6089): its recorded date, its size and its media kinds. A
// header that will not parse, or a source that cannot be read at an offset,
// gives the kinds its name and type give it and no date, as EXIF that will
// not decode does. Only a failure to measure the file is an error.
func readLegacyVideoFacts(source io.ReadSeeker, relPath string) (exifFacts, error) {
	media := MediaFacts{RelPath: relPath, MimeType: vfs.MimeTypeForName(relPath)}
	facts := exifFacts{kinds: MediaKinds(media)}
	at, ok := source.(io.ReaderAt)
	if !ok {
		return facts, nil
	}
	size, err := source.Seek(0, io.SeekEnd)
	if err != nil {
		return exifFacts{}, fmt.Errorf("measure video: %w", err)
	}
	header, err := videos.ReadLegacyHeader(at, size, relPath)
	if err != nil {
		return facts, nil
	}
	media.FrameRate = header.Framerate
	facts.kinds = MediaKinds(media)
	facts.width, facts.height = header.Width, header.Height
	if !header.RecordedAt.IsZero() {
		facts.takenAt = sql.NullTime{Time: header.RecordedAt, Valid: true}
	}
	return facts, nil
}

// DHashFile decodes an image file, RAW included, turns it upright, and returns
// its perceptual hash: the same value [GenerateThumbnail] reports for it.
func DHashFile(filePath string) (string, error) {
	img, orientation, _, err := decodeImageFile(filePath)
	if err != nil {
		return "", err
	}
	return uprightDHash(img, orientation), nil
}

// DHashSource returns the perceptual hash of relPath on fsys, the same value
// [GenerateThumbnail] reports for it. An image is decoded from source, which
// is relPath already open; a camera RAW is hashed from its embedded preview
// ([DecodeRaw]).
func DHashSource(ctx context.Context, fsys vfs.VFS, relPath string, source io.ReadSeeker) (string, error) {
	if IsRawFile(relPath) {
		raw, err := DecodeRaw(DecodeRawParams{Ctx: ctx, FS: fsys, RelPath: relPath})
		if err != nil {
			return "", err
		}
		return uprightDHash(raw.Image, raw.Orientation), nil
	}
	if _, err := source.Seek(0, io.SeekStart); err != nil {
		return "", fmt.Errorf("rewind photo: %w", err)
	}
	img, _, err := DecodeImage(source)
	if err != nil {
		return "", err
	}
	return uprightDHash(img, sourceOrientation(source, ImageFormatFromPath(relPath))), nil
}

// decodeImageFile decodes an image file and reads the EXIF orientation that
// turns it upright. The pixels are left as stored: turning a full-size image
// is left to whoever needs it, which thumbnails do after shrinking it. A
// camera RAW is its embedded preview, or what a converter makes of the file.
func decodeImageFile(filePath string) (image.Image, int, string, error) {
	file, err := os.Open(filePath)
	if err != nil {
		return nil, 0, "", fmt.Errorf("error opening image file %s: %w", filePath, err)
	}
	defer file.Close()

	if IsRawFile(filePath) {
		size, err := file.Seek(0, io.SeekEnd)
		if err != nil {
			return nil, 0, "", fmt.Errorf("error reading image file %s: %w", filePath, err)
		}
		img, orientation, err := decodeRaw(file, size, func() (string, error) { return filePath, nil })
		if err != nil {
			return nil, 0, "", fmt.Errorf("failed to convert RAW file: %w", err)
		}
		return img, orientation, "jpeg", nil
	}

	img, format, err := DecodeImage(file)
	if err != nil {
		return nil, 0, "", fmt.Errorf("error decoding image file %s: %w", filePath, err)
	}
	return img, sourceOrientation(file, ImageFormatFromPath(filePath)), format, nil
}

const (
	// dHashWidth is the number of columns in the dHash grid.
	// Each row produces (dHashWidth-1) bits of horizontal difference, so a
	// 9×8 grid yields 8×8 = 64 bits total.
	dHashWidth  = 9
	dHashHeight = 8
)

// DHash computes the difference hash (dHash) of img as a 64-bit integer.
//
// Algorithm:
//  1. Average the luma of img over a dHashWidth × dHashHeight (9 × 8) grid of
//     cells. Every source pixel counts once, so the result depends on the
//     picture rather than which pixels a sparse sample landed on: that is
//     what lets a full-resolution decode and a 400px client thumbnail of the
//     same photo land within a few bits.
//  2. For each row, compare adjacent cells left-to-right: set bit = 1 when
//     the left cell is brighter than the right one.
//
// It reads each pixel once and allocates nothing, so hashing a
// full-resolution decode costs its pixels in time, not memory.
//
// The result is an 8-byte (64-bit) value. Two images with a Hamming distance
// <= 10 are considered near-duplicates in practice, and closer than that
// when the hashes carry little signal: see nearDuplicateHex.
func DHash(img image.Image) uint64 {
	return dHashGrid(lumaGrid(img, 1))
}

// uprightDHash is the hex dHash of img as it looks once an EXIF orientation is
// applied, bit for bit, without building the upright image: the grid cells
// are laid over the upright picture and each source pixel is added to the
// cell it lands in.
func uprightDHash(img image.Image, orientation int) string {
	return hashHex(dHashGrid(lumaGrid(img, orientation)))
}

// dHashGrid sets one bit per pair of horizontally adjacent grid cells.
func dHashGrid(grid [dHashHeight][dHashWidth]float64) uint64 {
	// Compute horizontal differences row by row.
	var hash uint64
	var bit uint64 = 1
	for y := 0; y < dHashHeight; y++ {
		for x := 0; x < dHashWidth-1; x++ {
			if grid[y][x] > grid[y][x+1] {
				hash |= bit
			}
			bit <<= 1
		}
	}
	return hash
}

// DHashHex returns the hex-encoded 16-character string representation of the
// dHash for img (suitable for storage in SQLite and indexed string comparison).
func DHashHex(img image.Image) string {
	return hashHex(DHash(img))
}

// hashHex is the 16-character hex spelling of a dHash.
func hashHex(h uint64) string {
	var buf [8]byte
	binary.BigEndian.PutUint64(buf[:], h)
	return hex.EncodeToString(buf[:])
}

// HammingDistance returns the number of differing bits between two dHash
// values. Values <= 10 indicate near-duplicate images.
func HammingDistance(a, b uint64) int {
	return bits.OnesCount64(a ^ b)
}

// HammingDistanceHex parses two 16-char hex dHash strings and returns their
// Hamming distance. Returns -1 if either string is malformed.
func HammingDistanceHex(a, b string) int {
	da, err := hexToUint64(a)
	if err != nil {
		return -1
	}
	db, err := hexToUint64(b)
	if err != nil {
		return -1
	}
	return HammingDistance(da, db)
}

// fullSignalBits is the signal two dHashes need between them for the whole
// duplicate threshold to apply: half the bits of one hash.
const fullSignalBits = 32

// signalBits is how many bits of a dHash say something about its picture:
// the bits in the minority. A smooth photo, a fogged sky or a plain wall,
// has almost no left-to-right luma change, so nearly every bit is the same
// tie and only the few cells with structure in them can ever differ.
func signalBits(h uint64) int {
	ones := bits.OnesCount64(h)
	return min(ones, 64-ones)
}

// nearDuplicateHex reports whether two hex dHashes are within threshold of
// each other. The threshold is for hashes with detail in them. A pair with
// fewer than fullSignalBits of signal between them gets that fraction of it,
// since two different smooth photos can only differ in their few signal bits
// (#3520): at the default of 10, hashes with 8 and 10 signal bits group at 5
// apart and not at 6. Equal hashes always match; a malformed one never does.
func nearDuplicateHex(a, b string, threshold int) bool {
	ha, err := hexToUint64(a)
	if err != nil {
		return false
	}
	hb, err := hexToUint64(b)
	if err != nil {
		return false
	}
	signal := min(signalBits(ha)+signalBits(hb), fullSignalBits)
	return HammingDistance(ha, hb)*fullSignalBits <= threshold*signal
}

func hexToUint64(s string) (uint64, error) {
	raw, err := hex.DecodeString(s)
	if err != nil || len(raw) != 8 {
		return 0, err
	}
	return binary.BigEndian.Uint64(raw), nil
}

// lumaGrid is the mean luma over each cell of a 9 × 8 grid laid on img as an
// EXIF orientation turns it upright. A cell with no pixels, in an image
// narrower or shorter than the grid, takes the pixel it falls on.
func lumaGrid(img image.Image, orientation int) [dHashHeight][dHashWidth]float64 {
	b := img.Bounds()
	w, h := b.Dx(), b.Dy()
	var grid [dHashHeight][dHashWidth]float64
	if w == 0 || h == 0 {
		return grid
	}
	uw, uh := w, h
	if swapsAxes(orientation) {
		uw, uh = h, w
	}
	if orientation != 1 && (uw < dHashWidth || uh < dHashHeight) {
		// Some cell has no pixel and takes one by its upright position;
		// an image this thin is cheap to turn upright instead.
		return lumaGrid(applyExifOrientation(img, orientation), 1)
	}
	at := pixelLuma(img)
	var sum, count [dHashHeight][dHashWidth]uint64
	for y := range h {
		for x := range w {
			ux, uy := uprightCoord(orientation, w, h, x, y)
			gx, gy := ux*dHashWidth/uw, uy*dHashHeight/uh
			sum[gy][gx] += uint64(at(b.Min.X+x, b.Min.Y+y))
			count[gy][gx]++
		}
	}
	for gy := range dHashHeight {
		for gx := range dHashWidth {
			if count[gy][gx] == 0 {
				grid[gy][gx] = float64(at(b.Min.X+gx*w/dHashWidth, b.Min.Y+gy*h/dHashHeight))
				continue
			}
			grid[gy][gx] = float64(sum[gy][gx]) / float64(count[gy][gx])
		}
	}
	return grid
}

// pixelLuma returns a reader of the 8-bit luma at a pixel of img. The image
// types the decoders here produce read straight from their pixel buffers;
// anything else goes through At, which allocates.
func pixelLuma(img image.Image) func(x, y int) uint32 {
	switch m := img.(type) {
	case *image.YCbCr:
		// JPEG: the Y plane is the luma already.
		return func(x, y int) uint32 { return uint32(m.Y[m.YOffset(x, y)]) }
	case *image.Gray:
		return func(x, y int) uint32 { return uint32(m.Pix[m.PixOffset(x, y)]) }
	case *image.RGBA:
		return func(x, y int) uint32 { return rgbLuma(m.Pix[m.PixOffset(x, y):]) }
	case *image.NRGBA:
		return func(x, y int) uint32 { return rgbLuma(m.Pix[m.PixOffset(x, y):]) }
	}
	return func(x, y int) uint32 {
		r, g, b, _ := img.At(x, y).RGBA()
		return (19595*r + 38470*g + 7471*b + 1<<15) >> 24
	}
}

// rgbLuma is the luma of the 8-bit R, G, B at the start of p, weighted the
// way color.GrayModel weighs them.
func rgbLuma(p []uint8) uint32 {
	return (19595*uint32(p[0]) + 38470*uint32(p[1]) + 7471*uint32(p[2]) + 1<<15) >> 16
}

// MaxKnownHashes is the most hashes one [KnownHashes] call may ask about.
const MaxKnownHashes = 1000

// ErrInvalidHashes is returned by [KnownHashes] for more than
// [MaxKnownHashes] hashes, or one that is not a SHA-256 in lowercase hex.
var ErrInvalidHashes = errors.New("invalid hashes")

// KnownHashesParams names the content hashes a caller asks about.
type KnownHashesParams struct {
	// Ctx bounds the database reads.
	Ctx context.Context
	// Queries reads the stored content hashes.
	Queries db.Querier
	// Hashes are SHA-256 content hashes, each 64 lowercase hex characters,
	// at most [MaxKnownHashes] of them.
	Hashes []string
	// Access decides which photos and videos count: a hash stored only for a
	// file the caller cannot read is not known to them.
	Access accessutil.Access
	// Exists reports whether a photo or video is still on disk. A file that
	// is not does not count and its hashes are dropped. Nil treats every file
	// as present.
	Exists func(serial, relPath string) bool
}

// KnownHashesResult is the subset of the hashes asked about that is known.

// Known lists each known hash once, in the order it was first asked.

// KnownHashes reports which of the given content hashes belong to a photo or
// video the caller can read (#4161, #4736). A phone asks before backing up and
// to confirm backed-up copies are still on the Quark.
//
// It reads the hashes [StorePhotoHashes], [StoreContentHash], and
// [BackfillHashes] stored, so only a file hashed so far can match: a hash left
// out means "not known yet", not "not on the Quark". A hash is never known
// through a file in the trash, one no longer on disk, or one the caller cannot
// read, so the answer tells an account nothing about what another holds.
func KnownHashes(params KnownHashesParams) ([]string,

	error) {
	var stat func(serial, relPath string, needOriginal bool) FileStat
	if params.Exists != nil {
		stat = func(serial, relPath string, _ bool) FileStat {
			if params.Exists(serial, relPath) {
				return FileStat{Presence: FilePresent, HasOriginal: true}
			}
			return FileStat{Presence: FileMissing}
		}
	}
	res, err := CheckBackupHashes(CheckBackupHashesParams{
		Ctx:     params.Ctx,
		Queries: params.Queries,
		Hashes:  params.Hashes,
		Access:  params.Access,
		Stat:    stat,
	})
	if err != nil {
		return nil, err
	}
	return res.Known, nil
}

// FindByContentHashParams names one content hash to look up.
type FindByContentHashParams struct {
	// Ctx bounds the database reads.
	Ctx context.Context
	// Queries reads the stored content hashes.
	Queries db.Querier
	// Hash is a SHA-256 content hash in lowercase hex.
	Hash string
	// Access decides which photos and videos count, as in [KnownHashesParams].
	Access accessutil.Access
	// Exists reports whether a file is still on disk, as in
	// [KnownHashesParams]. Nil treats every file as present.
	Exists func(serial, relPath string) bool
}

// FindByContentHash finds a photo or video the caller can read whose content
// hash is Hash, by the rules [KnownHashes] answers with: never one in the
// trash or one no longer on disk, whose hashes are dropped. It returns the
// first such file in the order the hashes were stored, and whether there is
// one. A Google Takeout import (#4446) uses it to put a photo the Quark
// already holds into its albums instead of storing it twice.
func FindByContentHash(params FindByContentHashParams) (DuplicatePhoto, bool, error) {
	// One query per hash: an IN-list over a parameter has no form both
	// engines accept (see ListPhotosByContentHash).
	rows, err := params.Queries.ListPhotosByContentHash(params.Ctx, sql.NullString{String: params.Hash, Valid: true})
	if err != nil {
		return DuplicatePhoto{}, false, fmt.Errorf("failed to look up content hash: %w", err)
	}
	for _, row := range rows {
		if storageutil.IsTrashPath(row.RelPath) || storageutil.IsBackupPath(row.RelPath) ||
			!params.Access.Check(row.DeviceSerial, row.RelPath, accessutil.Read).Readable {
			continue
		}
		if params.Exists != nil && !params.Exists(row.DeviceSerial, row.RelPath) {
			if err := params.Queries.DeletePhotoHash(params.Ctx, db.DeletePhotoHashParams(row)); err != nil {
				log.Printf("quark: known hashes: drop hashes of missing %q (serial=%q): %v",
					row.RelPath, row.DeviceSerial, err)
			}
			continue
		}
		return DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}, true, nil
	}
	return DuplicatePhoto{}, false, nil
}

// isSHA256Hex reports whether s is a SHA-256 written as 64 lowercase hex
// characters, the spelling [StorePhotoHashes] stores.
func isSHA256Hex(s string) bool {
	if len(s) != hex.EncodedLen(sha256.Size) {
		return false
	}
	for _, c := range s {
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}

const (
	// defaultDuplicateThreshold is the Hamming distance under which two dHashes
	// count as near-duplicates. Hashes of smooth photos get less of it: see
	// nearDuplicateHex.
	defaultDuplicateThreshold = 10
	// maxDuplicateThreshold is the largest threshold a caller may ask for.
	maxDuplicateThreshold = 20
)

// DuplicateGroup represents a group of photos that are exact or near
// duplicates of each other.
type DuplicateGroup struct {
	// Kind is "exact" (identical content hash) or "near" (perceptual hash
	// Hamming distance within the configured threshold).
	Kind string `json:"kind"`
	// Photos is the list of photos in this duplicate group.
	Photos []DuplicateCopy `json:"photos"`
	// MaxDistance is the largest Hamming distance between any two of the
	// group's dHashes, over every photo clustered, including any the caller
	// cannot read. It is 0 for an exact group.
	MaxDistance int `json:"maxDistance"`
}

// DuplicatePhoto is a minimal photo reference inside a duplicate group.
type DuplicatePhoto struct {
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath"`
}

// DuplicateCopy is one photo in a duplicate group, with what the caller has
// done with it: the confirmation for deleting copies says what a merge
// carries onto the copy that is kept (#4185).
type DuplicateCopy struct {
	DuplicatePhoto
	// Favorite reports whether the caller has favorited this copy.
	Favorite bool `json:"favorite"`
	// AlbumIDs are the caller's albums that hold this copy, smart albums
	// such as Favorites left out.
	AlbumIDs []int64 `json:"albumIds"`
}

// ListDuplicatesParams selects how close two photos must be to be grouped.
type ListDuplicatesParams struct {
	// Ctx bounds the database reads.
	Ctx context.Context
	// Queries reads the stored content and perceptual hashes.
	Queries db.Querier
	// Threshold is the Hamming distance under which two dHashes are grouped.
	// Two hashes with little signal in them must be closer still (#3520).
	Threshold int
	// Access drops the photos the caller cannot read from every group, and
	// with them any group left with fewer than two.
	Access accessutil.Access
	// Visibility drops the caller's archived and private photos the same way:
	// the review covers their library and nothing they set aside (#3499).
	Visibility visibilityutil.View
	// Exists reports whether a photo is still on disk. A photo that is not is
	// left out and its hashes dropped, so a file deleted or moved outside
	// Quark stops showing up. Nil treats every photo as present.
	Exists func(serial, relPath string) bool
}

// ListDuplicatesResult is the set of duplicate groups found.

// ParseDuplicateThreshold reads the threshold query parameter, falling back to
// the default for anything missing, unparseable, or out of range.
func ParseDuplicateThreshold(raw string) int {
	if raw == "" {
		return defaultDuplicateThreshold
	}
	var t int
	if _, err := fmt.Sscanf(raw, "%d", &t); err == nil && t >= 0 && t <= maxDuplicateThreshold {
		return t
	}
	return defaultDuplicateThreshold
}

// ListDuplicates groups the indexed photos that duplicate each other, each
// photo in at most one group (#1666). Photos with a perceptual dHash are
// clustered first by Hamming distance, identical files included, since they
// share a dHash, and smooth photos held to a tighter distance (#3520); a cluster whose photos all share one SHA-256 is "exact", any
// other "near". Photos with no dHash are then grouped by content hash alone.
// Every exact group comes first, then the near groups, most similar first:
// lowest [DuplicateGroup.MaxDistance] first. Groups otherwise sort by their
// first photo, and the photos in a group by device, then path.
//
// It reads the hashes [StorePhotoHashes] stored: when a thumbnail is
// rendered or uploaded, and for the rest of the library by [BackfillHashes]
// at startup. Trashed photos never appear.
func ListDuplicates(params ListDuplicatesParams) ([]DuplicateGroup,

	error) {
	present := func(serial, relPath string) bool {
		if storageutil.IsTrashPath(relPath) || storageutil.IsBackupPath(relPath) {
			return false
		}
		if params.Exists == nil || params.Exists(serial, relPath) {
			return true
		}
		if err := params.Queries.DeletePhotoHash(params.Ctx, db.DeletePhotoHashParams{
			DeviceSerial: serial,
			RelPath:      relPath,
		}); err != nil {
			log.Printf("quark: duplicates: drop hashes of missing %q (serial=%q): %v", relPath, serial, err)
		}
		return false
	}
	readable := func(p DuplicatePhoto) bool {
		return params.Access.Check(p.DeviceSerial, p.RelPath, accessutil.Read).Readable &&
			params.Visibility.InLibrary(p.DeviceSerial, p.RelPath)
	}

	nearRows, err := params.Queries.ListNearDuplicates(params.Ctx)
	if err != nil {
		return nil, fmt.Errorf("failed to list near duplicates: %w", err)
	}
	exactRows, err := params.Queries.ListExactDuplicates(params.Ctx)
	if err != nil {
		return nil, fmt.Errorf("failed to list exact duplicates: %w", err)
	}

	type candidate struct {
		photo   DuplicatePhoto
		dhash   string
		content string
	}
	var hashed []candidate
	for _, row := range nearRows {
		if !row.Dhash.Valid || !present(row.DeviceSerial, row.RelPath) {
			continue
		}
		hashed = append(hashed, candidate{
			photo:   DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath},
			dhash:   row.Dhash.String,
			content: row.ContentHash.String,
		})
	}

	var groups []DuplicateGroup
	finish := func(members []candidate) {
		// Clustered over every photo, then trimmed to what the caller can
		// read, so a group means the same thing to everyone who can see it.
		var photos []DuplicateCopy
		kind := "exact"
		for _, m := range members {
			if m.content == "" || m.content != members[0].content {
				kind = "near"
			}
			if readable(m.photo) {
				photos = append(photos, DuplicateCopy{DuplicatePhoto: m.photo, AlbumIDs: []int64{}})
			}
		}
		if len(photos) < 2 {
			return
		}
		distance := 0
		if kind == "near" {
			for i, a := range members {
				for _, b := range members[i+1:] {
					distance = max(distance, HammingDistanceHex(a.dhash, b.dhash))
				}
			}
		}
		groups = append(groups, DuplicateGroup{Kind: kind, Photos: photos, MaxDistance: distance})
	}

	// Simple O(n²) cluster detection around a seed. For large libraries a
	// VP-tree or BK-tree would be more efficient, but n is bounded by the
	// photos indexed and this runs rarely.
	clustered := map[DuplicatePhoto]bool{}
	for i, seed := range hashed {
		if clustered[seed.photo] {
			continue
		}
		members := []candidate{seed}
		for _, other := range hashed[i+1:] {
			if clustered[other.photo] {
				continue
			}
			if nearDuplicateHex(seed.dhash, other.dhash, params.Threshold) {
				members = append(members, other)
			}
		}
		if len(members) < 2 {
			continue
		}
		for _, m := range members {
			clustered[m.photo] = true
		}
		finish(members)
	}

	// Identical photos that have no dHash, one that could not be decoded, say.
	// Videos carry a content hash for KnownHashes (#4736), never for
	// duplicate photo grouping.
	byContent := map[string][]candidate{}
	var order []string
	for _, row := range exactRows {
		photo := DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}
		if !row.ContentHash.Valid ||
			storageutil.DetermineFileTypeFromPath(row.RelPath) == storageutil.FileTypeVideo ||
			clustered[photo] ||
			!present(row.DeviceSerial, row.RelPath) {
			continue
		}
		key := row.ContentHash.String
		if _, ok := byContent[key]; !ok {
			order = append(order, key)
		}
		byContent[key] = append(byContent[key], candidate{photo: photo, content: key})
	}
	for _, key := range order {
		if members := byContent[key]; len(members) > 1 {
			finish(members)
		}
	}

	for _, g := range groups {
		slices.SortFunc(g.Photos, compareCopies)
		if err := markCallerRows(params.Ctx, params.Queries, params.Access.Principal().UserID, g.Photos); err != nil {
			return nil, err
		}
	}
	slices.SortFunc(groups, func(a, b DuplicateGroup) int {
		if a.Kind != b.Kind {
			if a.Kind == "exact" {
				return -1
			}
			return 1
		}
		if c := cmp.Compare(a.MaxDistance, b.MaxDistance); c != 0 {
			return c
		}
		return compareCopies(a.Photos[0], b.Photos[0])
	})
	if groups == nil {
		groups = []DuplicateGroup{}
	}
	return groups, nil
}

// markCallerRows fills in each copy's Favorite and AlbumIDs for the account
// userID. No account, the system, has none.
func markCallerRows(ctx context.Context, q db.Querier, userID int64, copies []DuplicateCopy) error {
	if userID == 0 {
		return nil
	}
	for i := range copies {
		p := &copies[i]
		favorite, err := q.IsFavorite(ctx, db.IsFavoriteParams{UserID: userID, DeviceSerial: p.DeviceSerial, RelPath: p.RelPath})
		if err != nil {
			return fmt.Errorf("failed to read the favorite on %q: %w", p.RelPath, err)
		}
		p.Favorite = favorite
		albums, err := q.ListAlbumsContainingPhoto(ctx, db.ListAlbumsContainingPhotoParams{
			UserID: userID, DeviceSerial: p.DeviceSerial, RelPath: p.RelPath,
		})
		if err != nil {
			return fmt.Errorf("failed to read the albums holding %q: %w", p.RelPath, err)
		}
		for _, a := range albums {
			// The Favorites album mirrors Favorite.
			if a.SmartType.String == "" {
				p.AlbumIDs = append(p.AlbumIDs, a.ID)
			}
		}
	}
	return nil
}

// compareCopies orders copies by device, then path.
func compareCopies(a, b DuplicateCopy) int {
	return comparePhotos(a.DuplicatePhoto, b.DuplicatePhoto)
}

// comparePhotos orders photos by device, then path.
func comparePhotos(a, b DuplicatePhoto) int {
	if c := strings.Compare(a.DeviceSerial, b.DeviceSerial); c != 0 {
		return c
	}
	return strings.Compare(a.RelPath, b.RelPath)
}

// ExistsIn is a [ListDuplicatesParams.Exists] that stats each photo through
// its device's namespace in registry. Only a photo the namespace reports
// missing is gone, along with every photo on a device with no namespace, as
// one unplugged; any other failure to stat keeps the photo.
func ExistsIn(ctx context.Context, registry vfs.Registry) func(serial, relPath string) bool {
	legacyChecked := false
	return func(serial, relPath string) bool {
		fsys, err := vfs.FilesFS(registry, serial)
		if err != nil {
			return false
		}
		if !legacyChecked && strings.HasSuffix(strings.ToLower(path.Base(path.Dir(relPath))), "_media") &&
			!IsDocumentMedia(ctx, fsys, relPath) {
			legacyChecked = true
			adoptLegacyDocumentMedia(ctx, registry, legacyDocumentSlides(ctx, registry))
		}
		if IsDocumentMedia(ctx, fsys, relPath) {
			return false
		}
		_, err = fsys.Stat(ctx, relPath)
		return !errors.Is(err, vfs.ErrNotFound)
	}
}

// ErrMergeNeedsDatabase reports a duplicate merge with no database to carry
// the rows in.
var ErrMergeNeedsDatabase = errors.New("merging duplicates needs a database")

// MergeInvalidRequestError reports a bad duplicate merge request.
type MergeInvalidRequestError struct {
	Err error
}

func (e *MergeInvalidRequestError) Error() string { return e.Err.Error() }
func (e *MergeInvalidRequestError) Unwrap() error { return e.Err }

// MergeNotFoundError reports a missing device or file during duplicate merge.
type MergeNotFoundError struct {
	Err error
}

func (e *MergeNotFoundError) Error() string { return e.Err.Error() }
func (e *MergeNotFoundError) Unwrap() error { return e.Err }

// MergeDuplicateParams deletes one copy of a duplicated photo and carries what
// was done with it onto a copy that is kept (#4185).
type MergeDuplicateParams struct {
	Ctx          context.Context
	Background   *sync.WaitGroup
	Registry     vfs.Registry
	EventBus     *eventbus.Bus
	Database     *db.DatabaseSqlc
	KeepSerial   string
	KeepPath     string
	DeleteSerial string
	DeletePath   string
	TrashedBy    int64
	ReadableBy   func(userID int64, serial, relPath string) (bool, error)
}

func mergeRelPath(p string) string {
	clean := strings.TrimPrefix(filepath.ToSlash(filepath.Clean(p)), "/")
	if clean == "." {
		return ""
	}
	return clean
}

func mergeClimbsOut(p string) bool {
	cleaned := path.Clean("/" + strings.ReplaceAll(p, "\\", "/"))
	_ = cleaned
	// Check raw segments for "..".
	for _, seg := range strings.Split(strings.ReplaceAll(p, "\\", "/"), "/") {
		if seg == ".." {
			return true
		}
	}
	return false
}

// MergeDuplicate moves a duplicate copy to the trash after carrying its rows
// onto the copy that is kept (#4185).
func MergeDuplicate(params MergeDuplicateParams) error {
	keepPath, deletePath := mergeRelPath(params.KeepPath), mergeRelPath(params.DeletePath)
	if keepPath == "" || mergeClimbsOut(params.KeepPath) {
		return &MergeInvalidRequestError{Err: fmt.Errorf("invalid path %q", params.KeepPath)}
	}
	if deletePath == "" || mergeClimbsOut(params.DeletePath) {
		return &MergeInvalidRequestError{Err: fmt.Errorf("invalid path %q", params.DeletePath)}
	}
	if params.KeepSerial == params.DeleteSerial && keepPath == deletePath {
		return &MergeInvalidRequestError{Err: fmt.Errorf("cannot merge %q into itself", params.KeepPath)}
	}
	if params.Database == nil {
		return ErrMergeNeedsDatabase
	}

	keepFS, err := vfs.FilesFS(params.Registry, params.KeepSerial)
	if err != nil {
		if errors.Is(err, vfs.ErrNotFound) {
			return &MergeNotFoundError{Err: storageutil.ErrDeviceNotFound}
		}
		return err
	}
	if _, err := keepFS.Stat(params.Ctx, keepPath); err != nil {
		if errors.Is(err, vfs.ErrNotFound) {
			return &MergeNotFoundError{Err: fmt.Errorf("the copy to keep is gone: %w", err)}
		}
		return err
	}

	readers, err := mergeReadersOf(params, deletePath, keepPath)
	if err != nil {
		return err
	}

	var trashed trash.TrashResult
	var trashErr error
	txErr := db.InTx(params.Ctx, params.Database.Db, func(q db.Querier) error {
		if err := carryPhotoRows(params.Ctx, q, params.DeleteSerial, deletePath, params.KeepSerial, keepPath, readers); err != nil {
			return err
		}
		trashed, trashErr = trash.Trash(trash.TrashParams{
			Device: trash.Device{
				Registry: params.Registry,
				Serial:   params.DeleteSerial,
			},
			Paths:     []string{deletePath},
			TrashedBy: params.TrashedBy,
		})
		return trashErr
	})
	if trashErr == nil && len(trashed.Trashed) == 0 {
		return txErr
	}
	if trashErr == nil && txErr != nil {
		log.Printf("quark: merge duplicate: carry rows from %q to %q (serial=%q): %v",
			deletePath, keepPath, params.KeepSerial, txErr)
	}
	err = trash.FinishDelete(trash.FinishDeleteParams{
		Background: params.Background,
		Database:   params.Database,
		EventBus:   params.EventBus,
		Serial:     params.DeleteSerial,
		FilePaths:  []string{deletePath},
		Trashed:    trashed,
		TrashErr:   trashErr,
	})
	if trash.IsDeviceNotFound(err) {
		return &MergeNotFoundError{Err: err}
	}
	return err
}

func mergeReadersOf(params MergeDuplicateParams, deletePath, keepPath string) (map[int64]bool, error) {
	q := params.Database.Queries
	favorites, err := q.ListFavoritesAt(params.Ctx, db.ListFavoritesAtParams{DeviceSerial: params.DeleteSerial, RelPath: deletePath})
	if err != nil {
		return nil, err
	}
	items, err := q.ListAlbumItemsAt(params.Ctx, db.ListAlbumItemsAtParams{DeviceSerial: params.DeleteSerial, RelPath: deletePath})
	if err != nil {
		return nil, err
	}
	tagItems, err := q.ListPhotoTagItemsAt(params.Ctx, db.ListPhotoTagItemsAtParams{DeviceSerial: params.DeleteSerial, RelPath: deletePath})
	if err != nil {
		return nil, err
	}
	backupUploads, err := q.ListPhotoBackupUploadsAt(params.Ctx, db.ListPhotoBackupUploadsAtParams{DeviceSerial: params.DeleteSerial, RelPath: deletePath})
	if err != nil {
		return nil, err
	}
	accounts := make([]int64, 0, len(favorites)+len(items)+len(tagItems)+len(backupUploads))
	for _, f := range favorites {
		accounts = append(accounts, f.UserID)
	}
	for _, item := range items {
		if item.UserID.Valid {
			accounts = append(accounts, item.UserID.Int64)
		}
	}
	for _, item := range tagItems {
		accounts = append(accounts, item.UserID)
	}
	for _, u := range backupUploads {
		accounts = append(accounts, u.UserID)
	}
	readers := map[int64]bool{}
	for _, id := range accounts {
		if _, seen := readers[id]; seen {
			continue
		}
		readable := true
		if params.ReadableBy != nil {
			if readable, err = params.ReadableBy(id, params.KeepSerial, keepPath); err != nil {
				return nil, err
			}
		}
		readers[id] = readable
	}
	return readers, nil
}

func carryPhotoRows(ctx context.Context, q db.Querier, fromSerial, fromPath, toSerial, toPath string, readers map[int64]bool) error {
	favorites, err := q.ListFavoritesAt(ctx, db.ListFavoritesAtParams{DeviceSerial: fromSerial, RelPath: fromPath})
	if err != nil {
		return err
	}
	for _, f := range favorites {
		if !readers[f.UserID] {
			continue
		}
		if err := q.CopyFavorite(ctx, db.CopyFavoriteParams{
			UserID: f.UserID, DeviceSerial: toSerial, RelPath: toPath, CreatedAt: f.CreatedAt,
		}); err != nil {
			return err
		}
	}
	items, err := q.ListAlbumItemsAt(ctx, db.ListAlbumItemsAtParams{DeviceSerial: fromSerial, RelPath: fromPath})
	if err != nil {
		return err
	}
	for _, item := range items {
		if !item.UserID.Valid || !readers[item.UserID.Int64] {
			continue
		}
		if err := q.CopyAlbumItem(ctx, db.CopyAlbumItemParams{
			AlbumID: item.AlbumID, DeviceSerial: toSerial, RelPath: toPath, AddedAt: item.AddedAt,
		}); err != nil {
			return err
		}
	}
	tagItems, err := q.ListPhotoTagItemsAt(ctx, db.ListPhotoTagItemsAtParams{DeviceSerial: fromSerial, RelPath: fromPath})
	if err != nil {
		return err
	}
	for _, item := range tagItems {
		if !readers[item.UserID] {
			continue
		}
		if err := q.CopyPhotoTagItem(ctx, db.CopyPhotoTagItemParams{
			TagID: item.TagID, DeviceSerial: toSerial, RelPath: toPath, AddedAt: item.AddedAt,
		}); err != nil {
			return err
		}
	}
	// Carry device backup upload provenance onto the kept copy so merging an
	// exact duplicate never drops backup counts or triggers a false remote
	// deletion (#3701).
	backupUploads, err := q.ListPhotoBackupUploadsAt(ctx, db.ListPhotoBackupUploadsAtParams{
		DeviceSerial: fromSerial, RelPath: fromPath,
	})
	if err != nil {
		return err
	}
	for _, u := range backupUploads {
		if !readers[u.UserID] {
			continue
		}
		if _, err := q.AddPhotoBackupUpload(ctx, db.AddPhotoBackupUploadParams{
			BackupDeviceID: u.BackupDeviceID,
			DeviceSerial:   toSerial,
			RelPath:        toPath,
		}); err != nil {
			return err
		}
	}
	// A rotation and a location edit describe the photo, so the kept
	// copy's own win.
	_, err = q.GetPhotoRotation(ctx, db.GetPhotoRotationParams{DeviceSerial: toSerial, RelPath: toPath})
	if errors.Is(err, sql.ErrNoRows) {
		quarters, err := q.GetPhotoRotation(ctx, db.GetPhotoRotationParams{DeviceSerial: fromSerial, RelPath: fromPath})
		switch {
		case err == nil:
			err = q.UpsertPhotoRotation(ctx, db.UpsertPhotoRotationParams{
				DeviceSerial: toSerial, RelPath: toPath, RotationQuarters: quarters,
			})
		case errors.Is(err, sql.ErrNoRows):
			err = nil
		}
		if err != nil {
			return err
		}
	} else if err != nil {
		return err
	}
	_, err = q.GetPhotoLocationEdit(ctx, db.GetPhotoLocationEditParams{DeviceSerial: toSerial, RelPath: toPath})
	if !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	location, err := q.GetPhotoLocationEdit(ctx, db.GetPhotoLocationEditParams{DeviceSerial: fromSerial, RelPath: fromPath})
	if errors.Is(err, sql.ErrNoRows) {
		return nil
	}
	if err != nil {
		return err
	}
	return q.SetPhotoLocationEdit(ctx, db.SetPhotoLocationEditParams{
		DeviceSerial: toSerial, RelPath: toPath, LocationState: sql.NullString{String: location.LocationState, Valid: true},
		Latitude: location.Latitude, Longitude: location.Longitude, UpdatedBy: location.UpdatedBy,
	})
}

// MaxBackupUploads is the most photos one [RecordBackupUploads] call may name.
const MaxBackupUploads = 1000

// ErrInvalidBackupDevice is returned for a device id or platform the backup
// record cannot store, a library count below zero, or more than
// [MaxBackupUploads] photos in one call.
var ErrInvalidBackupDevice = errors.New("invalid backup device")

// BackupPlatforms are the platforms a device may say it is.
var BackupPlatforms = []string{"android", "ios", "linux", "macos", "web", "windows"}

// BackupDeviceID names one of an account's devices.
type BackupDeviceID struct {
	// UserID is the account the device copies photos for.
	UserID int64
	// ClientID is the id the app made up and keeps on the device: 8 to 64
	// letters, digits, hyphens or underscores.
	ClientID string
	// Platform is one of [BackupPlatforms].
	Platform string
}

// BackupLibrary is what a device read from its own photo library.
type BackupLibrary struct {
	// Access is full, limited, denied, unsupported, or empty for older clients.
	Access string
	// Count is how many photos and videos the library holds.
	Count int64
	// SafeCount is how many items on the device the Quark confirmed safe.
	SafeCount *int64
	// PendingCount is how many items are not yet on the Quark.
	PendingCount *int64
	// FailedCount is how many items failed to back up.
	FailedCount *int64
	// WaitingICloudCount is how many items are only in iCloud.
	WaitingICloudCount *int64
	// RemovedOnQuarkCount is how many previously backed-up items were deleted
	// on the Quark.
	RemovedOnQuarkCount *int64
	// NewestAt is when its newest photo was made. Nil for an empty library.
	NewestAt *time.Time
	// NewestSafeAt is the newest capture date confirmed safe on the Quark.
	NewestSafeAt *time.Time
	// CheckedAt is when the device said so, by the Quark's clock.
	CheckedAt time.Time
}

// BackupDevice is what the Quark holds from one device, beside what the
// device last said about itself.
type BackupDevice struct {
	// ClientID is the device's own id.
	ClientID string
	// Label is the user-chosen name for the phone, empty if unnamed.
	Label string
	// Platform is one of [BackupPlatforms].
	Platform string
	// BackupEnabled reports whether automatic phone backup is turned on.
	BackupEnabled bool
	// TargetSerial is the storage device serial the phone backs up to, empty
	// for built-in storage.
	TargetSerial string
	// TargetDriveOnline reports whether TargetSerial is currently mounted.
	TargetDriveOnline bool
	// PhotoCount is how many photos the device copied that are still where
	// they landed, or where they were moved to since.
	PhotoCount int64
	// DeletedSinceReport is how many of this device's uploaded photos were
	// deleted on the Quark since its last library report.
	DeletedSinceReport int64
	// LastUploadAt is when the device last copied a photo, by the Quark's
	// clock. Nil until it has.
	LastUploadAt *time.Time
	// LastFinishedAt is when the device last completed a full backup run.
	LastFinishedAt *time.Time
	// NewestTakenAt is the latest capture date among the copied photos, as
	// each photo's own data spells it. Nil while none has been read.
	NewestTakenAt *time.Time
	// Library is nil for a device that cannot read its photo library.
	Library *BackupLibrary
}

// ListBackupDevicesParams names the account to list.
type ListBackupDevicesParams struct {
	// Ctx bounds the database reads.
	Ctx context.Context
	// Queries reads the backup record.
	Queries db.Querier
	// UserID is the account.
	UserID int64
	// Registry, when set, checks whether each device's target USB drive is
	// currently mounted.
	Registry vfs.Registry
}

// ListBackupDevicesResult holds the account's devices, oldest first.

// ListBackupDevices reports, for each device an account has copied photos
// from or checked in from, what is on the Quark and what the device last said
// its library held (#3569, #3701). It reports and compares nothing: whether a
// device is behind is the reader's call.
func ListBackupDevices(params ListBackupDevicesParams) ([]BackupDevice, error) {
	rows, err := params.Queries.ListPhotoBackupDevices(params.Ctx, params.UserID)
	if err != nil {
		return nil, fmt.Errorf("failed to list backup devices: %w", err)
	}
	devices := make([]BackupDevice, 0, len(rows))
	for _, row := range rows {
		count, err := params.Queries.CountPhotoBackupUploads(params.Ctx, row.ID)
		if err != nil {
			return nil, fmt.Errorf("failed to count copied photos: %w", err)
		}
		newest, err := params.Queries.NewestPhotoBackupTakenAt(params.Ctx, row.ID)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return nil, fmt.Errorf("failed to read the newest copied photo: %w", err)
		}
		device := BackupDevice{
			ClientID:           row.ClientID,
			Label:              row.Label,
			Platform:           row.Platform,
			BackupEnabled:      row.BackupEnabled,
			TargetSerial:       row.TargetSerial,
			TargetDriveOnline:  DriveOnline(params.Registry, row.TargetSerial),
			PhotoCount:         count,
			DeletedSinceReport: computeDeletedSinceReport(row.ServerCountAtReport, count, row.LastUploadAt, row.LibraryCheckedAt),
			LastUploadAt:       timeOrNil(row.LastUploadAt),
			LastFinishedAt:     timeOrNil(row.LastFinishedAt),
			NewestTakenAt:      timeOrNil(newest),
		}
		if row.LibraryCheckedAt.Valid {
			device.Library = &BackupLibrary{
				Access:              row.LibraryAccess.String,
				Count:               row.LibraryCount.Int64,
				SafeCount:           int64PtrOrNil(row.SafeCount),
				PendingCount:        int64PtrOrNil(row.PendingCount),
				FailedCount:         int64PtrOrNil(row.FailedCount),
				WaitingICloudCount:  int64PtrOrNil(row.WaitingIcloudCount),
				RemovedOnQuarkCount: int64PtrOrNil(row.RemovedOnQuarkCount),
				NewestAt:            timeOrNil(row.LibraryNewestAt),
				NewestSafeAt:        timeOrNil(row.NewestSafeAt),
				CheckedAt:           row.LibraryCheckedAt.Time,
			}
		}
		devices = append(devices, device)
	}
	return devices, nil
}

// ReportBackupLibraryParams carries what a device says about its library.
type ReportBackupLibraryParams struct {
	// Ctx bounds the database writes.
	Ctx context.Context
	// Queries writes the backup record.
	Queries db.Querier
	// Device is the device reporting.
	Device BackupDeviceID
	// Label, when non-nil, updates the user-chosen phone name.
	Label *string
	// BackupEnabled, when non-nil, updates whether automatic backup is enabled.
	BackupEnabled *bool
	// TargetSerial, when non-nil, updates the chosen target storage serial.
	TargetSerial *string
	// LastFinishedAt, when non-nil, updates when a full backup last finished.
	LastFinishedAt *time.Time
	// Library is what it read. Nil says it cannot read its library, which
	// clears whatever it said before. CheckedAt is ignored: Now is stored.
	Library *BackupLibrary
	// Now is the Quark's clock.
	Now time.Time
}

// ReportBackupLibraryResult is empty: the report is stored or it failed.

// ReportBackupLibrary stores what a device read from its own photo library,
// registering the device if this is the first the Quark hears of it (#3569,
// #3701).
func ReportBackupLibrary(params ReportBackupLibraryParams) error {
	if params.Label != nil {
		trimmed := strings.TrimSpace(*params.Label)
		if len(trimmed) > MaxBackupDeviceLabelLen {
			return fmt.Errorf("%w: the device label is too long", ErrInvalidBackupDevice)
		}
		params.Label = &trimmed
	}
	if params.TargetSerial != nil && len(*params.TargetSerial) > MaxBackupTargetSerialLen {
		return fmt.Errorf("%w: the target storage serial is too long", ErrInvalidBackupDevice)
	}
	if library := params.Library; library != nil {
		if library.Count < 0 {
			return fmt.Errorf("%w: the library count is below zero", ErrInvalidBackupDevice)
		}
		if !validBackupLibraryAccess(library.Access) {
			return fmt.Errorf("%w: unknown library access %q", ErrInvalidBackupDevice, library.Access)
		}
		for name, count := range map[string]*int64{
			"safeCount":           library.SafeCount,
			"pendingCount":        library.PendingCount,
			"failedCount":         library.FailedCount,
			"waitingICloudCount":  library.WaitingICloudCount,
			"removedOnQuarkCount": library.RemovedOnQuarkCount,
		} {
			if count != nil && *count < 0 {
				return fmt.Errorf("%w: %s is below zero", ErrInvalidBackupDevice, name)
			}
		}
	}
	row, err := registerBackupDevice(params.Ctx, params.Queries, params.Device)
	if err != nil {
		return err
	}
	update := db.SetPhotoBackupStatusParams{
		ID:             row.ID,
		Label:          nullStringFromPtr(params.Label),
		BackupEnabled:  nullBoolFromPtr(params.BackupEnabled),
		TargetSerial:   nullStringFromPtr(params.TargetSerial),
		LastFinishedAt: nullTimeFromPtr(params.LastFinishedAt),
	}
	if library := params.Library; library != nil {
		serverCount, err := params.Queries.CountPhotoBackupUploads(params.Ctx, row.ID)
		if err != nil {
			return fmt.Errorf("failed to count copied photos: %w", err)
		}
		update.LibraryAccess = nullStringIfNonEmpty(library.Access)
		update.LibraryCount = sql.NullInt64{Int64: library.Count, Valid: true}
		update.SafeCount = nullInt64FromPtr(library.SafeCount)
		update.PendingCount = nullInt64FromPtr(library.PendingCount)
		update.FailedCount = nullInt64FromPtr(library.FailedCount)
		update.WaitingIcloudCount = nullInt64FromPtr(library.WaitingICloudCount)
		update.RemovedOnQuarkCount = nullInt64FromPtr(library.RemovedOnQuarkCount)
		update.LibraryNewestAt = nullTimeFromPtr(library.NewestAt)
		update.NewestSafeAt = nullTimeFromPtr(library.NewestSafeAt)
		update.LibraryCheckedAt = sql.NullTime{Time: params.Now.UTC(), Valid: true}
		update.ServerCountAtReport = sql.NullInt64{Int64: serverCount, Valid: true}
	}
	if err := params.Queries.SetPhotoBackupStatus(params.Ctx, update); err != nil {
		return fmt.Errorf("failed to store the library report: %w", err)
	}
	return nil
}

// RecordBackupUploadsParams names the photos a device just copied.
type RecordBackupUploadsParams struct {
	// Ctx bounds the database writes.
	Ctx context.Context
	// Queries writes the backup record.
	Queries db.Querier
	// Device is the device that copied them.
	Device BackupDeviceID
	// Serial is the storage device they landed on, empty for the internal
	// drive.
	Serial string
	// RelPaths are where they landed, at most [MaxBackupUploads].
	RelPaths []string
	// Access decides which count: a photo the account cannot read is not
	// recorded.
	Access accessutil.Access
	// Exists reports whether a photo is on disk. One that is not is not
	// recorded. Nil treats every photo as present.
	Exists func(serial, relPath string) bool
	// Now is the Quark's clock.
	Now time.Time
}

// RecordBackupUploadsResult says how much of the report held up.

// Recorded is how many of the photos are on the Quark and readable by
// the account, whether or not they were recorded before.

// RecordBackupUploads records that a device copied the photos at the given
// paths (#3569). The Quark takes no device's word for it: a path counts only
// when a photo is on disk there, outside the trash, and the account can read
// it. The device's last copy time moves only when at least one path counts.
// A photo recorded for the first time is also recorded as imported, which
// puts it in the account's To-Do collection (#978).
func RecordBackupUploads(params RecordBackupUploadsParams) (

	int, error) {
	if len(params.RelPaths) > MaxBackupUploads {
		return 0, fmt.Errorf("%w: at most %d photos in one request, got %d",
			ErrInvalidBackupDevice, MaxBackupUploads, len(params.RelPaths))
	}
	row, err := registerBackupDevice(params.Ctx, params.Queries, params.Device)
	if err != nil {
		return 0, err
	}
	recorded := 0
	for _, relPath := range params.RelPaths {
		// The spelling the other photo tables key a path by, so the delete
		// and move cleanup finds the row.
		relPath = strings.TrimPrefix(path.Clean("/"+relPath), "/")
		if relPath == "" || storageutil.IsTrashPath(relPath) || storageutil.IsBackupPath(relPath) ||
			!params.Access.Check(params.Serial, relPath, accessutil.Read).Readable ||
			(params.Exists != nil && !params.Exists(params.Serial, relPath)) {
			continue
		}
		added, err := params.Queries.AddPhotoBackupUpload(params.Ctx, db.AddPhotoBackupUploadParams{
			BackupDeviceID: row.ID,
			DeviceSerial:   params.Serial,
			RelPath:        relPath,
		})
		if err != nil {
			return 0, fmt.Errorf("failed to record a copied photo: %w", err)
		}
		// A photo the device copies for the first time arrived by an
		// automatic import, so it goes in the account's To-Do (#978). One it
		// reports again, or one copied before To-Do existed, does not.
		if added > 0 {
			if err := params.Queries.AddPhotoImport(params.Ctx, db.AddPhotoImportParams{
				UserID: params.Device.UserID, DeviceSerial: params.Serial, RelPath: relPath,
			}); err != nil {
				return 0, fmt.Errorf("failed to record an imported photo: %w", err)
			}
		}
		recorded++
	}
	if recorded > 0 {
		if err := params.Queries.SetPhotoBackupLastUpload(params.Ctx, db.SetPhotoBackupLastUploadParams{
			ID:           row.ID,
			LastUploadAt: sql.NullTime{Time: params.Now.UTC(), Valid: true},
		}); err != nil {
			return 0, fmt.Errorf("failed to store the last copy time: %w", err)
		}
	}
	return recorded, nil
}

// ForgetBackupDeviceParams names the device to forget.
type ForgetBackupDeviceParams struct {
	// Ctx bounds the database write.
	Ctx context.Context
	// Queries writes the backup record.
	Queries db.Querier
	// UserID is the account the device belongs to.
	UserID int64
	// ClientID is the device's own id.
	ClientID string
}

// ForgetBackupDeviceResult says whether there was a device to forget.

// ForgetBackupDevice drops a device from an account's backup record, for a
// phone that was replaced (#3569). The photos it copied stay where they are.
func ForgetBackupDevice(params ForgetBackupDeviceParams) (bool,

	error) {
	deleted, err := params.Queries.DeletePhotoBackupDevice(params.Ctx, db.DeletePhotoBackupDeviceParams{
		UserID:   params.UserID,
		ClientID: params.ClientID,
	})
	if err != nil {
		return false, fmt.Errorf("failed to forget the backup device: %w", err)
	}
	return deleted > 0, nil
}

// registerBackupDevice validates device and returns its row, made if new.
func registerBackupDevice(ctx context.Context, queries db.Querier, device BackupDeviceID) (db.PhotoBackupDevice, error) {
	if !validBackupClientID(device.ClientID) {
		return db.PhotoBackupDevice{}, fmt.Errorf(
			"%w: the device id must be 8 to 64 letters, digits, hyphens or underscores", ErrInvalidBackupDevice)
	}
	known := false
	for _, platform := range BackupPlatforms {
		known = known || platform == device.Platform
	}
	if !known {
		return db.PhotoBackupDevice{}, fmt.Errorf("%w: unknown platform %q", ErrInvalidBackupDevice, device.Platform)
	}
	row, err := queries.RegisterPhotoBackupDevice(ctx, db.RegisterPhotoBackupDeviceParams{
		UserID:   device.UserID,
		ClientID: device.ClientID,
		Platform: device.Platform,
	})
	if err != nil {
		return db.PhotoBackupDevice{}, fmt.Errorf("failed to register the backup device: %w", err)
	}
	return row, nil
}

func validBackupClientID(id string) bool {
	if len(id) < 8 || len(id) > 64 {
		return false
	}
	for _, c := range id {
		if (c < '0' || c > '9') && (c < 'a' || c > 'z') && (c < 'A' || c > 'Z') && c != '-' && c != '_' {
			return false
		}
	}
	return true
}

func timeOrNil(t sql.NullTime) *time.Time {
	if !t.Valid {
		return nil
	}
	return &t.Time
}
