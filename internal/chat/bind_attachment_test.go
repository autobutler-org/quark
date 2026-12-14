package chat_test

import (
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

func messageWithAttachments(fill byte, n int, ids []string) string {
	parts := make([]string, len(ids))
	for i, id := range ids {
		parts[i] = `"` + id + `"`
	}
	return `{"keyVersion":1,"ciphertext":"` + b64(fill, n) + `","attachmentIds":[` + strings.Join(parts, ",") + `]}`
}

// TestAttachment_BindAndDelete binds an uploaded file to a message, lets
// another reader fetch it, and removes the file when the message is deleted.
func TestAttachment_BindAndDelete(t *testing.T) {
	h := newHarness(t)
	dataDir := storageutil.GetDataDir()
	t.Cleanup(func() { _ = os.RemoveAll(filepath.Join(dataDir, "chat-attachments")) })

	roomID, room := roomWithKey(t, h)
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], viewer...), nil)
	id := strings.Repeat("c", 64)
	attachment := room + "/attachments/" + id
	h.expect(t, http.StatusCreated, http.MethodPut, attachment, "bob", "hello", nil)
	h.expect(t, http.StatusNotFound, http.MethodGet, attachment, "carol", "", nil)

	var posted chat.Message
	h.expect(t, http.StatusCreated, http.MethodPost, room+"/messages", "bob", messageWithAttachments('a', 40, []string{id}), &posted)
	code, got := h.do(t, http.MethodGet, attachment, "carol", "")
	if code != http.StatusOK || got != "hello" {
		t.Fatalf("bound get = %d %q, want 200 hello", code, got)
	}

	file, err := chat.AttachmentPath(dataDir, roomID, id)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(file); err != nil {
		t.Fatalf("attachment file: %v", err)
	}
	h.expect(t, http.StatusOK, http.MethodDelete, "/chat/messages/"+strconv.FormatInt(posted.ID, 10), "bob", "", nil)
	if _, err := os.Stat(file); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("file after message delete: %v", err)
	}

	var page chat.ListMessagesResult
	h.expect(t, http.StatusOK, http.MethodGet, room+"/messages", "bob", "", &page)
	before := ids(page)
	unknown := strings.Repeat("d", 64)
	code, got = h.do(t, http.MethodPost, room+"/messages", "bob", messageWithAttachments('b', 40, []string{unknown}))
	if code != http.StatusNotFound || !strings.Contains(got, "no attachment has that id") {
		t.Fatalf("unknown attachment = %d %s, want 404", code, got)
	}
	h.expect(t, http.StatusOK, http.MethodGet, room+"/messages", "bob", "", &page)
	if got := ids(page); len(got) != len(before) || got[0] != before[0] {
		t.Fatalf("messages after unknown attachment = %v, want %v", got, before)
	}

	many := make([]string, 11)
	for i := range many {
		many[i] = strings.Repeat(string("0123456789abcdef"[i]), 64)
	}
	code, got = h.do(t, http.MethodPost, room+"/messages", "bob", messageWithAttachments('e', 40, many))
	if code != http.StatusBadRequest || !strings.Contains(got, "at most 10") {
		t.Fatalf("11 attachments = %d %s, want 400", code, got)
	}
	h.expect(t, http.StatusOK, http.MethodGet, room+"/messages", "bob", "", &page)
	if got := ids(page); len(got) != len(before) {
		t.Fatalf("messages after 11 ids = %v, want %v", got, before)
	}
}

// TestAttachment_AccessControlRotationCrossChannelAndRetry covers non-reader
// denial on GET and Range requests, clientMessageId retry idempotency, refusal
// of cross-channel attachment binding, and denial after member removal and
// channel key rotation (#3480).
func TestAttachment_AccessControlRotationCrossChannelAndRetry(t *testing.T) {
	h := newHarness(t)
	dataDir := storageutil.GetDataDir()
	t.Cleanup(func() { _ = os.RemoveAll(filepath.Join(dataDir, "chat-attachments")) })

	roomID, room := roomWithKey(t, h)
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", "carol", keysBody('c', false), nil)
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], member...), nil)
	h.expect(t, http.StatusOK, http.MethodPost, room+"/keys/grants", "bob",
		`{"grants":[`+grantBody('b', roomID, 1, h.users["carol"], 'x')+`]}`, nil)
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["dave"], "manage_members"), nil)

	var other chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"other"}`, &other)
	otherRoom := "/chat/channels/" + strconv.FormatInt(other.ID, 10)
	h.expect(t, http.StatusOK, http.MethodPost, otherRoom+"/keys", "bob", createKeyBody('b', other.ID, 1, h.users["bob"]), nil)

	id1 := strings.Repeat("1", 64)
	att1 := room + "/attachments/" + id1
	h.expect(t, http.StatusCreated, http.MethodPut, att1, "bob", "sealed-blob-1", nil)
	var first chat.Message
	post1 := `{"keyVersion":1,"ciphertext":"` + b64('a', 40) + `","clientMessageId":"attach-retry-1","attachmentIds":["` + id1 + `"]}`
	h.expect(t, http.StatusCreated, http.MethodPost, room+"/messages", "bob", post1, &first)

	getRange := func(as, path string, wantCode int) string {
		t.Helper()
		req, err := http.NewRequest(http.MethodGet, h.srv.URL+"/api/v0"+path+"?as="+as, nil)
		if err != nil {
			t.Fatal(err)
		}
		req.Header.Set("Range", "bytes=0-5")
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		body, err := io.ReadAll(resp.Body)
		if err != nil {
			t.Fatal(err)
		}
		if resp.StatusCode != wantCode {
			t.Fatalf("Range GET %s as %s = %d %s, want %d", path, as, resp.StatusCode, body, wantCode)
		}
		return string(body)
	}

	// Non-member admin and non-reader dave cannot read or Range-fetch the bound attachment.
	for _, as := range []string{"admin", "dave"} {
		h.expect(t, http.StatusNotFound, http.MethodGet, att1, as, "", nil)
		getRange(as, att1, http.StatusNotFound)
	}
	if code, body := h.do(t, http.MethodGet, att1, "carol", ""); code != http.StatusOK || body != "sealed-blob-1" {
		t.Fatalf("carol GET bound attachment = (%d, %q), want (200, sealed-blob-1)", code, body)
	}
	if got := getRange("carol", att1, http.StatusPartialContent); got != "sealed" {
		t.Fatalf("carol Range GET = %q, want sealed", got)
	}

	// Retrying the same clientMessageId under a fresh nonce returns the existing message.
	var retried chat.Message
	retryPost := `{"keyVersion":1,"ciphertext":"` + b64('b', 40) + `","clientMessageId":"attach-retry-1","attachmentIds":["` + id1 + `"]}`
	h.expect(t, http.StatusOK, http.MethodPost, room+"/messages", "bob", retryPost, &retried)
	if retried.ID != first.ID {
		t.Fatalf("retried ID = %d, want %d", retried.ID, first.ID)
	}

	// An attachment uploaded to room cannot be bound to another channel.
	idCross := strings.Repeat("2", 64)
	h.expect(t, http.StatusCreated, http.MethodPut, room+"/attachments/"+idCross, "bob", "cross", nil)
	code, body := h.do(t, http.MethodPost, otherRoom+"/messages", "bob", messageWithAttachments('c', 40, []string{idCross}))
	if code != http.StatusNotFound || !strings.Contains(body, "no attachment has that id") {
		t.Fatalf("cross-channel bind = (%d, %q), want 404", code, body)
	}
	var otherPage chat.ListMessagesResult
	h.expect(t, http.StatusOK, http.MethodGet, otherRoom+"/messages", "bob", "", &otherPage)
	if len(otherPage.Messages) != 0 {
		t.Fatalf("other channel messages = %+v, want empty", otherPage.Messages)
	}

	// Removing carol and rotating the key denies carol access to both prior and new attachments.
	h.expect(t, http.StatusOK, http.MethodDelete, room+"/members", "bob", userBody(h.users["carol"]), nil)
	h.expect(t, http.StatusOK, http.MethodPost, room+"/keys", "bob", createKeyBody('b', roomID, 2, h.users["bob"]), nil)
	id2 := strings.Repeat("3", 64)
	att2 := room + "/attachments/" + id2
	h.expect(t, http.StatusCreated, http.MethodPut, att2, "bob", "rotated-blob", nil)
	post2 := `{"keyVersion":2,"ciphertext":"` + b64('d', 40) + `","attachmentIds":["` + id2 + `"]}`
	h.expect(t, http.StatusCreated, http.MethodPost, room+"/messages", "bob", post2, nil)

	h.expect(t, http.StatusNotFound, http.MethodGet, att1, "carol", "", nil)
	h.expect(t, http.StatusNotFound, http.MethodGet, att2, "carol", "", nil)
	h.expect(t, http.StatusNotFound, http.MethodPut, room+"/attachments/"+strings.Repeat("4", 64), "carol", "nope", nil)
	if code, got := h.do(t, http.MethodGet, att2, "bob", ""); code != http.StatusOK || got != "rotated-blob" {
		t.Fatalf("bob GET rotated attachment = (%d, %q), want (200, rotated-blob)", code, got)
	}
}
