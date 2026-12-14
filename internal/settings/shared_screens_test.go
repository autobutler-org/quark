package settings_test

import (
	"encoding/json"
	"net/http"
	"testing"
)

// TestSharedScreens_OffUntilAnAdminTurnsItOn checks that shared screens
// (#3438) start off, that only the admin router changes them, that a body
// which does not say which is refused, and that GET /settings/public, which a
// screen reads before sign-in, reports the setting.
func TestSharedScreens_OffUntilAnAdminTurnsItOn(t *testing.T) {
	public := newSettingsHarness(t)
	if w := doSettingsReq(public.engine, http.MethodPut, "/api/v0/settings/shared-screens", []byte(`{"enabled":true}`)); w.Code != http.StatusNotFound {
		t.Errorf("PUT on the public router = %d, want 404", w.Code)
	}

	h := newSettingsHarnessWithAdmin(t)
	sharedScreens := func() bool {
		t.Helper()
		w := doSettingsReq(h.engine, http.MethodGet, "/api/v0/settings/public", nil)
		var got struct {
			SharedScreens *bool `json:"sharedScreens"`
		}
		if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil || got.SharedScreens == nil {
			t.Fatalf("GET /settings/public = %d %s, want sharedScreens", w.Code, w.Body.String())
		}
		return *got.SharedScreens
	}
	if sharedScreens() || h.settings.GetSharedScreens() {
		t.Fatal("shared screens are on before an admin chose, want off")
	}

	for _, body := range [][]byte{nil, []byte(`{}`), []byte(`{"enabled":"yes"}`)} {
		if w := doSettingsReq(h.engine, http.MethodPut, "/api/v0/settings/shared-screens", body); w.Code != http.StatusBadRequest {
			t.Errorf("PUT %q = %d, want 400", body, w.Code)
		}
	}

	for _, enabled := range []bool{true, false} {
		raw, _ := json.Marshal(map[string]bool{"enabled": enabled})
		w := doSettingsReq(h.engine, http.MethodPut, "/api/v0/settings/shared-screens", raw)
		if w.Code != http.StatusOK {
			t.Fatalf("PUT enabled=%v = %d: %s", enabled, w.Code, w.Body.String())
		}
		if sharedScreens() != enabled || h.settings.GetSharedScreens() != enabled {
			t.Errorf("after PUT enabled=%v the setting reads %v", enabled, !enabled)
		}
	}
}
