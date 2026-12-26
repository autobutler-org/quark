package settings_test

import (
	"context"
	"encoding/json"
	"net/http"
	"testing"

	"github.com/autobutler-org/quark/internal/settings"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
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
