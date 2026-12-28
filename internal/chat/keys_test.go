package chat_test

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"testing"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
)

// keyTestSigner is the Ed25519 key behind sampleKeys(fill), from a seed of fill
// bytes, so a fixture can sign grants the Quark verifies.
func keyTestSigner(fill byte) ed25519.PrivateKey {
	return ed25519.NewKeyFromSeed(bytes.Repeat([]byte{fill}, ed25519.SeedSize))
}

// sampleKeys is a well-formed identity whose bytes are filled with fill, so
// two accounts' keys are told apart; its signing key is keyTestSigner(fill)'s.
func sampleKeys(fill byte) chat.Keys {
	b := func(n int) []byte { return bytes.Repeat([]byte{fill}, n) }
	return chat.Keys{
		BoxPublicKey:      b(chat.PublicKeyBytes),
		SignPublicKey:     keyTestSigner(fill).Public().(ed25519.PublicKey),
		KemPublicKey:      b(chat.KemPublicKeyBytes),
		WrappedByPassword: b(104),
		SaltPw:            b(chat.SaltBytes),
		WrappedByPhrase:   b(104),
		SaltRp:            b(chat.SaltBytes),
		KdfParams:         json.RawMessage(`{"alg":"argon2id13","opsLimit":3,"memLimit":67108864}`),
	}
}

func TestValidateKeys(t *testing.T) {
	t.Parallel()
	cases := map[string]func(*chat.Keys){
		"short box key":          func(k *chat.Keys) { k.BoxPublicKey = k.BoxPublicKey[:31] },
		"long sign key":          func(k *chat.Keys) { k.SignPublicKey = append(k.SignPublicKey, 0) },
		"X25519-sized KEM key":   func(k *chat.Keys) { k.KemPublicKey = k.KemPublicKey[:chat.PublicKeyBytes] },
		"no password wrap":       func(k *chat.Keys) { k.WrappedByPassword = nil },
		"oversized wrap":         func(k *chat.Keys) { k.WrappedByPassword = make([]byte, chat.MaxWrappedKeyBytes+1) },
		"short salt":             func(k *chat.Keys) { k.SaltPw = k.SaltPw[:8] },
		"phrase wrap, no salt":   func(k *chat.Keys) { k.SaltRp = nil },
		"phrase salt, no wrap":   func(k *chat.Keys) { k.WrappedByPhrase = nil },
		"kdf params not object":  func(k *chat.Keys) { k.KdfParams = json.RawMessage(`[1]`) },
		"kdf params missing":     func(k *chat.Keys) { k.KdfParams = nil },
		"kdf params too long":    func(k *chat.Keys) { k.KdfParams = json.RawMessage(`{"a":"` + string(make([]byte, 600)) + `"}`) },
		"kdf params not json":    func(k *chat.Keys) { k.KdfParams = json.RawMessage(`{`) },
		"empty phrase wrap pair": func(k *chat.Keys) { k.WrappedByPhrase, k.SaltRp = []byte{}, []byte{} },
	}
	for name, mutate := range cases {
		keys := sampleKeys(1)
		mutate(&keys)
		if err := chat.ValidateKeys(keys); !errors.Is(err, chat.ErrInvalidKeys) {
			t.Errorf("%s: ValidateKeys = %v, want ErrInvalidKeys", name, err)
		}
	}
	if err := chat.ValidateKeys(sampleKeys(1)); err != nil {
		t.Errorf("well-formed keys: %v", err)
	}
	// PutKeys decides whether keys without a KEM key keep the stored one.
	noKem := sampleKeys(1)
	noKem.KemPublicKey = nil
	if err := chat.ValidateKeys(noKem); err != nil {
		t.Errorf("keys without a KEM key: %v", err)
	}
	noPhrase := sampleKeys(1)
	noPhrase.WrappedByPhrase, noPhrase.SaltRp = nil, nil
	if err := chat.ValidateKeys(noPhrase); err != nil {
		t.Errorf("keys without a phrase wrap: %v", err)
	}
}

func TestPutAndGetKeys(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	ctx := context.Background()
	q := f.database.Queries

	if _, err := chat.GetKeys(chat.GetKeysParams{Ctx: ctx, Queries: q, UserID: f.users["bob"]}); !errors.Is(err, chat.ErrKeysNotFound) {
		t.Fatalf("GetKeys before any = %v, want ErrKeysNotFound", err)
	}
	put, err := chat.PutKeys(chat.PutKeysParams{Ctx: ctx, Queries: q, UserID: f.users["bob"], Keys: sampleKeys(1)})
	if err != nil {
		t.Fatal(err)
	}
	// Without a phrase wrap, which a key made at a later sign-in lacks.
	replacement := sampleKeys(2)
	replacement.WrappedByPhrase, replacement.SaltRp = nil, nil
	if _, err := chat.PutKeys(chat.PutKeysParams{Ctx: ctx, Queries: q, UserID: f.users["bob"], Keys: replacement}); err != nil {
		t.Fatal(err)
	}
	got, err := chat.GetKeys(chat.GetKeysParams{Ctx: ctx, Queries: q, UserID: f.users["bob"]})
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(got.Keys.BoxPublicKey, replacement.BoxPublicKey) || got.Keys.WrappedByPhrase != nil || got.Keys.SaltRp != nil {
		t.Errorf("GetKeys after replace = %+v, want the replacement with no phrase wrap", got.Keys)
	}
	if !got.Keys.CreatedAt.Equal(put.CreatedAt) {
		t.Errorf("replace moved created_at from %v to %v", put.CreatedAt, got.Keys.CreatedAt)
	}
	if _, err := chat.PutKeys(chat.PutKeysParams{Ctx: ctx, Queries: q, UserID: f.users["bob"], Keys: chat.Keys{}}); !errors.Is(err, chat.ErrInvalidKeys) {
		t.Errorf("PutKeys of empty keys = %v, want ErrInvalidKeys", err)
	}
}

// TestGetPublicKeys_OnlyPublicHalf checks another account sees the public
// keys and nothing wrapped, and nothing at all for an inactive account.
func TestGetPublicKeys_OnlyPublicHalf(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	ctx := context.Background()
	q := f.database.Queries
	if _, err := chat.PutKeys(chat.PutKeysParams{Ctx: ctx, Queries: q, UserID: f.users["bob"], Keys: sampleKeys(3)}); err != nil {
		t.Fatal(err)
	}

	got, err := chat.GetPublicKeys(chat.GetPublicKeysParams{Ctx: ctx, Queries: q, UserID: f.users["bob"]})
	if err != nil {
		t.Fatal(err)
	}
	encoded, _ := json.Marshal(got)
	var fields map[string]any
	_ = json.Unmarshal(encoded, &fields)
	if len(fields) != 4 || fields["boxPublicKey"] == nil || fields["signPublicKey"] == nil || fields["kemPublicKey"] == nil || fields["userId"] == nil {
		t.Errorf("public keys = %s, want only userId, boxPublicKey, signPublicKey and kemPublicKey", encoded)
	}

	if _, err := chat.GetPublicKeys(chat.GetPublicKeysParams{Ctx: ctx, Queries: q, UserID: f.users["carol"]}); !errors.Is(err, chat.ErrKeysNotFound) {
		t.Errorf("carol without keys = %v, want ErrKeysNotFound", err)
	}
	if n, err := q.SetUserStatus(ctx, db.SetUserStatusParams{Username: "bob", FromStatus: authutil.StatusActive, ToStatus: authutil.StatusDisabled}); err != nil || n != 1 {
		t.Fatalf("disable bob: rows=%d err=%v", n, err)
	}
	if _, err := chat.GetPublicKeys(chat.GetPublicKeysParams{Ctx: ctx, Queries: q, UserID: f.users["bob"]}); !errors.Is(err, chat.ErrKeysNotFound) {
		t.Errorf("disabled bob = %v, want ErrKeysNotFound", err)
	}
}

// TestDeleteUser_RemovesChatKeys checks a deleted account's chat identity
// goes with it, whichever deletion path ran: the admin's and the account's
// own both go through authutil.DeleteUser.
func TestDeleteUser_RemovesChatKeys(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	ctx := context.Background()
	q := f.database.Queries
	if _, err := chat.PutKeys(chat.PutKeysParams{Ctx: ctx, Queries: q, UserID: f.users["bob"], Keys: sampleKeys(4)}); err != nil {
		t.Fatal(err)
	}
	if _, err := authutil.DeleteUser(ctx, authutil.DeleteUserParams{Database: f.database, ActorUserID: f.users["admin"], Username: "bob"}); err != nil {
		t.Fatal(err)
	}
	var n int
	if err := f.database.Db.QueryRow(`SELECT COUNT(*) FROM user_chat_keys WHERE user_id = $1`, f.users["bob"]).Scan(&n); err != nil {
		t.Fatal(err)
	}
	if n != 0 {
		t.Errorf("bob's chat keys survived his deletion: %d rows", n)
	}
}

// keysBody is a well-formed PUT /chat/keys/me body whose bytes are all fill,
// but for the signing key, which is signer(fill)'s.
func keysBody(fill byte, withPhrase bool) string {
	b := func(n int) string {
		return base64.StdEncoding.EncodeToString([]byte(strings.Repeat(string(rune(fill)), n)))
	}
	sign := base64.StdEncoding.EncodeToString(signer(fill).Public().(ed25519.PublicKey))
	body := `{"boxPublicKey":"` + b(32) + `","signPublicKey":"` + sign + `","kemPublicKey":"` + b(chat.KemPublicKeyBytes) +
		`","wrappedByPassword":"` + b(104) + `","saltPw":"` + b(16) + `"`
	if withPhrase {
		body += `,"wrappedByPhrase":"` + b(104) + `","saltRp":"` + b(16) + `"`
	}
	return body + `,"kdfParams":{"alg":"argon2id13","opsLimit":3,"memLimit":67108864}}`
}

func TestChatKeys_MineAndOthers(t *testing.T) {
	t.Parallel()
	h := newHarness(t)

	h.expect(t, http.StatusNotFound, http.MethodGet, "/chat/keys/me", "bob", "", nil)
	h.expect(t, http.StatusBadRequest, http.MethodPut, "/chat/keys/me", "bob", `{"boxPublicKey":"AAAA"}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPut, "/chat/keys/me", "bob",
		`{"pad":"`+strings.Repeat("x", 9<<10)+`"}`, nil)

	var stored map[string]any
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", "bob", keysBody('b', true), &stored)
	var mine map[string]any
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/keys/me", "bob", "", &mine)
	for _, field := range []string{"boxPublicKey", "signPublicKey", "kemPublicKey", "wrappedByPassword", "saltPw", "wrappedByPhrase", "saltRp", "kdfParams"} {
		if mine[field] == nil {
			t.Errorf("GET /chat/keys/me lacks %s: %v", field, mine)
		}
	}
	if params, _ := mine["kdfParams"].(map[string]any); params["alg"] != "argon2id13" {
		t.Errorf("kdfParams = %v, want the object that was stored", mine["kdfParams"])
	}

	// Another account sees the public half and nothing wrapped.
	var theirs map[string]any
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/keys/"+strconv.FormatInt(h.users["bob"], 10), "carol", "", &theirs)
	if len(theirs) != 4 || theirs["boxPublicKey"] != mine["boxPublicKey"] || theirs["signPublicKey"] != mine["signPublicKey"] || theirs["kemPublicKey"] != mine["kemPublicKey"] {
		t.Errorf("carol's view of bob's keys = %v, want only userId and the three public keys", theirs)
	}
	h.expect(t, http.StatusNotFound, http.MethodGet, "/chat/keys/"+strconv.FormatInt(h.users["carol"], 10), "bob", "", nil)
	h.expect(t, http.StatusNotFound, http.MethodGet, "/chat/keys/nope", "bob", "", nil)

	// A caller with no account can't have keys.
	h.expect(t, http.StatusUnauthorized, http.MethodGet, "/chat/keys/me", "stranger", "", nil)
}

// TestCreateKeyVersion_ConcurrentLoserIsVersionConflict has two members create
// version 1 of a keyless channel at the same moment: one wins and the other
// gets ErrVersionConflict (#3188).
func TestCreateKeyVersion_ConcurrentLoserIsVersionConflict(t *testing.T) {
	t.Parallel()
	f := newFixtureOn(t, dbtest.NewDB(t))
	f.publishKeys(t, "bob", "carol")
	for round := range keyCreateRounds() {
		channel := f.create(t, "bob", fmt.Sprintf("design-%d", round))
		if err := f.set(t, "bob", channel.ID, f.users["carol"], 0, chat.PresetMember); err != nil {
			t.Fatal(err)
		}
		names := []string{"bob", "carol"}
		errs := make([]error, len(names))
		start := make(chan struct{})
		var done sync.WaitGroup
		for i, name := range names {
			done.Go(func() {
				<-start
				_, errs[i] = f.createVersion(name, channel.ID, 1)
			})
		}
		close(start)
		done.Wait()

		won := 0
		for _, err := range errs {
			switch {
			case err == nil:
				won++
			case !errors.Is(err, chat.ErrVersionConflict):
				t.Fatalf("round %d: %v; want nil or ErrVersionConflict", round, err)
			}
		}
		if won != 1 {
			t.Fatalf("round %d: %d winners (%v); want 1", round, won, errs)
		}
	}
}

func b64(fill byte, n int) string {
	return base64.StdEncoding.EncodeToString([]byte(strings.Repeat(string(rune(fill)), n)))
}

// signer is the Ed25519 key keysBody(fill) publishes.
func signer(fill byte) ed25519.PrivateKey {
	return ed25519.NewKeyFromSeed([]byte(strings.Repeat(string(rune(fill)), ed25519.SeedSize)))
}

// grantSignature is the account with keysBody(by)'s signature over a grant
// of a sealed key of fill bytes, the way the app signs one.
func grantSignature(by byte, channelID, version, userID int64, fill byte) string {
	sealed := []byte(strings.Repeat(string(rune(fill)), chat.SealedKeyBytes))
	return base64.StdEncoding.EncodeToString(ed25519.Sign(signer(by), chat.GrantMessage(channelID, version, userID, sealed)))
}

// grantBody is one grant in an upload, signed by the account with
// keysBody(by).
func grantBody(by byte, channelID, version, userID int64, fill byte) string {
	return `{"version":` + strconv.FormatInt(version, 10) + `,"userId":` + strconv.FormatInt(userID, 10) +
		`,"sealedKey":"` + b64(fill, chat.SealedKeyBytes) + `","signature":"` + grantSignature(by, channelID, version, userID, fill) + `"}`
}

// createKeyBody is a POST /keys body for version, with the caller's own grant
// signed by keysBody(by).
func createKeyBody(by byte, channelID, version, userID int64) string {
	return `{"version":` + strconv.FormatInt(version, 10) + `,"sealedKey":"` + b64(by, chat.SealedKeyBytes) +
		`","signature":"` + grantSignature(by, channelID, version, userID, by) + `"}`
}

// TestChatChannelKeys_Distribution walks general's key from bob starting it
// to carol receiving it, and keeps a non-member out of a private channel.
func TestChatChannelKeys_Distribution(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", "bob", keysBody('b', false), nil)
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", "carol", keysBody('c', false), nil)

	var channels chat.ListChannelsResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/channels", "bob", "", &channels)
	general := channels.Channels[0].ID
	keysPath := "/chat/channels/" + strconv.FormatInt(general, 10) + "/keys"

	var keys chat.GetChannelKeysResult
	h.expect(t, http.StatusOK, http.MethodGet, keysPath, "bob", "", &keys)
	if keys.CurrentVersion != 0 {
		t.Fatalf("general starts with keys: %+v", keys)
	}
	// A signature that isn't the caller's is refused before anything else.
	h.expect(t, http.StatusBadRequest, http.MethodPost, keysPath, "bob", createKeyBody('c', general, 1, h.users["bob"]), nil)
	var created chat.CreateKeyVersionResult
	h.expect(t, http.StatusOK, http.MethodPost, keysPath, "bob", createKeyBody('b', general, 1, h.users["bob"]), &created)
	h.expect(t, http.StatusConflict, http.MethodPost, keysPath, "carol", createKeyBody('c', general, 1, h.users["carol"]), nil)

	var pending chat.ListPendingGrantsResult
	h.expect(t, http.StatusOK, http.MethodGet, keysPath+"/pending", "bob", "", &pending)
	if len(pending.Pending) != 1 || pending.Pending[0].UserID != h.users["carol"] {
		t.Fatalf("pending = %+v, want carol", pending)
	}
	h.expect(t, http.StatusForbidden, http.MethodPost, keysPath+"/grants", "carol",
		`{"grants":[`+grantBody('c', general, 1, h.users["bob"], 'c')+`]}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPost, keysPath+"/grants", "bob",
		`{"grants":[`+grantBody('b', general+1, 1, h.users["carol"], 'x')+`]}`, nil)
	h.expect(t, http.StatusOK, http.MethodPost, keysPath+"/grants", "bob",
		`{"grants":[`+grantBody('b', general, 1, h.users["carol"], 'x')+`]}`, nil)
	h.expect(t, http.StatusOK, http.MethodGet, keysPath, "carol", "", &keys)
	if len(keys.Grants) != 1 || keys.Grants[0].GrantedBy != h.users["bob"] {
		t.Errorf("carol's grants = %+v", keys.Grants)
	}

	// carol rejects her grant: she is pending again, and only once.
	h.expect(t, http.StatusOK, http.MethodDelete, keysPath+"/grants/1?format=2", "carol", "", nil)
	h.expect(t, http.StatusOK, http.MethodGet, keysPath, "carol", "", &keys)
	if len(keys.Grants) != 0 {
		t.Errorf("carol's grants after rejecting = %+v", keys.Grants)
	}
	h.expect(t, http.StatusNotFound, http.MethodDelete, keysPath+"/grants/1?format=2", "carol", "", nil)
	h.expect(t, http.StatusNotFound, http.MethodDelete, keysPath+"/grants/x?format=2", "carol", "", nil)
	h.expect(t, http.StatusOK, http.MethodGet, keysPath+"/pending", "bob", "", &pending)
	if len(pending.Pending) != 1 || pending.Pending[0].UserID != h.users["carol"] {
		t.Errorf("pending after carol rejected = %+v, want carol", pending)
	}

	eventPath := "/chat/channels/" + strconv.FormatInt(channels.Channels[0].ID, 10) + "/events"
	signature := `{"signature":"` + b64('s', chat.SignatureBytes) + `"}`
	signPath := eventPath + "/" + strconv.FormatInt(created.Event.ID, 10) + "/signature"
	h.expect(t, http.StatusNotFound, http.MethodPut, signPath, "carol", signature, nil)
	h.heard(channels.Channels[0].ID)
	h.expect(t, http.StatusOK, http.MethodPut, signPath, "bob", signature, nil)
	if h.heard(channels.Channels[0].ID) == 0 {
		t.Error("signing an event wasn't announced to the members")
	}
	h.expect(t, http.StatusConflict, http.MethodPut, signPath, "bob", signature, nil)
	var events chat.ListEventsResult
	h.expect(t, http.StatusOK, http.MethodGet, eventPath, "carol", "", &events)
	if len(events.Events) != 1 || events.Events[0].Kind != chat.EventKeyCreated || events.Events[0].Signature == nil {
		t.Errorf("events = %+v", events.Events)
	}

	var private chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"secret"}`, &private)
	privatePath := "/chat/channels/" + strconv.FormatInt(private.ID, 10)
	for _, as := range []string{"carol", "admin"} {
		h.expect(t, http.StatusNotFound, http.MethodGet, privatePath+"/keys", as, "", nil)
		h.expect(t, http.StatusNotFound, http.MethodGet, privatePath+"/keys/pending", as, "", nil)
		h.expect(t, http.StatusNotFound, http.MethodGet, privatePath+"/events", as, "", nil)
		h.expect(t, http.StatusNotFound, http.MethodPost, privatePath+"/keys/grants", as,
			`{"grants":[`+grantBody('c', private.ID, 1, h.users["bob"], 'c')+`]}`, nil)
		h.expect(t, http.StatusNotFound, http.MethodPost, privatePath+"/keys/regenerate", as,
			createKeyBody('c', private.ID, 2, h.users[as]), nil)
	}
}

// TestChatChannelKeys_AdminRegenerates lets an admin open general after bob
// created version 1 and went offline (#3455). Carol cannot. The new version
// is a signed key_created event, and uploading grants does not need bob.
// Regenerating shares the key-version rate limit.
func TestChatChannelKeys_AdminRegenerates(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", "bob", keysBody('b', false), nil)
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", "carol", keysBody('c', false), nil)
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", "admin", keysBody('a', false), nil)

	var channels chat.ListChannelsResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/channels", "bob", "", &channels)
	general := channels.Channels[0].ID
	keysPath := "/chat/channels/" + strconv.FormatInt(general, 10) + "/keys"
	h.expect(t, http.StatusOK, http.MethodPost, keysPath, "bob", createKeyBody('b', general, 1, h.users["bob"]), nil)

	h.expect(t, http.StatusForbidden, http.MethodPost, keysPath+"/regenerate", "carol",
		createKeyBody('c', general, 2, h.users["carol"]), nil)
	h.expect(t, http.StatusConflict, http.MethodPost, keysPath, "admin",
		createKeyBody('a', general, 2, h.users["admin"]), nil)

	var created chat.CreateKeyVersionResult
	h.expect(t, http.StatusOK, http.MethodPost, keysPath+"/regenerate", "admin",
		createKeyBody('a', general, 2, h.users["admin"]), &created)
	if created.Event.Kind != chat.EventKeyCreated || created.Version.Version != 2 || created.Event.ActorID != h.users["admin"] {
		t.Errorf("regenerate = version %+v event %+v", created.Version, created.Event)
	}

	var pending chat.ListPendingGrantsResult
	h.expect(t, http.StatusOK, http.MethodGet, keysPath+"/pending", "admin", "", &pending)
	pendingUsers := map[int64]map[int64]bool{}
	for _, p := range pending.Pending {
		if pendingUsers[p.Version] == nil {
			pendingUsers[p.Version] = map[int64]bool{}
		}
		pendingUsers[p.Version][p.UserID] = true
	}
	if pendingUsers[1] != nil || !pendingUsers[2][h.users["bob"]] || !pendingUsers[2][h.users["carol"]] {
		t.Fatalf("pending = %+v, want bob and carol for version 2 only", pending.Pending)
	}
	h.expect(t, http.StatusOK, http.MethodPost, keysPath+"/grants", "admin",
		`{"grants":[`+grantBody('a', general, 2, h.users["carol"], 'x')+`]}`, nil)
	var keys chat.GetChannelKeysResult
	h.expect(t, http.StatusOK, http.MethodGet, keysPath, "carol", "", &keys)
	if len(keys.Grants) != 1 || keys.Grants[0].Version != 2 || keys.Grants[0].GrantedBy != h.users["admin"] {
		t.Errorf("carol's grants = %+v, want version 2 from admin", keys.Grants)
	}

	h.setRateLimiter(ratelimitutil.NewWithRate(0, 1))
	h.expect(t, http.StatusOK, http.MethodPost, keysPath+"/regenerate", "admin",
		createKeyBody('a', general, 3, h.users["admin"]), nil)
	h.expect(t, http.StatusTooManyRequests, http.MethodPost, keysPath+"/regenerate", "admin",
		createKeyBody('a', general, 4, h.users["admin"]), nil)
	h.expect(t, http.StatusTooManyRequests, http.MethodPost, keysPath, "admin",
		createKeyBody('a', general, 4, h.users["admin"]), nil)
	h.expect(t, http.StatusConflict, http.MethodPost, keysPath, "carol",
		createKeyBody('c', general, 4, h.users["carol"]), nil)
}
