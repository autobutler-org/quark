package settings_test

import (
	"encoding/json"
	"net/http"
	"testing"
)

// TestNetworkDrive_OffUntilAnAdminTurnsItOn checks that the WebDAV network
// drive (#5438) starts off, that only the admin router changes it, and that a
// body which does not say which is refused.
func TestNetworkDrive_OffUntilAnAdminTurnsItOn(t *testing.T) {
	const path = "/api/v0/settings/network-drive"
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
