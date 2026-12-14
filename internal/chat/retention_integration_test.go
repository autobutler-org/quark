package chat_test

import (
	"net/http"
	"testing"

	"github.com/autobutler-org/quark/internal/chat"
)

// TestChatChannels_Retention sets auto-delete with PUT .../retention
// (#4361): a manager or an admin may, within 0 to 3650 days; a member
// without manage_channel gets 403 and someone outside the channel 404, and
// every member reads the period on the channel list.
func TestChatChannels_Retention(t *testing.T) {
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
