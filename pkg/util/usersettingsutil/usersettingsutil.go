// Package usersettingsutil stores the settings one account chooses for
// itself, as opposed to settingsutil's, which apply to the whole Quark. Each
// account has one row in the user_settings table holding the JSON of its
// Settings, so every instance on one database reads the same choice (#3083).
// An account with no row has chosen nothing, and the row goes with its
// account: the foreign key deletes it. A new account starts from a one-time
// Copy of the admin's who made or approved it (#1914). Import moves in the files they used to
// be, user-settings/<user id>.json in the Quark's data directory.
package usersettingsutil

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log/slog"
	"os"
	"slices"
	"strconv"
	"strings"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
)

// NotificationType names a kind of notification. It is what the API sends and
// what an account's settings list to turn one off.
type NotificationType string

const (
	// NotificationTypeBackupDue means no backup drive holds a complete snapshot run.
	NotificationTypeBackupDue NotificationType = "backup_due"
	// NotificationTypeBackupStale means the newest complete snapshot run on any
	// backup drive is at least BackupStaleAfter old.
	NotificationTypeBackupStale NotificationType = "backup_stale"
	// NotificationTypeCameraCard means a camera card with photos not yet
	// imported is plugged into the Quark (#4186).
	NotificationTypeCameraCard NotificationType = "camera_card"
	// NotificationTypeBackupCheckFailed means the Quark's last check of a
	// backup drive found its newest run damaged (#4447).
	NotificationTypeBackupCheckFailed NotificationType = "backup_check_failed"
	// NotificationTypeBackupKeyUnconfirmed means a backup drive holds a
	// complete run and no admin has confirmed writing down the Backup Key
	// (#6086).
	NotificationTypeBackupKeyUnconfirmed NotificationType = "backup_key_unconfirmed"
	// NotificationTypeFeedNewEntries means one or more opted-in feeds received
	// new entries during a sync run (#3717).
	NotificationTypeFeedNewEntries NotificationType = "feed_new_entries"
	// NotificationTypeCalendarReminder means a calendar event's reminder is
	// due (#4843).
	NotificationTypeCalendarReminder NotificationType = "calendar_reminder"
	// NotificationTypeOneAdmin means the account is the Quark's only active
	// admin while another active account has been there a week (#5223).
	NotificationTypeOneAdmin NotificationType = "one_admin"
	// NotificationTypeOffsiteBackupFailed means the copy to the off-site
	// bucket failed twice in a row, or once in a way that needs someone
	// (#4448).
	NotificationTypeOffsiteBackupFailed NotificationType = "offsite_backup_failed"
	// NotificationTypeOffsiteBackupStale means the newest whole off-site copy
	// is 14 days old, or 35 on a weekly schedule (#4448).
	NotificationTypeOffsiteBackupStale NotificationType = "offsite_backup_stale"
	// NotificationTypePhotoComments means other people commented on photos in
	// an album the account owns or is a member of (#4182).
	NotificationTypePhotoComments NotificationType = "photo_comments"
	// NotificationTypeAccountActivity means something was done to the
	// account that it has not looked at yet in its account activity: an
	// admin changed its role, turned it off or on, changed its sharing or
	// removed its link, or how it signs in changed (#5448).
	NotificationTypeAccountActivity NotificationType = "account_activity"
	// NotificationTypeHouseholdActivity means another admin changed who runs
	// the Quark or shut an account out, and this admin has not looked at the
	// activity log since (#5448).
	NotificationTypeHouseholdActivity NotificationType = "household_activity"
)

// NotificationTypes returns every notification type.
func NotificationTypes() []NotificationType {
	return []NotificationType{
		NotificationTypeBackupDue, NotificationTypeBackupStale, NotificationTypeCameraCard, NotificationTypeBackupCheckFailed, NotificationTypeBackupKeyUnconfirmed, NotificationTypeFeedNewEntries,
		NotificationTypeCalendarReminder, NotificationTypeOneAdmin,
		NotificationTypeOffsiteBackupFailed, NotificationTypeOffsiteBackupStale, NotificationTypePhotoComments,
		NotificationTypeAccountActivity, NotificationTypeHouseholdActivity,
	}
}

// Valid reports whether t is a type this Quark knows.
func (t NotificationType) Valid() bool {
	return slices.Contains(NotificationTypes(), t)
}

// MaxRequestBytes caps a settings request body. The settings are a handful of
// short strings, a list of notification types that cannot repeat, up to
// photoutil.MaxFolderRules photo folders of up to
// photoutil.MaxFolderRulePathBytes each, up to MaxLookBackDismissed
// look-back keys of a few bytes each, up to MaxTripOverrides trip
// overrides with a name of up to MaxTripNameBytes each, and up to
// MaxReaderStyles saved reading styles with a name of up to
// MaxReaderStyleNameBytes each, and up to MaxDrawerOrder short app names.
const MaxRequestBytes int64 = 256 << 10

// ErrInvalid reports settings that are not well-formed: a body that is not
// one JSON object, a field Settings does not have, or a value its field
// rejects.
var ErrInvalid = errors.New("invalid settings")

// Settings is what an account has chosen for itself.
type Settings struct {
	// ThemeColor overrides the Quark's theme color for this account. Empty means
	// follow the Quark. See settingsutil.ValidateThemeColor for what it may hold.
	ThemeColor string `json:"themeColor"`
	// DisabledNotifications is the notification types this account turned
	// off. Empty means every type is on.
	DisabledNotifications []NotificationType `json:"disabledNotifications,omitempty"`
	// NotificationQuietHours holds the daily window during which feed entry
	// notifications are suppressed (#3717). Nil means quiet hours are off.
	NotificationQuietHours *QuietHours `json:"notificationQuietHours,omitempty"`
	// ThemeMode is the brightness the app uses: "system", "light" or "dark".
	// Nil means this account never chose, and the app keeps its own.
	ThemeMode *string `json:"themeMode,omitempty"`
	// RefreshIntervalSeconds is how often the app refreshes the page on
	// screen, 0 (auto-refresh off) through MaxRefreshIntervalSeconds. Nil
	// means this account never chose.
	RefreshIntervalSeconds *int `json:"refreshIntervalSeconds,omitempty"`
	// DocumentAutoSave is whether the document editor saves as the account
	// types. Nil means this account never chose.
	DocumentAutoSave *bool `json:"documentAutoSave,omitempty"`
	// DocumentDarkPage is whether the document editor draws its page dark in
	// a dark theme. Nil means this account never chose.
	DocumentDarkPage *bool `json:"documentDarkPage,omitempty"`
	// PhotoDownloadFormat is what downloading a HEIC photo saves (#4188):
	// "original", the file as stored, or "compatible", a JPEG the other side
	// can open. Nil means this account never chose, and the app saves the
	// original.
	PhotoDownloadFormat *string `json:"photoDownloadFormat,omitempty"`
	// RemoveDownloadLocation is whether a photo this account downloads loses
	// its GPS tags (#4177). Nil means this account never chose, which is on:
	// see RemovesDownloadLocation.
	RemoveDownloadLocation *bool `json:"removeDownloadLocation,omitempty"`
	// RemoveDownloadCamera is whether a photo this account downloads also
	// loses its camera details: make, model, lens and serial numbers. Nil
	// means this account never chose, which is off.
	RemoveDownloadCamera *bool `json:"removeDownloadCamera,omitempty"`
	// PhotoFolders is the folders this account lets into Photos (#4172):
	// every folder except the ones listed, or only those. Nil lets every
	// folder in. A folder moved or renamed in Files keeps its rule
	// (photoutil.MoveFolderRules).
	PhotoFolders *FolderFilter `json:"photoFolders,omitempty"`
	// PhotoMapEnabled is whether Photos shows this account's photos on a map
	// (#4277). Nil means this account never chose, and it follows the
	// Quark's default. It is the account's own: Copy leaves it out, so a new
	// account does not start with its photo locations on because an admin's
	// are (#3572).
	PhotoMapEnabled *bool `json:"photoMapEnabled,omitempty"`
	// PhotoMapTiles is where the photo map draws its tiles from, one of
	// PhotoMapTileSources. Nil means this account never chose: the Quark's own.
	PhotoMapTiles *string `json:"photoMapTiles,omitempty"`
	// PhotoMapCustomTileURL is the {z}/{x}/{y} URL template of the account's
	// own tile server, used when PhotoMapTiles is PhotoMapTilesCustom. Nil
	// means this account never gave one.
	PhotoMapCustomTileURL *string `json:"photoMapCustomTileUrl,omitempty"`
	// LookBackEnabled is whether Photos shows this account's look-back: its
	// photos taken on this day and this week in earlier years (#3497). Nil
	// means this account never chose, which is on: see ShowsLookBack.
	LookBackEnabled *bool `json:"lookBackEnabled,omitempty"`
	// LookBackDismissed is the photos this account dismissed from its
	// look-back, each as LookBackKey writes it, oldest first and at most
	// MaxLookBackDismissed of them.
	LookBackDismissed []string `json:"lookBackDismissed,omitempty"`
	// TripHome is the point Photos measures trips from (#4187). Nil means
	// this account has not set one, and Photos finds no trips until it does.
	TripHome *TripHome `json:"tripHome,omitempty"`
	// TripOverrides is what this account changed about the trips Photos
	// found, keyed by trip id. Nil changes nothing.
	TripOverrides map[string]TripOverride `json:"tripOverrides,omitempty"`
	// Subtitles is the subtitle track and look this account's video player
	// uses (#4710). Nil means this account never chose: subtitles off.
	Subtitles *Subtitles `json:"subtitles,omitempty"`
	// HiddenCalendars is the followed calendars this account hid from its
	// calendar, by id (#4885). The events stay; the app leaves them out on
	// every device the account signs in on. Empty shows every calendar.
	HiddenCalendars []int64 `json:"hiddenCalendars,omitempty"`
	// HideHolidays hides the household's public holiday layer for this account
	// across all of its devices (#4887). Omitted when false (holidays show
	// whenever the household turned them on). Copy leaves it out so a new
	// account sees the household's holidays by default.
	HideHolidays bool `json:"hideHolidays,omitempty"`
	// NewEventReminders is the reminder a new calendar event starts with
	// (#4850). Nil means this account never chose: the app starts a timed
	// event an hour ahead and an all-day event with none.
	NewEventReminders *NewEventReminders `json:"newEventReminders,omitempty"`
	// CalendarColor is the color, 0 to CalendarColorCount-1, the calendar
	// draws this account's events in (#4838). Nil means this account never
	// chose, and it takes one from the order accounts were made. It is the
	// account's own: Copy leaves it out.
	CalendarColor *int `json:"calendarColor,omitempty"`
	// CalendarRemindEveryone has this account reminded of every calendar
	// event's reminder, not only of the events it is for (#4857). Off unless
	// the account turned it on, and the account's own: Copy leaves it out,
	// so nobody gets it from the account they were started from.
	CalendarRemindEveryone bool `json:"calendarRemindEveryone,omitempty"`
	// ReadingHistoryEnabled is whether Quark records this account's daily
	// reading time (#4917). Nil means this account never chose, which is on:
	// see KeepsReadingHistory. It is the account's own: Copy leaves it out,
	// so a new account always starts with reading history on.
	ReadingHistoryEnabled *bool `json:"readingHistoryEnabled,omitempty"`
	// ReaderStyles is the saved reading styles this account keeps for Books
	// (#4863), at most MaxReaderStyles of them. Saved styles travel with the
	// account across devices while each device keeps its own current settings.
	ReaderStyles []ReaderStyle `json:"readerStyles,omitempty"`
	// ReadingDailyGoalMinutes is this account's optional daily reading goal in
	// minutes (#4919), 1 through MaxReadingDailyGoalMinutes. Nil means no
	// daily goal is set. It is the account's own: Copy leaves it out, so a new
	// account starts with goals off.
	ReadingDailyGoalMinutes *int `json:"readingDailyGoalMinutes,omitempty"`
	// ReadingYearlyGoalBooks is this account's optional yearly reading goal in
	// books (#4919), 1 through MaxReadingYearlyGoalBooks. Nil means no yearly
	// goal is set. It is the account's own: Copy leaves it out, so a new
	// account starts with goals off.
	ReadingYearlyGoalBooks *int `json:"readingYearlyGoalBooks,omitempty"`
	// ChatDoNotDisturb stops chat alerts for every channel on all of this
	// account's phones (#2427). The app checks it: the Quark sends the same
	// chat events either way. It is the account's own: Copy leaves it out.
	ChatDoNotDisturb bool `json:"chatDoNotDisturb,omitempty"`
	// MutedChatChannels is the chat channels, by id, this account gets no
	// alerts from (#2427), at most MaxMutedChatChannels of them. Unread
	// counts are not affected. It is the account's own: Copy leaves it out.
	MutedChatChannels []int64 `json:"mutedChatChannels,omitempty"`
	// MentionsOnlyChatChannels is the chat channels, by id, this account gets
	// an alert from only when a message mentions it (#5629), at most
	// MaxMutedChatChannels of them. A channel in MutedChatChannels too is
	// muted. Mentions are inside the encrypted text, so only the account's own
	// devices can find one: the Quark holds the choice and sends no push for
	// these channels. It is the account's own: Copy leaves it out.
	MentionsOnlyChatChannels []int64 `json:"mentionsOnlyChatChannels,omitempty"`
	// ChatAlertsHideNames keeps every channel's and person's name out of this
	// account's chat alerts (#5846): they say only that there are chat updates.
	// It is the account's own: Copy leaves it out.
	ChatAlertsHideNames bool `json:"chatAlertsHideNames,omitempty"`
	// DrawerOrder is the order this account gave the apps in the drawer
	// (#5264), by drawer row name such as "photos" or "music". The app adds
	// one it leaves out at the end. Empty keeps the app's own order. Pinned
	// apps have their own order on the account.
	DrawerOrder []string `json:"drawerOrder,omitempty"`
}

// MaxReadingDailyGoalMinutes is the longest ReadingDailyGoalMinutes accepts:
// one full day.
const MaxReadingDailyGoalMinutes = 1440

// MaxReadingYearlyGoalBooks is the highest ReadingYearlyGoalBooks accepts.
const MaxReadingYearlyGoalBooks = 1000

// KeepsReadingHistory is ReadingHistoryEnabled with its default applied: on
// unless the account turned it off (#4917).
func (s Settings) KeepsReadingHistory() bool {
	return s.ReadingHistoryEnabled == nil || *s.ReadingHistoryEnabled
}

// CalendarColorCount is how many colors CalendarColor picks from: the
// calendar's event colors.
const CalendarColorCount = 6

// MaxLookBackDismissed caps LookBackDismissed, so the settings stay well
// inside MaxRequestBytes: past it the oldest dismissal makes way.
const MaxLookBackDismissed = 500

// ShowsLookBack is LookBackEnabled with its default applied: on unless the
// account turned it off.
func (s Settings) ShowsLookBack() bool {
	return s.LookBackEnabled == nil || *s.LookBackEnabled
}

// LookBackKey is how LookBackDismissed names one photo: a short hash of its
// device serial and canonical path, so five hundred of them cost a few
// kilobytes whatever the paths, and the settings never spell out a path. A
// photo moved or renamed is a new photo to the look-back.
func LookBackKey(serial, relPath string) string {
	sum := sha256.Sum256([]byte(serial + "\x00" + accessutil.Canonical(relPath)))
	return hex.EncodeToString(sum[:lookBackKeyBytes])
}

// The values PhotoMapTiles accepts.
const (
	// PhotoMapTilesQuark is the Quark's own offline tile pack.
	PhotoMapTilesQuark = "quark"
	// PhotoMapTilesOpenStreetMap is OpenStreetMap's public tile servers.
	PhotoMapTilesOpenStreetMap = "openStreetMap"
	// PhotoMapTilesCustom is the tile server PhotoMapCustomTileURL names.
	PhotoMapTilesCustom = "custom"
)

// PhotoMapTileSources is every value PhotoMapTiles accepts.
var PhotoMapTileSources = []string{PhotoMapTilesQuark, PhotoMapTilesOpenStreetMap, PhotoMapTilesCustom}

// MaxPhotoMapCustomTileURLBytes is the longest PhotoMapCustomTileURL accepts.
const MaxPhotoMapCustomTileURLBytes = 2048

// RemovesDownloadLocation is RemoveDownloadLocation with its default applied:
// on unless the account turned it off.
func (s Settings) RemovesDownloadLocation() bool {
	return s.RemoveDownloadLocation == nil || *s.RemoveDownloadLocation
}

// RemovesDownloadCamera is RemoveDownloadCamera with its default applied: off
// unless the account turned it on.
func (s Settings) RemovesDownloadCamera() bool {
	return s.RemoveDownloadCamera != nil && *s.RemoveDownloadCamera
}

// MaxRefreshIntervalSeconds is the longest RefreshIntervalSeconds accepts:
// an hour.
const MaxRefreshIntervalSeconds = 3600

// ThemeModes is every value ThemeMode accepts.
var ThemeModes = []string{"system", "light", "dark"}

// PhotoDownloadFormats is every value PhotoDownloadFormat accepts.
var PhotoDownloadFormats = []string{"original", "compatible"}

// Validate reports settings with a value its field rejects as ErrInvalid: a
// malformed theme color, a notification type that is unknown or listed
// twice, a theme mode not in ThemeModes, a photo download format not in
// PhotoDownloadFormats, a photo map tile source not in PhotoMapTileSources, a
// custom tile URL that is not an http or https {z}/{x}/{y} template of at
// most MaxPhotoMapCustomTileURLBytes, more than MaxLookBackDismissed
// look-back dismissals or one LookBackKey could not have written, a refresh
// interval outside 0 through MaxRefreshIntervalSeconds, photo folders
// photoutil.FolderFilter.Validate refuses, a trip home off the globe or with a
// radius outside 0 through MaxTripRadiusKm, or trip overrides
// validateTripOverrides refuses, subtitle choices Subtitles.validate
// refuses, hidden calendars validateHiddenCalendars refuses, new event
// reminders NewEventReminders.validate refuses, a calendar color outside
// 0 through CalendarColorCount-1, reading styles validateReaderStyles refuses,
// a daily reading goal outside 1 through MaxReadingDailyGoalMinutes, or a
// yearly reading goal outside 1 through MaxReadingYearlyGoalBooks, muted or
// mentions-only chat channels validateChatChannelIDs refuses, or a drawer
// order validateDrawerOrder refuses.
func (s Settings) Validate() error {
	if err := s.PhotoFolders.Validate(); err != nil {
		return fmt.Errorf("%w: %w", ErrInvalid, err)
	}
	if err := settingsutil.ValidateThemeColor(s.ThemeColor); err != nil {
		return fmt.Errorf("%w: %w", ErrInvalid, err)
	}
	if s.ThemeMode != nil && !slices.Contains(ThemeModes, *s.ThemeMode) {
		return fmt.Errorf("%w: unknown theme mode %q", ErrInvalid, *s.ThemeMode)
	}
	if s.PhotoMapTiles != nil && !slices.Contains(PhotoMapTileSources, *s.PhotoMapTiles) {
		return fmt.Errorf("%w: unknown photo map tile source %q", ErrInvalid, *s.PhotoMapTiles)
	}
	if err := validateTileURL(s.PhotoMapCustomTileURL); err != nil {
		return fmt.Errorf("%w: %w", ErrInvalid, err)
	}
	if err := s.TripHome.validate(); err != nil {
		return fmt.Errorf("%w: %w", ErrInvalid, err)
	}
	if err := validateTripOverrides(s.TripOverrides); err != nil {
		return fmt.Errorf("%w: %w", ErrInvalid, err)
	}
	if err := s.Subtitles.validate(); err != nil {
		return fmt.Errorf("%w: %w", ErrInvalid, err)
	}
	if err := validateHiddenCalendars(s.HiddenCalendars); err != nil {
		return fmt.Errorf("%w: %w", ErrInvalid, err)
	}
	if err := validateChatChannelIDs("muted", s.MutedChatChannels); err != nil {
		return fmt.Errorf("%w: %w", ErrInvalid, err)
	}
	if err := validateChatChannelIDs("mentions-only", s.MentionsOnlyChatChannels); err != nil {
		return fmt.Errorf("%w: %w", ErrInvalid, err)
	}
	if err := validateDrawerOrder(s.DrawerOrder); err != nil {
		return fmt.Errorf("%w: %w", ErrInvalid, err)
	}
	if err := s.NewEventReminders.validate(); err != nil {
		return fmt.Errorf("%w: %w", ErrInvalid, err)
	}
	if c := s.CalendarColor; c != nil && (*c < 0 || *c >= CalendarColorCount) {
		return fmt.Errorf("%w: calendar color %d is outside 0 through %d", ErrInvalid, *c, CalendarColorCount-1)
	}
	if err := s.NotificationQuietHours.validate(); err != nil {
		return fmt.Errorf("%w: %w", ErrInvalid, err)
	}
	if err := validateReaderStyles(s.ReaderStyles); err != nil {
		return fmt.Errorf("%w: %w", ErrInvalid, err)
	}
	if s.PhotoDownloadFormat != nil && !slices.Contains(PhotoDownloadFormats, *s.PhotoDownloadFormat) {
		return fmt.Errorf("%w: unknown photo download format %q", ErrInvalid, *s.PhotoDownloadFormat)
	}
	if len(s.LookBackDismissed) > MaxLookBackDismissed {
		return fmt.Errorf("%w: more than %d look-back dismissals", ErrInvalid, MaxLookBackDismissed)
	}
	for _, key := range s.LookBackDismissed {
		if !validLookBackKey(key) {
			return fmt.Errorf("%w: look-back dismissal %q is not a photo key", ErrInvalid, key)
		}
	}
	if n := s.RefreshIntervalSeconds; n != nil && (*n < 0 || *n > MaxRefreshIntervalSeconds) {
		return fmt.Errorf("%w: refresh interval %d is outside 0 through %d seconds", ErrInvalid, *n, MaxRefreshIntervalSeconds)
	}
	if m := s.ReadingDailyGoalMinutes; m != nil && (*m < 1 || *m > MaxReadingDailyGoalMinutes) {
		return fmt.Errorf("%w: daily reading goal %d is outside 1 through %d minutes", ErrInvalid, *m, MaxReadingDailyGoalMinutes)
	}
	if b := s.ReadingYearlyGoalBooks; b != nil && (*b < 1 || *b > MaxReadingYearlyGoalBooks) {
		return fmt.Errorf("%w: yearly reading goal %d is outside 1 through %d books", ErrInvalid, *b, MaxReadingYearlyGoalBooks)
	}
	for i, t := range s.DisabledNotifications {
		if !t.Valid() {
			return fmt.Errorf("%w: unknown notification type %q", ErrInvalid, t)
		}
		// A repeat changes nothing, and refusing it keeps what is stored
		// within MaxRequestBytes.
		if slices.Contains(s.DisabledNotifications[:i], t) {
			return fmt.Errorf("%w: notification type %q is listed twice", ErrInvalid, t)
		}
	}
	return nil
}

// LoadParams names the account whose settings to read.
type LoadParams struct {
	Queries db.Querier
	UserID  int64
}

// LoadResult is an account's stored settings, zero when it has none.
type LoadResult struct {
	Settings Settings
}

// SaveParams is an account's new settings, replacing the stored ones whole.
type SaveParams struct {
	Queries  db.Querier
	UserID   int64
	Settings Settings
}

// SaveResult is the settings as stored.
type SaveResult struct {
	Settings Settings
}

// CopyParams names the account whose settings a new account starts from.
type CopyParams struct {
	Queries    db.Querier
	FromUserID int64
	ToUserID   int64
}

// CopyResult reports whether Copy wrote anything.
type CopyResult struct {
	// Copied is false when the source has no settings, or when the target
	// already had its own. A target account that does not exist gets nothing
	// either way.
	Copied bool
}

// ImportParams locates the settings files of a Quark from before the
// settings moved into the database.
type ImportParams struct {
	Queries db.Querier
	// DataDir is the Quark's data directory (storageutil.GetDataDir).
	DataDir string
}

// ImportResult reports what Import found.
type ImportResult struct {
	// Files is how many settings files were read and offered to the database.
	// Zero when there was no directory.
	Files int
}

// Decode reads settings from a request body. Anything but a single JSON
// object holding only Settings' fields, each with a value it accepts, is
// ErrInvalid. Photo folder paths are cleaned first, so "/Camera/" names the
// same folder as "Camera". The caller bounds the reader (MaxRequestBytes).
func Decode(r io.Reader) (Settings, error) {
	dec := json.NewDecoder(r)
	dec.DisallowUnknownFields()
	var s Settings
	if err := dec.Decode(&s); err != nil {
		return Settings{}, fmt.Errorf("%w: %w", ErrInvalid, err)
	}
	if _, err := dec.Token(); err != io.EOF {
		return Settings{}, fmt.Errorf("%w: more than one JSON value", ErrInvalid)
	}
	s.PhotoFolders.Normalize()
	if err := s.Validate(); err != nil {
		return Settings{}, err
	}
	return s, nil
}

// Load returns an account's settings. An account with no row gets the zero
// Settings, which follows the Quark in everything.
func Load(ctx context.Context, params LoadParams) (LoadResult, error) {
	stored, err := params.Queries.GetUserSettings(ctx, params.UserID)
	if errors.Is(err, sql.ErrNoRows) {
		return LoadResult{}, nil
	}
	if err != nil {
		return LoadResult{}, fmt.Errorf("read user settings: %w", err)
	}
	// Lenient where Decode is strict: a row written by a newer build may
	// carry fields this one does not know.
	var s Settings
	if err := json.Unmarshal([]byte(stored), &s); err != nil {
		return LoadResult{}, fmt.Errorf("parse user settings: %w", err)
	}
	return LoadResult{Settings: s}, nil
}

// Save replaces an account's settings. Settings with a value its field
// rejects are ErrInvalid and nothing is written.
func Save(ctx context.Context, params SaveParams) (SaveResult, error) {
	if err := params.Settings.Validate(); err != nil {
		return SaveResult{}, err
	}
	data, err := json.Marshal(params.Settings)
	if err != nil {
		return SaveResult{}, fmt.Errorf("marshal user settings: %w", err)
	}
	if err := params.Queries.SetUserSettings(ctx, db.SetUserSettingsParams{UserID: params.UserID, Settings: string(data)}); err != nil {
		return SaveResult{}, fmt.Errorf("write user settings: %w", err)
	}
	return SaveResult{Settings: params.Settings}, nil
}

// Copy starts one account from another's settings, once (#1914): later
// changes to the source do not reach the copy. A source with no row copies
// nothing, so the target keeps following the Quark, and a target that already
// has settings keeps them. The row goes over as stored, fields a newer build
// wrote included, all but the calendar color, which is the source's own: the
// new account takes its own from the order accounts were made (#4838),
// CalendarRemindEveryone, which nobody gets unless they turn it on (#4857),
// ReadingHistoryEnabled, which is the account's own privacy choice (#4917),
// ReadingDailyGoalMinutes and ReadingYearlyGoalBooks, which start off for each
// new account (#4919), ChatDoNotDisturb, MutedChatChannels and
// MentionsOnlyChatChannels, so no account starts out silenced (#2427), and
// ChatAlertsHideNames, which is the account's own privacy choice (#5846).
func Copy(ctx context.Context, params CopyParams) (CopyResult, error) {
	stored, err := params.Queries.GetUserSettings(ctx, params.FromUserID)
	if errors.Is(err, sql.ErrNoRows) {
		return CopyResult{}, nil
	}
	if err != nil {
		return CopyResult{}, fmt.Errorf("read user settings: %w", err)
	}
	if _, err := params.Queries.GetUserSettings(ctx, params.ToUserID); err == nil {
		return CopyResult{}, nil
	} else if !errors.Is(err, sql.ErrNoRows) {
		return CopyResult{}, fmt.Errorf("read user settings: %w", err)
	}
	var fields map[string]json.RawMessage
	if err := json.Unmarshal([]byte(stored), &fields); err != nil {
		return CopyResult{}, fmt.Errorf("parse user settings: %w", err)
	}
	delete(fields, "calendarColor")
	delete(fields, "calendarRemindEveryone")
	delete(fields, "hideHolidays")
	delete(fields, "readingHistoryEnabled")
	delete(fields, "readingDailyGoalMinutes")
	delete(fields, "readingYearlyGoalBooks")
	delete(fields, "chatDoNotDisturb")
	delete(fields, "mutedChatChannels")
	delete(fields, "mentionsOnlyChatChannels")
	delete(fields, "chatAlertsHideNames")
	delete(fields, "photoMapEnabled")
	copied, err := json.Marshal(fields)
	if err != nil {
		return CopyResult{}, fmt.Errorf("marshal user settings: %w", err)
	}
	if err := params.Queries.AddUserSettings(ctx, db.AddUserSettingsParams{UserID: params.ToUserID, Settings: string(copied)}); err != nil {
		return CopyResult{}, fmt.Errorf("copy user settings: %w", err)
	}
	return CopyResult{Copied: true}, nil
}

// Import moves the settings files of an older Quark into the database and
// renames their directory user-settings.imported so the next start finds
// nothing to do. Settings already in the database are kept, and a file whose
// account no longer exists is dropped. A file that cannot be read or parsed
// is logged and skipped, so one damaged file does not keep the rest out. No
// directory is nothing to do.
func Import(ctx context.Context, params ImportParams) (ImportResult, error) {
	dir := legacyDir(params.DataDir)
	files, err := os.ReadDir(dir)
	if errors.Is(err, fs.ErrNotExist) {
		return ImportResult{}, nil
	}
	if err != nil {
		return ImportResult{}, fmt.Errorf("read user settings directory: %w", err)
	}
	result := ImportResult{}
	for _, file := range files {
		name, isSettings := strings.CutSuffix(file.Name(), ".json")
		userID, err := strconv.ParseInt(name, 10, 64)
		if !isSettings || err != nil {
			continue
		}
		settings, err := readLegacyFile(dir, file.Name())
		if err != nil {
			slog.Warn("user settings: skipping a file that cannot be imported", "file", file.Name(), "err", err)
			continue
		}
		if err := params.Queries.AddUserSettings(ctx, db.AddUserSettingsParams{UserID: userID, Settings: settings}); err != nil {
			return ImportResult{}, fmt.Errorf("import user settings: %w", err)
		}
		result.Files++
	}
	// Another instance may have renamed it first; its rows are the same ones.
	if err := os.Rename(dir, dir+".imported"); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return ImportResult{}, fmt.Errorf("retire user settings directory: %w", err)
	}
	return result, nil
}
