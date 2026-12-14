// Package notifications derives per-account system notifications and serves HTTP routes.
package notifications

import (
	"context"
	"fmt"
	"github.com/autobutler-org/quark/internal/camera"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"maps"
	"slices"
	"time"
)

// Type names a kind of notification.
type Type = usersettingsutil.NotificationType

const (
	// TypeBackupDue means no backup drive holds a complete snapshot run.
	TypeBackupDue = usersettingsutil.NotificationTypeBackupDue
	// TypeBackupStale means the newest complete snapshot run on any backup
	// drive is at least BackupStaleAfter old.
	TypeBackupStale = usersettingsutil.NotificationTypeBackupStale
	// TypeCameraCard is a camera card plugged in with photos to import.
	TypeCameraCard = usersettingsutil.NotificationTypeCameraCard
	// TypeBackupCheckFailed means the Quark's last check of a backup drive
	// found its newest run damaged.
	TypeBackupCheckFailed = usersettingsutil.NotificationTypeBackupCheckFailed
)

// BackupStaleAfter is how old the last snapshot backup gets before it is
// stale. Provisional: the trigger policy is still to be settled with product
// (#2493).
const BackupStaleAfter = 30 * 24 * time.Hour

// BackupLink is the app route a backup or camera card notification opens: the
// Quark admin page's Storage tab, where a snapshot backup or an import is started.
const BackupLink = "/admin/storage"

// Types returns every notification type.
func Types() []Type {
	return usersettingsutil.NotificationTypes()
}

// Notification is one thing to tell an account. It carries no title or body:
// the client owns the copy and writes it from Type.
type Notification struct {
	Type Type `json:"type"`
	// Link is the app route to open when the notification is tapped.
	Link string `json:"link"`
	// LastBackupAt is when the last snapshot backup completed. Only
	// TypeBackupStale carries it.
	LastBackupAt *time.Time `json:"lastBackupAt,omitempty"`
	// DeviceSerial is the card's serial for TypeCameraCard, which also
	// carries the Photos and Videos the card holds, and the backup drive's
	// for TypeBackupCheckFailed.
	DeviceSerial string `json:"deviceSerial,omitempty"`
	Photos       int    `json:"photos,omitempty"`
	Videos       int    `json:"videos,omitempty"`
	// CheckedAt is when the failed check ran. Only TypeBackupCheckFailed
	// carries it.
	CheckedAt *time.Time `json:"checkedAt,omitempty"`
}

// ListParams describes the account to list notifications for.
type ListParams struct {
	// Queries holds the device roles and each backup drive's run cache,
	// which [backup.LastSnapshot] reads.
	Queries db.Querier
	// IsAdmin is whether the account is an admin.
	IsAdmin bool
	// Disabled is the types the account turned off.
	Disabled []Type
	// Now is the time to judge staleness against.
	Now time.Time
	// CameraCards are the camera cards to offer an import from, as
	// [camera.Offers] lists them.
	CameraCards []camera.Offer
}

// ListResult is an account's current notifications.
type ListResult struct {
	// Notifications is never nil, so an account with none reads [].
	Notifications []Notification `json:"notifications"`
}

// List returns an account's current notifications.
//
// Every type goes to admins only, since only an admin can start a backup or
// import from a card.
// An admin gets TypeBackupDue while no backup drive holds a complete run and
// TypeBackupStale once the newest run is BackupStaleAfter old. The runs are
// the record (#4044): deleting or pruning the last one brings TypeBackupDue
// back. Because the list is derived, there is at most one backup notification
// however often it is asked for, and it clears itself when a snapshot backup
// completes. That is
// all the coalescing and rate limiting these types need. TypeCameraCard is
// derived the same way: one per card in CameraCards, gone once the card is
// imported or unplugged. TypeBackupCheckFailed is one per backup drive whose
// last check failed, gone once a later check passes.
func List(ctx context.Context, params ListParams) (ListResult, error) {
	result := ListResult{Notifications: []Notification{}}
	if !params.IsAdmin {
		return result, nil
	}
	last, err := backup.LastSnapshot(ctx, params.Queries)
	if err != nil {
		return ListResult{}, fmt.Errorf("list notifications: %w", err)
	}
	backupNotification := Notification{Type: TypeBackupDue, Link: BackupLink}
	if !last.IsZero() {
		backupNotification.Type = TypeBackupStale
		backupNotification.LastBackupAt = &last
	}
	if (last.IsZero() || params.Now.Sub(last) >= BackupStaleAfter) &&
		!slices.Contains(params.Disabled, backupNotification.Type) {
		result.Notifications = append(result.Notifications, backupNotification)
	}
	if !slices.Contains(params.Disabled, TypeBackupCheckFailed) {
		failed, err := backup.FailedChecks(ctx, params.Queries)
		if err != nil {
			return ListResult{}, fmt.Errorf("list notifications: %w", err)
		}
		for _, serial := range slices.Sorted(maps.Keys(failed)) {
			checkedAt := failed[serial].CheckedAt
			result.Notifications = append(result.Notifications, Notification{
				Type:         TypeBackupCheckFailed,
				Link:         BackupLink,
				DeviceSerial: serial,
				CheckedAt:    &checkedAt,
			})
		}
	}
	if !slices.Contains(params.Disabled, TypeCameraCard) {
		for _, card := range params.CameraCards {
			result.Notifications = append(result.Notifications, Notification{
				Type:         TypeCameraCard,
				Link:         BackupLink,
				DeviceSerial: card.DeviceSerial,
				Photos:       card.Photos,
				Videos:       card.Videos,
			})
		}
	}
	return result, nil
}
