package authutil_test

import (
	"context"
	"errors"
	"regexp"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func checkRecovery(queries db.Querier, username, key string) error {
	_, err := authutil.CheckRecovery(context.Background(), queries, authutil.CheckRecoveryParams{
		Username: username, RecoveryKey: key,
	})
	return err
}

// setupWithKeys makes the founding admin "ada" the way the app does: an auth
// key and a recovery key, and no phrase from the Quark.
func setupWithKeys(t *testing.T) *db.DatabaseSqlc {
	t.Helper()
	database := newTestDB(t)
	if _, err := authutil.Setup(context.Background(), authutil.SetupParams{
		Database: database, Files: vfstest.NewMemVFS("files"), Username: "ada",
		AuthKey: authKeyOf(1), RecoveryKey: authKeyOf(9), SaltSecret: saltSecret,
	}); err != nil {
		t.Fatalf("Setup: %v", err)
	}
	return database
}

// TestCheckRecovery_Keys pins which key recovers which account: only the
// stored key, and nothing for an account that has none.
func TestCheckRecovery_Keys(t *testing.T) {
	t.Parallel()
	queries := setupWithKeys(t).Queries
	addLegacy(t, queries)
	if row := userRow(t, queries, "ada"); row.RecoveryPhraseHash != "" || row.RecoveryKeyHash == "" {
		t.Fatalf("setup stored phrase %q key %q, want only a key", row.RecoveryPhraseHash, row.RecoveryKeyHash)
	}

	if err := checkRecovery(queries, "ada", authKeyOf(9)); err != nil {
		t.Errorf("right key: %v", err)
	}
	for _, tc := range []struct {
		name, username, key string
		want                error
	}{
		{"wrong key", "ada", authKeyOf(8), authutil.ErrInvalidRecoveryPhrase},
		{"missing", "ada", "", authutil.ErrRecoverySecretRequired},
		{"malformed", "ada", "not-base64", authutil.ErrInvalidRecoveryKey},
		{"unknown user", "nobody", authKeyOf(9), authutil.ErrInvalidRecoveryPhrase},
		{"no recovery key", "old", authKeyOf(9), authutil.ErrInvalidRecoveryPhrase},
	} {
		if err := checkRecovery(queries, tc.username, tc.key); !errors.Is(err, tc.want) {
			t.Errorf("%s: %v, want %v", tc.name, err, tc.want)
		}
	}
}

// TestCheckRecovery_Phrase pins the raw phrase to accounts that have no
// recovery key yet (#2430): it recovers "old", and nothing for an account that
// has a key, even one that still holds a phrase hash.
func TestCheckRecovery_Phrase(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	queries := setupWithKeys(t).Queries
	addLegacy(t, queries)
	phraseHash := dbtest.BcryptHash(t, "both-phrase")
	keyHash, err := authutil.HashKey(authKeyOf(9))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := queries.CreateUser(ctx, db.CreateUserParams{Username: "both", RecoveryPhraseHash: phraseHash, RecoveryKeyHash: keyHash}); err != nil {
		t.Fatal(err)
	}
	check := func(username, phrase, key string) error {
		_, err := authutil.CheckRecovery(ctx, queries, authutil.CheckRecoveryParams{Username: username, RecoveryPhrase: phrase, RecoveryKey: key})
		return err
	}

	if err := check("old", " OLD-phrase ", ""); err != nil {
		t.Errorf("legacy phrase: %v", err)
	}
	for _, tc := range []struct {
		name, username, phrase, key string
		want                        error
	}{
		{"wrong phrase", "old", "other-phrase", "", authutil.ErrInvalidRecoveryPhrase},
		{"phrase of an account with a key", "both", "both-phrase", "", authutil.ErrInvalidRecoveryPhrase},
		{"unknown user", "nobody", "old-phrase", "", authutil.ErrInvalidRecoveryPhrase},
		{"phrase and key", "old", "old-phrase", authKeyOf(9), authutil.ErrRecoverySecretRequired},
	} {
		if err := check(tc.username, tc.phrase, tc.key); !errors.Is(err, tc.want) {
			t.Errorf("%s: %v, want %v", tc.name, err, tc.want)
		}
	}
}

// TestRecover_LegacyPhrase recovers "old" once with its raw phrase and a new
// phrase's key (#2430): both keys are stored with the salt GetSalt offered,
// both raw-secret hashes are cleared, and the phrase never recovers again. A
// phrase without both new keys is an old app's recovery.
func TestRecover_LegacyPhrase(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := setupAda(t)
	queries := database.Queries
	addLegacy(t, queries)
	offered := saltOf(t, queries, "old").Salt
	recoverOld := func(phrase, newAuthKey, newRecoveryKey string) error {
		_, err := authutil.Recover(ctx, database, authutil.RecoverParams{
			Username: "old", RecoveryPhrase: phrase, NewAuthKey: newAuthKey, NewRecoveryKey: newRecoveryKey, SaltSecret: saltSecret,
		})
		return err
	}

	for _, tc := range []struct{ name, authKey, recoveryKey string }{
		{"no new recovery key", authKeyOf(5), ""},
		{"no new auth key", "", authKeyOf(6)},
	} {
		if err := recoverOld("old-phrase", tc.authKey, tc.recoveryKey); !errors.Is(err, authutil.ErrAppTooOld) {
			t.Errorf("%s: %v, want ErrAppTooOld", tc.name, err)
		}
	}
	if err := recoverOld("old-phrase", authKeyOf(5), authKeyOf(6)); err != nil {
		t.Fatalf("legacy recovery: %v", err)
	}
	user := userRow(t, queries, "old")
	if user.PasswordHash != "" || user.RecoveryPhraseHash != "" {
		t.Errorf("kept password hash %q phrase hash %q, want both cleared", user.PasswordHash, user.RecoveryPhraseHash)
	}
	if user.AuthSalt != offered || !authutil.CheckPassword(authKeyOf(5), user.AuthKeyHash) || !authutil.CheckPassword(authKeyOf(6), user.RecoveryKeyHash) {
		t.Errorf("salt %q, want %q and both new keys stored", user.AuthSalt, offered)
	}
	if err := recoverOld("old-phrase", authKeyOf(7), authKeyOf(8)); !errors.Is(err, authutil.ErrInvalidRecoveryPhrase) {
		t.Errorf("the phrase again: %v, want ErrInvalidRecoveryPhrase", err)
	}
	if err := checkRecovery(queries, "old", authKeyOf(6)); err != nil {
		t.Errorf("the new recovery key: %v", err)
	}
	if err := login(queries, "old", authKeyOf(5)); err != nil {
		t.Errorf("the new auth key: %v", err)
	}
}

// TestSetRecoveryKey gives an account with no recovery key one, as the app
// does at a sign-in that reads legacyRecovery. It needs the auth salt, refuses
// a malformed key, and rolls back with AfterSet.
func TestSetRecoveryKey(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := setupAda(t)
	queries := database.Queries
	addLegacy(t, queries)
	set := func(username, key string, after func(db.Querier, int64) error) error {
		_, err := authutil.SetRecoveryKey(ctx, database, authutil.SetRecoveryKeyParams{UserID: userRow(t, queries, username).ID, RecoveryKey: key, AfterSet: after})
		return err
	}

	if err := set("old", authKeyOf(9), nil); !errors.Is(err, authutil.ErrNoAuthSalt) {
		t.Errorf("without an auth key = %v, want ErrNoAuthSalt", err)
	}
	if got := saltOf(t, queries, "ada"); got.LegacyRecovery {
		t.Errorf("GetSalt for ada before recovery key = %+v, want LegacyRecovery false (#2784)", got)
	}
	firstLogin, err := authutil.Login(ctx, queries, authutil.LoginParams{Username: "ada", AuthKey: authKeyOf(1)})
	if err != nil || !firstLogin.LegacyRecovery {
		t.Errorf("login before recovery key = %+v %v, want LegacyRecovery true", firstLogin, err)
	}
	if err := set("ada", "not-base64", nil); !errors.Is(err, authutil.ErrInvalidRecoveryKey) {
		t.Errorf("malformed = %v, want ErrInvalidRecoveryKey", err)
	}
	failing := errors.New("chat keys refused")
	if err := set("ada", authKeyOf(9), func(db.Querier, int64) error { return failing }); !errors.Is(err, failing) {
		t.Errorf("failing AfterSet = %v", err)
	}
	if row := userRow(t, queries, "ada"); row.RecoveryKeyHash != "" {
		t.Error("a failed AfterSet left a recovery key")
	}

	if err := set("ada", authKeyOf(9), nil); err != nil {
		t.Fatal(err)
	}
	if err := checkRecovery(queries, "ada", authKeyOf(9)); err != nil {
		t.Errorf("recover with the set key: %v", err)
	}
	if saltOf(t, queries, "ada").LegacyRecovery || saltOf(t, queries, "nobody").LegacyRecovery {
		t.Error("an account with a recovery key and an unknown username should both read legacyRecovery false")
	}
	result, err := authutil.Login(ctx, queries, authutil.LoginParams{Username: "ada", AuthKey: authKeyOf(1)})
	if err != nil || result.LegacyRecovery {
		t.Errorf("login after the key = %+v %v, want legacyRecovery false", result, err)
	}
}

// TestNewAccount_RecoveryKey covers the recovery credential a new account
// starts with: the key it was sent, or none, and never a phrase.
func TestNewAccount_RecoveryKey(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := setupWithKeys(t)
	if _, err := authutil.RequestAccount(ctx, database, authutil.RequestAccountParams{
		Username: "bea", AuthKey: authKeyOf(2), RecoveryKey: authKeyOf(8), SaltSecret: saltSecret, RequestsEnabled: true,
	}); err != nil {
		t.Fatal(err)
	}
	// The key matches, so only the pending status refuses it.
	if err := checkRecovery(database.Queries, "bea", authKeyOf(8)); !errors.Is(err, authutil.ErrAccountPending) {
		t.Errorf("requested account's recovery key: %v, want ErrAccountPending", err)
	}
	if _, err := authutil.RequestAccount(ctx, database, authutil.RequestAccountParams{
		Username: "bad", AuthKey: authKeyOf(2), RecoveryKey: "not-base64", SaltSecret: saltSecret, RequestsEnabled: true,
	}); !errors.Is(err, authutil.ErrInvalidRecoveryKey) {
		t.Errorf("malformed recovery key = %v, want ErrInvalidRecoveryKey", err)
	}

	if _, err := authutil.CreateUser(ctx, authutil.CreateUserParams{Database: database, Username: "cy", AuthKey: authKeyOf(3), SaltSecret: saltSecret, Files: vfstest.NewMemVFS("files")}); err != nil {
		t.Fatal(err)
	}
	result, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{Username: "cy", AuthKey: authKeyOf(3)})
	if err != nil || !result.LegacyRecovery {
		t.Errorf("first login of an admin-created account = %+v %v, want legacyRecovery true", result, err)
	}
	for _, name := range []string{"ada", "bea", "cy"} {
		if row := userRow(t, database.Queries, name); row.RecoveryPhraseHash != "" {
			t.Errorf("%s has a phrase hash", name)
		}
	}
}

// TestConfirmRecoveryKey verifies an account's current recovery key without
// replacing it, running AfterConfirm atomically only when it matches (#3530).
func TestConfirmRecoveryKey(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := setupWithKeys(t)
	queries := database.Queries
	if _, err := authutil.CreateUser(ctx, authutil.CreateUserParams{
		Database: database, Username: "cy", AuthKey: authKeyOf(2), SaltSecret: saltSecret, Files: vfstest.NewMemVFS("files"),
	}); err != nil {
		t.Fatal(err)
	}
	if err := queries.SetRecoveryKey(ctx, db.SetRecoveryKeyParams{
		RecoveryKeyHash: userRow(t, queries, "ada").RecoveryKeyHash, RecoveryPhraseWords: 16, ID: userRow(t, queries, "ada").ID,
	}); err != nil {
		t.Fatal(err)
	}
	before := userRow(t, queries, "ada")

	confirm := func(userID int64, key string, after func(db.Querier, int64) error) error {
		_, err := authutil.ConfirmRecoveryKey(ctx, database, authutil.ConfirmRecoveryKeyParams{
			UserID: userID, CurrentRecoveryKey: key, AfterConfirm: after,
		})
		return err
	}

	called := false
	for _, tc := range []struct {
		name   string
		userID int64
		key    string
		want   error
	}{
		{"empty key", before.ID, "", authutil.ErrInvalidRecoveryKey},
		{"malformed key", before.ID, "not-base64", authutil.ErrInvalidRecoveryKey},
		{"wrong key", before.ID, authKeyOf(8), authutil.ErrInvalidRecoveryPhrase},
		{"account without recovery key", userRow(t, queries, "cy").ID, authKeyOf(9), authutil.ErrInvalidRecoveryPhrase},
		{"unknown user", 999999, authKeyOf(9), authutil.ErrUserNotFound},
	} {
		if err := confirm(tc.userID, tc.key, func(db.Querier, int64) error {
			called = true
			return nil
		}); !errors.Is(err, tc.want) {
			t.Errorf("%s: got %v, want %v", tc.name, err, tc.want)
		}
	}
	if called {
		t.Error("AfterConfirm ran on a refused confirmation")
	}

	boom := errors.New("write refused")
	if err := confirm(before.ID, authKeyOf(9), func(db.Querier, int64) error { return boom }); !errors.Is(err, boom) {
		t.Errorf("failing AfterConfirm: got %v, want %v", err, boom)
	}

	ran := false
	if err := confirm(before.ID, authKeyOf(9), func(_ db.Querier, userID int64) error {
		ran = true
		if userID != before.ID {
			t.Errorf("AfterConfirm userID = %d, want %d", userID, before.ID)
		}
		return nil
	}); err != nil {
		t.Fatalf("confirm with right key: %v", err)
	}
	if !ran {
		t.Error("AfterConfirm did not run")
	}
	after := userRow(t, queries, "ada")
	if after.RecoveryKeyHash != before.RecoveryKeyHash || after.RecoveryPhraseWords != before.RecoveryPhraseWords {
		t.Errorf("ConfirmRecoveryKey altered recovery credential: hash %q words %d, want %q words %d",
			after.RecoveryKeyHash, after.RecoveryPhraseWords, before.RecoveryKeyHash, before.RecoveryPhraseWords)
	}
}

// TestRecoveryPhraseWords covers the word count a client reports beside a
// recovery key (#3183): every write path stores it with the key, a count out
// of range is refused, and GetAuthStatus calls an account short below
// RecoveryPhraseWords or with no count, and never one with no key.
func TestRecoveryPhraseWords(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := newTestDB(t)
	queries := database.Queries
	if _, err := authutil.Setup(ctx, authutil.SetupParams{
		Database: database, Files: vfstest.NewMemVFS("files"), Username: "ada",
		AuthKey: authKeyOf(1), RecoveryKey: authKeyOf(9), RecoveryPhraseWords: authutil.RecoveryPhraseWords, SaltSecret: saltSecret,
	}); err != nil {
		t.Fatalf("Setup: %v", err)
	}
	if _, err := authutil.RequestAccount(ctx, database, authutil.RequestAccountParams{
		Username: "bea", AuthKey: authKeyOf(2), RecoveryKey: authKeyOf(8), RecoveryPhraseWords: 6, SaltSecret: saltSecret, RequestsEnabled: true,
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := authutil.CreateUser(ctx, authutil.CreateUserParams{Database: database, Username: "cy", AuthKey: authKeyOf(3), SaltSecret: saltSecret, Files: vfstest.NewMemVFS("files")}); err != nil {
		t.Fatal(err)
	}
	addLegacy(t, queries)

	for name, want := range map[string]int64{"ada": 16, "bea": 6, "cy": 0} {
		if got := userRow(t, queries, name).RecoveryPhraseWords; got != want {
			t.Errorf("%s stored %d words, want %d", name, got, want)
		}
	}

	shortFor := func(name string, authKey string) bool {
		t.Helper()
		session, err := authutil.Login(ctx, queries, authutil.LoginParams{Username: name, AuthKey: authKey})
		if err != nil {
			t.Fatalf("login %s: %v", name, err)
		}
		status, err := authutil.GetAuthStatus(ctx, queries, authutil.GetAuthStatusParams{SessionToken: session.SessionToken})
		if err != nil || !status.Authenticated {
			t.Fatalf("status %s = %+v %v", name, status, err)
		}
		return status.ShortRecoveryPhrase
	}
	if shortFor("ada", authKeyOf(1)) {
		t.Error("a 16-word phrase reads short")
	}
	if shortFor("cy", authKeyOf(3)) {
		t.Error("an account with no recovery key reads short; legacyRecovery covers it")
	}

	set := func(words int) error {
		_, err := authutil.SetRecoveryKey(ctx, database, authutil.SetRecoveryKeyParams{
			UserID: userRow(t, queries, "cy").ID, RecoveryKey: authKeyOf(7), RecoveryPhraseWords: words,
		})
		return err
	}
	for _, words := range []int{-1, 65} {
		if err := set(words); !errors.Is(err, authutil.ErrInvalidRecoveryPhraseWords) {
			t.Errorf("%d words = %v, want ErrInvalidRecoveryPhraseWords", words, err)
		}
	}
	for _, tc := range []struct {
		words int
		short bool
	}{{0, true}, {6, true}, {16, false}} {
		if err := set(tc.words); err != nil {
			t.Fatal(err)
		}
		if got := userRow(t, queries, "cy").RecoveryPhraseWords; got != int64(tc.words) {
			t.Errorf("SetRecoveryKey stored %d words, want %d", got, tc.words)
		}
		if got := shortFor("cy", authKeyOf(3)); got != tc.short {
			t.Errorf("%d words: short = %v, want %v", tc.words, got, tc.short)
		}
	}

	// A legacy phrase recovery stores the new phrase's count with its key.
	if _, err := authutil.Recover(ctx, database, authutil.RecoverParams{
		Username: "old", RecoveryPhrase: "old-phrase", NewAuthKey: authKeyOf(5), NewRecoveryKey: authKeyOf(6),
		NewRecoveryPhraseWords: authutil.RecoveryPhraseWords, SaltSecret: saltSecret,
	}); err != nil {
		t.Fatal(err)
	}
	if got := userRow(t, queries, "old").RecoveryPhraseWords; got != authutil.RecoveryPhraseWords {
		t.Errorf("Recover stored %d words, want %d", got, authutil.RecoveryPhraseWords)
	}
}

// TestIsShortRecoveryPhrase pins the rule GetAuthStatus and GET /admin/users
// share (#3183).
func TestIsShortRecoveryPhrase(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		hasKey bool
		words  int64
		want   bool
	}{
		{false, 0, false},
		{false, 6, false},
		{true, 0, true},
		{true, 6, true},
		{true, authutil.RecoveryPhraseWords - 1, true},
		{true, authutil.RecoveryPhraseWords, false},
		{true, 24, false},
	} {
		if got := authutil.IsShortRecoveryPhrase(tc.hasKey, tc.words); got != tc.want {
			t.Errorf("IsShortRecoveryPhrase(%v, %d) = %v, want %v", tc.hasKey, tc.words, got, tc.want)
		}
	}
}

// TestWordlist pins what the recovery phrase's strength rests on: 256
// distinct words, 8 bits each. The list held 232 while its comments claimed
// 256, overstating a 6-word phrase by about a bit (#2153), and a duplicate
// would quietly cost more.
func TestWordlist(t *testing.T) {
	t.Parallel()
	if got := len(authutil.Wordlist); got != 256 {
		t.Fatalf("wordlist has %d words, want 256", got)
	}
	word := regexp.MustCompile(`^[a-z]+$`)
	seen := make(map[string]bool, len(authutil.Wordlist))
	for _, w := range authutil.Wordlist {
		if seen[w] {
			t.Errorf("%q appears twice", w)
		}
		seen[w] = true
		// Phrases are joined with "-" and normalized to lower case, so a word
		// has to survive both unchanged.
		if !word.MatchString(w) {
			t.Errorf("%q is not a lowercase word", w)
		}
	}
}

// TestWordlist_Unambiguous holds the list to BIP39's rule that the first four
// letters identify a word, so no two words differ only in their endings and
// a phrase copied down by hand cannot be read as a different one (#2783).
func TestWordlist_Unambiguous(t *testing.T) {
	t.Parallel()
	seen := make(map[string]string, len(authutil.Wordlist))
	for _, w := range authutil.Wordlist {
		prefix := w[:min(len(w), 4)]
		if other, ok := seen[prefix]; ok {
			t.Errorf("%q and %q share the prefix %q", other, w, prefix)
		}
		seen[prefix] = w
	}
}
