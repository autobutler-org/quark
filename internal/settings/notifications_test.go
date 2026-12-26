package settings_test

import (
	"encoding/json"
	"net/http"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

func TestSettingsMe_FeedNotificationsAndQuietHours(t *testing.T) {
	h := newFeaturesHarness(t)

	body := `{"disabledNotifications":["feed_new_entries"],"notificationQuietHours":{"enabled":true,"startMinute":1320,"endMinute":420,"utcOffsetMinutes":-300}}`
	w := h.do("member", http.MethodPut, "/api/v1/settings/me", body)
	if w.Code != http.StatusOK {
		t.Fatalf("PUT /settings/me = %d: %s", w.Code, w.Body.String())
	}

	w = h.do("member", http.MethodGet, "/api/v1/settings/me", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /settings/me = %d: %s", w.Code, w.Body.String())
	}
	var got usersettingsutil.Settings
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	if len(got.DisabledNotifications) != 1 || got.DisabledNotifications[0] != usersettingsutil.NotificationTypeFeedNewEntries {
		t.Fatalf("DisabledNotifications = %v", got.DisabledNotifications)
	}
	if got.NotificationQuietHours == nil || !got.NotificationQuietHours.Enabled ||
		got.NotificationQuietHours.StartMinute != 1320 || got.NotificationQuietHours.EndMinute != 420 ||
		got.NotificationQuietHours.UTCOffsetMinutes != -300 {
		t.Fatalf("NotificationQuietHours = %+v", got.NotificationQuietHours)
	}

	for _, bad := range []string{
		`{"notificationQuietHours":{"enabled":true,"startMinute":60,"endMinute":60}}`,
		`{"notificationQuietHours":{"enabled":true,"startMinute":1440,"endMinute":60}}`,
		`{"notificationQuietHours":{"enabled":true,"startMinute":60,"endMinute":120,"utcOffsetMinutes":900}}`,
	} {
		if w := h.do("member", http.MethodPut, "/api/v1/settings/me", bad); w.Code != http.StatusBadRequest {
			t.Errorf("PUT %s = %d, want 400: %s", bad, w.Code, w.Body.String())
		}
	}
}
