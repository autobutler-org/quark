package auth_test

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/audit"
	"github.com/autobutler-org/quark/internal/auth"
	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/internal/vault"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// TestRecoverAccount_NamedAccount drives POST /auth/recover against a Quark
// with two accounts. The recovery key is checked against the account the
// request names, and an unknown username is indistinguishable from a wrong
// key.
func TestRecoverAccount_NamedAccount(t *testing.T) {
	engine, database := newAuthKeyEngine(t)
	ctx := context.Background()
	createRecoverableUser(t, database.Queries, "bob", "bob-phrase")

	recoverAs := func(username, phrase string) *httptest.ResponseRecorder {
		return postJSON(engine, "/api/v1/auth/recover", map[string]string{
			"username":    username,
			"recoveryKey": dbtest.AuthKey(phrase),
			"newAuthKey":  dbtest.AuthKey("brand-new-password"),
		})
	}

	wrongUser := recoverAs("admin", "bob-phrase")
	if wrongUser.Code != http.StatusBadRequest {
		t.Errorf("admin with bob's key = %d, want 400: %s", wrongUser.Code, wrongUser.Body.String())
	}
	unknownUser := recoverAs("nobody", "bob-phrase")
	if unknownUser.Code != http.StatusBadRequest {
		t.Errorf("unknown user = %d, want 400: %s", unknownUser.Code, unknownUser.Body.String())
	}
	if unknownUser.Body.String() != wrongUser.Body.String() {
		t.Errorf("unknown user body %q differs from wrong key body %q", unknownUser.Body.String(), wrongUser.Body.String())
	}

	rightUser := recoverAs("bob", "bob-phrase")
	if rightUser.Code != http.StatusOK {
		t.Fatalf("bob with bob's key = %d, want 200: %s", rightUser.Code, rightUser.Body.String())
	}
	if _, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{Username: "bob", AuthKey: dbtest.AuthKey("brand-new-password")}); err != nil {
		t.Errorf("bob should log in with the new password: %v", err)
	}
	if _, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{Username: "admin", AuthKey: dbtest.AuthKey("admin-password")}); err != nil {
		t.Errorf("admin's password must be untouched: %v", err)
	}
}

// createRecoverableUser adds an active account that signs in with the auth key
// of "original-password" and recovers with the recovery key of phrase.
func createRecoverableUser(t *testing.T, queries db.Querier, username, phrase string) {
	t.Helper()
	keyHash, err := authutil.HashKey(dbtest.AuthKey("original-password"))
	if err != nil {
		t.Fatal(err)
	}
	recoveryHash, err := authutil.HashKey(dbtest.AuthKey(phrase))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := queries.CreateUser(context.Background(), db.CreateUserParams{
		Username:        username,
		AuthKeyHash:     keyHash,
		AuthSalt:        "AAAAAAAAAAAAAAAAAAAAAA==",
		RecoveryKeyHash: recoveryHash,
	}); err != nil {
		t.Fatal(err)
	}
}

// TestRecover_ChatKeys drives the two recovery requests of #2416: fetch the
// wrapped keys with the recovery key, then reset the password and store the
// re-wrapped keys in one request, which rolls back together.
func TestRecover_ChatKeys(t *testing.T) {
	database := dbtest.NewDB(t)
	ctx := context.Background()
	if _, err := authutil.Setup(ctx, authutil.SetupParams{Database: database, Files: vfstest.NewMemVFS("files"), Username: "admin", AuthKey: dbtest.AuthKey("admin-password"), SaltSecret: dbtest.SaltSecret}); err != nil {
		t.Fatal(err)
	}
	const phrase = "apple-bread-cloud-delta-eagle-flame"
	createRecoverableUser(t, database.Queries, "bob", phrase)
	bob, err := database.Queries.GetUserByUsername(ctx, "bob")
	if err != nil {
		t.Fatal(err)
	}

	engine := newPublicAuthEngine(t, database)
	post := func(path string, body any) *httptest.ResponseRecorder {
		encoded, _ := json.Marshal(body)
		req := httptest.NewRequest(http.MethodPost, "/api/v1"+path, bytes.NewReader(encoded))
		req.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		engine.ServeHTTP(w, req)
		return w
	}
	keys := func(fill byte) chat.Keys {
		b := func(n int) []byte { return bytes.Repeat([]byte{fill}, n) }
		return chat.Keys{
			BoxPublicKey: b(32), SignPublicKey: b(32), KemPublicKey: b(chat.KemPublicKeyBytes),
			WrappedByPassword: b(104), SaltPw: b(16),
			WrappedByPhrase: b(104), SaltRp: b(16),
			KdfParams: json.RawMessage(`{"alg":"argon2id13","opsLimit":3,"memLimit":67108864}`),
		}
	}
	fetch := map[string]string{"username": "bob", "recoveryKey": dbtest.AuthKey(phrase)}

	if w := post("/auth/recover/keys", fetch); w.Code != http.StatusNotFound {
		t.Fatalf("fetch before bob has keys = %d %s, want 404", w.Code, w.Body)
	}
	if _, err := chat.PutKeys(chat.PutKeysParams{Ctx: ctx, Queries: database.Queries, UserID: bob.ID, Keys: keys(1)}); err != nil {
		t.Fatal(err)
	}
	if w := post("/auth/recover/keys", map[string]string{"username": "bob", "recoveryKey": dbtest.AuthKey("wrong-phrase")}); w.Code != http.StatusBadRequest {
		t.Errorf("fetch with a wrong phrase = %d, want 400", w.Code)
	}
	w := post("/auth/recover/keys", fetch)
	if w.Code != http.StatusOK {
		t.Fatalf("fetch = %d %s, want 200", w.Code, w.Body)
	}
	var fetched map[string]any
	_ = json.Unmarshal(w.Body.Bytes(), &fetched)
	if fetched["wrappedByPhrase"] != base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{1}, 104)) {
		t.Errorf("fetched = %v, want bob's phrase wrap", fetched)
	}

	// Malformed keys refuse the whole recovery: the old password still works.
	bad := keys(2)
	bad.SaltPw = nil
	if w := post("/auth/recover", map[string]any{"username": "bob", "recoveryKey": dbtest.AuthKey(phrase), "newAuthKey": dbtest.AuthKey("brand-new-password"), "chatKeys": bad}); w.Code != http.StatusBadRequest {
		t.Fatalf("recover with malformed keys = %d %s, want 400", w.Code, w.Body)
	}
	if _, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{Username: "bob", AuthKey: dbtest.AuthKey("brand-new-password")}); err == nil {
		t.Error("a refused recovery changed the password")
	}

	w = post("/auth/recover", map[string]any{"username": "bob", "recoveryKey": dbtest.AuthKey(phrase), "newAuthKey": dbtest.AuthKey("brand-new-password"), "chatKeys": keys(3)})
	if w.Code != http.StatusOK {
		t.Fatalf("recover = %d %s, want 200", w.Code, w.Body)
	}
	got, err := chat.GetKeys(chat.GetKeysParams{Ctx: ctx, Queries: database.Queries, UserID: bob.ID})
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(got.Keys.WrappedByPassword, bytes.Repeat([]byte{3}, 104)) {
		t.Errorf("recover didn't store the re-wrapped keys: %v", got.Keys.WrappedByPassword)
	}

	// Recovering without chatKeys leaves them alone.
	if w := post("/auth/recover", map[string]any{"username": "bob", "recoveryKey": dbtest.AuthKey(phrase), "newAuthKey": dbtest.AuthKey("another-password")}); w.Code != http.StatusOK {
		t.Fatalf("recover without keys = %d %s", w.Code, w.Body)
	}
	if again, _ := chat.GetKeys(chat.GetKeysParams{Ctx: ctx, Queries: database.Queries, UserID: bob.ID}); !bytes.Equal(again.Keys.WrappedByPassword, got.Keys.WrappedByPassword) {
		t.Error("recover without chatKeys changed the stored keys")
	}

	if w := post("/auth/recover", map[string]any{"username": "bob", "recoveryKey": dbtest.AuthKey(phrase), "newAuthKey": strings.Repeat("p", 9<<10)}); w.Code != http.StatusBadRequest {
		t.Errorf("recover with a 9 KiB body = %d, want 400", w.Code)
	}
}

// putRecoveryKey sends PUT /auth/recovery-key as the caller.
func putRecoveryKey(t *testing.T, database *db.DatabaseSqlc, caller db.User, body any) *httptest.ResponseRecorder {
	t.Helper()
	return putAs(t, database, caller, "/api/v1/auth/recovery-key", body)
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
	login := postJSON(engine, "/api/v1/auth/login", map[string]string{"username": "bob", "authKey": key})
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
	statusReq := httptest.NewRequest(http.MethodGet, "/api/v1/auth/status", nil)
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
	if w := postJSON(engine, "/api/v1/auth/login", map[string]string{"username": "bob", "authKey": key}); decodeBody(t, w)["legacyRecovery"] != false {
		t.Errorf("login after rotation = %s, want legacyRecovery false", w.Body)
	}

	wrongKey := postJSON(engine, "/api/v1/auth/recover/keys", map[string]string{"username": "bob", "recoveryKey": authKeyOf(8)})
	unknown := postJSON(engine, "/api/v1/auth/recover/keys", map[string]string{"username": "nobody", "recoveryKey": recoveryKey})
	if wrongKey.Code != http.StatusBadRequest || unknown.Body.String() != wrongKey.Body.String() {
		t.Errorf("recover/keys with a wrong key = %d %s and an unknown user %s, want the same 400", wrongKey.Code, wrongKey.Body, unknown.Body)
	}
	if w := postJSON(engine, "/api/v1/auth/recover/keys", map[string]string{"username": "bob", "recoveryKey": recoveryKey}); w.Code != http.StatusOK {
		t.Errorf("recover/keys with the key = %d %s, want 200", w.Code, w.Body)
	}
	if w := postJSON(engine, "/api/v1/auth/recover", map[string]string{"username": "bob", "recoveryKey": recoveryKey, "newAuthKey": authKeyOf(2)}); w.Code != http.StatusOK {
		t.Fatalf("recover with the key = %d %s, want 200", w.Code, w.Body)
	}
	if w := postJSON(engine, "/api/v1/auth/login", map[string]string{"username": "bob", "authKey": authKeyOf(2)}); w.Code != http.StatusOK {
		t.Errorf("login with the recovered auth key = %d, want 200", w.Code)
	}
}

// TestRequestAccount_RecoveryKey asks for an account with a recovery key: no
// phrase comes back, a malformed key is refused, and the key recovers the
// account once it is approved.
func TestRequestAccount_RecoveryKey(t *testing.T) {
	engine, database := newAuthKeyEngine(t)
	recoveryKey := authKeyOf(9)

	if w := postJSON(engine, "/api/v1/auth/request-account", map[string]string{"username": "asker", "authKey": authKeyOf(1), "recoveryKey": "not-base64"}); w.Code != http.StatusBadRequest {
		t.Errorf("malformed recovery key = %d %s, want 400", w.Code, w.Body)
	}
	if w := postJSON(engine, "/api/v1/auth/request-account", map[string]any{"username": "asker", "authKey": authKeyOf(1), "recoveryKey": recoveryKey, "recoveryPhraseWords": 65}); w.Code != http.StatusBadRequest {
		t.Errorf("absurd word count = %d %s, want 400", w.Code, w.Body)
	}
	requested := postJSON(engine, "/api/v1/auth/request-account", map[string]any{"username": "asker", "authKey": authKeyOf(1), "recoveryKey": recoveryKey, "recoveryPhraseWords": 6})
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
	if w := getPath(engine, "/api/v1/auth/salt?username=asker"); decodeBody(t, w)["legacyRecovery"] != false {
		t.Errorf("salt = %s, want legacyRecovery false", w.Body)
	}
	if w := postJSON(engine, "/api/v1/auth/recover", map[string]string{"username": "asker", "recoveryKey": recoveryKey, "newAuthKey": authKeyOf(2)}); w.Code != http.StatusOK {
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

	if w := postJSON(engine, "/api/v1/auth/recover/keys", map[string]string{"username": "ada", "recoveryKey": recoveryKey}); w.Code != http.StatusOK {
		t.Errorf("recover/keys after confirming phrase wrap = %d %s, want 200", w.Code, w.Body)
	}
	if w := postJSON(engine, "/api/v1/auth/recover/vault-key", map[string]string{"username": "ada", "recoveryKey": recoveryKey}); w.Code != http.StatusOK {
		t.Errorf("recover/vault-key after confirming phrase wrap = %d %s, want 200", w.Code, w.Body)
	}
}

// vaultKeyOf is a well-formed wrapped vault key whose bytes are all fill.
func vaultKeyOf(fill byte) vault.Key {
	b := func(n int) []byte { return bytes.Repeat([]byte{fill}, n) }
	return vault.Key{
		WrappedByPassword: b(72), SaltPw: b(16),
		WrappedByPhrase: b(72), SaltRp: b(16),
		KdfParams: json.RawMessage(`{"alg":"argon2id13","opsLimit":3,"memLimit":67108864}`),
	}
}

// vaultPasswordWrap is the password wrap of userID's vault key, nil when it
// has none.
func vaultPasswordWrap(t *testing.T, queries db.Querier, userID int64) []byte {
	t.Helper()
	got, err := vault.GetKey(vault.GetKeyParams{Ctx: context.Background(), Queries: queries, UserID: userID})
	if err != nil {
		return nil
	}
	return got.WrappedByPassword
}

// TestChangePassword_VaultKey re-wraps the vault key with the password, in the
// one transaction: a malformed vault key or a failed write changes nothing,
// the chat keys and the password included.
func TestChangePassword_VaultKey(t *testing.T) {
	const path = "/api/v1/auth/password"
	ctx := context.Background()
	engine, database := newAuthKeyEngine(t)
	queries := database.Queries
	oldKey, newKey := dbtest.AuthKey("original-password"), dbtest.AuthKey("new-password")
	if _, err := authutil.CreateUser(ctx, authutil.CreateUserParams{Database: database, Username: "bob", AuthKey: oldKey, SaltSecret: dbtest.SaltSecret, Files: vfstest.NewMemVFS("files")}); err != nil {
		t.Fatal(err)
	}
	bob := userByName(t, queries, "bob")
	if _, err := chat.PutKeys(chat.PutKeysParams{Ctx: ctx, Queries: queries, UserID: bob.ID, Keys: chatKeysOf(1)}); err != nil {
		t.Fatal(err)
	}
	if _, err := vault.CreateKey(vault.CreateKeyParams{Ctx: ctx, Queries: queries, UserID: bob.ID, Key: vaultKeyOf(1)}); err != nil {
		t.Fatal(err)
	}
	unchanged := func(after string) {
		t.Helper()
		if row := userByName(t, queries, "bob"); row.AuthKeyHash != bob.AuthKeyHash {
			t.Errorf("%s changed the auth key", after)
		}
		if got, _ := chat.GetKeys(chat.GetKeysParams{Ctx: ctx, Queries: queries, UserID: bob.ID}); !bytes.Equal(got.Keys.WrappedByPassword, chatKeysOf(1).WrappedByPassword) {
			t.Errorf("%s changed the chat keys", after)
		}
		if !bytes.Equal(vaultPasswordWrap(t, queries, bob.ID), vaultKeyOf(1).WrappedByPassword) {
			t.Errorf("%s changed the vault key", after)
		}
	}

	bad := vaultKeyOf(3)
	bad.SaltRp = nil
	if w := putAs(t, database, bob, path, map[string]any{"password": oldKey, "newAuthKey": newKey, "chatKeys": chatKeysOf(3), "vaultKey": bad}); w.Code != http.StatusBadRequest {
		t.Errorf("malformed vault key = %d %s, want 400", w.Code, w.Body)
	}
	unchanged("a malformed vault key")

	dropTrigger := dbtest.RefuseWrite(t, database.Db, "refuse_vault_keys", "UPDATE", "vault_keys", "", "refused")
	if w := putAs(t, database, bob, path, map[string]any{"password": oldKey, "newAuthKey": newKey, "chatKeys": chatKeysOf(3), "vaultKey": vaultKeyOf(3)}); w.Code != http.StatusInternalServerError {
		t.Errorf("failing vault key write = %d %s, want 500", w.Code, w.Body)
	}
	dropTrigger()
	unchanged("a failed vault key write")

	if w := putAs(t, database, bob, path, map[string]any{"password": oldKey, "newAuthKey": newKey, "chatKeys": chatKeysOf(3), "vaultKey": vaultKeyOf(3)}); w.Code != http.StatusNoContent {
		t.Fatalf("change = %d %s, want 204", w.Code, w.Body)
	}
	if !bytes.Equal(vaultPasswordWrap(t, queries, bob.ID), vaultKeyOf(3).WrappedByPassword) {
		t.Error("change didn't store the re-wrapped vault key")
	}
	if code := postJSON(engine, "/api/v1/auth/login", map[string]string{"username": "bob", "authKey": newKey}).Code; code != http.StatusOK {
		t.Errorf("login with the new password = %d, want 200", code)
	}

	// Without vaultKey the stored one is left as it is.
	if w := putAs(t, database, bob, path, map[string]any{"password": newKey, "newAuthKey": authKeyOf(7)}); w.Code != http.StatusNoContent {
		t.Fatalf("change without a vault key = %d %s, want 204", w.Code, w.Body)
	}
	if !bytes.Equal(vaultPasswordWrap(t, queries, bob.ID), vaultKeyOf(3).WrappedByPassword) {
		t.Error("change without a vault key touched the stored one")
	}
}

// TestSetRecoveryKey_VaultKey re-wraps the vault key with a new recovery key,
// in the one transaction.
func TestSetRecoveryKey_VaultKey(t *testing.T) {
	ctx := context.Background()
	_, database := newAuthKeyEngine(t)
	queries := database.Queries
	key := dbtest.AuthKey("original-password")
	if _, err := authutil.CreateUser(ctx, authutil.CreateUserParams{Database: database, Username: "bob", AuthKey: key, SaltSecret: dbtest.SaltSecret, Files: vfstest.NewMemVFS("files")}); err != nil {
		t.Fatal(err)
	}
	bob := userByName(t, queries, "bob")
	if _, err := vault.CreateKey(vault.CreateKeyParams{Ctx: ctx, Queries: queries, UserID: bob.ID, Key: vaultKeyOf(1)}); err != nil {
		t.Fatal(err)
	}

	if w := putRecoveryKey(t, database, bob, map[string]any{"password": key, "recoveryKey": authKeyOf(9), "vaultKey": vault.Key{}}); w.Code != http.StatusBadRequest {
		t.Errorf("malformed vault key = %d %s, want 400", w.Code, w.Body)
	}
	if row := userByName(t, queries, "bob"); row.RecoveryKeyHash != "" {
		t.Error("a malformed vault key let the recovery key through")
	}

	if w := putRecoveryKey(t, database, bob, map[string]any{"password": key, "recoveryKey": authKeyOf(9), "vaultKey": vaultKeyOf(4)}); w.Code != http.StatusNoContent {
		t.Fatalf("rotation = %d %s, want 204", w.Code, w.Body)
	}
	if row := userByName(t, queries, "bob"); row.RecoveryKeyHash == "" {
		t.Error("rotation should store the recovery key")
	}
	if !bytes.Equal(vaultPasswordWrap(t, queries, bob.ID), vaultKeyOf(4).WrappedByPassword) {
		t.Error("rotation didn't store the re-wrapped vault key")
	}
}

// TestRecover_VaultKey drives the vault's half of recovery: fetch the wrapped
// vault key with the recovery key, as /auth/recover/keys does for chat, then
// reset the password and store the re-wrapped key in one request, announced
// to the account alone.
func TestRecover_VaultKey(t *testing.T) {
	database := dbtest.NewDB(t)
	ctx := context.Background()
	if _, err := authutil.Setup(ctx, authutil.SetupParams{Database: database, Files: vfstest.NewMemVFS("files"), Username: "admin", AuthKey: dbtest.AuthKey("admin-password"), SaltSecret: dbtest.SaltSecret}); err != nil {
		t.Fatal(err)
	}
	const phrase = "apple-bread-cloud-delta-eagle-flame"
	createRecoverableUser(t, database.Queries, "bob", phrase)
	bob := userByName(t, database.Queries, "bob")

	bus, events := testkit.NewEventBus(t)
	engine := testkit.NewTestEngine(
		testkit.WithRouter(auth.NewRouter(auth.Deps{
			Database: database,
			EventBus: bus,
			Settings: settingsutil.NewStore(database.Queries),
		})),
	)
	post := func(path string, body any) *httptest.ResponseRecorder {
		return postJSON(engine, "/api/v1"+path, body)
	}
	fetch := map[string]string{"username": "bob", "recoveryKey": dbtest.AuthKey(phrase)}
	recoverWith := func(newPassword string, vaultKey any) *httptest.ResponseRecorder {
		return post("/auth/recover", map[string]any{"username": "bob", "recoveryKey": dbtest.AuthKey(phrase), "newAuthKey": dbtest.AuthKey(newPassword), "vaultKey": vaultKey})
	}

	if w := post("/auth/recover/vault-key", fetch); w.Code != http.StatusNotFound {
		t.Fatalf("fetch before bob has a vault = %d %s, want 404", w.Code, w.Body)
	}
	if _, err := vault.CreateKey(vault.CreateKeyParams{Ctx: ctx, Queries: database.Queries, UserID: bob.ID, Key: vaultKeyOf(1)}); err != nil {
		t.Fatal(err)
	}
	if w := post("/auth/recover/vault-key", map[string]string{"username": "bob", "recoveryKey": dbtest.AuthKey("wrong-phrase")}); w.Code != http.StatusBadRequest {
		t.Errorf("fetch with a wrong phrase = %d, want 400", w.Code)
	}
	if w := post("/auth/recover/vault-key", map[string]string{"username": "nobody", "recoveryKey": dbtest.AuthKey(phrase)}); w.Code != http.StatusBadRequest {
		t.Errorf("fetch for an unknown account = %d, want 400", w.Code)
	}
	w := post("/auth/recover/vault-key", fetch)
	if w.Code != http.StatusOK {
		t.Fatalf("fetch = %d %s, want 200", w.Code, w.Body)
	}
	var fetched vault.Key
	if err := json.Unmarshal(w.Body.Bytes(), &fetched); err != nil || !bytes.Equal(fetched.WrappedByPhrase, vaultKeyOf(1).WrappedByPhrase) {
		t.Errorf("fetched = %s, want bob's phrase wrap", w.Body)
	}

	// A malformed vault key refuses the whole recovery: the old password
	// still works and the key is as it was.
	if w := recoverWith("brand-new-password", vault.Key{SaltPw: []byte{1}}); w.Code != http.StatusBadRequest {
		t.Fatalf("recover with a malformed vault key = %d %s, want 400", w.Code, w.Body)
	}
	if _, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{Username: "bob", AuthKey: dbtest.AuthKey("brand-new-password")}); err == nil {
		t.Error("a refused recovery changed the password")
	}
	if !bytes.Equal(vaultPasswordWrap(t, database.Queries, bob.ID), vaultKeyOf(1).WrappedByPassword) {
		t.Error("a refused recovery changed the vault key")
	}

	for len(events) > 0 {
		<-events
	}
	if w := recoverWith("brand-new-password", vaultKeyOf(5)); w.Code != http.StatusOK {
		t.Fatalf("recover = %d %s, want 200", w.Code, w.Body)
	}
	if !bytes.Equal(vaultPasswordWrap(t, database.Queries, bob.ID), vaultKeyOf(5).WrappedByPassword) {
		t.Error("recover didn't store the re-wrapped vault key")
	}
	select {
	case evt := <-events:
		if evt.Kind != eventbus.EventVaultChanged || evt.Data != (eventbus.VaultChanged{UserID: bob.ID}) {
			t.Errorf("recover published %+v, want vault_changed for bob", evt)
		}
	default:
		t.Error("recover with a vault key published nothing")
	}
}

// TestAccountSecurityChangesReachTheAuditLog checks a password change, a new
// recovery key and a recovery each land in the account's own audit events
// once, and that a refused attempt records nothing (#5416).
func TestAccountSecurityChangesReachTheAuditLog(t *testing.T) {
	engine, database := newAuthKeyEngine(t)
	queries := database.Queries
	ctx := context.Background()
	oldKey, newKey := dbtest.AuthKey("original-password"), dbtest.AuthKey("new-password")
	if _, err := authutil.CreateUser(ctx, authutil.CreateUserParams{Database: database, Username: "bob", AuthKey: oldKey, SaltSecret: dbtest.SaltSecret, Files: vfstest.NewMemVFS("files")}); err != nil {
		t.Fatal(err)
	}
	bob := userByName(t, queries, "bob")
	recoveryKey := authKeyOf(9)

	// Refused: a wrong current password, and a recovery with a wrong key.
	if w := putAs(t, database, bob, "/api/v1/auth/password", map[string]any{"password": authKeyOf(2), "newAuthKey": newKey}); w.Code != http.StatusForbidden {
		t.Fatalf("change with a wrong password = %d, want 403", w.Code)
	}
	if w := postJSON(engine, "/api/v1/auth/recover", map[string]string{"username": "bob", "recoveryKey": authKeyOf(3), "newAuthKey": newKey}); w.Code != http.StatusBadRequest {
		t.Fatalf("recover with a wrong key = %d, want 400", w.Code)
	}

	if w := putAs(t, database, bob, "/api/v1/auth/password", map[string]any{"password": oldKey, "newAuthKey": newKey}); w.Code != http.StatusNoContent {
		t.Fatalf("change password = %d: %s", w.Code, w.Body)
	}
	if w := putRecoveryKey(t, database, bob, map[string]any{"password": newKey, "recoveryKey": recoveryKey, "recoveryPhraseWords": authutil.RecoveryPhraseWords}); w.Code != http.StatusNoContent {
		t.Fatalf("set recovery key = %d: %s", w.Code, w.Body)
	}
	if w := postJSON(engine, "/api/v1/auth/recover", map[string]string{"username": "bob", "recoveryKey": recoveryKey, "newAuthKey": dbtest.AuthKey("brand-new-password")}); w.Code != http.StatusOK {
		t.Fatalf("recover = %d: %s", w.Code, w.Body)
	}

	events, err := audit.ListForAccount(ctx, queries, bob.ID, audit.ListParams{})
	if err != nil {
		t.Fatal(err)
	}
	want := []string{audit.ActionRecoveryCompleted, audit.ActionRecoveryKeyRotated, audit.ActionPasswordChanged}
	if len(events) != len(want) {
		t.Fatalf("bob's audit events = %+v, want %v", events, want)
	}
	self := audit.Account{ID: bob.ID, Username: "bob"}
	for i, event := range events {
		if event.Action != want[i] || event.Actor != self || event.Target != self {
			t.Errorf("event %d = %s by %+v on %+v, want %s by and on bob", i, event.Action, event.Actor, event.Target, want[i])
		}
	}
	if all, err := audit.List(ctx, queries, audit.ListParams{}); err != nil || len(all) != len(want) {
		t.Errorf("the whole log holds %d events, %v; want bob's %d and none for the refusals", len(all), err, len(want))
	}
}
