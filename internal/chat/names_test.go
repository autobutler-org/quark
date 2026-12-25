package chat_test

// cspell:ignore Иван ufdfa eyob ufeff ＥＶＥＲＹＯＮＥ ｂｏｂｂｙ ｂobby Trea bsurer

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/db"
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
