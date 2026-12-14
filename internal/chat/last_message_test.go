package chat_test

import (
	"context"
	"testing"

	"github.com/autobutler-org/quark/internal/chat"
)

// lastMessage is the newest message id a channel's listing names for an
// account, 0 when it names none, and fails when the time is missing or
// stray.
func (f fixture) lastMessage(t *testing.T, as string, channelID int64) int64 {
	t.Helper()
	channel, ok := f.listed(t, as, channelID)
	if !ok {
		t.Fatalf("%s doesn't list channel %d", as, channelID)
	}
	if (channel.LastMessageID == 0) != (channel.LastMessageAt == nil) {
		t.Fatalf("%s's listing of %d: id %d with time %v", as, channelID, channel.LastMessageID, channel.LastMessageAt)
	}
	return channel.LastMessageID
}

// TestListChannelsNamesNewestMessage checks the channel list names each
// channel's newest live channel message (#4675): none before the first, a
// later post moves it, a side conversation's reply does not, a deletion
// moves it back, and a channel listed without read_messages names nothing.
func TestListChannelsNamesNewestMessage(t *testing.T) {
	f := newFixture(t)
	room := f.keyedRoom(t, "room")
	if got := f.lastMessage(t, "carol", room); got != 0 {
		t.Fatalf("an empty channel names message %d", got)
	}

	ids := f.postN(t, "bob", room, 'a', 2)
	for _, as := range []string{"bob", "carol"} {
		if got := f.lastMessage(t, as, room); got != ids[1] {
			t.Errorf("%s's newest = %d, want %d", as, got, ids[1])
		}
	}
	if channel, _ := f.listed(t, "carol", room); channel.LastMessageAt == nil || channel.LastMessageAt.IsZero() {
		t.Errorf("newest message time = %v", channel.LastMessageAt)
	}

	if _, err := f.reply("carol", room, ids[1], sealedMessage('r', 'r')); err != nil {
		t.Fatal(err)
	}
	if got := f.lastMessage(t, "carol", room); got != ids[1] {
		t.Errorf("after a reply, newest = %d, want the channel's %d", got, ids[1])
	}

	if _, err := chat.DeleteMessage(chat.DeleteMessageParams{
		Ctx: context.Background(), Database: f.database, EventBus: f.bus, Principal: f.as("bob"), MessageID: ids[1],
	}); err != nil {
		t.Fatal(err)
	}
	if got := f.lastMessage(t, "carol", room); got != ids[0] {
		t.Errorf("after deleting the newest, newest = %d, want %d", got, ids[0])
	}

	// The admin manages the channel without reading it.
	if got := f.lastMessage(t, "admin", room); got != 0 {
		t.Errorf("an admin without read_messages is told of message %d", got)
	}
}

// TestListChannelsNewestMessageHidesHistory checks a newcomer to a channel
// that hides its history (#4426) is named no message from before they
// joined, and is named the first one sealed for them.
func TestListChannelsNewestMessageHidesHistory(t *testing.T) {
	f := newFixture(t)
	room := f.keyedRoom(t, "room")
	f.publishKeys(t, "bob", "carol", "dave")
	before := f.postUnder(t, "bob", room, 1, 'a')
	if _, err := f.hideHistory("bob", room, true); err != nil {
		t.Fatal(err)
	}
	if err := f.set(t, "bob", room, f.users["dave"], 0, chat.PermReadMessages|chat.PermSendMessages); err != nil {
		t.Fatal(err)
	}
	if got := f.lastMessage(t, "dave", room); got != 0 {
		t.Errorf("dave is named message %d from before he joined", got)
	}
	if got := f.lastMessage(t, "carol", room); got != before {
		t.Errorf("carol's newest = %d, want %d", got, before)
	}

	if _, err := f.createVersion("dave", room, 2); err != nil {
		t.Fatal(err)
	}
	after := f.postUnder(t, "dave", room, 2, 'b')
	if got := f.lastMessage(t, "dave", room); got != after {
		t.Errorf("dave's newest = %d, want %d", got, after)
	}
}
