package auth_test

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"image"
	"image/png"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/cmd/quark/authkey"
	"github.com/autobutler-org/quark/internal/auth"
	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/avatarutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
	"github.com/gin-gonic/gin"
)

// newPublicAuthEngine mounts the auth router the way requireAuth leaves its
// exempt routes: dependencies on the context and no caller. The salt secret
// lives in a temporary settings file.
func newPublicAuthEngine(t *testing.T, database *db.DatabaseSqlc) *gin.Engine {
	t.Helper()
	return testkit.NewTestEngine(
		testkit.WithRouter(auth.NewRouter(auth.Deps{
			Database: database,
			Settings: settingsutil.NewStore(database.Queries),
		})),
	)
}

func postJSON(engine *gin.Engine, path string, body any) *httptest.ResponseRecorder {
	return testkit.DoJSON(engine, http.MethodPost, path, body)
}

func getPath(engine *gin.Engine, path string) *httptest.ResponseRecorder {
	return testkit.DoGet(engine, path)
}

func decodeBody(t *testing.T, w *httptest.ResponseRecorder) map[string]any {
	t.Helper()
	return testkit.DecodeJSON[map[string]any](t, w)
}

func setUserStatus(t *testing.T, queries db.Querier, username, from, to string) {
	t.Helper()
	if _, err := queries.SetUserStatus(context.Background(), db.SetUserStatusParams{Username: username, FromStatus: from, ToStatus: to}); err != nil {
		t.Fatal(err)
	}
}

// TestLoginUser_StatusRefusals drives POST /auth/login for each account status.
// The right password on a pending or disabled account is 403 with a status the
// app reads; a wrong password is the same 401 whatever the status. The
// founding admin signs in exactly as before.
func TestLoginUser_StatusRefusals(t *testing.T) {
	database := dbtest.NewDB(t)
	testkit.CreateAdmin(t, database, "admin", "admin-password", nil)
	createRecoverableUser(t, database.Queries, "waiting", "apple-bread-cloud-delta-eagle-flame")
	setUserStatus(t, database.Queries, "waiting", authutil.StatusActive, authutil.StatusPending)
	createRecoverableUser(t, database.Queries, "off", "apple-bread-cloud-delta-eagle-flame")
	setUserStatus(t, database.Queries, "off", authutil.StatusActive, authutil.StatusDisabled)
	engine := newPublicAuthEngine(t, database)

	founder := postJSON(engine, "/api/v1/auth/login", map[string]string{"username": "admin", "authKey": dbtest.AuthKey("admin-password")})
	if founder.Code != http.StatusOK || decodeBody(t, founder)["token"] == "" {
		t.Errorf("founder login = %d: %s", founder.Code, founder.Body.String())
	}

	for _, tc := range []struct{ user, status, text string }{
		{"waiting", authutil.StatusPending, authutil.ErrAccountPending.Error()},
		{"off", authutil.StatusDisabled, authutil.ErrAccountDisabled.Error()},
	} {
		right := postJSON(engine, "/api/v1/auth/login", map[string]string{"username": tc.user, "authKey": dbtest.AuthKey("original-password")})
		if right.Code != http.StatusForbidden {
			t.Errorf("%s right password = %d, want 403: %s", tc.user, right.Code, right.Body.String())
			continue
		}
		body := decodeBody(t, right)
		if body["status"] != tc.status || body["error"] != tc.text {
			t.Errorf("%s body = %v, want status %q error %q", tc.user, body, tc.status, tc.text)
		}
		if _, ok := body["token"]; ok {
			t.Errorf("%s refused login carried a token", tc.user)
		}

		wrong := postJSON(engine, "/api/v1/auth/login", map[string]string{"username": tc.user, "authKey": dbtest.AuthKey("not-it")})
		stranger := postJSON(engine, "/api/v1/auth/login", map[string]string{"username": "nobody", "authKey": dbtest.AuthKey("not-it")})
		if wrong.Code != http.StatusUnauthorized || wrong.Body.String() != stranger.Body.String() {
			t.Errorf("%s wrong password = %d %s, want the stranger's 401 %s", tc.user, wrong.Code, wrong.Body.String(), stranger.Body.String())
		}
	}
}

// TestRecoverAccount_StatusRefusal checks the right phrase for a pending
// account is 403 with its status, the same shape login uses.
func TestRecoverAccount_StatusRefusal(t *testing.T) {
	database := dbtest.NewDB(t)
	testkit.CreateAdmin(t, database, "admin", "admin-password", nil)
	const phrase = "apple-bread-cloud-delta-eagle-flame"
	createRecoverableUser(t, database.Queries, "waiting", phrase)
	setUserStatus(t, database.Queries, "waiting", authutil.StatusActive, authutil.StatusPending)
	engine := newPublicAuthEngine(t, database)

	w := postJSON(engine, "/api/v1/auth/recover", map[string]string{"username": "waiting", "recoveryKey": dbtest.AuthKey(phrase), "newAuthKey": dbtest.AuthKey("brand-new-password")})
	if w.Code != http.StatusForbidden {
		t.Fatalf("recover pending = %d, want 403: %s", w.Code, w.Body.String())
	}
	if body := decodeBody(t, w); body["status"] != authutil.StatusPending {
		t.Errorf("recover pending body = %v, want status pending", body)
	}
}

// TestAuthRoutes_LookupErrorIs503 is #2858 on the two routes requireAuth lets
// through unchecked: a sign-in whose account could not be looked up is a 503,
// not the 401 of a wrong password, and a status call whose session could not
// be looked up is a 503, not an anonymous 200. Both answer as before once the
// database does.
func TestAuthRoutes_LookupErrorIs503(t *testing.T) {
	database := dbtest.NewDB(t)
	setup, err := authutil.Setup(context.Background(), authutil.SetupParams{Database: database, Files: vfstest.NewMemVFS("files"), Username: "admin", AuthKey: dbtest.AuthKey("admin-password"), SaltSecret: dbtest.SaltSecret})
	if err != nil {
		t.Fatal(err)
	}
	engine := newPublicAuthEngine(t, database)
	login := func() *httptest.ResponseRecorder {
		return postJSON(engine, "/api/v1/auth/login", map[string]string{"username": "admin", "authKey": dbtest.AuthKey("admin-password")})
	}
	status := func() *httptest.ResponseRecorder {
		req := httptest.NewRequest(http.MethodGet, "/api/v1/auth/status", nil)
		req.Header.Set("Authorization", "Bearer "+setup.SessionToken)
		w := httptest.NewRecorder()
		engine.ServeHTTP(w, req)
		return w
	}
	expectUnavailable := func(name string, w *httptest.ResponseRecorder) {
		t.Helper()
		if w.Code != http.StatusServiceUnavailable || decodeBody(t, w)["error"] != authutil.ErrUnavailable.Error() {
			t.Errorf("%s = %d %s, want 503 service unavailable", name, w.Code, w.Body)
		}
	}

	restore := dbtest.HideTable(t, database.Db, "users")
	expectUnavailable("login, failed lookup", login())
	restore()
	if w := login(); w.Code != http.StatusOK {
		t.Errorf("login once the database answers = %d, want 200: %s", w.Code, w.Body)
	}

	restore = dbtest.HideTable(t, database.Db, "sessions")
	expectUnavailable("status, failed lookup", status())
	restore()
	if w := status(); w.Code != http.StatusOK || decodeBody(t, w)["username"] != "admin" {
		t.Errorf("status once the database answers = %d %s, want 200 for admin", w.Code, w.Body)
	}
}

// TestLoginUser_LockoutIs429WithRetryAfter drives POST /auth/login past the
// guard's threshold: wrong passwords stay 401, then even the right password
// is 429 with Retry-After in whole seconds, the same for a username that does
// not exist, until the lockout runs out (#1861).
func TestLoginUser_LockoutIs429WithRetryAfter(t *testing.T) {
	database := dbtest.NewDB(t)
	if _, err := authutil.Setup(context.Background(), authutil.SetupParams{Database: database, Files: vfstest.NewMemVFS("files"), Username: "admin", AuthKey: dbtest.AuthKey("admin-password"), SaltSecret: dbtest.SaltSecret}); err != nil {
		t.Fatal(err)
	}
	now := time.Unix(1_000_000, 0)
	guard := ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{
		Now:           func() time.Time { return now },
		PairThreshold: 3,
		BaseLockout:   90 * time.Second,
	})
	engine := testkit.NewTestEngine(
		testkit.WithRouter(auth.NewRouter(auth.Deps{
			Database:   database,
			LoginGuard: guard,
			Settings:   settingsutil.NewStore(database.Queries),
		})),
	)
	login := func(username, password string) (int, string, map[string]any) {
		w := postJSON(engine, "/api/v1/auth/login", map[string]string{"username": username, "authKey": dbtest.AuthKey(password)})
		return w.Code, w.Header().Get("Retry-After"), decodeBody(t, w)
	}

	for _, username := range []string{"admin", "ghost"} {
		for range 3 {
			if code, _, _ := login(username, "wrong"); code != http.StatusUnauthorized {
				t.Fatalf("%s wrong password = %d, want 401", username, code)
			}
		}
	}
	code, retry, adminBody := login("admin", "admin-password")
	if code != http.StatusTooManyRequests || retry != "90" {
		t.Fatalf("right password during lockout = %d Retry-After %q, want 429 \"90\"", code, retry)
	}
	if _, ok := adminBody["token"]; ok {
		t.Fatal("locked-out login carried a token")
	}
	code, retry, ghostBody := login("ghost", "anything")
	if code != http.StatusTooManyRequests || retry != "90" || ghostBody["error"] != adminBody["error"] {
		t.Fatalf("unknown username = %d %q %v, want the admin's 429 %v", code, retry, ghostBody, adminBody)
	}

	now = now.Add(89*time.Second + time.Millisecond)
	if _, retry, _ := login("admin", "admin-password"); retry != "1" {
		t.Fatalf("Retry-After with under a second left = %q, want \"1\"", retry)
	}
	now = now.Add(time.Second)
	if code, _, body := login("admin", "admin-password"); code != http.StatusOK || body["token"] == "" {
		t.Fatalf("login after the lockout = %d %v", code, body)
	}
}

// authKeyOf returns a well-formed auth key: the base64 of 32 bytes of fill.
func authKeyOf(fill byte) string {
	return base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{fill}, 32))
}

// newAuthKeyEngine is a Quark whose founding admin "admin" signs in with the
// auth key of "admin-password", beside "old", an account from before auth
// keys with the hashes of the password "old-password" and the phrase
// "old-phrase", and whose salt secret lives in a temporary settings file.
func newAuthKeyEngine(t *testing.T) (*gin.Engine, *db.DatabaseSqlc) {
	t.Helper()
	database := dbtest.NewDB(t)
	testkit.CreateAdmin(t, database, "admin", "admin-password", nil)
	if _, err := database.Queries.CreateUser(context.Background(), db.CreateUserParams{Username: "old", PasswordHash: dbtest.BcryptHash(t, "old-password"), RecoveryPhraseHash: dbtest.BcryptHash(t, "old-phrase")}); err != nil {
		t.Fatal(err)
	}
	return newPublicAuthEngine(t, database), database
}

// saltFor reads GET /auth/salt for username, which must answer 200.
func saltFor(t *testing.T, engine *gin.Engine, username string) (salt string, legacy, legacyRecovery bool) {
	t.Helper()
	w := getPath(engine, "/api/v1/auth/salt?username="+username)
	if w.Code != http.StatusOK {
		t.Fatalf("salt for %q = %d: %s", username, w.Code, w.Body.String())
	}
	body := decodeBody(t, w)
	salt, _ = body["salt"].(string)
	legacy, isBool := body["legacy"].(bool)
	legacyRecovery, isBoolToo := body["legacyRecovery"].(bool)
	if raw, err := base64.StdEncoding.DecodeString(salt); err != nil || len(raw) != 16 || !isBool || !isBoolToo {
		t.Fatalf("salt for %q = %s, want a base64 16-byte salt and two bools", username, w.Body.String())
	}
	return salt, legacy, legacyRecovery
}

// TestGetAuthSalt drives GET /auth/salt for an unknown account, one from
// before auth keys, and one that has moved to them. An unknown username and a
// keyed account without a legacy phrase hash both read false for both flags so
// the salt endpoint cannot fingerprint modern accounts (#2430, #2784).
func TestGetAuthSalt(t *testing.T) {
	engine, _ := newAuthKeyEngine(t)

	for _, path := range []string{"/api/v1/auth/salt", "/api/v1/auth/salt?username="} {
		if w := getPath(engine, path); w.Code != http.StatusBadRequest {
			t.Errorf("GET %s = %d, want 400", path, w.Code)
		}
	}

	for _, tc := range []struct {
		username               string
		legacy, legacyRecovery bool
	}{
		{"nobody", false, false},
		{"old", true, true},
		{"admin", false, false},
	} {
		salt, legacy, legacyRecovery := saltFor(t, engine, tc.username)
		if legacy != tc.legacy || legacyRecovery != tc.legacyRecovery {
			t.Errorf("%s: legacy %v legacyRecovery %v, want %v %v", tc.username, legacy, legacyRecovery, tc.legacy, tc.legacyRecovery)
		}
		if again, _, _ := saltFor(t, engine, tc.username); again != salt {
			t.Errorf("%s: salt changed between calls: %q then %q", tc.username, salt, again)
		}
	}
}

// TestLoginUser_AuthKey drives POST /auth/login with {username, authKey}: the
// right key signs in, a wrong one or an account with no key is a 401, and a
// missing or malformed key is a 400.
func TestLoginUser_AuthKey(t *testing.T) {
	engine, _ := newAuthKeyEngine(t)
	key := dbtest.AuthKey("admin-password")
	post := func(body map[string]string) int {
		return postJSON(engine, "/api/v1/auth/login", body).Code
	}

	withKey := postJSON(engine, "/api/v1/auth/login", map[string]string{"username": "admin", "authKey": key})
	if token, _ := decodeBody(t, withKey)["token"].(string); withKey.Code != http.StatusOK || token == "" {
		t.Errorf("auth key login = %d: %s", withKey.Code, withKey.Body.String())
	}
	for name, body := range map[string]map[string]string{
		"malformed key": {"username": "admin", "authKey": "not-base64"},
		"short key":     {"username": "admin", "authKey": base64.StdEncoding.EncodeToString([]byte("short"))},
		"no credential": {"username": "admin"},
		"no username":   {"authKey": key},
	} {
		if code := post(body); code != http.StatusBadRequest {
			t.Errorf("%s = %d, want 400", name, code)
		}
	}
	wrong := postJSON(engine, "/api/v1/auth/login", map[string]string{"username": "admin", "authKey": authKeyOf(2)})
	old := postJSON(engine, "/api/v1/auth/login", map[string]string{"username": "old", "authKey": key})
	if wrong.Code != http.StatusUnauthorized || old.Code != http.StatusUnauthorized || old.Body.String() != wrong.Body.String() {
		t.Errorf("wrong key = %d %s and an account with no key = %d %s, want the same 401", wrong.Code, wrong.Body.String(), old.Code, old.Body.String())
	}
}

// TestRequestAndRecover_AuthKey checks the account-making and recovery bodies
// take keys and refuse malformed ones.
func TestRequestAndRecover_AuthKey(t *testing.T) {
	engine, database := newAuthKeyEngine(t)
	key, newKey, recoveryKey := authKeyOf(1), authKeyOf(2), authKeyOf(9)

	for name, body := range map[string]map[string]string{
		"neither":            {"username": "asker"},
		"malformed":          {"username": "asker", "authKey": "not-base64"},
		"malformed recovery": {"username": "asker", "authKey": key, "recoveryKey": "not-base64"},
	} {
		if w := postJSON(engine, "/api/v1/auth/request-account", body); w.Code != http.StatusBadRequest {
			t.Errorf("request-account %s = %d, want 400: %s", name, w.Code, w.Body.String())
		}
	}
	offered, _, _ := saltFor(t, engine, "asker")
	requested := postJSON(engine, "/api/v1/auth/request-account", map[string]string{"username": "asker", "authKey": key, "recoveryKey": recoveryKey})
	if requested.Code != http.StatusCreated || requested.Body.String() != "{}" {
		t.Fatalf("request-account = %d %s, want 201 and an empty object", requested.Code, requested.Body.String())
	}
	setUserStatus(t, database.Queries, "asker", authutil.StatusPending, authutil.StatusActive)
	if salt, legacy, legacyRecovery := saltFor(t, engine, "asker"); legacy || legacyRecovery || salt != offered {
		t.Errorf("salt after request = %q legacy %v legacyRecovery %v, want %q and false, false", salt, legacy, legacyRecovery, offered)
	}
	if w := postJSON(engine, "/api/v1/auth/login", map[string]string{"username": "asker", "authKey": key}); w.Code != http.StatusOK {
		t.Fatalf("login with the requested key = %d: %s", w.Code, w.Body.String())
	}

	for name, body := range map[string]map[string]string{
		"no new key":        {"username": "asker", "recoveryKey": recoveryKey},
		"malformed new key": {"username": "asker", "recoveryKey": recoveryKey, "newAuthKey": "not-base64"},
		"no recovery key":   {"username": "asker", "newAuthKey": newKey},
		"wrong recovery":    {"username": "asker", "recoveryKey": authKeyOf(8), "newAuthKey": newKey},
	} {
		if w := postJSON(engine, "/api/v1/auth/recover", body); w.Code != http.StatusBadRequest {
			t.Errorf("recover %s = %d, want 400: %s", name, w.Code, w.Body.String())
		}
	}
	if w := postJSON(engine, "/api/v1/auth/recover", map[string]string{"username": "asker", "recoveryKey": recoveryKey, "newAuthKey": newKey}); w.Code != http.StatusOK {
		t.Fatalf("recover = %d: %s", w.Code, w.Body.String())
	}
	if w := postJSON(engine, "/api/v1/auth/login", map[string]string{"username": "asker", "authKey": key}); w.Code != http.StatusUnauthorized {
		t.Errorf("old key after recovery = %d, want 401", w.Code)
	}
	if w := postJSON(engine, "/api/v1/auth/login", map[string]string{"username": "asker", "authKey": newKey}); w.Code != http.StatusOK {
		t.Errorf("new key after recovery = %d, want 200", w.Code)
	}
}

// TestGetAuthStatus_ReportsCaller checks that GET /auth/status tells an
// authenticated caller who they are and whether they are an admin, and tells
// an anonymous caller nothing beyond whether setup is done. A caller with a
// profile picture also gets its version. shortRecoveryPhrase is false for the
// admin, who has no recovery key, and true for bob, whose key was stored with
// no word count (#3183).
func TestGetAuthStatus_ReportsCaller(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	database := dbtest.NewDB(t)
	ctx := context.Background()
	founderRow, founder := testkit.CreateAdmin(t, database, "admin", "admin-password", nil)
	createRecoverableUser(t, database.Queries, "bob", "apple-bread-cloud-delta-eagle-flame")
	bob, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{Username: "bob", AuthKey: dbtest.AuthKey("original-password")})
	if err != nil {
		t.Fatalf("login bob: %v", err)
	}

	bobRow, err := database.Queries.GetUserByUsername(ctx, "bob")
	if err != nil {
		t.Fatal(err)
	}
	var picture bytes.Buffer
	if err := png.Encode(&picture, image.NewRGBA(image.Rect(0, 0, 8, 8))); err != nil {
		t.Fatal(err)
	}
	saved, err := avatarutil.Save(avatarutil.SaveParams{DataDir: storageutil.GetDataDir(), UserID: bobRow.ID, Source: &picture})
	if err != nil {
		t.Fatal(err)
	}
	founderID, bobID := float64(founderRow.ID), float64(bobRow.ID)
	bobAvatar := float64(saved.UpdatedAt.UnixMilli())

	engine := testkit.NewTestEngine(
		testkit.WithRouter(auth.NewRouter(auth.Deps{
			Database: database,
			Settings: settingsutil.NewStore(database.Queries),
		})),
	)

	status := func(t *testing.T, prepare func(*http.Request)) map[string]any {
		t.Helper()
		req := httptest.NewRequest(http.MethodGet, "/api/v1/auth/status", nil)
		prepare(req)
		w := httptest.NewRecorder()
		engine.ServeHTTP(w, req)
		if w.Code != http.StatusOK {
			t.Fatalf("GET /auth/status = %d: %s", w.Code, w.Body.String())
		}
		var body map[string]any
		if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
			t.Fatalf("decode body: %v", err)
		}
		return body
	}
	bearer := func(token string) func(*http.Request) {
		return func(r *http.Request) { r.Header.Set("Authorization", "Bearer "+token) }
	}

	allApps := make([]any, 0, len(authutil.AllApps()))
	for _, app := range authutil.AllApps() {
		allApps = append(allApps, app)
	}
	cases := []struct {
		name    string
		prepare func(*http.Request)
		want    map[string]any
	}{
		{"anonymous", func(*http.Request) {}, map[string]any{"setup": true, "accessRequestsEnabled": true}},
		{"invalid token", bearer("not-a-session"), map[string]any{"setup": true, "accessRequestsEnabled": true}},
		{"admin", bearer(founder.SessionToken), map[string]any{"setup": true, "accessRequestsEnabled": true, "username": "admin", "userId": founderID, "isAdmin": true, "shortRecoveryPhrase": false, "apps": allApps, "grantableApps": allApps, "appsCustomized": false, "landingApp": nil, "pinnedApps": []any{}}},
		{"non-admin", bearer(bob.SessionToken), map[string]any{"setup": true, "accessRequestsEnabled": true, "username": "bob", "userId": bobID, "isAdmin": false, "shortRecoveryPhrase": true, "avatarUpdatedAt": bobAvatar, "apps": []any{}, "grantableApps": allApps, "appsCustomized": false, "landingApp": nil, "pinnedApps": []any{}}},
		{"session cookie", func(r *http.Request) {
			r.AddCookie(&http.Cookie{Name: "session", Value: bob.SessionToken})
		}, map[string]any{"setup": true, "accessRequestsEnabled": true, "username": "bob", "userId": bobID, "isAdmin": false, "shortRecoveryPhrase": true, "avatarUpdatedAt": bobAvatar, "apps": []any{}, "grantableApps": allApps, "appsCustomized": false, "landingApp": nil, "pinnedApps": []any{}}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := status(t, tc.prepare)
			if len(got) != len(tc.want) {
				t.Fatalf("body = %v, want %v", got, tc.want)
			}
			for k, v := range tc.want {
				if !reflect.DeepEqual(got[k], v) {
					t.Errorf("body[%q] = %v, want %v (body %v)", k, got[k], v, got)
				}
			}
		})
	}

	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{
		Database: database,
		Username: "bob",
		Apps:     []string{"vault", "chat"},
	}); err != nil {
		t.Fatalf("SetUserApps: %v", err)
	}
	gotBob := status(t, bearer(bob.SessionToken))
	if want := []any{"chat", "vault"}; !reflect.DeepEqual(gotBob["apps"], want) {
		t.Errorf("updated bob apps = %v, want %v", gotBob["apps"], want)
	}
	if _, ok := gotBob["landingApp"]; !ok || gotBob["landingApp"] != nil {
		t.Errorf("initial bob landingApp = %v (present=%v), want explicit nil", gotBob["landingApp"], ok)
	}

	chat := authutil.AppChat
	if _, err := authutil.SetUserLandingApp(ctx, authutil.SetUserLandingAppParams{
		Database:   database,
		UserID:     bobRow.ID,
		LandingApp: &chat,
	}); err != nil {
		t.Fatalf("SetUserLandingApp: %v", err)
	}
	gotBob = status(t, bearer(bob.SessionToken))
	if gotBob["landingApp"] != authutil.AppChat {
		t.Errorf("set bob landingApp = %v, want %q", gotBob["landingApp"], authutil.AppChat)
	}

	// Revoking chat leaves the stored landingApp intact on /auth/status (#4120).
	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{
		Database: database,
		Username: "bob",
		Apps:     []string{"vault"},
	}); err != nil {
		t.Fatalf("revoke chat: %v", err)
	}
	gotBob = status(t, bearer(bob.SessionToken))
	if gotBob["landingApp"] != authutil.AppChat {
		t.Errorf("revoked bob landingApp = %v, want %q preserved", gotBob["landingApp"], authutil.AppChat)
	}

	// Clearing landingApp restores explicit null.
	if _, err := authutil.SetUserLandingApp(ctx, authutil.SetUserLandingAppParams{
		Database:   database,
		UserID:     bobRow.ID,
		LandingApp: nil,
	}); err != nil {
		t.Fatalf("clear landingApp: %v", err)
	}
	gotBob = status(t, bearer(bob.SessionToken))
	if _, ok := gotBob["landingApp"]; !ok || gotBob["landingApp"] != nil {
		t.Errorf("cleared bob landingApp = %v (present=%v), want nil", gotBob["landingApp"], ok)
	}

	// Pinned apps appear in pin order on /auth/status, filter out revoked grants
	// while keeping the stored order on re-grant, and survive sign-out/sign-in.
	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{
		Database: database,
		Username: "bob",
		Apps:     []string{"files", "chat", "vault"},
	}); err != nil {
		t.Fatalf("grant bob apps: %v", err)
	}
	if _, err := authutil.SetUserAppPrefs(ctx, authutil.SetUserAppPrefsParams{
		Database:      database,
		UserID:        bobRow.ID,
		SetPinnedApps: true,
		PinnedApps:    []string{authutil.AppVault, authutil.AppChat},
	}); err != nil {
		t.Fatalf("SetUserAppPrefs: %v", err)
	}
	gotBob = status(t, bearer(bob.SessionToken))
	if want := []any{"vault", "chat"}; !reflect.DeepEqual(gotBob["pinnedApps"], want) {
		t.Errorf("bob pinnedApps = %v, want %v", gotBob["pinnedApps"], want)
	}

	// Revoke chat: /auth/status hides chat, keeps vault.
	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{
		Database: database,
		Username: "bob",
		Apps:     []string{"files", "vault"},
	}); err != nil {
		t.Fatalf("revoke chat: %v", err)
	}
	gotBob = status(t, bearer(bob.SessionToken))
	if want := []any{"vault"}; !reflect.DeepEqual(gotBob["pinnedApps"], want) {
		t.Errorf("bob pinnedApps with chat revoked = %v, want %v", gotBob["pinnedApps"], want)
	}

	// Re-grant chat, log out, and sign in on a fresh session (second device):
	// both pins survive in original order.
	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{
		Database: database,
		Username: "bob",
		Apps:     []string{"files", "chat", "vault"},
	}); err != nil {
		t.Fatalf("re-grant chat: %v", err)
	}
	if err := authutil.Logout(ctx, database.Queries, bob.SessionToken); err != nil {
		t.Fatalf("logout bob: %v", err)
	}
	bobSecondDevice, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{
		Username: "bob",
		AuthKey:  dbtest.AuthKey("original-password"),
	})
	if err != nil {
		t.Fatalf("login bob second device: %v", err)
	}
	gotBob = status(t, bearer(bobSecondDevice.SessionToken))
	if want := []any{"vault", "chat"}; !reflect.DeepEqual(gotBob["pinnedApps"], want) {
		t.Errorf("second device pinnedApps = %v, want %v", gotBob["pinnedApps"], want)
	}
}

// TestLoginUser_Upgrade moves "old" to an auth key through POST /auth/login
// (#2430). {password, authKey} signs in once and clears the password hash;
// after that the password beside a wrong key is a 401 and the password alone
// a 426, while the key signs in.
func TestLoginUser_Upgrade(t *testing.T) {
	engine, database := newAuthKeyEngine(t)
	salt, _, _ := saltFor(t, engine, "old")
	key := dbtest.AuthKey("old-password")
	login := func(body map[string]string) int {
		return postJSON(engine, "/api/v1/auth/login", body).Code
	}

	if code := login(map[string]string{"username": "old", "password": "wrong-password", "authKey": key}); code != http.StatusUnauthorized {
		t.Errorf("wrong password beside a key = %d, want 401", code)
	}
	w := postJSON(engine, "/api/v1/auth/login", map[string]string{"username": "old", "password": "old-password", "authKey": key})
	if token, _ := decodeBody(t, w)["token"].(string); w.Code != http.StatusOK || token == "" {
		t.Fatalf("upgrade = %d %s, want 200 and a token", w.Code, w.Body)
	}
	user := userByName(t, database.Queries, "old")
	if user.PasswordHash != "" || user.AuthSalt != salt || !authutil.CheckPassword(key, user.AuthKeyHash) {
		t.Errorf("after the upgrade password hash %q salt %q, want cleared and %q, and the key stored", user.PasswordHash, user.AuthSalt, salt)
	}
	if _, legacy, _ := saltFor(t, engine, "old"); legacy {
		t.Error("the upgraded account still reads as legacy")
	}
	if code := login(map[string]string{"username": "old", "password": "old-password", "authKey": authKeyOf(7)}); code != http.StatusUnauthorized {
		t.Errorf("the password beside a wrong key after the upgrade = %d, want 401", code)
	}
	if code := login(map[string]string{"username": "old", "password": "old-password"}); code != http.StatusUpgradeRequired {
		t.Errorf("the password alone after the upgrade = %d, want 426", code)
	}
	if code := login(map[string]string{"username": "old", "authKey": key}); code != http.StatusOK {
		t.Errorf("the key after the upgrade = %d, want 200", code)
	}
}

// TestLoginUser_UpgradeWriteFails answers 500 when the upgrade's write does
// not land, and the account stays on its password.
func TestLoginUser_UpgradeWriteFails(t *testing.T) {
	engine, database := newAuthKeyEngine(t)
	dbtest.RefuseWrite(t, database.Db, "refuse_upgrade", "UPDATE OF auth_key_hash", "users", "", "disk full")
	w := postJSON(engine, "/api/v1/auth/login", map[string]string{"username": "old", "password": "old-password", "authKey": dbtest.AuthKey("old-password")})
	if _, hasToken := decodeBody(t, w)["token"]; w.Code != http.StatusInternalServerError || hasToken {
		t.Errorf("failed upgrade = %d %s, want 500 and no token", w.Code, w.Body)
	}
	if user := userByName(t, database.Queries, "old"); user.AuthKeyHash != "" || user.PasswordHash == "" {
		t.Error("a failed upgrade changed the account")
	}
}

// TestRecover_LegacyPhrase drives the one phrase recovery of "old" (#2430):
// recover/keys takes its raw phrase while it has no recovery key, recover
// takes it beside both new keys and clears both raw-secret hashes, and after
// that neither endpoint takes the phrase.
func TestRecover_LegacyPhrase(t *testing.T) {
	engine, database := newAuthKeyEngine(t)
	newKey, newRecoveryKey := authKeyOf(5), authKeyOf(6)
	phraseKeys := func(phrase string) int {
		return postJSON(engine, "/api/v1/auth/recover/keys", map[string]string{"username": "old", "recoveryPhrase": phrase}).Code
	}

	// old has no chat keys, so the right phrase is a 404 and a wrong one a 400.
	if code := phraseKeys("old-phrase"); code != http.StatusNotFound {
		t.Errorf("recover/keys with the legacy phrase = %d, want 404 for no chat keys", code)
	}
	if code := phraseKeys("other-phrase"); code != http.StatusBadRequest {
		t.Errorf("recover/keys with a wrong phrase = %d, want 400", code)
	}

	w := postJSON(engine, "/api/v1/auth/recover", map[string]string{
		"username": "old", "recoveryPhrase": "old-phrase", "newAuthKey": newKey, "newRecoveryKey": newRecoveryKey,
	})
	if token, _ := decodeBody(t, w)["token"].(string); w.Code != http.StatusOK || token == "" {
		t.Fatalf("legacy recovery = %d %s, want 200 and a token", w.Code, w.Body)
	}
	user := userByName(t, database.Queries, "old")
	if user.PasswordHash != "" || user.RecoveryPhraseHash != "" {
		t.Errorf("kept password hash %q phrase hash %q, want both cleared", user.PasswordHash, user.RecoveryPhraseHash)
	}
	if code := phraseKeys("old-phrase"); code != http.StatusBadRequest {
		t.Errorf("recover/keys with the phrase after the recovery = %d, want 400", code)
	}
	again := postJSON(engine, "/api/v1/auth/recover", map[string]string{
		"username": "old", "recoveryPhrase": "old-phrase", "newAuthKey": authKeyOf(7), "newRecoveryKey": authKeyOf(8),
	})
	if again.Code != http.StatusBadRequest {
		t.Errorf("the phrase again = %d %s, want 400", again.Code, again.Body)
	}
	if code := postJSON(engine, "/api/v1/auth/recover/keys", map[string]string{"username": "old", "recoveryKey": newRecoveryKey}).Code; code != http.StatusNotFound {
		t.Errorf("recover/keys with the new recovery key = %d, want 404 for no chat keys", code)
	}
	if code := postJSON(engine, "/api/v1/auth/login", map[string]string{"username": "old", "authKey": newKey}).Code; code != http.StatusOK {
		t.Errorf("the new auth key = %d, want 200", code)
	}
}

// TestRawSecrets_UpdateTheApp sends every body an app from before auth keys
// sends to every public endpoint that read a raw password or phrase, along
// with the half-keyed shapes an app between the two layers sent. Each is the
// same 426 and the same update-the-app sentence, which released apps show as
// it is, and none of them touches an account (#2430). Setup is already done,
// so a 426 that came after the lookup would have been "setup already
// complete" instead. The legacy account "old" is refused too, so a 426 does
// not hang on whether the account could still take the shape's secret.
func TestRawSecrets_UpdateTheApp(t *testing.T) {
	engine, database := newAuthKeyEngine(t)
	createRecoverableUser(t, database.Queries, "bob", "bob-phrase")
	before, oldBefore := userByName(t, database.Queries, "bob"), userByName(t, database.Queries, "old")
	key, recoveryKey := dbtest.AuthKey("original-password"), dbtest.AuthKey("bob-phrase")

	for _, tc := range []struct {
		path string
		body map[string]string
	}{
		{"/api/v1/auth/login", map[string]string{"username": "bob", "password": "original-password"}},
		{"/api/v1/auth/login", map[string]string{"username": "old", "password": "old-password"}},
		{"/api/v1/auth/login", map[string]string{"username": "nobody", "password": "anything"}},
		{"/api/v1/auth/setup", map[string]string{"username": "owner", "password": "long-enough"}},
		{"/api/v1/auth/setup", map[string]string{"username": "owner", "password": "long-enough", "authKey": key}},
		{"/api/v1/auth/request-account", map[string]string{"username": "asker", "password": "long-enough"}},
		{"/api/v1/auth/request-account", map[string]string{"username": "asker", "password": "long-enough", "authKey": key, "recoveryKey": recoveryKey}},
		{"/api/v1/auth/recover", map[string]string{"username": "bob", "recoveryPhrase": "bob-phrase", "newPassword": "brand-new-password"}},
		{"/api/v1/auth/recover", map[string]string{"username": "bob", "recoveryPhrase": "bob-phrase", "newAuthKey": key}},
		{"/api/v1/auth/recover", map[string]string{"username": "bob", "recoveryKey": recoveryKey, "newPassword": "brand-new-password"}},
		{"/api/v1/auth/recover", map[string]string{"username": "bob", "recoveryPhrase": "bob-phrase", "recoveryKey": recoveryKey, "newAuthKey": key}},
		{"/api/v1/auth/recover", map[string]string{"username": "old", "recoveryPhrase": "old-phrase", "newPassword": "brand-new-password"}},
		{"/api/v1/auth/recover", map[string]string{"username": "old", "recoveryPhrase": "old-phrase", "newAuthKey": key}},
		{"/api/v1/auth/recover", map[string]string{"username": "old", "recoveryPhrase": "old-phrase", "newRecoveryKey": recoveryKey}},
	} {
		w := postJSON(engine, tc.path, tc.body)
		if w.Code != http.StatusUpgradeRequired || decodeBody(t, w)["error"] != authutil.ErrAppTooOld.Error() {
			t.Errorf("%s %v = %d %s, want 426 with the update-the-app copy", tc.path, tc.body, w.Code, w.Body)
		}
	}

	if after := userByName(t, database.Queries, "bob"); after != before {
		t.Errorf("a refused body changed bob: %+v, was %+v", after, before)
	}
	if after := userByName(t, database.Queries, "old"); after != oldBefore {
		t.Errorf("a refused body changed old: %+v, was %+v", after, oldBefore)
	}
	for _, name := range []string{"owner", "asker"} {
		if _, err := database.Queries.GetUserByUsername(t.Context(), name); err == nil {
			t.Errorf("a refused body made %s", name)
		}
	}
	// The key flows next to them are untouched.
	if w := postJSON(engine, "/api/v1/auth/login", map[string]string{"username": "bob", "authKey": key}); w.Code != http.StatusOK {
		t.Errorf("auth key login = %d %s, want 200", w.Code, w.Body)
	}
}

// TestAuthKeyCommand_SignsInAScript is #2713's acceptance: the key
// quark auth-key prints for a password, against a Quark behind its real auth
// middleware, is the key that Quark takes at /auth/login and as the password
// of HTTP Basic, and the password itself is still refused.
func TestAuthKeyCommand_SignsInAScript(t *testing.T) {
	database := dbtest.NewDB(t)
	settings := settingsutil.NewStore(database.Queries)
	engine := testkit.NewAuthEngine(t, middleware.Config{Database: database}, auth.NewRouter(auth.Deps{
		Database: database,
		Settings: settings,
	}))
	quark := testkit.NewServer(t, engine)

	authKey := func() string {
		t.Helper()
		cmd := authkey.Cmd()
		var out bytes.Buffer
		cmd.SetOut(&out)
		cmd.SetIn(strings.NewReader("script-password\n"))
		cmd.SetArgs([]string{"--host", quark.URL, "-u", "script"})
		if err := cmd.Execute(); err != nil {
			t.Fatalf("quark auth-key: %v", err)
		}
		return strings.TrimSuffix(out.String(), "\n")
	}

	// The account is made with the key the command derives before it exists,
	// as the app's setup page does with the salt of a name nobody has yet.
	key := authKey()
	if _, err := authutil.Setup(context.Background(), authutil.SetupParams{Database: database, Files: vfstest.NewMemVFS("files"), Username: "script", AuthKey: key, SaltSecret: settings.AuthSaltSecret}); err != nil {
		t.Fatalf("Setup: %v", err)
	}
	if again := authKey(); again != key {
		t.Fatalf("the key changed once the account existed: %q, then %q", key, again)
	}

	if w := postJSON(engine, "/api/v1/auth/login", map[string]string{"username": "script", "authKey": key}); w.Code != http.StatusOK {
		t.Errorf("login with the printed key = %d: %s", w.Code, w.Body)
	}
	for _, tc := range []struct {
		name, password string
		want           int
	}{
		{"the printed key", key, http.StatusOK},
		{"the raw password", "script-password", http.StatusUpgradeRequired},
	} {
		req := httptest.NewRequest(http.MethodGet, "/api/v1/auth/sessions", nil)
		req.SetBasicAuth("script", tc.password)
		w := httptest.NewRecorder()
		engine.ServeHTTP(w, req)
		if w.Code != tc.want {
			t.Errorf("HTTP Basic with %s = %d, want %d: %s", tc.name, w.Code, tc.want, w.Body)
		}
	}
}

// TestChangePassword drives PUT /auth/password for a member: refused without
// a session or the current password's auth key, all-or-nothing with chat
// keys, and afterwards the new password signs in and the old one does not
// (#3022), and every session but the caller's is signed out (#3181).
func TestChangePassword(t *testing.T) {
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
	login := func(key string) int {
		return postJSON(engine, "/api/v1/auth/login", map[string]string{"username": "bob", "authKey": key}).Code
	}
	signIn := func() string {
		token, _ := decodeBody(t, postJSON(engine, "/api/v1/auth/login", map[string]string{"username": "bob", "authKey": oldKey}))["token"].(string)
		return token
	}
	session, other := signIn(), signIn()
	// unchanged fails unless bob still has the password and chat keys he
	// started with.
	unchanged := func(after string) {
		t.Helper()
		if row := userByName(t, queries, "bob"); row.AuthKeyHash != bob.AuthKeyHash {
			t.Errorf("%s changed the auth key", after)
		}
		got, err := chat.GetKeys(chat.GetKeysParams{Ctx: ctx, Queries: queries, UserID: bob.ID})
		if err != nil || !bytes.Equal(got.Keys.WrappedByPassword, chatKeysOf(1).WrappedByPassword) {
			t.Errorf("%s changed the chat keys: %v", after, err)
		}
	}

	if w := putAs(t, database, db.User{}, path, map[string]any{"password": oldKey, "newAuthKey": newKey}); w.Code != http.StatusUnauthorized {
		t.Errorf("without a session = %d, want 401", w.Code)
	}

	// A session alone cannot change the password: a wrong or missing current
	// key gets delete-account's 403, a raw password the update-the-app 426.
	for name, body := range map[string]map[string]any{
		"wrong key":   {"password": authKeyOf(2), "newAuthKey": newKey, "chatKeys": chatKeysOf(3)},
		"missing key": {"newAuthKey": newKey, "chatKeys": chatKeysOf(3)},
	} {
		if w := putAs(t, database, bob, path, body); w.Code != http.StatusForbidden || decodeBody(t, w)["error"] != authutil.ErrIncorrectPassword.Error() {
			t.Errorf("%s = %d %s, want 403 incorrect password", name, w.Code, w.Body)
		}
	}
	raw := putAs(t, database, bob, path, map[string]any{"password": "original-password", "newAuthKey": newKey, "chatKeys": chatKeysOf(3)})
	if raw.Code != http.StatusUpgradeRequired || decodeBody(t, raw)["error"] != authutil.ErrAppTooOld.Error() {
		t.Errorf("raw password = %d %s, want 426 with the update-the-app copy", raw.Code, raw.Body)
	}
	unchanged("a refused re-confirmation")

	for name, body := range map[string]map[string]any{
		"raw new password":    {"password": oldKey, "newAuthKey": "new-password"},
		"no new key":          {"password": oldKey},
		"malformed chat keys": {"password": oldKey, "newAuthKey": newKey, "chatKeys": chat.Keys{}},
		"oversized body":      {"password": oldKey, "newAuthKey": newKey, "padding": strings.Repeat("x", chat.MaxKeysRequestBytes)},
	} {
		if w := putAs(t, database, bob, path, body); w.Code != http.StatusBadRequest {
			t.Errorf("%s = %d %s, want 400", name, w.Code, w.Body)
		}
	}
	unchanged("a malformed body")

	// A chat key write that fails inside the transaction rolls the new auth
	// key back with it.
	dropTrigger := dbtest.RefuseWrite(t, database.Db, "refuse_chat_keys", "INSERT", "user_chat_keys", "", "refused")
	if w := putAs(t, database, bob, path, map[string]any{"password": oldKey, "newAuthKey": newKey, "chatKeys": chatKeysOf(3)}); w.Code != http.StatusInternalServerError {
		t.Errorf("failing chat keys write = %d %s, want 500", w.Code, w.Body)
	}
	dropTrigger()
	unchanged("a failed chat keys write")
	if code := login(oldKey); code != http.StatusOK {
		t.Errorf("login with the old password after a failed change = %d, want 200", code)
	}

	if _, _, err := authutil.ValidateSession(ctx, queries, other); err != nil {
		t.Errorf("a refused change signed out another session: %v", err)
	}
	if w := putAsSession(t, database, bob, session, path, map[string]any{"password": oldKey, "newAuthKey": newKey, "chatKeys": chatKeysOf(3)}); w.Code != http.StatusNoContent || w.Body.Len() != 0 {
		t.Fatalf("change = %d %s, want 204 and no body", w.Code, w.Body)
	}
	got, err := chat.GetKeys(chat.GetKeysParams{Ctx: ctx, Queries: queries, UserID: bob.ID})
	if err != nil || !bytes.Equal(got.Keys.WrappedByPassword, chatKeysOf(3).WrappedByPassword) {
		t.Errorf("change didn't store the re-wrapped chat keys: %v", err)
	}
	if row := userByName(t, queries, "bob"); row.AuthSalt != bob.AuthSalt {
		t.Error("change replaced the salt the client derived the new key with")
	}
	if code := login(oldKey); code != http.StatusUnauthorized {
		t.Errorf("login with the old password = %d, want 401", code)
	}
	if code := login(newKey); code != http.StatusOK {
		t.Errorf("login with the new password = %d, want 200", code)
	}
	if _, _, err := authutil.ValidateSession(ctx, queries, session); err != nil {
		t.Errorf("the caller's session was signed out: %v", err)
	}
	if _, _, err := authutil.ValidateSession(ctx, queries, other); err == nil {
		t.Error("another session stayed signed in after the change")
	}
	// The old key no longer re-confirms the caller either.
	if w := putAs(t, database, bob, path, map[string]any{"password": oldKey, "newAuthKey": authKeyOf(7)}); w.Code != http.StatusForbidden {
		t.Errorf("a second change with the old key = %d, want 403", w.Code)
	}

	// Without chatKeys the stored ones are left as they are.
	if w := putAs(t, database, bob, path, map[string]any{"password": newKey, "newAuthKey": authKeyOf(7)}); w.Code != http.StatusNoContent {
		t.Fatalf("change without chat keys = %d %s, want 204", w.Code, w.Body)
	}
	if got, err := chat.GetKeys(chat.GetKeysParams{Ctx: ctx, Queries: queries, UserID: bob.ID}); err != nil || !bytes.Equal(got.Keys.WrappedByPassword, chatKeysOf(3).WrappedByPassword) {
		t.Errorf("change without chat keys touched the stored ones: %v", err)
	}

	// An account still on its password has no auth key to re-confirm with: it
	// moves to one by signing in.
	if w := putAs(t, database, userByName(t, queries, "old"), path, map[string]any{"password": dbtest.AuthKey("old-password"), "newAuthKey": newKey}); w.Code != http.StatusForbidden {
		t.Errorf("legacy account = %d %s, want 403", w.Code, w.Body)
	}
}
