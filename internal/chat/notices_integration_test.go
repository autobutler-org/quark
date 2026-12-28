package chat_test

import (
	"context"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

func (h harness) drainSystemNoticeEvents() []eventbus.ChatSystemNoticeChanged {
	var heard []eventbus.ChatSystemNoticeChanged
	for _, evt := range h.drain() {
		if data, ok := evt.Data.(eventbus.ChatSystemNoticeChanged); ok && evt.Kind == eventbus.EventChatSystemNotice {
			heard = append(heard, data)
		}
	}
	return heard
}

// TestSystemNotices_SettingsDefaultsAdminGateAndChannelValidation checks
// default household settings (disabled, general, all categories on), admin-only
// PUT enforcement, fallback to general when a target channel is deleted, and
// rejection of direct-message, anonymous, and nonexistent target channels (#5550).
func TestSystemNotices_SettingsDefaultsAdminGateAndChannelValidation(t *testing.T) {
	t.Parallel()
	h := newHarness(t)

	var channels chat.ListChannelsResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/channels", "bob", "", &channels)
	generalID := channels.Channels[0].ID

	// Default settings for non-admin and admin callers.
	var bobSettings, adminSettings chat.SystemNoticeSettings
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/notices/settings", "bob", "", &bobSettings)
	if bobSettings.Enabled || bobSettings.ChannelID != generalID || bobSettings.ChannelName != "general" ||
		bobSettings.CanManage || bobSettings.Categories != chat.DefaultSystemNoticeCategories() {
		t.Fatalf("bob default settings = %+v, want disabled general all-true canManage=false", bobSettings)
	}
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/notices/settings", "admin", "", &adminSettings)
	if !adminSettings.CanManage || adminSettings.ChannelID != generalID {
		t.Fatalf("admin default settings = %+v, want canManage=true general", adminSettings)
	}

	// Non-admin PUT is refused with 403.
	h.expect(t, http.StatusForbidden, http.MethodPut, "/chat/notices/settings", "bob",
		`{"enabled":true,"channelId":`+strconv.FormatInt(generalID, 10)+`}`, nil)

	// Anonymous channel, DM channel, and nonexistent channel IDs are refused with 400.
	var anon chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "admin", `{"name":"anon-room","anonymous":true}`, &anon)
	h.expect(t, http.StatusBadRequest, http.MethodPut, "/chat/notices/settings", "admin",
		`{"enabled":true,"channelId":`+strconv.FormatInt(anon.ID, 10)+`}`, nil)

	var dm chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/dms", "bob",
		`{"userIds":[`+strconv.FormatInt(h.users["carol"], 10)+`]}`, &dm)
	h.expect(t, http.StatusBadRequest, http.MethodPut, "/chat/notices/settings", "admin",
		`{"enabled":true,"channelId":`+strconv.FormatInt(dm.ID, 10)+`}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPut, "/chat/notices/settings", "admin",
		`{"enabled":true,"channelId":999999}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPut, "/chat/notices/settings", "admin",
		`{"enabled":true,"channelId":0}`, nil)

	// Admin configures a private named channel; non-member non-admin does not learn its name.
	var ops chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "admin", `{"name":"household-ops"}`, &ops)
	var updated chat.SystemNoticeSettings
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/notices/settings", "admin",
		`{"enabled":true,"channelId":`+strconv.FormatInt(ops.ID, 10)+`,"categories":{"backup":true,"updates":false,"sharing":true,"calendar":false}}`,
		&updated)
	if !updated.Enabled || updated.ChannelID != ops.ID || updated.ChannelName != "household-ops" ||
		!updated.Categories.Backup || updated.Categories.Updates || !updated.Categories.Sharing || updated.Categories.Calendar {
		t.Fatalf("updated settings = %+v", updated)
	}

	var carolView chat.SystemNoticeSettings
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/notices/settings", "carol", "", &carolView)
	if carolView.ChannelID != ops.ID || carolView.ChannelName != "" || carolView.CanManage {
		t.Errorf("non-member carol settings = %+v, want blank channelName", carolView)
	}

	// Deleting the configured channel falls back cleanly to general.
	h.expect(t, http.StatusNoContent, http.MethodDelete, "/chat/channels/"+strconv.FormatInt(ops.ID, 10), "admin", "", nil)
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/notices/settings", "admin", "", &adminSettings)
	if adminSettings.ChannelID != generalID || adminSettings.ChannelName != "general" || !adminSettings.Enabled {
		t.Fatalf("settings after target channel deletion = %+v, want fallback to general", adminSettings)
	}
}

// TestSystemNotices_PostingReaderGatingPaginationAndNoInboundRoute verifies
// posting notices outside chat_messages, encrypted:false markers, private-channel
// reader gating (including non-member admins and delegated managers), DM
// refusals, pagination, SSE audience scoping, and absence of any inbound POST
// notice endpoint (#3566, #5550).
func TestSystemNotices_PostingReaderGatingPaginationAndNoInboundRoute(t *testing.T) {
	t.Parallel()
	h := newHarness(t)

	// No external HTTP POST route exists on /chat/channels/{id}/notices.
	code, _ := h.do(t, http.MethodPost, "/chat/channels/1/notices", "admin", `{"summary":"injected"}`)
	if code == http.StatusOK || code == http.StatusCreated {
		t.Fatalf("POST /chat/channels/1/notices unexpectedly succeeded with %d", code)
	}

	// Create a private channel owned by bob, add carol as Viewer (read_messages),
	// add dave as delegated manager (manage_channel without read_messages), and
	// leave admin outside the channel.
	var ops chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"ops"}`, &ops)
	opsPath := "/chat/channels/" + strconv.FormatInt(ops.ID, 10)
	h.expect(t, http.StatusOK, http.MethodPut, opsPath+"/members", "bob", userBody(h.users["carol"], viewer...), nil)
	h.expect(t, http.StatusOK, http.MethodPut, opsPath+"/members", "bob", userBody(h.users["dave"], "manage_channel"), nil)

	// While disabled, PostSystemNotice is a no-op.
	n, err := chat.PostSystemNotice(context.Background(), h.database, h.bus, chat.NoticeCategoryBackup, "k1", "Snapshot backup completed.")
	if err != nil || n != nil {
		t.Fatalf("PostSystemNotice while disabled = %+v, %v; want nil, nil", n, err)
	}

	// Admin targets ops (admin can configure any named channel, even without reading it)
	// with updates disabled and backup/sharing/calendar enabled.
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/notices/settings", "admin",
		`{"enabled":true,"channelId":`+strconv.FormatInt(ops.ID, 10)+`,"categories":{"backup":true,"updates":false,"sharing":true,"calendar":true}}`,
		nil)
	h.drain()

	// Disabled category is skipped.
	n, err = chat.PostSystemNotice(context.Background(), h.database, h.bus, chat.NoticeCategoryUpdates, "u1", "System update v1.2 staged.")
	if err != nil || n != nil {
		t.Fatalf("PostSystemNotice for disabled category = %+v, %v; want nil, nil", n, err)
	}

	// Post three notices into ops.
	first, err := chat.PostSystemNotice(context.Background(), h.database, h.bus, chat.NoticeCategoryBackup, "b1", "Snapshot backup completed.")
	if err != nil || first == nil || first.Encrypted {
		t.Fatalf("first notice = %+v, %v", first, err)
	}
	second, err := chat.PostSystemNotice(context.Background(), h.database, h.bus, chat.NoticeCategorySharing, "s1", "A public share link was updated.")
	if err != nil || second == nil {
		t.Fatalf("second notice = %+v, %v", second, err)
	}
	third, err := chat.PostSystemNotice(context.Background(), h.database, h.bus, chat.NoticeCategoryCalendar, "c1", "The household calendar was updated.")
	if err != nil || third == nil {
		t.Fatalf("third notice = %+v, %v", third, err)
	}

	// Verify SSE events carry only readers (bob and carol), never admin or delegated manager dave.
	events := h.drainSystemNoticeEvents()
	if len(events) != 3 {
		t.Fatalf("got %d chat_system_notice events, want 3", len(events))
	}
	wantAudience := []int64{h.users["bob"], h.users["carol"]}
	slices.Sort(wantAudience)
	gotAudience := slices.Clone(events[0].Audience)
	slices.Sort(gotAudience)
	if !slices.Equal(gotAudience, wantAudience) {
		t.Fatalf("SSE audience = %v, want %v (excluding non-member admin and delegated manager)", gotAudience, wantAudience)
	}

	// Notice rows never touch chat_messages.
	var msgCount int
	if err := h.database.Db.QueryRow(`SELECT COUNT(*) FROM chat_messages WHERE channel_id = $1`, ops.ID).Scan(&msgCount); err != nil {
		t.Fatal(err)
	}
	if msgCount != 0 {
		t.Errorf("chat_messages count = %d, want 0", msgCount)
	}

	// Carol (Viewer) lists notices newest first with pagination and encrypted:false.
	var page1, page2 chat.ListSystemNoticesResult
	h.expect(t, http.StatusOK, http.MethodGet, opsPath+"/notices?limit=2", "carol", "", &page1)
	if page1.Encrypted || len(page1.Notices) != 2 ||
		page1.Notices[0].ID != third.ID || page1.Notices[1].ID != second.ID ||
		page1.Notices[0].Encrypted || page1.Notices[1].Encrypted {
		t.Fatalf("page1 = %+v, want [%d, %d] encrypted=false", page1, third.ID, second.ID)
	}
	h.expect(t, http.StatusOK, http.MethodGet, opsPath+"/notices?limit=2&before="+strconv.FormatInt(second.ID, 10), "carol", "", &page2)
	if page2.Encrypted || len(page2.Notices) != 1 || page2.Notices[0].ID != first.ID {
		t.Fatalf("page2 = %+v, want [%d]", page2, first.ID)
	}

	// Non-member admin and delegated manager dave both get 404 on GET /notices.
	h.expect(t, http.StatusNotFound, http.MethodGet, opsPath+"/notices", "admin", "", nil)
	h.expect(t, http.StatusNotFound, http.MethodGet, opsPath+"/notices", "dave", "", nil)

	// Direct message returns 400 to its members and 404 to outsiders (admins included).
	var dm chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/dms", "bob",
		`{"userIds":[`+strconv.FormatInt(h.users["carol"], 10)+`]}`, &dm)
	dmPath := "/chat/channels/" + strconv.FormatInt(dm.ID, 10)
	h.expect(t, http.StatusBadRequest, http.MethodGet, dmPath+"/notices", "bob", "", nil)
	h.expect(t, http.StatusNotFound, http.MethodGet, dmPath+"/notices", "admin", "", nil)
}

// TestSystemNotices_CooldownHourlyFloodCapAndRetention verifies the 15-minute
// per-(channelId, category, dedupeKey) cooldown, empty-dedupeKey allowance,
// 20-notices-per-hour flood cap, and retention pruning (90-day global +
// shorter channel retention_days) (#5550).
func TestSystemNotices_CooldownHourlyFloodCapAndRetention(t *testing.T) {
	t.Parallel()
	h := newHarness(t)

	var channels chat.ListChannelsResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/channels", "admin", "", &channels)
	generalID := channels.Channels[0].ID
	generalPath := "/chat/channels/" + strconv.FormatInt(generalID, 10)

	h.expect(t, http.StatusOK, http.MethodPut, "/chat/notices/settings", "admin",
		`{"enabled":true,"channelId":`+strconv.FormatInt(generalID, 10)+`}`, nil)

	base := time.Date(2026, 12, 26, 12, 0, 0, 0, time.UTC)
	now := base
	post := func(category, dedupeKey, summary string) *chat.SystemNotice {
		t.Helper()
		n, err := chat.PostSystemNoticeAt(chat.PostSystemNoticeParams{
			Ctx:       context.Background(),
			Database:  h.database,
			EventBus:  h.bus,
			Category:  category,
			DedupeKey: dedupeKey,
			Summary:   summary,
			Now:       func() time.Time { return now },
		})
		if err != nil {
			t.Fatalf("PostSystemNoticeAt(%q, %q): %v", category, dedupeKey, err)
		}
		return n
	}

	// First notice with dedupe key succeeds; duplicate within 15m is suppressed.
	if got := post(chat.NoticeCategoryBackup, "drive:USB-1", "Snapshot backup failed."); got == nil {
		t.Fatal("expected first notice to be stored")
	}
	now = base.Add(14 * time.Minute)
	if got := post(chat.NoticeCategoryBackup, "drive:USB-1", "Snapshot backup failed again."); got != nil {
		t.Fatalf("duplicate within 15m cooldown stored = %+v, want suppressed", got)
	}
	// Empty dedupe key is not subject to dedupe-key cooldown.
	if got := post(chat.NoticeCategoryBackup, "", "Manual notice 1."); got == nil {
		t.Fatal("expected empty dedupeKey notice 1 to be stored")
	}
	if got := post(chat.NoticeCategoryBackup, "", "Manual notice 2."); got == nil {
		t.Fatal("expected empty dedupeKey notice 2 to be stored")
	}

	// Advance past 15-minute cooldown; same dedupe key is allowed again.
	now = base.Add(16 * time.Minute)
	if got := post(chat.NoticeCategoryBackup, "drive:USB-1", "Snapshot backup failed after cooldown."); got == nil {
		t.Fatal("expected notice after 15m cooldown to be stored")
	}

	// Fill up to MaxNoticesPerHour (20 total within the hour; 4 already stored).
	for i := 4; i < chat.MaxNoticesPerHour; i++ {
		if got := post(chat.NoticeCategorySharing, "share-"+strconv.Itoa(i), "A public share link was updated."); got == nil {
			t.Fatalf("notice %d of %d unexpectedly suppressed", i+1, chat.MaxNoticesPerHour)
		}
	}
	// 21st notice within the hour is suppressed by flood cap, even with empty dedupeKey.
	if got := post(chat.NoticeCategoryCalendar, "", "Over hourly flood cap."); got != nil {
		t.Fatalf("21st notice within 1h stored = %+v, want flood-capped", got)
	}
	// After 1 hour passes from base, notices flow again.
	now = base.Add(61 * time.Minute)
	if got := post(chat.NoticeCategoryCalendar, "cal-after-hour", "The household calendar was updated."); got == nil {
		t.Fatal("expected notice after 1h window to be stored")
	}

	// Retention: global 90-day sweep prunes notices older than 90 days.
	sweepRes, err := chat.PurgeExpiredMessages(chat.PurgeExpiredMessagesParams{
		Ctx:      context.Background(),
		Database: h.database,
		EventBus: h.bus,
		Now:      func() time.Time { return base.Add(91 * 24 * time.Hour) },
	})
	if err != nil {
		t.Fatalf("PurgeExpiredMessages (91d): %v", err)
	}
	if sweepRes.DeletedNotices != 21 {
		t.Errorf("91d sweep DeletedNotices = %d, want 21", sweepRes.DeletedNotices)
	}

	var afterGlobalSweep chat.ListSystemNoticesResult
	h.expect(t, http.StatusOK, http.MethodGet, generalPath+"/notices", "bob", "", &afterGlobalSweep)
	if len(afterGlobalSweep.Notices) != 0 {
		t.Fatalf("notices after 91d sweep = %+v, want empty", afterGlobalSweep.Notices)
	}

	// Channel retention_days shorter than 90 days (e.g. 7 days) also prunes notices in that channel.
	now = base.Add(100 * 24 * time.Hour)
	if got := post(chat.NoticeCategoryBackup, "short-ret", "Snapshot backup completed."); got == nil {
		t.Fatal("expected fresh notice before channel retention sweep")
	}
	h.expect(t, http.StatusOK, http.MethodPut, generalPath+"/retention", "admin", `{"days":7}`, nil)
	shortSweep, err := chat.PurgeExpiredMessages(chat.PurgeExpiredMessagesParams{
		Ctx:      context.Background(),
		Database: h.database,
		EventBus: h.bus,
		Now:      func() time.Time { return now.Add(8 * 24 * time.Hour) },
	})
	if err != nil {
		t.Fatalf("PurgeExpiredMessages (channel 7d): %v", err)
	}
	if shortSweep.DeletedNotices != 1 {
		t.Errorf("7d channel sweep DeletedNotices = %d, want 1", shortSweep.DeletedNotices)
	}
}

// TestSystemNotices_LocalEventBusWatcher verifies that local eventbus events
// (backup, updates, sharing, calendar) post human-readable notices when enabled
// and shut down cleanly without leaking private calendar mutations (#5550).
func TestSystemNotices_LocalEventBusWatcher(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	stop := chat.StartSystemNoticeWatcher(chat.WatchSystemNoticesParams{
		Database: h.database,
		EventBus: h.bus,
	})
	t.Cleanup(stop)

	var channels chat.ListChannelsResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/channels", "admin", "", &channels)
	generalID := channels.Channels[0].ID
	generalPath := "/chat/channels/" + strconv.FormatInt(generalID, 10)

	h.expect(t, http.StatusOK, http.MethodPut, "/chat/notices/settings", "admin",
		`{"enabled":true,"channelId":`+strconv.FormatInt(generalID, 10)+`}`, nil)

	// Publish local events across all four categories, plus a private calendar
	// event (Data: int64(0)) and a routine "checking" update status that must be ignored.
	h.bus.Publish(eventbus.Event{
		Kind: eventbus.EventBackupCompleted,
		Data: eventbus.BackupProgressData{JobID: "b1", FilesCopied: 12},
	})
	h.bus.Publish(eventbus.Event{
		Kind: eventbus.EventAutoUpdateStatusChanged,
		Data: eventbus.AutoUpdateStatusChanged{State: "checking", Message: "Checking..."},
	})
	h.bus.Publish(eventbus.Event{
		Kind: eventbus.EventAutoUpdateStatusChanged,
		Data: eventbus.AutoUpdateStatusChanged{State: "staged", Version: "v0.9.4"},
	})
	h.bus.Publish(eventbus.Event{
		Kind: eventbus.EventShareLinksChanged,
		Data: eventbus.ShareLinksChanged{LinkID: 7, RelPath: "users/bob/secret-tax-return.pdf"},
	})
	h.bus.Publish(eventbus.Event{
		Kind: eventbus.EventCalendarChanged,
		Data: int64(0), // private event — must NOT emit a notice
	})
	h.bus.Publish(eventbus.Event{
		Kind: eventbus.EventCalendarChanged,
		Data: int64(42),
	})

	deadline := time.Now().Add(3 * time.Second)
	var listed chat.ListSystemNoticesResult
	for time.Now().Before(deadline) {
		h.expect(t, http.StatusOK, http.MethodGet, generalPath+"/notices", "bob", "", &listed)
		if len(listed.Notices) >= 4 {
			break
		}
		time.Sleep(15 * time.Millisecond)
	}
	if len(listed.Notices) != 4 {
		t.Fatalf("watcher posted %d notices (%+v), want 4", len(listed.Notices), listed.Notices)
	}
	for _, n := range listed.Notices {
		if strings.Contains(n.Summary, "secret-tax-return") {
			t.Fatalf("notice summary leaked private file path: %q", n.Summary)
		}
		if n.Encrypted {
			t.Errorf("notice %d marked encrypted=true", n.ID)
		}
	}

	// Shut down the watcher and verify subsequent events produce no new notices.
	stop()
	h.bus.Publish(eventbus.Event{
		Kind:         eventbus.EventBackupFailed,
		DeviceSerial: "AFTER-STOP",
	})
	time.Sleep(30 * time.Millisecond)
	var afterStop chat.ListSystemNoticesResult
	h.expect(t, http.StatusOK, http.MethodGet, generalPath+"/notices", "bob", "", &afterStop)
	if len(afterStop.Notices) != 4 {
		t.Fatalf("notices after watcher stop = %d, want 4", len(afterStop.Notices))
	}
}
