package chat_test

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/chat"
)

// TestAnonymousPseudonymsAreStableAndOpaque checks that an anonymous
// channel's pseudonyms (#2949) are negative, exact in a JSON number, distinct,
// and the same on every read, that a group's accounts get them too, and that
// a member without manage_members sees accounts only by alias, in alias order.
func TestAnonymousPseudonymsAreStableAndOpaque(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	ctx := context.Background()
	created, err := chat.CreateChannel(chat.CreateChannelParams{
		Ctx: ctx, Database: f.database, EventBus: f.bus, Principal: f.as("bob"), Name: "masks", Anonymous: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	room := created
	if !room.Anonymous || room.SelfID >= 0 || room.SelfID < -(1<<53) {
		t.Fatalf("created %+v", room)
	}
	if err := f.set(t, "bob", room.ID, f.users["carol"], 0, chat.PresetViewer); err != nil {
		t.Fatal(err)
	}
	if err := f.set(t, "bob", room.ID, 0, f.group(t, "crew", "dave"), chat.PresetViewer); err != nil {
		t.Fatal(err)
	}

	list := func(as string) chat.ListMembersResult {
		t.Helper()
		result, err := chat.ListMembers(chat.ListMembersParams{Ctx: ctx, Database: f.database, Principal: f.as(as), ChannelID: room.ID})
		if err != nil {
			t.Fatal(err)
		}
		return result
	}
	seen := map[int64]bool{}
	byUser := map[int64]int64{}
	for _, m := range list("bob").Members {
		people := []chat.MemberUser{{ID: m.UserID, PseudonymID: m.PseudonymID}}
		if m.GroupID != 0 {
			people = m.Users
		}
		for _, u := range people {
			if u.ID <= 0 || u.PseudonymID >= 0 || seen[u.PseudonymID] {
				t.Errorf("bob sees %+v", u)
			}
			seen[u.PseudonymID] = true
			byUser[u.ID] = u.PseudonymID
		}
	}
	if byUser[f.users["bob"]] != room.SelfID || len(byUser) != 3 {
		t.Errorf("pseudonyms = %v, want bob's to be his selfId and one each for bob, carol and dave", byUser)
	}

	carol := list("carol").Members
	last := ""
	for _, m := range carol {
		if m.GroupID != 0 {
			continue
		}
		if m.UserID >= 0 || m.UserID != m.PseudonymID || m.Name != m.Alias || m.AvatarUpdatedAt != 0 {
			t.Errorf("carol sees %+v", m)
		}
		if m.Name < last {
			t.Errorf("carol's accounts are not in alias order: %q after %q", m.Name, last)
		}
		last = m.Name
	}
	again := list("carol").Members
	for i := range carol {
		if carol[i].UserID != again[i].UserID {
			t.Errorf("pseudonym moved between reads: %+v then %+v", carol[i], again[i])
		}
	}

	// A pseudonym nobody holds names no one, and an alias is only for
	// anonymous channels.
	if err := f.remove("bob", room.ID, -1, 0); !errors.Is(err, chat.ErrMemberNotFound) {
		t.Errorf("removing an unknown pseudonym = %v, want ErrMemberNotFound", err)
	}
	plain := f.create(t, "bob", "plain")
	_, err = chat.SetAlias(chat.SetAliasParams{
		Ctx: ctx, Database: f.database, Principal: f.as("bob"), ChannelID: plain.ID, UserID: f.users["bob"], Alias: "Fox",
	})
	if !errors.Is(err, chat.ErrNotAnonymous) {
		t.Errorf("alias on a plain channel = %v, want ErrNotAnonymous", err)
	}
}

// anonymousRoom is an anonymous channel bob made, with carol a viewer on her
// own row and dave reached only through a group of one.
func anonymousRoom(t *testing.T, f fixture) (room chat.Channel, crew int64) {
	t.Helper()
	created, err := chat.CreateChannel(chat.CreateChannelParams{
		Ctx: context.Background(), Database: f.database, EventBus: f.bus, Principal: f.as("bob"), Name: "masks", Anonymous: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	crew = f.group(t, "crew", "dave")
	if err := f.set(t, "bob", created.ID, f.users["carol"], 0, chat.PresetViewer); err != nil {
		t.Fatal(err)
	}
	if err := f.set(t, "bob", created.ID, 0, crew, chat.PresetMember); err != nil {
		t.Fatal(err)
	}
	return created, crew
}

// TestAnonymousGroupRowsNameNoOne checks that a member without
// manage_members gets no group-to-account mapping in an anonymous channel
// (#2949): a group row carries no users, and every account the rows reach is
// its own account row, under its pseudonym, with its effective set. Otherwise
// a group of one, or comparing which groups a pseudonym is in against a
// channel that isn't anonymous, unmasks it.
func TestAnonymousGroupRowsNameNoOne(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	room, crew := anonymousRoom(t, f)
	result, err := chat.ListMembers(chat.ListMembersParams{Ctx: context.Background(), Database: f.database, Principal: f.as("carol"), ChannelID: room.ID})
	if err != nil {
		t.Fatal(err)
	}
	accounts := map[int64]chat.Perms{}
	for _, m := range result.Members {
		if m.GroupID != 0 {
			if m.GroupID != crew || m.Users != nil {
				t.Errorf("carol sees group row %+v, want crew with no users", m)
			}
			continue
		}
		if m.UserID >= 0 || m.UserID != m.PseudonymID || m.Name != m.Alias {
			t.Errorf("carol sees account row %+v, want a pseudonym", m)
		}
		accounts[m.UserID] = m.Permissions
	}
	if len(accounts) != 3 {
		t.Fatalf("carol sees accounts %v, want bob, carol and dave", accounts)
	}
	members := 0
	for _, perms := range accounts {
		if perms == chat.PresetMember {
			members++
		}
	}
	if members != 1 {
		t.Errorf("carol sees sets %v, want dave's effective member set on his own row", accounts)
	}

	// bob, who manages the channel, still sees crew's accounts.
	result, err = chat.ListMembers(chat.ListMembersParams{Ctx: context.Background(), Database: f.database, Principal: f.as("bob"), ChannelID: room.ID})
	if err != nil {
		t.Fatal(err)
	}
	for _, m := range result.Members {
		if m.GroupID == crew && (len(m.Users) != 1 || m.Users[0].ID != f.users["dave"]) {
			t.Errorf("bob sees crew as %+v, want dave in it", m)
		}
	}
}

// TestAnonymousAliasesFoldCaseAndShunUsernames checks that an alias is unique
// in its channel whatever its case, and that no alias, set or drawn, is an
// account's username in any case.
func TestAnonymousAliasesFoldCaseAndShunUsernames(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	room, _ := anonymousRoom(t, f)
	alias := func(who, name string) error {
		_, err := chat.SetAlias(chat.SetAliasParams{
			Ctx: context.Background(), Database: f.database, Principal: f.as("bob"), ChannelID: room.ID, UserID: f.users[who], Alias: name,
		})
		return err
	}
	if err := alias("dave", "Fox"); err != nil {
		t.Fatal(err)
	}
	if err := alias("carol", "fOX"); !errors.Is(err, chat.ErrAliasTaken) {
		t.Errorf("an alias taken in another case = %v, want ErrAliasTaken", err)
	}
	if err := alias("carol", "DAVE"); !errors.Is(err, chat.ErrAliasTaken) {
		t.Errorf("an alias that is a username = %v, want ErrAliasTaken", err)
	}

	// With every default alias a username, none can be drawn: a new
	// pseudonym fails rather than pass as an account.
	if _, err := f.database.Db.Exec(`WITH RECURSIVE n(i) AS (SELECT 1000 UNION ALL SELECT i + 1 FROM n WHERE i < 9999)
		INSERT INTO users (username, password_hash, recovery_phrase_hash) SELECT 'anonymous ' || i, 'h', 'r' FROM n`); err != nil {
		t.Fatal(err)
	}
	if err := f.set(t, "bob", room.ID, f.users["admin"], 0, chat.PresetViewer); err == nil {
		t.Error("adding a member with every default alias a username succeeded")
	}
	var made int
	if err := f.database.Db.QueryRow(`SELECT COUNT(*) FROM chat_channel_pseudonyms WHERE user_id = $1`, f.users["admin"]).Scan(&made); err != nil || made != 0 {
		t.Errorf("admin got %d pseudonyms, %v; want none", made, err)
	}
}

// TestAnonymousResultFollowsTheCallersNewSet checks that SetMember and
// RemoveMember show the members by the set the caller holds after the
// change: a manager who steps down or leaves no longer sees the accounts.
func TestAnonymousResultFollowsTheCallersNewSet(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	room, _ := anonymousRoom(t, f)
	masked := func(result chat.ListMembersResult) bool {
		for _, m := range result.Members {
			if m.UserID > 0 {
				return false
			}
		}
		return true
	}
	if err := f.set(t, "bob", room.ID, f.users["carol"], 0, chat.PresetOwner); err != nil {
		t.Fatal(err)
	}
	result, err := chat.SetMember(chat.SetMemberParams{
		Ctx: context.Background(), Database: f.database, Principal: f.as("carol"),
		ChannelID: room.ID, UserID: f.users["carol"], Permissions: chat.PresetViewer,
	})
	if err != nil {
		t.Fatal(err)
	}
	if !masked(result) {
		t.Errorf("carol, now a viewer, sees %+v", result.Members)
	}

	if err := f.set(t, "bob", room.ID, f.users["carol"], 0, chat.PresetOwner); err != nil {
		t.Fatal(err)
	}
	result, err = chat.RemoveMember(chat.RemoveMemberParams{
		Ctx: context.Background(), Database: f.database, Principal: f.as("carol"), ChannelID: room.ID, UserID: f.users["carol"],
	})
	if err != nil {
		t.Fatal(err)
	}
	if !masked(result) {
		t.Errorf("carol, gone, sees %+v", result.Members)
	}
}

// TestAnonymousMembersRenameOnlyThemselves checks that any member may change
// their own alias, by pseudonym or account id, and sees the members masked
// in the result, while a member without manage_members renaming anyone else,
// or a pseudonym nobody holds, gets ErrForbidden alike.
func TestAnonymousMembersRenameOnlyThemselves(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	room, _ := anonymousRoom(t, f)
	ctx := context.Background()
	managed, err := chat.ListMembers(chat.ListMembersParams{Ctx: ctx, Database: f.database, Principal: f.as("bob"), ChannelID: room.ID})
	if err != nil {
		t.Fatal(err)
	}
	var carolSelf int64
	for _, m := range managed.Members {
		if m.UserID == f.users["carol"] {
			carolSelf = m.PseudonymID
		}
	}
	rename := func(target int64, alias string) (chat.ListMembersResult, error) {
		return chat.SetAlias(chat.SetAliasParams{
			Ctx: ctx, Database: f.database, Principal: f.as("carol"), ChannelID: room.ID, UserID: target, Alias: alias,
		})
	}

	result, err := rename(carolSelf, "Wren")
	if err != nil {
		t.Fatalf("carol renaming herself by pseudonym = %v", err)
	}
	named := false
	for _, m := range result.Members {
		if m.UserID > 0 || len(m.Users) > 0 {
			t.Errorf("carol's result unmasks %+v", m)
		}
		named = named || (m.UserID == carolSelf && m.Name == "Wren")
	}
	if !named {
		t.Errorf("carol's result = %+v, want her as Wren", result.Members)
	}
	if _, err := rename(f.users["carol"], "Robin"); err != nil {
		t.Errorf("carol renaming herself by account id = %v", err)
	}
	for _, target := range []int64{room.SelfID, f.users["dave"], -1} {
		if _, err := rename(target, "Mask"); !errors.Is(err, chat.ErrForbidden) {
			t.Errorf("carol renaming %d = %v, want ErrForbidden", target, err)
		}
	}
}

// putChannelKeys publishes keys for as in an anonymous channel: a box key and
// a KEM key filled with fill and signer(fill)'s signing key.
func (f fixture) putChannelKeys(as string, channelID int64, fill byte) (chat.PutChannelKeysResult, error) {
	return chat.PutChannelKeys(chat.PutChannelKeysParams{
		Ctx: context.Background(), Database: f.database, EventBus: f.bus, Principal: f.as(as), ChannelID: channelID,
		BoxPublicKey: sealed(fill, chat.PublicKeyBytes), SignPublicKey: signer(fill).Public().(ed25519.PublicKey),
		KemPublicKey: sealed(fill, chat.KemPublicKeyBytes),
	})
}

// anonGrant is a grant of version to the pseudonym `to`, signed by signer(by).
func anonGrant(by byte, channelID, version, to int64, fill byte) chat.GrantUpload {
	key := sealed(fill, chat.SealedKeyBytes)
	return chat.GrantUpload{
		Version: version, UserID: to, SealedKey: key,
		Signature: ed25519.Sign(signer(by), chat.GrantMessage(channelID, version, to, key)),
	}
}

// TestAnonymousChannelKeys checks that an anonymous channel (#2949) seals to
// and checks signatures against the keys each member published for that
// channel alone, never their account keys: a member is pending only once
// they have published, a grant or own grant signed with an account key is
// refused, and what is stored carries the channel keys. It also checks who
// may publish, that keys once published don't change, and that a new account
// identity clears them.
func TestAnonymousChannelKeys(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	ctx := context.Background()
	f.publishKeys(t, "bob", "carol", "dave", "admin")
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
	const bobKey, carolKey = 'B', 'C'

	// Who may publish: a member, an admin who isn't one; not a stranger,
	// and not in a channel that isn't anonymous.
	if _, err := f.createVersion("bob", room.ID, 1); !errors.Is(err, chat.ErrKeysNotFound) {
		t.Errorf("creating a version before publishing channel keys = %v, want ErrKeysNotFound", err)
	}
	// Grants are sealed to the KEM key (#5244), so keys without one are
	// refused.
	if _, err := chat.PutChannelKeys(chat.PutChannelKeysParams{
		Ctx: ctx, Database: f.database, Principal: f.as("bob"), ChannelID: room.ID,
		BoxPublicKey: sealed(bobKey, chat.PublicKeyBytes), SignPublicKey: signer(bobKey).Public().(ed25519.PublicKey),
	}); !errors.Is(err, chat.ErrInvalidKeys) {
		t.Errorf("channel keys without a KEM key = %v, want ErrInvalidKeys", err)
	}
	bob, err := f.putChannelKeys("bob", room.ID, bobKey)
	if err != nil || bob.SelfID != room.SelfID {
		t.Fatalf("bob publishes = %+v, %v; want his selfId %d", bob, err, room.SelfID)
	}
	if again, err := f.putChannelKeys("bob", room.ID, bobKey); err != nil || again.SelfID != room.SelfID {
		t.Errorf("publishing the same keys again = %+v, %v; want a no-op", again, err)
	}
	if _, err := f.putChannelKeys("bob", room.ID, 'X'); !errors.Is(err, chat.ErrChannelKeysSet) {
		t.Errorf("publishing other keys = %v, want ErrChannelKeysSet", err)
	}
	if admin, err := f.putChannelKeys("admin", room.ID, 'A'); err != nil || admin.SelfID >= 0 {
		t.Errorf("an admin outside the channel publishes = %+v, %v; want a pseudonym", admin, err)
	}
	if _, err := f.putChannelKeys("dave", room.ID, 'D'); !errors.Is(err, chat.ErrChannelNotFound) {
		t.Errorf("a stranger publishes = %v, want ErrChannelNotFound", err)
	}
	plain := f.create(t, "bob", "plain")
	if _, err := f.putChannelKeys("bob", plain.ID, bobKey); !errors.Is(err, chat.ErrNotAnonymous) {
		t.Errorf("publishing in a plain channel = %v, want ErrNotAnonymous", err)
	}

	// bob's own grant: the account key is refused, the channel key stored.
	ownAccount := anonGrant(f.fills["bob"], room.ID, 1, room.SelfID, 9)
	create := func(g chat.GrantUpload) (chat.CreateKeyVersionResult, error) {
		return chat.CreateKeyVersion(chat.CreateKeyVersionParams{
			Ctx: ctx, Database: f.database, EventBus: f.bus, Principal: f.as("bob"), ChannelID: room.ID,
			Version: 1, SealedKey: g.SealedKey, Signature: g.Signature,
		})
	}
	if _, err := create(ownAccount); !errors.Is(err, chat.ErrGrantSignature) {
		t.Errorf("an own grant signed with the account key = %v, want ErrGrantSignature", err)
	}
	version, err := create(anonGrant(bobKey, room.ID, 1, room.SelfID, 9))
	if err != nil {
		t.Fatal(err)
	}
	bobSign := signer(bobKey).Public().(ed25519.PublicKey)
	if !bytes.Equal(version.Grant.GranterSignKey, bobSign) {
		t.Errorf("own grant's granterSignKey = %x, want bob's channel key", version.Grant.GranterSignKey)
	}
	signed, err := chat.SignEvent(chat.SignEventParams{
		Ctx: ctx, Database: f.database, Principal: f.as("bob"), ChannelID: room.ID, EventID: version.Event.ID, Signature: sealed(1, chat.SignatureBytes),
	})
	if err != nil || !bytes.Equal(signed.Event.SignerSignKey, bobSign) {
		t.Errorf("signed event = %+v, %v; want bob's channel key as signerSignKey", signed.Event, err)
	}

	// carol has account keys but no channel keys, so she isn't pending.
	pending := func() []chat.PendingGrant {
		t.Helper()
		result, err := chat.ListPendingGrants(chat.ListPendingGrantsParams{Ctx: ctx, Database: f.database, Principal: f.as("bob"), ChannelID: room.ID})
		if err != nil {
			t.Fatal(err)
		}
		return result.Pending
	}
	if got := pending(); len(got) != 0 {
		t.Errorf("pending before carol publishes = %+v, want none", got)
	}
	carol, err := f.putChannelKeys("carol", room.ID, carolKey)
	if err != nil {
		t.Fatal(err)
	}
	got := pending()
	if len(got) != 1 || got[0].UserID != carol.SelfID || !bytes.Equal(got[0].KemPublicKey, sealed(carolKey, chat.KemPublicKeyBytes)) {
		t.Fatalf("pending = %+v, want carol's pseudonym with her channel KEM key", got)
	}
	upload := func(g chat.GrantUpload) (chat.UploadGrantsResult, error) {
		return chat.UploadGrants(chat.UploadGrantsParams{
			Ctx: ctx, Database: f.database, EventBus: f.bus, Principal: f.as("bob"), ChannelID: room.ID, Grants: []chat.GrantUpload{g},
		})
	}
	if _, err := upload(anonGrant(f.fills["bob"], room.ID, 1, carol.SelfID, 7)); !errors.Is(err, chat.ErrGrantSignature) {
		t.Errorf("a grant signed with the account key = %v, want ErrGrantSignature", err)
	}
	stored, err := upload(anonGrant(bobKey, room.ID, 1, carol.SelfID, 7))
	if err != nil || len(stored.Grants) != 1 || !bytes.Equal(stored.Grants[0].GranterSignKey, bobSign) {
		t.Fatalf("grant = %+v, %v; want one with bob's channel key", stored, err)
	}

	// A new identity clears carol's channel keys: she must publish again,
	// and may publish different ones.
	if _, err := chat.PutKeys(chat.PutKeysParams{Ctx: ctx, Queries: f.database.Queries, UserID: f.users["carol"], Keys: sampleKeys(42)}); err != nil {
		t.Fatal(err)
	}
	if _, err := f.putChannelKeys("carol", room.ID, 'Z'); err != nil {
		t.Errorf("carol republishes after a new identity = %v, want her new keys stored", err)
	}
}

// leakedIDs walks a JSON document, and any JSON string inside it that is
// itself an object (an event's payload), and returns every value of a field
// that names an account and is one of accounts.
func leakedIDs(t *testing.T, body string, accounts map[int64]string) []string {
	t.Helper()
	var doc any
	if err := json.Unmarshal([]byte(body), &doc); err != nil {
		t.Fatalf("decode %s: %v", body, err)
	}
	accountFields := map[string]bool{
		"userId": true, "authorId": true, "actorId": true, "createdBy": true, "grantedBy": true,
		"selfId": true, "pseudonymId": true,
	}
	var leaks []string
	var walk func(v any, inUsers bool)
	walk = func(v any, inUsers bool) {
		switch v := v.(type) {
		case map[string]any:
			for key, value := range v {
				if n, ok := value.(float64); ok && (accountFields[key] || (inUsers && key == "id")) {
					if name, found := accounts[int64(n)]; found {
						leaks = append(leaks, key+"="+name)
					}
				}
				if s, ok := value.(string); ok && strings.HasPrefix(s, "{") {
					var inner any
					if json.Unmarshal([]byte(s), &inner) == nil {
						walk(inner, false)
					}
				}
				walk(value, key == "users")
			}
		case []any:
			for _, each := range v {
				walk(each, inUsers)
			}
		}
	}
	walk(doc, false)
	for _, name := range accounts {
		if strings.Contains(body, `"`+name+`"`) {
			leaks = append(leaks, "username "+name)
		}
	}
	return leaks
}

// channelKeysBody is a PUT /keys/me body for an anonymous channel: a box key
// and a KEM key filled with fill and signer(fill)'s signing key.
func channelKeysBody(fill byte) string {
	return `{"boxPublicKey":"` + b64(fill, 32) + `","kemPublicKey":"` + b64(fill, chat.KemPublicKeyBytes) + `","signPublicKey":"` +
		base64.StdEncoding.EncodeToString(signer(fill).Public().(ed25519.PublicKey)) + `"}`
}

// TestChatAnonymous_MembersSeeOnlyPseudonyms has bob run an anonymous channel
// (#2949) with carol and dave in it, and checks that carol, who holds no
// manage_members, never gets an account id or username in anything she reads
// or hears there: the channel list, members, messages, reactions, poll
// answers, typing, events, keys and pending grants. Bob and an admin see who
// is behind each pseudonym and may rename one; carol may not, and she leaves
// by her own pseudonym.
func TestChatAnonymous_MembersSeeOnlyPseudonyms(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	for name, fill := range map[string]byte{"bob": 'b', "carol": 'c', "dave": 'd', "admin": 'a'} {
		h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", name, keysBody(fill, false), nil)
	}
	accounts := map[int64]string{}
	for name, id := range h.users {
		accounts[id] = name
	}

	var room chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"masks","anonymous":true}`, &room)
	if !room.Anonymous || room.SelfID >= 0 || room.CreatedBy != h.users["bob"] {
		t.Fatalf("created %+v, want anonymous with a negative selfId and bob as creator to bob", room)
	}
	path := "/chat/channels/" + strconv.FormatInt(room.ID, 10)
	// Each member's app publishes keys for this channel alone, which every
	// grant and event there is sealed to and signed with: bob's are 'B'.
	var self chat.PutChannelKeysResult
	h.expect(t, http.StatusOK, http.MethodPut, path+"/keys/me", "bob", channelKeysBody('B'), &self)
	if self.SelfID != room.SelfID {
		t.Errorf("bob's selfId from publishing = %d, want %d", self.SelfID, room.SelfID)
	}
	h.expect(t, http.StatusOK, http.MethodPut, path+"/keys/me", "bob", channelKeysBody('B'), nil)
	h.expect(t, http.StatusConflict, http.MethodPut, path+"/keys/me", "bob", channelKeysBody('X'), nil)
	h.expect(t, http.StatusNotFound, http.MethodPut, path+"/keys/me", "dave", channelKeysBody('D'), nil)
	var adminSelf chat.PutChannelKeysResult
	h.expect(t, http.StatusOK, http.MethodPut, path+"/keys/me", "admin", channelKeysBody('A'), &adminSelf)
	if adminSelf.SelfID >= 0 {
		t.Errorf("an admin outside the channel publishes as %d, want a pseudonym", adminSelf.SelfID)
	}
	// The own grant of a new version is signed over the pseudonym with the
	// channel key; an account id or the account key is refused.
	h.expect(t, http.StatusBadRequest, http.MethodPost, path+"/keys", "bob", createKeyBody('B', room.ID, 1, h.users["bob"]), nil)
	h.expect(t, http.StatusBadRequest, http.MethodPost, path+"/keys", "bob", createKeyBody('b', room.ID, 1, room.SelfID), nil)
	h.expect(t, http.StatusOK, http.MethodPost, path+"/keys", "bob", createKeyBody('B', room.ID, 1, room.SelfID), nil)
	for _, who := range []string{"carol", "dave"} {
		h.expect(t, http.StatusOK, http.MethodPut, path+"/members", "bob", userBody(h.users[who], member...), nil)
	}
	// carol and dave have account keys, but are pending only once they have
	// published channel keys.
	var none chat.ListPendingGrantsResult
	h.expect(t, http.StatusOK, http.MethodGet, path+"/keys/pending", "bob", "", &none)
	if len(none.Pending) != 0 {
		t.Errorf("pending before carol and dave publish = %+v, want none", none.Pending)
	}
	h.expect(t, http.StatusOK, http.MethodPut, path+"/keys/me", "carol", channelKeysBody('C'), nil)
	h.expect(t, http.StatusOK, http.MethodPut, path+"/keys/me", "dave", channelKeysBody('D'), nil)

	// bob fills the grants by pseudonym; an account id is refused.
	var pending chat.ListPendingGrantsResult
	h.expect(t, http.StatusOK, http.MethodGet, path+"/keys/pending", "bob", "", &pending)
	if len(pending.Pending) != 2 {
		t.Fatalf("pending = %+v, want carol and dave", pending)
	}
	h.expect(t, http.StatusBadRequest, http.MethodPost, path+"/keys/grants", "bob",
		`{"grants":[`+grantBody('B', room.ID, 1, h.users["carol"], 'x')+`]}`, nil)
	grants := []string{}
	for _, p := range pending.Pending {
		if p.UserID >= 0 {
			t.Fatalf("pending names an account: %+v", p)
		}
		h.expect(t, http.StatusBadRequest, http.MethodPost, path+"/keys/grants", "bob",
			`{"grants":[`+grantBody('b', room.ID, 1, p.UserID, 'x')+`]}`, nil)
		grants = append(grants, grantBody('B', room.ID, 1, p.UserID, 'x'))
	}
	h.expect(t, http.StatusOK, http.MethodPost, path+"/keys/grants", "bob", `{"grants":[`+strings.Join(grants, ",")+`]}`, nil)

	// admin joins, so carol, who holds version 1, has a grant to fill.
	h.expect(t, http.StatusOK, http.MethodPut, path+"/members", "bob", userBody(h.users["admin"], member...), nil)
	h.drain()

	// What carol hears while dave writes, reacts, polls and types.
	msg := postMsg(t, h, path+"/messages", "dave", 'm')
	addReact(t, h, msg.ID, "dave", 'r')
	var poll chat.Message
	h.expect(t, http.StatusCreated, http.MethodPost, path+"/messages", "dave",
		pollBody('p', `{"allowChange":false,"anonymous":false,"resultsAfterClose":false}`), &poll)
	h.expect(t, http.StatusOK, http.MethodPut, pollPath(poll.ID, "/answer"), "dave", answerBody('a'), nil)
	h.expect(t, http.StatusNoContent, http.MethodPost, path+"/typing", "dave", "", nil)
	for _, evt := range h.drain() {
		data, err := json.Marshal(evt.Data)
		if err != nil {
			t.Fatal(err)
		}
		if leaks := leakedIDs(t, string(data), accounts); len(leaks) > 0 {
			t.Errorf("%s event leaks %v: %s", evt.Kind, leaks, data)
		}
	}

	// What carol reads.
	var channels chat.ListChannelsResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/channels", "carol", "", &channels)
	var carolSelf int64
	for _, c := range channels.Channels {
		if c.ID == room.ID {
			carolSelf = c.SelfID
		}
	}
	if carolSelf >= 0 {
		t.Fatalf("carol's selfId = %d, want a pseudonym", carolSelf)
	}
	var keys chat.GetChannelKeysResult
	h.expect(t, http.StatusOK, http.MethodGet, path+"/keys", "carol", "", &keys)
	if len(keys.Grants) != 1 || keys.Grants[0].UserID != carolSelf || keys.Grants[0].GrantedBy != room.SelfID {
		t.Errorf("carol's grants = %+v, want hers from bob, by pseudonym", keys.Grants)
	}
	for _, route := range []string{"/chat/channels", path + "/members", path + "/messages", path + "/keys",
		path + "/keys/pending", path + "/events", pollPath(poll.ID, "/answers")} {
		code, body := h.do(t, http.MethodGet, route, "carol", "")
		if code != http.StatusOK {
			t.Fatalf("GET %s as carol = %d %s", route, code, body)
		}
		if leaks := leakedIDs(t, body, accounts); len(leaks) > 0 {
			t.Errorf("GET %s as carol leaks %v: %s", route, leaks, body)
		}
	}

	// bob and an admin see the accounts behind the pseudonyms.
	for _, as := range []string{"bob", "admin"} {
		var members chat.ListMembersResult
		h.expect(t, http.StatusOK, http.MethodGet, path+"/members", as, "", &members)
		for _, m := range members.Members {
			if m.UserID <= 0 || accounts[m.UserID] != m.Name || m.PseudonymID >= 0 || m.Alias == "" {
				t.Errorf("%s sees %+v, want the account beside its pseudonym", as, m)
			}
		}
	}

	// Aliases: bob by account id, admin by pseudonym, carol her own by
	// pseudonym but nobody else's; a taken alias is a conflict, and a channel
	// that isn't anonymous has none.
	h.drain()
	var renamed chat.ListMembersResult
	h.expect(t, http.StatusOK, http.MethodPut, path+"/members/alias", "bob", `{"userId":`+strconv.FormatInt(h.users["dave"], 10)+`,"alias":"Fox"}`, &renamed)
	if h.heard(room.ID) == 0 {
		t.Error("setting an alias published no chat_channel_changed")
	}
	h.expect(t, http.StatusOK, http.MethodPut, path+"/members/alias", "admin", `{"userId":`+strconv.FormatInt(carolSelf, 10)+`,"alias":"Owl"}`, nil)
	h.expect(t, http.StatusOK, http.MethodPut, path+"/members/alias", "carol", `{"userId":`+strconv.FormatInt(carolSelf, 10)+`,"alias":"Wren"}`, nil)
	h.expect(t, http.StatusForbidden, http.MethodPut, path+"/members/alias", "carol", `{"userId":`+strconv.FormatInt(room.SelfID, 10)+`,"alias":"Mask"}`, nil)
	h.expect(t, http.StatusConflict, http.MethodPut, path+"/members/alias", "bob", `{"userId":`+strconv.FormatInt(carolSelf, 10)+`,"alias":"Fox"}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPut, path+"/members/alias", "bob", `{"userId":`+strconv.FormatInt(carolSelf, 10)+`,"alias":" "}`, nil)
	h.expect(t, http.StatusNotFound, http.MethodPut, path+"/members/alias", "bob", `{"userId":-1,"alias":"Ghost"}`, nil)
	var plain chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"plain"}`, &plain)
	h.expect(t, http.StatusBadRequest, http.MethodPut, "/chat/channels/"+strconv.FormatInt(plain.ID, 10)+"/members/alias", "bob",
		`{"userId":`+strconv.FormatInt(h.users["bob"], 10)+`,"alias":"Fox"}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPut, "/chat/channels/"+strconv.FormatInt(plain.ID, 10)+"/keys/me", "bob", channelKeysBody('B'), nil)

	var members chat.ListMembersResult
	h.expect(t, http.StatusOK, http.MethodGet, path+"/members", "carol", "", &members)
	aliases := []string{}
	for _, m := range members.Members {
		aliases = append(aliases, m.Name)
	}
	if !strings.Contains(strings.Join(aliases, ","), "Fox") || !strings.Contains(strings.Join(aliases, ","), "Wren") {
		t.Errorf("carol sees %v, want Fox and Wren among them", aliases)
	}

	// carol leaves by her pseudonym.
	h.expect(t, http.StatusOK, http.MethodDelete, path+"/members", "carol", `{"userId":`+strconv.FormatInt(carolSelf, 10)+`}`, nil)
	h.expect(t, http.StatusNotFound, http.MethodGet, path+"/members", "carol", "", nil)
}

// TestChatAnonymous_GroupsAliasesAndSteppingDown checks the edges of an
// anonymous channel (#2949) over HTTP: a member without manage_members gets
// every account a group reaches as an account row and no group's users, an
// alias is unique whatever its case and is never a username, and a manager
// who leaves reads the answer as the stranger they now are.
func TestChatAnonymous_GroupsAliasesAndSteppingDown(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	var room chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"masks","anonymous":true}`, &room)
	path := "/chat/channels/" + strconv.FormatInt(room.ID, 10)
	h.expect(t, http.StatusOK, http.MethodPut, path+"/members", "bob", `{"groupId":`+strconv.FormatInt(h.everyone, 10)+`,"permissions":["read_messages"]}`, nil)

	code, body := h.do(t, http.MethodGet, path+"/members", "carol", "")
	if code != http.StatusOK || strings.Contains(body, `"users"`) {
		t.Errorf("carol's members = %d %s, want no group's users", code, body)
	}
	var members chat.ListMembersResult
	if err := json.Unmarshal([]byte(body), &members); err != nil {
		t.Fatal(err)
	}
	accounts := 0
	for _, m := range members.Members {
		if m.GroupID == 0 {
			accounts++
		}
	}
	if accounts != len(h.users) {
		t.Errorf("carol sees %d accounts, want all %d everyone reaches", accounts, len(h.users))
	}

	rename := func(who, alias string) string {
		return `{"userId":` + strconv.FormatInt(h.users[who], 10) + `,"alias":"` + alias + `"}`
	}
	h.expect(t, http.StatusOK, http.MethodPut, path+"/members/alias", "bob", rename("dave", "Fox"), nil)
	h.expect(t, http.StatusConflict, http.MethodPut, path+"/members/alias", "bob", rename("carol", "FOX"), nil)
	h.expect(t, http.StatusConflict, http.MethodPut, path+"/members/alias", "bob", rename("carol", "Dave"), nil)

	h.expect(t, http.StatusOK, http.MethodPut, path+"/members", "bob", userBody(h.users["carol"], owner...), nil)
	var left chat.ListMembersResult
	h.expect(t, http.StatusOK, http.MethodDelete, path+"/members", "carol", userBody(h.users["carol"]), &left)
	for _, m := range left.Members {
		if m.UserID > 0 || m.Users != nil {
			t.Errorf("carol, gone, reads %+v", m)
		}
	}
}
