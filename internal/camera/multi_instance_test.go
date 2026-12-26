package camera_test

import (
	"net/http"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/camera"
	"github.com/autobutler-org/quark/internal/testkit"
)

func TestCameraCard_MultiInstanceRefused(t *testing.T) {
	engine := testkit.NewTestEngine(
		testkit.WithRouter(camera.NewAdminRouter(camera.Deps{MultiInstance: true})),
	)
	for _, tc := range []struct{ method, path, body string }{
		{http.MethodGet, "/api/v1/storage/devices/camera-card?deviceSerial=CARD1", ``},
		{http.MethodPost, "/api/v1/storage/devices/camera-card/import", `{"deviceSerial":"CARD1"}`},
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
