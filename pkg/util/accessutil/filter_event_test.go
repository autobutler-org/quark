package accessutil_test

import (
	"encoding/json"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

func TestFilterEvent(t *testing.T) {
	f := newFixture(t)
	admin := f.load(t, accessutil.System)
	stranger := f.load(t, accessutil.Principal{UserID: createUser(t, f.database, "carol")})
	f.grant(t, f.userID, "", "shared", accessutil.Read)
	before := f.load(t, accessutil.Principal{UserID: f.userID})
	f.grant(t, f.userID, "", "moved/deep", accessutil.Read)
	after := f.load(t, accessutil.Principal{UserID: f.userID})

	move := func(from, to string) eventbus.Event {
		return eventbus.Event{Kind: eventbus.EventMove, Path: from, NewPath: to}
	}
	for _, tc := range []struct {
		name     string
		access   accessutil.Access
		previous accessutil.Access
		event    eventbus.Event
		want     *eventbus.Event
	}{
		{name: "admin hears backups", access: admin, event: eventbus.Event{Kind: eventbus.EventBackupStarted}},
		{name: "admin hears a private move", access: admin, event: move("private/a", "private/b")},
		{name: "trash changed", access: before, event: eventbus.Event{Kind: eventbus.EventTrashChanged, DeviceSerial: "USB-1"}},
		{name: "account changed", access: before, event: eventbus.Event{Kind: eventbus.EventAccountChanged}},
		{name: "feature flag changed", access: before, event: eventbus.Event{Kind: eventbus.EventFeatureFlagChanged}},
		{name: "public settings changed", access: stranger, event: eventbus.Event{Kind: eventbus.EventPublicSettingsChanged}},
		{name: "hostname changed", access: stranger, event: eventbus.Event{Kind: eventbus.EventHostnameChanged, Data: eventbus.HostnameChanged{Hostname: "kitchen"}}},
		{name: "calendar changed", access: stranger, event: eventbus.Event{Kind: eventbus.EventCalendarChanged, Data: int64(7)}},
		{name: "music library changed", access: stranger, event: eventbus.Event{Kind: eventbus.EventMusicLibraryChanged, DeviceSerial: "USB-1"}},
		{name: "book library changed", access: stranger, event: eventbus.Event{Kind: eventbus.EventBookLibraryChanged, DeviceSerial: "USB-1"}},
		{name: "chat emoji changed", access: stranger, event: eventbus.Event{Kind: eventbus.EventChatEmojiChanged}},
		{name: "chat nicknames changed", access: stranger, event: eventbus.Event{Kind: eventbus.EventChatNicknamesChanged}},
		{name: "chat areas changed", access: stranger, event: eventbus.Event{Kind: eventbus.EventChatAreasChanged}},
		{name: "backup checked", access: stranger, event: eventbus.Event{Kind: eventbus.EventBackupChecked, Data: eventbus.BackupChecked{DeviceSerial: "USB-1", Passed: true}}},
		{name: "resync", access: stranger, event: eventbus.Event{Kind: eventbus.EventResync, Data: eventbus.Resync{Dropped: 3}}},
		{name: "backup dropped", access: before, event: eventbus.Event{Kind: eventbus.EventBackupProgress}, want: &eventbus.Event{}},
		{name: "backup deletion dropped", access: before, event: eventbus.Event{Kind: eventbus.EventBackupDeleted}, want: &eventbus.Event{}},
		{name: "backup schedule dropped", access: before, event: eventbus.Event{Kind: eventbus.EventBackupScheduleChanged}, want: &eventbus.Event{}},
		{name: "backup key confirmed dropped", access: before, event: eventbus.Event{Kind: eventbus.EventBackupKeyConfirmed}, want: &eventbus.Event{}},
		{name: "admin hears backup key confirmed", access: admin, event: eventbus.Event{Kind: eventbus.EventBackupKeyConfirmed}},
		{name: "devices changed dropped", access: before, event: eventbus.Event{Kind: eventbus.EventDevicesChanged}, want: &eventbus.Event{}},
		{name: "auto update settings dropped", access: before, event: eventbus.Event{Kind: eventbus.EventAutoUpdateSettingsChanged}, want: &eventbus.Event{}},
		{name: "auto update status dropped", access: before, event: eventbus.Event{Kind: eventbus.EventAutoUpdateStatusChanged}, want: &eventbus.Event{}},
		{name: "bluetooth changed dropped", access: before, event: eventbus.Event{Kind: eventbus.EventBluetoothChanged}, want: &eventbus.Event{}},
		{name: "admin hears bluetooth changed", access: admin, event: eventbus.Event{Kind: eventbus.EventBluetoothChanged}},
		{name: "bluetooth chime", access: stranger, event: eventbus.Event{Kind: eventbus.EventBluetoothChime}},
		{name: "readable upload", access: before, event: eventbus.Event{Kind: eventbus.EventUpload, Path: "shared/sub"}},
		{name: "unreadable upload", access: before, event: eventbus.Event{Kind: eventbus.EventUpload, Path: "private"}, want: &eventbus.Event{}},
		{name: "upload at the root", access: before, event: eventbus.Event{Kind: eventbus.EventUpload}, want: &eventbus.Event{}},
		{name: "unknown serial", access: before, event: eventbus.Event{Kind: eventbus.EventDelete, Path: "shared/a", DeviceSerial: "USB-9"}, want: &eventbus.Event{}},
		{name: "move within readable", access: before, event: move("shared/a", "shared/b")},
		{
			name: "move into readable is an upload", access: before, event: move("private/a", "shared/sub/b"),
			want: &eventbus.Event{Kind: eventbus.EventUpload, Path: "shared/sub"},
		},
		{
			name: "move out of readable is a delete", access: before, event: move("shared/a", "private/b"),
			want: &eventbus.Event{Kind: eventbus.EventDelete, Path: "shared/a"},
		},
		{name: "move within unreadable", access: before, event: move("private/a", "b"), want: &eventbus.Event{}},
		{
			name: "access gained beneath", access: after, previous: before,
			event: eventbus.Event{Kind: eventbus.EventAccessChanged, Path: "moved"},
		},
		{
			name: "access lost", access: stranger, previous: before,
			event: eventbus.Event{Kind: eventbus.EventAccessChanged, Path: "shared"},
		},
		{
			name: "access changed with no path", access: stranger, previous: stranger,
			event: eventbus.Event{Kind: eventbus.EventAccessChanged},
		},
		{
			name: "access changed elsewhere", access: after, previous: before,
			event: eventbus.Event{Kind: eventbus.EventAccessChanged, Path: "private"}, want: &eventbus.Event{},
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got := accessutil.FilterEvent(accessutil.FilterEventParams{Access: tc.access, Previous: tc.previous, Event: tc.event})
			want := tc.event
			if tc.want != nil {
				want = *tc.want
			}
			deliver := want.Kind != ""
			if got.Deliver != deliver || (deliver && got.Event != want) {
				t.Errorf("FilterEvent = %+v (deliver %v), want %+v (deliver %v)", got.Event, got.Deliver, want, deliver)
			}
		})
	}
}

// TestFilterEventChatChannelChanged passes chat_channel_changed only to its
// audience and to admins, and never sends the audience itself. A direct
// message's, and every chat_key_needed and chat_key_granted, skip the admin
// (#2423).
func TestFilterEventChatChannelChanged(t *testing.T) {
	f := newFixture(t)
	carol := createUser(t, f.database, "carol")
	member := f.load(t, accessutil.Principal{UserID: f.userID})
	stranger := f.load(t, accessutil.Principal{UserID: carol})
	admin := f.load(t, accessutil.Principal{UserID: createUser(t, f.database, "root"), IsAdmin: true})
	evt := eventbus.Event{
		Kind: eventbus.EventChatChannelChanged,
		Data: eventbus.ChatChannelChanged{ChannelID: 7, Audience: []int64{f.userID}},
	}

	direct := eventbus.Event{
		Kind: eventbus.EventChatChannelChanged,
		Data: eventbus.ChatChannelChanged{ChannelID: 7, Audience: []int64{f.userID}, Direct: true},
	}
	keyNeeded := eventbus.Event{Kind: eventbus.EventChatKeyNeeded, Data: evt.Data}
	keyGranted := eventbus.Event{Kind: eventbus.EventChatKeyGranted, Data: evt.Data}

	for _, tc := range []struct {
		name   string
		access accessutil.Access
		event  eventbus.Event
		want   bool
	}{
		{name: "member", access: member, event: evt, want: true},
		{name: "admin", access: admin, event: evt, want: true},
		{name: "direct message member", access: member, event: direct, want: true},
		{name: "direct message admin", access: admin, event: direct},
		{name: "key needed member", access: member, event: keyNeeded, want: true},
		{name: "key needed admin", access: admin, event: keyNeeded},
		{name: "key granted admin", access: admin, event: keyGranted},
		{name: "non-member", access: stranger, event: evt},
		{name: "no data", access: member, event: eventbus.Event{Kind: eventbus.EventChatChannelChanged}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got := accessutil.FilterEvent(accessutil.FilterEventParams{Access: tc.access, Event: tc.event})
			if got.Deliver != tc.want {
				t.Errorf("Deliver = %v, want %v", got.Deliver, tc.want)
			}
		})
	}

	body, err := json.Marshal(evt)
	if err != nil {
		t.Fatal(err)
	}
	if want := `{"kind":"chat_channel_changed","data":{"channelId":7}}`; string(body) != want {
		t.Errorf("event JSON = %s, want %s", body, want)
	}
}

// TestFilterEventChatMessages passes chat_message_created and
// chat_message_deleted only to the channel's members. An admin who isn't one
// hears neither, unlike every other event (#2418).
func TestFilterEventChatMessages(t *testing.T) {
	f := newFixture(t)
	stranger := f.load(t, accessutil.Principal{UserID: createUser(t, f.database, "carol")})
	adminID := createUser(t, f.database, "root")
	admin := f.load(t, accessutil.Principal{UserID: adminID, IsAdmin: true})
	member := f.load(t, accessutil.Principal{UserID: f.userID})
	system := f.load(t, accessutil.System)

	for _, kind := range []eventbus.EventKind{eventbus.EventChatMessageCreated, eventbus.EventChatMessageEdited, eventbus.EventChatMessageDeleted} {
		toMember := eventbus.Event{Kind: kind, Data: eventbus.ChatMessageChanged{ChannelID: 7, MessageID: 3, Audience: []int64{f.userID}}}
		toAdmin := eventbus.Event{Kind: kind, Data: eventbus.ChatMessageChanged{ChannelID: 7, MessageID: 3, Audience: []int64{adminID}}}
		for _, tc := range []struct {
			name   string
			access accessutil.Access
			event  eventbus.Event
			want   bool
		}{
			{name: "member", access: member, event: toMember, want: true},
			{name: "non-member admin", access: admin, event: toMember},
			{name: "system", access: system, event: toMember},
			{name: "member admin", access: admin, event: toAdmin, want: true},
			{name: "non-member", access: stranger, event: toMember},
			{name: "no data", access: member, event: eventbus.Event{Kind: kind}},
		} {
			t.Run(string(kind)+"/"+tc.name, func(t *testing.T) {
				got := accessutil.FilterEvent(accessutil.FilterEventParams{Access: tc.access, Event: tc.event})
				if got.Deliver != tc.want {
					t.Errorf("Deliver = %v, want %v", got.Deliver, tc.want)
				}
			})
		}
	}

	body, err := json.Marshal(eventbus.Event{
		Kind: eventbus.EventChatMessageDeleted,
		Data: eventbus.ChatMessageChanged{ChannelID: 7, MessageID: 3, Audience: []int64{f.userID}},
	})
	if err != nil {
		t.Fatal(err)
	}
	if want := `{"kind":"chat_message_deleted","data":{"channelId":7,"messageId":3}}`; string(body) != want {
		t.Errorf("event JSON = %s, want %s", body, want)
	}
}

// TestFilterEventChatTyping delivers chat_typing to its audience alone, an
// admin who isn't in it included, and sends who and where, nothing else
// (#2426).
func TestFilterEventChatTyping(t *testing.T) {
	f := newFixture(t)
	admin := f.load(t, accessutil.Principal{UserID: createUser(t, f.database, "root"), IsAdmin: true})
	member := f.load(t, accessutil.Principal{UserID: f.userID})
	evt := eventbus.Event{Kind: eventbus.EventChatTyping, Data: eventbus.ChatTyping{ChannelID: 7, UserID: 9, Audience: []int64{f.userID}}}
	if !accessutil.FilterEvent(accessutil.FilterEventParams{Access: member, Event: evt}).Deliver {
		t.Error("a reader in the audience did not hear it")
	}
	if accessutil.FilterEvent(accessutil.FilterEventParams{Access: admin, Event: evt}).Deliver {
		t.Error("an admin outside the audience heard it")
	}
	body, err := json.Marshal(evt)
	if err != nil {
		t.Fatal(err)
	}
	if want := `{"kind":"chat_typing","data":{"channelId":7,"userId":9}}`; string(body) != want {
		t.Errorf("event JSON = %s, want %s", body, want)
	}
}

// TestFilterEventChatPresence delivers chat_presence_changed to its audience
// alone, an admin who isn't in it included, and sends who and whether,
// nothing else (#4636).
func TestFilterEventChatPresence(t *testing.T) {
	f := newFixture(t)
	admin := f.load(t, accessutil.Principal{UserID: createUser(t, f.database, "root"), IsAdmin: true})
	member := f.load(t, accessutil.Principal{UserID: f.userID})
	evt := eventbus.Event{Kind: eventbus.EventChatPresenceChanged, Data: eventbus.ChatPresenceChanged{UserID: 9, Online: true, Audience: []int64{f.userID}}}
	if !accessutil.FilterEvent(accessutil.FilterEventParams{Access: member, Event: evt}).Deliver {
		t.Error("a peer in the audience did not hear it")
	}
	if accessutil.FilterEvent(accessutil.FilterEventParams{Access: admin, Event: evt}).Deliver {
		t.Error("an admin outside the audience heard it")
	}
	body, err := json.Marshal(evt)
	if err != nil {
		t.Fatal(err)
	}
	if want := `{"kind":"chat_presence_changed","data":{"userId":9,"online":true}}`; string(body) != want {
		t.Errorf("event JSON = %s, want %s", body, want)
	}
}

// TestFilterEvent_AudienceOnly checks that audience-scoped chat events reach
// only members in their audience, never non-members or non-member admins, and
// omit internal audience lists from serialized JSON (#2426, #3943, #4346).
func TestFilterEvent_AudienceOnly(t *testing.T) {
	f := newFixture(t)
	stranger := f.load(t, accessutil.Principal{UserID: createUser(t, f.database, "carol")})
	admin := f.load(t, accessutil.Principal{UserID: createUser(t, f.database, "root"), IsAdmin: true})
	member := f.load(t, accessutil.Principal{UserID: f.userID})

	cases := []struct {
		name     string
		event    eventbus.Event
		wantJSON string
	}{
		{
			name: "chat_reaction_changed",
			event: eventbus.Event{
				Kind: eventbus.EventChatReactionChanged,
				Data: eventbus.ChatReactionChanged{ChannelID: 7, MessageID: 3, ReactionID: 9, Audience: []int64{f.userID}},
			},
			wantJSON: `{"kind":"chat_reaction_changed","data":{"channelId":7,"messageId":3,"reactionId":9}}`,
		},
		{
			name: "chat_poll_answers_changed",
			event: eventbus.Event{
				Kind: eventbus.EventChatPollAnswersChanged,
				Data: eventbus.ChatPollAnswersChanged{ChannelID: 7, MessageID: 3, Audience: []int64{f.userID}},
			},
			wantJSON: `{"kind":"chat_poll_answers_changed","data":{"channelId":7,"messageId":3}}`,
		},
		{
			name: "chat_branch_changed",
			event: eventbus.Event{
				Kind: eventbus.EventChatBranchChanged,
				Data: eventbus.ChatBranchChanged{ChannelID: 7, MessageID: 3, Audience: []int64{f.userID}},
			},
			wantJSON: `{"kind":"chat_branch_changed","data":{"channelId":7,"messageId":3,"replyCount":0}}`,
		},
		{
			name: "chat_pins_changed",
			event: eventbus.Event{
				Kind: eventbus.EventChatPinsChanged,
				Data: eventbus.ChatPinsChanged{ChannelID: 7, MessageID: 3, Pinned: true, Audience: []int64{f.userID}},
			},
			wantJSON: `{"kind":"chat_pins_changed","data":{"channelId":7,"messageId":3,"pinned":true}}`,
		},
		{
			name: "chat_resources_changed",
			event: eventbus.Event{
				Kind: eventbus.EventChatResourcesChanged,
				Data: eventbus.ChatResourcesChanged{ChannelID: 7, ResourceID: 11, Added: true, Audience: []int64{f.userID}},
			},
			wantJSON: `{"kind":"chat_resources_changed","data":{"channelId":7,"resourceId":11,"added":true}}`,
		},
		{
			name: "chat_system_notice",
			event: eventbus.Event{
				Kind: eventbus.EventChatSystemNotice,
				Data: eventbus.ChatSystemNoticeChanged{ChannelID: 7, NoticeID: 14, Audience: []int64{f.userID}},
			},
			wantJSON: `{"kind":"chat_system_notice","data":{"channelId":7,"noticeId":14}}`,
		},
	}

	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			for _, tc := range []struct {
				name   string
				access accessutil.Access
				event  eventbus.Event
				want   bool
			}{
				{name: "reader", access: member, event: c.event, want: true},
				{name: "non-member admin", access: admin, event: c.event},
				{name: "non-member", access: stranger, event: c.event},
				{name: "no data", access: member, event: eventbus.Event{Kind: c.event.Kind}},
			} {
				t.Run(tc.name, func(t *testing.T) {
					if got := accessutil.FilterEvent(accessutil.FilterEventParams{Access: tc.access, Event: tc.event}); got.Deliver != tc.want {
						t.Errorf("Deliver = %v, want %v", got.Deliver, tc.want)
					}
				})
			}

			body, err := json.Marshal(c.event)
			if err != nil {
				t.Fatal(err)
			}
			if string(body) != c.wantJSON {
				t.Errorf("event JSON = %s, want %s", body, c.wantJSON)
			}
		})
	}
}

// TestFilterEvent_OwnerOnly checks that account-scoped events reach only their
// owner — never another account, an admin, or system — and omit internal
// userId fields from serialized JSON (#2424, #3459, #3562, #3714, #3971, #4550, #4730).
func TestFilterEvent_OwnerOnly(t *testing.T) {
	f := newFixture(t)
	stranger := f.load(t, accessutil.Principal{UserID: createUser(t, f.database, "carol")})
	admin := f.load(t, accessutil.Principal{UserID: createUser(t, f.database, "root"), IsAdmin: true})
	system := f.load(t, accessutil.System)
	owner := f.load(t, accessutil.Principal{UserID: f.userID})

	cases := []struct {
		name     string
		event    eventbus.Event
		wantJSON string
	}{
		{
			name: "chat_read_marker_changed",
			event: eventbus.Event{
				Kind: eventbus.EventChatReadMarkerChanged,
				Data: eventbus.ChatReadMarkerChanged{ChannelID: 7, LastReadMessageID: 3, UnreadCount: 2, UserID: f.userID},
			},
			wantJSON: `{"kind":"chat_read_marker_changed","data":{"channelId":7,"lastReadMessageId":3,"unreadCount":2}}`,
		},
		{
			name: "chat_saved_changed",
			event: eventbus.Event{
				Kind: eventbus.EventChatSavedChanged,
				Data: eventbus.ChatSavedChanged{MessageID: 3, ChannelID: 7, Saved: true, UserID: f.userID},
			},
			wantJSON: `{"kind":"chat_saved_changed","data":{"messageId":3,"channelId":7,"saved":true}}`,
		},
		{
			name: "vault_changed",
			event: eventbus.Event{
				Kind: eventbus.EventVaultChanged,
				Data: eventbus.VaultChanged{ItemID: 7, UserID: f.userID},
			},
			wantJSON: `{"kind":"vault_changed","data":{"itemId":7}}`,
		},
		{
			name: "feed_changed",
			event: eventbus.Event{
				Kind: eventbus.EventFeedChanged,
				Data: eventbus.FeedChanged{FeedID: 4, UserID: f.userID},
			},
			wantJSON: `{"kind":"feed_changed","data":{"feedId":4}}`,
		},
		{
			name: "photo_tags_changed",
			event: eventbus.Event{
				Kind: eventbus.EventPhotoTagsChanged,
				Data: eventbus.PhotoTagsChanged{UserID: f.userID},
			},
			wantJSON: `{"kind":"photo_tags_changed","data":{}}`,
		},
		{
			name: "music_command",
			event: eventbus.Event{
				Kind: eventbus.EventMusicCommand,
				Data: eventbus.MusicCommand{Action: "next", RelPath: "music/a.flac", UserID: f.userID},
			},
			wantJSON: `{"kind":"music_command","data":{"action":"next","serial":"","relPath":"music/a.flac"}}`,
		},
		{
			name: "upload_session_changed",
			event: eventbus.Event{
				Kind: eventbus.EventUploadSessionChanged,
				Data: eventbus.UploadSessionChanged{SessionID: "abc", UserID: f.userID},
			},
			wantJSON: `{"kind":"upload_session_changed","data":{"sessionId":"abc"}}`,
		},
	}

	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			for _, tc := range []struct {
				name   string
				access accessutil.Access
				event  eventbus.Event
				want   bool
			}{
				{name: "owner", access: owner, event: c.event, want: true},
				{name: "another account", access: stranger, event: c.event},
				{name: "admin", access: admin, event: c.event},
				{name: "system", access: system, event: c.event},
				{name: "no data", access: owner, event: eventbus.Event{Kind: c.event.Kind}},
			} {
				t.Run(tc.name, func(t *testing.T) {
					if got := accessutil.FilterEvent(accessutil.FilterEventParams{Access: tc.access, Event: tc.event}); got.Deliver != tc.want {
						t.Errorf("Deliver = %v, want %v", got.Deliver, tc.want)
					}
				})
			}

			body, err := json.Marshal(c.event)
			if err != nil {
				t.Fatal(err)
			}
			if string(body) != c.wantJSON {
				t.Errorf("event JSON = %s, want %s", body, c.wantJSON)
			}
		})
	}
}

// TestFilterEventFeedStateChanged passes feed_state_changed only to the
// account whose entry states changed, never to another account or an admin
// (#3719), and never serializes userId.
func TestFilterEventFeedStateChanged(t *testing.T) {
	f := newFixture(t)
	stranger := f.load(t, accessutil.Principal{UserID: createUser(t, f.database, "carol")})
	admin := f.load(t, accessutil.Principal{UserID: createUser(t, f.database, "root"), IsAdmin: true})
	owner := f.load(t, accessutil.Principal{UserID: f.userID})
	folder := "News"
	before := time.Date(2026, 6, 15, 10, 0, 0, 0, time.UTC)
	entryEvt := eventbus.Event{
		Kind: eventbus.EventFeedStateChanged,
		Data: eventbus.FeedStateChanged{
			UserID: f.userID,
			Entries: []eventbus.FeedEntryStateChange{
				{FeedID: 4, EntryID: 12, Read: true, Starred: true},
			},
			UnreadCounts: map[int64]int64{4: 2},
		},
	}
	markAllEvt := eventbus.Event{
		Kind: eventbus.EventFeedStateChanged,
		Data: eventbus.FeedStateChanged{
			UserID:       f.userID,
			MarkAllRead:  true,
			FeedID:       4,
			Folder:       &folder,
			Before:       &before,
			MarkedCount:  5,
			UnreadCounts: map[int64]int64{4: 0},
		},
	}
	zeroUser := eventbus.Event{
		Kind: eventbus.EventFeedStateChanged,
		Data: eventbus.FeedStateChanged{
			Entries: []eventbus.FeedEntryStateChange{{FeedID: 4, EntryID: 12, Read: true}},
		},
	}

	for _, tc := range []struct {
		name   string
		access accessutil.Access
		event  eventbus.Event
		want   bool
	}{
		{name: "owner entries", access: owner, event: entryEvt, want: true},
		{name: "owner mark all", access: owner, event: markAllEvt, want: true},
		{name: "another account", access: stranger, event: entryEvt},
		{name: "admin", access: admin, event: entryEvt},
		{name: "system", access: f.load(t, accessutil.System), event: entryEvt},
		{name: "zero user", access: owner, event: zeroUser},
		{name: "no data", access: owner, event: eventbus.Event{Kind: eventbus.EventFeedStateChanged}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := accessutil.FilterEvent(accessutil.FilterEventParams{Access: tc.access, Event: tc.event}); got.Deliver != tc.want {
				t.Errorf("Deliver = %v, want %v", got.Deliver, tc.want)
			}
		})
	}

	raw, err := json.Marshal(entryEvt)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(raw), "userId") || strings.Contains(string(raw), "UserID") {
		t.Fatalf("entry event leaked userId: %s", raw)
	}
	if want := `{"kind":"feed_state_changed","data":{"entries":[{"feedId":4,"entryId":12,"read":true,"starred":true}],"unreadCounts":{"4":2}}}`; string(raw) != want {
		t.Errorf("entry event JSON = %s, want %s", raw, want)
	}

	markRaw, err := json.Marshal(markAllEvt)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(markRaw), "userId") || strings.Contains(string(markRaw), "UserID") {
		t.Fatalf("mark-all event leaked userId: %s", markRaw)
	}
	if want := `{"kind":"feed_state_changed","data":{"markAllRead":true,"feedId":4,"folder":"News","before":"2026-06-15T10:00:00Z","markedCount":5,"unreadCounts":{"4":0}}}`; string(markRaw) != want {
		t.Errorf("mark-all event JSON = %s, want %s", markRaw, want)
	}
}

// TestFilterEventFeedSynced delivers feed_synced only with the subscriber's
// own feeds and recomputed per-account counts, never exposing another account's
// feeds (even to admins) or serializing userId (#3715).
func TestFilterEventFeedSynced(t *testing.T) {
	f := newFixture(t)
	carolID := createUser(t, f.database, "carol")
	stranger := f.load(t, accessutil.Principal{UserID: carolID})
	bobID := createUser(t, f.database, "dave")
	bob := f.load(t, accessutil.Principal{UserID: bobID})
	admin := f.load(t, accessutil.Principal{UserID: createUser(t, f.database, "root"), IsAdmin: true})
	owner := f.load(t, accessutil.Principal{UserID: f.userID})

	started := time.Date(2026, 6, 1, 12, 0, 0, 0, time.UTC)
	finished := started.Add(2 * time.Second)
	synced := eventbus.Event{
		Kind: eventbus.EventFeedSynced,
		Data: eventbus.FeedSynced{
			StartedAt:   started,
			FinishedAt:  finished,
			FeedsPolled: 3,
			NotModified: 1,
			NewEntries:  5,
			Failures:    1,
			Feeds: []eventbus.FeedSyncResult{
				{FeedID: 10, UserID: f.userID, NewEntries: 2, FirstSync: true},
				{FeedID: 11, UserID: f.userID, NotModified: true},
				{FeedID: 12, UserID: bobID, NewEntries: 3, Failed: true, Failing: true},
			},
		},
	}

	for _, tc := range []struct {
		name       string
		access     accessutil.Access
		event      eventbus.Event
		want       bool
		wantPolled int
		wantNew    int
		want304    int
		wantFail   int
	}{
		{name: "owner", access: owner, event: synced, want: true, wantPolled: 2, wantNew: 2, want304: 1, wantFail: 0},
		{name: "bob", access: bob, event: synced, want: true, wantPolled: 1, wantNew: 3, want304: 0, wantFail: 1},
		{name: "stranger with no feeds", access: stranger, event: synced},
		{name: "admin with no feeds", access: admin, event: synced},
		{name: "system", access: f.load(t, accessutil.System), event: synced},
		{name: "no data", access: owner, event: eventbus.Event{Kind: eventbus.EventFeedSynced}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got := accessutil.FilterEvent(accessutil.FilterEventParams{Access: tc.access, Event: tc.event})
			if got.Deliver != tc.want {
				t.Fatalf("Deliver = %v, want %v", got.Deliver, tc.want)
			}
			if !tc.want {
				return
			}
			data, ok := got.Event.Data.(eventbus.FeedSynced)
			if !ok {
				t.Fatalf("data type = %T, want FeedSynced", got.Event.Data)
			}
			if data.FeedsPolled != tc.wantPolled || data.NewEntries != tc.wantNew || data.NotModified != tc.want304 || data.Failures != tc.wantFail || len(data.Feeds) != tc.wantPolled {
				t.Fatalf("filtered summary = %+v", data)
			}
			raw, err := json.Marshal(got.Event)
			if err != nil {
				t.Fatal(err)
			}
			if strings.Contains(string(raw), "userId") || strings.Contains(string(raw), "UserID") {
				t.Fatalf("serialized event leaked userId: %s", raw)
			}
		})
	}
}

// TestFilterEventPhotosChanged sends each account only the photos it
// can read, and nothing when it can read none (#4175). An admin hears all.
func TestFilterEventPhotosChanged(t *testing.T) {
	f := newFixture(t)
	f.grant(t, f.userID, "", "shared", accessutil.Read)
	member := f.load(t, accessutil.Principal{UserID: f.userID})
	stranger := f.load(t, accessutil.Principal{UserID: createUser(t, f.database, "carol")})
	admin := f.load(t, accessutil.System)
	all := []eventbus.PhotoRef{{RelPath: "shared/a.jpg"}, {RelPath: "private/b.jpg"}}
	event := eventbus.Event{Kind: eventbus.EventPhotosChanged, Data: eventbus.PhotosChanged{Photos: all}}

	for _, tc := range []struct {
		name   string
		access accessutil.Access
		want   []eventbus.PhotoRef
	}{
		{"admin", admin, all},
		{"member", member, all[:1]},
		{"stranger", stranger, nil},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got := accessutil.FilterEvent(accessutil.FilterEventParams{Access: tc.access, Event: event})
			if got.Deliver != (tc.want != nil) {
				t.Fatalf("deliver = %v, want %v", got.Deliver, tc.want != nil)
			}
			if !got.Deliver {
				return
			}
			data, _ := got.Event.Data.(eventbus.PhotosChanged)
			if !slices.Equal(data.Photos, tc.want) {
				t.Errorf("photos = %+v, want %+v", data.Photos, tc.want)
			}
		})
	}
}

// TestFilterEvent_PublishedFeeds passes a change to or a sync of a feed
// published to groups only to the accounts in its audience (#5175): the
// publisher, admins and the members of its groups. A personal feed's result in
// the same sync run stays its owner's, admins get no pass, and system
// sessions get neither.
func TestFilterEvent_PublishedFeeds(t *testing.T) {
	f := newFixture(t)
	carolID := createUser(t, f.database, "carol")
	daveID := createUser(t, f.database, "dave")
	member := f.load(t, accessutil.Principal{UserID: carolID})
	stranger := f.load(t, accessutil.Principal{UserID: daveID})
	admin := f.load(t, accessutil.Principal{UserID: 99, IsAdmin: true})
	owner := f.load(t, accessutil.Principal{UserID: f.userID})
	system := f.load(t, accessutil.System)

	changed := eventbus.Event{Kind: eventbus.EventFeedChanged, Data: eventbus.FeedChanged{FeedID: 4, UserID: f.userID, Audience: []int64{f.userID, carolID}}}
	for name, want := range map[string]bool{"owner": true, "member": true, "stranger": false, "admin": false, "system": false} {
		access := map[string]accessutil.Access{"owner": owner, "member": member, "stranger": stranger, "admin": admin, "system": system}[name]
		if got := accessutil.FilterEvent(accessutil.FilterEventParams{Access: access, Event: changed}).Deliver; got != want {
			t.Errorf("published feed_changed to %s = %v, want %v", name, got, want)
		}
	}
	if body, err := json.Marshal(changed); err != nil || string(body) != `{"kind":"feed_changed","data":{"feedId":4}}` {
		t.Errorf("feed_changed JSON = %s %v", body, err)
	}

	synced := eventbus.Event{Kind: eventbus.EventFeedSynced, Data: eventbus.FeedSynced{
		FeedsPolled: 2, NewEntries: 5,
		Feeds: []eventbus.FeedSyncResult{
			{FeedID: 4, UserID: f.userID, NewEntries: 2, Audience: []int64{f.userID, carolID}},
			{FeedID: 5, UserID: f.userID, NewEntries: 3},
		},
	}}
	got := accessutil.FilterEvent(accessutil.FilterEventParams{Access: member, Event: synced})
	if !got.Deliver {
		t.Fatal("published feed_synced did not reach carol")
	}
	if data := got.Event.Data.(eventbus.FeedSynced); len(data.Feeds) != 1 || data.Feeds[0].FeedID != 4 || data.NewEntries != 2 || data.FeedsPolled != 1 {
		t.Errorf("carol got %+v, want only the published feed", data)
	}
	if data := accessutil.FilterEvent(accessutil.FilterEventParams{Access: owner, Event: synced}).Event.Data.(eventbus.FeedSynced); len(data.Feeds) != 2 {
		t.Errorf("owner got %+v, want both feeds", data)
	}
	for name, access := range map[string]accessutil.Access{"stranger": stranger, "admin": admin, "system": system} {
		if accessutil.FilterEvent(accessutil.FilterEventParams{Access: access, Event: synced}).Deliver {
			t.Errorf("published feed_synced reached %s", name)
		}
	}
	if body, err := json.Marshal(synced); err != nil || strings.Contains(string(body), "audience") {
		t.Errorf("feed_synced JSON carries its audience: %s %v", body, err)
	}
}

// TestFilterEvent_AlbumsChanged delivers albums_changed only to its audience
// (never to non-members or admins outside the album) and never leaks Audience
// on the wire (#1952, #3437).
func TestFilterEvent_AlbumsChanged(t *testing.T) {
	f := newFixture(t)
	carolID := createUser(t, f.database, "carol")
	daveID := createUser(t, f.database, "dave")
	owner := f.load(t, accessutil.Principal{UserID: f.userID})
	member := f.load(t, accessutil.Principal{UserID: carolID})
	stranger := f.load(t, accessutil.Principal{UserID: daveID})
	admin := f.load(t, accessutil.Principal{UserID: 99, IsAdmin: true})
	system := f.load(t, accessutil.System)

	evt := eventbus.Event{
		Kind: eventbus.EventAlbumsChanged,
		Data: eventbus.AlbumsChanged{AlbumID: 12, Audience: []int64{f.userID, carolID}},
	}
	for name, want := range map[string]bool{
		"owner":    true,
		"member":   true,
		"stranger": false,
		"admin":    false,
		"system":   false,
	} {
		access := map[string]accessutil.Access{
			"owner":    owner,
			"member":   member,
			"stranger": stranger,
			"admin":    admin,
			"system":   system,
		}[name]
		if got := accessutil.FilterEvent(accessutil.FilterEventParams{Access: access, Event: evt}).Deliver; got != want {
			t.Errorf("albums_changed to %s = %v, want %v", name, got, want)
		}
	}
	if body, err := json.Marshal(evt); err != nil || string(body) != `{"kind":"albums_changed","data":{"albumId":12}}` {
		t.Errorf("albums_changed JSON = %s %v", body, err)
	}
}

// TestFilterEvent_PhotoCommentsChanged delivers photo_comments_changed only to
// its audience (never to non-members or admins outside the album) and sends
// only the album and item ids (#4182).
func TestFilterEvent_PhotoCommentsChanged(t *testing.T) {
	f := newFixture(t)
	carolID := createUser(t, f.database, "carol")
	daveID := createUser(t, f.database, "dave")
	evt := eventbus.Event{
		Kind: eventbus.EventPhotoCommentsChanged,
		Data: eventbus.PhotoCommentsChanged{AlbumID: 12, ItemID: 34, Audience: []int64{f.userID, carolID}},
	}
	for name, tc := range map[string]struct {
		principal accessutil.Principal
		want      bool
	}{
		"owner":    {accessutil.Principal{UserID: f.userID}, true},
		"member":   {accessutil.Principal{UserID: carolID}, true},
		"stranger": {accessutil.Principal{UserID: daveID}, false},
		"admin":    {accessutil.Principal{UserID: 99, IsAdmin: true}, false},
		"system":   {accessutil.System, false},
	} {
		access := f.load(t, tc.principal)
		if got := accessutil.FilterEvent(accessutil.FilterEventParams{Access: access, Event: evt}).Deliver; got != tc.want {
			t.Errorf("photo_comments_changed to %s = %v, want %v", name, got, tc.want)
		}
	}
	if body, err := json.Marshal(evt); err != nil || string(body) != `{"kind":"photo_comments_changed","data":{"albumId":12,"itemId":34}}` {
		t.Errorf("photo_comments_changed JSON = %s %v", body, err)
	}
}

// TestFilterEventChatRoom delivers chat_room_changed to the channel's readers
// alone, never to an admin outside it, and sends the channel and who is in
// its room, nothing else (#5934).
func TestFilterEventChatRoom(t *testing.T) {
	f := newFixture(t)
	admin := f.load(t, accessutil.Principal{UserID: createUser(t, f.database, "root"), IsAdmin: true})
	reader := f.load(t, accessutil.Principal{UserID: f.userID})
	evt := eventbus.Event{Kind: eventbus.EventChatRoomChanged, Data: eventbus.ChatRoomChanged{ChannelID: 4, UserIDs: []int64{9}, Audience: []int64{f.userID}}}
	if !accessutil.FilterEvent(accessutil.FilterEventParams{Access: reader, Event: evt}).Deliver {
		t.Error("a reader did not hear it")
	}
	if accessutil.FilterEvent(accessutil.FilterEventParams{Access: admin, Event: evt}).Deliver {
		t.Error("an admin outside the channel heard it")
	}
	body, err := json.Marshal(evt)
	if err != nil {
		t.Fatal(err)
	}
	if want := `{"kind":"chat_room_changed","data":{"channelId":4,"userIds":[9]}}`; string(body) != want {
		t.Errorf("event JSON = %s, want %s", body, want)
	}
}
