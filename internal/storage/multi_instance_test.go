package storage_test

import (
	"encoding/json"
	"net/http"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/storage"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

func TestStorage_MultiInstanceRefusesHardwareMutations(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	if err := storageutil.SetupFilesDir(); err != nil {
		t.Fatalf("SetupFilesDir: %v", err)
	}
	svc := storageutil.NewStorageService(storageutil.NewSingleRootDetector())
	t.Cleanup(svc.WaitForProbes)

	deps := storage.Deps{
		Storage:       svc,
		MultiInstance: true,
	}
	engine := testkit.NewTestEngine(
		testkit.WithRouter(storage.NewRouter(deps)),
		testkit.WithRouter(storage.NewAdminRouter(deps)),
	)

	w := testkit.DoJSON(engine, http.MethodGet, "/api/v1/storage/devices/status", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /storage/devices/status = %d: %s", w.Code, w.Body.String())
	}
	var status map[string]any
	if err := json.Unmarshal(w.Body.Bytes(), &status); err != nil {
		t.Fatal(err)
	}
	if status["multiInstance"] != true {
		t.Errorf("multiInstance = %v, want true", status["multiInstance"])
	}

	for _, tc := range []struct{ method, path, body string }{
		{http.MethodPost, "/api/v1/storage/devices/usb/SN123", ``},
		{http.MethodDelete, "/api/v1/storage/devices/usb/SN123", ``},
		{http.MethodPut, "/api/v1/storage/devices/role", `{"serial":"SN123","role":"snapshot-backup","username":"admin","password":"x"}`},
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
