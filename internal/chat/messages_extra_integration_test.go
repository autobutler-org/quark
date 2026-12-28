package chat_test

import (
	"bytes"
	"context"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
)

// TestChatMessages_Edit edits as the author alone, while they still read the
// channel, tells the readers with the edited row, keeps the nonce rules, and
// refuses deleted messages and polls (#2426).
func TestChatMessages_Edit(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	roomID, room := roomWithKey(t, h)
	messages := room + "/messages"
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], append(member, "delete_messages")...), nil)
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["dave"], "manage_members"), nil)
	var original, other chat.Message
	h.expect(t, http.StatusCreated, http.MethodPost, messages, "carol", messageBody('m', 64, 1), &original)
	h.expect(t, http.StatusCreated, http.MethodPost, messages, "bob", messageBody('o', 64, 1), &other)
	path := "/chat/messages/" + strconv.FormatInt(original.ID, 10)
	h.drain()

	// The author edits: new ciphertext, editedAt set, readers hear the row.
	var edited chat.Message
	h.expect(t, http.StatusOK, http.MethodPut, path, "carol", messageBody('e', 64, 1), &edited)
	if edited.ID != original.ID || edited.EditedAt == nil || !bytes.Equal(edited.Ciphertext, bytes.Repeat([]byte{'e'}, 64)) {
		t.Fatalf("edited = %+v", edited)
	}
	var heard []eventbus.ChatMessageChanged
	for _, evt := range h.drain() {
		if data, ok := evt.Data.(eventbus.ChatMessageChanged); ok && evt.Kind == eventbus.EventChatMessageEdited {
			heard = append(heard, data)
		}
	}
	if len(heard) != 1 || heard[0].ChannelID != roomID || heard[0].Message.(chat.Message).EditedAt == nil {
		t.Fatalf("heard = %+v", heard)
	}
	if audience := heard[0].Audience; slices.Contains(audience, h.users["dave"]) || slices.Contains(audience, h.users["admin"]) {
		t.Errorf("audience = %v, want readers alone", audience)
	}
	var page chat.ListMessagesResult
	h.expect(t, http.StatusOK, http.MethodGet, messages+"?after=0", "bob", "", &page)
	if page.Messages[0].EditedAt == nil || !bytes.Equal(page.Messages[0].Ciphertext, edited.Ciphertext) {
		t.Errorf("page = %+v", page.Messages[0])
	}

	// Only the author: not another reader, even one holding delete_messages
	// or every permission, and a non-reader or admin not at all.
	h.expect(t, http.StatusForbidden, http.MethodPut, "/chat/messages/"+strconv.FormatInt(other.ID, 10), "carol", messageBody('x', 64, 1), nil)
	h.expect(t, http.StatusForbidden, http.MethodPut, path, "bob", messageBody('x', 64, 1), nil)
	for _, as := range []string{"admin", "dave"} {
		h.expect(t, http.StatusNotFound, http.MethodPut, path, as, messageBody('x', 64, 1), nil)
	}

	// A read-only author still edits: editing is authorship, not
	// send_messages. One who lost read_messages cannot reach back in.
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], viewer...), nil)
	h.expect(t, http.StatusOK, http.MethodPut, path, "carol", messageBody('v', 64, 1), nil)
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], "manage_members"), nil)
	h.expect(t, http.StatusNotFound, http.MethodPut, path, "carol", messageBody('w', 64, 1), nil)
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], member...), nil)

	// Ciphertext rules: size, key version, and another message's nonce.
	h.expect(t, http.StatusBadRequest, http.MethodPut, path, "carol", messageBody('s', 8, 1), nil)
	h.expect(t, http.StatusBadRequest, http.MethodPut, path, "carol", messageBody('k', 64, 2), nil)
	h.expect(t, http.StatusRequestEntityTooLarge, http.MethodPut, path, "carol", messageBody('l', chat.MaxCiphertextBytes+1, 1), nil)
	h.expect(t, http.StatusConflict, http.MethodPut, path, "carol", messageBody('o', 64, 1), nil)
	// The message's own nonce again is a retry of the same edit.
	h.expect(t, http.StatusOK, http.MethodPut, path, "carol", messageBody('v', 64, 1), nil)
	// What it says now is held to the index: a post repeating it is refused.
	h.expect(t, http.StatusConflict, http.MethodPost, messages, "bob", messageBody('v', 64, 1), nil)

	// A poll keeps the question its answers were given to.
	var poll chat.Message
	h.expect(t, http.StatusCreated, http.MethodPost, messages, "carol", pollBody('p', `{"allowChange":true}`), &poll)
	h.expect(t, http.StatusConflict, http.MethodPut, "/chat/messages/"+strconv.FormatInt(poll.ID, 10), "carol", messageBody('q', 64, 1), nil)

	// A deleted message stays a tombstone.
	h.expect(t, http.StatusOK, http.MethodDelete, path, "carol", "", nil)
	h.expect(t, http.StatusConflict, http.MethodPut, path, "carol", messageBody('d', 64, 1), nil)
	h.expect(t, http.StatusNotFound, http.MethodPut, "/chat/messages/999999", "carol", messageBody('d', 64, 1), nil)
}

// TestChatMessages_EditAfterKeyRotation checks that an edited message can move
// to a rotated channel key version, broadcasts the new version, refuses unknown
// versions, and scopes nonce uniqueness per (channel_id, key_version) (#3483).
func TestChatMessages_EditAfterKeyRotation(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	roomID, room := roomWithKey(t, h)
	messages := room + "/messages"
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], member...), nil)
	var orig chat.Message
	h.expect(t, http.StatusCreated, http.MethodPost, messages, "bob", messageBody('m', 64, 1), &orig)

	h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", "dave", keysBody('d', false), nil)
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["dave"], member...), nil)
	h.expect(t, http.StatusOK, http.MethodPost, room+"/keys/grants", "bob",
		`{"grants":[`+grantBody('b', roomID, 1, h.users["dave"], 'x')+`]}`, nil)
	h.expect(t, http.StatusOK, http.MethodDelete, room+"/members", "bob", userBody(h.users["dave"]), nil)

	h.expect(t, http.StatusOK, http.MethodPost, room+"/keys", "bob", createKeyBody('b', roomID, 2, h.users["bob"]), nil)
	h.drain()

	path := "/chat/messages/" + strconv.FormatInt(orig.ID, 10)
	var edited chat.Message
	h.expect(t, http.StatusOK, http.MethodPut, path, "bob", messageBody('e', 64, 2), &edited)
	if edited.KeyVersion != 2 || edited.EditedAt == nil || !bytes.Equal(edited.Ciphertext, bytes.Repeat([]byte{'e'}, 64)) {
		t.Fatalf("edited = %+v", edited)
	}

	var heard []eventbus.ChatMessageChanged
	for _, evt := range h.drain() {
		if data, ok := evt.Data.(eventbus.ChatMessageChanged); ok && evt.Kind == eventbus.EventChatMessageEdited {
			heard = append(heard, data)
		}
	}
	if len(heard) != 1 || heard[0].Message.(chat.Message).KeyVersion != 2 {
		t.Fatalf("heard = %+v, want 1 edited event with keyVersion 2", heard)
	}

	var page chat.ListMessagesResult
	h.expect(t, http.StatusOK, http.MethodGet, messages+"?after=0", "carol", "", &page)
	if len(page.Messages) != 1 || page.Messages[0].KeyVersion != 2 ||
		!bytes.Equal(page.Messages[0].Ciphertext, edited.Ciphertext) ||
		bytes.Equal(page.Messages[0].Ciphertext, orig.Ciphertext) {
		t.Errorf("page = %+v", page.Messages)
	}

	// Nonexistent key version is refused.
	h.expect(t, http.StatusBadRequest, http.MethodPut, path, "bob", messageBody('u', 64, 3), nil)

	// Nonce uniqueness is scoped per (channel_id, key_version): reusing v1's
	// nonce under v1 conflicts, while the same nonce under v2 succeeds.
	h.expect(t, http.StatusCreated, http.MethodPost, messages, "bob", messageBody('z', 64, 1), nil)
	h.expect(t, http.StatusConflict, http.MethodPut, path, "bob", messageBody('z', 64, 1), nil)
	h.expect(t, http.StatusOK, http.MethodPut, path, "bob", messageBody('z', 64, 2), nil)
}

// lastMessage is the newest message id a channel's listing names for an
// account, 0 when it names none, and fails when the time is missing or
// stray.
func (f fixture) lastMessage(t *testing.T, as string, channelID int64) int64 {
	t.Helper()
	channel, ok := f.listed(t, as, channelID)
	if !ok {
		t.Fatalf("%s doesn't list channel %d", as, channelID)
	}
	if (channel.LastMessageID == 0) != (channel.LastMessageAt == nil) {
		t.Fatalf("%s's listing of %d: id %d with time %v", as, channelID, channel.LastMessageID, channel.LastMessageAt)
	}
	return channel.LastMessageID
}

// TestListChannelsNamesNewestMessage checks the channel list names each
// channel's newest live channel message (#4675): none before the first, a
// later post moves it, a side conversation's reply does not, a deletion
// moves it back, and a channel listed without read_messages names nothing.
func TestListChannelsNamesNewestMessage(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	room := f.keyedRoom(t, "room")
	if got := f.lastMessage(t, "carol", room); got != 0 {
		t.Fatalf("an empty channel names message %d", got)
	}

	ids := f.postN(t, "bob", room, 'a', 2)
	for _, as := range []string{"bob", "carol"} {
		if got := f.lastMessage(t, as, room); got != ids[1] {
			t.Errorf("%s's newest = %d, want %d", as, got, ids[1])
		}
	}
	if channel, _ := f.listed(t, "carol", room); channel.LastMessageAt == nil || channel.LastMessageAt.IsZero() {
		t.Errorf("newest message time = %v", channel.LastMessageAt)
	}

	if _, err := f.reply("carol", room, ids[1], sealedMessage('r', 'r')); err != nil {
		t.Fatal(err)
	}
	if got := f.lastMessage(t, "carol", room); got != ids[1] {
		t.Errorf("after a reply, newest = %d, want the channel's %d", got, ids[1])
	}

	if _, err := chat.DeleteMessage(chat.DeleteMessageParams{
		Ctx: context.Background(), Database: f.database, EventBus: f.bus, Principal: f.as("bob"), MessageID: ids[1],
	}); err != nil {
		t.Fatal(err)
	}
	if got := f.lastMessage(t, "carol", room); got != ids[0] {
		t.Errorf("after deleting the newest, newest = %d, want %d", got, ids[0])
	}

	// The admin manages the channel without reading it.
	if got := f.lastMessage(t, "admin", room); got != 0 {
		t.Errorf("an admin without read_messages is told of message %d", got)
	}
}

// TestListChannelsNewestMessageHidesHistory checks a newcomer to a channel
// that hides its history (#4426) is named no message from before they
// joined, and is named the first one sealed for them.
func TestListChannelsNewestMessageHidesHistory(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	room := f.keyedRoom(t, "room")
	f.publishKeys(t, "bob", "carol", "dave")
	before := f.postUnder(t, "bob", room, 1, 'a')
	if _, err := f.hideHistory("bob", room, true); err != nil {
		t.Fatal(err)
	}
	if err := f.set(t, "bob", room, f.users["dave"], 0, chat.PermReadMessages|chat.PermSendMessages); err != nil {
		t.Fatal(err)
	}
	if got := f.lastMessage(t, "dave", room); got != 0 {
		t.Errorf("dave is named message %d from before he joined", got)
	}
	if got := f.lastMessage(t, "carol", room); got != before {
		t.Errorf("carol's newest = %d, want %d", got, before)
	}

	if _, err := f.createVersion("dave", room, 2); err != nil {
		t.Fatal(err)
	}
	after := f.postUnder(t, "dave", room, 2, 'b')
	if got := f.lastMessage(t, "dave", room); got != after {
		t.Errorf("dave's newest = %d, want %d", got, after)
	}
}

// The QA findings #2516 maps to this package that had no test of their own.
// The rest are pinned where their fixes landed: TestChatWrites_RateLimited
// (#2485), TestChatChannelKeys_Distribution (#2486),
// TestChatMessages_ReplayConflicts (#2487) and TestChat_AdminListsEveryChannel
// (#2488).

// TestChatWrites_BurstIsLimitedNotFailed is the burst half of #2485: more
// posts than bob's budget arrive at once, exactly the budget lands, and every
// other one is a 429, never a 5xx.
func TestChatWrites_BurstIsLimitedNotFailed(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	_, path := roomWithKey(t, h)
	const budget = 4
	h.setRateLimiter(ratelimitutil.NewWithRate(0, budget))

	var wg sync.WaitGroup
	codes := make([]int, 4*budget)
	for i := range codes {
		wg.Go(func() {
			codes[i], _ = h.do(t, http.MethodPost, path+"/messages", "bob", messageBody(byte('a'+i), 64, 1))
		})
	}
	wg.Wait()
	created := 0
	for _, code := range codes {
		switch code {
		case http.StatusCreated:
			created++
		case http.StatusTooManyRequests:
		default:
			t.Errorf("burst post = %d, want 201 or 429", code)
		}
	}
	if created != budget {
		t.Errorf("a burst of %d posts created %d messages, want %d (%v)", len(codes), created, budget, codes)
	}
}

// TestChatGrants_GarbageSignatureLeavesNothingBehind is #2486 at the size-only
// check it reported: a signature of the right length that verifies against
// nothing is a 400 naming the signature, and it stores no key version, stores
// no grant and tells nobody.
func TestChatGrants_GarbageSignatureLeavesNothingBehind(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", "bob", keysBody('b', false), nil)
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", "carol", keysBody('c', false), nil)
	var channels chat.ListChannelsResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/channels", "bob", "", &channels)
	general := channels.Channels[0].ID
	keysPath := "/chat/channels/" + strconv.FormatInt(general, 10) + "/keys"
	garbage := `"sealedKey":"` + b64('x', chat.SealedKeyBytes) + `","signature":"` + b64('s', chat.SignatureBytes) + `"`
	refused := func(path, body string) {
		t.Helper()
		h.drain()
		code, got := h.do(t, http.MethodPost, path, "bob", body)
		if code != http.StatusBadRequest || !strings.Contains(got, chat.ErrGrantSignature.Error()) {
			t.Errorf("POST %s with a garbage signature = %d %s, want 400 %q", path, code, got, chat.ErrGrantSignature)
		}
		if events := h.drain(); len(events) != 0 {
			t.Errorf("POST %s with a garbage signature published %+v", path, events)
		}
	}

	refused(keysPath, `{"version":1,`+garbage+`}`)
	var keys chat.GetChannelKeysResult
	h.expect(t, http.StatusOK, http.MethodGet, keysPath, "bob", "", &keys)
	if keys.CurrentVersion != 0 {
		t.Fatalf("a garbage signature started key version %d", keys.CurrentVersion)
	}

	h.expect(t, http.StatusOK, http.MethodPost, keysPath, "bob", createKeyBody('b', general, 1, h.users["bob"]), nil)
	refused(keysPath+"/grants", `{"grants":[{"version":1,"userId":`+strconv.FormatInt(h.users["carol"], 10)+`,`+garbage+`}]}`)
	h.expect(t, http.StatusOK, http.MethodGet, keysPath, "carol", "", &keys)
	if len(keys.Grants) != 0 {
		t.Errorf("a garbage signature stored a grant: %+v", keys.Grants)
	}
}

// drainReactions empties the bus and returns the chat_reaction_changed events
// it held, in order.
func (h harness) drainReactions() []eventbus.ChatReactionChanged {
	var heard []eventbus.ChatReactionChanged
	for _, evt := range h.drain() {
		if data, ok := evt.Data.(eventbus.ChatReactionChanged); ok && evt.Kind == eventbus.EventChatReactionChanged {
			heard = append(heard, data)
		}
	}
	return heard
}

// TestChatReactions_AddListRemove adds and removes reactions, enforces
// add_reactions and manage_reactions, delivers events to readers alone, pages
// reactions with their messages, and drops them with a deleted message.
func TestChatReactions_AddListRemove(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	roomID, room := roomWithKey(t, h)
	messages := room + "/messages"
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], member...), nil)
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["dave"], "manage_members"), nil)
	var message chat.Message
	h.expect(t, http.StatusCreated, http.MethodPost, messages, "bob", messageBody('m', 64, 1), &message)
	reactions := "/chat/messages/" + strconv.FormatInt(message.ID, 10) + "/reactions"
	h.drainReactions()

	var carols chat.Reaction
	h.expect(t, http.StatusCreated, http.MethodPost, reactions, "carol", messageBody('r', 48, 1), &carols)
	if carols.MessageID != message.ID || carols.UserID != h.users["carol"] || carols.KeyVersion != 1 {
		t.Errorf("stored = %+v", carols)
	}
	heard := h.drainReactions()
	if len(heard) != 1 || heard[0].ChannelID != roomID || heard[0].ReactionID != carols.ID ||
		heard[0].Reaction.(chat.Reaction).ID != carols.ID {
		t.Fatalf("heard = %+v", heard)
	}
	if audience := heard[0].Audience; len(audience) != 2 ||
		slices.Contains(audience, h.users["admin"]) || slices.Contains(audience, h.users["dave"]) {
		t.Errorf("audience = %v, want bob and carol", audience)
	}

	// Catch-up: a page carries each message's reactions.
	var page chat.ListMessagesResult
	h.expect(t, http.StatusOK, http.MethodGet, messages+"?after=0", "bob", "", &page)
	if len(page.Messages) != 1 || len(page.Messages[0].Reactions) != 1 || page.Messages[0].Reactions[0].ID != carols.ID {
		t.Errorf("page = %+v", page.Messages)
	}

	// Validation: size, key version, and the per-account cap.
	h.expect(t, http.StatusBadRequest, http.MethodPost, reactions, "carol", messageBody('r', 8, 1), nil)
	h.expect(t, http.StatusBadRequest, http.MethodPost, reactions, "carol", messageBody('r', chat.MaxReactionCiphertextBytes+1, 1), nil)
	h.expect(t, http.StatusBadRequest, http.MethodPost, reactions, "carol", messageBody('r', 48, 2), nil)
	for range chat.MaxReactionsPerUser - 1 {
		h.expect(t, http.StatusCreated, http.MethodPost, reactions, "carol", messageBody('r', 48, 1), nil)
	}
	h.expect(t, http.StatusConflict, http.MethodPost, reactions, "carol", messageBody('r', 48, 1), nil)

	// Who may react: not a delegated manager or a non-member admin (404), not
	// a reader without add_reactions (403).
	for _, as := range []string{"admin", "dave"} {
		h.expect(t, http.StatusNotFound, http.MethodPost, reactions, as, messageBody('r', 48, 1), nil)
		h.expect(t, http.StatusNotFound, http.MethodDelete, "/chat/reactions/"+strconv.FormatInt(carols.ID, 10), as, "", nil)
	}
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], viewer...), nil)
	h.expect(t, http.StatusForbidden, http.MethodPost, reactions, "carol", messageBody('r', 48, 1), nil)
	h.expect(t, http.StatusForbidden, http.MethodDelete, "/chat/reactions/"+strconv.FormatInt(carols.ID, 10), "carol", "", nil)
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], member...), nil)

	// Removing: your own with add_reactions; someone else's needs
	// manage_reactions.
	var bobs chat.Reaction
	h.expect(t, http.StatusCreated, http.MethodPost, reactions, "bob", messageBody('b', 48, 1), &bobs)
	h.expect(t, http.StatusForbidden, http.MethodDelete, "/chat/reactions/"+strconv.FormatInt(bobs.ID, 10), "carol", "", nil)
	h.drainReactions()
	h.expect(t, http.StatusOK, http.MethodDelete, "/chat/reactions/"+strconv.FormatInt(carols.ID, 10), "carol", "", nil)
	if heard := h.drainReactions(); len(heard) != 1 || heard[0].ReactionID != carols.ID || heard[0].Reaction != nil {
		t.Errorf("removal heard = %+v", heard)
	}
	h.expect(t, http.StatusNotFound, http.MethodDelete, "/chat/reactions/"+strconv.FormatInt(carols.ID, 10), "carol", "", nil)
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], append(member, "manage_reactions")...), nil)
	h.expect(t, http.StatusOK, http.MethodDelete, "/chat/reactions/"+strconv.FormatInt(bobs.ID, 10), "carol", "", nil)
	// manage_reactions without read_messages is an incoherent set.
	h.expect(t, http.StatusUnprocessableEntity, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], "manage_reactions"), nil)

	// Deleting the message drops its reactions, and it takes no new ones.
	h.expect(t, http.StatusOK, http.MethodDelete, "/chat/messages/"+strconv.FormatInt(message.ID, 10), "bob", "", nil)
	var after chat.ListMessagesResult
	h.expect(t, http.StatusOK, http.MethodGet, messages+"?after=0", "bob", "", &after)
	if len(after.Messages) != 1 || after.Messages[0].DeletedAt == nil || after.Messages[0].Reactions != nil {
		t.Errorf("tombstone = %+v", after.Messages)
	}
	h.expect(t, http.StatusConflict, http.MethodPost, reactions, "bob", messageBody('b', 48, 1), nil)
	h.expect(t, http.StatusNotFound, http.MethodPost, "/chat/messages/999999/reactions", "bob", messageBody('b', 48, 1), nil)
}

// TestChatReactions_KeyRotationAndRemovedMember checks that removing a member
// and rotating the channel key revokes their ability to add or remove reactions,
// while current members react under the new key version and v1+v2 reactions list
// with their respective key versions (#3483).
func TestChatReactions_KeyRotationAndRemovedMember(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	roomID, room := roomWithKey(t, h)
	messages := room + "/messages"
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], member...), nil)
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", "carol", keysBody('c', false), nil)
	h.expect(t, http.StatusOK, http.MethodPost, room+"/keys/grants", "bob",
		`{"grants":[`+grantBody('b', roomID, 1, h.users["carol"], 'x')+`]}`, nil)
	var message chat.Message
	h.expect(t, http.StatusCreated, http.MethodPost, messages, "bob", messageBody('m', 64, 1), &message)
	reactions := "/chat/messages/" + strconv.FormatInt(message.ID, 10) + "/reactions"

	var bobs, carols chat.Reaction
	h.expect(t, http.StatusCreated, http.MethodPost, reactions, "bob", messageBody('b', 48, 1), &bobs)
	h.expect(t, http.StatusCreated, http.MethodPost, reactions, "carol", messageBody('c', 48, 1), &carols)

	h.expect(t, http.StatusOK, http.MethodDelete, room+"/members", "bob", userBody(h.users["carol"]), nil)
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["dave"], member...), nil)
	h.expect(t, http.StatusOK, http.MethodPost, room+"/keys", "bob", createKeyBody('b', roomID, 2, h.users["bob"]), nil)

	// Removed carol cannot react under old or rotated keys or remove her old reaction.
	h.expect(t, http.StatusNotFound, http.MethodPost, reactions, "carol", messageBody('x', 48, 1), nil)
	h.expect(t, http.StatusNotFound, http.MethodPost, reactions, "carol", messageBody('x', 48, 2), nil)
	h.expect(t, http.StatusNotFound, http.MethodDelete, "/chat/reactions/"+strconv.FormatInt(carols.ID, 10), "carol", "", nil)

	var bobV2, daveV2 chat.Reaction
	h.expect(t, http.StatusCreated, http.MethodPost, reactions, "bob", messageBody('d', 48, 2), &bobV2)
	h.expect(t, http.StatusCreated, http.MethodPost, reactions, "dave", messageBody('f', 48, 2), &daveV2)

	var page chat.ListMessagesResult
	h.expect(t, http.StatusOK, http.MethodGet, messages+"?after=0", "bob", "", &page)
	if len(page.Messages) != 1 || len(page.Messages[0].Reactions) != 4 {
		t.Fatalf("page = %+v, want 1 message with 4 reactions", page.Messages)
	}
	versions := make(map[int64]int64, 4)
	for _, r := range page.Messages[0].Reactions {
		versions[r.ID] = r.KeyVersion
	}
	want := map[int64]int64{
		bobs.ID:   1,
		carols.ID: 1,
		bobV2.ID:  2,
		daveV2.ID: 2,
	}
	for id, wantVersion := range want {
		if versions[id] != wantVersion {
			t.Errorf("reaction %d keyVersion = %d, want %d", id, versions[id], wantVersion)
		}
	}
}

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
	t.Parallel()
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
	t.Parallel()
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
	t.Parallel()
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
