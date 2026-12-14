package chat_test

import (
	"bytes"
	"net/http"
	"strconv"
	"testing"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

// savedIDs is the message ids on the account's saved list, most recently
// saved first.
func (h harness) savedIDs(t *testing.T, as string) []int64 {
	t.Helper()
	var result chat.ListSavedResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/saved", as, "", &result)
	ids := []int64{}
	for _, saved := range result.Saved {
		ids = append(ids, saved.Message.ID)
	}
	return ids
}

func savedPath(id int64) string {
	return "/chat/messages/" + strconv.FormatInt(id, 10) + "/saved"
}

// TestChatSaved_PrivateList saves as carol (#3562) and checks the list serves
// the ciphertext as the channel holds it, marks the message saved for carol
// alone, tells only her sessions, and is read by no one else, an admin
// included.
func TestChatSaved_PrivateList(t *testing.T) {
	h := newHarness(t)
	roomID, room := roomWithKey(t, h)
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], viewer...), nil)
	posted := make([]chat.Message, 2)
	for i, fill := range []byte{'1', '2'} {
		h.expect(t, http.StatusCreated, http.MethodPost, room+"/messages", "bob", messageBody(fill, 64, 1), &posted[i])
	}
	h.drain()

	h.expect(t, http.StatusNoContent, http.MethodPut, savedPath(posted[0].ID), "carol", "", nil)
	h.expect(t, http.StatusNoContent, http.MethodPut, savedPath(posted[1].ID), "carol", "", nil)
	var heard []eventbus.ChatSavedChanged
	for _, evt := range h.drain() {
		if data, ok := evt.Data.(eventbus.ChatSavedChanged); ok && evt.Kind == eventbus.EventChatSavedChanged {
			heard = append(heard, data)
		}
	}
	want := eventbus.ChatSavedChanged{MessageID: posted[0].ID, ChannelID: roomID, Saved: true, UserID: h.users["carol"]}
	if len(heard) != 2 || heard[0] != want {
		t.Errorf("events = %+v, want two, the first %+v", heard, want)
	}
	// Saving again changes nothing and says nothing.
	h.expect(t, http.StatusNoContent, http.MethodPut, savedPath(posted[0].ID), "carol", "", nil)
	if events := h.drain(); len(events) != 0 {
		t.Errorf("a repeated save published %+v", events)
	}

	var result chat.ListSavedResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/saved", "carol", "", &result)
	if len(result.Saved) != 2 || result.Saved[0].Message.ID != posted[1].ID || result.Saved[1].Message.ID != posted[0].ID {
		t.Fatalf("carol's list = %+v, want %d then %d", result.Saved, posted[1].ID, posted[0].ID)
	}
	if got := result.Saved[1].Message; !bytes.Equal(got.Ciphertext, posted[0].Ciphertext) || got.ChannelID != roomID {
		t.Errorf("saved message = %+v, want the channel's ciphertext", got)
	}

	var page chat.ListMessagesResult
	h.expect(t, http.StatusOK, http.MethodGet, room+"/messages", "carol", "", &page)
	if len(page.Messages) != 2 || !page.Messages[0].Saved || !page.Messages[1].Saved {
		t.Errorf("carol's page = %+v, want both saved", page.Messages)
	}
	var bobs chat.ListMessagesResult
	h.expect(t, http.StatusOK, http.MethodGet, room+"/messages", "bob", "", &bobs)
	if bobs.Messages[0].Saved || bobs.Messages[1].Saved {
		t.Errorf("bob's page shows carol's saves: %+v", bobs.Messages)
	}
	for _, as := range []string{"bob", "admin"} {
		if ids := h.savedIDs(t, as); len(ids) != 0 {
			t.Errorf("%s's list = %v, want empty", as, ids)
		}
	}

	// limit pages the list from the most recent save.
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/saved?limit=1", "carol", "", &result)
	if len(result.Saved) != 1 || result.NextBefore != result.Saved[0].ID {
		t.Fatalf("first page = %+v", result)
	}
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/saved?limit=1&before="+strconv.FormatInt(result.NextBefore, 10), "carol", "", &result)
	if len(result.Saved) != 1 || result.Saved[0].Message.ID != posted[0].ID {
		t.Errorf("second page = %+v, want %d", result, posted[0].ID)
	}

	h.expect(t, http.StatusNoContent, http.MethodDelete, savedPath(posted[1].ID), "carol", "", nil)
	if ids := h.savedIDs(t, "carol"); len(ids) != 1 || ids[0] != posted[0].ID {
		t.Errorf("after taking it off = %v, want [%d]", ids, posted[0].ID)
	}
}

// TestChatSaved_Refusals checks who can't save a message: a non-member, an
// admin outside the channel, and anyone naming a message that doesn't exist.
func TestChatSaved_Refusals(t *testing.T) {
	h := newHarness(t)
	_, room := roomWithKey(t, h)
	var posted chat.Message
	h.expect(t, http.StatusCreated, http.MethodPost, room+"/messages", "bob", messageBody('1', 64, 1), &posted)
	for _, as := range []string{"carol", "admin"} {
		h.expect(t, http.StatusNotFound, http.MethodPut, savedPath(posted.ID), as, "", nil)
	}
	h.expect(t, http.StatusNotFound, http.MethodPut, savedPath(999999), "bob", "", nil)
}

// TestChatSaved_LeavesTheList checks a message deleted for everyone and the
// saves of an account removed from the channel leave the list (#3562), and
// that they stay gone when the account is added back.
func TestChatSaved_LeavesTheList(t *testing.T) {
	h := newHarness(t)
	_, room := roomWithKey(t, h)
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], viewer...), nil)
	posted := make([]chat.Message, 2)
	for i, fill := range []byte{'1', '2'} {
		h.expect(t, http.StatusCreated, http.MethodPost, room+"/messages", "bob", messageBody(fill, 64, 1), &posted[i])
	}
	for _, as := range []string{"bob", "carol"} {
		for _, message := range posted {
			h.expect(t, http.StatusNoContent, http.MethodPut, savedPath(message.ID), as, "", nil)
		}
	}

	h.expect(t, http.StatusOK, http.MethodDelete, "/chat/messages/"+strconv.FormatInt(posted[1].ID, 10), "bob", "", nil)
	for _, as := range []string{"bob", "carol"} {
		if ids := h.savedIDs(t, as); len(ids) != 1 || ids[0] != posted[0].ID {
			t.Errorf("%s's list after the delete = %v, want [%d]", as, ids, posted[0].ID)
		}
	}
	h.expect(t, http.StatusNotFound, http.MethodPut, savedPath(posted[1].ID), "carol", "", nil)

	h.expect(t, http.StatusOK, http.MethodDelete, room+"/members", "bob", userBody(h.users["carol"]), nil)
	if ids := h.savedIDs(t, "carol"); len(ids) != 0 {
		t.Errorf("carol's list after leaving = %v, want empty", ids)
	}
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], viewer...), nil)
	if ids := h.savedIDs(t, "carol"); len(ids) != 0 {
		t.Errorf("carol's list after rejoining = %v, want empty", ids)
	}
	if ids := h.savedIDs(t, "bob"); len(ids) != 1 {
		t.Errorf("bob's list = %v, want his save kept", ids)
	}
}
