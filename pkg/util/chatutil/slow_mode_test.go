package chatutil_test

import (
	"context"
	"errors"
	"fmt"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/util/chatutil"
)

func (f fixture) setSlowMode(as string, channelID, seconds int64) (chatutil.UpdateChannelResult, error) {
	return chatutil.UpdateChannel(chatutil.UpdateChannelParams{
		Ctx: context.Background(), Database: f.database, EventBus: f.bus, Principal: f.as(as),
		ChannelID: channelID, SlowModeSeconds: &seconds,
	})
}

// backdate moves a message's created_at seconds into the past.
func (f fixture) backdate(t *testing.T, messageID int64, seconds int) {
	t.Helper()
	if _, err := f.database.Db.Exec(
		`UPDATE chat_messages SET created_at = strftime('%Y-%m-%d %H:%M:%f', 'now', ?) WHERE id = ?`,
		fmt.Sprintf("-%d seconds", seconds), messageID,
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
	f := newFixture(t)
	room := f.keyedRoom(t, "room")
	if _, err := f.setSlowMode("bob", room, 60); err != nil {
		t.Fatal(err)
	}

	first, err := chatutil.PostMessage(chatutil.PostMessageParams{
		Ctx: context.Background(), Database: f.database, Principal: f.as("carol"),
		ChannelID: room, KeyVersion: 1, Ciphertext: sealedMessage('a', 'a'), ClientMessageID: "first",
	})
	if err != nil {
		t.Fatal(err)
	}

	_, err = f.post("carol", room, sealedMessage('b', 'b'))
	slow := new(chatutil.SlowModeError)
	if !errors.As(err, &slow) || !errors.Is(err, chatutil.ErrSlowMode) {
		t.Fatalf("carol's second post = %v, want a *SlowModeError", err)
	}
	if want := first.Message.CreatedAt.Add(time.Minute); !slow.NextPostAt.Equal(want) {
		t.Errorf("NextPostAt = %v, want %v", slow.NextPostAt, want)
	}
	if n := f.messageCount(t, room); n != 1 {
		t.Errorf("the refused post stored a message: %d in the channel", n)
	}
	if _, err := chatutil.PostMessage(chatutil.PostMessageParams{
		Ctx: context.Background(), Database: f.database, Principal: f.as("carol"),
		ChannelID: room, KeyVersion: 1, Ciphertext: sealedMessage('c', 'c'), RootID: first.Message.ID,
	}); !errors.Is(err, chatutil.ErrSlowMode) {
		t.Errorf("carol's reply = %v, want ErrSlowMode", err)
	}

	retry, err := chatutil.PostMessage(chatutil.PostMessageParams{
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
	f := newFixture(t)
	room := f.keyedRoom(t, "room")
	if _, err := f.setSlowMode("bob", room, 60); err != nil {
		t.Fatal(err)
	}
	moderator := chatutil.PermReadMessages | chatutil.PermSendMessages | chatutil.PermDeleteMessages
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
	f := newFixture(t)
	room := f.keyedRoom(t, "room")
	for _, seconds := range []int64{-1, chatutil.MaxSlowModeSeconds + 1} {
		if _, err := f.setSlowMode("bob", room, seconds); !errors.Is(err, chatutil.ErrInvalidSlowMode) {
			t.Errorf("slow mode %d = %v, want ErrInvalidSlowMode", seconds, err)
		}
	}
	if _, err := f.setSlowMode("carol", room, 10); !errors.Is(err, chatutil.ErrForbidden) {
		t.Errorf("carol setting slow mode = %v, want ErrForbidden", err)
	}
	set, err := f.setSlowMode("bob", room, chatutil.MaxSlowModeSeconds)
	if err != nil || set.Channel.SlowModeSeconds != chatutil.MaxSlowModeSeconds || set.Channel.Name != "room" {
		t.Fatalf("bob setting slow mode = %+v, %v", set.Channel, err)
	}
	if _, err := f.post("carol", room, sealedMessage('a', 'a')); err != nil {
		t.Fatal(err)
	}
	if _, err := f.post("carol", room, sealedMessage('b', 'b')); !errors.Is(err, chatutil.ErrSlowMode) {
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
