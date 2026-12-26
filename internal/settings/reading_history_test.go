package settings_test

import (
	"encoding/json"
	"net/http"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

func TestSettingsMe_ReadingHistoryEnabled(t *testing.T) {
	h := newFeaturesHarness(t)

	// Unset defaults to keeping reading history.
	w := h.do("member", http.MethodGet, "/api/v1/settings/me", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /settings/me = %d: %s", w.Code, w.Body.String())
	}
	var got usersettingsutil.Settings
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	if got.ReadingHistoryEnabled != nil || !got.KeepsReadingHistory() {
		t.Fatalf("default settings = %+v, want nil ReadingHistoryEnabled (keeps history)", got)
	}

	// Turning it off persists via PUT /settings/me and stays per-account.
	w = h.do("member", http.MethodPut, "/api/v1/settings/me", `{"readingHistoryEnabled":false}`)
	if w.Code != http.StatusOK {
		t.Fatalf("PUT /settings/me = %d: %s", w.Code, w.Body.String())
	}
	w = h.do("member", http.MethodGet, "/api/v1/settings/me", "")
	if err := json.Unmarshal(w.Body.Bytes(), &got); w.Code != http.StatusOK || err != nil {
		t.Fatalf("GET /settings/me after disable = %d %s: %v", w.Code, w.Body.String(), err)
	}
	if got.ReadingHistoryEnabled == nil || got.KeepsReadingHistory() {
		t.Fatalf("settings after disable = %+v, want readingHistoryEnabled=false", got)
	}

	// Omitting the field on PUT resets it back to default (enabled).
	w = h.do("member", http.MethodPut, "/api/v1/settings/me", `{}`)
	if w.Code != http.StatusOK {
		t.Fatalf("PUT /settings/me {} = %d: %s", w.Code, w.Body.String())
	}
	w = h.do("member", http.MethodGet, "/api/v1/settings/me", "")
	got = usersettingsutil.Settings{}
	if err := json.Unmarshal(w.Body.Bytes(), &got); w.Code != http.StatusOK || err != nil {
		t.Fatalf("GET /settings/me after reset = %d %s: %v", w.Code, w.Body.String(), err)
	}
	if got.ReadingHistoryEnabled != nil || !got.KeepsReadingHistory() {
		t.Fatalf("settings after reset = %+v, want nil ReadingHistoryEnabled (keeps history)", got)
	}
}
