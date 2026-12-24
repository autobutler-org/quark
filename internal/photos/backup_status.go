package photos

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"log"
	"path"
	"strconv"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

const (
	// MaxKnownHashesBodyBytes caps a POST /photos/known-hashes JSON body.
	// 1,000 64-character SHA-256 hex hashes plus JSON framing fit in ~68 KiB.
	MaxKnownHashesBodyBytes int64 = 128 << 10

	// MaxBackupDeviceBodyBytes caps a PUT /photos/backup-devices/{id} JSON body.
	MaxBackupDeviceBodyBytes int64 = 16 << 10

	// MaxBackupUploadsBodyBytes caps a POST /photos/backup-devices/{id}/uploads
	// JSON body carrying up to MaxBackupUploads relative paths.
	MaxBackupUploadsBodyBytes int64 = 512 << 10

	// MaxBackupDeviceLabelLen caps a user-chosen phone label stored in
	// photo_backup_devices.
	MaxBackupDeviceLabelLen = 120

	// MaxBackupTargetSerialLen caps a target storage device serial stored in
	// photo_backup_devices.
	MaxBackupTargetSerialLen = 128

	// PhotoHashEpochSettingKey stores the monotonic photo library hash epoch
	// in settings (#3701).
	PhotoHashEpochSettingKey = "photos.hashEpoch"
)

// BackupLibraryAccessValues are the library permission levels a device may
// report on PUT /photos/backup-devices/{id}.
var BackupLibraryAccessValues = []string{"full", "limited", "denied", "unsupported"}

// FilePresence reports what [StatIn] found for a stored photo_hashes row.
type FilePresence int

const (
	// FilePresent means the file exists on an online drive and is not document
	// media.
	FilePresent FilePresence = iota
	// FileMissing means the drive is online and the file is absent (or is
	// document media), so its stale hash row can be dropped.
	FileMissing
	// DriveOffline means the file lives on an external drive that is currently
	// unplugged; its hash row must be kept and reported as unavailable.
	DriveOffline
	// FileStatError means stat failed for an unexpected reason; keep the row
	// without falsely claiming the file is known or deleted.
	FileStatError
)

// FileStat describes the live disk state of a photo_hashes row.
type FileStat struct {
	Presence    FilePresence
	HasMetadata bool
	Size        int64
	ModTime     time.Time
	HasOriginal bool
}

// StatIn inspects each photo or video through its device's VFS namespace,
// distinguishing unplugged USB drives ([DriveOffline]) from files missing on
// an online drive ([FileMissing]). When needOriginal is true, it also checks
// whether the kept pre-edit copy in `.quark-originals/` is still present.
func StatIn(ctx context.Context, registry vfs.Registry) func(serial, relPath string, needOriginal bool) FileStat {
	legacyChecked := false
	return func(serial, relPath string, needOriginal bool) FileStat {
		if registry == nil {
			return FileStat{Presence: FileMissing}
		}
		fsys, err := vfs.FilesFS(registry, serial)
		if err != nil {
			if errors.Is(err, vfs.ErrNotFound) {
				if serial != "" {
					return FileStat{Presence: DriveOffline}
				}
				return FileStat{Presence: FileMissing}
			}
			return FileStat{Presence: FileStatError}
		}
		if !legacyChecked && strings.HasSuffix(strings.ToLower(path.Base(path.Dir(relPath))), "_media") &&
			!IsDocumentMedia(ctx, fsys, relPath) {
			legacyChecked = true
			adoptLegacyDocumentMedia(ctx, registry, legacyDocumentSlides(ctx, registry))
		}
		if IsDocumentMedia(ctx, fsys, relPath) {
			return FileStat{Presence: FileMissing}
		}
		info, err := fsys.Stat(ctx, relPath)
		if err != nil {
			if errors.Is(err, vfs.ErrNotFound) {
				return FileStat{Presence: FileMissing}
			}
			return FileStat{Presence: FileStatError}
		}
		hasOriginal := false
		if needOriginal {
			_, origErr := fsys.Stat(ctx, OriginalPath(relPath))
			hasOriginal = origErr == nil
		}
		return FileStat{
			Presence:    FilePresent,
			HasMetadata: true,
			Size:        info.Size,
			ModTime:     info.ModTime,
			HasOriginal: hasOriginal,
		}
	}
}

// DriveOnline reports whether the storage device for serial is currently
// mounted. An empty serial names built-in storage, which is always online.
func DriveOnline(registry vfs.Registry, serial string) bool {
	if serial == "" || registry == nil {
		return true
	}
	_, err := vfs.FilesFS(registry, serial)
	return err == nil
}

// PhotoIndexComplete reports whether the background library hash pass is idle
// (neither running nor paused). Nil assumes no background pass is pending.
func PhotoIndexComplete(control *IndexControl) bool {
	if control == nil {
		return true
	}
	st := control.snapshot()
	return !st.Running && !st.Paused
}

// ReadPhotoHashEpoch returns the current monotonic photo library hash epoch,
// or 0 when none has been recorded yet.
func ReadPhotoHashEpoch(ctx context.Context, queries db.Querier) (int64, error) {
	if queries == nil {
		return 0, nil
	}
	raw, err := queries.GetSetting(ctx, PhotoHashEpochSettingKey)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, nil
	}
	if err != nil {
		return 0, fmt.Errorf("read photo hash epoch: %w", err)
	}
	n, err := strconv.ParseInt(strings.TrimSpace(raw), 10, 64)
	if err != nil || n < 0 {
		return 0, nil
	}
	return n, nil
}

// BumpPhotoHashEpoch advances and returns the monotonic photo library hash
// epoch in settings (#3701).
func BumpPhotoHashEpoch(ctx context.Context, queries db.Querier) (int64, error) {
	if queries == nil {
		return 0, nil
	}
	epoch, err := queries.BumpPhotoHashEpoch(ctx)
	if err != nil {
		return 0, fmt.Errorf("bump photo hash epoch: %w", err)
	}
	return epoch, nil
}

func bumpPhotoHashEpochQuietly(ctx context.Context, queries db.Querier) {
	if queries == nil {
		return
	}
	if _, err := BumpPhotoHashEpoch(ctx, queries); err != nil {
		log.Printf("quark: photos: bump hash epoch: %v", err)
	}
}

// CheckBackupHashesParams names a phone's batch of SHA-256 content hashes to
// verify against the Quark's live photo and video library (#3701).
type CheckBackupHashesParams struct {
	// Ctx bounds the database and VFS reads.
	Ctx context.Context
	// Queries reads stored photo hashes and the library hash epoch.
	Queries db.Querier
	// Hashes are SHA-256 content hashes in 64 lowercase hex characters, at
	// most [MaxKnownHashes].
	Hashes []string
	// Access filters rows to photos and videos the caller can read.
	Access accessutil.Access
	// Stat inspects each candidate path on disk. Nil treats every row as
	// present without checking file size, mtime, or kept originals.
	Stat func(serial, relPath string, needOriginal bool) FileStat
	// PhotoIndex, when set, supplies IndexComplete.
	PhotoIndex *IndexControl
}

// CheckBackupHashesResult reports which hashes from a batch are safely stored
// on an online drive, which sit on an unplugged USB drive, and whether the
// server's hash index is complete.
type CheckBackupHashesResult struct {
	// Known lists each confirmed hash once, in the order first asked.
	Known []string
	// Unavailable lists hashes stored for readable files on currently unplugged
	// drives, in the order first asked, excluding any already in Known.
	Unavailable []string
	// IndexComplete is true when no background hash index pass is running or
	// paused.
	IndexComplete bool
	// HashEpoch is the monotonic library hash epoch.
	HashEpoch int64
}

// CheckBackupHashes verifies up to [MaxKnownHashes] SHA-256 content hashes in
// one batched SQL query (#3701). It validates file size and modification time
// when recorded on the row, preserves rows for unplugged USB drives in
// [CheckBackupHashesResult.Unavailable], and honors pre-edit hashes stored in
// original_content_hash when the kept original still exists on disk.
func CheckBackupHashes(params CheckBackupHashesParams) (CheckBackupHashesResult, error) {
	if len(params.Hashes) > MaxKnownHashes {
		return CheckBackupHashesResult{}, fmt.Errorf("%w: at most %d hashes in one request, got %d",
			ErrInvalidHashes, MaxKnownHashes, len(params.Hashes))
	}
	unique := make([]string, 0, len(params.Hashes))
	asked := make(map[string]bool, len(params.Hashes))
	for _, hash := range params.Hashes {
		if !isSHA256Hex(hash) {
			return CheckBackupHashesResult{}, fmt.Errorf("%w: each hash must be 64 lowercase hex characters", ErrInvalidHashes)
		}
		if asked[hash] {
			continue
		}
		asked[hash] = true
		unique = append(unique, hash)
	}

	result := CheckBackupHashesResult{
		Known:         []string{},
		Unavailable:   []string{},
		IndexComplete: PhotoIndexComplete(params.PhotoIndex),
	}
	epoch, err := ReadPhotoHashEpoch(params.Ctx, params.Queries)
	if err != nil {
		return CheckBackupHashesResult{}, err
	}
	result.HashEpoch = epoch
	if len(unique) == 0 {
		return result, nil
	}

	rows, err := params.Queries.ListPhotosByContentHashes(params.Ctx, db.MarshalStringList(unique))
	if err != nil {
		return CheckBackupHashesResult{}, fmt.Errorf("failed to look up content hashes: %w", err)
	}

	byContent := make(map[string][]db.ListPhotosByContentHashesRow, len(rows))
	byOriginal := make(map[string][]db.ListPhotosByContentHashesRow)
	for _, row := range rows {
		if row.ContentHash.Valid && asked[row.ContentHash.String] {
			byContent[row.ContentHash.String] = append(byContent[row.ContentHash.String], row)
		}
		if row.OriginalContentHash.Valid && asked[row.OriginalContentHash.String] {
			byOriginal[row.OriginalContentHash.String] = append(byOriginal[row.OriginalContentHash.String], row)
		}
	}

	type statKey struct {
		serial       string
		relPath      string
		needOriginal bool
	}
	statCache := make(map[statKey]FileStat)
	dropped := make(map[string]bool)
	statOf := func(serial, relPath string, needOriginal bool) FileStat {
		key := statKey{serial: serial, relPath: relPath, needOriginal: needOriginal}
		if cached, ok := statCache[key]; ok {
			return cached
		}
		st := params.Stat(serial, relPath, needOriginal)
		statCache[key] = st
		return st
	}
	dropStale := func(serial, relPath string) {
		key := serial + "\x00" + relPath
		if dropped[key] {
			return
		}
		dropped[key] = true
		if err := params.Queries.DeletePhotoHash(params.Ctx, db.DeletePhotoHashParams{
			DeviceSerial: serial,
			RelPath:      relPath,
		}); err != nil {
			log.Printf("quark: known hashes: drop hashes of stale %q (serial=%q): %v",
				relPath, serial, err)
		}
	}

	type candidate struct {
		row         db.ListPhotosByContentHashesRow
		viaOriginal bool
	}

	for _, hash := range unique {
		candidates := make([]candidate, 0, len(byContent[hash])+len(byOriginal[hash]))
		for _, row := range byContent[hash] {
			candidates = append(candidates, candidate{row: row})
		}
		for _, row := range byOriginal[hash] {
			if row.ContentHash.Valid && row.ContentHash.String == hash {
				continue
			}
			candidates = append(candidates, candidate{row: row, viaOriginal: true})
		}

		matched := false
		sawOffline := false
		for _, item := range candidates {
			row := item.row
			if storageutil.IsTrashPath(row.RelPath) || storageutil.IsBackupPath(row.RelPath) ||
				!params.Access.Check(row.DeviceSerial, row.RelPath, accessutil.Read).Readable {
				continue
			}
			if params.Stat == nil {
				matched = true
				break
			}
			st := statOf(row.DeviceSerial, row.RelPath, item.viaOriginal)
			switch st.Presence {
			case DriveOffline:
				sawOffline = true
				continue
			case FileMissing:
				dropStale(row.DeviceSerial, row.RelPath)
				continue
			case FileStatError:
				continue
			case FilePresent:
				if !fileMetadataMatches(row, st) {
					dropStale(row.DeviceSerial, row.RelPath)
					continue
				}
				if item.viaOriginal && !st.HasOriginal {
					continue
				}
				matched = true
			}
			if matched {
				break
			}
		}
		if matched {
			result.Known = append(result.Known, hash)
		} else if sawOffline {
			result.Unavailable = append(result.Unavailable, hash)
		}
	}

	return result, nil
}

func fileMetadataMatches(row db.ListPhotosByContentHashesRow, st FileStat) bool {
	if !st.HasMetadata {
		return true
	}
	if row.FileSize.Valid && st.Size != row.FileSize.Int64 {
		return false
	}
	if row.FileMtime.Valid && !st.ModTime.IsZero() {
		// Compare at second precision so filesystems with 1–2s timestamp
		// granularity (exFAT/FAT32) do not trigger false mismatches.
		if !st.ModTime.UTC().Truncate(time.Second).Equal(row.FileMtime.Time.UTC().Truncate(time.Second)) {
			return false
		}
	}
	return true
}

func validBackupLibraryAccess(access string) bool {
	if access == "" {
		return true
	}
	for _, allowed := range BackupLibraryAccessValues {
		if access == allowed {
			return true
		}
	}
	return false
}

func computeDeletedSinceReport(
	serverCountAtReport sql.NullInt64,
	currentCount int64,
	lastUploadAt sql.NullTime,
	checkedAt sql.NullTime,
) int64 {
	if !serverCountAtReport.Valid || !checkedAt.Valid {
		return 0
	}
	if lastUploadAt.Valid && lastUploadAt.Time.After(checkedAt.Time) {
		return 0
	}
	if currentCount >= serverCountAtReport.Int64 {
		return 0
	}
	return serverCountAtReport.Int64 - currentCount
}

func int64PtrOrNil(v sql.NullInt64) *int64 {
	if !v.Valid {
		return nil
	}
	n := v.Int64
	return &n
}

func nullInt64FromPtr(v *int64) sql.NullInt64 {
	if v == nil {
		return sql.NullInt64{}
	}
	return sql.NullInt64{Int64: *v, Valid: true}
}

func nullTimeFromPtr(v *time.Time) sql.NullTime {
	if v == nil {
		return sql.NullTime{}
	}
	return sql.NullTime{Time: v.UTC(), Valid: true}
}

func nullStringIfNonEmpty(s string) sql.NullString {
	if s == "" {
		return sql.NullString{}
	}
	return sql.NullString{String: s, Valid: true}
}

func nullStringFromPtr(v *string) sql.NullString {
	if v == nil {
		return sql.NullString{}
	}
	return sql.NullString{String: *v, Valid: true}
}

func nullBoolFromPtr(v *bool) sql.NullBool {
	if v == nil {
		return sql.NullBool{}
	}
	return sql.NullBool{Bool: *v, Valid: true}
}

// BackupLibrarySummary reports account-level library index and offline-drive
// state beside the per-device backup status list (#3701).
type BackupLibrarySummary struct {
	// IndexComplete is true when no background hash index pass is running or
	// paused.
	IndexComplete bool `json:"indexComplete"`
	// HashEpoch is the monotonic library hash epoch.
	HashEpoch int64 `json:"hashEpoch"`
	// OfflineDrives lists target drive serials referenced by the account's
	// backup devices that are currently unplugged.
	OfflineDrives []string `json:"offlineDrives"`
}
