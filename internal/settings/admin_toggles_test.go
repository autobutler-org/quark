package settings_test

import (
	"context"
	"encoding/json"
	"net/http"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/settings"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/gin-gonic/gin"
)

// TestUpdateAccessRequests_AdminRouterOnly checks the toggle is absent from the
// router every signed-in user reaches, and on the admin router turns requests
// off and on, refusing a body that does not say which.
func TestUpdateAccessRequests_AdminRouterOnly(t *testing.T) {
	public := newSettingsHarness(t)
	if w := doSettingsReq(public.engine, http.MethodPut, "/api/v1/settings/access-requests", []byte(`{"enabled":false}`)); w.Code != http.StatusNotFound {
		t.Errorf("PUT on the public router = %d, want 404", w.Code)
	}

	h := newSettingsHarnessWithAdmin(t)
	for _, body := range [][]byte{nil, []byte(`{}`), []byte(`{"enabled":"no"}`)} {
		if w := doSettingsReq(h.engine, http.MethodPut, "/api/v1/settings/access-requests", body); w.Code != http.StatusBadRequest {
			t.Errorf("PUT %q = %d, want 400", body, w.Code)
		}
	}
	if !h.settings.GetAccessRequestsEnabled() {
		t.Fatal("a refused body changed the setting")
	}

	for _, enabled := range []bool{false, true} {
		raw, _ := json.Marshal(map[string]bool{"enabled": enabled})
		w := doSettingsReq(h.engine, http.MethodPut, "/api/v1/settings/access-requests", raw)
		if w.Code != http.StatusOK {
			t.Fatalf("PUT enabled=%v = %d: %s", enabled, w.Code, w.Body.String())
		}
		var got struct {
			Enabled bool `json:"enabled"`
		}
		if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
			t.Fatal(err)
		}
		if got.Enabled != enabled || h.settings.GetAccessRequestsEnabled() != enabled {
			t.Errorf("after PUT enabled=%v: body %v, setting %v", enabled, got.Enabled, h.settings.GetAccessRequestsEnabled())
		}
	}
}

// TestNetworkDrive_OffUntilAnAdminTurnsItOn checks that the WebDAV network
// drive (#5438) starts off, that only the admin router changes it, and that a
// body which does not say which is refused.
func TestNetworkDrive_OffUntilAnAdminTurnsItOn(t *testing.T) {
	const path = "/api/v1/settings/network-drive"
	public := newSettingsHarness(t)
	if w := doSettingsReq(public.engine, http.MethodPut, path, []byte(`{"enabled":true}`)); w.Code != http.StatusNotFound {
		t.Errorf("PUT on the public router = %d, want 404", w.Code)
	}

	h := newSettingsHarnessWithAdmin(t)
	if h.settings.GetNetworkDriveEnabled() {
		t.Fatal("the network drive is on before an admin chose, want off")
	}
	for _, body := range [][]byte{nil, []byte(`{}`), []byte(`{"enabled":"yes"}`)} {
		if w := doSettingsReq(h.engine, http.MethodPut, path, body); w.Code != http.StatusBadRequest {
			t.Errorf("PUT %q = %d, want 400", body, w.Code)
		}
	}
	for _, enabled := range []bool{true, false} {
		raw, _ := json.Marshal(map[string]bool{"enabled": enabled})
		if w := doSettingsReq(h.engine, http.MethodPut, path, raw); w.Code != http.StatusOK {
			t.Fatalf("PUT enabled=%v = %d: %s", enabled, w.Code, w.Body.String())
		}
		if h.settings.GetNetworkDriveEnabled() != enabled {
			t.Errorf("after PUT enabled=%v the setting reads %v", enabled, !enabled)
		}
	}
}

type fakeNetworkDriveAdvertiser struct {
	states []bool
}

func (f *fakeNetworkDriveAdvertiser) SetEnabled(_ context.Context, enabled bool) error {
	f.states = append(f.states, enabled)
	return nil
}

func TestNetworkDrive_NotifiesAdvertiserUnlessMultiInstance(t *testing.T) {
	const path = "/api/v1/settings/network-drive"

	adv := &fakeNetworkDriveAdvertiser{}
	store := testkit.NewSettingsStore(t)
	engine := testkit.NewTestEngine(testkit.WithRouter(settings.NewAdminRouter(settings.Deps{
		Settings:               store,
		Remote:                 settings.NewManager(store),
		NetworkDriveAdvertiser: adv,
	})))

	for _, body := range []string{`{"enabled":true}`, `{"enabled":false}`} {
		if w := doSettingsReq(engine, http.MethodPut, path, []byte(body)); w.Code != http.StatusOK {
			t.Fatalf("PUT %s = %d: %s", body, w.Code, w.Body.String())
		}
	}
	if want := []bool{true, false}; !slices.Equal(adv.states, want) {
		t.Errorf("advertiser states = %v, want %v", adv.states, want)
	}

	miAdv := &fakeNetworkDriveAdvertiser{}
	miEngine := testkit.NewTestEngine(testkit.WithRouter(settings.NewAdminRouter(settings.Deps{
		Settings:               store,
		Remote:                 settings.NewManager(store),
		MultiInstance:          true,
		NetworkDriveAdvertiser: miAdv,
	})))
	if w := doSettingsReq(miEngine, http.MethodPut, path, []byte(`{"enabled":true}`)); w.Code != http.StatusOK {
		t.Fatalf("multi-instance PUT = %d: %s", w.Code, w.Body.String())
	}
	if len(miAdv.states) != 0 {
		t.Errorf("multi-instance notified advertiser: %v", miAdv.states)
	}
}

// photoMapOf reads GET /settings/photo-map as user.
func (h featuresHarness) photoMapOf(t *testing.T, user string) usersettingsutil.ResolvePhotoMapResult {
	t.Helper()
	w := h.do(user, http.MethodGet, "/api/v1/settings/photo-map", "")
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

	w := h.do("admin", http.MethodPut, "/api/v1/settings/photo-map", `{"enabled":false,"openStreetMapAllowed":true}`)
	if w.Code != http.StatusOK {
		t.Fatalf("PUT defaults = %d: %s", w.Code, w.Body.String())
	}
	if got := h.photoMapOf(t, "member"); got.Enabled || got.Defaults.Enabled {
		t.Errorf("after the admin turned it off, an account that never chose = %+v; want off", got)
	}

	w = h.do("member", http.MethodPut, "/api/v1/settings/me", `{"photoMapEnabled":true,"photoMapTiles":"openStreetMap"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("PUT me = %d: %s", w.Code, w.Body.String())
	}
	if got := h.photoMapOf(t, "member"); !got.Enabled || got.Tiles != "openStreetMap" {
		t.Errorf("an account that turned it on = %+v; want on with OpenStreetMap", got)
	}
	if got := h.photoMapOf(t, "admin"); got.Enabled {
		t.Errorf("one account's choice reached another: %+v", got)
	}

	if w := h.do("admin", http.MethodPut, "/api/v1/settings/photo-map", `{"enabled":false,"openStreetMapAllowed":false}`); w.Code != http.StatusOK {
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
		{"member sets defaults", "member", http.MethodPut, "/api/v1/settings/photo-map", `{"enabled":false,"openStreetMapAllowed":false}`, http.StatusForbidden},
		{"nobody reads", "", http.MethodGet, "/api/v1/settings/photo-map", "", http.StatusUnauthorized},
		{"half a body", "admin", http.MethodPut, "/api/v1/settings/photo-map", `{"enabled":false}`, http.StatusBadRequest},
		{"unknown tiles", "member", http.MethodPut, "/api/v1/settings/me", `{"photoMapTiles":"google"}`, http.StatusBadRequest},
		{"tile URL without placeholders", "member", http.MethodPut, "/api/v1/settings/me", `{"photoMapCustomTileUrl":"https://tiles.example/map.png"}`, http.StatusBadRequest},
		{"tile URL not http", "member", http.MethodPut, "/api/v1/settings/me", `{"photoMapCustomTileUrl":"file:///{z}/{x}/{y}.png"}`, http.StatusBadRequest},
	} {
		if w := h.do(tc.user, tc.method, tc.path, tc.body); w.Code != tc.want {
			t.Errorf("%s: %d, want %d: %s", tc.name, w.Code, tc.want, w.Body.String())
		}
	}
	if got := h.settings.GetPhotoMapDefaults(); !got.Enabled || !got.OpenStreetMapAllowed {
		t.Errorf("a refused request changed the defaults: %+v", got)
	}
}

// TestSharedScreens_OffUntilAnAdminTurnsItOn checks that shared screens
// (#3438) start off, that only the admin router changes them, that a body
// which does not say which is refused, and that GET /settings/public, which a
// screen reads before sign-in, reports the setting.
func TestSharedScreens_OffUntilAnAdminTurnsItOn(t *testing.T) {
	public := newSettingsHarness(t)
	if w := doSettingsReq(public.engine, http.MethodPut, "/api/v1/settings/shared-screens", []byte(`{"enabled":true}`)); w.Code != http.StatusNotFound {
		t.Errorf("PUT on the public router = %d, want 404", w.Code)
	}

	h := newSettingsHarnessWithAdmin(t)
	sharedScreens := func() bool {
		t.Helper()
		w := doSettingsReq(h.engine, http.MethodGet, "/api/v1/settings/public", nil)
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
		if w := doSettingsReq(h.engine, http.MethodPut, "/api/v1/settings/shared-screens", body); w.Code != http.StatusBadRequest {
			t.Errorf("PUT %q = %d, want 400", body, w.Code)
		}
	}

	for _, enabled := range []bool{true, false} {
		raw, _ := json.Marshal(map[string]bool{"enabled": enabled})
		w := doSettingsReq(h.engine, http.MethodPut, "/api/v1/settings/shared-screens", raw)
		if w.Code != http.StatusOK {
			t.Fatalf("PUT enabled=%v = %d: %s", enabled, w.Code, w.Body.String())
		}
		if sharedScreens() != enabled || h.settings.GetSharedScreens() != enabled {
			t.Errorf("after PUT enabled=%v the setting reads %v", enabled, !enabled)
		}
	}
}

func TestRemoteAccess_MultiInstance(t *testing.T) {
	store := testkit.NewSettingsStore(t)
	if err := store.SetRemoteAccess(true); err != nil {
		t.Fatalf("SetRemoteAccess: %v", err)
	}
	deps := settings.Deps{
		Settings:              store,
		Remote:                settings.NewManager(store),
		PairDeviceRateLimiter: ratelimitutil.NewWithRate(settings.PairDeviceRate, settings.PairDeviceBurst),
		MultiInstance:         true,
	}
	engine := testkit.NewTestEngine(
		testkit.WithMiddleware(func(c *gin.Context) {
			c.Set("username", "admin")
			c.Next()
		}),
		testkit.WithRouter(settings.NewRouter(deps), settings.NewAdminRouter(deps)),
	)

	w := testkit.DoJSON(engine, http.MethodGet, "/api/v1/settings/remote-access", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /settings/remote-access = %d: %s", w.Code, w.Body.String())
	}
	var status settings.RemoteAccessResponse
	if err := json.Unmarshal(w.Body.Bytes(), &status); err != nil {
		t.Fatal(err)
	}
	if status.Available || status.Reason != "multi_instance" || status.Enabled || status.Connected {
		t.Errorf("status = %+v, want unavailable with reason multi_instance", status)
	}

	w = testkit.DoJSON(engine, http.MethodGet, "/api/v1/settings/remote-access/diagnostics?test=true", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /settings/remote-access/diagnostics = %d: %s", w.Code, w.Body.String())
	}
	var diag settings.RemoteAccessDiagnostics
	if err := json.Unmarshal(w.Body.Bytes(), &diag); err != nil {
		t.Fatal(err)
	}
	if diag.Available || diag.Reason != "multi_instance" || diag.Test != nil {
		t.Errorf("diagnostics = %+v, want unavailable with reason multi_instance and no test", diag)
	}

	for _, tc := range []struct{ method, path, body string }{
		{http.MethodPost, "/api/v1/settings/remote-access", `{}`},
		{http.MethodDelete, "/api/v1/settings/remote-access", ``},
		{http.MethodPut, "/api/v1/settings/remote-access/config", `{"mode":"autobutler"}`},
		{http.MethodPost, "/api/v1/settings/remote-access/devices", ``},
		{http.MethodGet, "/api/v1/settings/remote-access/paths", ``},
	} {
		w := testkit.DoJSON(engine, tc.method, tc.path, tc.body)
		if w.Code != http.StatusConflict {
			t.Errorf("%s %s = %d: %s, want 409", tc.method, tc.path, w.Code, w.Body.String())
		}
		if !strings.Contains(w.Body.String(), "multi-instance") {
			t.Errorf("%s %s body = %s, want multi-instance reason", tc.method, tc.path, w.Body.String())
		}
	}
}

// themeColorOf decodes a response body and returns its theme color, failing unless the
// body is exactly {"themeColor": <string>}.
func themeColorOf(t *testing.T, body []byte) string {
	t.Helper()
	var got map[string]any
	if err := json.Unmarshal(body, &got); err != nil {
		t.Fatalf("decode %s: %v", body, err)
	}
	themeColor, ok := got["themeColor"].(string)
	if !ok || len(got) != 1 {
		t.Fatalf(`body = %s; want exactly {"themeColor": "<string>"}`, body)
	}
	return themeColor
}

// publicThemeColorOf is themeColorOf for GET /settings/public, which also
// carries sharedScreens (#3438) and nothing else.
func publicThemeColorOf(t *testing.T, body []byte) string {
	t.Helper()
	var got map[string]any
	if err := json.Unmarshal(body, &got); err != nil {
		t.Fatalf("decode %s: %v", body, err)
	}
	if _, ok := got["sharedScreens"].(bool); !ok {
		t.Fatalf(`body = %s; want a boolean sharedScreens`, body)
	}
	delete(got, "sharedScreens")
	rest, _ := json.Marshal(got)
	return themeColorOf(t, rest)
}

// userSettings returns what the user_settings table holds, as "<user
// id>:<theme color>" for each row in id order, joined by spaces.
func (h featuresHarness) userSettings(t *testing.T) string {
	t.Helper()
	rows, err := h.database.Db.Query(`SELECT user_id, settings FROM user_settings ORDER BY user_id`)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var held []string
	for rows.Next() {
		var id, settings string
		if err := rows.Scan(&id, &settings); err != nil {
			t.Fatal(err)
		}
		held = append(held, id+":"+themeColorOf(t, []byte(settings)))
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	return strings.Join(held, " ")
}

// publishedPublicSettings counts the public_settings_changed events so far.
func (h featuresHarness) publishedPublicSettings() int {
	n := 0
	for {
		select {
		case evt := <-h.events:
			if evt.Kind == eventbus.EventPublicSettingsChanged {
				n++
			}
		default:
			return n
		}
	}
}

// TestGetPublicSettings_ExactKeys pins the public response to its allowlist:
// theme color and nothing else, whatever settings.json holds. The route needs no
// session, so a key added here by accident is disclosed to anyone on the
// network.
func TestGetPublicSettings_ExactKeys(t *testing.T) {
	h := newFeaturesHarness(t)
	if err := h.settings.SetHousehold("household", "household-token"); err != nil {
		t.Fatal(err)
	}
	if err := h.settings.SetDeviceID("device-id"); err != nil {
		t.Fatal(err)
	}

	w := h.do("", http.MethodGet, "/api/v1/settings/public", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET = %d: %s", w.Code, w.Body.String())
	}
	if got := publicThemeColorOf(t, w.Body.Bytes()); got != "" {
		t.Errorf("theme color before an admin chose = %q, want empty", got)
	}
	for _, secret := range []string{"household", "device-id", "Token"} {
		if strings.Contains(w.Body.String(), secret) {
			t.Errorf("public settings disclose %q: %s", secret, w.Body.String())
		}
	}

	if err := h.settings.SetThemeColor("teal"); err != nil {
		t.Fatal(err)
	}
	w = h.do("", http.MethodGet, "/api/v1/settings/public", "")
	if got := publicThemeColorOf(t, w.Body.Bytes()); got != "teal" {
		t.Errorf("theme color = %q, want teal", got)
	}
}

// TestUpdateThemeColor_AdminPersistsAndPublishes checks an admin's PUT is stored,
// survives a reload, is what the public route then reports, tells open apps
// once per change, and clears with the empty string.
func TestUpdateThemeColor_AdminPersistsAndPublishes(t *testing.T) {
	h := newFeaturesHarness(t)
	for _, themeColor := range []string{"teal", "#0ea5e9", ""} {
		body, _ := json.Marshal(map[string]string{"themeColor": themeColor})
		w := h.do("admin", http.MethodPut, "/api/v1/settings/theme-color", string(body))
		if w.Code != http.StatusOK {
			t.Fatalf("PUT %q = %d: %s", themeColor, w.Code, w.Body.String())
		}
		if got := publicThemeColorOf(t, w.Body.Bytes()); got != themeColor {
			t.Errorf("PUT %q answered %q", themeColor, got)
		}
		if n := h.publishedPublicSettings(); n != 1 {
			t.Errorf("PUT %q published %d public_settings_changed events; want 1", themeColor, n)
		}
		if got := publicThemeColorOf(t, h.do("", http.MethodGet, "/api/v1/settings/public", "").Body.Bytes()); got != themeColor {
			t.Errorf("public theme color after PUT %q and a reload = %q", themeColor, got)
		}
	}
}

// TestUpdateThemeColor_Refusals checks a member is forbidden, a caller with no
// session is a 401, and a malformed or
// missing themeColor is a 400; none of them changes the theme color or publishes.
func TestUpdateThemeColor_Refusals(t *testing.T) {
	h := newFeaturesHarness(t)
	if err := h.settings.SetThemeColor("teal"); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name, user, body string
		want             int
	}{
		{"member", "member", `{"themeColor":"red"}`, http.StatusForbidden},
		{"nobody", "", `{"themeColor":"red"}`, http.StatusUnauthorized},
		{"no theme color", "admin", `{}`, http.StatusBadRequest},
		{"null theme color", "admin", `{"themeColor":null}`, http.StatusBadRequest},
		{"uppercase color", "admin", `{"themeColor":"#0EA5E9"}`, http.StatusBadRequest},
		{"short color", "admin", `{"themeColor":"#0ea"}`, http.StatusBadRequest},
		{"uppercase name", "admin", `{"themeColor":"Teal"}`, http.StatusBadRequest},
		{"long name", "admin", `{"themeColor":"a` + strings.Repeat("b", 32) + `"}`, http.StatusBadRequest},
		{"not a string", "admin", `{"themeColor":7}`, http.StatusBadRequest},
		{"oversized", "admin", `{"themeColor":"` + strings.Repeat("a", int(usersettingsutil.MaxRequestBytes)) + `"}`, http.StatusBadRequest},
	} {
		if w := h.do(tc.user, http.MethodPut, "/api/v1/settings/theme-color", tc.body); w.Code != tc.want {
			t.Errorf("%s: PUT = %d, want %d: %s", tc.name, w.Code, tc.want, w.Body.String())
		}
	}
	if got := h.settings.GetThemeColor(); got != "teal" {
		t.Errorf("a refused PUT changed the theme color to %q", got)
	}
	if n := h.publishedPublicSettings(); n != 0 {
		t.Errorf("refused PUTs published %d events", n)
	}
}

// TestMySettings_OwnAccountOnly checks each account reads and writes only its
// own row: the id comes from the session, so nothing a caller sends can name
// another account. It also checks an account that has chosen nothing follows
// the Quark, and that an override publishes no event.
func TestMySettings_OwnAccountOnly(t *testing.T) {
	h := newFeaturesHarness(t)
	for _, user := range []string{"admin", "member"} {
		w := h.do(user, http.MethodGet, "/api/v1/settings/me", "")
		if w.Code != http.StatusOK {
			t.Fatalf("GET as %s = %d: %s", user, w.Code, w.Body.String())
		}
		if got := themeColorOf(t, w.Body.Bytes()); got != "" {
			t.Errorf("%s's theme color before choosing = %q, want empty", user, got)
		}
	}

	w := h.do("member", http.MethodPut, "/api/v1/settings/me", `{"themeColor":"teal"}`)
	if w.Code != http.StatusOK || themeColorOf(t, w.Body.Bytes()) != "teal" {
		t.Fatalf("PUT as member = %d: %s", w.Code, w.Body.String())
	}
	if got := themeColorOf(t, h.do("member", http.MethodGet, "/api/v1/settings/me", "").Body.Bytes()); got != "teal" {
		t.Errorf("member's theme color = %q, want teal", got)
	}
	if got := themeColorOf(t, h.do("admin", http.MethodGet, "/api/v1/settings/me", "").Body.Bytes()); got != "" {
		t.Errorf("admin reads %q after the member chose; want their own, empty", got)
	}

	// A caller cannot aim a write at another account: an id in the query is
	// ignored and one in the body is an unknown field.
	adminID, memberID := h.userID(t, "admin"), h.userID(t, "member")
	target := "/api/v1/settings/me?userId=" + memberID + "&user_id=" + memberID
	if w := h.do("admin", http.MethodPut, target, `{"themeColor":"#112233"}`); w.Code != http.StatusOK {
		t.Fatalf("PUT as admin = %d: %s", w.Code, w.Body.String())
	}
	if w := h.do("admin", http.MethodPut, "/api/v1/settings/me", `{"themeColor":"red","userId":`+memberID+`}`); w.Code != http.StatusBadRequest {
		t.Errorf("PUT naming another account in the body = %d, want 400", w.Code)
	}
	if got := themeColorOf(t, h.do("member", http.MethodGet, "/api/v1/settings/me", "").Body.Bytes()); got != "teal" {
		t.Errorf("member's theme color after the admin's writes = %q, want teal", got)
	}
	if got := themeColorOf(t, h.do("admin", http.MethodGet, target, "").Body.Bytes()); got != "#112233" {
		t.Errorf("admin's theme color = %q, want #112233", got)
	}

	if got := h.userSettings(t); got != adminID+":#112233 "+memberID+":teal" {
		t.Errorf("user_settings holds %q; want #112233 for %s and teal for %s", got, adminID, memberID)
	}
	if n := h.publishedPublicSettings(); n != 0 {
		t.Errorf("user overrides published %d public_settings_changed events; want none", n)
	}
}

// TestMySettings_Refusals checks a caller with no session is a 401, and that
// an unknown field, a malformed theme color and an oversized body are each a 400
// that stores nothing.
func TestMySettings_Refusals(t *testing.T) {
	h := newFeaturesHarness(t)
	for _, method := range []string{http.MethodGet, http.MethodPut} {
		if w := h.do("", method, "/api/v1/settings/me", `{"themeColor":"teal"}`); w.Code != http.StatusUnauthorized {
			t.Errorf("%s with no session = %d, want 401", method, w.Code)
		}
	}
	for name, body := range map[string]string{
		"unknown field":   `{"themeColor":"teal","theme":"dark"}`,
		"uppercase color": `{"themeColor":"#0EA5E9"}`,
		"css color":       `{"themeColor":"rgb(1,2,3)"}`,
		"not a string":    `{"themeColor":7}`,
		"not JSON":        `themeColor=teal`,
		"empty":           ``,
		"oversized":       `{"themeColor":"` + strings.Repeat("a", int(usersettingsutil.MaxRequestBytes)) + `"}`,
	} {
		if w := h.do("member", http.MethodPut, "/api/v1/settings/me", body); w.Code != http.StatusBadRequest {
			t.Errorf("%s: PUT = %d, want 400: %s", name, w.Code, w.Body.String())
		}
	}
	if got := h.userSettings(t); got != "" {
		t.Errorf("a refused PUT stored %q", got)
	}
}
