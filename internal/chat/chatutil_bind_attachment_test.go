package chat_test

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/chat"
)

func (f fixture) putAttachment(t *testing.T, as string, channelID int64, id, dir, body string) {
	t.Helper()
	_, err := chat.PutAttachment(chat.PutAttachmentParams{
		Ctx: context.Background(), Database: f.database, Principal: f.as(as),
		ChannelID: channelID, ID: id, DataDir: dir, Body: strings.NewReader(body),
	})
	if err != nil {
		t.Fatalf("put attachment %s: %v", id, err)
	}
}

func (f fixture) messageCount(t *testing.T, channelID int64) int {
	t.Helper()
	page, err := chat.ListMessages(chat.ListMessagesParams{
		Ctx: context.Background(), Database: f.database, Principal: f.as("bob"), ChannelID: channelID,
	})
	if err != nil {
		t.Fatal(err)
	}
	return len(page.Messages)
}

func (f fixture) postAttachments(as string, channelID int64, ciphertext []byte, clientMessageID string, ids []string) (chat.PostMessageResult, error) {
	return chat.PostMessage(chat.PostMessageParams{
		Ctx: context.Background(), Database: f.database, EventBus: f.bus, Principal: f.as(as),
		ChannelID: channelID, KeyVersion: 1, Ciphertext: ciphertext, ClientMessageID: clientMessageID,
		AttachmentIDs: ids,
	})
}

// TestPostMessageBindsAttachments covers attachment-binding edge cases not
// exercised by the HTTP integration test: bad ID format, retrying with another
// message's attachment, retrying a deleted tombstone, deleting without DataDir,
// and binding another user's upload.
func TestPostMessageBindsAttachments(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	room := f.keyedRoom(t, "room")
	dir := t.TempDir()
	id := strings.Repeat("ab", 32)
	other := strings.Repeat("cd", 32)
	f.putAttachment(t, "bob", room, id, dir, "hello")
	f.putAttachment(t, "bob", room, other, dir, "world")

	posted, err := f.postAttachments("bob", room, sealedMessage('n', 'a'), "send-1", []string{id})
	if err != nil || posted.Repeated {
		t.Fatalf("post = %+v, %v", posted, err)
	}
	before := f.messageCount(t, room)
	if _, err := f.postAttachments("bob", room, sealedMessage('t', 'f'), "", []string{"nope"}); !errors.Is(err, chat.ErrInvalidAttachment) {
		t.Fatalf("bad id: %v, want ErrInvalidAttachment", err)
	}
	if got := f.messageCount(t, room); got != before {
		t.Fatalf("failed post stored messages: %d, was %d", got, before)
	}

	if _, err := f.postAttachments("bob", room, sealedMessage('o', 'a'), "send-3", []string{other}); err != nil {
		t.Fatal(err)
	}
	if _, err := f.postAttachments("bob", room, sealedMessage('p', 'b'), "send-3", []string{id}); !errors.Is(err, chat.ErrAttachmentNotFound) {
		t.Fatalf("retry naming another message's attachment: %v, want ErrAttachmentNotFound", err)
	}

	if _, err := chat.DeleteMessage(chat.DeleteMessageParams{
		Ctx: context.Background(), Database: f.database, Principal: f.as("bob"), MessageID: posted.Message.ID, DataDir: dir,
	}); err != nil {
		t.Fatal(err)
	}
	deleted, err := f.postAttachments("bob", room, sealedMessage('u', 'z'), "send-1", []string{id})
	if err != nil || !deleted.Repeated || deleted.Message.ID != posted.Message.ID || deleted.Message.DeletedAt == nil {
		t.Fatalf("retry of deleted message = %+v, %v; want tombstone %d", deleted, err, posted.Message.ID)
	}

	kept := strings.Repeat("12", 32)
	f.putAttachment(t, "bob", room, kept, dir, "stay")
	keptMsg, err := f.postAttachments("bob", room, sealedMessage('k', 'a'), "", []string{kept})
	if err != nil {
		t.Fatal(err)
	}
	keptPath, err := chat.AttachmentPath(dir, room, kept)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := chat.DeleteMessage(chat.DeleteMessageParams{
		Ctx: context.Background(), Database: f.database, Principal: f.as("bob"), MessageID: keptMsg.Message.ID,
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(keptPath); err != nil {
		t.Fatalf("empty DataDir removed the file: %v", err)
	}
	if _, err := f.database.Queries.GetChatAttachment(context.Background(), kept); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("row after delete without DataDir: %v, want ErrNoRows", err)
	}

	if err := f.set(t, "bob", room, f.users["carol"], 0, chat.PermReadMessages|chat.PermSendMessages|chat.PermAttachFiles); err != nil {
		t.Fatal(err)
	}
	carolID := strings.Repeat("34", 32)
	f.putAttachment(t, "carol", room, carolID, dir, "nope")
	if _, err := f.postAttachments("bob", room, sealedMessage('v', 'a'), "", []string{carolID}); !errors.Is(err, chat.ErrAttachmentNotFound) {
		t.Fatalf("someone else's upload: %v, want ErrAttachmentNotFound", err)
	}
	if got := f.messageCount(t, room); got != before+2 {
		t.Fatalf("messages = %d, want %d", got, before+2)
	}
}
