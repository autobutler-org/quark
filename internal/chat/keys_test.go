package chat_test

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"encoding/json"
	"errors"
	"testing"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/authutil"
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
