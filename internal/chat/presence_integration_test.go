package chat_test

import (
	"net/http"
	"slices"
	"strconv"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

// presenceGrace is the harness tracker's grace period: long enough that a
// reconnect right after a close lands inside it, short enough to wait out.
const presenceGrace = 200 * time.Millisecond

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
	deadline := time.Now().Add(5 * time.Second)
	for got = nil; len(got) == 0; got = h.presenceHeard() {
		if time.Now().After(deadline) {
			t.Fatal("bob never went offline")
		}
		time.Sleep(presenceGrace / 4)
	}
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
