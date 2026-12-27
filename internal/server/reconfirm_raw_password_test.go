package server

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
)

// TestReconfirm_RawPasswordIsUpdateTheApp sends the raw password, as an app
// from before auth keys does, to every endpoint that re-confirms the caller in
// a password field, and as HTTP Basic. Each answers 426 with the
// update-the-app sentence rather than the 401 or 403 of a wrong password,
// which an old app would read as a typo (#2430). The auth key still passes
// where nothing else stands in the way.
func TestReconfirm_RawPasswordIsUpdateTheApp(t *testing.T) {
	t.Setenv("HOME", t.TempDir())

	database := dbtest.NewDB(t)
	_, setup := testkit.CreateAdmin(t, database, "admin", "admin-password", nil)
	deps := NewDeps()
	deps.Database = database
	deps.Settings = settingsutil.NewStore(database.Queries)
	policies := serverutil.NewRoutePolicies()
	engine := testkit.NewAuthEngine(t, deps.MiddlewareConfig(policies))
	setupRouters(engine, nil, deps, policies)

	send := func(method, path string, body any) *httptest.ResponseRecorder {
		t.Helper()
		return testkit.DoBearer(engine, method, path, setup.SessionToken, body)
	}
	const raw = "admin-password"
	for _, tc := range []struct {
		method, path string
		body         any
	}{
		{http.MethodDelete, "/api/v1/auth/account?account=true", map[string]string{"password": raw}},
		{http.MethodPut, "/api/v1/auth/recovery-key", map[string]string{"password": raw, "recoveryKey": dbtest.AuthKey("phrase")}},
		{http.MethodPut, "/api/v1/auth/password", map[string]string{"password": raw, "newAuthKey": dbtest.AuthKey("new-password")}},
		{http.MethodPut, "/api/v1/storage/devices/role", map[string]string{"serial": "", "role": "unassigned", "username": "admin", "password": raw}},
	} {
		w := send(tc.method, tc.path, tc.body)
		if w.Code != http.StatusUpgradeRequired || errorOf(t, w) != authutil.ErrAppTooOld.Error() {
			t.Errorf("%s %s with the raw password = %d %s, want 426 with the update-the-app copy", tc.method, tc.path, w.Code, w.Body)
		}
	}

	if w := send(http.MethodPut, "/api/v1/auth/recovery-key", map[string]string{"password": dbtest.AuthKey(raw), "recoveryKey": dbtest.AuthKey("phrase")}); w.Code != http.StatusNoContent {
		t.Errorf("recovery key with the auth key = %d %s, want 204", w.Code, w.Body)
	}

	basic := func(password string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(http.MethodGet, "/api/v1/vault/items", nil)
		req.SetBasicAuth("admin", password)
		return testkit.Serve(engine, req)
	}
	if w := basic(raw); w.Code != http.StatusUpgradeRequired || errorOf(t, w) != authutil.ErrAppTooOld.Error() {
		t.Errorf("Basic with the raw password = %d %s, want 426 with the update-the-app copy", w.Code, w.Body)
	}
	if w := basic(dbtest.AuthKey(raw)); w.Code != http.StatusOK {
		t.Errorf("Basic with the auth key = %d %s, want 200", w.Code, w.Body)
	}
}

// TestChangePassword_SharesSignInRateLimit hammers PUT /auth/password from
// one address until the sign-in limiter answers 429, and checks the attempts
// that were let through changed nothing (#3022).
func TestChangePassword_SharesSignInRateLimit(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	ctx := context.Background()

	database := dbtest.NewDB(t)
	_, setup := testkit.CreateAdmin(t, database, "admin", "admin-password", nil)
	deps := NewDeps()
	deps.Database = database
	deps.Settings = settingsutil.NewStore(database.Queries)
	policies := serverutil.NewRoutePolicies()
	engine := testkit.NewAuthEngine(t, deps.MiddlewareConfig(policies))
	setupRouters(engine, nil, deps, policies)

	body := map[string]string{"password": dbtest.AuthKey("a-guess"), "newAuthKey": dbtest.AuthKey("new-password")}
	limited := false
	// The auth limiter's burst is 10, so one address trips it well inside 50.
	for range 50 {
		w := testkit.DoBearer(engine, http.MethodPut, "/api/v1/auth/password", setup.SessionToken, body)
		if w.Code == http.StatusTooManyRequests {
			limited = true
			break
		}
		if w.Code != http.StatusForbidden {
			t.Fatalf("wrong current password = %d %s, want 403 until limited", w.Code, w.Body)
		}
	}
	if !limited {
		t.Fatal("repeated wrong current passwords never hit 429")
	}
	if _, err := authutil.VerifyPassword(ctx, authutil.VerifyPasswordParams{Queries: database.Queries, Username: "admin", Password: dbtest.AuthKey("admin-password")}); err != nil {
		t.Errorf("the password changed under wrong guesses: %v", err)
	}
}

// errorOf is the error field of w's JSON body.
func errorOf(t *testing.T, w *httptest.ResponseRecorder) string {
	t.Helper()
	return testkit.DecodeJSON[struct {
		Error string `json:"error"`
	}](t, w).Error
}
