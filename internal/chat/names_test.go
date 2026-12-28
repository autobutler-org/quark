package chat_test

// cspell:ignore Иван ufdfa eyob ufeff ＥＶＥＲＹＯＮＥ ｂｏｂｂｙ ｂobby Trea bsurer

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

func (f fixture) nickname(as, nickname string) (chat.Nickname, error) {
	return chat.SetNickname(chat.SetNicknameParams{
		Ctx: context.Background(), Database: f.database, EventBus: f.bus, Principal: f.as(as), Nickname: nickname,
	})
}

func (f fixture) alias(as string, channelID int64, alias string) error {
	_, err := chat.SetAlias(chat.SetAliasParams{
		Ctx: context.Background(), Database: f.database, EventBus: f.bus, Principal: f.as(as),
		ChannelID: channelID, UserID: f.users[as], Alias: alias,
	})
	return err
}

// TestSetNickname_Rules checks which nicknames (#5386) are taken as they are,
// tidied, or refused: nothing invisible, nothing that reads as a mention, a
// group of people or one of chat's own words, and nothing longer than 32
// characters once normalized.
func TestSetNickname_Rules(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	for in, want := range map[string]string{
		"Bobby":                          "Bobby",
		"  Big   Bob ":                   "Big Bob",
		"Bob\u00a0B.":                    "Bob B.",
		"Zoe\u0308":                      "Zoë",
		"O'Brien-Smith":                  "O'Brien-Smith",
		"Иван":                           "Иван",
		"李 小龍":                           "李 小龍",
		"\uff22\uff4f\uff42\uff42\uff59": "Bobby",
		strings.Repeat("a", 32):          strings.Repeat("a", 32),
	} {
		got, err := f.nickname("bob", in)
		if err != nil || got.Nickname != want || got.UserID != f.users["bob"] || got.Username != "bob" {
			t.Errorf("SetNickname(%q) = %+v, %v; want %q", in, got, err, want)
		}
	}
	for name, in := range map[string]string{
		"too long":              strings.Repeat("a", 33),
		"too long once spelled": strings.Repeat("\ufdfa", 2),
		"line break":            "Big\nBob",
		"control":               "Bob\x07",
		"bidi override":         "Bob\u202eyob",
		"bidi isolate":          "\u2067Bob",
		"zero width":            "Bo\u200bb",
		"joiner":                "Bo\u200db",
		"byte order mark":       "\ufeffBob",
		"Hangul filler":         "\u3164",
		"braille blank":         "\u2800",
		"variation selector":    "Bob\ufe0f",
		"grapheme joiner":       "Bo\u034fb",
		"stacked marks":         "Bob" + strings.Repeat("\u0301", 6),
		"at sign":               "@bobby",
		"comma":                 "Bob, Carol",
		"parentheses":           "Bob (admin)",
		"badge":                 "Bob ✓",
		"only punctuation":      "...",
		"two alphabets":         "B\u043eb",
		"invalid UTF-8":         "Bob\xff",
	} {
		if got, err := f.nickname("bob", in); !errors.Is(err, chat.ErrInvalidNickname) {
			t.Errorf("%s: SetNickname(%q) = %+v, %v; want ErrInvalidNickname", name, in, got, err)
		}
	}
	for _, in := range []string{"everyone", "Everyone", "ＥＶＥＲＹＯＮＥ", "Everyone Else", "You", "someone", "Former member", "Deleted account", "Anonymous", "anonymous 4821"} {
		if got, err := f.nickname("bob", in); !errors.Is(err, chat.ErrReservedNickname) {
			t.Errorf("SetNickname(%q) = %+v, %v; want ErrReservedNickname", in, got, err)
		}
	}
}

// TestSetNickname_Unique checks that a nickname is nobody else's nickname or
// username, in any case or spelling of the same letters, that an account may
// respell its own nickname or username, and that clearing it or deleting the account frees it.
func TestSetNickname_Unique(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	ctx := context.Background()
	if _, err := f.nickname("bob", "Bobby"); err != nil {
		t.Fatal(err)
	}
	for _, taken := range []string{"Bobby", "BOBBY", "ｂｏｂｂｙ", "carol", "Carol", "ADMIN"} {
		if _, err := f.nickname("dave", taken); !errors.Is(err, chat.ErrNicknameTaken) {
			t.Errorf("dave as %q = %v, want ErrNicknameTaken", taken, err)
		}
	}
	if got, err := f.nickname("bob", "BOBBY"); err != nil || got.Nickname != "BOBBY" {
		t.Errorf("bob respelling his own = %+v, %v", got, err)
	}
	if got, err := f.nickname("bob", "Bob"); err != nil || got.Nickname != "Bob" {
		t.Errorf("bob as his own username with a capital = %+v, %v", got, err)
	}
	if _, err := f.nickname("dave", "Bob"); !errors.Is(err, chat.ErrNicknameTaken) {
		t.Errorf("dave as bob's username = %v, want ErrNicknameTaken", err)
	}
	if got, err := f.nickname("bob", " "); err != nil || got.Nickname != "" {
		t.Errorf("bob clearing his = %+v, %v", got, err)
	}
	if _, err := f.nickname("dave", "Bobby"); err != nil {
		t.Errorf("a cleared nickname: %v", err)
	}
	if _, err := f.database.Db.Exec(`DELETE FROM users WHERE id = $1`, f.users["dave"]); err != nil {
		t.Fatal(err)
	}
	if _, err := f.nickname("carol", "Bobby"); err != nil {
		t.Errorf("a deleted account's nickname: %v", err)
	}
	// An account waiting for approval and one still only invited hold their
	// usernames too.
	if _, err := f.database.Queries.CreatePendingUser(ctx, db.CreatePendingUserParams{Username: "erin"}); err != nil {
		t.Fatal(err)
	}
	now := time.Now().UTC()
	if _, err := f.database.Queries.CreateUserInvitation(ctx, db.CreateUserInvitationParams{
		CodeHash: "h", Username: "frank", CreatedBy: f.users["admin"], ExpiresAt: now.Add(time.Hour), CreatedAt: now,
	}); err != nil {
		t.Fatal(err)
	}
	for _, taken := range []string{"Erin", "Frank"} {
		if _, err := f.nickname("bob", taken); !errors.Is(err, chat.ErrNicknameTaken) {
			t.Errorf("bob as %q = %v, want ErrNicknameTaken", taken, err)
		}
	}
}

// TestNicknamesAndAliasesStayApart checks both directions between nicknames
// and an anonymous channel's aliases: neither may take the other, whoever
// asks, and the refusal is the one any taken name gets, so it says nothing
// about whose the alias is, not even to the account that goes by it.
func TestNicknamesAndAliasesStayApart(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	room, _ := anonymousRoom(t, f)
	if err := f.alias("carol", room.ID, "Night Owl"); err != nil {
		t.Fatal(err)
	}
	_, byUsername := f.nickname("bob", "dave")
	for _, as := range []string{"admin", "bob", "carol", "dave"} {
		if _, err := f.nickname(as, "night owl"); err == nil || err.Error() != byUsername.Error() {
			t.Errorf("%s taking an alias as a nickname = %v, want the refusal a username gets, %v", as, err, byUsername)
		}
	}

	if _, err := f.nickname("bob", "Bobby"); err != nil {
		t.Fatal(err)
	}
	byAlias := f.alias("dave", room.ID, "NIGHT OWL")
	for _, as := range []string{"bob", "carol", "dave"} {
		if err := f.alias(as, room.ID, "ｂobby"); err == nil || !errors.Is(err, chat.ErrAliasTaken) || err.Error() != byAlias.Error() {
			t.Errorf("%s taking a nickname as an alias = %v, want ErrAliasTaken", as, err)
		}
	}
}

// TestNicknamesAndAliases_WaitForEachOther checks that setting a nickname and
// setting an alias each wait for whoever else is claiming a name, and look
// only then: they are in different tables, so nothing but the lock stops two
// of them, asked for at once, from both going through.
func TestNicknamesAndAliases_WaitForEachOther(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	room, _ := anonymousRoom(t, f)
	for name, claim := range map[string]func() error{
		"nickname": func() error { _, err := f.nickname("bob", "Heron"); return err },
		"alias":    func() error { return f.alias("carol", room.ID, "heron") },
	} {
		tx, err := f.database.Db.Begin()
		if err != nil {
			t.Fatal(err)
		}
		held := db.New(tx)
		if err := held.LockChatNames(context.Background()); err != nil {
			t.Fatal(err)
		}
		claimed := make(chan error, 1)
		go func() { claimed <- claim() }()
		select {
		case err := <-claimed:
			t.Fatalf("%s didn't wait for the lock: %v", name, err)
		case <-time.After(200 * time.Millisecond):
		}
		// Dave, who holds the lock, takes the name on either side.
		if err := held.SetChatNickname(context.Background(), db.SetChatNicknameParams{UserID: f.users["dave"], Nickname: "Heron", NameKey: "heron"}); err != nil {
			t.Fatal(err)
		}
		if err := tx.Commit(); err != nil {
			t.Fatal(err)
		}
		if err := <-claimed; !errors.Is(err, chat.ErrNicknameTaken) && !errors.Is(err, chat.ErrAliasTaken) {
			t.Errorf("%s after dave took the name = %v, want it taken", name, err)
		}
		if _, err := f.nickname("dave", ""); err != nil {
			t.Fatal(err)
		}
	}
}

// TestSetLabel_Rules checks what a label (#5386) may be: a short line, freer
// than a nickname since it names nobody, with nothing invisible in it.
func TestSetLabel_Rules(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	club := f.create(t, "bob", "book-club")
	set := func(label string) (string, error) {
		result, err := chat.SetLabel(chat.SetLabelParams{
			Ctx: context.Background(), Database: f.database, EventBus: f.bus, Principal: f.as("bob"), ChannelID: club.ID, Label: label,
		})
		return result.Label, err
	}
	for in, want := range map[string]string{
		"Treasurer":             "Treasurer",
		"  Keys &  snacks  ":    "Keys & snacks",
		"Chef 👩‍🍳":              "Chef 👩‍🍳",
		"":                      "",
		strings.Repeat("a", 32): strings.Repeat("a", 32),
	} {
		if got, err := set(in); err != nil || got != want {
			t.Errorf("SetLabel(%q) = %q, %v; want %q", in, got, err, want)
		}
	}
	for name, in := range map[string]string{
		"too long":      strings.Repeat("a", 33),
		"line break":    "Trea\nsurer",
		"bidi override": "\u202eTreasurer",
		"zero width":    "Trea\u200bsurer",
		"only joiners":  "\u200d",
		"filler":        "\u3164",
		"stacked marks": "a" + strings.Repeat("\u0301", 6),
		"invalid UTF-8": "a\xff",
	} {
		if got, err := set(in); !errors.Is(err, chat.ErrInvalidLabel) {
			t.Errorf("%s: SetLabel(%q) = %q, %v; want ErrInvalidLabel", name, in, got, err)
		}
	}
}

// nicknames is GET /chat/nicknames as an account, by username.
func (h harness) nicknames(t *testing.T, as string) map[string]string {
	t.Helper()
	var list chat.ListNicknamesResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/nicknames", as, "", &list)
	byName := map[string]string{}
	for _, n := range list.Nicknames {
		if n.UserID != h.users[n.Username] {
			t.Errorf("nickname %+v names account %d, want %d", n, n.UserID, h.users[n.Username])
		}
		byName[n.Username] = n.Nickname
	}
	return byName
}

// labels is each label the member list of a channel shows as, by account id,
// whether the account has its own row or a group's.
func (h harness) labels(t *testing.T, as string, channelID int64) map[int64]string {
	t.Helper()
	var list chat.ListMembersResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/channels/"+strconv.FormatInt(channelID, 10)+"/members", as, "", &list)
	labels := map[int64]string{}
	for _, m := range list.Members {
		if m.Label != "" {
			labels[m.UserID] = m.Label
		}
		for _, u := range m.Users {
			if u.Label != "" {
				labels[u.ID] = u.Label
			}
		}
	}
	return labels
}

// TestChatNicknames has bob choose, change and clear a nickname (#5386):
// everyone with Chat can look it up, each change is one chat_nicknames_changed
// that says nothing about whose or what it was, and only an admin may clear
// somebody else's, never set one.
func TestChatNicknames(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.drain()
	var got chat.Nickname
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/nickname", "bob", `{"nickname":" Bobby "}`, &got)
	if got != (chat.Nickname{UserID: h.users["bob"], Username: "bob", Nickname: "Bobby"}) {
		t.Errorf("set nickname answered %+v", got)
	}
	if list := h.nicknames(t, "carol"); len(list) != 1 || list["bob"] != "Bobby" {
		t.Errorf("carol sees nicknames %v, want bob's", list)
	}
	events := h.drain()
	if len(events) != 1 || events[0].Kind != eventbus.EventChatNicknamesChanged || events[0].Data != nil || events[0].Path != "" {
		t.Errorf("setting a nickname published %+v, want one empty chat_nicknames_changed", events)
	}
	h.expect(t, http.StatusConflict, http.MethodPut, "/chat/nickname", "carol", `{"nickname":"BOBBY"}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPut, "/chat/nickname", "carol", `{"nickname":"@carol"}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPut, "/chat/nickname", "carol", `{`, nil)
	if events := h.drain(); len(events) != 0 {
		t.Errorf("refused nicknames published %+v", events)
	}

	bobs := "/chat/nicknames/" + strconv.FormatInt(h.users["bob"], 10)
	h.expect(t, http.StatusForbidden, http.MethodDelete, bobs, "carol", "", nil)
	h.expect(t, http.StatusNoContent, http.MethodDelete, bobs, "admin", "", nil)
	if list := h.nicknames(t, "carol"); len(list) != 0 {
		t.Errorf("after an admin cleared it, carol sees %v", list)
	}
	if events := h.drain(); len(events) != 1 {
		t.Errorf("clearing a nickname published %+v, want one event", events)
	}
	h.expect(t, http.StatusNoContent, http.MethodDelete, bobs, "admin", "", nil)
	if events := h.drain(); len(events) != 0 {
		t.Errorf("clearing no nickname published %+v", events)
	}

	// An account that was turned off is in no directory, so neither is its
	// nickname, but the name stays taken.
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/nickname", "bob", `{"nickname":"Bobby"}`, nil)
	if _, err := h.database.Db.Exec(`UPDATE users SET status = 'disabled' WHERE username = 'bob'`); err != nil {
		t.Fatal(err)
	}
	if list := h.nicknames(t, "carol"); len(list) != 0 {
		t.Errorf("carol sees a disabled account's nickname: %v", list)
	}
	h.expect(t, http.StatusConflict, http.MethodPut, "/chat/nickname", "carol", `{"nickname":"Bobby"}`, nil)
}

// TestChatLabels has members label themselves in a channel and a direct
// message (#5386): the label shows in that chat only, the chat's members hear
// chat_channel_changed, and only an admin the chat is open to may clear one.
func TestChatLabels(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	var club, other chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"book-club"}`, &club)
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"garden"}`, &other)
	path := "/chat/channels/" + strconv.FormatInt(club.ID, 10)
	h.expect(t, http.StatusOK, http.MethodPut, path+"/members", "bob",
		`{"groupId":`+strconv.FormatInt(h.everyone, 10)+`,"permissions":["read_messages"]}`, nil)
	h.drain()

	h.expect(t, http.StatusOK, http.MethodPut, path+"/label", "bob", `{"label":"Treasurer"}`, nil)
	if n := h.heard(club.ID); n != 1 {
		t.Errorf("setting a label published %d chat_channel_changed, want 1", n)
	}
	// Carol is in only through a group, so she has no member row of her own.
	h.expect(t, http.StatusOK, http.MethodPut, path+"/label", "carol", `{"label":"Snacks"}`, nil)
	want := map[int64]string{h.users["bob"]: "Treasurer", h.users["carol"]: "Snacks"}
	if got := h.labels(t, "dave", club.ID); len(got) != 2 || got[h.users["bob"]] != "Treasurer" || got[h.users["carol"]] != "Snacks" {
		t.Errorf("dave sees labels %v, want %v", got, want)
	}
	if got := h.labels(t, "bob", other.ID); len(got) != 0 {
		t.Errorf("garden shows labels %v from book-club", got)
	}
	// Dave isn't in garden, and an admin outside it has no name there to label.
	garden := "/chat/channels/" + strconv.FormatInt(other.ID, 10)
	h.expect(t, http.StatusNotFound, http.MethodPut, garden+"/label", "dave", `{"label":"x"}`, nil)
	h.expect(t, http.StatusNotFound, http.MethodPut, garden+"/label", "admin", `{"label":"x"}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPut, path+"/label", "carol", `{"label":"a\nb"}`, nil)

	bobs := path + "/labels/" + strconv.FormatInt(h.users["bob"], 10)
	h.expect(t, http.StatusForbidden, http.MethodDelete, bobs, "carol", "", nil)
	h.expect(t, http.StatusNoContent, http.MethodDelete, bobs, "admin", "", nil)
	h.expect(t, http.StatusOK, http.MethodPut, path+"/label", "carol", `{"label":""}`, nil)
	if got := h.labels(t, "dave", club.ID); len(got) != 0 {
		t.Errorf("after both were cleared, dave sees %v", got)
	}

	var dm chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/dms", "bob", `{"userIds":[`+strconv.FormatInt(h.users["carol"], 10)+`]}`, &dm)
	direct := "/chat/channels/" + strconv.FormatInt(dm.ID, 10)
	h.drain()
	h.expect(t, http.StatusOK, http.MethodPut, direct+"/label", "bob", `{"label":"On leave"}`, nil)
	events := h.drain()
	changed, ok := eventbus.ChatChannelChanged{}, false
	if len(events) == 1 {
		changed, ok = events[0].Data.(eventbus.ChatChannelChanged)
	}
	if !ok || !changed.Direct || len(changed.Audience) != 2 || !slices.Contains(changed.Audience, h.users["carol"]) {
		t.Errorf("a direct message's label published %+v, want one event to its two members", events)
	}
	if got := h.labels(t, "carol", dm.ID); got[h.users["bob"]] != "On leave" {
		t.Errorf("carol sees labels %v in the direct message", got)
	}
	h.expect(t, http.StatusNotFound, http.MethodDelete, direct+"/labels/"+strconv.FormatInt(h.users["bob"], 10), "admin", "", nil)
}

// TestChatNamesNeverReachAnAnonymousChannel gives everyone in an anonymous
// channel a nickname, and reads everything a member and an admin can there:
// no response or event holds a nickname, for anybody, and there are no labels
// to set, clear or show, not even from a row that got into the table.
func TestChatNamesNeverReachAnAnonymousChannel(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	var room chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"masks","anonymous":true}`, &room)
	path := "/chat/channels/" + strconv.FormatInt(room.ID, 10)
	for _, name := range []string{"carol", "dave"} {
		h.expect(t, http.StatusOK, http.MethodPut, path+"/members", "bob",
			`{"userId":`+strconv.FormatInt(h.users[name], 10)+`,"permissions":["read_messages","send_messages"]}`, nil)
	}
	h.drain()

	secret := []string{"Zanzibar", "Quokka", "Treasurer"}
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/nickname", "bob", `{"nickname":"Zanzibar"}`, nil)
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/nickname", "dave", `{"nickname":"Quokka"}`, nil)
	// Nobody in the channel is told anything about the channel: that would
	// tie the nickname that just changed to somebody in it.
	if n := h.heard(room.ID); n != 0 {
		t.Errorf("a nickname published %d events about the anonymous channel, want none", n)
	}

	// No label can be set or cleared, and the answer is the same whoever and
	// whatever id is named, so it is no way to find out who is in there.
	h.expect(t, http.StatusBadRequest, http.MethodPut, path+"/label", "carol", `{"label":"Treasurer"}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPut, path+"/label", "bob", `{"label":"Treasurer"}`, nil)
	for _, id := range []int64{h.users["dave"], h.users["admin"], 999, -1} {
		h.expect(t, http.StatusBadRequest, http.MethodDelete, path+"/labels/"+strconv.FormatInt(id, 10), "admin", "", nil)
	}
	h.expect(t, http.StatusNotFound, http.MethodPut, path+"/label", "admin", `{"label":"x"}`, nil)
	if _, err := h.database.Db.Exec(`INSERT INTO chat_channel_labels (channel_id, user_id, label) VALUES ($1, $2, 'Treasurer')`, room.ID, h.users["dave"]); err != nil {
		t.Fatal(err)
	}

	for _, as := range []string{"admin", "bob", "carol"} {
		paths := []string{path + "/members", "/chat/channels"}
		if as != "admin" {
			paths = append(paths, path+"/messages?after=0", path+"/events?after=0", path+"/keys", path+"/branches")
		}
		for _, p := range paths {
			status, body := h.do(t, http.MethodGet, p, as, "")
			if status != http.StatusOK {
				t.Fatalf("GET %s as %s = %d %s", p, as, status, body)
			}
			for _, s := range secret {
				if strings.Contains(body, s) {
					t.Errorf("GET %s as %s shows %q: %s", p, as, s, body)
				}
			}
		}
	}

	// Renaming an alias to the nickname of somebody who is in the channel and
	// to one of somebody who isn't are refused alike.
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/nickname", "admin", `{"nickname":"Outsider"}`, nil)
	alias := func(name string) (int, string) {
		return h.do(t, http.MethodPut, path+"/members/alias", "carol",
			`{"userId":`+strconv.FormatInt(h.users["carol"], 10)+`,"alias":"`+name+`"}`)
	}
	insideStatus, inside := alias("quokka")
	outsideStatus, outside := alias("outsider")
	if insideStatus != http.StatusConflict || insideStatus != outsideStatus || inside != outside {
		t.Errorf("an insider's nickname answers %d %s, an outsider's %d %s", insideStatus, inside, outsideStatus, outside)
	}

	for _, event := range h.drain() {
		body, err := json.Marshal(event)
		if err != nil {
			t.Fatal(err)
		}
		for _, s := range secret {
			if strings.Contains(string(body), s) {
				t.Errorf("event %s holds %q", body, s)
			}
		}
	}
}
