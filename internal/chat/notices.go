package chat

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"math"
	"net/http"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

// Local system notices (#3566, #5550) post short, server-originated household
// status lines into one configured named channel (`general` by default). They
// live outside chat_messages, never use a channel key, have no external HTTP
// or webhook ingress, and are always served with encrypted: false to accounts
// holding read_messages on the channel.

const (
	// SystemNoticesSettingKey is the settings table key holding household
	// system notice configuration (#3566, #5550).
	SystemNoticesSettingKey = "chat_system_notices"

	// NoticeCategoryBackup, NoticeCategoryUpdates, NoticeCategorySharing, and
	// NoticeCategoryCalendar are the supported local system notice categories.
	NoticeCategoryBackup   = "backup"
	NoticeCategoryUpdates  = "updates"
	NoticeCategorySharing  = "sharing"
	NoticeCategoryCalendar = "calendar"

	// NoticeCooldown suppresses duplicate notices sharing a non-empty dedupe
	// key in the same channel and category within 15 minutes.
	NoticeCooldown = 15 * time.Minute

	// NoticeFloodWindow and MaxNoticesPerHour cap how many system notices one
	// channel can receive in an hour so a flapping job cannot flood chat.
	NoticeFloodWindow = time.Hour
	MaxNoticesPerHour = 20

	// DefaultNoticesPage and MaxNoticesPage bound one GET /chat/channels/{id}/notices page.
	DefaultNoticesPage = 50
	MaxNoticesPage     = 100

	// DefaultSystemNoticeRetentionDays is the maximum age of stored system
	// notices swept by PurgeExpiredMessages when a channel has no shorter
	// auto-delete period of its own.
	DefaultSystemNoticeRetentionDays = 90

	// MaxNoticeSummaryRunes bounds a single notice summary's length.
	MaxNoticeSummaryRunes = 512

	// MaxNoticeSettingsRequestBytes bounds a PUT /chat/notices/settings JSON body.
	MaxNoticeSettingsRequestBytes = 8 << 10
)

var (
	// ErrNoticeSettingsAdminOnly reports a non-admin attempting to update
	// household system notice settings.
	ErrNoticeSettingsAdminOnly error = serverutil.NewHttpError(
		http.StatusForbidden,
		"only an admin can change system notice settings",
	)
	// ErrInvalidNoticeChannel reports targeting a nonexistent, direct-message,
	// or anonymous channel for system notices.
	ErrInvalidNoticeChannel error = serverutil.NewHttpError(
		http.StatusBadRequest,
		"system notices can only post to an existing named, non-anonymous channel",
	)
	// ErrInvalidNoticeSettings reports a malformed system notice settings body.
	ErrInvalidNoticeSettings error = serverutil.NewHttpError(
		http.StatusBadRequest,
		"invalid system notice settings",
	)
	// ErrInvalidNoticeCategory reports an unknown system notice category.
	ErrInvalidNoticeCategory error = serverutil.NewHttpError(
		http.StatusBadRequest,
		"system notice category must be backup, updates, sharing, or calendar",
	)
	// ErrInvalidNoticeSummary reports an empty or oversized system notice summary.
	ErrInvalidNoticeSummary error = serverutil.NewHttpError(
		http.StatusBadRequest,
		"system notice summary must have 1 to 512 characters",
	)
	// ErrDirectMessageNotices reports listing system notices on a direct message.
	ErrDirectMessageNotices error = serverutil.NewHttpError(
		http.StatusBadRequest,
		"direct messages don't carry system notices",
	)
)

// SystemNoticeCategories controls which local Quark events post notices into chat.
type SystemNoticeCategories struct {
	Backup   bool `json:"backup"`
	Updates  bool `json:"updates"`
	Sharing  bool `json:"sharing"`
	Calendar bool `json:"calendar"`
}

// DefaultSystemNoticeCategories returns the default category toggles (all enabled).
func DefaultSystemNoticeCategories() SystemNoticeCategories {
	return SystemNoticeCategories{
		Backup:   true,
		Updates:  true,
		Sharing:  true,
		Calendar: true,
	}
}

func (c SystemNoticeCategories) enabled(category string) bool {
	switch category {
	case NoticeCategoryBackup:
		return c.Backup
	case NoticeCategoryUpdates:
		return c.Updates
	case NoticeCategorySharing:
		return c.Sharing
	case NoticeCategoryCalendar:
		return c.Calendar
	default:
		return false
	}
}

func validNoticeCategory(category string) bool {
	switch category {
	case NoticeCategoryBackup, NoticeCategoryUpdates, NoticeCategorySharing, NoticeCategoryCalendar:
		return true
	default:
		return false
	}
}

// SystemNoticeSettings is the household system notice configuration returned by
// GET and PUT /chat/notices/settings (#5550).
type SystemNoticeSettings struct {
	Enabled     bool                   `json:"enabled"`
	ChannelID   int64                  `json:"channelId"`
	ChannelName string                 `json:"channelName"`
	Categories  SystemNoticeCategories `json:"categories"`
	CanManage   bool                   `json:"canManage"`
}

// SystemNotice is one local system notice stored outside chat_messages (#5550).
// Encrypted is always false so clients render it distinctly from E2EE messages.
type SystemNotice struct {
	ID        int64     `json:"id"`
	ChannelID int64     `json:"channelId"`
	Category  string    `json:"category" enum:"backup,updates,sharing,calendar"`
	Summary   string    `json:"summary"`
	Encrypted bool      `json:"encrypted"`
	CreatedAt time.Time `json:"createdAt"`
}

// ListSystemNoticesParams pages a channel's system notices.
type ListSystemNoticesParams struct {
	Ctx       context.Context
	Database  *db.DatabaseSqlc
	Principal accessutil.Principal
	ChannelID int64
	Before    int64
	Limit     int64
}

// ListSystemNoticesResult is a page of system notices for one channel, newest
// first, explicitly marked encrypted: false.
type ListSystemNoticesResult struct {
	Notices    []SystemNotice `json:"notices"`
	NextBefore int64          `json:"nextBefore,omitempty"`
	Encrypted  bool           `json:"encrypted"`
}

type storedNoticeSettings struct {
	Enabled    bool                    `json:"enabled"`
	ChannelID  int64                   `json:"channelId"`
	Categories *SystemNoticeCategories `json:"categories,omitempty"`
}

type resolvedNoticeSettings struct {
	enabled    bool
	channel    db.ChatChannel
	categories SystemNoticeCategories
}

func loadNoticeSettings(ctx context.Context, queries db.Querier) (resolvedNoticeSettings, error) {
	categories := DefaultSystemNoticeCategories()
	var stored storedNoticeSettings
	raw, err := queries.GetSetting(ctx, SystemNoticesSettingKey)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return resolvedNoticeSettings{}, err
	}
	if err == nil && strings.TrimSpace(raw) != "" {
		if unmarshalErr := json.Unmarshal([]byte(raw), &stored); unmarshalErr == nil && stored.Categories != nil {
			categories = *stored.Categories
		}
	}

	var target db.ChatChannel
	if stored.ChannelID > 0 {
		ch, chErr := queries.GetChatChannel(ctx, stored.ChannelID)
		if chErr == nil && ch.Kind == KindChannel && ch.Anonymous == 0 {
			target = ch
		} else if chErr != nil && !errors.Is(chErr, sql.ErrNoRows) {
			return resolvedNoticeSettings{}, chErr
		}
	}
	if target.ID == 0 {
		target, err = queries.GetDefaultChatChannel(ctx)
		if err != nil {
			return resolvedNoticeSettings{}, err
		}
	}
	return resolvedNoticeSettings{
		enabled:    stored.Enabled,
		channel:    target,
		categories: categories,
	}, nil
}

func noticeSettingsForPrincipal(
	ctx context.Context,
	queries db.Querier,
	principal accessutil.Principal,
	resolved resolvedNoticeSettings,
) (SystemNoticeSettings, error) {
	channelName := resolved.channel.Name
	if !principal.IsAdmin {
		perms, err := resolvePerms(ctx, queries, resolved.channel.ID, principal.UserID)
		if err != nil {
			return SystemNoticeSettings{}, err
		}
		if perms == 0 {
			channelName = ""
		}
	}
	return SystemNoticeSettings{
		Enabled:     resolved.enabled,
		ChannelID:   resolved.channel.ID,
		ChannelName: channelName,
		Categories:  resolved.categories,
		CanManage:   principal.IsAdmin,
	}, nil
}

// GetSystemNoticeSettings returns the household's local system notice settings
// (#5550). Defaults to disabled, targeting general, with all four categories on.
func GetSystemNoticeSettings(
	ctx context.Context,
	database *db.DatabaseSqlc,
	principal accessutil.Principal,
) (SystemNoticeSettings, error) {
	if database == nil {
		return SystemNoticeSettings{}, accessutil.ErrNoDatabase
	}
	if principal.UserID == 0 && !principal.IsAdmin {
		return SystemNoticeSettings{}, accessutil.ErrPrincipalNotFound
	}
	resolved, err := loadNoticeSettings(ctx, database.Queries)
	if err != nil {
		return SystemNoticeSettings{}, err
	}
	return noticeSettingsForPrincipal(ctx, database.Queries, principal, resolved)
}

// UpdateSystemNoticeSettingsParams updates household system notice settings.
type UpdateSystemNoticeSettingsParams struct {
	Ctx        context.Context
	Database   *db.DatabaseSqlc
	Principal  accessutil.Principal
	Enabled    bool
	ChannelID  int64
	Categories *SystemNoticeCategories
}

// UpdateSystemNoticeSettings saves household system notice settings (#5550).
// Admin only (403 otherwise); ChannelID must name an existing named, non-DM,
// non-anonymous channel (400 otherwise).
func UpdateSystemNoticeSettings(params UpdateSystemNoticeSettingsParams) (SystemNoticeSettings, error) {
	if params.Database == nil {
		return SystemNoticeSettings{}, accessutil.ErrNoDatabase
	}
	if params.Principal.UserID == 0 && !params.Principal.IsAdmin {
		return SystemNoticeSettings{}, accessutil.ErrPrincipalNotFound
	}
	if !params.Principal.IsAdmin {
		return SystemNoticeSettings{}, ErrNoticeSettingsAdminOnly
	}
	if params.ChannelID <= 0 {
		return SystemNoticeSettings{}, ErrInvalidNoticeChannel
	}
	queries := params.Database.Queries
	target, err := queries.GetChatChannel(params.Ctx, params.ChannelID)
	if errors.Is(err, sql.ErrNoRows) {
		return SystemNoticeSettings{}, ErrInvalidNoticeChannel
	}
	if err != nil {
		return SystemNoticeSettings{}, err
	}
	if target.Kind != KindChannel || target.Anonymous != 0 {
		return SystemNoticeSettings{}, ErrInvalidNoticeChannel
	}

	categories := DefaultSystemNoticeCategories()
	if params.Categories != nil {
		categories = *params.Categories
	} else if current, loadErr := loadNoticeSettings(params.Ctx, queries); loadErr == nil {
		categories = current.categories
	}

	encoded, err := json.Marshal(storedNoticeSettings{
		Enabled:    params.Enabled,
		ChannelID:  target.ID,
		Categories: &categories,
	})
	if err != nil {
		return SystemNoticeSettings{}, err
	}
	if err := queries.SetSetting(params.Ctx, db.SetSettingParams{
		Key:   SystemNoticesSettingKey,
		Value: string(encoded),
	}); err != nil {
		return SystemNoticeSettings{}, err
	}
	return SystemNoticeSettings{
		Enabled:     params.Enabled,
		ChannelID:   target.ID,
		ChannelName: target.Name,
		Categories:  categories,
		CanManage:   true,
	}, nil
}

// ListSystemNotices pages a channel's local system notices, newest first, up to
// MaxNoticesPage (#5550). Requires read_messages on the channel (404 otherwise,
// non-member admins and delegated managers included) and rejects direct
// messages with 400.
func ListSystemNotices(params ListSystemNoticesParams) (ListSystemNoticesResult, error) {
	if params.Database == nil {
		return ListSystemNoticesResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	if _, err := memberPerms(params.Ctx, queries, params.Principal, params.ChannelID); err != nil {
		return ListSystemNoticesResult{}, err
	}
	channel, err := queries.GetChatChannel(params.Ctx, params.ChannelID)
	if errors.Is(err, sql.ErrNoRows) {
		return ListSystemNoticesResult{}, ErrChannelNotFound
	}
	if err != nil {
		return ListSystemNoticesResult{}, err
	}
	if channel.Kind == KindDirect {
		return ListSystemNoticesResult{}, ErrDirectMessageNotices
	}

	limit := params.Limit
	if limit <= 0 {
		limit = DefaultNoticesPage
	} else if limit > MaxNoticesPage {
		limit = MaxNoticesPage
	}
	before := params.Before
	if before <= 0 {
		before = math.MaxInt64
	}

	rows, err := queries.ListChatSystemNoticesBefore(params.Ctx, db.ListChatSystemNoticesBeforeParams{
		ChannelID: params.ChannelID,
		Before:    before,
		Limit:     limit + 1,
	})
	if err != nil {
		return ListSystemNoticesResult{}, err
	}
	var nextBefore int64
	if int64(len(rows)) > limit {
		rows = rows[:len(rows)-1]
		nextBefore = rows[len(rows)-1].ID
	}
	notices := make([]SystemNotice, 0, len(rows))
	for _, row := range rows {
		notices = append(notices, systemNoticeFromRow(row))
	}
	return ListSystemNoticesResult{
		Notices:    notices,
		NextBefore: nextBefore,
		Encrypted:  false,
	}, nil
}

// PostSystemNoticeParams posts one local system notice when enabled and within
// cooldown and hourly rate limits.
type PostSystemNoticeParams struct {
	Ctx       context.Context
	Database  *db.DatabaseSqlc
	EventBus  *eventbus.Bus
	Category  string
	DedupeKey string
	Summary   string
	Now       func() time.Time
}

// PostSystemNotice records a local system notice in the configured household
// notice channel and publishes chat_system_notice to that channel's readers
// (#3566, #5550). It returns (nil, nil) without writing or publishing when
// notices or the category are turned off, or when suppressed by the 15-minute
// per-(channel, category, dedupeKey) cooldown or 20-notices-per-hour channel cap.
func PostSystemNotice(
	ctx context.Context,
	database *db.DatabaseSqlc,
	bus *eventbus.Bus,
	category, dedupeKey, summary string,
) (*SystemNotice, error) {
	return PostSystemNoticeAt(PostSystemNoticeParams{
		Ctx:       ctx,
		Database:  database,
		EventBus:  bus,
		Category:  category,
		DedupeKey: dedupeKey,
		Summary:   summary,
	})
}

// PostSystemNoticeAt is PostSystemNotice with an injectable clock for tests.
func PostSystemNoticeAt(params PostSystemNoticeParams) (*SystemNotice, error) {
	if params.Database == nil {
		return nil, accessutil.ErrNoDatabase
	}
	if !validNoticeCategory(params.Category) {
		return nil, ErrInvalidNoticeCategory
	}
	summary, err := cleanNoticeSummary(params.Summary)
	if err != nil {
		return nil, err
	}
	dedupeKey := strings.TrimSpace(params.DedupeKey)

	resolved, err := loadNoticeSettings(params.Ctx, params.Database.Queries)
	if err != nil {
		return nil, err
	}
	if !resolved.enabled || !resolved.categories.enabled(params.Category) {
		return nil, nil
	}
	if resolved.channel.Kind != KindChannel || resolved.channel.Anonymous != 0 {
		return nil, nil
	}

	nowFn := time.Now
	if params.Now != nil {
		nowFn = params.Now
	}
	now := nowFn().UTC()

	var inserted *db.ChatSystemNotice
	err = db.InTx(params.Ctx, params.Database.Db, func(tx db.Querier) error {
		if err := tx.LockChatChannel(params.Ctx, resolved.channel.ID); err != nil {
			return err
		}
		if dedupeKey != "" {
			recent, err := tx.ExistsRecentChatSystemNotice(params.Ctx, db.ExistsRecentChatSystemNoticeParams{
				ChannelID: resolved.channel.ID,
				Category:  params.Category,
				DedupeKey: dedupeKey,
				Since:     now.Add(-NoticeCooldown),
			})
			if err != nil {
				return err
			}
			if recent {
				return nil
			}
		}
		hourlyCount, err := tx.CountRecentChatSystemNotices(params.Ctx, db.CountRecentChatSystemNoticesParams{
			ChannelID: resolved.channel.ID,
			Since:     now.Add(-NoticeFloodWindow),
		})
		if err != nil {
			return err
		}
		if hourlyCount >= MaxNoticesPerHour {
			return nil
		}
		row, err := tx.CreateChatSystemNotice(params.Ctx, db.CreateChatSystemNoticeParams{
			ChannelID: resolved.channel.ID,
			Category:  params.Category,
			DedupeKey: dedupeKey,
			Summary:   summary,
			CreatedAt: now,
		})
		if err != nil {
			return err
		}
		inserted = &row
		return nil
	})
	if err != nil || inserted == nil {
		return nil, err
	}

	notice := systemNoticeFromRow(*inserted)
	if err := publishSystemNotice(params.Ctx, params.Database.Queries, params.EventBus, notice); err != nil {
		return nil, err
	}
	return &notice, nil
}

func cleanNoticeSummary(raw string) (string, error) {
	cleaned := strings.Map(func(r rune) rune {
		if unicode.IsControl(r) {
			return ' '
		}
		return r
	}, raw)
	cleaned = strings.Join(strings.Fields(cleaned), " ")
	if cleaned == "" || utf8.RuneCountInString(cleaned) > MaxNoticeSummaryRunes {
		return "", ErrInvalidNoticeSummary
	}
	return cleaned, nil
}

func systemNoticeFromRow(row db.ChatSystemNotice) SystemNotice {
	return SystemNotice{
		ID:        row.ID,
		ChannelID: row.ChannelID,
		Category:  row.Category,
		Summary:   row.Summary,
		Encrypted: false,
		CreatedAt: row.CreatedAt,
	}
}

func publishSystemNotice(
	ctx context.Context,
	queries db.Querier,
	bus *eventbus.Bus,
	notice SystemNotice,
) error {
	if bus == nil {
		return nil
	}
	audience, err := readers(ctx, queries, notice.ChannelID)
	if err != nil {
		return err
	}
	bus.Publish(eventbus.Event{
		Kind: eventbus.EventChatSystemNotice,
		Data: eventbus.ChatSystemNoticeChanged{
			ChannelID: notice.ChannelID,
			NoticeID:  notice.ID,
			Notice:    notice,
			Audience:  audience,
		},
	})
	return nil
}

// WatchSystemNoticesParams runs the local Quark event-to-chat-notice subscriber.
type WatchSystemNoticesParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	EventBus *eventbus.Bus
	Now      func() time.Time
}

// WatchSystemNotices subscribes to local eventbus events and posts human-readable
// household notices when system notices and the matching category are enabled
// (#3566, #5550). It shuts down cleanly when Ctx is canceled or the subscription
// closes.
func WatchSystemNotices(params WatchSystemNoticesParams) {
	if params.EventBus == nil || params.Database == nil {
		return
	}
	ctx := params.Ctx
	if ctx == nil {
		ctx = context.Background()
	}
	events, unsubscribe := params.EventBus.Subscribe("chat-system-notices")
	defer unsubscribe()
	runSystemNoticeLoop(ctx, params, events)
}

// StartSystemNoticeWatcher subscribes to EventBus synchronously before spawning
// its worker goroutine and returns a stop function that unsubscribes and waits
// for the worker to exit.
func StartSystemNoticeWatcher(params WatchSystemNoticesParams) func() {
	if params.EventBus == nil || params.Database == nil {
		return func() {}
	}
	parentCtx := params.Ctx
	if parentCtx == nil {
		parentCtx = context.Background()
	}
	ctx, cancel := context.WithCancel(parentCtx)
	events, unsubscribe := params.EventBus.Subscribe("chat-system-notices")
	done := make(chan struct{})
	go func() {
		defer close(done)
		defer unsubscribe()
		runSystemNoticeLoop(ctx, params, events)
	}()
	return func() {
		cancel()
		unsubscribe()
		<-done
	}
}

func runSystemNoticeLoop(ctx context.Context, params WatchSystemNoticesParams, events <-chan eventbus.Event) {
	for {
		select {
		case <-ctx.Done():
			return
		case evt, ok := <-events:
			if !ok {
				return
			}
			category, dedupeKey, summary, ok := noticeFromLocalEvent(evt)
			if !ok {
				continue
			}
			if _, err := PostSystemNoticeAt(PostSystemNoticeParams{
				Ctx:       ctx,
				Database:  params.Database,
				EventBus:  params.EventBus,
				Category:  category,
				DedupeKey: dedupeKey,
				Summary:   summary,
				Now:       params.Now,
			}); err != nil && ctx.Err() == nil {
				log.Printf("[chat] post system notice (%s): %v", category, err)
			}
		}
	}
}

// noticeFromLocalEvent maps local-only Quark eventbus events into a notice
// category, deduplication key, and privacy-safe plain summary. It never embeds
// private file paths, share tokens, passwords, or private calendar titles.
func noticeFromLocalEvent(evt eventbus.Event) (category, dedupeKey, summary string, ok bool) {
	switch evt.Kind {
	case eventbus.EventBackupCompleted:
		dedupe := "backup_completed"
		if evt.DeviceSerial != "" {
			dedupe += ":" + evt.DeviceSerial
		}
		summary = "Snapshot backup completed."
		if d, hasData := evt.Data.(eventbus.BackupProgressData); hasData && d.FilesCopied > 0 {
			if d.FilesCopied == 1 {
				summary = "Snapshot backup completed (1 file copied)."
			} else {
				summary = fmt.Sprintf("Snapshot backup completed (%d files copied).", d.FilesCopied)
			}
		}
		return NoticeCategoryBackup, dedupe, summary, true

	case eventbus.EventBackupFailed:
		dedupe := "backup_failed"
		if evt.DeviceSerial != "" {
			dedupe += ":" + evt.DeviceSerial
		}
		return NoticeCategoryBackup, dedupe, "Snapshot backup failed. Check Storage > Backups for details.", true

	case eventbus.EventBackupChecked:
		d, hasData := evt.Data.(eventbus.BackupChecked)
		if !hasData || d.Passed {
			return "", "", "", false
		}
		dedupe := "backup_check_failed"
		if d.DeviceSerial != "" {
			dedupe += ":" + d.DeviceSerial
		}
		return NoticeCategoryBackup, dedupe, "Backup verification reported an issue on a backup drive.", true

	case eventbus.EventAutoUpdateStatusChanged:
		d, hasData := evt.Data.(eventbus.AutoUpdateStatusChanged)
		if !hasData {
			return "", "", "", false
		}
		switch d.State {
		case "staged", "completed":
			if v := strings.TrimSpace(d.Version); v != "" {
				return NoticeCategoryUpdates, "update_staged:" + v, fmt.Sprintf("System update %s is staged and ready to apply.", v), true
			}
			return NoticeCategoryUpdates, "update_staged", "A system update is staged and ready to apply.", true
		case "rolled_back":
			return NoticeCategoryUpdates, "update_rolled_back", "A system update rolled back after failing its health check.", true
		case "failed":
			return NoticeCategoryUpdates, "update_failed", "A system update check failed.", true
		default:
			return "", "", "", false
		}

	case eventbus.EventShareLinksChanged:
		dedupe := "share_links_changed"
		if d, hasData := evt.Data.(eventbus.ShareLinksChanged); hasData && d.LinkID > 0 {
			dedupe = fmt.Sprintf("share_link:%d", d.LinkID)
		}
		return NoticeCategorySharing, dedupe, "A public share link was updated.", true

	case eventbus.EventCalendarChanged:
		// Private calendar mutations carry int64(0) (#4840) and never emit a
		// household chat notice.
		if id, isInt := evt.Data.(int64); isInt && id <= 0 {
			return "", "", "", false
		}
		if id, isFloat := evt.Data.(float64); isFloat && id <= 0 {
			return "", "", "", false
		}
		return NoticeCategoryCalendar, "calendar_changed", "The household calendar was updated.", true

	default:
		return "", "", "", false
	}
}
