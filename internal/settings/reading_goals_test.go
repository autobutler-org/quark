package settings_test

import (
	"encoding/json"
	"net/http"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

func TestSettingsMe_ReadingGoals(t *testing.T) {
	h := newFeaturesHarness(t)

	// Goals start off (nil / omitted) until set.
	w := h.do("member", http.MethodGet, "/api/v0/settings/me", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /settings/me = %d: %s", w.Code, w.Body.String())
	}
	var got usersettingsutil.Settings
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	if got.ReadingDailyGoalMinutes != nil || got.ReadingYearlyGoalBooks != nil {
		t.Fatalf("default settings = %+v, want both reading goals nil", got)
	}

	// Setting both goals persists for the caller without leaking to other accounts.
	w = h.do("member", http.MethodPut, "/api/v0/settings/me", `{"readingDailyGoalMinutes":30,"readingYearlyGoalBooks":12}`)
	if w.Code != http.StatusOK {
		t.Fatalf("PUT /settings/me = %d: %s", w.Code, w.Body.String())
	}
	w = h.do("member", http.MethodGet, "/api/v0/settings/me", "")
	if err := json.Unmarshal(w.Body.Bytes(), &got); w.Code != http.StatusOK || err != nil {
		t.Fatalf("GET /settings/me after set = %d %s: %v", w.Code, w.Body.String(), err)
	}
	if got.ReadingDailyGoalMinutes == nil || *got.ReadingDailyGoalMinutes != 30 {
		t.Fatalf("daily goal = %v, want 30", got.ReadingDailyGoalMinutes)
	}
	if got.ReadingYearlyGoalBooks == nil || *got.ReadingYearlyGoalBooks != 12 {
		t.Fatalf("yearly goal = %v, want 12", got.ReadingYearlyGoalBooks)
	}

	// Another account still has no goals.
	w = h.do("admin", http.MethodGet, "/api/v0/settings/me", "")
	var other usersettingsutil.Settings
	if err := json.Unmarshal(w.Body.Bytes(), &other); w.Code != http.StatusOK || err != nil {
		t.Fatalf("GET /settings/me (admin) = %d %s: %v", w.Code, w.Body.String(), err)
	}
	if other.ReadingDailyGoalMinutes != nil || other.ReadingYearlyGoalBooks != nil {
		t.Fatalf("admin settings = %+v, want both reading goals nil", other)
	}

	// Invalid bounds and wrong types return 400 and leave saved goals untouched.
	for _, body := range []string{
		`{"readingDailyGoalMinutes":0}`,
		`{"readingDailyGoalMinutes":-1}`,
		`{"readingDailyGoalMinutes":1441}`,
		`{"readingDailyGoalMinutes":"30"}`,
		`{"readingYearlyGoalBooks":0}`,
		`{"readingYearlyGoalBooks":-1}`,
		`{"readingYearlyGoalBooks":1001}`,
		`{"readingYearlyGoalBooks":"12"}`,
	} {
		w = h.do("member", http.MethodPut, "/api/v0/settings/me", body)
		if w.Code != http.StatusBadRequest {
			t.Errorf("PUT /settings/me %s = %d, want 400: %s", body, w.Code, w.Body.String())
		}
	}
	w = h.do("member", http.MethodGet, "/api/v0/settings/me", "")
	got = usersettingsutil.Settings{}
	if err := json.Unmarshal(w.Body.Bytes(), &got); w.Code != http.StatusOK || err != nil {
		t.Fatalf("GET /settings/me after invalid PUTs = %d %s: %v", w.Code, w.Body.String(), err)
	}
	if got.ReadingDailyGoalMinutes == nil || *got.ReadingDailyGoalMinutes != 30 ||
		got.ReadingYearlyGoalBooks == nil || *got.ReadingYearlyGoalBooks != 12 {
		t.Fatalf("invalid PUTs mutated saved goals: %+v", got)
	}

	// Sending null clears one goal while keeping the other.
	w = h.do("member", http.MethodPut, "/api/v0/settings/me", `{"readingDailyGoalMinutes":null,"readingYearlyGoalBooks":20}`)
	if w.Code != http.StatusOK {
		t.Fatalf("PUT /settings/me partial clear = %d: %s", w.Code, w.Body.String())
	}
	w = h.do("member", http.MethodGet, "/api/v0/settings/me", "")
	got = usersettingsutil.Settings{}
	if err := json.Unmarshal(w.Body.Bytes(), &got); w.Code != http.StatusOK || err != nil {
		t.Fatalf("GET /settings/me after partial clear = %d %s: %v", w.Code, w.Body.String(), err)
	}
	if got.ReadingDailyGoalMinutes != nil {
		t.Fatalf("daily goal after clear = %v, want nil", *got.ReadingDailyGoalMinutes)
	}
	if got.ReadingYearlyGoalBooks == nil || *got.ReadingYearlyGoalBooks != 20 {
		t.Fatalf("yearly goal after update = %v, want 20", got.ReadingYearlyGoalBooks)
	}

	// Omitting both fields clears both back to off.
	w = h.do("member", http.MethodPut, "/api/v0/settings/me", `{}`)
	if w.Code != http.StatusOK {
		t.Fatalf("PUT /settings/me {} = %d: %s", w.Code, w.Body.String())
	}
	w = h.do("member", http.MethodGet, "/api/v0/settings/me", "")
	got = usersettingsutil.Settings{}
	if err := json.Unmarshal(w.Body.Bytes(), &got); w.Code != http.StatusOK || err != nil {
		t.Fatalf("GET /settings/me after reset = %d %s: %v", w.Code, w.Body.String(), err)
	}
	if got.ReadingDailyGoalMinutes != nil || got.ReadingYearlyGoalBooks != nil {
		t.Fatalf("settings after reset = %+v, want both reading goals nil", got)
	}
}
