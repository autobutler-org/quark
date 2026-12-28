package chat_test

import (
	"bytes"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

func pinBody(messageID int64) string {
	return `{"messageId":` + strconv.FormatInt(messageID, 10) + `}`
}

func unpinPath(room string, messageID int64) string {
	return room + "/pins/" + strconv.FormatInt(messageID, 10)
}

func (h harness) drainPinEvents() []eventbus.ChatPinsChanged {
	var heard []eventbus.ChatPinsChanged
	for _, evt := range h.drain() {
		if data, ok := evt.Data.(eventbus.ChatPinsChanged); ok && evt.Kind == eventbus.EventChatPinsChanged {
			heard = append(heard, data)
		}
	}
	return heard
}

// TestPin_LifecycleAndIdempotency pins, lists most-recently-pinned first with
// sealed ciphertext and pinner attribution, checks idempotent re-pin and
// re-unpin, and verifies event audience scoping (#5497).
func TestPin_LifecycleAndIdempotency(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	roomID, room := roomWithKey(t, h)
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], member...), nil)
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["dave"], "manage_members"), nil)

	posted := make([]chat.Message, 2)
	for i, fill := range []byte{'1', '2'} {
		h.expect(t, http.StatusCreated, http.MethodPost, room+"/messages", "bob", messageBody(fill, 64, 1), &posted[i])
	}
	h.drain()

	var firstPin, secondPin chat.PinnedMessage
	h.expect(t, http.StatusOK, http.MethodPost, room+"/pins", "bob", pinBody(posted[0].ID), &firstPin)
	h.expect(t, http.StatusOK, http.MethodPost, room+"/pins", "carol", pinBody(posted[1].ID), &secondPin)

	if firstPin.PinnedBy != h.users["bob"] || firstPin.PinnedByName != "bob" || !firstPin.Message.Pinned {
		t.Errorf("first pin = %+v, want bob", firstPin)
	}
	if secondPin.PinnedBy != h.users["carol"] || secondPin.PinnedByName != "carol" {
		t.Errorf("second pin = %+v, want carol", secondPin)
	}

	heard := h.drainPinEvents()
	if len(heard) != 2 ||
		heard[0].ChannelID != roomID || heard[0].MessageID != posted[0].ID || !heard[0].Pinned ||
		heard[1].ChannelID != roomID || heard[1].MessageID != posted[1].ID || !heard[1].Pinned {
		t.Fatalf("pin events = %+v", heard)
	}
	for _, id := range heard[0].Audience {
		if id == h.users["admin"] || id == h.users["dave"] {
			t.Errorf("non-reader in pin event audience: %v", heard[0].Audience)
		}
	}

	// Re-pinning an already-pinned message is idempotent and emits nothing.
	var repinned chat.PinnedMessage
	h.expect(t, http.StatusOK, http.MethodPost, room+"/pins", "carol", pinBody(posted[0].ID), &repinned)
	if !repinned.PinnedAt.Equal(firstPin.PinnedAt) || repinned.PinnedBy != h.users["bob"] {
		t.Errorf("re-pin altered original pin metadata: got %+v, want %+v", repinned, firstPin)
	}
	if extra := h.drainPinEvents(); len(extra) != 0 {
		t.Errorf("idempotent re-pin emitted %+v", extra)
	}

	var listed chat.ListPinsResult
	h.expect(t, http.StatusOK, http.MethodGet, room+"/pins", "carol", "", &listed)
	if listed.MaxPins != chat.MaxPinsPerChannel {
		t.Errorf("maxPins = %d, want %d", listed.MaxPins, chat.MaxPinsPerChannel)
	}
	wantOrder := []int64{posted[1].ID, posted[0].ID}
	if !slices.Equal(listed.PinnedMessageIDs, wantOrder) || len(listed.Pins) != 2 {
		t.Fatalf("listed pins = %+v, want order %v", listed, wantOrder)
	}
	if !bytes.Equal(listed.Pins[1].Message.Ciphertext, posted[0].Ciphertext) {
		t.Errorf("pin ciphertext mismatch: got %x, want %x", listed.Pins[1].Message.Ciphertext, posted[0].Ciphertext)
	}

	var page chat.ListMessagesResult
	h.expect(t, http.StatusOK, http.MethodGet, room+"/messages", "carol", "", &page)
	if len(page.Messages) != 2 || !page.Messages[0].Pinned || !page.Messages[1].Pinned {
		t.Errorf("channel page pinned flags = %+v, want both pinned", page.Messages)
	}

	// Unpinning removes the pin and emits chat_pins_changed; a second unpin is a quiet 204.
	h.expect(t, http.StatusNoContent, http.MethodDelete, unpinPath(room, posted[1].ID), "bob", "", nil)
	unpinEvents := h.drainPinEvents()
	if len(unpinEvents) != 1 || unpinEvents[0].MessageID != posted[1].ID || unpinEvents[0].Pinned {
		t.Errorf("unpin events = %+v", unpinEvents)
	}
	h.expect(t, http.StatusNoContent, http.MethodDelete, unpinPath(room, posted[1].ID), "bob", "", nil)
	if extra := h.drainPinEvents(); len(extra) != 0 {
		t.Errorf("idempotent unpin emitted %+v", extra)
	}

	h.expect(t, http.StatusOK, http.MethodGet, room+"/pins", "carol", "", &listed)
	if !slices.Equal(listed.PinnedMessageIDs, []int64{posted[0].ID}) {
		t.Errorf("pins after unpin = %v, want [%d]", listed.PinnedMessageIDs, posted[0].ID)
	}
}

// TestPin_CapAndDeleteFreesSlot enforces the 25-pin per-channel cap with 409
// and verifies both unpinning and soft-deleting a pinned message free a slot
// and remove the deleted message from everyone's pin list (#5497).
func TestPin_CapAndDeleteFreesSlot(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	_, room := roomWithKey(t, h)

	posted := make([]chat.Message, chat.MaxPinsPerChannel+2)
	for i := range posted {
		// Distinct fill byte per message so nonce uniqueness is satisfied.
		h.expect(t, http.StatusCreated, http.MethodPost, room+"/messages", "bob", messageBody(byte(i+1), 64, 1), &posted[i])
	}

	for i := range chat.MaxPinsPerChannel {
		h.expect(t, http.StatusOK, http.MethodPost, room+"/pins", "bob", pinBody(posted[i].ID), nil)
	}

	// Re-pinning one already in the 25 succeeds even when full.
	h.expect(t, http.StatusOK, http.MethodPost, room+"/pins", "bob", pinBody(posted[0].ID), nil)

	// The 26th distinct pin is refused with 409 and plain-language copy.
	code, body := h.do(t, http.MethodPost, room+"/pins", "bob", pinBody(posted[chat.MaxPinsPerChannel].ID))
	if code != http.StatusConflict || !strings.Contains(body, "25 pinned messages") {
		t.Fatalf("26th pin = %d %s, want 409 naming the 25-pin cap", code, body)
	}

	// Unpinning one frees a slot so the 26th succeeds.
	h.expect(t, http.StatusNoContent, http.MethodDelete, unpinPath(room, posted[0].ID), "bob", "", nil)
	h.expect(t, http.StatusOK, http.MethodPost, room+"/pins", "bob", pinBody(posted[chat.MaxPinsPerChannel].ID), nil)

	// Soft-deleting a pinned message removes it from the pin list, emits
	// chat_pins_changed, and frees a slot for the 27th message.
	h.drain()
	deletedID := posted[1].ID
	h.expect(t, http.StatusOK, http.MethodDelete, "/chat/messages/"+strconv.FormatInt(deletedID, 10), "bob", "", nil)
	pinEvents := h.drainPinEvents()
	if len(pinEvents) != 1 || pinEvents[0].MessageID != deletedID || pinEvents[0].Pinned {
		t.Errorf("delete of pinned message emitted pin events %+v, want one unpin for %d", pinEvents, deletedID)
	}

	var listed chat.ListPinsResult
	h.expect(t, http.StatusOK, http.MethodGet, room+"/pins", "bob", "", &listed)
	if len(listed.Pins) != chat.MaxPinsPerChannel-1 || slices.Contains(listed.PinnedMessageIDs, deletedID) {
		t.Fatalf("after deleting pinned message, count = %d, ids = %v", len(listed.Pins), listed.PinnedMessageIDs)
	}
	h.expect(t, http.StatusNotFound, http.MethodPost, room+"/pins", "bob", pinBody(deletedID), nil)
	h.expect(t, http.StatusOK, http.MethodPost, room+"/pins", "bob", pinBody(posted[chat.MaxPinsPerChannel+1].ID), nil)
}

// TestPin_PermissionsAndRefusals checks read-only Viewer 403s, non-member and
// non-joined admin 404s, custom Moderator/Owner roles without send_messages,
// and cross-channel message refusals (#5497).
func TestPin_PermissionsAndRefusals(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	_, room := roomWithKey(t, h)

	var otherRoom chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"other"}`, &otherRoom)
	otherPath := "/chat/channels/" + strconv.FormatInt(otherRoom.ID, 10)
	h.expect(t, http.StatusOK, http.MethodPost, otherPath+"/keys", "bob", createKeyBody('b', otherRoom.ID, 1, h.users["bob"]), nil)

	var msg, otherMsg chat.Message
	h.expect(t, http.StatusCreated, http.MethodPost, room+"/messages", "bob", messageBody('a', 64, 1), &msg)
	h.expect(t, http.StatusCreated, http.MethodPost, otherPath+"/messages", "bob", messageBody('z', 64, 1), &otherMsg)

	// Viewer reads pins (200) but cannot pin or unpin (403).
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], viewer...), nil)
	h.expect(t, http.StatusOK, http.MethodGet, room+"/pins", "carol", "", nil)
	h.expect(t, http.StatusForbidden, http.MethodPost, room+"/pins", "carol", pinBody(msg.ID), nil)
	h.expect(t, http.StatusOK, http.MethodPost, room+"/pins", "bob", pinBody(msg.ID), nil)
	h.expect(t, http.StatusForbidden, http.MethodDelete, unpinPath(room, msg.ID), "carol", "", nil)

	// A reader with delete_messages (without send_messages) can unpin and pin.
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], "read_messages", "delete_messages"), nil)
	h.expect(t, http.StatusNoContent, http.MethodDelete, unpinPath(room, msg.ID), "carol", "", nil)
	h.expect(t, http.StatusOK, http.MethodPost, room+"/pins", "carol", pinBody(msg.ID), nil)

	// Non-member dave, non-joined admin, and delegated manager get 404 on all 3 routes.
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["dave"], "manage_channel"), nil)
	for _, as := range []string{"admin", "dave"} {
		h.expect(t, http.StatusNotFound, http.MethodGet, room+"/pins", as, "", nil)
		h.expect(t, http.StatusNotFound, http.MethodPost, room+"/pins", as, pinBody(msg.ID), nil)
		h.expect(t, http.StatusNotFound, http.MethodDelete, unpinPath(room, msg.ID), as, "", nil)
	}

	// Cross-channel and nonexistent message IDs return 404.
	h.expect(t, http.StatusNotFound, http.MethodPost, room+"/pins", "bob", pinBody(otherMsg.ID), nil)
	h.expect(t, http.StatusNotFound, http.MethodDelete, unpinPath(room, otherMsg.ID), "bob", "", nil)
	h.expect(t, http.StatusNotFound, http.MethodPost, room+"/pins", "bob", pinBody(999999), nil)
	h.expect(t, http.StatusBadRequest, http.MethodPost, room+"/pins", "bob", `{}`, nil)
}

// TestPin_LateJoinerAndAnonymous verifies that a late joiner on a normal
// channel receives the sealed pin entry (zero plaintext leaked; client opens
// once granted the channel key), hidden-history channels withhold pre-join
// pins, and anonymous channels serve pseudonyms and aliases for pinnedBy.
func TestPin_LateJoinerAndAnonymous(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	_, room := roomWithKey(t, h)

	var msg chat.Message
	h.expect(t, http.StatusCreated, http.MethodPost, room+"/messages", "bob", messageBody('k', 64, 1), &msg)
	h.expect(t, http.StatusOK, http.MethodPost, room+"/pins", "bob", pinBody(msg.ID), nil)

	// carol joins later with no key grant yet: she gets the sealed pin entry.
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], viewer...), nil)
	var carolPins chat.ListPinsResult
	h.expect(t, http.StatusOK, http.MethodGet, room+"/pins", "carol", "", &carolPins)
	if len(carolPins.Pins) != 1 || carolPins.Pins[0].Message.ID != msg.ID ||
		carolPins.Pins[0].Message.KeyVersion != 1 ||
		!bytes.Equal(carolPins.Pins[0].Message.Ciphertext, msg.Ciphertext) {
		t.Fatalf("late joiner pins = %+v, want sealed message under keyVersion 1", carolPins)
	}

	// Turn hideHistory on and add dave: dave is withheld pre-join pins.
	h.expect(t, http.StatusOK, http.MethodPatch, room, "bob", `{"hideHistory":true}`, nil)
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["dave"], member...), nil)
	var davePins chat.ListPinsResult
	h.expect(t, http.StatusOK, http.MethodGet, room+"/pins", "dave", "", &davePins)
	if len(davePins.Pins) != 0 {
		t.Errorf("hidden-history late joiner got pre-join pins: %+v", davePins.Pins)
	}
	// And dave cannot blindly pin or probe pre-join messages by id.
	h.expect(t, http.StatusNotFound, http.MethodPost, room+"/pins", "dave", pinBody(msg.ID), nil)

	// Anonymous channel serves pseudonym ID and alias on PinnedBy / PinnedByName.
	var anon chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"whispers","anonymous":true}`, &anon)
	anonPath := "/chat/channels/" + strconv.FormatInt(anon.ID, 10)
	h.expect(t, http.StatusOK, http.MethodPut, anonPath+"/keys/me", "bob", channelKeysBody('x'), nil)
	h.expect(t, http.StatusOK, http.MethodPost, anonPath+"/keys", "bob", createKeyBody('x', anon.ID, 1, anon.SelfID), nil)
	var anonMsg chat.Message
	h.expect(t, http.StatusCreated, http.MethodPost, anonPath+"/messages", "bob", messageBody('w', 64, 1), &anonMsg)
	var anonPin chat.PinnedMessage
	h.expect(t, http.StatusOK, http.MethodPost, anonPath+"/pins", "bob", pinBody(anonMsg.ID), &anonPin)
	if anonPin.PinnedBy >= 0 || anonPin.PinnedByName == "bob" || !strings.HasPrefix(anonPin.PinnedByName, "Anonymous ") {
		t.Errorf("anonymous pin leaked account: %+v", anonPin)
	}
}
