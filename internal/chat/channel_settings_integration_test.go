package chat_test

import (
	"context"
	"errors"
	"net/http"
	"os"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
)

// TestChatChannels_Retention sets auto-delete with PUT .../retention
// (#4361): a manager or an admin may, within 0 to 3650 days; a member
// without manage_channel gets 403 and someone outside the channel 404, and
// every member reads the period on the channel list.
func TestChatChannels_Retention(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	id, room := roomWithKey(t, h)
	retention := room + "/retention"
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], member...), nil)

	h.expect(t, http.StatusBadRequest, http.MethodPut, retention, "bob", `{"days":3651}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPut, retention, "bob", `{"days":-1}`, nil)
	h.expect(t, http.StatusForbidden, http.MethodPut, retention, "carol", `{"days":30}`, nil)
	h.expect(t, http.StatusNotFound, http.MethodPut, retention, "dave", `{"days":30}`, nil)

	var set chat.SetRetentionResult
	h.expect(t, http.StatusOK, http.MethodPut, retention, "bob", `{"days":30}`, &set)
	if set.Channel.RetentionDays != 30 || set.Event == nil || set.Event.Kind != chat.EventRetentionSet {
		t.Fatalf("bob setting 30 days = %+v", set)
	}
	var listed chat.ListChannelsResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/channels", "carol", "", &listed)
	found := false
	for _, c := range listed.Channels {
		if c.ID == id {
			found = c.RetentionDays == 30
		}
	}
	if !found {
		t.Errorf("carol's channel list = %+v, want the room at 30 days", listed.Channels)
	}
	h.expect(t, http.StatusOK, http.MethodPut, retention, "admin", `{"days":0}`, &set)
	if set.Channel.RetentionDays != 0 {
		t.Errorf("admin turning it off = %+v", set.Channel)
	}
}

func (f fixture) setRetention(as string, channelID, days int64) (chat.SetRetentionResult, error) {
	return chat.SetRetention(chat.SetRetentionParams{
		Ctx: context.Background(), Database: f.database, EventBus: f.bus, Principal: f.as(as),
		ChannelID: channelID, Days: days,
	})
}

// purgeAt runs one sweep as if it were now, deleting batch at a time.
func (f fixture) purgeAt(t *testing.T, now time.Time, dir string, batch int) chat.PurgeExpiredMessagesResult {
	t.Helper()
	result, err := chat.PurgeExpiredMessages(chat.PurgeExpiredMessagesParams{
		Ctx: context.Background(), Database: f.database, EventBus: f.bus, DataDir: dir,
		Now: func() time.Time { return now }, BatchSize: batch,
	})
	if err != nil {
		t.Fatal(err)
	}
	return result
}

// deletedIDs is which of a channel's messages are tombstones, as bob reads
// them.
func (f fixture) deletedIDs(t *testing.T, channelID int64) map[int64]bool {
	t.Helper()
	page, err := chat.ListMessages(chat.ListMessagesParams{
		Ctx: context.Background(), Database: f.database, Principal: f.as("bob"), ChannelID: channelID,
	})
	if err != nil {
		t.Fatal(err)
	}
	deleted := map[int64]bool{}
	for _, m := range page.Messages {
		if m.DeletedAt != nil {
			if m.Ciphertext != nil {
				t.Errorf("message %d is deleted but still has its ciphertext", m.ID)
			}
			deleted[m.ID] = true
		}
	}
	return deleted
}

// TestSetRetentionPermissions checks who may set auto-delete (#4361): a
// holder of manage_channel or an admin on a channel, either member of a
// direct message, and nobody else; every member reads it, and a change is a
// retention_set event while repeating the period records nothing.
func TestSetRetentionPermissions(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	room := f.keyedRoom(t, "room")

	if _, err := f.setRetention("carol", room, 30); !errors.Is(err, chat.ErrForbidden) {
		t.Errorf("carol without manage_channel = %v, want ErrForbidden", err)
	}
	if _, err := f.setRetention("dave", room, 30); !errors.Is(err, chat.ErrChannelNotFound) {
		t.Errorf("dave outside the channel = %v, want ErrChannelNotFound", err)
	}
	for _, days := range []int64{-1, chat.MaxRetentionDays + 1} {
		if _, err := f.setRetention("bob", room, days); !errors.Is(err, chat.ErrInvalidRetention) {
			t.Errorf("%d days = %v, want ErrInvalidRetention", days, err)
		}
	}

	set, err := f.setRetention("bob", room, 30)
	if err != nil {
		t.Fatal(err)
	}
	if set.Channel.RetentionDays != 30 || set.Event == nil || set.Event.Kind != chat.EventRetentionSet ||
		set.Event.Payload != `{"days":30}` || set.Event.ActorID != f.users["bob"] {
		t.Errorf("bob setting 30 days = %+v, event %+v", set.Channel, set.Event)
	}
	if listed, _ := f.listed(t, "carol", room); listed.RetentionDays != 30 {
		t.Errorf("carol reads %d days, want 30", listed.RetentionDays)
	}
	if again, err := f.setRetention("bob", room, 30); err != nil || again.Event != nil {
		t.Errorf("setting 30 days again = %+v, %v; want no event", again, err)
	}
	if off, err := f.setRetention("admin", room, 0); err != nil || off.Channel.RetentionDays != 0 || off.Event == nil {
		t.Errorf("admin turning it off = %+v, %v", off, err)
	}

	dm := f.dm(t, "bob", "carol").Channel.ID
	if set, err := f.setRetention("carol", dm, 7); err != nil || set.Channel.RetentionDays != 7 {
		t.Errorf("carol in her direct message = %+v, %v; want 7 days", set, err)
	}
	if _, err := f.setRetention("admin", dm, 1); !errors.Is(err, chat.ErrChannelNotFound) {
		t.Errorf("admin outside the direct message = %v, want ErrChannelNotFound", err)
	}
}

// TestPurgeExpiredMessages checks the sweep (#4361): a message older than its
// channel's period becomes a tombstone with its attachment file gone and
// chat_message_deleted sent, one exactly at the cutoff stays, a channel with
// auto-delete off is never touched, and an earlier tombstone is left as it is.
func TestPurgeExpiredMessages(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	room := f.keyedRoom(t, "room")
	kept := f.keyedRoom(t, "kept")
	dir := t.TempDir()
	attachment := strings.Repeat("ab", 32)
	f.putAttachment(t, "bob", room, attachment, dir, "photo")

	old, err := f.postAttachments("bob", room, sealedMessage('a', 'a'), "old", []string{attachment})
	if err != nil {
		t.Fatal(err)
	}
	gone, err := f.post("carol", room, sealedMessage('b', 'b'))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := chat.DeleteMessage(chat.DeleteMessageParams{
		Ctx: context.Background(), Database: f.database, Principal: f.as("carol"), MessageID: gone.Message.ID,
	}); err != nil {
		t.Fatal(err)
	}
	untouched, err := f.post("bob", kept, sealedMessage('c', 'c'))
	if err != nil {
		t.Fatal(err)
	}
	f.backdate(t, old.Message.ID, 31*24*60*60)
	f.backdate(t, gone.Message.ID, 31*24*60*60)
	f.backdate(t, untouched.Message.ID, 31*24*60*60)
	fresh, err := f.post("carol", room, sealedMessage('d', 'd'))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.setRetention("bob", room, 30); err != nil {
		t.Fatal(err)
	}
	before := f.deletedIDs(t, room)
	events, unsubscribe := f.bus.Subscribe("retention-test")
	defer unsubscribe()

	// At exactly 30 days after the fresh message, it is on the cutoff and
	// stays; only the old one goes.
	result := f.purgeAt(t, fresh.Message.CreatedAt.Add(30*24*time.Hour), dir, 0)
	if result.Deleted != 1 || result.FailedChannels != 0 {
		t.Errorf("sweep = %+v, want 1 deleted", result)
	}
	deleted := f.deletedIDs(t, room)
	if !deleted[old.Message.ID] || deleted[fresh.Message.ID] || len(deleted) != 2 {
		t.Errorf("deleted = %v, want the old message and the earlier tombstone", deleted)
	}
	if len(f.deletedIDs(t, kept)) != 0 {
		t.Error("the sweep deleted from a channel with auto-delete off")
	}
	if !before[gone.Message.ID] {
		t.Error("the earlier delete left no tombstone")
	}
	path, err := chat.AttachmentPath(dir, room, attachment)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Errorf("the attachment file is still there: %v", err)
	}
	select {
	case evt := <-events:
		if evt.Kind != eventbus.EventChatMessageDeleted {
			t.Errorf("first event = %s, want %s", evt.Kind, eventbus.EventChatMessageDeleted)
		}
	default:
		t.Error("no chat_message_deleted was published")
	}

	// A moment later the fresh one is past the cutoff too.
	if result := f.purgeAt(t, fresh.Message.CreatedAt.Add(30*24*time.Hour+time.Millisecond), dir, 0); result.Deleted != 1 {
		t.Errorf("second sweep = %+v, want 1 deleted", result)
	}
	if !f.deletedIDs(t, room)[fresh.Message.ID] {
		t.Error("the fresh message outlived its cutoff")
	}
}

// TestPurgeExpiredMessagesBatches checks the sweep reads a channel a batch
// at a time and still gets through all of it in one run.
func TestPurgeExpiredMessagesBatches(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	room := f.keyedRoom(t, "room")
	ids := f.postN(t, "bob", room, 'n', 7)
	if _, err := f.setRetention("bob", room, chat.MinRetentionDays); err != nil {
		t.Fatal(err)
	}
	result := f.purgeAt(t, time.Now().Add(48*time.Hour), "", 3)
	if result.Deleted != len(ids) {
		t.Errorf("sweep in batches of 3 = %+v, want %d deleted", result, len(ids))
	}
	if deleted := f.deletedIDs(t, room); len(deleted) != len(ids) {
		t.Errorf("deleted %d of %d", len(deleted), len(ids))
	}
	if again := f.purgeAt(t, time.Now().Add(48*time.Hour), "", 3); again.Deleted != 0 {
		t.Errorf("a second sweep deleted %d tombstones again", again.Deleted)
	}
}

// TestChatChannels_SlowMode sets slow mode with PATCH, which only a manager
// may and only within 0 to 21600 seconds, and then holds a member to one
// post a minute with 429 and Retry-After, while the manager posts freely
// (#4434).
func TestChatChannels_SlowMode(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	_, room := roomWithKey(t, h)
	messages := room + "/messages"
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], member...), nil)

	h.expect(t, http.StatusBadRequest, http.MethodPatch, room, "bob", `{"slowModeSeconds":21601}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPatch, room, "bob", `{"slowModeSeconds":-1}`, nil)
	h.expect(t, http.StatusForbidden, http.MethodPatch, room, "carol", `{"slowModeSeconds":60}`, nil)
	var channel chat.Channel
	h.expect(t, http.StatusOK, http.MethodPatch, room, "bob", `{"slowModeSeconds":60}`, &channel)
	if channel.SlowModeSeconds != 60 || channel.Name != "room" || !channel.SlowModeExempt {
		t.Fatalf("channel = %+v, want slow mode 60 on room, bob exempt", channel)
	}

	h.expect(t, http.StatusCreated, http.MethodPost, messages, "carol", messageBody('a', 64, 1), nil)
	req, err := http.NewRequest(http.MethodPost, h.srv.URL+"/api/v1"+messages+"?as=carol", strings.NewReader(messageBody('b', 64, 1)))
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if wait, _ := strconv.Atoi(resp.Header.Get("Retry-After")); resp.StatusCode != http.StatusTooManyRequests || wait < 1 || wait > 60 {
		t.Errorf("carol's second post = %d, Retry-After %q; want 429 within a minute", resp.StatusCode, resp.Header.Get("Retry-After"))
	}

	for _, fill := range []byte{'c', 'd'} {
		h.expect(t, http.StatusCreated, http.MethodPost, messages, "bob", messageBody(fill, 64, 1), nil)
	}

	h.expect(t, http.StatusOK, http.MethodPatch, room, "bob", `{"slowModeSeconds":0}`, nil)
	h.expect(t, http.StatusCreated, http.MethodPost, messages, "carol", messageBody('b', 64, 1), nil)
}

func (f fixture) setSlowMode(as string, channelID, seconds int64) (chat.UpdateChannelResult, error) {
	return chat.UpdateChannel(chat.UpdateChannelParams{
		Ctx: context.Background(), Database: f.database, EventBus: f.bus, Principal: f.as(as),
		ChannelID: channelID, SlowModeSeconds: &seconds,
	})
}

// backdate moves a message's created_at seconds into the past.
func (f fixture) backdate(t *testing.T, messageID int64, seconds int) {
	t.Helper()
	if _, err := f.database.Db.Exec(
		`UPDATE chat_messages SET created_at = CURRENT_TIMESTAMP - ($1 * INTERVAL '1 second') WHERE id = $2`,
		seconds, messageID,
	); err != nil {
		t.Fatal(err)
	}
}

// TestSlowModeLimitsEachMember checks slow mode (#4434): once it is on, a
// member's second post within the window is a *SlowModeError that stores
// nothing and says when they may post, a reply counts as a post, a retry of
// the stored post is still Repeated, and once the window has passed they post
// again.
func TestSlowModeLimitsEachMember(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	room := f.keyedRoom(t, "room")
	if _, err := f.setSlowMode("bob", room, 60); err != nil {
		t.Fatal(err)
	}

	first, err := chat.PostMessage(chat.PostMessageParams{
		Ctx: context.Background(), Database: f.database, Principal: f.as("carol"),
		ChannelID: room, KeyVersion: 1, Ciphertext: sealedMessage('a', 'a'), ClientMessageID: "first",
	})
	if err != nil {
		t.Fatal(err)
	}

	_, err = f.post("carol", room, sealedMessage('b', 'b'))
	slow := new(chat.SlowModeError)
	if !errors.As(err, &slow) || !errors.Is(err, chat.ErrSlowMode) {
		t.Fatalf("carol's second post = %v, want a *SlowModeError", err)
	}
	if want := first.Message.CreatedAt.Add(time.Minute); !slow.NextPostAt.Equal(want) {
		t.Errorf("NextPostAt = %v, want %v", slow.NextPostAt, want)
	}
	if n := f.messageCount(t, room); n != 1 {
		t.Errorf("the refused post stored a message: %d in the channel", n)
	}
	if _, err := chat.PostMessage(chat.PostMessageParams{
		Ctx: context.Background(), Database: f.database, Principal: f.as("carol"),
		ChannelID: room, KeyVersion: 1, Ciphertext: sealedMessage('c', 'c'), RootID: first.Message.ID,
	}); !errors.Is(err, chat.ErrSlowMode) {
		t.Errorf("carol's reply = %v, want ErrSlowMode", err)
	}

	retry, err := chat.PostMessage(chat.PostMessageParams{
		Ctx: context.Background(), Database: f.database, Principal: f.as("carol"),
		ChannelID: room, KeyVersion: 1, Ciphertext: sealedMessage('d', 'd'), ClientMessageID: "first",
	})
	if err != nil || !retry.Repeated || retry.Message.ID != first.Message.ID {
		t.Errorf("carol's retry = %+v, %v; want message %d back", retry, err, first.Message.ID)
	}

	listed, _ := f.listed(t, "carol", room)
	if listed.SlowModeSeconds != 60 || listed.SlowModeExempt || listed.NextPostAt == nil ||
		!listed.NextPostAt.Equal(slow.NextPostAt) {
		t.Errorf("carol's channel = slow %d, exempt %v, next %v; want 60, false, %v",
			listed.SlowModeSeconds, listed.SlowModeExempt, listed.NextPostAt, slow.NextPostAt)
	}

	f.backdate(t, first.Message.ID, 61)
	if _, err := f.post("carol", room, sealedMessage('e', 'e')); err != nil {
		t.Errorf("carol posting after the window = %v", err)
	}
}

// TestSlowModeExemptsManagers checks admins and holders of manage_channel or
// delete_messages post as often as they like, and that the channel tells them
// so.
func TestSlowModeExemptsManagers(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	room := f.keyedRoom(t, "room")
	if _, err := f.setSlowMode("bob", room, 60); err != nil {
		t.Fatal(err)
	}
	moderator := chat.PermReadMessages | chat.PermSendMessages | chat.PermDeleteMessages
	if err := f.set(t, "bob", room, f.users["carol"], 0, moderator); err != nil {
		t.Fatal(err)
	}
	for _, as := range []string{"bob", "carol"} {
		for i, fill := range []byte{'1', '2'} {
			if _, err := f.post(as, room, sealedMessage(fill+byte(len(as)), fill)); err != nil {
				t.Errorf("%s's post %d = %v", as, i+1, err)
			}
		}
		if listed, _ := f.listed(t, as, room); !listed.SlowModeExempt || listed.NextPostAt != nil {
			t.Errorf("%s's channel = exempt %v, next %v; want exempt", as, listed.SlowModeExempt, listed.NextPostAt)
		}
	}
}

// TestUpdateChannelSlowMode checks only a manager sets slow mode, within 0 to
// MaxSlowModeSeconds, and that 0 turns it off.
func TestUpdateChannelSlowMode(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	room := f.keyedRoom(t, "room")
	for _, seconds := range []int64{-1, chat.MaxSlowModeSeconds + 1} {
		if _, err := f.setSlowMode("bob", room, seconds); !errors.Is(err, chat.ErrInvalidSlowMode) {
			t.Errorf("slow mode %d = %v, want ErrInvalidSlowMode", seconds, err)
		}
	}
	if _, err := f.setSlowMode("carol", room, 10); !errors.Is(err, chat.ErrForbidden) {
		t.Errorf("carol setting slow mode = %v, want ErrForbidden", err)
	}
	set, err := f.setSlowMode("bob", room, chat.MaxSlowModeSeconds)
	if err != nil || set.Channel.SlowModeSeconds != chat.MaxSlowModeSeconds || set.Channel.Name != "room" {
		t.Fatalf("bob setting slow mode = %+v, %v", set.Channel, err)
	}
	if _, err := f.post("carol", room, sealedMessage('a', 'a')); err != nil {
		t.Fatal(err)
	}
	if _, err := f.post("carol", room, sealedMessage('b', 'b')); !errors.Is(err, chat.ErrSlowMode) {
		t.Fatalf("carol's second post = %v, want ErrSlowMode", err)
	}
	if _, err := f.setSlowMode("bob", room, 0); err != nil {
		t.Fatal(err)
	}
	if _, err := f.post("carol", room, sealedMessage('b', 'b')); err != nil {
		t.Errorf("carol's post with slow mode off = %v", err)
	}
	if listed, _ := f.listed(t, "carol", room); listed.SlowModeSeconds != 0 || listed.NextPostAt != nil {
		t.Errorf("carol's channel = slow %d, next %v; want off", listed.SlowModeSeconds, listed.NextPostAt)
	}
}

// TestChatTyping_Ephemeral sends typing from senders alone, to the other
// readers alone, stores nothing, and is rate-limited (#2426).
func TestChatTyping_Ephemeral(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	roomID, room := roomWithKey(t, h)
	typing := room + "/typing"
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], viewer...), nil)
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["dave"], "manage_members"), nil)
	h.drain()

	heard := func() []eventbus.ChatTyping {
		var got []eventbus.ChatTyping
		for _, evt := range h.drain() {
			if data, ok := evt.Data.(eventbus.ChatTyping); ok && evt.Kind == eventbus.EventChatTyping {
				got = append(got, data)
			}
		}
		return got
	}

	h.expect(t, http.StatusNoContent, http.MethodPost, typing, "bob", "", nil)
	got := heard()
	if len(got) != 1 || got[0].ChannelID != roomID || got[0].UserID != h.users["bob"] {
		t.Fatalf("heard = %+v", got)
	}
	// carol reads; bob typed, and dave and admin don't read.
	if audience := got[0].Audience; !slices.Equal(audience, []int64{h.users["carol"]}) {
		t.Errorf("audience = %v, want carol alone", audience)
	}

	// A reader without send_messages can't type, a non-reader can't see it.
	h.expect(t, http.StatusForbidden, http.MethodPost, typing, "carol", "", nil)
	for _, as := range []string{"admin", "dave"} {
		h.expect(t, http.StatusNotFound, http.MethodPost, typing, as, "", nil)
	}
	if got := heard(); len(got) != 0 {
		t.Errorf("refused typing was heard: %+v", got)
	}

	// Nothing is stored: the channel has no messages after it.
	var page struct {
		Messages []any `json:"messages"`
	}
	h.expect(t, http.StatusOK, http.MethodGet, room+"/messages?after=0", "bob", "", &page)
	if len(page.Messages) != 0 {
		t.Errorf("messages = %v", page.Messages)
	}

	// The chat limiter on Dependencies bounds it per account.
	h.setRateLimiter(ratelimitutil.NewWithRate(0, 2))
	for range 2 {
		h.expect(t, http.StatusNoContent, http.MethodPost, typing, "bob", "", nil)
	}
	h.expect(t, http.StatusTooManyRequests, http.MethodPost, typing, "bob", "", nil)
	if got := heard(); len(got) != 2 {
		t.Errorf("heard %d, want the 2 the limiter let through", len(got))
	}
}

// presenceGrace is the harness tracker's grace period: long enough that a
// reconnect right after a close lands inside it, short enough to wait out.
const presenceGrace = 40 * time.Millisecond

// presenceHeard drains the bus and returns the chat_presence_changed events
// it held, in order.
func (h harness) presenceHeard() []eventbus.ChatPresenceChanged {
	var got []eventbus.ChatPresenceChanged
	for _, evt := range h.drain() {
		if data, ok := evt.Data.(eventbus.ChatPresenceChanged); ok && evt.Kind == eventbus.EventChatPresenceChanged {
			got = append(got, data)
		}
	}
	return got
}

// online asks GET /chat/presence as as.
func (h harness) online(t *testing.T, as string) []int64 {
	t.Helper()
	var result chat.PresenceResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/presence", as, "", &result)
	return result.UserIDs
}

// TestChatPresence_SharedChatsOnly shows an account online only to the
// accounts it shares a channel or direct message with, never through an
// anonymous channel and never to an admin who reads none of them, and keeps
// it online through a reconnect inside the grace period (#4636).
func TestChatPresence_SharedChatsOnly(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	// general reaches everyone, so take everyone out of it for this test
	// alone: the routes refuse to.
	if _, err := h.database.Db.Exec(`DELETE FROM chat_channel_members WHERE channel_id IN (SELECT id FROM chat_channels WHERE is_default = 1)`); err != nil {
		t.Fatal(err)
	}
	bob, carol, dave := h.users["bob"], h.users["carol"], h.users["dave"]
	var room chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"room"}`, &room)
	path := "/chat/channels/" + strconv.FormatInt(room.ID, 10)
	h.expect(t, http.StatusOK, http.MethodPut, path+"/members", "bob", userBody(carol, viewer...), nil)
	// dave manages members without reading: no reader, no presence.
	h.expect(t, http.StatusOK, http.MethodPut, path+"/members", "bob", userBody(dave, "manage_members"), nil)
	// dave and bob share only an anonymous channel.
	var masks chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"masks","anonymous":true}`, &masks)
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/channels/"+strconv.FormatInt(masks.ID, 10)+"/members", "bob", userBody(dave, viewer...), nil)
	h.drain()

	release := h.presence.Connect(bob)
	got := h.presenceHeard()
	if len(got) != 1 || got[0].UserID != bob || !got[0].Online || !slices.Equal(got[0].Audience, []int64{carol}) {
		t.Fatalf("bob online heard %+v, want one event to carol alone", got)
	}
	if ids := h.online(t, "carol"); !slices.Equal(ids, []int64{bob}) {
		t.Errorf("carol sees %v online, want bob", ids)
	}
	for _, as := range []string{"dave", "admin", "bob"} {
		if ids := h.online(t, as); len(ids) != 0 {
			t.Errorf("%s sees %v online, want no one", as, ids)
		}
	}

	// dave shares nothing readable with anyone: coming online tells no one.
	releaseDave := h.presence.Connect(dave)
	defer releaseDave()
	if got := h.presenceHeard(); len(got) != 0 {
		t.Errorf("dave online heard %+v, want nothing", got)
	}
	if ids := h.online(t, "carol"); !slices.Equal(ids, []int64{bob}) {
		t.Errorf("carol sees %v online, want bob alone", ids)
	}

	// A second session and a reconnect inside the grace period say nothing.
	second := h.presence.Connect(bob)
	release()
	second()
	release = h.presence.Connect(bob)
	time.Sleep(2 * presenceGrace)
	if got := h.presenceHeard(); len(got) != 0 {
		t.Errorf("a reconnect inside the grace period was heard: %+v", got)
	}
	if ids := h.online(t, "carol"); !slices.Equal(ids, []int64{bob}) {
		t.Errorf("carol sees %v online after a reconnect, want bob", ids)
	}

	// Closing the last session clears it once the grace period is over.
	release()
	if ids := h.online(t, "carol"); !slices.Equal(ids, []int64{bob}) {
		t.Errorf("carol sees %v online inside the grace period, want bob", ids)
	}
	// The event follows the tracker by a lookup, so wait for the event.
	got = nil
	testkit.Eventually(t, 5*time.Second, func() bool {
		got = h.presenceHeard()
		return len(got) > 0
	})
	if len(got) != 1 || got[0].UserID != bob || got[0].Online || !slices.Equal(got[0].Audience, []int64{carol}) {
		t.Errorf("bob offline heard %+v, want one event to carol alone", got)
	}
	if ids := h.online(t, "carol"); len(ids) != 0 {
		t.Errorf("carol sees %v online after the grace period, want no one", ids)
	}

	// A direct message shares presence like a channel.
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", "bob", keysBody('b', false), nil)
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", "dave", keysBody('d', false), nil)
	code, body := h.do(t, http.MethodPost, "/chat/dms", "bob", `{"userIds":[`+strconv.FormatInt(dave, 10)+`]}`)
	if code != http.StatusOK && code != http.StatusCreated {
		t.Fatalf("open dm = %d %s", code, body)
	}
	if ids := h.online(t, "bob"); !slices.Equal(ids, []int64{dave}) {
		t.Errorf("bob sees %v online, want dave through their direct message", ids)
	}
}
