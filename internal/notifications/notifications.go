// Package notifications derives per-account system notifications and serves HTTP routes.
package notifications

import (
	"context"
	"fmt"
	"github.com/autobutler-org/quark/internal/audit"
	"github.com/autobutler-org/quark/internal/calendar"
	"github.com/autobutler-org/quark/internal/camera"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"maps"
	"slices"
	"strconv"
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
	// TypeBackupKeyUnconfirmed means a backup drive holds a complete run and
	// no admin has confirmed writing down the Backup Key (#6086).
	TypeBackupKeyUnconfirmed = usersettingsutil.NotificationTypeBackupKeyUnconfirmed
	// TypeFeedNewEntries means one or more opted-in feeds received new
	// entries during a sync run.
	TypeFeedNewEntries = usersettingsutil.NotificationTypeFeedNewEntries
	// TypeCalendarReminder is one calendar event's reminder, due now (#4843).
	TypeCalendarReminder = usersettingsutil.NotificationTypeCalendarReminder
	// TypeOneAdmin asks the Quark's only active admin to name a second one
	// (#5223).
	TypeOneAdmin = usersettingsutil.NotificationTypeOneAdmin
	// TypeOffsiteBackupFailed means the copy to the off-site bucket needs
	// someone: it failed twice in a row, or once in a way trying again
	// cannot fix (#4448).
	TypeOffsiteBackupFailed = usersettingsutil.NotificationTypeOffsiteBackupFailed
	// TypeOffsiteBackupStale means the newest whole off-site copy is out of
	// date (#4448).
	TypeOffsiteBackupStale = usersettingsutil.NotificationTypeOffsiteBackupStale
	// TypePhotoComments means other people commented on photos in an album
	// the account owns or is a member of (#4182).
	TypePhotoComments = usersettingsutil.NotificationTypePhotoComments
	// TypeAccountActivity means something was done to the account that it
	// has not looked at yet in its account activity (#5448).
	TypeAccountActivity = usersettingsutil.NotificationTypeAccountActivity
	// TypeHouseholdActivity means another admin changed who runs the Quark
	// or shut an account out, and this admin has not looked at the activity
	// log since (#5448).
	TypeHouseholdActivity = usersettingsutil.NotificationTypeHouseholdActivity
)

// BackupStaleAfter is how old the last snapshot backup gets before it is
// stale. Provisional: the trigger policy is still to be settled with product
// (#2493).
const BackupStaleAfter = 30 * 24 * time.Hour

// BackupLink is the app route a backup or camera card notification opens:
// Settings' Storage section, where a snapshot backup or an import is started.
const BackupLink = "/settings/storage"

// FeedsLink is the app route a feed notification opens.
const FeedsLink = "/feeds"

// CalendarLink is the app route a calendar reminder opens, followed by
// ?date= and the occurrence's date, so the calendar opens on that day in the
// view the account chose.
const CalendarLink = "/calendar"

// OneAdminAfter is how long another active account has been on the Quark
// before its only admin gets TypeOneAdmin, so a new household member is not
// pushed into running the Quark on their first day.
const OneAdminAfter = 7 * 24 * time.Hour

// PeopleLink is the app route TypeOneAdmin opens: Settings > People, where
// an admin makes another account an admin.
const PeopleLink = "/settings/people"

// AccountActivityLink is the app route TypeAccountActivity opens: Settings >
// Account, where the account reads what was done to it.
const AccountActivityLink = "/settings/account"

// AlbumLink is the app route a photo comments notification opens, followed by
// the album's id: the Photos page showing that album.
const AlbumLink = "/photos?album="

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
	// LastBackupAt is when the last snapshot backup completed, for
	// TypeBackupStale, and when the newest whole off-site copy finished, for
	// TypeOffsiteBackupStale. No other type carries it.
	LastBackupAt *time.Time `json:"lastBackupAt,omitempty"`
	// Failure is why the off-site copy failed: sign-in, bucket, full,
	// unreachable, key or other. Only TypeOffsiteBackupFailed carries it,
	// with CheckedAt as when the copy failed. It never names the bucket.
	Failure string `json:"failure,omitempty"`
	// DeviceSerial is the card's serial for TypeCameraCard, which also
	// carries the Photos and Videos the card holds, and the backup drive's
	// for TypeBackupCheckFailed.
	DeviceSerial string `json:"deviceSerial,omitempty"`
	Photos       int    `json:"photos,omitempty"`
	Videos       int    `json:"videos,omitempty"`
	// CheckedAt is when the failed check ran, for TypeBackupCheckFailed, and
	// when the off-site copy failed, for TypeOffsiteBackupFailed.
	CheckedAt *time.Time `json:"checkedAt,omitempty"`
	// EntryCount, FeedCount, FeedID, FeedName, and Digest are set for
	// TypeFeedNewEntries (#3717). Article titles and feed URLs are never
	// included.
	EntryCount int    `json:"entryCount,omitempty"`
	FeedCount  int    `json:"feedCount,omitempty"`
	FeedID     int64  `json:"feedId,omitempty"`
	FeedName   string `json:"feedName,omitempty"`
	Digest     bool   `json:"digest,omitempty"`
	// EventID, EventTitle, StartsAt and AllDay are set for
	// TypeCalendarReminder: the event, and when its due occurrence starts.
	// An all-day occurrence's StartsAt is midnight UTC on its first date, as
	// the calendar API stores an all-day date.
	EventID    int64      `json:"eventId,omitempty"`
	EventTitle string     `json:"eventTitle,omitempty"`
	StartsAt   *time.Time `json:"startsAt,omitempty"`
	AllDay     bool       `json:"allDay,omitempty"`
	// AlbumID, AlbumName and CommentCount are set for TypePhotoComments
	// (#4182): the album, and how many comments other people wrote there that
	// the account has not looked at. Comment text and authors are never
	// included.
	AlbumID      int64  `json:"albumId,omitempty"`
	AlbumName    string `json:"albumName,omitempty"`
	CommentCount int64  `json:"commentCount,omitempty"`
	// ActivityCount, ActivityAction and ActivityActor are set for
	// TypeAccountActivity and TypeHouseholdActivity (#5448): how many audit
	// events the account has not looked at, and the newest one's action and
	// the username of who did it. TypeHouseholdActivity also carries
	// ActivityTarget, the username it was done to. A path, a reason and
	// metadata are never included.
	ActivityCount  int64  `json:"activityCount,omitempty"`
	ActivityAction string `json:"activityAction,omitempty"`
	ActivityActor  string `json:"activityActor,omitempty"`
	ActivityTarget string `json:"activityTarget,omitempty"`
}

// ListParams describes the account to list notifications for.
type ListParams struct {
	// Queries holds the device roles, each backup drive's run cache, and
	// per-user feed notification batches.
	Queries db.Querier
	// UserID is the signed-in account id.
	UserID int64
	// IsAdmin is whether the account is an admin.
	IsAdmin bool
	// Disabled is the types the account turned off.
	Disabled []Type
	// QuietHours suppresses TypeFeedNewEntries while Now falls inside the
	// account's quiet hours window.
	QuietHours *usersettingsutil.QuietHours
	// HiddenCalendars are the followed calendars the account hid, whose
	// reminders it does not get.
	HiddenCalendars []int64
	// RemindEveryone is the account's calendarRemindEveryone setting: its
	// calendar reminders are every event's, not only those it is for.
	RemindEveryone bool
	// Now is the time to judge staleness and quiet hours against.
	Now time.Time
	// CameraCards are the camera cards to offer an import from, as
	// [camera.Offers] lists them.
	CameraCards []camera.Offer
	// DataDir overrides where the Backup Key lives on disk, for checking
	// whether a recorded Backup Key confirmation matches the active key.
	DataDir string
}

// ListResult is an account's current notifications.
type ListResult struct {
	// Notifications is never nil, so an account with none reads [].
	Notifications []Notification `json:"notifications"`
	// RefreshAt is when the list changes with nothing published: a calendar
	// reminder falls due or stops being due. Nil when calendar reminders are
	// off, or the account cannot have any.
	RefreshAt *time.Time `json:"refreshAt,omitempty"`
}

// List returns an account's current notifications.
//
// Backup and camera card types go to admins only, since only an admin can
// start a backup or import from a card. An admin gets TypeBackupDue while no
// backup drive holds a complete run and TypeBackupStale once the newest run is
// BackupStaleAfter old. The runs are the record (#4044): deleting or pruning
// the last one brings TypeBackupDue back. TypeCameraCard is one per card in
// CameraCards, gone once the card is imported or unplugged.
// TypeBackupCheckFailed is one per backup drive whose last check failed, gone
// once a later check passes.
//
// TypeOffsiteBackupFailed and TypeOffsiteBackupStale are what
// [backup.OffsiteAlertFor] reports about the off-site copy, at most one of
// them, gone once a copy succeeds.
//
// TypeOneAdmin goes to an admin while the Quark has exactly one active admin
// and another active account at least OneAdminAfter old, so a household of one
// never gets it. A second active admin clears it, and losing that admin brings
// it back.
//
// TypeFeedNewEntries goes to any signed-in account (unless globally muted or
// inside QuietHours), summarizing active feed notification batches into at
// most one immediate ('all') and one digest notification (#3717).
//
// TypePhotoComments goes to any signed-in account (unless muted or inside
// QuietHours): one per album it owns or is a member of that holds comments by
// other people it has not looked at, carrying the album and the count and
// never the text (#4182). Looking at a photo's comments clears them.
//
// TypeAccountActivity goes to any signed-in account while [audit.UnseenNotice]
// finds events done to it that it has not looked at, and
// TypeHouseholdActivity to an admin while it finds events between other
// accounts (#5448). Each is one notification carrying the count and the
// newest event's action and usernames, gone once the account marks the view
// seen. Quiet hours do not hold them back: they are about who can get into
// the account.
//
// TypeCalendarReminder is one per reminder due at Now, as
// [calendar.DueReminders] decides, for the events [calendar.Event.Reminds]
// reminds the account of (#4857), leaving out followed calendars it hid. Quiet hours do not hold it back: the person asked to
// be reminded at that time.
func List(ctx context.Context, params ListParams) (ListResult, error) {
	result := ListResult{Notifications: []Notification{}}
	if params.IsAdmin {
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
		if !last.IsZero() && !slices.Contains(params.Disabled, TypeBackupKeyUnconfirmed) {
			confirmed, err := backup.IsBackupKeyConfirmed(ctx, params.Queries, params.DataDir)
			if err != nil {
				return ListResult{}, fmt.Errorf("list notifications: %w", err)
			}
			if !confirmed {
				result.Notifications = append(result.Notifications, Notification{
					Type: TypeBackupKeyUnconfirmed,
					Link: BackupLink,
				})
			}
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
		offsite, err := backup.OffsiteAlertFor(ctx, params.Queries, params.Now)
		if err != nil {
			return ListResult{}, fmt.Errorf("list notifications: %w", err)
		}
		if offsite != nil {
			at := offsite.At
			offsiteNotification := Notification{Type: TypeOffsiteBackupStale, Link: BackupLink, LastBackupAt: &at}
			if offsite.State == backup.OffsiteFailed {
				offsiteNotification = Notification{
					Type: TypeOffsiteBackupFailed, Link: BackupLink, Failure: string(offsite.Failure), CheckedAt: &at,
				}
			}
			if !slices.Contains(params.Disabled, offsiteNotification.Type) {
				result.Notifications = append(result.Notifications, offsiteNotification)
			}
		}
		if !slices.Contains(params.Disabled, TypeOneAdmin) {
			needed, err := params.Queries.NeedsSecondAdmin(ctx, params.Now.Add(-OneAdminAfter))
			if err != nil {
				return ListResult{}, fmt.Errorf("list notifications: %w", err)
			}
			if needed.Bool {
				result.Notifications = append(result.Notifications, Notification{Type: TypeOneAdmin, Link: PeopleLink})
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
	}
	if params.UserID > 0 &&
		params.Queries != nil &&
		!slices.Contains(params.Disabled, TypeFeedNewEntries) &&
		!params.QuietHours.IsQuiet(params.Now) {
		feedNotifications, err := listFeedNotifications(ctx, params.Queries, params.UserID)
		if err != nil {
			return ListResult{}, fmt.Errorf("list notifications: %w", err)
		}
		result.Notifications = append(result.Notifications, feedNotifications...)
	}
	if params.UserID > 0 &&
		params.Queries != nil &&
		!slices.Contains(params.Disabled, TypePhotoComments) &&
		!params.QuietHours.IsQuiet(params.Now) {
		albums, err := params.Queries.ListUnseenPhotoCommentCounts(ctx, params.UserID)
		if err != nil {
			return ListResult{}, fmt.Errorf("list notifications: %w", err)
		}
		for _, album := range albums {
			result.Notifications = append(result.Notifications, Notification{
				Type:         TypePhotoComments,
				Link:         AlbumLink + strconv.FormatInt(album.AlbumID, 10),
				AlbumID:      album.AlbumID,
				AlbumName:    album.AlbumName,
				CommentCount: album.CommentCount,
			})
		}
	}
	if params.UserID > 0 && params.Queries != nil {
		type activityView struct {
			notification Type
			view         audit.View
			link         string
		}
		views := []activityView{{TypeAccountActivity, audit.ViewAccount, AccountActivityLink}}
		if params.IsAdmin {
			views = append(views, activityView{TypeHouseholdActivity, audit.ViewHousehold, PeopleLink})
		}
		for _, v := range views {
			if slices.Contains(params.Disabled, v.notification) {
				continue
			}
			unseen, err := audit.UnseenNotice(ctx, params.Queries, params.UserID, v.view, params.Now)
			if err != nil {
				return ListResult{}, fmt.Errorf("list notifications: %w", err)
			}
			if unseen.Count > 0 {
				result.Notifications = append(result.Notifications, Notification{
					Type:           v.notification,
					Link:           v.link,
					ActivityCount:  unseen.Count,
					ActivityAction: unseen.Action,
					ActivityActor:  unseen.Actor,
					ActivityTarget: unseen.Target,
				})
			}
		}
	}
	if params.UserID > 0 &&
		params.Queries != nil &&
		!slices.Contains(params.Disabled, TypeCalendarReminder) {
		due, err := calendar.DueReminders(ctx, calendar.DueRemindersParams{
			Queries: params.Queries, UserID: params.UserID,
			HiddenCalendars: params.HiddenCalendars, Everyone: params.RemindEveryone, Now: params.Now,
		})
		if err != nil {
			return ListResult{}, fmt.Errorf("list notifications: %w", err)
		}
		for _, r := range due.Reminders {
			result.Notifications = append(result.Notifications, calendarReminder(r))
		}
		result.RefreshAt = &due.ChangesAt
	}
	return result, nil
}

// calendarReminder is the notification for one due reminder.
func calendarReminder(r calendar.Reminder) Notification {
	start := r.Occurrence.Start
	date := start.Format(time.DateOnly)
	if r.Event.AllDay {
		year, month, day := start.Date()
		start = time.Date(year, month, day, 0, 0, 0, 0, time.UTC)
	} else {
		start = start.UTC()
	}
	return Notification{
		Type:       TypeCalendarReminder,
		Link:       CalendarLink + "?date=" + date,
		EventID:    r.Event.ID,
		EventTitle: r.Event.OccurrenceTitle(r.Occurrence.Start),
		StartsAt:   &start,
		AllDay:     r.Event.AllDay,
	}
}

func listFeedNotifications(ctx context.Context, queries db.Querier, userID int64) ([]Notification, error) {
	batches, err := queries.ListActiveFeedNotificationBatches(ctx, userID)
	if err != nil {
		return nil, err
	}
	if len(batches) == 0 {
		return nil, nil
	}
	var allBatches, digestBatches []db.FeedNotificationBatch
	for _, b := range batches {
		if b.Mode == "digest" {
			digestBatches = append(digestBatches, b)
		} else {
			allBatches = append(allBatches, b)
		}
	}
	var out []Notification
	if n, ok := summarizeFeedBatchGroup(allBatches, false); ok {
		out = append(out, n)
	}
	if n, ok := summarizeFeedBatchGroup(digestBatches, true); ok {
		out = append(out, n)
	}
	return out, nil
}

func summarizeFeedBatchGroup(batches []db.FeedNotificationBatch, digest bool) (Notification, bool) {
	if len(batches) == 0 {
		return Notification{}, false
	}
	var totalEntries int
	var multiFeedSum int
	distinctSingle := map[int64]bool{}
	var singleFeedID int64
	var singleFeedName string

	for _, b := range batches {
		totalEntries += int(b.EntryCount)
		if b.FeedCount == 1 && b.FeedID.Valid && b.FeedID.Int64 > 0 {
			distinctSingle[b.FeedID.Int64] = true
			if singleFeedID == 0 {
				singleFeedID = b.FeedID.Int64
			}
			if singleFeedName == "" && b.FeedName != "" {
				singleFeedName = b.FeedName
			}
		} else {
			multiFeedSum += int(b.FeedCount)
		}
	}

	if totalEntries <= 0 {
		return Notification{}, false
	}
	n := Notification{
		Type:       TypeFeedNewEntries,
		EntryCount: totalEntries,
		Digest:     digest,
	}
	if multiFeedSum == 0 && len(distinctSingle) == 1 && singleFeedID > 0 {
		n.FeedCount = 1
		n.FeedID = singleFeedID
		n.FeedName = singleFeedName
		n.Link = fmt.Sprintf("%s?feedId=%d", FeedsLink, singleFeedID)
	} else {
		n.FeedCount = max(1, multiFeedSum+len(distinctSingle))
		n.Link = FeedsLink
	}
	return n, true
}
