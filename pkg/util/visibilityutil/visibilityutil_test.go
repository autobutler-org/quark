package visibilityutil_test

import (
	"context"
	"encoding/base64"
	"errors"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
)

func newUser(t *testing.T, queries db.Querier, name string) int64 {
	t.Helper()
	user, err := queries.CreateUser(context.Background(), db.CreateUserParams{
		Username: name, PasswordHash: "h", RecoveryPhraseHash: "r",
	})
	if err != nil {
		t.Fatal(err)
	}
	return user.ID
}

func load(t *testing.T, queries db.Querier, userID int64, unlocked bool) visibilityutil.View {
	t.Helper()
	result, err := visibilityutil.Load(visibilityutil.LoadParams{
		Ctx: context.Background(), Queries: queries, UserID: userID, Unlocked: unlocked,
	})
	if err != nil {
		t.Fatal(err)
	}
	return result.View
}

func mark(t *testing.T, queries db.Querier, userID int64, view visibilityutil.View, state string, marked bool, rel string) error {
	t.Helper()
	_, err := visibilityutil.MarkPhotos(visibilityutil.MarkPhotosParams{
		Ctx: context.Background(), Queries: queries, UserID: userID, View: view,
		State: state, Marked: marked, Photos: []visibilityutil.Photo{{RelPath: rel}},
	})
	return err
}

// Each mark is its own row, so taking one off leaves exactly what the other
// says, and nobody else's view changes.
func TestMarks(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	alice, bob := newUser(t, queries, "alice"), newUser(t, queries, "bob")
	locked := load(t, queries, alice, false)

	for _, step := range []struct {
		state string
		rel   string
	}{{visibilityutil.StateArchived, "/a.jpg"}, {visibilityutil.StatePrivate, "a.jpg"}, {visibilityutil.StateArchived, "b.jpg"}} {
		if err := mark(t, queries, alice, locked, step.state, true, step.rel); err != nil {
			t.Fatal(err)
		}
	}
	// Marking twice is not an error.
	if err := mark(t, queries, alice, locked, visibilityutil.StateArchived, true, "b.jpg"); err != nil {
		t.Fatal(err)
	}

	view := load(t, queries, alice, false)
	if !view.Archived("", "a.jpg") || !view.Private("", "/a.jpg") || view.InLibrary("", "a.jpg") || view.Servable("", "a.jpg") {
		t.Error("a.jpg should be archived and private, out of the library and not servable while locked")
	}
	if view.InCollection(visibilityutil.CollectionArchived, "", "a.jpg") || !view.InCollection(visibilityutil.CollectionPrivate, "", "a.jpg") {
		t.Error("a photo both archived and private is listed in the private collection only")
	}
	if !view.InAlbums("", "b.jpg") || view.InAlbums("", "a.jpg") || !view.Servable("", "b.jpg") {
		t.Error("archived b.jpg stays in albums and is served; private a.jpg is out of albums")
	}
	if !load(t, queries, alice, true).Servable("", "a.jpg") {
		t.Error("unlocked, a private photo is served")
	}
	if other := load(t, queries, bob, false); !other.InLibrary("", "a.jpg") || other.HasPrivate() {
		t.Error("alice's marks changed bob's view")
	}

	// Taking a photo out of the private collection needs it unlocked.
	if err := mark(t, queries, alice, view, visibilityutil.StatePrivate, false, "a.jpg"); !errors.Is(err, visibilityutil.ErrLocked) {
		t.Fatalf("unmark private while locked = %v, want ErrLocked", err)
	}
	if err := mark(t, queries, alice, load(t, queries, alice, true), visibilityutil.StatePrivate, false, "a.jpg"); err != nil {
		t.Fatal(err)
	}
	view = load(t, queries, alice, false)
	if !view.Archived("", "a.jpg") || view.Private("", "a.jpg") {
		t.Error("removing private should leave a.jpg archived, as it was before")
	}
	if err := mark(t, queries, alice, view, "hidden", true, "a.jpg"); !errors.Is(err, visibilityutil.ErrUnknownState) {
		t.Errorf("unknown state = %v, want ErrUnknownState", err)
	}
}

func TestParseCollection(t *testing.T) {
	for _, ok := range []string{"", "archived", "private"} {
		if got, err := visibilityutil.ParseCollection(ok); err != nil || got != ok {
			t.Errorf("ParseCollection(%q) = %q, %v", ok, got, err)
		}
	}
	if _, err := visibilityutil.ParseCollection("trash"); !errors.Is(err, visibilityutil.ErrUnknownCollection) {
		t.Errorf("ParseCollection(trash) = %v, want ErrUnknownCollection", err)
	}
}

// An unlock lasts the window, on its own session and account only.
func TestUnlockStore(t *testing.T) {
	now := time.Date(2026, 12, 3, 12, 0, 0, 0, time.UTC)
	store := visibilityutil.NewUnlockStore(visibilityutil.NewUnlockStoreParams{Now: func() time.Time { return now }})
	queries := dbtest.NewDB(t).Queries
	alice := newUser(t, queries, "alice")

	if _, err := visibilityutil.Unlock(visibilityutil.UnlockParams{
		Ctx: context.Background(), Queries: queries, Store: store, Username: "alice", UserID: alice,
	}); !errors.Is(err, visibilityutil.ErrNoSession) {
		t.Errorf("unlock without a session = %v, want ErrNoSession", err)
	}

	key := base64.StdEncoding.EncodeToString(make([]byte, 32))
	hash, err := authutil.HashKey(key)
	if err != nil {
		t.Fatal(err)
	}
	carol, err := queries.CreateUser(context.Background(), db.CreateUserParams{
		Username: "carol", PasswordHash: "h", RecoveryPhraseHash: "r", AuthKeyHash: hash,
	})
	if err != nil {
		t.Fatal(err)
	}
	unlock := func(password string) error {
		_, err := visibilityutil.Unlock(visibilityutil.UnlockParams{
			Ctx: context.Background(), Queries: queries, Store: store,
			Username: "carol", UserID: carol.ID, SessionID: "s", Password: password,
		})
		return err
	}
	wrong := base64.StdEncoding.EncodeToString([]byte("0123456789abcdef0123456789abcdef"))
	if err := unlock(wrong); !errors.Is(err, authutil.ErrIncorrectPassword) || store.IsUnlocked("s", carol.ID) {
		t.Fatalf("wrong key = %v, and must not unlock", err)
	}
	if err := unlock(key); err != nil {
		t.Fatal(err)
	}
	if !store.IsUnlocked("s", carol.ID) || !store.ExpiresAt("s", carol.ID).Equal(now.Add(visibilityutil.UnlockWindow)) {
		t.Error("the session should be unlocked for the window")
	}
	if store.IsUnlocked("other", carol.ID) || store.IsUnlocked("s", alice) {
		t.Error("an unlock is bound to its session and its account")
	}
	now = now.Add(visibilityutil.UnlockWindow)
	if store.IsUnlocked("s", carol.ID) {
		t.Error("the unlock should end with the window")
	}
	now = now.Add(-time.Minute)
	store.Lock("s")
	if store.IsUnlocked("s", carol.ID) {
		t.Error("Lock should close it at once")
	}

	var nilStore *visibilityutil.UnlockStore
	if nilStore.IsUnlocked("s", alice) {
		t.Error("a nil store unlocks nothing")
	}
	if store.IsUnlocked("s", alice) || !store.ExpiresAt("s", alice).IsZero() {
		t.Error("a fresh store is locked")
	}
}
