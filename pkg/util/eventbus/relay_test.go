package eventbus

import (
	"context"
	"encoding/json"
	"errors"
	"reflect"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestRelayWireEnvelopeRoundTripAllKinds(t *testing.T) {
	now := time.Date(2026, 12, 17, 10, 0, 0, 0, time.UTC)
	later := now.Add(5 * time.Minute)
	folder := "tech"

	cases := []struct {
		name      string
		event     Event
		checkData func(t *testing.T, got any)
	}{
		{
			name:  "upload",
			event: Event{Kind: EventUpload, Path: "users/admin/live.txt", DeviceSerial: "USB-1"},
		},
		{
			name:  "delete",
			event: Event{Kind: EventDelete, Path: "users/admin/old.txt", DeviceSerial: "USB-1"},
		},
		{
			name:  "move",
			event: Event{Kind: EventMove, Path: "a.txt", NewPath: "b.txt", DeviceSerial: "USB-1"},
		},
		{
			name:  "new_folder",
			event: Event{Kind: EventNewFolder, Path: "users/admin/docs"},
		},
		{
			name:  "trash_changed",
			event: Event{Kind: EventTrashChanged, DeviceSerial: "USB-2"},
		},
		{
			name:  "backup_started",
			event: Event{Kind: EventBackupStarted, Data: BackupProgressData{JobID: "b1"}},
		},
		{
			name:  "backup_progress",
			event: Event{Kind: EventBackupProgress, Data: BackupProgressData{JobID: "b1", Progress: 0.5, FilesCopied: 3, TotalFiles: 6, BytesCopied: 100, TotalBytes: 200, CurrentFile: "a.jpg"}},
		},
		{
			name:  "backup_completed",
			event: Event{Kind: EventBackupCompleted, Data: BackupProgressData{JobID: "b1", Progress: 1.0, FilesCopied: 6, TotalFiles: 6}},
		},
		{
			name:  "backup_failed",
			event: Event{Kind: EventBackupFailed, Data: BackupProgressData{JobID: "b1"}},
		},
		{
			name:  "backup_deleted",
			event: Event{Kind: EventBackupDeleted, Data: BackupDeleted{DeviceSerial: "BK-1", Run: "2026-12-17"}},
		},
		{
			name:  "backup_schedule_changed",
			event: Event{Kind: EventBackupScheduleChanged, Data: BackupScheduleChanged{DeviceSerial: "BK-1"}},
		},
		{
			name:  "backup_checked",
			event: Event{Kind: EventBackupChecked, Data: BackupChecked{DeviceSerial: "BK-1", Passed: true}},
		},
		{
			name:  "backup_key_confirmed",
			event: Event{Kind: EventBackupKeyConfirmed},
		},
		{
			name:  "devices_changed",
			event: Event{Kind: EventDevicesChanged},
		},
		{
			name:  "bluetooth_changed",
			event: Event{Kind: EventBluetoothChanged},
		},
		{
			name:  "bluetooth_chime",
			event: Event{Kind: EventBluetoothChime},
		},
		{
			name: "job_queued",
			event: Event{Kind: EventJobQueued, Data: Job{
				ID: 11, Kind: "video_transcode", Lane: "copy", Name: "Convert clip",
				Params: json.RawMessage(`{"serial":"","relPath":"users/bob/clip.mkv"}`),
				Detail: json.RawMessage(`{}`), Status: "pending", Progress: 0, Attempts: 0,
				CreatedAt: now, UserID: 42,
			}},
		},
		{
			name: "job_started",
			event: Event{Kind: EventJobStarted, Data: Job{
				ID: 12, Kind: "video_transcode", Status: "running", CreatedAt: now, StartedAt: &now, UserID: 42,
			}},
		},
		{
			name: "job_progress",
			event: Event{Kind: EventJobProgress, Data: Job{
				ID: 12, Kind: "video_transcode", Status: "running", Progress: 0.45, CreatedAt: now, StartedAt: &now, UserID: 42,
			}},
		},
		{
			name: "job_completed",
			event: Event{Kind: EventJobCompleted, Data: Job{
				ID: 12, Kind: "video_transcode", Status: "completed", Progress: 1, CreatedAt: now, StartedAt: &now, FinishedAt: &later, UserID: 42,
			}},
		},
		{
			name: "job_failed",
			event: Event{Kind: EventJobFailed, Data: Job{
				ID: 13, Kind: "video_transcode", Status: "failed", Error: "ffmpeg failed", CreatedAt: now, FinishedAt: &later, UserID: 42,
			}},
		},
		{
			name: "job_canceled",
			event: Event{Kind: EventJobCanceled, Data: Job{
				ID: 14, Kind: "video_transcode", Status: "canceled", CreatedAt: now, UserID: 42,
			}},
		},
		{
			name:  "vault_changed",
			event: Event{Kind: EventVaultChanged, Data: VaultChanged{ItemID: 99, UserID: 7}},
		},
		{
			name:  "feed_changed",
			event: Event{Kind: EventFeedChanged, Data: FeedChanged{FeedID: 15, UserID: 7}},
		},
		{
			name: "feed_synced",
			event: Event{Kind: EventFeedSynced, Data: FeedSynced{
				StartedAt: now, FinishedAt: later, FeedsPolled: 2, NotModified: 1, NewEntries: 3, Failures: 0,
				Feeds: []FeedSyncResult{
					{FeedID: 1, UserID: 7, NewEntries: 3, FirstSync: true},
					{FeedID: 2, UserID: 9, NotModified: true},
				},
			}},
		},
		{
			name: "feed_state_changed",
			event: Event{Kind: EventFeedStateChanged, Data: FeedStateChanged{
				UserID: 7, Entries: []FeedEntryStateChange{{FeedID: 1, EntryID: 2, Read: true, Starred: true}},
				MarkAllRead: true, FeedID: 1, Folder: &folder, Before: &now, MarkedCount: 5,
				UnreadCounts: map[int64]int64{1: 0},
			}},
		},
		{
			name:  "upload_session_changed",
			event: Event{Kind: EventUploadSessionChanged, Data: UploadSessionChanged{SessionID: "sess-1", UserID: 8}},
		},
		{
			name:  "albums_changed",
			event: Event{Kind: EventAlbumsChanged, Data: AlbumsChanged{AlbumID: 42, Audience: []int64{1, 2, 3}}},
		},
		{
			name:  "photo_comments_changed",
			event: Event{Kind: EventPhotoCommentsChanged, Data: PhotoCommentsChanged{AlbumID: 42, ItemID: 7, Audience: []int64{1, 2}}},
		},
		{
			name:  "account_changed",
			event: Event{Kind: EventAccountChanged},
		},
		{
			name:  "feature_flag_changed",
			event: Event{Kind: EventFeatureFlagChanged},
		},
		{
			name:  "public_settings_changed",
			event: Event{Kind: EventPublicSettingsChanged},
		},
		{
			name:  "hostname_changed",
			event: Event{Kind: EventHostnameChanged, Data: HostnameChanged{Hostname: "quark-home", AdvertisedHostname: "quark-home-2"}},
		},
		{
			name:  "access_changed",
			event: Event{Kind: EventAccessChanged, Path: "users/admin/live.txt", DeviceSerial: ""},
		},
		{
			name:  "chat_channel_changed",
			event: Event{Kind: EventChatChannelChanged, Data: ChatChannelChanged{ChannelID: 3, Audience: []int64{1, 2}, Direct: true}},
		},
		{
			name:  "chat_key_needed",
			event: Event{Kind: EventChatKeyNeeded, Data: ChatChannelChanged{ChannelID: 3, Audience: []int64{1, 5}}},
		},
		{
			name:  "chat_key_granted",
			event: Event{Kind: EventChatKeyGranted, Data: ChatChannelChanged{ChannelID: 3, Audience: []int64{2}}},
		},
		{
			name: "chat_message_created",
			event: Event{Kind: EventChatMessageCreated, Data: ChatMessageChanged{
				ChannelID: 3, MessageID: 50, RootID: 10,
				Message:  map[string]any{"id": float64(50), "ciphertext": "YWJj"},
				Audience: []int64{1, 2},
			}},
			checkData: func(t *testing.T, got any) {
				d, ok := got.(ChatMessageChanged)
				if !ok {
					t.Fatalf("got %T, want ChatMessageChanged", got)
				}
				if d.ChannelID != 3 || d.MessageID != 50 || d.RootID != 10 || !reflect.DeepEqual(d.Audience, []int64{1, 2}) {
					t.Fatalf("unexpected ChatMessageChanged: %+v", d)
				}
				raw, ok := d.Message.(json.RawMessage)
				if !ok || !strings.Contains(string(raw), `"ciphertext":"YWJj"`) {
					t.Fatalf("unexpected Message payload: %#v", d.Message)
				}
			},
		},
		{
			name:  "chat_message_deleted",
			event: Event{Kind: EventChatMessageDeleted, Data: ChatMessageChanged{ChannelID: 3, MessageID: 50, Audience: []int64{1, 2}}},
		},
		{
			name: "chat_message_edited",
			event: Event{Kind: EventChatMessageEdited, Data: ChatMessageChanged{
				ChannelID: 3, MessageID: 50, Message: json.RawMessage(`{"id":50}`), Audience: []int64{1, 2},
			}},
		},
		{
			name:  "chat_poll_closed",
			event: Event{Kind: EventChatPollClosed, Data: ChatMessageChanged{ChannelID: 3, MessageID: 51, Audience: []int64{1, 2}}},
		},
		{
			name: "chat_reaction_changed",
			event: Event{Kind: EventChatReactionChanged, Data: ChatReactionChanged{
				ChannelID: 3, MessageID: 50, ReactionID: 9,
				Reaction: json.RawMessage(`{"id":9,"emoji":"👍"}`), Audience: []int64{1, 2},
			}},
		},
		{
			name: "chat_branch_changed",
			event: Event{Kind: EventChatBranchChanged, Data: ChatBranchChanged{
				ChannelID: 3, MessageID: 50, ReplyCount: 4, LastReplyAt: &now, Audience: []int64{1, 2},
			}},
		},
		{
			name: "chat_poll_answer_changed",
			event: Event{Kind: EventChatPollAnswerChanged, Data: ChatPollAnswerChanged{
				ChannelID: 3, MessageID: 51, Answer: json.RawMessage(`{"id":77}`), Audience: []int64{1, 2},
			}},
		},
		{
			name:  "chat_poll_answers_changed",
			event: Event{Kind: EventChatPollAnswersChanged, Data: ChatPollAnswersChanged{ChannelID: 3, MessageID: 51, Audience: []int64{1, 2}}},
		},
		{
			name:  "chat_read_marker_changed",
			event: Event{Kind: EventChatReadMarkerChanged, Data: ChatReadMarkerChanged{ChannelID: 3, RootID: 10, LastReadMessageID: 50, UnreadCount: 2, UserID: 7}},
		},
		{
			name:  "chat_saved_changed",
			event: Event{Kind: EventChatSavedChanged, Data: ChatSavedChanged{MessageID: 50, ChannelID: 3, Saved: true, UserID: 7}},
		},
		{
			name:  "chat_pins_changed",
			event: Event{Kind: EventChatPinsChanged, Data: ChatPinsChanged{ChannelID: 3, MessageID: 50, Pinned: true, Audience: []int64{1, 2}}},
		},
		{
			name:  "chat_resources_changed",
			event: Event{Kind: EventChatResourcesChanged, Data: ChatResourcesChanged{ChannelID: 3, ResourceID: 12, Added: true, Audience: []int64{1, 2}}},
		},
		{
			name: "chat_system_notice",
			event: Event{Kind: EventChatSystemNotice, Data: ChatSystemNoticeChanged{
				ChannelID: 3, NoticeID: 8,
				Notice:   json.RawMessage(`{"id":8,"encrypted":false}`),
				Audience: []int64{1, 2},
			}},
		},
		{
			name:  "chat emoji changed",
			event: Event{Kind: EventChatEmojiChanged},
		},
		{
			name:  "chat nicknames changed",
			event: Event{Kind: EventChatNicknamesChanged},
		},
		{
			name:  "chat areas changed",
			event: Event{Kind: EventChatAreasChanged},
		},
		{
			name:  "chat_typing",
			event: Event{Kind: EventChatTyping, Data: ChatTyping{ChannelID: 3, UserID: 7, Audience: []int64{2, 8}}},
		},
		{
			name:  "chat_presence_changed",
			event: Event{Kind: EventChatPresenceChanged, Data: ChatPresenceChanged{UserID: 7, Online: true, Audience: []int64{2, 8}}},
		},
		{
			name:  "chat_room_changed",
			event: Event{Kind: EventChatRoomChanged, Data: ChatRoomChanged{ChannelID: 3, UserIDs: []int64{7}, Audience: []int64{2, 7}}},
		},
		{
			name:  "resync",
			event: Event{Kind: EventResync, Data: Resync{Dropped: 12}},
		},
		{
			name:  "calendar_changed",
			event: Event{Kind: EventCalendarChanged, Data: int64(12345)},
		},
		{
			name:  "music_library_changed",
			event: Event{Kind: EventMusicLibraryChanged, DeviceSerial: "USB-M"},
		},
		{
			name:  "book_library_changed",
			event: Event{Kind: EventBookLibraryChanged, DeviceSerial: "USB-B"},
		},
		{
			name:  "music_command",
			event: Event{Kind: EventMusicCommand, Data: MusicCommand{Action: "next", Serial: "", RelPath: "music/a.mp3", UserID: 7}},
		},
		{
			name:  "photo_index_changed",
			event: Event{Kind: EventPhotoIndexChanged},
		},
		{
			name:  "map_pack_changed",
			event: Event{Kind: EventMapPackChanged},
		},
		{
			name:  "photo_tags_changed",
			event: Event{Kind: EventPhotoTagsChanged, Data: PhotoTagsChanged{UserID: 7}},
		},
		{
			name:  "photos_changed",
			event: Event{Kind: EventPhotosChanged, Data: PhotosChanged{Photos: []PhotoRef{{Serial: "", RelPath: "photos/a.jpg"}}}},
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			raw, err := EncodeRelayPayload("origin-a", "public", tc.event)
			if err != nil {
				t.Fatalf("EncodeRelayPayload: %v", err)
			}
			if len(raw) > MaxRelayPayloadBytes {
				t.Fatalf("encoded size %d exceeds cap %d", len(raw), MaxRelayPayloadBytes)
			}
			env, got, err := DecodeRelayPayload(raw)
			if err != nil {
				t.Fatalf("DecodeRelayPayload: %v", err)
			}
			if env.OriginID != "origin-a" || env.Schema != "public" {
				t.Fatalf("envelope metadata = (%q, %q), want (origin-a, public)", env.OriginID, env.Schema)
			}
			if got.Kind != tc.event.Kind || got.Path != tc.event.Path || got.NewPath != tc.event.NewPath || got.DeviceSerial != tc.event.DeviceSerial {
				t.Fatalf("got header %+v, want %+v", got, tc.event)
			}
			if tc.checkData != nil {
				tc.checkData(t, got.Data)
			} else if !reflect.DeepEqual(got.Data, tc.event.Data) {
				t.Fatalf("got data %#v (%T), want %#v (%T)", got.Data, got.Data, tc.event.Data, tc.event.Data)
			}
			// Verify private fields are still excluded when the decoded Event
			// is marshaled out to a WebSocket client.
			clientJSON, err := json.Marshal(got)
			if err != nil {
				t.Fatalf("marshal client Event: %v", err)
			}
			if strings.Contains(string(clientJSON), `"audience"`) || strings.Contains(string(clientJSON), `"direct"`) {
				t.Fatalf("client JSON leaked private chat scoping fields: %s", clientJSON)
			}
		})
	}
}

func TestRelayPayloadOversizeDowngradesToResync(t *testing.T) {
	largeCiphertext := strings.Repeat("a", MaxRelayPayloadBytes+500)
	oversized := Event{
		Kind: EventChatMessageCreated,
		Data: ChatMessageChanged{
			ChannelID: 1,
			MessageID: 2,
			Message:   map[string]any{"ciphertext": largeCiphertext},
			Audience:  []int64{1, 2},
		},
	}
	raw, err := EncodeRelayPayload("origin-a", "public", oversized)
	if err != nil {
		t.Fatalf("EncodeRelayPayload: %v", err)
	}
	if len(raw) > MaxRelayPayloadBytes {
		t.Fatalf("downgraded payload is %d bytes, want <= %d", len(raw), MaxRelayPayloadBytes)
	}
	env, got, err := DecodeRelayPayload(raw)
	if err != nil {
		t.Fatalf("DecodeRelayPayload: %v", err)
	}
	if env.OriginID != "origin-a" || env.Schema != "public" {
		t.Fatalf("unexpected envelope metadata: %+v", env)
	}
	if got.Kind != EventResync {
		t.Fatalf("got kind %q, want %q", got.Kind, EventResync)
	}
	resync, ok := got.Data.(Resync)
	if !ok || resync.Dropped != 1 {
		t.Fatalf("got data %#v, want Resync{Dropped: 1}", got.Data)
	}
}

func TestRelayOriginSelfFilteringSchemaAndLocalSeqRestamp(t *testing.T) {
	bus := New()
	ch, unsub := bus.Subscribe("sub")
	defer unsub()

	var outboundCount atomic.Int32
	relay := NewPostgresRelay(PostgresRelayConfig{
		Bus:      bus,
		OriginID: "instance-b",
		Schema:   "schema_1",
	})
	relay.notifyFn = func(_ context.Context, _, _ string) error {
		outboundCount.Add(1)
		return nil
	}
	bus.SetRelay(relay)

	// Advance local seq first so we can verify remote events stamp a strictly
	// increasing local Seq without echoing back to the relay.
	bus.Publish(Event{Kind: EventNewFolder, Path: "local-dir"})
	localEvt := waitEvent(t, ch)
	if localEvt.Seq != 1 {
		t.Fatalf("local seq = %d, want 1", localEvt.Seq)
	}

	// Self-originated notification must be ignored.
	selfPayload, err := EncodeRelayPayload("instance-b", "schema_1", Event{Kind: EventUpload, Path: "self.txt"})
	if err != nil {
		t.Fatal(err)
	}
	relay.handleNotification(string(selfPayload))

	// Different schema must be ignored.
	otherSchema, err := EncodeRelayPayload("instance-a", "schema_2", Event{Kind: EventUpload, Path: "other-schema.txt"})
	if err != nil {
		t.Fatal(err)
	}
	relay.handleNotification(string(otherSchema))

	// Remote notification from peer in same schema must arrive with local Seq 2.
	remotePayload, err := EncodeRelayPayload("instance-a", "schema_1", Event{Kind: EventUpload, Path: "remote.txt"})
	if err != nil {
		t.Fatal(err)
	}
	relay.handleNotification(string(remotePayload))

	got := waitEvent(t, ch)
	if got.Kind != EventUpload || got.Path != "remote.txt" {
		t.Fatalf("got %+v, want remote.txt upload", got)
	}
	if got.Seq != 2 || bus.Seq() != 2 {
		t.Fatalf("remote event Seq = %d (bus.Seq = %d), want 2", got.Seq, bus.Seq())
	}
	// Remote delivery must go through PublishLocal and never enqueue onto outbound.
	if len(relay.outbound) != 1 {
		t.Fatalf("outbound queue len = %d, want 1 (only the initial local Publish)", len(relay.outbound))
	}
}

func TestRelayOutboundOverflowCoalescesToResync(t *testing.T) {
	bus := New()
	relay := NewPostgresRelay(PostgresRelayConfig{
		Bus:       bus,
		OriginID:  "instance-a",
		Schema:    "public",
		QueueSize: 2,
	})
	relay.minBackoff = 5 * time.Millisecond
	relay.maxBackoff = 20 * time.Millisecond

	blockFirst := make(chan struct{})
	firstEntered := make(chan struct{})
	var mu sync.Mutex
	var payloads []string

	relay.notifyFn = func(_ context.Context, _, payload string) error {
		mu.Lock()
		first := len(payloads) == 0
		payloads = append(payloads, payload)
		mu.Unlock()
		if first {
			close(firstEntered)
			<-blockFirst
		}
		return nil
	}
	relay.listenSessionFn = func(ctx context.Context, onReady func(), _ func(string)) error {
		onReady()
		<-ctx.Done()
		return ctx.Err()
	}

	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		defer close(done)
		relay.Run(ctx)
	}()
	defer func() {
		cancel()
		<-done
	}()

	if err := relay.WaitReady(ctx); err != nil {
		t.Fatal(err)
	}

	// Publish first event to block the worker, then overflow QueueSize=2.
	bus.Publish(Event{Kind: EventUpload, Path: "f0"})
	<-firstEntered
	for i := 1; i <= 10; i++ {
		bus.Publish(Event{Kind: EventUpload, Path: "overflow"})
	}
	close(blockFirst)

	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		mu.Lock()
		n := len(payloads)
		var last string
		if n > 0 {
			last = payloads[n-1]
		}
		mu.Unlock()
		if n >= 2 {
			_, evt, err := DecodeRelayPayload([]byte(last))
			if err == nil && evt.Kind == EventResync {
				return
			}
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatalf("expected coalesced resync after queue overflow; got %d notifications", len(payloads))
}

func TestRelayOutboundFailureCoalescesToResync(t *testing.T) {
	bus := New()
	relay := NewPostgresRelay(PostgresRelayConfig{
		Bus:      bus,
		OriginID: "instance-a",
		Schema:   "public",
	})
	relay.minBackoff = 5 * time.Millisecond
	relay.maxBackoff = 20 * time.Millisecond

	var calls atomic.Int32
	delivered := make(chan Event, 4)
	relay.notifyFn = func(_ context.Context, _, payload string) error {
		if calls.Add(1) == 1 {
			return errors.New("transient pg_notify failure")
		}
		_, evt, err := DecodeRelayPayload([]byte(payload))
		if err == nil {
			delivered <- evt
		}
		return nil
	}
	relay.listenSessionFn = func(ctx context.Context, onReady func(), _ func(string)) error {
		onReady()
		<-ctx.Done()
		return ctx.Err()
	}

	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		defer close(done)
		relay.Run(ctx)
	}()
	defer func() {
		cancel()
		<-done
	}()

	if err := relay.WaitReady(ctx); err != nil {
		t.Fatal(err)
	}
	bus.Publish(Event{Kind: EventAccessChanged, Path: "shared"})

	select {
	case evt := <-delivered:
		if evt.Kind != EventResync {
			t.Fatalf("got %q after notify failure, want %q", evt.Kind, EventResync)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("timed out waiting for resync retry after notify failure")
	}
}

func TestRelayReconnectAndRemoteResyncInvalidateAndResync(t *testing.T) {
	bus := New()
	ch, unsub := bus.Subscribe("sub")
	defer unsub()

	var onResyncCalls atomic.Int32
	relay := NewPostgresRelay(PostgresRelayConfig{
		Bus:      bus,
		OriginID: "instance-b",
		Schema:   "public",
		OnResync: func() { onResyncCalls.Add(1) },
	})
	relay.minBackoff = 5 * time.Millisecond
	relay.maxBackoff = 20 * time.Millisecond
	relay.notifyFn = func(_ context.Context, _, _ string) error { return nil }

	var attempt atomic.Int32
	reconnected := make(chan struct{})
	relay.listenSessionFn = func(ctx context.Context, onReady func(), onPayload func(string)) error {
		n := attempt.Add(1)
		onReady()
		if n == 1 {
			// Simulate an abrupt connection drop after initial connect.
			return errors.New("connection reset by peer")
		}
		close(reconnected)
		// Also deliver a remote resync and a corrupt payload after reconnect.
		remoteResync, _ := EncodeResyncPayload("instance-a", "public", 5)
		onPayload(string(remoteResync))
		onPayload("not-valid-json")
		<-ctx.Done()
		return ctx.Err()
	}

	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		defer close(done)
		relay.Run(ctx)
	}()
	defer func() {
		cancel()
		<-done
	}()

	select {
	case <-reconnected:
	case <-time.After(2 * time.Second):
		t.Fatal("listener did not reconnect")
	}

	// Expect three local resync events:
	// 1. Reconnect after drop (Dropped: 1)
	// 2. Remote resync envelope (Dropped: 5)
	// 3. Corrupt payload fail-safe (Dropped: 1)
	wantDropped := []int{1, 5, 1}
	var lastSeq uint64
	for i, want := range wantDropped {
		got := waitEvent(t, ch)
		if got.Kind != EventResync {
			t.Fatalf("event %d: got kind %q, want %q", i, got.Kind, EventResync)
		}
		r, ok := got.Data.(Resync)
		if !ok || r.Dropped != want {
			t.Fatalf("event %d: got data %#v, want Resync{Dropped: %d}", i, got.Data, want)
		}
		if got.Seq <= lastSeq {
			t.Fatalf("event %d: Seq %d did not advance past %d", i, got.Seq, lastSeq)
		}
		lastSeq = got.Seq
	}
	if got := onResyncCalls.Load(); got != 3 {
		t.Fatalf("OnResync called %d times, want 3", got)
	}
}

func waitEvent(t *testing.T, ch <-chan Event) Event {
	t.Helper()
	select {
	case evt, ok := <-ch:
		if !ok {
			t.Fatal("event channel closed")
		}
		return evt
	case <-time.After(2 * time.Second):
		t.Fatal("timed out waiting for event")
		return Event{}
	}
}
