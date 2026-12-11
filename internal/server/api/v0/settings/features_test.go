package v0_settings_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	v0_settings "github.com/autobutler-org/quark/internal/server/api/v0/settings"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/featureflagutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/gin-gonic/gin"
)

// featuresHarness mounts the settings routers the way routes.go does, the
// admin one behind RequireAdmin, on a database holding an admin and a member.
// X-Test-User picks which of them makes a request.
type featuresHarness struct {
	engine *gin.Engine
	events <-chan eventbus.Event
	path   string
	// database resolves a username to its account id.
	database *db.DatabaseSqlc
}

// userID returns the account id of username, as it appears in a file name.
func (h featuresHarness) userID(t *testing.T, username string) string {
	t.Helper()
	user, err := h.database.Queries.GetUserByUsername(context.Background(), username)
	if err != nil {
		t.Fatal(err)
	}
	return strconv.FormatInt(user.ID, 10)
}

func newFeaturesHarness(t *testing.T) featuresHarness {
	t.Helper()
	t.Setenv("HOME", t.TempDir())
	path := testkit.ResetSettings(t)

	database := dbtest.NewDB(t)
	testkit.CreateAdmin(t, database, "admin", "admin-password", nil)
	hash := dbtest.BcryptHash(t, "member-password")
	if _, err := database.Queries.CreateUser(context.Background(), db.CreateUserParams{Username: "member", PasswordHash: hash, RecoveryPhraseHash: hash}); err != nil {
		t.Fatal(err)
	}

	bus, events := testkit.NewEventBus(t)
	deps := deputil.NewDependencies().WithDatabase(database).WithEventBus(bus)

	engine := testkit.NewTestEngine(
		testkit.WithDeps(deps),
		testkit.WithMiddleware(func(c *gin.Context) {
			c = ctxutil.With(c, "username", c.GetHeader("X-Test-User"))
			// As requireAuth does: the id comes from the session's account.
			if user, err := database.Queries.GetUserByUsername(c.Request.Context(), c.GetHeader("X-Test-User")); err == nil {
				c = ctxutil.With(c, "userID", user.ID)
			}
			c.Next()
		}),
		testkit.WithRouter(v0_settings.NewRouter()),
		testkit.WithAdminRouter(deps, v0_settings.NewAdminRouter()),
	)
	return featuresHarness{engine: engine, events: events, path: path, database: database}
}

func (h featuresHarness) do(user, method, path, body string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, path, strings.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("X-Test-User", user)
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, req)
	return w
}

// published counts the feature_flag_changed events so far.
func (h featuresHarness) published() int {
	n := 0
	for {
		select {
		case evt := <-h.events:
			if evt.Kind == eventbus.EventFeatureFlagChanged {
				n++
			}
		default:
			return n
		}
	}
}

// listedFlags returns GET /settings/features as user and fails if a retired
// flag is still listed.
func (h featuresHarness) listedFlags(t *testing.T, user string) featureflagutil.ListFlagsResult {
	t.Helper()
	w := h.do(user, http.MethodGet, "/api/v0/settings/features", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /settings/features as %s = %d: %s", user, w.Code, w.Body.String())
	}
	var got featureflagutil.ListFlagsResult
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	for _, f := range got.Features {
		if f.Key == "chat" || f.Key == "calendar" || f.Key == "slides" {
			t.Fatalf("retired %s flag still listed: %s", f.Key, w.Body.String())
		}
	}
	return got
}

// TestListFeatures_EmptyForAnyUser checks a member can read the flags and
// that none are registered, slides having left beta (#2869).
func TestListFeatures_EmptyForAnyUser(t *testing.T) {
	h := newFeaturesHarness(t)
	if got := h.listedFlags(t, "member"); len(got.Features) != 0 {
		t.Errorf("features = %+v; want none", got.Features)
	}
}

// TestUpdateFeature_Refusals checks a member is forbidden, a body that does
// not say on or off is refused, and an unknown or retired key is 404; none of
// them changes anything or publishes.
func TestUpdateFeature_Refusals(t *testing.T) {
	h := newFeaturesHarness(t)
	for _, tc := range []struct {
		name, user, path, body string
		want                   int
	}{
		{"member", "member", "/api/v0/settings/features/slides", `{"enabled":false}`, http.StatusForbidden},
		{"empty body", "admin", "/api/v0/settings/features/slides", `{}`, http.StatusBadRequest},
		{"unknown key", "admin", "/api/v0/settings/features/nope", `{"enabled":true}`, http.StatusNotFound},
		{"retired chat flag", "admin", "/api/v0/settings/features/chat", `{"enabled":false}`, http.StatusNotFound},
		{"retired calendar flag", "admin", "/api/v0/settings/features/calendar", `{"enabled":false}`, http.StatusNotFound},
		{"retired slides flag", "admin", "/api/v0/settings/features/slides", `{"enabled":false}`, http.StatusNotFound},
		{"retired key", "admin", "/api/v0/settings/features/chatEnabled", `{"enabled":false}`, http.StatusNotFound},
	} {
		if w := h.do(tc.user, http.MethodPut, tc.path, tc.body); w.Code != tc.want {
			t.Errorf("%s: PUT = %d, want %d: %s", tc.name, w.Code, tc.want, w.Body.String())
		}
	}
	if got := h.listedFlags(t, "admin"); len(got.Features) != 0 {
		t.Errorf("features = %+v; want none after refused PUTs", got.Features)
	}
	if n := h.published(); n != 0 {
		t.Errorf("refused PUTs published %d events", n)
	}
	for _, key := range []string{"nope", "chat", "calendar", "slides", "chatEnabled"} {
		if _, set, _ := settingsutil.GetFeatureFlag(key); set {
			t.Errorf("refused key %q was stored", key)
		}
	}
}
