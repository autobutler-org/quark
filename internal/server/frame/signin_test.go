package frame_test

import (
	"encoding/json"
	"net/http"
	"testing"

	"github.com/autobutler-org/quark/internal/auth"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/frame"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
)

// The real auth routes on a real database, with every key derived by the page's own JavaScript: the account is
// created with a key the page derived, and the page's key for the same password signs in. A different password's key
// is refused. This is what the sign-in on the frame depends on, with nothing in between faked.
func TestServerAcceptsTheKeyThePageDerives(t *testing.T) {
	database := dbtest.NewDB(t)
	registry, _ := testkit.NewMemRegistry(t)
	e := testkit.NewTestEngine(testkit.WithRouter(auth.NewRouter(auth.Deps{
		Database:    database,
		Settings:    settingsutil.NewStore(database.Queries),
		VFSRegistry: registry,
	})))
	frame.Register(e)

	// The salt a username gets is the same before and after the account exists.
	salt := func() string {
		rec := testkit.DoGet(e, "/api/v1/auth/salt?username=owner")
		var body struct {
			Salt string `json:"salt"`
		}
		if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil || body.Salt == "" {
			t.Fatalf("salt = %d %s", rec.Code, rec.Body.String())
		}
		return body.Salt
	}
	keys := pageDerive(t, salt(), "a long enough password", "some other password")

	if rec := testkit.DoJSON(e, http.MethodPost, "/api/v1/auth/setup", map[string]string{"username": "owner", "authKey": keys[0]}); rec.Code != http.StatusOK {
		t.Fatalf("setup with the page's key = %d: %s", rec.Code, rec.Body.String())
	}
	rec := testkit.DoJSON(e, http.MethodPost, "/api/v1/auth/login", map[string]string{"username": "owner", "authKey": keys[0]})
	if rec.Code != http.StatusOK {
		t.Fatalf("login with the page's key = %d: %s", rec.Code, rec.Body.String())
	}
	var login struct {
		Token string `json:"token"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &login); err != nil || login.Token == "" {
		t.Errorf("login gave no token: %s", rec.Body.String())
	}
	if cookies := rec.Result().Cookies(); len(cookies) == 0 || cookies[0].Name != "session" {
		t.Errorf("login set no session cookie, which the page depends on: %v", cookies)
	}
	if rec := testkit.DoJSON(e, http.MethodPost, "/api/v1/auth/login", map[string]string{"username": "owner", "authKey": keys[1]}); rec.Code != http.StatusUnauthorized {
		t.Errorf("login with another password's key = %d, want 401", rec.Code)
	}
}
