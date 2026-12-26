package storage_test

import (
	"encoding/json"
	"net/http"
	"testing"

	"github.com/autobutler-org/quark/internal/storage"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// On a shared host the device list says drives are not managed, with the
// reason, and every drive change is refused (#5458).
func TestStorage_SharedHostRefusesHardwareMutations(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	if err := storageutil.SetupFilesDir(); err != nil {
		t.Fatalf("SetupFilesDir: %v", err)
	}
	svc := storageutil.NewStorageService(storageutil.NewSingleRootDetector())
	t.Cleanup(svc.WaitForProbes)

	for _, tc := range []struct {
		name string
		deps storage.Deps
		want map[string]any
	}{
		{"shared host", storage.Deps{Storage: svc, SharedHost: true}, map[string]any{"available": false, "reason": "shared_host"}},
		{"multi-instance", storage.Deps{Storage: svc, MultiInstance: true}, map[string]any{"available": false, "reason": "multi_instance"}},
		{"appliance", storage.Deps{Storage: svc}, map[string]any{"available": true}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			engine := testkit.NewTestEngine(
				testkit.WithRouter(storage.NewRouter(tc.deps)),
				testkit.WithRouter(storage.NewAdminRouter(tc.deps)),
			)
			w := testkit.DoJSON(engine, http.MethodGet, "/api/v1/storage/devices/status", "")
			if w.Code != http.StatusOK {
				t.Fatalf("GET /storage/devices/status = %d: %s", w.Code, w.Body.String())
			}
			var status struct {
				MultiInstance bool           `json:"multiInstance"`
				Hardware      map[string]any `json:"hardware"`
			}
			if err := json.Unmarshal(w.Body.Bytes(), &status); err != nil {
				t.Fatal(err)
			}
			if len(status.Hardware) != len(tc.want) {
				t.Errorf("hardware = %v, want %v", status.Hardware, tc.want)
			}
			for key, want := range tc.want {
				if status.Hardware[key] != want {
					t.Errorf("hardware[%s] = %v, want %v", key, status.Hardware[key], want)
				}
			}
			if status.MultiInstance != tc.deps.MultiInstance {
				t.Errorf("multiInstance = %v, want %v", status.MultiInstance, tc.deps.MultiInstance)
			}
			if !tc.deps.SharedHost {
				return
			}
			for _, req := range []struct{ method, path, body string }{
				{http.MethodPost, "/api/v1/storage/devices/usb/SN123", ``},
				{http.MethodDelete, "/api/v1/storage/devices/usb/SN123", ``},
				{http.MethodPut, "/api/v1/storage/devices/role", `{"serial":"SN123","role":"snapshot-backup","username":"admin","password":"x"}`},
			} {
				w := testkit.DoJSON(engine, req.method, req.path, req.body)
				if w.Code != http.StatusConflict {
					t.Errorf("%s %s = %d: %s, want 409", req.method, req.path, w.Code, w.Body.String())
				}
			}
		})
	}
}
