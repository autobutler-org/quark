package v0_chat_test

import (
	"net/http"
	"strconv"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/chatutil"
)

// TestChatChannels_SlowMode sets slow mode with PATCH, which only a manager
// may and only within 0 to 21600 seconds, and then holds a member to one
// post a minute with 429 and Retry-After, while the manager posts freely
// (#4434).
func TestChatChannels_SlowMode(t *testing.T) {
	h := newHarness(t)
	_, room := roomWithKey(t, h)
	messages := room + "/messages"
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], member...), nil)

	h.expect(t, http.StatusBadRequest, http.MethodPatch, room, "bob", `{"slowModeSeconds":21601}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPatch, room, "bob", `{"slowModeSeconds":-1}`, nil)
	h.expect(t, http.StatusForbidden, http.MethodPatch, room, "carol", `{"slowModeSeconds":60}`, nil)
	var channel chatutil.Channel
	h.expect(t, http.StatusOK, http.MethodPatch, room, "bob", `{"slowModeSeconds":60}`, &channel)
	if channel.SlowModeSeconds != 60 || channel.Name != "room" || !channel.SlowModeExempt {
		t.Fatalf("channel = %+v, want slow mode 60 on room, bob exempt", channel)
	}

	h.expect(t, http.StatusCreated, http.MethodPost, messages, "carol", messageBody('a', 64, 1), nil)
	req, err := http.NewRequest(http.MethodPost, h.srv.URL+"/api/v0"+messages+"?as=carol", strings.NewReader(messageBody('b', 64, 1)))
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
