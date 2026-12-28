package authutil_test

import (
	"bytes"
	"context"
	"encoding/base64"
	"errors"
	"net/http"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// saltSecret stands in for the install's salt secret.
func saltSecret() ([]byte, error) {
	return bytes.Repeat([]byte{7}, 32), nil
}

// authKeyOf returns a well-formed auth key: the base64 of 32 bytes of fill.
func authKeyOf(fill byte) string {
	return base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{fill}, 32))
}

func saltOf(t *testing.T, queries db.Querier, username string) authutil.GetSaltResult {
	t.Helper()
	result, err := authutil.GetSalt(context.Background(), queries, authutil.GetSaltParams{Username: username, SaltSecret: saltSecret})
	if err != nil {
		t.Fatalf("GetSalt(%q): %v", username, err)
	}
	return result
}

func login(queries db.Querier, username, authKey string) error {
	_, err := authutil.Login(context.Background(), queries, authutil.LoginParams{Username: username, AuthKey: authKey})
	return err
}

func userRow(t *testing.T, queries db.Querier, username string) db.User {
	t.Helper()
	user, err := queries.GetUserByUsername(context.Background(), username)
	if err != nil {
		t.Fatal(err)
	}
	return user
}

// setupAda makes the founding admin "ada" with authKeyOf(1) and no recovery
// key, as an admin-created account starts out.
func setupAda(t *testing.T) *db.DatabaseSqlc {
	t.Helper()
	database := newTestDB(t)
	if _, err := authutil.Setup(context.Background(), authutil.SetupParams{Database: database, Files: vfstest.NewMemVFS("files"), Username: "ada", AuthKey: authKeyOf(1), SaltSecret: saltSecret}); err != nil {
		t.Fatalf("Setup: %v", err)
	}
	return database
}

// addLegacy adds "old", an account from before auth keys: the hashes of the
// password "old-password" and the phrase "old-phrase", and no keys.
func addLegacy(t *testing.T, queries db.Querier) {
	t.Helper()
	if _, err := queries.CreateUser(context.Background(), db.CreateUserParams{Username: "old", PasswordHash: dbtest.BcryptHash(t, "old-password"), RecoveryPhraseHash: dbtest.BcryptHash(t, "old-phrase")}); err != nil {
		t.Fatal(err)
	}
}

// TestCheckPassword_EmptyHashNeverMatches pins the fail-closed behavior an
// account without an auth key or a recovery key depends on.
func TestCheckPassword_EmptyHashNeverMatches(t *testing.T) {
	t.Parallel()
	for _, secret := range []string{"", "long-enough", authKeyOf(1)} {
		if authutil.CheckPassword(secret, "") {
			t.Errorf("CheckPassword(%q, \"\") = true, want false", secret)
		}
	}
}

// TestRefuseRawSecrets pins the shared refusal: any set legacy field is a 426
// carrying the update-the-app sentence, and none set passes.
func TestRefuseRawSecrets(t *testing.T) {
	t.Parallel()
	if err := authutil.RefuseRawSecrets("", ""); err != nil {
		t.Errorf("no raw secret: %v", err)
	}
	err := authutil.RefuseRawSecrets("", "a password")
	if !errors.Is(err, authutil.ErrAppTooOld) {
		t.Fatalf("raw secret: %v, want ErrAppTooOld", err)
	}
	httpErr, ok := errors.AsType[*serverutil.HttpError](err)
	if !ok || httpErr.StatusCode != http.StatusUpgradeRequired {
		t.Errorf("ErrAppTooOld = %#v, want a 426 HttpError", err)
	}
}

// TestGetSalt covers unknown usernames, legacy accounts (password hash and/or
// phrase hash), and keyed accounts including admin-created ones awaiting a
// first-login recovery key. Unknown and keyed accounts read false for both
// legacy flags so GET /auth/salt cannot fingerprint modern accounts (#2784).
func TestGetSalt(t *testing.T) {
	t.Parallel()
	database := setupAda(t)
	queries := database.Queries
	addLegacy(t, queries)
	// Upgraded password that still carries a legacy recovery phrase hash.
	if _, err := queries.CreateUser(context.Background(), db.CreateUserParams{
		Username: "phrase-only", AuthKeyHash: dbtest.BcryptHash(t, authKeyOf(7)), AuthSalt: "AAAAAAAAAAAAAAAAAAAAAA==", RecoveryPhraseHash: dbtest.BcryptHash(t, "old-phrase"),
	}); err != nil {
		t.Fatal(err)
	}
	// Legacy password with no recovery phrase hash at all.
	if _, err := queries.CreateUser(context.Background(), db.CreateUserParams{
		Username: "pass-only", PasswordHash: dbtest.BcryptHash(t, "old-password"),
	}); err != nil {
		t.Fatal(err)
	}

	unknown, legacy, ada := saltOf(t, queries, "nobody"), saltOf(t, queries, "old"), saltOf(t, queries, "ada")
	phraseOnly, passOnly := saltOf(t, queries, "phrase-only"), saltOf(t, queries, "pass-only")
	if unknown.Legacy || unknown.LegacyRecovery {
		t.Errorf("unknown = %+v, want it to look moved to keys", unknown)
	}
	if !legacy.Legacy || !legacy.LegacyRecovery {
		t.Errorf("legacy = %+v, want both flags", legacy)
	}
	if ada.Legacy || ada.LegacyRecovery {
		t.Errorf("ada = %+v, want both false on GetSalt even before her recovery key (#2784)", ada)
	}
	if phraseOnly.Legacy || !phraseOnly.LegacyRecovery {
		t.Errorf("phrase-only = %+v, want legacy false and legacyRecovery true", phraseOnly)
	}
	if !passOnly.Legacy || passOnly.LegacyRecovery {
		t.Errorf("pass-only = %+v, want legacy true and legacyRecovery false", passOnly)
	}
	for name, got := range map[string]authutil.GetSaltResult{"nobody": unknown, "old": legacy, "ada": ada} {
		if raw, err := base64.StdEncoding.DecodeString(got.Salt); err != nil || len(raw) != 16 {
			t.Errorf("%s salt %q is not the base64 of 16 bytes", name, got.Salt)
		}
		if again := saltOf(t, queries, name); again != got {
			t.Errorf("%s salt changed between calls: %v then %v", name, got, again)
		}
	}
	if unknown.Salt == legacy.Salt {
		t.Error("two usernames got the same salt")
	}
	if stored := userRow(t, queries, "ada").AuthSalt; stored != ada.Salt {
		t.Errorf("stored salt = %q, want %q", stored, ada.Salt)
	}

	// A stored salt wins over the secret, so losing the secret locks nobody out.
	other, err := authutil.GetSalt(context.Background(), queries, authutil.GetSaltParams{
		Username: "ada", SaltSecret: func() ([]byte, error) { return []byte("another secret"), nil },
	})
	if err != nil || other.Salt != ada.Salt {
		t.Errorf("salt under a new secret = %q, %v; want the stored %q", other.Salt, err, ada.Salt)
	}
}

// TestLogin_AuthKey signs in with the key alone: the right key works, a wrong
// or malformed one does not, and an account with no auth key takes none.
func TestLogin_AuthKey(t *testing.T) {
	t.Parallel()
	database := setupAda(t)
	queries := database.Queries
	addLegacy(t, queries)

	result, err := authutil.Login(context.Background(), queries, authutil.LoginParams{Username: "ada", AuthKey: authKeyOf(1)})
	if err != nil || result.SessionToken == "" || !result.LegacyRecovery {
		t.Fatalf("login = %+v %v, want a session and legacyRecovery true", result, err)
	}
	if err := login(queries, "ada", authKeyOf(2)); err == nil {
		t.Error("a wrong auth key signed in")
	}
	for _, key := range []string{"", "not-base64", base64.StdEncoding.EncodeToString([]byte("short"))} {
		if err := login(queries, "ada", key); !errors.Is(err, authutil.ErrInvalidAuthKey) {
			t.Errorf("key %q: err = %v, want ErrInvalidAuthKey", key, err)
		}
	}
	for _, key := range []string{authKeyOf(0), authKeyOf(1)} {
		if err := login(queries, "old", key); err == nil {
			t.Errorf("key %q signed in to an account with no auth key", key)
		}
	}
	if user := userRow(t, queries, "old"); user.AuthKeyHash != "" {
		t.Error("a refused sign-in stored an auth key")
	}
}

// TestLogin_Upgrade moves "old" to an auth key through the sign-in form
// (#2430): the password beside the key upgrades it once, storing the salt
// GetSalt offered and clearing the password hash, so the password stops
// counting. An account that has a key is checked by it, whatever password is
// beside it, and a password alone is ErrAppTooOld.
func TestLogin_Upgrade(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := setupAda(t)
	queries := database.Queries
	addLegacy(t, queries)
	offered := saltOf(t, queries, "old").Salt
	signIn := func(username, password, key string) error {
		_, err := authutil.Login(ctx, queries, authutil.LoginParams{Username: username, Password: password, AuthKey: key, SaltSecret: saltSecret})
		return err
	}

	if err := signIn("old", "wrong-password", authKeyOf(5)); err == nil {
		t.Error("a wrong password upgraded the account")
	}
	if err := signIn("old", "old-password", ""); !errors.Is(err, authutil.ErrAppTooOld) {
		t.Errorf("password alone: %v, want ErrAppTooOld", err)
	}
	if user := userRow(t, queries, "old"); user.AuthKeyHash != "" || user.PasswordHash == "" {
		t.Fatal("a refused sign-in changed the account")
	}

	if err := signIn("old", "old-password", authKeyOf(5)); err != nil {
		t.Fatalf("upgrade: %v", err)
	}
	user := userRow(t, queries, "old")
	if user.PasswordHash != "" || user.AuthSalt != offered || !authutil.CheckPassword(authKeyOf(5), user.AuthKeyHash) {
		t.Errorf("after the upgrade password hash %q salt %q, want cleared and %q, and the key stored", user.PasswordHash, user.AuthSalt, offered)
	}
	if err := signIn("old", "old-password", authKeyOf(6)); err == nil {
		t.Error("the password beside a wrong key signed in after the upgrade")
	}
	if err := signIn("old", "old-password", ""); !errors.Is(err, authutil.ErrAppTooOld) {
		t.Errorf("password alone after the upgrade: %v, want ErrAppTooOld", err)
	}
	if err := login(queries, "old", authKeyOf(5)); err != nil {
		t.Errorf("the upgraded key: %v", err)
	}
	if err := signIn("ada", "anything", authKeyOf(1)); err != nil {
		t.Errorf("a password beside the right key of an upgraded account: %v", err)
	}
}

// TestLogin_UpgradeWriteFails refuses the sign-in when the upgrade's write
// does not land, and leaves the account on its password with no session.
func TestLogin_UpgradeWriteFails(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := setupAda(t)
	queries := database.Queries
	addLegacy(t, queries)
	dbtest.RefuseWrite(t, database.Db, "refuse_upgrade", "UPDATE OF auth_key_hash", "users", "", "disk full")

	result, err := authutil.Login(ctx, queries, authutil.LoginParams{Username: "old", Password: "old-password", AuthKey: authKeyOf(5), SaltSecret: saltSecret})
	if err == nil {
		t.Fatalf("login = %+v, want the failed upgrade to refuse it", result)
	}
	if httpErr, ok := errors.AsType[*serverutil.HttpError](err); !ok || httpErr.StatusCode != http.StatusInternalServerError {
		t.Errorf("err = %#v, want a 500 HttpError", err)
	}
	user := userRow(t, queries, "old")
	if user.AuthKeyHash != "" || user.PasswordHash == "" {
		t.Error("a failed upgrade changed the account")
	}
	if sessions, err := queries.ListActiveSessionsForUser(ctx, user.ID); err != nil || len(sessions) != 0 {
		t.Errorf("sessions = %d %v, want none", len(sessions), err)
	}
}

// TestLogin_UpgradeLostRace refuses the sign-in when the upgrade's write
// changes no row, as when a concurrent sign-in upgraded the account first, and
// leaves the account as it was with no session.
func TestLogin_UpgradeLostRace(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := setupAda(t)
	queries := database.Queries
	addLegacy(t, queries)
	dbtest.IgnoreWrite(t, database.Db, "lose_upgrade", "UPDATE OF auth_key_hash", "users", "")

	result, err := authutil.Login(ctx, queries, authutil.LoginParams{Username: "old", Password: "old-password", AuthKey: authKeyOf(5), SaltSecret: saltSecret})
	if err == nil {
		t.Fatalf("login = %+v, want an upgrade that changed no row to refuse it", result)
	}
	if httpErr, ok := errors.AsType[*serverutil.HttpError](err); !ok || httpErr.StatusCode != http.StatusInternalServerError {
		t.Errorf("err = %#v, want a 500 HttpError", err)
	}
	user := userRow(t, queries, "old")
	if user.AuthKeyHash != "" || user.PasswordHash == "" {
		t.Error("an upgrade that changed no row changed the account")
	}
	if sessions, err := queries.ListActiveSessionsForUser(ctx, user.ID); err != nil || len(sessions) != 0 {
		t.Errorf("sessions = %d %v, want none", len(sessions), err)
	}
}

// TestNewAccount_AuthKey makes an account each way an account is made: it
// stores the salt GetSalt offered beforehand and no raw-secret hash.
func TestNewAccount_AuthKey(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	key := authKeyOf(3)
	database := newTestDB(t)
	queries := database.Queries
	offered := map[string]string{}
	for _, name := range []string{"owner", "asker", "added"} {
		offered[name] = saltOf(t, queries, name).Salt
	}

	if _, err := authutil.Setup(ctx, authutil.SetupParams{Database: database, Files: vfstest.NewMemVFS("files"), Username: "owner", AuthKey: key, SaltSecret: saltSecret}); err != nil {
		t.Fatalf("Setup: %v", err)
	}
	if _, err := authutil.RequestAccount(ctx, database, authutil.RequestAccountParams{Username: "asker", AuthKey: key, SaltSecret: saltSecret, RequestsEnabled: true}); err != nil {
		t.Fatalf("RequestAccount: %v", err)
	}
	if _, err := authutil.ApproveRequest(ctx, authutil.ApproveRequestParams{Database: database, Username: "asker", Files: vfstest.NewMemVFS("files")}); err != nil {
		t.Fatalf("ApproveRequest: %v", err)
	}
	if _, err := authutil.CreateUser(ctx, authutil.CreateUserParams{Database: database, Files: vfstest.NewMemVFS("files"), Username: "added", AuthKey: key, SaltSecret: saltSecret}); err != nil {
		t.Fatalf("CreateUser: %v", err)
	}

	for name, salt := range offered {
		user := userRow(t, queries, name)
		if user.PasswordHash != "" || user.RecoveryPhraseHash != "" || user.AuthKeyHash == "" || user.AuthSalt != salt {
			t.Errorf("%s: password hash %q, phrase hash %q, auth key set %v, salt %q; want \"\", \"\", true, %q",
				name, user.PasswordHash, user.RecoveryPhraseHash, user.AuthKeyHash != "", user.AuthSalt, salt)
		}
		if got := saltOf(t, queries, name); got.Legacy || got.Salt != salt {
			t.Errorf("%s: salt = %+v, want %q and legacy false", name, got, salt)
		}
		if err := login(queries, name, key); err != nil {
			t.Errorf("%s: auth key login: %v", name, err)
		}
		if _, err := authutil.VerifyPassword(ctx, authutil.VerifyPasswordParams{Queries: queries, Username: name, Password: ""}); !errors.Is(err, authutil.ErrIncorrectPassword) {
			t.Errorf("%s: empty re-confirm: err = %v, want ErrIncorrectPassword", name, err)
		}
	}
}

// TestNewAccount_MalformedKey checks every way of making an account, and a
// recovery, refuses a missing or malformed auth key.
func TestNewAccount_MalformedKey(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	for name, key := range map[string]string{
		"neither":      "",
		"malformed":    "not base64!",
		"wrong length": base64.StdEncoding.EncodeToString(make([]byte, 31)),
		"url alphabet": base64.URLEncoding.EncodeToString(bytes.Repeat([]byte{0xff}, 32)),
	} {
		database := newTestDB(t)
		if _, err := authutil.Setup(ctx, authutil.SetupParams{Database: database, Files: vfstest.NewMemVFS("files"), Username: "owner", AuthKey: key, SaltSecret: saltSecret}); !errors.Is(err, authutil.ErrInvalidAuthKey) {
			t.Errorf("Setup %s: err = %v, want ErrInvalidAuthKey", name, err)
		}
		if _, err := authutil.Setup(ctx, authutil.SetupParams{Database: database, Files: vfstest.NewMemVFS("files"), Username: "owner", AuthKey: authKeyOf(1), SaltSecret: saltSecret}); err != nil {
			t.Fatal(err)
		}
		if _, err := authutil.RequestAccount(ctx, database, authutil.RequestAccountParams{Username: "asker", AuthKey: key, SaltSecret: saltSecret, RequestsEnabled: true}); !errors.Is(err, authutil.ErrInvalidAuthKey) {
			t.Errorf("RequestAccount %s: err = %v, want ErrInvalidAuthKey", name, err)
		}
		if _, err := authutil.CreateUser(ctx, authutil.CreateUserParams{Database: database, Files: vfstest.NewMemVFS("files"), Username: "added", AuthKey: key, SaltSecret: saltSecret}); !errors.Is(err, authutil.ErrInvalidAuthKey) {
			t.Errorf("CreateUser %s: err = %v, want ErrInvalidAuthKey", name, err)
		}
		if _, err := authutil.Recover(ctx, database, authutil.RecoverParams{Username: "owner", RecoveryKey: authKeyOf(9), NewAuthKey: key, SaltSecret: saltSecret}); !errors.Is(err, authutil.ErrInvalidAuthKey) {
			t.Errorf("Recover %s: err = %v, want ErrInvalidAuthKey", name, err)
		}
	}
}

// TestReconfirm_AuthKeyOnly checks the shared gate behind re-confirmation and
// HTTP Basic: the account's auth key passes, a wrong or empty one is a wrong
// password, and a raw password is ErrAppTooOld before any lookup (#2430).
func TestReconfirm_AuthKeyOnly(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := setupAda(t)
	queries := database.Queries

	for _, tc := range []struct {
		username, secret string
		want             error
	}{
		{"ada", authKeyOf(1), nil},
		{"ada", authKeyOf(2), authutil.ErrIncorrectPassword},
		{"ada", "", authutil.ErrIncorrectPassword},
		{"ada", "long-enough", authutil.ErrAppTooOld},
		{"nobody", "long-enough", authutil.ErrAppTooOld},
	} {
		_, err := authutil.VerifyPassword(ctx, authutil.VerifyPasswordParams{Queries: queries, Username: tc.username, Password: tc.secret})
		if !errors.Is(err, tc.want) {
			t.Errorf("VerifyPassword(%s, %q): err = %v, want %v", tc.username, tc.secret, err, tc.want)
		}
		// Basic says "invalid credentials" where VerifyPassword names the error,
		// but agrees on what passes and on what is too old.
		_, _, err = authutil.ValidateBasicAuth(ctx, queries, tc.username, tc.secret)
		if (err == nil) != (tc.want == nil) || errors.Is(err, authutil.ErrAppTooOld) != errors.Is(tc.want, authutil.ErrAppTooOld) {
			t.Errorf("ValidateBasicAuth(%s, %q): err = %v, want like %v", tc.username, tc.secret, err, tc.want)
		}
	}
}

// TestRecover_NewAuthKey checks a recovery replaces the auth key and keeps
// the salt the account already had.
func TestRecover_NewAuthKey(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := setupWithKeys(t)
	queries := database.Queries
	salt := userRow(t, queries, "ada").AuthSalt

	if _, err := authutil.Recover(ctx, database, authutil.RecoverParams{Username: "ada", RecoveryKey: authKeyOf(9), NewAuthKey: authKeyOf(2), SaltSecret: saltSecret}); err != nil {
		t.Fatalf("Recover: %v", err)
	}
	if user := userRow(t, queries, "ada"); user.AuthSalt != salt {
		t.Errorf("salt %q, want the kept %q", user.AuthSalt, salt)
	}
	if err := login(queries, "ada", authKeyOf(2)); err != nil {
		t.Errorf("new auth key: %v", err)
	}
	if err := login(queries, "ada", authKeyOf(1)); err == nil {
		t.Error("the old auth key still signs in")
	}
	if _, _, err := authutil.ValidateBasicAuth(ctx, queries, "ada", authKeyOf(1)); err == nil {
		t.Error("the old auth key still passes Basic auth")
	}
}

// addBcryptKeyed adds username, an account whose auth key and recovery key
// were stored before keys took SHA-256 (#2765): the bcrypt hashes of
// authKeyOf(3) and authKeyOf(4). It returns the auth key hash it stored.
func addBcryptKeyed(t *testing.T, queries db.Querier, username string) string {
	t.Helper()
	hash := dbtest.BcryptHash(t, authKeyOf(3))
	if _, err := queries.CreateUser(context.Background(), db.CreateUserParams{Username: username, AuthKeyHash: hash, AuthSalt: "AAAAAAAAAAAAAAAAAAAAAA==", RecoveryKeyHash: dbtest.BcryptHash(t, authKeyOf(4))}); err != nil {
		t.Fatal(err)
	}
	return hash
}

// TestAuthKey_BcryptHashIsRewritten: an auth key hash stored with bcrypt still
// verifies, and the first correct key rewrites it to HashKey's form, wherever
// the key is checked (#2765). A wrong key rewrites nothing, and the same key
// keeps working afterwards.
func TestAuthKey_BcryptHashIsRewritten(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	queries := setupAda(t).Queries
	want, err := authutil.HashKey(authKeyOf(3))
	if err != nil {
		t.Fatal(err)
	}
	for username, check := range map[string]func(username, key string) error{
		"login": func(username, key string) error { return login(queries, username, key) },
		"verify": func(username, key string) error {
			_, err := authutil.VerifyPassword(ctx, authutil.VerifyPasswordParams{Queries: queries, Username: username, Password: key})
			return err
		},
		"validate": func(username, key string) error {
			_, _, err := authutil.ValidateBasicAuth(ctx, queries, username, key)
			return err
		},
		"basic": func(username, key string) error {
			_, err := authutil.AuthenticateBasic(ctx, authutil.AuthenticateBasicParams{Queries: queries, Username: username, Password: key})
			return err
		},
	} {
		t.Run(username, func(t *testing.T) {
			seeded := addBcryptKeyed(t, queries, username)
			if err := check(username, authKeyOf(9)); err == nil {
				t.Fatal("a wrong key passed against a bcrypt hash")
			}
			if got := userRow(t, queries, username).AuthKeyHash; got != seeded {
				t.Fatalf("a wrong key rewrote the hash to %q", got)
			}
			if err := check(username, authKeyOf(3)); err != nil {
				t.Fatalf("the key against its bcrypt hash: %v", err)
			}
			if got := userRow(t, queries, username).AuthKeyHash; got != want {
				t.Fatalf("auth key hash = %q, want it rewritten to %q", got, want)
			}
			if err := check(username, authKeyOf(3)); err != nil {
				t.Errorf("the key after the rewrite: %v", err)
			}
			if err := check(username, authKeyOf(9)); err == nil {
				t.Error("a wrong key passed after the rewrite")
			}
		})
	}
}

// TestAuthKey_RehashFailureStillSignsIn: the rewrite is housekeeping, so a
// write that fails leaves the bcrypt hash in place and the key still accepted.
func TestAuthKey_RehashFailureStillSignsIn(t *testing.T) {
	t.Parallel()
	database := setupAda(t)
	queries := database.Queries
	seeded := addBcryptKeyed(t, queries, "bea")
	dbtest.RefuseWrite(t, database.Db, "refuse_rehash", "UPDATE OF auth_key_hash", "users", "", "disk full")
	for range 2 {
		if err := login(queries, "bea", authKeyOf(3)); err != nil {
			t.Fatalf("login with a failing rehash: %v", err)
		}
	}
	if got := userRow(t, queries, "bea").AuthKeyHash; got != seeded {
		t.Errorf("auth key hash = %q, want the bcrypt hash untouched", got)
	}
}

// TestRehashAuthKey_LeavesAChangedKeyAlone: the rewrite matches only the hash
// that was verified, so a key changed between the check and the write stays.
func TestRehashAuthKey_LeavesAChangedKeyAlone(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	queries := setupAda(t).Queries
	ada := userRow(t, queries, "ada")
	if err := queries.RehashAuthKey(ctx, db.RehashAuthKeyParams{NewHash: "sha256:stale", ID: ada.ID, OldHash: dbtest.BcryptHash(t, authKeyOf(1))}); err != nil {
		t.Fatal(err)
	}
	if got := userRow(t, queries, "ada").AuthKeyHash; got != ada.AuthKeyHash {
		t.Errorf("auth key hash = %q, want %q left alone", got, ada.AuthKeyHash)
	}
}

// TestRecoveryKey_BcryptHashStillRecovers: a recovery key hash stored with
// bcrypt verifies and is left as it is; a recovery writes fresh credentials
// anyway (#2765).
func TestRecoveryKey_BcryptHashStillRecovers(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	queries := setupAda(t).Queries
	addBcryptKeyed(t, queries, "bea")
	before := userRow(t, queries, "bea").RecoveryKeyHash
	if _, err := authutil.CheckRecovery(ctx, queries, authutil.CheckRecoveryParams{Username: "bea", RecoveryKey: authKeyOf(4)}); err != nil {
		t.Fatalf("recovery key against its bcrypt hash: %v", err)
	}
	if _, err := authutil.CheckRecovery(ctx, queries, authutil.CheckRecoveryParams{Username: "bea", RecoveryKey: authKeyOf(9)}); !errors.Is(err, authutil.ErrInvalidRecoveryPhrase) {
		t.Errorf("wrong recovery key: %v, want ErrInvalidRecoveryPhrase", err)
	}
	if got := userRow(t, queries, "bea").RecoveryKeyHash; got != before {
		t.Errorf("recovery key hash = %q, want it left as %q", got, before)
	}
}

// TestChangePassword pins what replaces an account's auth key: only the
// current key, a well-formed new one, and a transaction step that succeeds.
// Every refusal leaves the key as it was (#3022), and a change signs out every
// session but the caller's (#3181).
func TestChangePassword(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := setupWithKeys(t)
	ada := userRow(t, database.Queries, "ada")
	login := func() string {
		t.Helper()
		result, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{Username: "ada", AuthKey: authKeyOf(1)})
		if err != nil {
			t.Fatal(err)
		}
		return result.SessionToken
	}
	current, other := login(), login()
	change := func(userID int64, currentKey, next string, after func(db.Querier, int64) error) error {
		_, err := authutil.ChangePassword(ctx, database, authutil.ChangePasswordParams{
			UserID: userID, CurrentAuthKey: currentKey, NewAuthKey: next, AfterChange: after,
			KeepSessionID: authutil.SessionID(current),
		})
		return err
	}
	errStep := errors.New("step failed")

	for _, tc := range []struct {
		name          string
		userID        int64
		current, next string
		after         func(db.Querier, int64) error
		want          error
	}{
		{"wrong key", ada.ID, authKeyOf(2), authKeyOf(3), nil, authutil.ErrIncorrectPassword},
		{"missing key", ada.ID, "", authKeyOf(3), nil, authutil.ErrIncorrectPassword},
		{"raw password", ada.ID, "a-raw-password", authKeyOf(3), nil, authutil.ErrAppTooOld},
		{"malformed new key", ada.ID, authKeyOf(1), "a-raw-password", nil, authutil.ErrInvalidAuthKey},
		{"unknown account", ada.ID + 100, authKeyOf(1), authKeyOf(3), nil, authutil.ErrUserNotFound},
		{"failing step", ada.ID, authKeyOf(1), authKeyOf(3), func(db.Querier, int64) error { return errStep }, errStep},
	} {
		if err := change(tc.userID, tc.current, tc.next, tc.after); !errors.Is(err, tc.want) {
			t.Errorf("%s: %v, want %v", tc.name, err, tc.want)
		}
		if row := userRow(t, database.Queries, "ada"); row.AuthKeyHash != ada.AuthKeyHash {
			t.Fatalf("%s changed the auth key", tc.name)
		}
		if _, _, err := authutil.ValidateSession(ctx, database.Queries, other); err != nil {
			t.Fatalf("%s signed out another session: %v", tc.name, err)
		}
	}

	stepRan := false
	if err := change(ada.ID, authKeyOf(1), authKeyOf(3), func(_ db.Querier, userID int64) error {
		stepRan = userID == ada.ID
		return nil
	}); err != nil || !stepRan {
		t.Fatalf("change: %v, step ran %v", err, stepRan)
	}
	row := userRow(t, database.Queries, "ada")
	if !authutil.CheckPassword(authKeyOf(3), row.AuthKeyHash) || authutil.CheckPassword(authKeyOf(1), row.AuthKeyHash) {
		t.Error("the account should take the new key and refuse the old one")
	}
	if row.AuthSalt != ada.AuthSalt || row.RecoveryKeyHash != ada.RecoveryKeyHash {
		t.Error("change touched the salt or the recovery key")
	}
	if _, _, err := authutil.ValidateSession(ctx, database.Queries, current); err != nil {
		t.Errorf("change signed out the caller's session: %v", err)
	}
	if _, _, err := authutil.ValidateSession(ctx, database.Queries, other); err == nil {
		t.Error("change left another session signed in")
	}
}

// TestDeriveKey_MatchesTheApp pins DeriveKey to the vectors
// test/services/chat_crypto_test.dart pins ChatCrypto to: the salt is the
// bytes 0 through 15. A key that differs from the app's signs nobody in.
func TestDeriveKey_MatchesTheApp(t *testing.T) {
	t.Parallel()
	salt := base64.StdEncoding.EncodeToString([]byte{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15})
	for _, tc := range []struct {
		name, secret, want string
		recovery           bool
	}{
		{"the auth key", "correct horse battery staple", "zNR6rA8kTcAq8wwj0fjQh9lSZ0A3+VNjah0pZEMf7XU=", false},
		{"the recovery key", "abandon-ability-able-about-above-absent", "mvSfNFyawdUYP8Sp/ldQ6Zg+ka7XSRpmfJyOYFcprBQ=", true},
		{"a phrase is lowercased and trimmed", "  Abandon-Ability-able-about-above-ABSENT\n", "mvSfNFyawdUYP8Sp/ldQ6Zg+ka7XSRpmfJyOYFcprBQ=", true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got, err := authutil.DeriveKey(authutil.DeriveKeyParams{Secret: tc.secret, Salt: salt, Recovery: tc.recovery})
			if err != nil {
				t.Fatal(err)
			}
			if got.Key != tc.want {
				t.Errorf("DeriveKey = %q, want %q", got.Key, tc.want)
			}
		})
	}
}

// TestDeriveKey_RefusesABadSalt keeps a salt that is not a Quark's from
// giving a key that looks right and signs nobody in.
func TestDeriveKey_RefusesABadSalt(t *testing.T) {
	t.Parallel()
	for _, salt := range []string{"", "not base64!", base64.StdEncoding.EncodeToString([]byte("short"))} {
		if _, err := authutil.DeriveKey(authutil.DeriveKeyParams{Secret: "a-password", Salt: salt}); err == nil {
			t.Errorf("DeriveKey with salt %q gave no error", salt)
		}
	}
}

// TestVerifyPassword checks the gate in front of account deletion and reset
// (#2346): only the account's own auth key passes, a raw password is an app
// too old to send the key (#2430), and an account that no longer exists is
// told apart from a wrong key.
func TestVerifyPassword(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	ctx := context.Background()
	if _, err := authutil.Setup(ctx, authutil.SetupParams{Database: database, Files: vfstest.NewMemVFS("files"), Username: "ada", AuthKey: dbtest.AuthKey("long-enough"), SaltSecret: dbtest.SaltSecret}); err != nil {
		t.Fatalf("Setup: %v", err)
	}

	for _, tc := range []struct {
		username, password string
		want               error
	}{
		{"ada", dbtest.AuthKey("long-enough"), nil},
		{"ada", dbtest.AuthKey("wrong-password"), authutil.ErrIncorrectPassword},
		{"ada", "", authutil.ErrIncorrectPassword},
		{"ada", "long-enough", authutil.ErrAppTooOld},
		{"nobody", dbtest.AuthKey("long-enough"), authutil.ErrUserNotFound},
	} {
		_, err := authutil.VerifyPassword(ctx, authutil.VerifyPasswordParams{
			Queries:  database.Queries,
			Username: tc.username,
			Password: tc.password,
		})
		if !errors.Is(err, tc.want) {
			t.Errorf("%s/%q: err = %v, want %v", tc.username, tc.password, err, tc.want)
		}
	}
}
