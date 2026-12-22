package auth_test

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/autobutler-org/quark/internal/auth"
	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/internal/vault"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// putRecoveryKey sends PUT /auth/recovery-key as the caller.
func putRecoveryKey(t *testing.T, database *db.DatabaseSqlc, caller db.User, body any) *httptest.ResponseRecorder {
	t.Helper()
	return putAs(t, database, caller, "/api/v0/auth/recovery-key", body)
}

// putAs sends a PUT to path as the caller, the way requireAuth leaves a
// signed-in one; a zero user sends it with no caller.
func putAs(t *testing.T, database *db.DatabaseSqlc, caller db.User, path string, body any) *httptest.ResponseRecorder {
	t.Helper()
	return putAsSession(t, database, caller, "", path, body)
}

// putAsSession is putAs from the session whose raw token is session.
func putAsSession(t *testing.T, database *db.DatabaseSqlc, caller db.User, session, path string, body any) *httptest.ResponseRecorder {
	t.Helper()
	opts := []testkit.EngineOption{
		testkit.WithRouter(auth.NewRouter(auth.Deps{Database: database})),
	}
	if caller.ID != 0 {
		opts = append(opts, testkit.WithUser(caller.ID, caller.Username))
	}
	if session != "" {
		opts = append(opts, testkit.WithSession(authutil.SessionID(session), ""))
	}
	return testkit.DoJSON(testkit.NewTestEngine(opts...), http.MethodPut, path, body)
}

func chatKeysOf(fill byte) chat.Keys {
	b := func(n int) []byte { return bytes.Repeat([]byte{fill}, n) }
	return chat.Keys{
		BoxPublicKey: b(32), SignPublicKey: b(32), KemPublicKey: b(chat.KemPublicKeyBytes),
		WrappedByPassword: b(104), SaltPw: b(16),
		WrappedByPhrase: b(104), SaltRp: b(16),
		KdfParams: json.RawMessage(`{"alg":"argon2id13","opsLimit":3,"memLimit":67108864}`),
	}
}

func userByName(t *testing.T, queries db.Querier, username string) db.User {
	t.Helper()
	user, err := queries.GetUserByUsername(context.Background(), username)
	if err != nil {
		t.Fatal(err)
	}
	return user
}

// TestSetRecoveryKey_Rotation drives what the app does at a sign-in that
// reads legacyRecovery, such as an admin-created account's first: refused
// without a session or the caller's auth key, all-or-nothing with chat keys,
// and afterwards the key recovers the account (#2430).
func TestSetRecoveryKey_Rotation(t *testing.T) {
	engine, database := newAuthKeyEngine(t)
	queries := database.Queries
	key := dbtest.AuthKey("original-password")
	if _, err := authutil.CreateUser(context.Background(), authutil.CreateUserParams{Database: database, Username: "bob", AuthKey: key, SaltSecret: dbtest.SaltSecret, Files: vfstest.NewMemVFS("files")}); err != nil {
		t.Fatal(err)
	}
	bob := userByName(t, queries, "bob")
	recoveryKey := authKeyOf(9)

	if w := putRecoveryKey(t, database, db.User{}, map[string]string{"password": key, "recoveryKey": recoveryKey}); w.Code != http.StatusUnauthorized {
		t.Errorf("without a session = %d, want 401", w.Code)
	}
	login := postJSON(engine, "/api/v0/auth/login", map[string]string{"username": "bob", "authKey": key})
	if login.Code != http.StatusOK || decodeBody(t, login)["legacyRecovery"] != true {
		t.Fatalf("first login = %d %s, want 200 and legacyRecovery true", login.Code, login.Body)
	}
	if _, legacy, legacyRecovery := saltFor(t, engine, "bob"); legacy || legacyRecovery {
		t.Errorf("salt before rotation: legacy %v legacyRecovery %v, want false, false (#2784)", legacy, legacyRecovery)
	}

	// A session alone cannot replace the recovery credential: a wrong or
	// missing re-confirmation gets delete-account's 403, a raw password the
	// update-the-app 426, and neither writes anything.
	wrong := putRecoveryKey(t, database, bob, map[string]any{"password": authKeyOf(2), "recoveryKey": recoveryKey, "chatKeys": chatKeysOf(3)})
	missing := putRecoveryKey(t, database, bob, map[string]any{"recoveryKey": recoveryKey, "chatKeys": chatKeysOf(3)})
	for name, w := range map[string]*httptest.ResponseRecorder{"wrong key": wrong, "missing key": missing} {
		if w.Code != http.StatusForbidden || decodeBody(t, w)["error"] != authutil.ErrIncorrectPassword.Error() {
			t.Errorf("%s = %d %s, want 403 incorrect password", name, w.Code, w.Body)
		}
	}
	raw := putRecoveryKey(t, database, bob, map[string]any{"password": "original-password", "recoveryKey": recoveryKey, "chatKeys": chatKeysOf(3)})
	if raw.Code != http.StatusUpgradeRequired || decodeBody(t, raw)["error"] != authutil.ErrAppTooOld.Error() {
		t.Errorf("raw password = %d %s, want 426 with the update-the-app copy", raw.Code, raw.Body)
	}
	if row := userByName(t, queries, "bob"); row.RecoveryKeyHash != "" {
		t.Error("a refused re-confirmation stored a recovery key")
	}
	if _, err := chat.GetKeys(chat.GetKeysParams{Ctx: context.Background(), Queries: queries, UserID: bob.ID}); err == nil {
		t.Error("a refused re-confirmation stored chat keys")
	}

	for name, body := range map[string]any{
		"malformed key":       map[string]string{"password": key, "recoveryKey": "not-base64"},
		"no key":              map[string]string{"password": key},
		"malformed chat keys": map[string]any{"password": key, "recoveryKey": recoveryKey, "chatKeys": chat.Keys{}},
		"negative word count": map[string]any{"password": key, "recoveryKey": recoveryKey, "recoveryPhraseWords": -1},
		"absurd word count":   map[string]any{"password": key, "recoveryKey": recoveryKey, "recoveryPhraseWords": 65},
	} {
		if w := putRecoveryKey(t, database, bob, body); w.Code != http.StatusBadRequest {
			t.Errorf("%s = %d %s, want 400", name, w.Code, w.Body)
		}
	}

	// A chat key write that fails inside the transaction leaves the recovery
	// credential as it was.
	dropTrigger := dbtest.RefuseWrite(t, database.Db, "refuse_chat_keys", "INSERT", "user_chat_keys", "", "refused")
	if w := putRecoveryKey(t, database, bob, map[string]any{"password": key, "recoveryKey": recoveryKey, "chatKeys": chatKeysOf(3)}); w.Code != http.StatusInternalServerError {
		t.Errorf("failing chat keys write = %d %s, want 500", w.Code, w.Body)
	}
	if row := userByName(t, queries, "bob"); row.RecoveryKeyHash != "" {
		t.Error("a failed chat keys write stored a recovery key")
	}
	dropTrigger()

	if w := putRecoveryKey(t, database, bob, map[string]any{"password": key, "recoveryKey": recoveryKey, "recoveryPhraseWords": authutil.RecoveryPhraseWords, "chatKeys": chatKeysOf(3)}); w.Code != http.StatusNoContent {
		t.Fatalf("rotation = %d %s, want 204", w.Code, w.Body)
	}
	if row := userByName(t, queries, "bob"); row.RecoveryKeyHash == "" || row.RecoveryPhraseWords != authutil.RecoveryPhraseWords {
		t.Errorf("rotation stored key %q with %d words, want a key with %d", row.RecoveryKeyHash, row.RecoveryPhraseWords, authutil.RecoveryPhraseWords)
	}
	statusReq := httptest.NewRequest(http.MethodGet, "/api/v0/auth/status", nil)
	statusReq.Header.Set("Authorization", "Bearer "+decodeBody(t, login)["token"].(string))
	status := httptest.NewRecorder()
	engine.ServeHTTP(status, statusReq)
	if body := decodeBody(t, status); body["shortRecoveryPhrase"] != false {
		t.Errorf("status after a 16-word rotation = %s, want shortRecoveryPhrase false", status.Body)
	}
	got, err := chat.GetKeys(chat.GetKeysParams{Ctx: context.Background(), Queries: queries, UserID: bob.ID})
	if err != nil || !bytes.Equal(got.Keys.WrappedByPhrase, bytes.Repeat([]byte{3}, 104)) {
		t.Errorf("rotation didn't store the re-wrapped chat keys: %v", err)
	}
	if _, _, legacyRecovery := saltFor(t, engine, "bob"); legacyRecovery {
		t.Error("salt after rotation should read legacyRecovery false")
	}
	if w := postJSON(engine, "/api/v0/auth/login", map[string]string{"username": "bob", "authKey": key}); decodeBody(t, w)["legacyRecovery"] != false {
		t.Errorf("login after rotation = %s, want legacyRecovery false", w.Body)
	}

	wrongKey := postJSON(engine, "/api/v0/auth/recover/keys", map[string]string{"username": "bob", "recoveryKey": authKeyOf(8)})
	unknown := postJSON(engine, "/api/v0/auth/recover/keys", map[string]string{"username": "nobody", "recoveryKey": recoveryKey})
	if wrongKey.Code != http.StatusBadRequest || unknown.Body.String() != wrongKey.Body.String() {
		t.Errorf("recover/keys with a wrong key = %d %s and an unknown user %s, want the same 400", wrongKey.Code, wrongKey.Body, unknown.Body)
	}
	if w := postJSON(engine, "/api/v0/auth/recover/keys", map[string]string{"username": "bob", "recoveryKey": recoveryKey}); w.Code != http.StatusOK {
		t.Errorf("recover/keys with the key = %d %s, want 200", w.Code, w.Body)
	}
	if w := postJSON(engine, "/api/v0/auth/recover", map[string]string{"username": "bob", "recoveryKey": recoveryKey, "newAuthKey": authKeyOf(2)}); w.Code != http.StatusOK {
		t.Fatalf("recover with the key = %d %s, want 200", w.Code, w.Body)
	}
	if w := postJSON(engine, "/api/v0/auth/login", map[string]string{"username": "bob", "authKey": authKeyOf(2)}); w.Code != http.StatusOK {
		t.Errorf("login with the recovered auth key = %d, want 200", w.Code)
	}
}

// TestRequestAccount_RecoveryKey asks for an account with a recovery key: no
// phrase comes back, a malformed key is refused, and the key recovers the
// account once it is approved.
func TestRequestAccount_RecoveryKey(t *testing.T) {
	engine, database := newAuthKeyEngine(t)
	recoveryKey := authKeyOf(9)

	if w := postJSON(engine, "/api/v0/auth/request-account", map[string]string{"username": "asker", "authKey": authKeyOf(1), "recoveryKey": "not-base64"}); w.Code != http.StatusBadRequest {
		t.Errorf("malformed recovery key = %d %s, want 400", w.Code, w.Body)
	}
	if w := postJSON(engine, "/api/v0/auth/request-account", map[string]any{"username": "asker", "authKey": authKeyOf(1), "recoveryKey": recoveryKey, "recoveryPhraseWords": 65}); w.Code != http.StatusBadRequest {
		t.Errorf("absurd word count = %d %s, want 400", w.Code, w.Body)
	}
	requested := postJSON(engine, "/api/v0/auth/request-account", map[string]any{"username": "asker", "authKey": authKeyOf(1), "recoveryKey": recoveryKey, "recoveryPhraseWords": 6})
	if requested.Code != http.StatusCreated {
		t.Fatalf("request-account = %d %s", requested.Code, requested.Body)
	}
	if _, has := decodeBody(t, requested)["recoveryPhrase"]; has {
		t.Errorf("request with a recovery key returned a phrase: %s", requested.Body)
	}
	if row := userByName(t, database.Queries, "asker"); row.RecoveryPhraseWords != 6 {
		t.Errorf("request-account stored %d words, want 6", row.RecoveryPhraseWords)
	}
	setUserStatus(t, database.Queries, "asker", authutil.StatusPending, authutil.StatusActive)
	if w := getPath(engine, "/api/v0/auth/salt?username=asker"); decodeBody(t, w)["legacyRecovery"] != false {
		t.Errorf("salt = %s, want legacyRecovery false", w.Body)
	}
	if w := postJSON(engine, "/api/v0/auth/recover", map[string]string{"username": "asker", "recoveryKey": recoveryKey, "newAuthKey": authKeyOf(2)}); w.Code != http.StatusOK {
		t.Errorf("recover with the requested key = %d %s, want 200", w.Code, w.Body)
	}
}

// TestSetRecoveryKey_ConfirmCurrentKey adds phrase wraps to existing chat keys
// and vault key when confirmed with the caller's password and
// currentRecoveryKey, without changing the recovery credential (#3530).
func TestSetRecoveryKey_ConfirmCurrentKey(t *testing.T) {
	ctx := context.Background()
	engine, database := newAuthKeyEngine(t)
	queries := database.Queries
	passKey := dbtest.AuthKey("original-password")
	recoveryKey := authKeyOf(9)

	// Create an account that already has a recovery key, and one without.
	createdAda, err := authutil.CreateUser(ctx, authutil.CreateUserParams{
		Database:   database,
		Username:   "ada",
		AuthKey:    passKey,
		SaltSecret: dbtest.SaltSecret,
		Files:      vfstest.NewMemVFS("files"),
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := authutil.SetRecoveryKey(ctx, database, authutil.SetRecoveryKeyParams{
		UserID:              createdAda.UserID,
		RecoveryKey:         recoveryKey,
		RecoveryPhraseWords: authutil.RecoveryPhraseWords,
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := authutil.CreateUser(ctx, authutil.CreateUserParams{
		Database:   database,
		Username:   "cy",
		AuthKey:    passKey,
		SaltSecret: dbtest.SaltSecret,
		Files:      vfstest.NewMemVFS("files"),
	}); err != nil {
		t.Fatal(err)
	}
	ada := userByName(t, queries, "ada")
	noKey := userByName(t, queries, "cy")

	// Seed chat keys and vault key with no phrase wrap.
	noPhraseChat := chat.Keys{
		BoxPublicKey: bytes.Repeat([]byte{1}, 32), SignPublicKey: bytes.Repeat([]byte{1}, 32),
		KemPublicKey:      bytes.Repeat([]byte{1}, chat.KemPublicKeyBytes),
		WrappedByPassword: bytes.Repeat([]byte{1}, 104), SaltPw: bytes.Repeat([]byte{1}, 16),
		KdfParams: json.RawMessage(`{"alg":"argon2id13","opsLimit":3,"memLimit":67108864}`),
	}
	if _, err := chat.PutKeys(chat.PutKeysParams{Ctx: ctx, Queries: queries, UserID: ada.ID, Keys: noPhraseChat}); err != nil {
		t.Fatal(err)
	}
	noPhraseVault := vault.Key{
		WrappedByPassword: bytes.Repeat([]byte{1}, 72), SaltPw: bytes.Repeat([]byte{1}, 16),
		KdfParams: json.RawMessage(`{"alg":"argon2id13","opsLimit":3,"memLimit":67108864}`),
	}
	if _, err := vault.CreateKey(vault.CreateKeyParams{Ctx: ctx, Queries: queries, UserID: ada.ID, Key: noPhraseVault}); err != nil {
		t.Fatal(err)
	}

	unchanged := func(after string) {
		t.Helper()
		row := userByName(t, queries, "ada")
		if row.RecoveryKeyHash != ada.RecoveryKeyHash || row.RecoveryPhraseWords != ada.RecoveryPhraseWords {
			t.Errorf("%s changed recovery credential", after)
		}
		if got, err := chat.GetKeys(chat.GetKeysParams{Ctx: ctx, Queries: queries, UserID: ada.ID}); err != nil || got.Keys.WrappedByPhrase != nil {
			t.Errorf("%s touched chat keys phrase wrap: %v", after, err)
		}
		if got, err := vault.GetKey(vault.GetKeyParams{Ctx: ctx, Queries: queries, UserID: ada.ID}); err != nil || got.WrappedByPhrase != nil {
			t.Errorf("%s touched vault key phrase wrap: %v", after, err)
		}
	}

	wrappedChat := chatKeysOf(5)
	wrappedVault := vaultKeyOf(6)

	for name, body := range map[string]any{
		"both keys": map[string]any{
			"password": passKey, "recoveryKey": authKeyOf(7), "currentRecoveryKey": recoveryKey, "chatKeys": wrappedChat,
		},
		"neither wrap": map[string]any{
			"password": passKey, "currentRecoveryKey": recoveryKey,
		},
		"word count with current key": map[string]any{
			"password": passKey, "currentRecoveryKey": recoveryKey, "recoveryPhraseWords": 16, "chatKeys": wrappedChat,
		},
		"malformed current key": map[string]any{
			"password": passKey, "currentRecoveryKey": "not-base64", "chatKeys": wrappedChat,
		},
	} {
		if w := putRecoveryKey(t, database, ada, body); w.Code != http.StatusBadRequest {
			t.Errorf("%s = %d %s, want 400", name, w.Code, w.Body)
		}
		unchanged(name)
	}

	wrongPass := putRecoveryKey(t, database, ada, map[string]any{
		"password": authKeyOf(2), "currentRecoveryKey": recoveryKey, "chatKeys": wrappedChat, "vaultKey": wrappedVault,
	})
	if wrongPass.Code != http.StatusForbidden || decodeBody(t, wrongPass)["error"] != authutil.ErrIncorrectPassword.Error() {
		t.Errorf("wrong password = %d %s, want 403 incorrect password", wrongPass.Code, wrongPass.Body)
	}
	unchanged("wrong password")

	wrongCurrent := putRecoveryKey(t, database, ada, map[string]any{
		"password": passKey, "currentRecoveryKey": authKeyOf(8), "chatKeys": wrappedChat, "vaultKey": wrappedVault,
	})
	if wrongCurrent.Code != http.StatusForbidden || decodeBody(t, wrongCurrent)["error"] != authutil.ErrInvalidRecoveryPhrase.Error() {
		t.Errorf("wrong current recovery key = %d %s, want 403 invalid recovery phrase", wrongCurrent.Code, wrongCurrent.Body)
	}
	unchanged("wrong current key")

	if w := putRecoveryKey(t, database, noKey, map[string]any{
		"password": passKey, "currentRecoveryKey": recoveryKey, "chatKeys": wrappedChat,
	}); w.Code != http.StatusForbidden || decodeBody(t, w)["error"] != authutil.ErrInvalidRecoveryPhrase.Error() {
		t.Errorf("account with no recovery key = %d %s, want 403 invalid recovery phrase", w.Code, w.Body)
	}

	// Failing vault write inside the transaction rolls back chatKeys too.
	dropTrigger := dbtest.RefuseWrite(t, database.Db, "refuse_vault_keys", "UPDATE", "vault_keys", "", "refused")
	if w := putRecoveryKey(t, database, ada, map[string]any{
		"password": passKey, "currentRecoveryKey": recoveryKey, "chatKeys": wrappedChat, "vaultKey": wrappedVault,
	}); w.Code != http.StatusInternalServerError {
		t.Errorf("failing vault write = %d %s, want 500", w.Code, w.Body)
	}
	dropTrigger()
	unchanged("failed transaction")

	if w := putRecoveryKey(t, database, ada, map[string]any{
		"password": passKey, "currentRecoveryKey": recoveryKey, "chatKeys": wrappedChat, "vaultKey": wrappedVault,
	}); w.Code != http.StatusNoContent {
		t.Fatalf("confirm current key = %d %s, want 204", w.Code, w.Body)
	}

	after := userByName(t, queries, "ada")
	if after.RecoveryKeyHash != ada.RecoveryKeyHash || after.RecoveryPhraseWords != ada.RecoveryPhraseWords {
		t.Errorf("confirm modified recovery credential: hash %q words %d, want %q words %d",
			after.RecoveryKeyHash, after.RecoveryPhraseWords, ada.RecoveryKeyHash, ada.RecoveryPhraseWords)
	}
	gotChat, err := chat.GetKeys(chat.GetKeysParams{Ctx: ctx, Queries: queries, UserID: ada.ID})
	if err != nil || !bytes.Equal(gotChat.Keys.WrappedByPhrase, wrappedChat.WrappedByPhrase) {
		t.Errorf("chat keys not updated: %v", err)
	}
	gotVault, err := vault.GetKey(vault.GetKeyParams{Ctx: ctx, Queries: queries, UserID: ada.ID})
	if err != nil || !bytes.Equal(gotVault.WrappedByPhrase, wrappedVault.WrappedByPhrase) {
		t.Errorf("vault key not updated: %v", err)
	}

	if w := postJSON(engine, "/api/v0/auth/recover/keys", map[string]string{"username": "ada", "recoveryKey": recoveryKey}); w.Code != http.StatusOK {
		t.Errorf("recover/keys after confirming phrase wrap = %d %s, want 200", w.Code, w.Body)
	}
	if w := postJSON(engine, "/api/v0/auth/recover/vault-key", map[string]string{"username": "ada", "recoveryKey": recoveryKey}); w.Code != http.StatusOK {
		t.Errorf("recover/vault-key after confirming phrase wrap = %d %s, want 200", w.Code, w.Body)
	}
}
