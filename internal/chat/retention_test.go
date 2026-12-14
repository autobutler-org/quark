package chat_test

import (
	"context"
	"errors"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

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
