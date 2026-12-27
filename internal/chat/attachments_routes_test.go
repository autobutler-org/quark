package chat_test

import (
	"context"
	"database/sql"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

func TestAttachmentSweepRemovesExpiredUnboundFiles(t *testing.T) {
	f := newFixture(t)
	dir := t.TempDir()
	channel := f.create(t, "bob", "drops")
	ctx := context.Background()
	stale := strings.Repeat("1", 64)
	fresh := strings.Repeat("2", 64)
	put := func(id, body string) {
		t.Helper()
		result, err := chat.PutAttachment(chat.PutAttachmentParams{
			Ctx: ctx, Database: f.database, Principal: f.as("bob"),
			ChannelID: channel.ID, ID: id, DataDir: dir, Body: strings.NewReader(body),
		})
		if err != nil || result.ByteSize != int64(len(body)) {
			t.Fatalf("PutAttachment(%s) = %+v, %v", id, result, err)
		}
	}
	put(stale, "old")
	if _, err := f.database.Db.ExecContext(ctx, `UPDATE chat_attachments SET created_at = $1 WHERE id = $2`, time.Now().Add(-25*time.Hour), stale); err != nil {
		t.Fatal(err)
	}
	put(fresh, "new")

	stalePath, err := chat.AttachmentPath(dir, channel.ID, stale)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(stalePath); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("expired file = %v, want it removed", err)
	}
	if _, err := f.database.Queries.GetChatAttachment(ctx, stale); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("expired row = %v, want it removed", err)
	}
	freshPath, err := chat.AttachmentPath(dir, channel.ID, fresh)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(freshPath); err != nil {
		t.Fatalf("fresh file: %v", err)
	}
}

func TestAttachment_PutGetAndDelete(t *testing.T) {
	h := newHarness(t)
	dataDir := storageutil.GetDataDir()
	t.Cleanup(func() { _ = os.RemoveAll(filepath.Join(dataDir, "chat-attachments")) })

	var listed chat.ListChannelsResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/channels", "bob", "", &listed)
	if len(listed.Channels) == 0 || listed.Channels[0].Name != "general" {
		t.Fatalf("channels = %+v", listed.Channels)
	}
	general := listed.Channels[0]
	id := strings.Repeat("0", 64)
	generalPath := "/chat/channels/" + strconv.FormatInt(general.ID, 10) + "/attachments/" + id

	var room chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"files"}`, &room)
	roomPath := "/chat/channels/" + strconv.FormatInt(room.ID, 10)
	h.expect(t, http.StatusOK, http.MethodPut, roomPath+"/members", "bob", userBody(h.users["carol"], viewer...), nil)
	// A custom set without attach_files is still a valid set. It just cannot upload.
	h.expect(t, http.StatusOK, http.MethodPut, roomPath+"/members", "bob", userBody(h.users["dave"], "read_messages", "send_messages"), nil)
	h.expect(t, http.StatusForbidden, http.MethodPut, roomPath+"/attachments/"+id, "carol", "hello", nil)
	h.expect(t, http.StatusForbidden, http.MethodPut, roomPath+"/attachments/"+id, "dave", "hello", nil)
	h.expect(t, http.StatusBadRequest, http.MethodPut, roomPath+"/attachments/not-an-id", "bob", "hello", nil)
	h.expect(t, http.StatusBadRequest, http.MethodPut, roomPath+"/attachments/"+strings.Repeat("g", 64), "bob", "hello", nil)
	h.expect(t, http.StatusBadRequest, http.MethodGet, roomPath+"/attachments/"+strings.Repeat(".", 64), "bob", "", nil)

	h.drain()
	var put chat.PutAttachmentResult
	h.expect(t, http.StatusCreated, http.MethodPut, generalPath, "bob", "hello", &put)
	if put.ID != id || put.ByteSize != 5 {
		t.Fatalf("put = %+v", put)
	}
	if got := h.drain(); len(got) != 0 {
		t.Errorf("upload published %d events, want none", len(got))
	}
	h.expect(t, http.StatusNotFound, http.MethodGet, generalPath, "carol", "", nil)
	h.expect(t, http.StatusNotFound, http.MethodGet, "/chat/channels/"+strconv.FormatInt(general.ID, 10)+"/attachments/"+strings.Repeat("ab", 32), "bob", "", nil)
	h.expect(t, http.StatusNotFound, http.MethodGet, roomPath+"/attachments/"+id, "bob", "", nil)

	code, body := h.do(t, http.MethodGet, generalPath, "bob", "")
	if code != http.StatusOK || body != "hello" {
		t.Fatalf("get = %d %q, want 200 hello", code, body)
	}
	req, err := http.NewRequest(http.MethodGet, h.srv.URL+"/api/v1"+generalPath+"?as=bob", nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Range", "bytes=1-2")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	ranged, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != http.StatusPartialContent || string(ranged) != "el" || len(ranged) != 2 {
		t.Fatalf("range = %d %q, want 206 el", resp.StatusCode, ranged)
	}
	if got := resp.Header.Get("Content-Type"); got != "application/octet-stream" {
		t.Errorf("Content-Type = %q", got)
	}
	if got := resp.Header.Get("Accept-Ranges"); got != "bytes" {
		t.Errorf("Accept-Ranges = %q", got)
	}
	if got := resp.Header.Get("Cache-Control"); got != "private, no-store" {
		t.Errorf("Cache-Control = %q", got)
	}
	h.expect(t, http.StatusConflict, http.MethodPut, generalPath, "bob", "again", nil)

	other := strings.Repeat("a", 64)
	h.expect(t, http.StatusCreated, http.MethodPut, roomPath+"/attachments/"+other, "bob", "world", nil)
	file, err := chat.AttachmentPath(dataDir, room.ID, other)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(file); err != nil {
		t.Fatalf("attachment file: %v", err)
	}
	h.expect(t, http.StatusNoContent, http.MethodDelete, roomPath, "bob", "", nil)
	if _, err := os.Stat(file); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("file after channel delete: %v", err)
	}
}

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
		req, err := http.NewRequest(http.MethodGet, h.srv.URL+"/api/v1"+path+"?as="+as, nil)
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
