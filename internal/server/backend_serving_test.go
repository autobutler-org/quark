package server

import (
	"bytes"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"regexp"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

var (
	transcriptToken   = regexp.MustCompile(`"token":"[^"]+"`)
	transcriptSession = regexp.MustCompile(`"id":"[0-9a-f]{64}"`)
	// Every timestamp the API returns is RFC 3339 in UTC.
	transcriptTime = regexp.MustCompile(`"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z"`)
	// Any other spelling of a time is reported: an offset other than UTC, or
	// the database's own format.
	transcriptOtherTime = regexp.MustCompile(`\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}`)
)

// TestPostgresServesFirstRun starts Quark the way `quark serve` does on an
// empty PostgreSQL schema and drives a full first-run journey over HTTP:
// setup, sessions, login, user/group/album creation with conflict handling,
// search, backup validation, and factory reset.
func TestPostgresServesFirstRun(t *testing.T) {
	postgresURL := dbtest.PostgresURL(t)
	t.Setenv("HOME", t.TempDir())
	t.Setenv(db.DatabaseURLEnv, postgresURL)

	deps, err := DefaultDeps()
	if err != nil {
		t.Fatalf("DefaultDeps: %v", err)
	}
	t.Cleanup(func() {
		deps.Background.Wait()
		deps.Database.Db.Close()
	})

	gin.SetMode(gin.TestMode)
	engine := gin.New()
	policies := serverutil.NewRoutePolicies()
	middleware.Use(engine, deps.MiddlewareConfig(policies))
	setupRouters(engine, nil, deps, policies)

	transcript := map[string]string{}
	token := ""
	do := func(step, method, path string, body any) (int, map[string]any) {
		t.Helper()
		var encoded []byte
		if body != nil {
			if encoded, err = json.Marshal(body); err != nil {
				t.Fatal(err)
			}
		}
		req := httptest.NewRequest(method, path, bytes.NewReader(encoded))
		req.Header.Set("Content-Type", "application/json")
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		w := httptest.NewRecorder()
		engine.ServeHTTP(w, req)

		line := transcriptToken.ReplaceAllString(w.Body.String(), `"token":"<token>"`)
		line = transcriptSession.ReplaceAllString(line, `"id":"<session>"`)
		line = transcriptTime.ReplaceAllString(line, `"<time>"`)
		if transcriptOtherTime.MatchString(line) {
			t.Errorf("%s: a timestamp that is not RFC 3339 in UTC: %s", step, line)
		}
		if _, repeated := transcript[step]; repeated {
			t.Fatalf("step %q is recorded twice", step)
		}
		transcript[step] = fmt.Sprintf("%d %s", w.Code, line)

		decoded := map[string]any{}
		_ = json.Unmarshal(w.Body.Bytes(), &decoded)
		return w.Code, decoded
	}
	expect := func(step string, got, want int) {
		t.Helper()
		if got != want {
			t.Fatalf("%s answered %s, want status %d", step, transcript[step], want)
		}
	}

	code, _ := do("status before setup", http.MethodGet, "/api/v0/auth/status", nil)
	expect("status before setup", code, http.StatusOK)

	adminKey := dbtest.AuthKey("admin-password")
	code, body := do("setup", http.MethodPost, "/api/v0/auth/setup", map[string]string{"username": "ada", "authKey": adminKey})
	expect("setup", code, http.StatusOK)
	code, _ = do("setup again", http.MethodPost, "/api/v0/auth/setup", map[string]string{"username": "eve", "authKey": adminKey})
	if code < 400 {
		t.Fatalf("a second setup answered %s", transcript["setup again"])
	}
	do("status after setup", http.MethodGet, "/api/v0/auth/status", nil)

	token, _ = body["token"].(string)
	code, _ = do("sessions", http.MethodGet, "/api/v0/auth/sessions", nil)
	expect("sessions", code, http.StatusOK)
	token = ""

	code, _ = do("login with a wrong key", http.MethodPost, "/api/v0/auth/login", map[string]string{"username": "ada", "authKey": dbtest.AuthKey("wrong")})
	expect("login with a wrong key", code, http.StatusUnauthorized)
	code, body = do("login", http.MethodPost, "/api/v0/auth/login", map[string]string{"username": "ada", "authKey": adminKey})
	expect("login", code, http.StatusOK)
	adminToken, _ := body["token"].(string)
	if adminToken == "" {
		t.Fatalf("login returned no token: %s", transcript["login"])
	}
	token = adminToken

	code, _ = do("my settings", http.MethodGet, "/api/v0/settings/me", nil)
	expect("my settings", code, http.StatusOK)
	code, _ = do("users", http.MethodGet, "/api/v0/admin/users", nil)
	expect("users", code, http.StatusOK)

	code, _ = do("create a user", http.MethodPost, "/api/v0/admin/users", map[string]string{"username": "grace", "authKey": dbtest.AuthKey("grace-password")})
	expect("create a user", code, http.StatusCreated)
	code, _ = do("create the same user", http.MethodPost, "/api/v0/admin/users", map[string]string{"username": "grace", "authKey": dbtest.AuthKey("other")})
	expect("create the same user", code, http.StatusConflict)
	do("users after", http.MethodGet, "/api/v0/admin/users", nil)

	code, _ = do("create a group", http.MethodPost, "/api/v0/admin/groups", map[string]string{"name": "family"})
	expect("create a group", code, http.StatusCreated)
	code, _ = do("create the same group", http.MethodPost, "/api/v0/admin/groups", map[string]string{"name": "Family"})
	expect("create the same group", code, http.StatusConflict)
	do("groups", http.MethodGet, "/api/v0/admin/groups", nil)

	do("albums before", http.MethodGet, "/api/v0/albums", nil)
	code, _ = do("create an album", http.MethodPost, "/api/v0/albums", map[string]string{"name": "Summer"})
	expect("create an album", code, http.StatusCreated)
	code, _ = do("create the same album", http.MethodPost, "/api/v0/albums", map[string]string{"name": "summer"})
	expect("create the same album", code, http.StatusConflict)
	do("albums", http.MethodGet, "/api/v0/albums", nil)

	code, _ = do("snapshot backup", http.MethodPost, "/api/v0/storage/devices/snapshot-backup", map[string]string{"targetDeviceSerial": "no-such-device"})
	expect("snapshot backup", code, http.StatusBadRequest)

	code, _ = do("content search", http.MethodGet, "/api/v0/files/search/content?q=anything", nil)
	expect("content search", code, http.StatusOK)
	code, _ = do("music search", http.MethodGet, "/api/v0/music/search?q=anything", nil)
	expect("music search", code, http.StatusOK)

	token = ""
	code, body = do("login as the new user", http.MethodPost, "/api/v0/auth/login", map[string]string{"username": "grace", "authKey": dbtest.AuthKey("grace-password")})
	expect("login as the new user", code, http.StatusOK)
	token, _ = body["token"].(string)
	code, _ = do("the new user is not an admin", http.MethodGet, "/api/v0/admin/users", nil)
	expect("the new user is not an admin", code, http.StatusForbidden)

	token = adminToken
	code, _ = do("factory reset", http.MethodDelete, "/api/v0/auth/account?database=true", map[string]string{"password": adminKey})
	expect("factory reset", code, http.StatusOK)
	token = ""
	if _, err := deps.Database.Queries.GetUserByUsername(t.Context(), "ada"); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("after the factory reset the first account is still there: %v", err)
	}
	code, _ = do("login after the reset", http.MethodPost, "/api/v0/auth/login", map[string]string{"username": "ada", "authKey": adminKey})
	expect("login after the reset", code, http.StatusUnauthorized)
}
