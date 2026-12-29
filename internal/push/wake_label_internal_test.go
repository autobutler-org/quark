package push

import (
	"testing"

	"github.com/autobutler-org/quark/internal/chat"
)

// TestWakeLabel checks a push reads as a sentence that says where the message
// is, and never credits one person with a message to a group.
func TestWakeLabel(t *testing.T) {
	const me = 1
	direct := func(ids ...int64) chat.Channel {
		names := map[int64]string{me: "me", 2: "ada", 3: "ben", 4: "cy"}
		ch := chat.Channel{Kind: chat.KindDirect}
		for _, id := range append([]int64{me}, ids...) {
			ch.Members = append(ch.Members, chat.MemberUser{ID: id, Username: names[id]})
		}
		return ch
	}
	for _, tc := range []struct {
		name    string
		channel chat.Channel
		unread  int64
		want    string
	}{
		{"one in a channel", chat.Channel{Name: "family"}, 1, "New message in #family"},
		{"several in a channel", chat.Channel{Name: "family"}, 3, "New messages in #family"},
		{"one from a person", direct(2), 1, "New message from Ada"},
		{"several from a person", direct(2), 2, "New messages from Ada"},
		{"two others", direct(3, 2), 1, "New message in your chat with Ada and ben"},
		{"three others", direct(4, 3, 2), 2, "New messages in your chat with Ada, ben, and cy"},
		{"nobody else left", direct(), 1, "New direct message"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := wakeLabel(&tc.channel, me, tc.unread, map[int64]string{2: "Ada"}); got != tc.want {
				t.Errorf("wakeLabel() = %q, want %q", got, tc.want)
			}
		})
	}
}
