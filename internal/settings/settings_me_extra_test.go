package settings_test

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
	"github.com/autobutler-org/quark/internal/settings"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/gin-gonic/gin"
)

func TestCalendarHolidays_RoundTripAndEvent(t *testing.T) {
	h := newFeaturesHarness(t)

	// Member can read empty default selection and year horizon.
	w := h.do("member", http.MethodGet, "/api/v1/settings/calendar-holidays", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET as member = %d: %s", w.Code, w.Body.String())
	}
	var initial settings.CalendarHolidaysResponse
	if err := json.Unmarshal(w.Body.Bytes(), &initial); err != nil {
		t.Fatal(err)
	}
	if len(initial.Countries) != 0 || initial.LastYear < 2034 {
		t.Fatalf("initial = %+v, want empty countries and horizon through >=2034", initial)
	}

	// Admin updates household selection (including observances and standalone
	// religious/cultural calendars) and publishes calendar_changed.
	w = h.do(
		"admin",
		http.MethodPut,
		"/api/v1/settings/calendar-holidays",
		`{"countries":[{"code":"us","subdivision":"CA","observances":true},{"code":"GB","subdivision":"SCT"}],"calendars":["jewish","islamic"]}`,
	)
	if w.Code != http.StatusOK {
		t.Fatalf("PUT as admin = %d: %s", w.Code, w.Body.String())
	}
	var updated settings.CalendarHolidaysResponse
	if err := json.Unmarshal(w.Body.Bytes(), &updated); err != nil {
		t.Fatal(err)
	}
	if len(updated.Countries) != 2 || updated.Countries[0].Code != "US" || updated.Countries[0].Subdivision != "CA" || !updated.Countries[0].Observances {
		t.Fatalf("updated = %+v, want normalized US/CA (observances=true) and GB/SCT", updated)
	}
	if len(updated.Calendars) != 2 || updated.Calendars[0] != "jewish" || updated.Calendars[1] != "islamic" {
		t.Fatalf("updated calendars = %+v, want [jewish islamic]", updated.Calendars)
	}
	select {
	case ev := <-h.events:
		if ev.Kind != eventbus.EventCalendarChanged {
			t.Errorf("event = %v, want calendar_changed", ev.Kind)
		}
	default:
		t.Error("PUT /settings/calendar-holidays published no calendar_changed event")
	}

	// Member sees the saved selection.
	w = h.do("member", http.MethodGet, "/api/v1/settings/calendar-holidays", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET after save = %d: %s", w.Code, w.Body.String())
	}
	var reread settings.CalendarHolidaysResponse
	if err := json.Unmarshal(w.Body.Bytes(), &reread); err != nil {
		t.Fatal(err)
	}
	if len(reread.Countries) != 2 {
		t.Errorf("reread = %+v, want 2 countries", reread)
	}
}

func TestCalendarHolidays_RefusalsAndHideHolidays(t *testing.T) {
	h := newFeaturesHarness(t)

	for _, tc := range []struct {
		name, user, method, body string
		want                     int
	}{
		{"unauthenticated GET", "", http.MethodGet, "", http.StatusUnauthorized},
		{"member PUT forbidden", "member", http.MethodPut, `{"countries":[{"code":"US"}]}`, http.StatusForbidden},
		{"unknown country", "admin", http.MethodPut, `{"countries":[{"code":"ZZ"}]}`, http.StatusBadRequest},
		{"unknown region", "admin", http.MethodPut, `{"countries":[{"code":"US","subdivision":"NOPE"}]}`, http.StatusBadRequest},
		{"too many countries", "admin", http.MethodPut, `{"countries":[{"code":"US"},{"code":"CA"},{"code":"GB"},{"code":"DE"},{"code":"AU"},{"code":"FR"}]}`, http.StatusBadRequest},
		{"duplicate pair", "admin", http.MethodPut, `{"countries":[{"code":"US"},{"code":"us"}]}`, http.StatusBadRequest},
		{"unknown calendar", "admin", http.MethodPut, `{"countries":[],"calendars":["bogus"]}`, http.StatusBadRequest},
		{"duplicate calendar", "admin", http.MethodPut, `{"countries":[],"calendars":["jewish","jewish"]}`, http.StatusBadRequest},
	} {
		if w := h.do(tc.user, tc.method, "/api/v1/settings/calendar-holidays", tc.body); w.Code != tc.want {
			t.Errorf("%s: %d, want %d: %s", tc.name, w.Code, tc.want, w.Body.String())
		}
	}

	if got := h.settings.GetCalendarHolidays(); got.Enabled() {
		t.Errorf("refused requests mutated stored holidays: %+v", got)
	}

	// Per-account hideHolidays round-trips via /settings/me and is not copied to new accounts.
	w := h.do("admin", http.MethodPut, "/api/v1/settings/me", `{"themeColor":"","hideHolidays":true}`)
	if w.Code != http.StatusOK {
		t.Fatalf("PUT /settings/me hideHolidays = %d: %s", w.Code, w.Body.String())
	}
	var mine usersettingsutil.Settings
	if err := json.Unmarshal(w.Body.Bytes(), &mine); err != nil {
		t.Fatal(err)
	}
	if !mine.HideHolidays {
		t.Error("expected hideHolidays=true in /settings/me response")
	}

	// Copy from admin to member drops hideHolidays.
	adminUser, err := h.database.Queries.GetUserByUsername(context.Background(), "admin")
	if err != nil {
		t.Fatal(err)
	}
	memberUser, err := h.database.Queries.GetUserByUsername(context.Background(), "member")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := usersettingsutil.Copy(context.Background(), usersettingsutil.CopyParams{
		Queries:    h.database.Queries,
		FromUserID: adminUser.ID,
		ToUserID:   memberUser.ID,
	}); err != nil {
		t.Fatalf("Copy: %v", err)
	}
	memberLoaded, err := usersettingsutil.Load(context.Background(), usersettingsutil.LoadParams{
		Queries: h.database.Queries,
		UserID:  memberUser.ID,
	})
	if err != nil {
		t.Fatalf("Load member: %v", err)
	}
	if memberLoaded.Settings.HideHolidays {
		t.Error("Copy carried hideHolidays to new account; want false")
	}
}

// featuresHarness mounts the settings routers the way routes.go does, the
// admin one behind RequireAdmin, on a database holding an admin and a member.
// X-Test-User picks which of them makes a request.
type featuresHarness struct {
	engine   *gin.Engine
	events   <-chan eventbus.Event
	settings *settingsutil.Store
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

	database := dbtest.NewDB(t)
	testkit.CreateAdmin(t, database, "admin", "admin-password", nil)
	hash := dbtest.BcryptHash(t, "member-password")
	if _, err := database.Queries.CreateUser(context.Background(), db.CreateUserParams{Username: "member", PasswordHash: hash, RecoveryPhraseHash: hash}); err != nil {
		t.Fatal(err)
	}

	store := settingsutil.NewStore(database.Queries)
	bus, events := testkit.NewEventBus(t)
	deps := settings.Deps{
		Database: database,
		EventBus: bus,
		Remote:   settings.NewManager(store),
		Settings: store,
	}

	engine := testkit.NewTestEngine(
		testkit.WithMiddleware(func(c *gin.Context) {
			c = ctxutil.With(c, "username", c.GetHeader("X-Test-User"))
			// As requireAuth does: the id comes from the session's account.
			if user, err := database.Queries.GetUserByUsername(c.Request.Context(), c.GetHeader("X-Test-User")); err == nil {
				c = ctxutil.With(c, "userID", user.ID)
			}
			c.Next()
		}),
		testkit.WithRouter(settings.NewRouter(deps)),
		testkit.WithAdminRouter(database, settings.NewAdminRouter(deps)),
	)
	return featuresHarness{engine: engine, events: events, settings: store, database: database}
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

// listedFlags returns GET /settings/features as user.
func (h featuresHarness) listedFlags(t *testing.T, user string) settings.ListFeaturesResponse {
	t.Helper()
	w := h.do(user, http.MethodGet, "/api/v1/settings/features", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /settings/features as %s = %d: %s", user, w.Code, w.Body.String())
	}
	var got settings.ListFeaturesResponse
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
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
		{"member", "member", "/api/v1/settings/features/slides", `{"enabled":false}`, http.StatusForbidden},
		{"empty body", "admin", "/api/v1/settings/features/slides", `{}`, http.StatusBadRequest},
		{"unknown key", "admin", "/api/v1/settings/features/nope", `{"enabled":true}`, http.StatusNotFound},
		{"retired chat flag", "admin", "/api/v1/settings/features/chat", `{"enabled":false}`, http.StatusNotFound},
		{"retired calendar flag", "admin", "/api/v1/settings/features/calendar", `{"enabled":false}`, http.StatusNotFound},
		{"retired slides flag", "admin", "/api/v1/settings/features/slides", `{"enabled":false}`, http.StatusNotFound},
		{"retired key", "admin", "/api/v1/settings/features/chatEnabled", `{"enabled":false}`, http.StatusNotFound},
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
}
