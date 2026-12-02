package photoutil

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"path"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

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
	// Count is how many photos the library holds.
	Count int64
	// NewestAt is when its newest photo was made. Nil for an empty library.
	NewestAt *time.Time
	// CheckedAt is when the device said so, by the Quark's clock.
	CheckedAt time.Time
}

// BackupDevice is what the Quark holds from one device, beside what the
// device last said about itself.
type BackupDevice struct {
	// ClientID is the device's own id.
	ClientID string
	// Platform is one of [BackupPlatforms].
	Platform string
	// PhotoCount is how many photos the device copied that are still where
	// they landed, or where they were moved to since.
	PhotoCount int64
	// LastUploadAt is when the device last copied a photo, by the Quark's
	// clock. Nil until it has.
	LastUploadAt *time.Time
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
}

// ListBackupDevicesResult holds the account's devices, oldest first.
type ListBackupDevicesResult struct {
	Devices []BackupDevice
}

// ListBackupDevices reports, for each device an account has copied photos
// from or checked in from, what is on the Quark and what the device last said
// its library held (#3569). It reports and compares nothing: whether a device
// is behind is the reader's call.
func ListBackupDevices(params ListBackupDevicesParams) (ListBackupDevicesResult, error) {
	rows, err := params.Queries.ListPhotoBackupDevices(params.Ctx, params.UserID)
	if err != nil {
		return ListBackupDevicesResult{}, fmt.Errorf("failed to list backup devices: %w", err)
	}
	devices := make([]BackupDevice, 0, len(rows))
	for _, row := range rows {
		count, err := params.Queries.CountPhotoBackupUploads(params.Ctx, row.ID)
		if err != nil {
			return ListBackupDevicesResult{}, fmt.Errorf("failed to count copied photos: %w", err)
		}
		newest, err := params.Queries.NewestPhotoBackupTakenAt(params.Ctx, row.ID)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return ListBackupDevicesResult{}, fmt.Errorf("failed to read the newest copied photo: %w", err)
		}
		device := BackupDevice{
			ClientID:      row.ClientID,
			Platform:      row.Platform,
			PhotoCount:    count,
			LastUploadAt:  timeOrNil(row.LastUploadAt),
			NewestTakenAt: timeOrNil(newest),
		}
		if row.LibraryCheckedAt.Valid {
			device.Library = &BackupLibrary{
				Count:     row.LibraryCount.Int64,
				NewestAt:  timeOrNil(row.LibraryNewestAt),
				CheckedAt: row.LibraryCheckedAt.Time,
			}
		}
		devices = append(devices, device)
	}
	return ListBackupDevicesResult{Devices: devices}, nil
}

// ReportBackupLibraryParams carries what a device says about its library.
type ReportBackupLibraryParams struct {
	// Ctx bounds the database writes.
	Ctx context.Context
	// Queries writes the backup record.
	Queries db.Querier
	// Device is the device reporting.
	Device BackupDeviceID
	// Library is what it read. Nil says it cannot read its library, which
	// clears whatever it said before. CheckedAt is ignored: Now is stored.
	Library *BackupLibrary
	// Now is the Quark's clock.
	Now time.Time
}

// ReportBackupLibraryResult is empty: the report is stored or it failed.
type ReportBackupLibraryResult struct{}

// ReportBackupLibrary stores what a device read from its own photo library,
// registering the device if this is the first the Quark hears of it (#3569).
func ReportBackupLibrary(params ReportBackupLibraryParams) (ReportBackupLibraryResult, error) {
	if params.Library != nil && params.Library.Count < 0 {
		return ReportBackupLibraryResult{}, fmt.Errorf("%w: the library count is below zero", ErrInvalidBackupDevice)
	}
	row, err := registerBackupDevice(params.Ctx, params.Queries, params.Device)
	if err != nil {
		return ReportBackupLibraryResult{}, err
	}
	update := db.SetPhotoBackupLibraryParams{ID: row.ID}
	if library := params.Library; library != nil {
		update.LibraryCount = sql.NullInt64{Int64: library.Count, Valid: true}
		update.LibraryCheckedAt = sql.NullTime{Time: params.Now.UTC(), Valid: true}
		if library.NewestAt != nil {
			update.LibraryNewestAt = sql.NullTime{Time: library.NewestAt.UTC(), Valid: true}
		}
	}
	if err := params.Queries.SetPhotoBackupLibrary(params.Ctx, update); err != nil {
		return ReportBackupLibraryResult{}, fmt.Errorf("failed to store the library report: %w", err)
	}
	return ReportBackupLibraryResult{}, nil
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
type RecordBackupUploadsResult struct {
	// Recorded is how many of the photos are on the Quark and readable by
	// the account, whether or not they were recorded before.
	Recorded int
}

// RecordBackupUploads records that a device copied the photos at the given
// paths (#3569). The Quark takes no device's word for it: a path counts only
// when a photo is on disk there, outside the trash, and the account can read
// it. The device's last copy time moves only when at least one path counts.
func RecordBackupUploads(params RecordBackupUploadsParams) (RecordBackupUploadsResult, error) {
	if len(params.RelPaths) > MaxBackupUploads {
		return RecordBackupUploadsResult{}, fmt.Errorf("%w: at most %d photos in one request, got %d",
			ErrInvalidBackupDevice, MaxBackupUploads, len(params.RelPaths))
	}
	row, err := registerBackupDevice(params.Ctx, params.Queries, params.Device)
	if err != nil {
		return RecordBackupUploadsResult{}, err
	}
	recorded := 0
	for _, relPath := range params.RelPaths {
		// The spelling the other photo tables key a path by, so the delete
		// and move cleanup finds the row.
		relPath = strings.TrimPrefix(path.Clean("/"+relPath), "/")
		if relPath == "" || storageutil.IsTrashPath(relPath) ||
			!params.Access.Check(params.Serial, relPath, accessutil.Read).Readable ||
			(params.Exists != nil && !params.Exists(params.Serial, relPath)) {
			continue
		}
		if _, err := params.Queries.AddPhotoBackupUpload(params.Ctx, db.AddPhotoBackupUploadParams{
			BackupDeviceID: row.ID,
			DeviceSerial:   params.Serial,
			RelPath:        relPath,
		}); err != nil {
			return RecordBackupUploadsResult{}, fmt.Errorf("failed to record a copied photo: %w", err)
		}
		recorded++
	}
	if recorded > 0 {
		if err := params.Queries.SetPhotoBackupLastUpload(params.Ctx, db.SetPhotoBackupLastUploadParams{
			ID:           row.ID,
			LastUploadAt: sql.NullTime{Time: params.Now.UTC(), Valid: true},
		}); err != nil {
			return RecordBackupUploadsResult{}, fmt.Errorf("failed to store the last copy time: %w", err)
		}
	}
	return RecordBackupUploadsResult{Recorded: recorded}, nil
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
type ForgetBackupDeviceResult struct {
	Found bool
}

// ForgetBackupDevice drops a device from an account's backup record, for a
// phone that was replaced (#3569). The photos it copied stay where they are.
func ForgetBackupDevice(params ForgetBackupDeviceParams) (ForgetBackupDeviceResult, error) {
	deleted, err := params.Queries.DeletePhotoBackupDevice(params.Ctx, db.DeletePhotoBackupDeviceParams{
		UserID:   params.UserID,
		ClientID: params.ClientID,
	})
	if err != nil {
		return ForgetBackupDeviceResult{}, fmt.Errorf("failed to forget the backup device: %w", err)
	}
	return ForgetBackupDeviceResult{Found: deleted > 0}, nil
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
