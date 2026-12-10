package v0_settings_test

import (
	"encoding/json"
	"net/http"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

// photoMapOf reads GET /settings/photo-map as user.
func (h featuresHarness) photoMapOf(t *testing.T, user string) usersettingsutil.ResolvePhotoMapResult {
	t.Helper()
	w := h.do(user, http.MethodGet, "/api/v0/settings/photo-map", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET photo-map as %s = %d: %s", user, w.Code, w.Body.String())
	}
	var got usersettingsutil.ResolvePhotoMapResult
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	return got
}

// TestPhotoMap_AdminDefaultAndAccountChoice checks the map is on with
// OpenStreetMap allowed until an admin says otherwise, that an account that
// never chose follows the admin's default, that its own choice wins, and that
// OpenStreetMap falls back to the Quark's tiles once an admin disallows it.
func TestPhotoMap_AdminDefaultAndAccountChoice(t *testing.T) {
	h := newFeaturesHarness(t)
	if got := h.photoMapOf(t, "member"); !got.Enabled || got.Tiles != "quark" || !got.Defaults.OpenStreetMapAllowed {
		t.Fatalf("fresh Quark = %+v; want on, quark tiles, OpenStreetMap allowed", got)
	}

	w := h.do("admin", http.MethodPut, "/api/v0/settings/photo-map", `{"enabled":false,"openStreetMapAllowed":true}`)
	if w.Code != http.StatusOK {
		t.Fatalf("PUT defaults = %d: %s", w.Code, w.Body.String())
	}
	settingsutil.ResetForTesting(h.path)
	if got := h.photoMapOf(t, "member"); got.Enabled || got.Defaults.Enabled {
		t.Errorf("after the admin turned it off, an account that never chose = %+v; want off", got)
	}

	w = h.do("member", http.MethodPut, "/api/v0/settings/me", `{"photoMapEnabled":true,"photoMapTiles":"openStreetMap"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("PUT me = %d: %s", w.Code, w.Body.String())
	}
	if got := h.photoMapOf(t, "member"); !got.Enabled || got.Tiles != "openStreetMap" {
		t.Errorf("an account that turned it on = %+v; want on with OpenStreetMap", got)
	}
	if got := h.photoMapOf(t, "admin"); got.Enabled {
		t.Errorf("one account's choice reached another: %+v", got)
	}

	if w := h.do("admin", http.MethodPut, "/api/v0/settings/photo-map", `{"enabled":false,"openStreetMapAllowed":false}`); w.Code != http.StatusOK {
		t.Fatalf("PUT defaults = %d: %s", w.Code, w.Body.String())
	}
	if got := h.photoMapOf(t, "member"); got.Tiles != "quark" || got.Defaults.OpenStreetMapAllowed {
		t.Errorf("with OpenStreetMap disallowed = %+v; want the Quark's tiles", got)
	}
}

// TestPhotoMap_Refusals checks only an admin sets the defaults, a body must
// carry both values, and an account's tile choices are validated.
func TestPhotoMap_Refusals(t *testing.T) {
	h := newFeaturesHarness(t)
	for _, tc := range []struct {
		name, user, method, path, body string
		want                           int
	}{
		{"member sets defaults", "member", http.MethodPut, "/api/v0/settings/photo-map", `{"enabled":false,"openStreetMapAllowed":false}`, http.StatusForbidden},
		{"nobody reads", "", http.MethodGet, "/api/v0/settings/photo-map", "", http.StatusUnauthorized},
		{"half a body", "admin", http.MethodPut, "/api/v0/settings/photo-map", `{"enabled":false}`, http.StatusBadRequest},
		{"unknown tiles", "member", http.MethodPut, "/api/v0/settings/me", `{"photoMapTiles":"google"}`, http.StatusBadRequest},
		{"tile URL without placeholders", "member", http.MethodPut, "/api/v0/settings/me", `{"photoMapCustomTileUrl":"https://tiles.example/map.png"}`, http.StatusBadRequest},
		{"tile URL not http", "member", http.MethodPut, "/api/v0/settings/me", `{"photoMapCustomTileUrl":"file:///{z}/{x}/{y}.png"}`, http.StatusBadRequest},
	} {
		if w := h.do(tc.user, tc.method, tc.path, tc.body); w.Code != tc.want {
			t.Errorf("%s: %d, want %d: %s", tc.name, w.Code, tc.want, w.Body.String())
		}
	}
	if got := settingsutil.GetPhotoMapDefaults(); !got.Enabled || !got.OpenStreetMapAllowed {
		t.Errorf("a refused request changed the defaults: %+v", got)
	}
}
