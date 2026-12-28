package chat_test

import (
	"bytes"
	"context"
	"errors"
	"net/http"
	"slices"
	"strconv"
	"testing"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

// reply posts ciphertext as a reply in rootID's side conversation.
func (f fixture) reply(as string, channelID, rootID int64, ciphertext []byte) (chat.PostMessageResult, error) {
	return chat.PostMessage(chat.PostMessageParams{
		Ctx: context.Background(), Database: f.database, EventBus: f.bus, Principal: f.as(as),
		ChannelID: channelID, KeyVersion: 1, Ciphertext: ciphertext, RootID: rootID,
	})
}

func (f fixture) replies(t *testing.T, as string, rootID int64) []int64 {
	t.Helper()
	page, err := chat.ListReplies(chat.ListRepliesParams{
		Ctx: context.Background(), Database: f.database, Principal: f.as(as), MessageID: rootID,
	})
	if err != nil {
		t.Fatalf("ListReplies(%d) as %s: %v", rootID, as, err)
	}
	return replyMessageIDs(page.Messages)
}

func replyMessageIDs(messages []chat.Message) []int64 {
	ids := make([]int64, 0, len(messages))
	for _, m := range messages {
		ids = append(ids, m.ID)
	}
	return ids
}

// TestReplyRefusals checks each reply chatutil turns down (#4345): a root
// that is missing or in another channel, a reply to a reply, and a poll.
func TestReplyRefusals(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	room := f.keyedRoom(t, "room")
	other := f.keyedRoom(t, "other")
	root, err := f.post("bob", room, sealedMessage('r', 'r'))
	if err != nil {
		t.Fatal(err)
	}
	elsewhere, err := f.post("bob", other, sealedMessage('e', 'e'))
	if err != nil {
		t.Fatal(err)
	}
	branch, err := f.reply("carol", room, root.Message.ID, sealedMessage('b', 'b'))
	if err != nil {
		t.Fatal(err)
	}

	if _, err := f.reply("bob", room, elsewhere.Message.ID, sealedMessage('x', '1')); !errors.Is(err, chat.ErrRootNotFound) {
		t.Errorf("a root in another channel: %v, want ErrRootNotFound", err)
	}
	if _, err := f.reply("bob", room, 999999, sealedMessage('x', '2')); !errors.Is(err, chat.ErrRootNotFound) {
		t.Errorf("a root that doesn't exist: %v, want ErrRootNotFound", err)
	}
	if _, err := f.reply("bob", room, branch.Message.ID, sealedMessage('x', '3')); !errors.Is(err, chat.ErrNestedReply) {
		t.Errorf("a reply to a reply: %v, want ErrNestedReply", err)
	}
	_, err = chat.PostMessage(chat.PostMessageParams{
		Ctx: context.Background(), Database: f.database, Principal: f.as("bob"),
		ChannelID: room, KeyVersion: 1, Ciphertext: sealedMessage('x', '4'), RootID: root.Message.ID,
		Poll: &chat.PollSettings{},
	})
	if !errors.Is(err, chat.ErrPollReply) {
		t.Errorf("a poll as a reply: %v, want ErrPollReply", err)
	}
	// dave reads nothing in room: the channel is what he can't see.
	if _, err := f.reply("dave", room, root.Message.ID, sealedMessage('x', '5')); !errors.Is(err, chat.ErrChannelNotFound) {
		t.Errorf("a reply from outside the channel: %v, want ErrChannelNotFound", err)
	}
	if got := f.replies(t, "bob", root.Message.ID); !slices.Equal(got, []int64{branch.Message.ID}) {
		t.Errorf("replies after the refusals = %v, want only %d", got, branch.Message.ID)
	}
}

// TestReplyUnderDeletedRoot posts into the side conversation of a deleted
// message and pages it: the tombstone keeps its branch (#4345).
func TestReplyUnderDeletedRoot(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	room := f.keyedRoom(t, "room")
	root, err := f.post("bob", room, sealedMessage('r', 'r'))
	if err != nil {
		t.Fatal(err)
	}
	first, err := f.reply("carol", room, root.Message.ID, sealedMessage('a', 'a'))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := chat.DeleteMessage(chat.DeleteMessageParams{
		Ctx: context.Background(), Database: f.database, Principal: f.as("bob"), MessageID: root.Message.ID,
	}); err != nil {
		t.Fatal(err)
	}
	second, err := f.reply("carol", room, root.Message.ID, sealedMessage('b', 'b'))
	if err != nil {
		t.Fatalf("a reply under a deleted root: %v", err)
	}
	if second.Message.RootID != root.Message.ID {
		t.Errorf("stored rootId = %d, want %d", second.Message.RootID, root.Message.ID)
	}
	if got := f.replies(t, "bob", root.Message.ID); !slices.Equal(got, []int64{first.Message.ID, second.Message.ID}) {
		t.Errorf("replies = %v, want %d and %d", got, first.Message.ID, second.Message.ID)
	}
}

// TestRepliesStayOutOfTheChannel checks the channel page and the unread count
// leave a side conversation's replies out, and that its own page and its
// access work like the channel's (#4345).
func TestRepliesStayOutOfTheChannel(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	f := newFixture(t)
	room := f.keyedRoom(t, "room")
	root, err := f.post("bob", room, sealedMessage('r', 'r'))
	if err != nil {
		t.Fatal(err)
	}
	var branch []int64
	for _, fill := range []byte{'1', '2', '3'} {
		r, err := f.reply("bob", room, root.Message.ID, sealedMessage(fill, fill))
		if err != nil {
			t.Fatal(err)
		}
		branch = append(branch, r.Message.ID)
	}

	page, err := chat.ListMessages(chat.ListMessagesParams{Ctx: ctx, Database: f.database, Principal: f.as("carol"), ChannelID: room})
	if err != nil {
		t.Fatal(err)
	}
	if got := replyMessageIDs(page.Messages); !slices.Equal(got, []int64{root.Message.ID}) {
		t.Errorf("channel page = %v, want only the root %d", got, root.Message.ID)
	}
	forward, err := chat.ListMessages(chat.ListMessagesParams{Ctx: ctx, Database: f.database, Principal: f.as("carol"), ChannelID: room, Forward: true})
	if err != nil {
		t.Fatal(err)
	}
	if got := replyMessageIDs(forward.Messages); !slices.Equal(got, []int64{root.Message.ID}) {
		t.Errorf("channel page forward = %v, want only the root %d", got, root.Message.ID)
	}

	channels, err := chat.ListChannels(chat.ListChannelsParams{Ctx: ctx, Database: f.database, Principal: f.as("carol")})
	if err != nil {
		t.Fatal(err)
	}
	for _, c := range channels.Channels {
		if c.ID == room && c.UnreadCount != 1 {
			t.Errorf("carol's unread count = %d, want 1: the root and none of its replies", c.UnreadCount)
		}
	}

	if got := f.replies(t, "carol", root.Message.ID); !slices.Equal(got, branch) {
		t.Errorf("replies = %v, want %v", got, branch)
	}
	older, err := chat.ListReplies(chat.ListRepliesParams{
		Ctx: ctx, Database: f.database, Principal: f.as("carol"), MessageID: root.Message.ID, Before: branch[2], Limit: 1,
	})
	if err != nil {
		t.Fatal(err)
	}
	if got := replyMessageIDs(older.Messages); !slices.Equal(got, branch[1:2]) {
		t.Errorf("replies before %d, limit 1 = %v, want %v", branch[2], got, branch[1:2])
	}
	newer, err := chat.ListReplies(chat.ListRepliesParams{
		Ctx: ctx, Database: f.database, Principal: f.as("carol"), MessageID: root.Message.ID, After: branch[0], Forward: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	if got := replyMessageIDs(newer.Messages); !slices.Equal(got, branch[1:]) {
		t.Errorf("replies after %d = %v, want %v", branch[0], got, branch[1:])
	}
	for _, as := range []string{"dave", "admin"} {
		if _, err := chat.ListReplies(chat.ListRepliesParams{
			Ctx: ctx, Database: f.database, Principal: f.as(as), MessageID: root.Message.ID,
		}); !errors.Is(err, chat.ErrMessageNotFound) {
			t.Errorf("ListReplies as %s: %v, want ErrMessageNotFound", as, err)
		}
	}
}

// TestReplyEventsCarryRoot checks chat_message_created, edited and deleted
// name a reply's root, so a client keeps it out of the channel (#4345).
func TestReplyEventsCarryRoot(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	f := newFixture(t)
	room := f.keyedRoom(t, "room")
	root, err := f.post("bob", room, sealedMessage('r', 'r'))
	if err != nil {
		t.Fatal(err)
	}
	events, unsubscribe := f.bus.Subscribe("reply-events-test")
	defer unsubscribe()

	reply, err := f.reply("bob", room, root.Message.ID, sealedMessage('a', 'a'))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := chat.EditMessage(chat.EditMessageParams{
		Ctx: ctx, Database: f.database, EventBus: f.bus, Principal: f.as("bob"),
		MessageID: reply.Message.ID, KeyVersion: 1, Ciphertext: sealedMessage('b', 'b'),
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := chat.DeleteMessage(chat.DeleteMessageParams{
		Ctx: ctx, Database: f.database, EventBus: f.bus, Principal: f.as("bob"), MessageID: reply.Message.ID,
	}); err != nil {
		t.Fatal(err)
	}
	for _, kind := range []eventbus.EventKind{eventbus.EventChatMessageCreated, eventbus.EventChatMessageEdited, eventbus.EventChatMessageDeleted} {
		evt := <-events
		if evt.Kind == eventbus.EventChatBranchChanged {
			evt = <-events // a post and a delete also send the root's branch (#4346)
		}
		changed, ok := evt.Data.(eventbus.ChatMessageChanged)
		if evt.Kind != kind || !ok || changed.MessageID != reply.Message.ID || changed.RootID != root.Message.ID {
			t.Errorf("event = %s %+v, want %s for %d under root %d", evt.Kind, evt.Data, kind, reply.Message.ID, root.Message.ID)
		}
	}
}

// TestRepliesInAnonymousChannel checks a side conversation in an anonymous
// channel (#2949) names its authors by pseudonym, on the post and on its
// page, as the channel's own messages do.
func TestRepliesInAnonymousChannel(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	f := newFixture(t)
	created, err := chat.CreateChannel(chat.CreateChannelParams{
		Ctx: ctx, Database: f.database, EventBus: f.bus, Principal: f.as("bob"), Name: "masks", Anonymous: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	room := created
	if err := f.set(t, "bob", room.ID, f.users["carol"], 0, chat.PresetMember); err != nil {
		t.Fatal(err)
	}
	if _, err := f.putChannelKeys("bob", room.ID, 'B'); err != nil {
		t.Fatal(err)
	}
	carol, err := f.putChannelKeys("carol", room.ID, 'C')
	if err != nil {
		t.Fatal(err)
	}
	own := anonGrant('B', room.ID, 1, room.SelfID, 9)
	if _, err := chat.CreateKeyVersion(chat.CreateKeyVersionParams{
		Ctx: ctx, Database: f.database, EventBus: f.bus, Principal: f.as("bob"), ChannelID: room.ID, Version: 1,
		SealedKey: own.SealedKey, Signature: own.Signature,
	}); err != nil {
		t.Fatal(err)
	}
	root, err := f.post("bob", room.ID, sealedMessage('r', 'r'))
	if err != nil {
		t.Fatal(err)
	}
	posted, err := f.reply("carol", room.ID, root.Message.ID, sealedMessage('a', 'a'))
	if err != nil {
		t.Fatal(err)
	}
	if posted.Message.AuthorID != carol.SelfID {
		t.Errorf("posted reply's authorId = %d, want carol's pseudonym %d", posted.Message.AuthorID, carol.SelfID)
	}
	page, err := chat.ListReplies(chat.ListRepliesParams{Ctx: ctx, Database: f.database, Principal: f.as("bob"), MessageID: root.Message.ID})
	if err != nil {
		t.Fatal(err)
	}
	if len(page.Messages) != 1 || page.Messages[0].AuthorID != carol.SelfID {
		t.Errorf("replies = %+v, want one by carol's pseudonym %d", page.Messages, carol.SelfID)
	}
	// The channel's list of side conversations (#4351) names its roots' authors the same way.
	branches, err := chat.ListBranches(chat.ListBranchesParams{Ctx: ctx, Database: f.database, Principal: f.as("carol"), ChannelID: room.ID})
	if err != nil {
		t.Fatal(err)
	}
	if len(branches.Messages) != 1 || branches.Messages[0].AuthorID != room.SelfID {
		t.Errorf("branches = %+v, want bob's root under his pseudonym %d", branches.Messages, room.SelfID)
	}
}

// replyBody is a post of n bytes of fill under key version 1, as a reply in
// rootID's side conversation, with extra JSON fields after it.
func replyBody(fill byte, rootID int64, extra string) string {
	return `{"keyVersion":1,"ciphertext":"` + b64(fill, 64) + `","rootId":` + strconv.FormatInt(rootID, 10) + extra + `}`
}

// TestChatReplies_PostAndPage posts into a side conversation over HTTP, pages
// it, keeps it out of the channel's page, and answers each refusal with its
// own status (#4345).
func TestChatReplies_PostAndPage(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	_, room := roomWithKey(t, h)
	messages := room + "/messages"
	var other chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"other"}`, &other)
	otherPath := "/chat/channels/" + strconv.FormatInt(other.ID, 10)
	h.expect(t, http.StatusOK, http.MethodPost, otherPath+"/keys", "bob", createKeyBody('b', other.ID, 1, h.users["bob"]), nil)
	var root, elsewhere, reply chat.Message
	h.expect(t, http.StatusCreated, http.MethodPost, messages, "bob", messageBody('r', 64, 1), &root)
	h.expect(t, http.StatusCreated, http.MethodPost, otherPath+"/messages", "bob", messageBody('e', 64, 1), &elsewhere)
	h.expect(t, http.StatusCreated, http.MethodPost, messages, "bob", replyBody('a', root.ID, ""), &reply)
	if reply.RootID != root.ID {
		t.Errorf("stored rootId = %d, want %d", reply.RootID, root.ID)
	}

	h.expect(t, http.StatusNotFound, http.MethodPost, messages, "bob", replyBody('x', elsewhere.ID, ""), nil)
	h.expect(t, http.StatusConflict, http.MethodPost, messages, "bob", replyBody('y', reply.ID, ""), nil)
	h.expect(t, http.StatusBadRequest, http.MethodPost, messages, "bob", replyBody('z', root.ID, `,"poll":{}`), nil)

	var page chat.ListMessagesResult
	h.expect(t, http.StatusOK, http.MethodGet, messages, "bob", "", &page)
	if got := ids(page); len(got) != 1 || got[0] != root.ID {
		t.Errorf("channel page = %v, want only the root %d", got, root.ID)
	}
	if got := page.Messages[0].Branch; got == nil || got.ReplyCount != 1 || !got.LastReplyAt.Equal(reply.CreatedAt) {
		t.Errorf("root's branch = %+v, want 1 reply at %v (#4346)", got, reply.CreatedAt)
	}
	replies := "/chat/messages/" + strconv.FormatInt(root.ID, 10) + "/replies"
	h.expect(t, http.StatusOK, http.MethodGet, replies, "bob", "", &page)
	if got := ids(page); len(got) != 1 || got[0] != reply.ID {
		t.Errorf("replies = %v, want %d", got, reply.ID)
	}
	h.expect(t, http.StatusNotFound, http.MethodGet, "/chat/messages/999999/replies", "bob", "", nil)

	var branches chat.ListBranchesResult
	h.expect(t, http.StatusOK, http.MethodGet, room+"/branches", "bob", "", &branches)
	if got := branches.Messages; len(got) != 1 || got[0].ID != root.ID || got[0].Branch == nil || got[0].Branch.ReplyCount != 1 {
		t.Errorf("branches = %+v, want the root %d with 1 reply (#4351)", got, root.ID)
	}
}

// TestChatReplies_DirectMessageKeepsAdminOut checks a non-member admin gets
// 404 on the replies and branches routes of a direct message (#4351), and that the event for a
// reply there, and the root's chat_branch_changed, never reach the admin's
// stream (#4345, #4346).
func TestChatReplies_DirectMessageKeepsAdminOut(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", "bob", keysBody('b', false), nil)
	var dm chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/dms", "bob", `{"userIds":[`+strconv.FormatInt(h.users["carol"], 10)+`]}`, &dm)
	path := "/chat/channels/" + strconv.FormatInt(dm.ID, 10)
	h.expect(t, http.StatusOK, http.MethodPost, path+"/keys", "bob", createKeyBody('b', dm.ID, 1, h.users["bob"]), nil)
	var root, reply chat.Message
	h.expect(t, http.StatusCreated, http.MethodPost, path+"/messages", "bob", messageBody('r', 64, 1), &root)
	h.drain()
	h.expect(t, http.StatusCreated, http.MethodPost, path+"/messages", "bob", replyBody('a', root.ID, ""), &reply)

	h.expect(t, http.StatusNotFound, http.MethodGet, "/chat/messages/"+strconv.FormatInt(root.ID, 10)+"/replies", "admin", "", nil)
	h.expect(t, http.StatusNotFound, http.MethodGet, path+"/branches", "admin", "", nil)

	admin, err := accessutil.Load(accessutil.LoadParams{
		Ctx: context.Background(), Principal: accessutil.Principal{UserID: h.users["admin"], IsAdmin: true},
	})
	if err != nil {
		t.Fatal(err)
	}
	heard, branched := 0, 0
	for _, evt := range h.drain() {
		if evt.Kind == eventbus.EventChatBranchChanged {
			branched++
			if accessutil.FilterEvent(accessutil.FilterEventParams{Access: admin.Access, Event: evt}).Deliver {
				t.Errorf("the admin's event stream delivers a direct message's branch: %+v", evt.Data)
			}
			continue
		}
		changed, ok := evt.Data.(eventbus.ChatMessageChanged)
		if !ok || evt.Kind != eventbus.EventChatMessageCreated {
			continue
		}
		heard++
		if changed.RootID != root.ID {
			t.Errorf("event rootId = %d, want %d", changed.RootID, root.ID)
		}
		if accessutil.FilterEvent(accessutil.FilterEventParams{Access: admin.Access, Event: evt}).Deliver {
			t.Errorf("the admin's event stream delivers a reply in a direct message: %+v", changed)
		}
	}
	if heard != 1 || branched != 1 {
		t.Errorf("heard %d chat_message_created and %d chat_branch_changed for the reply, want 1 each", heard, branched)
	}
}

// TestChatReplies_BranchReadMarker reads a direct message's side conversation
// over HTTP (#4349): carol, who is not involved, sees its reply in her other
// branch count, and reading it clears the count and tells her own sessions
// alone. A non-member admin gets 404 and hears nothing.
func TestChatReplies_BranchReadMarker(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", "bob", keysBody('b', false), nil)
	var dm chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/dms", "bob", `{"userIds":[`+strconv.FormatInt(h.users["carol"], 10)+`]}`, &dm)
	path := "/chat/channels/" + strconv.FormatInt(dm.ID, 10)
	h.expect(t, http.StatusOK, http.MethodPost, path+"/keys", "bob", createKeyBody('b', dm.ID, 1, h.users["bob"]), nil)
	var root, reply chat.Message
	h.expect(t, http.StatusCreated, http.MethodPost, path+"/messages", "bob", messageBody('r', 64, 1), &root)
	h.expect(t, http.StatusCreated, http.MethodPost, path+"/messages", "bob", replyBody('a', root.ID, ""), &reply)

	branchCounts := func(as string) [2]int64 {
		t.Helper()
		var list chat.ListChannelsResult
		h.expect(t, http.StatusOK, http.MethodGet, "/chat/channels", as, "", &list)
		for _, c := range list.Channels {
			if c.ID == dm.ID {
				return [2]int64{c.BranchUnreadCount, c.OtherBranchUnreadCount}
			}
		}
		return [2]int64{-1, -1}
	}
	if got := branchCounts("carol"); got != [2]int64{0, 1} {
		t.Fatalf("carol's branch counts = %v, want [0 1]", got)
	}
	h.drain()

	read := "/chat/messages/" + strconv.FormatInt(root.ID, 10) + "/read"
	body := `{"messageId":` + strconv.FormatInt(reply.ID, 10) + `}`
	h.expect(t, http.StatusNotFound, http.MethodPut, read, "admin", body, nil)
	var marker chat.MarkReadResult
	h.expect(t, http.StatusOK, http.MethodPut, read, "carol", body, &marker)
	if want := (chat.MarkReadResult{ChannelID: dm.ID, RootID: root.ID, LastReadMessageID: reply.ID}); marker != want {
		t.Errorf("marker = %+v, want %+v", marker, want)
	}
	if got := branchCounts("carol"); got != [2]int64{0, 0} {
		t.Errorf("carol's branch counts after reading = %v, want [0 0]", got)
	}

	load := func(name string) accessutil.Access {
		t.Helper()
		loaded, err := accessutil.Load(accessutil.LoadParams{
			Ctx: context.Background(), Principal: accessutil.Principal{UserID: h.users[name], IsAdmin: name == "admin"},
		})
		if err != nil {
			t.Fatal(err)
		}
		return loaded.Access
	}
	heard := 0
	for _, evt := range h.drain() {
		if evt.Kind != eventbus.EventChatReadMarkerChanged {
			continue
		}
		heard++
		for name, want := range map[string]bool{"carol": true, "bob": false, "admin": false} {
			if got := accessutil.FilterEvent(accessutil.FilterEventParams{Access: load(name), Event: evt}).Deliver; got != want {
				t.Errorf("%s hears the branch marker = %v, want %v", name, got, want)
			}
		}
	}
	if heard != 1 {
		t.Errorf("heard %d chat_read_marker_changed, want 1", heard)
	}
}

// TestChatReplies_DeleteEditedRootKeepsRepliesReadable checks that deleting an
// edited root message turns the root into a deleted tombstone while preserving
// its side conversation replies and allowing follow-up replies (#3483).
func TestChatReplies_DeleteEditedRootKeepsRepliesReadable(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	_, room := roomWithKey(t, h)
	messages := room + "/messages"
	var root, reply1, reply2 chat.Message
	h.expect(t, http.StatusCreated, http.MethodPost, messages, "bob", messageBody('r', 64, 1), &root)
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/messages/"+strconv.FormatInt(root.ID, 10), "bob", messageBody('e', 64, 1), &root)
	h.expect(t, http.StatusCreated, http.MethodPost, messages, "bob", replyBody('a', root.ID, ""), &reply1)
	h.expect(t, http.StatusOK, http.MethodDelete, "/chat/messages/"+strconv.FormatInt(root.ID, 10), "bob", "", nil)

	var page chat.ListMessagesResult
	h.expect(t, http.StatusOK, http.MethodGet, messages, "bob", "", &page)
	if len(page.Messages) != 1 || page.Messages[0].ID != root.ID ||
		page.Messages[0].DeletedAt == nil || page.Messages[0].Ciphertext != nil ||
		page.Messages[0].Branch == nil || page.Messages[0].Branch.ReplyCount != 1 {
		t.Fatalf("root tombstone = %+v", page.Messages)
	}

	replies := "/chat/messages/" + strconv.FormatInt(root.ID, 10) + "/replies"
	var replyPage chat.ListMessagesResult
	h.expect(t, http.StatusOK, http.MethodGet, replies, "bob", "", &replyPage)
	if got := ids(replyPage); len(got) != 1 || got[0] != reply1.ID ||
		!bytes.Equal(replyPage.Messages[0].Ciphertext, bytes.Repeat([]byte{'a'}, 64)) {
		t.Fatalf("replies after root delete = %+v", replyPage.Messages)
	}

	h.expect(t, http.StatusCreated, http.MethodPost, messages, "bob", replyBody('b', root.ID, ""), &reply2)
	h.expect(t, http.StatusOK, http.MethodGet, replies, "bob", "", &replyPage)
	if got := ids(replyPage); len(got) != 2 || got[0] != reply1.ID || got[1] != reply2.ID {
		t.Errorf("replies after follow-up = %v, want [%d %d]", got, reply1.ID, reply2.ID)
	}
}
