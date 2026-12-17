package vault_test

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"sync"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/vault"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

// keyOf is a well-formed vault key whose bytes are all fill.
func keyOf(fill byte) vault.Key {
	b := func(n int) []byte { return bytes.Repeat([]byte{fill}, n) }
	return vault.Key{
		WrappedByPassword: b(72), SaltPw: b(16),
		WrappedByPhrase: b(72), SaltRp: b(16),
		KdfParams: json.RawMessage(`{"alg":"argon2id13","opsLimit":3,"memLimit":67108864}`),
	}
}

// kdf is a kdfParams object: alg as raw JSON, and the Argon2id cost.
func kdf(alg string, opsLimit, memLimit int64) json.RawMessage {
	return json.RawMessage(fmt.Sprintf(`{"alg":%s,"opsLimit":%d,"memLimit":%d}`, alg, opsLimit, memLimit))
}

func itemOf(fill byte) vault.ItemFields {
	return vault.ItemFields{Ciphertext: bytes.Repeat([]byte{fill}, 40), Nonce: bytes.Repeat([]byte{fill}, 24), FormatVersion: 1}
}

// onEachBackend runs test against a SQLite database, and against PostgreSQL
// under `make test/db/postgres`, each with two accounts, bob and carol.
func onEachBackend(t *testing.T, test func(t *testing.T, database *db.DatabaseSqlc, bob, carol int64)) {
	t.Run("sqlite", func(t *testing.T) {
		database := dbtest.NewDB(t)
		bob, carol := addAccounts(t, database)
		test(t, database, bob, carol)
	})
	t.Run("postgres", func(t *testing.T) {
		database, err := db.ConnectToPostgres(dbtest.PostgresURL(t))
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = database.Db.Close() })
		bob, carol := addAccounts(t, database)
		test(t, database, bob, carol)
	})
}

// addAccounts adds bob and carol and returns their ids.
func addAccounts(t *testing.T, database *db.DatabaseSqlc) (int64, int64) {
	t.Helper()
	ids := make([]int64, 0, 2)
	for _, name := range []string{"bob", "carol"} {
		user, err := database.Queries.CreateUser(context.Background(), db.CreateUserParams{Username: name, PasswordHash: "h", RecoveryPhraseHash: "r"})
		if err != nil {
			t.Fatal(err)
		}
		ids = append(ids, user.ID)
	}
	return ids[0], ids[1]
}

func TestValidateKey(t *testing.T) {
	for name, edit := range map[string]func(*vault.Key){
		"no password wrap":      func(k *vault.Key) { k.WrappedByPassword = nil },
		"oversized wrap":        func(k *vault.Key) { k.WrappedByPassword = make([]byte, vault.MaxWrappedKeyBytes+1) },
		"short salt":            func(k *vault.Key) { k.SaltPw = k.SaltPw[:15] },
		"phrase wrap alone":     func(k *vault.Key) { k.SaltRp = nil },
		"phrase salt alone":     func(k *vault.Key) { k.WrappedByPhrase = nil },
		"empty phrase wrap":     func(k *vault.Key) { k.WrappedByPhrase = []byte{} },
		"kdf params not object": func(k *vault.Key) { k.KdfParams = json.RawMessage(`[1]`) },
		"no kdf params":         func(k *vault.Key) { k.KdfParams = nil },
		"unknown kdf":           func(k *vault.Key) { k.KdfParams = kdf(`"scrypt"`, 3, 64<<20) },
		"no kdf alg":            func(k *vault.Key) { k.KdfParams = json.RawMessage(`{"opsLimit":3,"memLimit":67108864}`) },
		"no kdf cost":           func(k *vault.Key) { k.KdfParams = json.RawMessage(`{"alg":"argon2id13"}`) },
		"fractional kdf passes": func(k *vault.Key) {
			k.KdfParams = json.RawMessage(`{"alg":"argon2id13","opsLimit":3.5,"memLimit":67108864}`)
		},
		"too few kdf passes":    func(k *vault.Key) { k.KdfParams = kdf(`"argon2id13"`, 2, 64<<20) },
		"too little kdf memory": func(k *vault.Key) { k.KdfParams = kdf(`"argon2id13"`, 3, 64<<20-1) },
		"too many kdf passes":   func(k *vault.Key) { k.KdfParams = kdf(`"argon2id13"`, 11, 64<<20) },
		"too much kdf memory":   func(k *vault.Key) { k.KdfParams = kdf(`"argon2id13"`, 3, 1<<30+1) },
	} {
		key := keyOf(1)
		edit(&key)
		if err := vault.ValidateKey(key); !errors.Is(err, vault.ErrInvalidKey) {
			t.Errorf("%s: ValidateKey = %v, want ErrInvalidKey", name, err)
		}
	}
	withoutPhrase := keyOf(1)
	withoutPhrase.WrappedByPhrase, withoutPhrase.SaltRp = nil, nil
	ceiling := keyOf(1)
	ceiling.KdfParams = kdf(`"argon2id13+hkdf-sha256+recovery"`, 10, 1<<30)
	split := keyOf(1)
	split.KdfParams = kdf(`"argon2id13+hkdf-sha256"`, 3, 64<<20)
	for _, key := range []vault.Key{keyOf(1), withoutPhrase, ceiling, split} {
		if err := vault.ValidateKey(key); err != nil {
			t.Errorf("ValidateKey(%v) = %v, want nil", key, err)
		}
	}
}

func TestValidateItem(t *testing.T) {
	for name, edit := range map[string]func(*vault.ItemFields){
		"no ciphertext":     func(f *vault.ItemFields) { f.Ciphertext = nil },
		"no nonce":          func(f *vault.ItemFields) { f.Nonce = nil },
		"oversized nonce":   func(f *vault.ItemFields) { f.Nonce = make([]byte, vault.MaxNonceBytes+1) },
		"no format version": func(f *vault.ItemFields) { f.FormatVersion = 0 },
	} {
		fields := itemOf(1)
		edit(&fields)
		if err := vault.ValidateItem(fields); !errors.Is(err, vault.ErrInvalidItem) {
			t.Errorf("%s: ValidateItem = %v, want ErrInvalidItem", name, err)
		}
	}
}

// TestKey creates, re-wraps and reads an account's vault key, and never lets
// a second create replace it.
func TestKey(t *testing.T) {
	onEachBackend(t, testKey)
}

func testKey(t *testing.T, database *db.DatabaseSqlc, bob, carol int64) {
	ctx := context.Background()
	q := database.Queries

	if _, err := vault.GetKey(vault.GetKeyParams{Ctx: ctx, Queries: q, UserID: bob}); !errors.Is(err, vault.ErrKeyNotFound) {
		t.Fatalf("GetKey before setup = %v, want ErrKeyNotFound", err)
	}
	invalid := keyOf(1)
	invalid.SaltPw = nil
	if _, err := vault.CreateKey(vault.CreateKeyParams{Ctx: ctx, Queries: q, UserID: bob, Key: invalid}); !errors.Is(err, vault.ErrInvalidKey) {
		t.Errorf("CreateKey with a bad key = %v, want ErrInvalidKey", err)
	}
	created, err := vault.CreateKey(vault.CreateKeyParams{Ctx: ctx, Queries: q, UserID: bob, Key: keyOf(1)})
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(created.WrappedByPassword, keyOf(1).WrappedByPassword) || string(created.KdfParams) != string(keyOf(1).KdfParams) {
		t.Errorf("CreateKey stored %+v", created)
	}
	if _, err := vault.CreateKey(vault.CreateKeyParams{Ctx: ctx, Queries: q, UserID: bob, Key: keyOf(2)}); !errors.Is(err, vault.ErrKeyExists) {
		t.Errorf("second CreateKey = %v, want ErrKeyExists", err)
	}

	// A credential change re-wraps the key bob has, and gives carol, who has
	// none, her first.
	for _, user := range []int64{bob, carol} {
		if err := vault.PutKey(vault.PutKeyParams{Ctx: ctx, Queries: q, UserID: user, Key: keyOf(3)}); err != nil {
			t.Fatal(err)
		}
		got, err := vault.GetKey(vault.GetKeyParams{Ctx: ctx, Queries: q, UserID: user})
		if err != nil || !bytes.Equal(got.WrappedByPassword, keyOf(3).WrappedByPassword) {
			t.Errorf("after PutKey user %d has %+v (%v), want the re-wrapped key", user, got, err)
		}
	}
	if err := vault.PutKey(vault.PutKeyParams{Ctx: ctx, Queries: q, UserID: bob, Key: invalid}); !errors.Is(err, vault.ErrInvalidKey) {
		t.Errorf("PutKey with a bad key = %v, want ErrInvalidKey", err)
	}
}

// TestItems drives an account's items, and checks another account reads
// every one of them as not found.
func TestItems(t *testing.T) {
	onEachBackend(t, testItems)
}

func testItems(t *testing.T, database *db.DatabaseSqlc, bob, carol int64) {
	ctx := context.Background()
	q := database.Queries

	if _, err := vault.CreateItem(vault.CreateItemParams{Ctx: ctx, Database: database, UserID: bob, Fields: itemOf(1)}); !errors.Is(err, vault.ErrKeyNotFound) {
		t.Fatalf("CreateItem with no vault = %v, want ErrKeyNotFound", err)
	}
	if _, err := vault.CreateKey(vault.CreateKeyParams{Ctx: ctx, Queries: q, UserID: bob, Key: keyOf(1)}); err != nil {
		t.Fatal(err)
	}
	if _, err := vault.CreateItem(vault.CreateItemParams{Ctx: ctx, Database: database, UserID: bob, Fields: vault.ItemFields{}}); !errors.Is(err, vault.ErrInvalidItem) {
		t.Errorf("CreateItem with an empty item = %v, want ErrInvalidItem", err)
	}
	first, err := vault.CreateItem(vault.CreateItemParams{Ctx: ctx, Database: database, UserID: bob, Fields: itemOf(1)})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := vault.CreateItem(vault.CreateItemParams{Ctx: ctx, Database: database, UserID: bob, Fields: itemOf(2)}); err != nil {
		t.Fatal(err)
	}
	id := first.ID

	listed, err := vault.ListItems(vault.ListItemsParams{Ctx: ctx, Queries: q, UserID: bob})
	if err != nil || len(listed.Items) != 2 || listed.Items[0].ID != id {
		t.Fatalf("ListItems = %+v (%v), want bob's two items oldest first", listed.Items, err)
	}
	if theirs, err := vault.ListItems(vault.ListItemsParams{Ctx: ctx, Queries: q, UserID: carol}); err != nil || theirs.Items == nil || len(theirs.Items) != 0 {
		t.Errorf("carol's ListItems = %#v (%v), want an empty, non-nil list", theirs.Items, err)
	}

	updated, err := vault.UpdateItem(vault.UpdateItemParams{Ctx: ctx, Database: database, UserID: bob, ID: id, Fields: itemOf(3)})
	if err != nil || !bytes.Equal(updated.Ciphertext, itemOf(3).Ciphertext) {
		t.Errorf("UpdateItem = %+v (%v)", updated, err)
	}
	if _, err := vault.UpdateItem(vault.UpdateItemParams{Ctx: ctx, Database: database, UserID: bob, ID: id, Fields: vault.ItemFields{}}); !errors.Is(err, vault.ErrInvalidItem) {
		t.Errorf("UpdateItem with an empty item = %v, want ErrInvalidItem", err)
	}

	// Carol reaches none of bob's items, and changes none.
	if _, err := vault.GetItem(vault.GetItemParams{Ctx: ctx, Queries: q, UserID: carol, ID: id}); !errors.Is(err, vault.ErrItemNotFound) {
		t.Errorf("carol GetItem = %v, want ErrItemNotFound", err)
	}
	if _, err := vault.UpdateItem(vault.UpdateItemParams{Ctx: ctx, Database: database, UserID: carol, ID: id, Fields: itemOf(4)}); !errors.Is(err, vault.ErrItemNotFound) {
		t.Errorf("carol UpdateItem = %v, want ErrItemNotFound", err)
	}
	if err := vault.DeleteItem(vault.DeleteItemParams{Ctx: ctx, Queries: q, UserID: carol, ID: id}); !errors.Is(err, vault.ErrItemNotFound) {
		t.Errorf("carol DeleteItem = %v, want ErrItemNotFound", err)
	}
	got, err := vault.GetItem(vault.GetItemParams{Ctx: ctx, Queries: q, UserID: bob, ID: id})
	if err != nil || !bytes.Equal(got.Ciphertext, itemOf(3).Ciphertext) {
		t.Errorf("bob GetItem after carol's attempts = %+v (%v)", got, err)
	}

	if err := vault.DeleteItem(vault.DeleteItemParams{Ctx: ctx, Queries: q, UserID: bob, ID: id}); err != nil {
		t.Fatal(err)
	}
	if err := vault.DeleteItem(vault.DeleteItemParams{Ctx: ctx, Queries: q, UserID: bob, ID: id}); !errors.Is(err, vault.ErrItemNotFound) {
		t.Errorf("second DeleteItem = %v, want ErrItemNotFound", err)
	}
}

// TestDeleteVault removes one account's items and key and leaves another's.
func TestDeleteVault(t *testing.T) {
	onEachBackend(t, testDeleteVault)
}

func testDeleteVault(t *testing.T, database *db.DatabaseSqlc, bob, carol int64) {
	ctx := context.Background()
	q := database.Queries
	for _, user := range []int64{bob, carol} {
		if _, err := vault.CreateKey(vault.CreateKeyParams{Ctx: ctx, Queries: q, UserID: user, Key: keyOf(1)}); err != nil {
			t.Fatal(err)
		}
		if _, err := vault.CreateItem(vault.CreateItemParams{Ctx: ctx, Database: database, UserID: user, Fields: itemOf(1)}); err != nil {
			t.Fatal(err)
		}
	}
	if err := vault.DeleteVault(vault.DeleteVaultParams{Ctx: ctx, Database: database, UserID: bob}); err != nil {
		t.Fatal(err)
	}
	if _, err := vault.GetKey(vault.GetKeyParams{Ctx: ctx, Queries: q, UserID: bob}); !errors.Is(err, vault.ErrKeyNotFound) {
		t.Errorf("bob's key after DeleteVault: %v, want ErrKeyNotFound", err)
	}
	if listed, _ := vault.ListItems(vault.ListItemsParams{Ctx: ctx, Queries: q, UserID: bob}); len(listed.Items) != 0 {
		t.Errorf("bob has %d items after DeleteVault, want 0", len(listed.Items))
	}
	if listed, _ := vault.ListItems(vault.ListItemsParams{Ctx: ctx, Queries: q, UserID: carol}); len(listed.Items) != 1 {
		t.Errorf("carol has %d items after bob's DeleteVault, want 1", len(listed.Items))
	}
	// Starting over is allowed, and deleting nothing is not an error.
	if err := vault.DeleteVault(vault.DeleteVaultParams{Ctx: ctx, Database: database, UserID: bob}); err != nil {
		t.Errorf("DeleteVault with no vault = %v", err)
	}
	if _, err := vault.CreateKey(vault.CreateKeyParams{Ctx: ctx, Queries: q, UserID: bob, Key: keyOf(2)}); err != nil {
		t.Errorf("CreateKey after DeleteVault = %v", err)
	}
}

func TestPublishChanged(t *testing.T) {
	bus := eventbus.New()
	events, unsubscribe := bus.Subscribe("vaultutil-test")
	defer unsubscribe()
	vault.PublishChanged(vault.PublishChangedParams{EventBus: bus, UserID: 4, ItemID: 9})
	vault.PublishChanged(vault.PublishChangedParams{UserID: 4})
	evt := <-events
	if data, ok := evt.Data.(eventbus.VaultChanged); evt.Kind != eventbus.EventVaultChanged || !ok || data != (eventbus.VaultChanged{ItemID: 9, UserID: 4}) {
		t.Errorf("published %+v, want vault_changed for item 9 of user 4", evt)
	}
}

func TestCreateItemConcurrent(t *testing.T) {
	onEachBackend(t, testCreateItemConcurrent)
}

// testCreateItemConcurrent creates items from many goroutines at once. On
// SQLite a transaction that reads before it writes fails with SQLITE_BUSY the
// moment another writer commits in between, which was a 500 on a vault item
// create that happened to land beside any other write.
func testCreateItemConcurrent(t *testing.T, database *db.DatabaseSqlc, bob, carol int64) {
	ctx := context.Background()
	for _, user := range []int64{bob, carol} {
		if _, err := vault.CreateKey(vault.CreateKeyParams{Ctx: ctx, Queries: database.Queries, UserID: user, Key: keyOf(1)}); err != nil {
			t.Fatal(err)
		}
	}
	const writers = 16
	errs := make(chan error, writers*5)
	var wg sync.WaitGroup
	for w := 0; w < writers; w++ {
		user := bob
		if w%2 == 1 {
			user = carol
		}
		wg.Add(1)
		go func() {
			defer wg.Done()
			for range 5 {
				_, err := vault.CreateItem(vault.CreateItemParams{Ctx: ctx, Database: database, UserID: user, Fields: itemOf(1)})
				errs <- err
			}
		}()
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		if err != nil {
			t.Errorf("CreateItem beside other writers: %v", err)
		}
	}
}

func TestETagMatches(t *testing.T) {
	const current = `"abcdef0123456789"`
	for _, tc := range []struct {
		name    string
		ifMatch string
		want    bool
	}{
		{"exact strong match", current, true},
		{"wildcard", "*", true},
		{"padded wildcard", "  *  ", true},
		{"list containing match", `"other", "abcdef0123456789", "third"`, true},
		{"weak tag before strong match", `W/"abcdef0123456789", "abcdef0123456789"`, true},
		{"weak tag alone rejected", `W/"abcdef0123456789"`, false},
		{"different tag", `"0000000000000000"`, false},
		{"empty header", "", false},
		{"unquoted tag rejected", `abcdef0123456789`, false},
		{"unclosed quote rejected", `"abcdef0123456789`, false},
		{"trailing junk rejected", `"abcdef0123456789"junk`, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := vault.ETagMatches(tc.ifMatch, current); got != tc.want {
				t.Errorf("ETagMatches(%q, %q) = %v, want %v", tc.ifMatch, current, got, tc.want)
			}
		})
	}
}

// TestUpdateItemIfMatch checks atomic compare-and-set updates under concurrent
// writers: exactly one writer holding the same ETag wins and the rest get
// ErrPreconditionFailed without overwriting the winner's ciphertext (#3206).
func TestUpdateItemIfMatch(t *testing.T) {
	database := dbtest.NewDB(t)
	bob, carol := addAccounts(t, database)
	ctx := context.Background()
	if _, err := vault.CreateKey(vault.CreateKeyParams{Ctx: ctx, Queries: database.Queries, UserID: bob, Key: keyOf(1)}); err != nil {
		t.Fatal(err)
	}
	created, err := vault.CreateItem(vault.CreateItemParams{Ctx: ctx, Database: database, UserID: bob, Fields: itemOf(1)})
	if err != nil {
		t.Fatal(err)
	}
	initialETag := vault.ItemETag(created)

	// Stale ETag fails and leaves ciphertext untouched.
	if _, err := vault.UpdateItem(vault.UpdateItemParams{
		Ctx: ctx, Database: database, UserID: bob, ID: created.ID, Fields: itemOf(2), IfMatch: `"stale"`,
	}); !errors.Is(err, vault.ErrPreconditionFailed) {
		t.Fatalf("stale IfMatch = %v, want ErrPreconditionFailed", err)
	}
	// Another account gets ErrItemNotFound even with the real ETag.
	if _, err := vault.UpdateItem(vault.UpdateItemParams{
		Ctx: ctx, Database: database, UserID: carol, ID: created.ID, Fields: itemOf(2), IfMatch: initialETag,
	}); !errors.Is(err, vault.ErrItemNotFound) {
		t.Fatalf("carol IfMatch = %v, want ErrItemNotFound", err)
	}

	// Race several concurrent writers using initialETag: exactly one succeeds.
	const contenders = 8
	results := make(chan error, contenders)
	var wg sync.WaitGroup
	for i := range contenders {
		wg.Add(1)
		go func(fill byte) {
			defer wg.Done()
			_, err := vault.UpdateItem(vault.UpdateItemParams{
				Ctx: ctx, Database: database, UserID: bob, ID: created.ID, Fields: itemOf(fill), IfMatch: initialETag,
			})
			results <- err
		}(byte(10 + i))
	}
	wg.Wait()
	close(results)
	var wins, conflicts int
	for err := range results {
		switch {
		case err == nil:
			wins++
		case errors.Is(err, vault.ErrPreconditionFailed):
			conflicts++
		default:
			t.Errorf("unexpected error from concurrent If-Match update: %v", err)
		}
	}
	if wins != 1 || conflicts != contenders-1 {
		t.Errorf("concurrent If-Match outcomes: wins=%d conflicts=%d, want 1 and %d", wins, conflicts, contenders-1)
	}
}
