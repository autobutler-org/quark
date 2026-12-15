package usersettingsutil_test

import (
	"context"
	"errors"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

func TestNotificationTypes_IncludesFeedNewEntries(t *testing.T) {
	if !slices.Contains(usersettingsutil.NotificationTypes(), usersettingsutil.NotificationTypeFeedNewEntries) {
		t.Fatalf("NotificationTypes() = %v, missing feed_new_entries", usersettingsutil.NotificationTypes())
	}
	if !usersettingsutil.NotificationTypeFeedNewEntries.Valid() {
		t.Fatal("NotificationTypeFeedNewEntries should be Valid")
	}
}

func TestDecode_QuietHours(t *testing.T) {
	for _, tc := range []struct {
		name, body string
		want       *usersettingsutil.QuietHours
		valid      bool
	}{
		{"unset", `{}`, nil, true},
		{
			"overnight window",
			`{"notificationQuietHours":{"enabled":true,"startMinute":1320,"endMinute":420,"utcOffsetMinutes":-300}}`,
			&usersettingsutil.QuietHours{Enabled: true, StartMinute: 1320, EndMinute: 420, UTCOffsetMinutes: -300},
			true,
		},
		{
			"same-day window",
			`{"notificationQuietHours":{"enabled":true,"startMinute":540,"endMinute":1020,"utcOffsetMinutes":60}}`,
			&usersettingsutil.QuietHours{Enabled: true, StartMinute: 540, EndMinute: 1020, UTCOffsetMinutes: 60},
			true,
		},
		{
			"disabled zero value",
			`{"notificationQuietHours":{"enabled":false}}`,
			&usersettingsutil.QuietHours{},
			true,
		},
		{"negative startMinute", `{"notificationQuietHours":{"enabled":true,"startMinute":-1,"endMinute":420}}`, nil, false},
		{"startMinute too high", `{"notificationQuietHours":{"enabled":true,"startMinute":1440,"endMinute":420}}`, nil, false},
		{"negative endMinute", `{"notificationQuietHours":{"enabled":true,"startMinute":60,"endMinute":-1}}`, nil, false},
		{"endMinute too high", `{"notificationQuietHours":{"enabled":true,"startMinute":60,"endMinute":1440}}`, nil, false},
		{"utcOffset below min", `{"notificationQuietHours":{"enabled":true,"startMinute":60,"endMinute":120,"utcOffsetMinutes":-721}}`, nil, false},
		{"utcOffset above max", `{"notificationQuietHours":{"enabled":true,"startMinute":60,"endMinute":120,"utcOffsetMinutes":841}}`, nil, false},
		{"equal start and end when enabled", `{"notificationQuietHours":{"enabled":true,"startMinute":60,"endMinute":60}}`, nil, false},
		{"unknown field", `{"notificationQuietHours":{"enabled":true,"startMinute":60,"endMinute":120,"bogus":1}}`, nil, false},
	} {
		got, err := usersettingsutil.Decode(strings.NewReader(tc.body))
		if !tc.valid {
			if !errors.Is(err, usersettingsutil.ErrInvalid) {
				t.Errorf("%s: Decode = %+v, %v; want ErrInvalid", tc.name, got, err)
			}
			continue
		}
		if err != nil {
			t.Errorf("%s: Decode: %v", tc.name, err)
			continue
		}
		if (got.NotificationQuietHours == nil) != (tc.want == nil) ||
			(got.NotificationQuietHours != nil && *got.NotificationQuietHours != *tc.want) {
			t.Errorf("%s: NotificationQuietHours = %+v, want %+v", tc.name, got.NotificationQuietHours, tc.want)
		}
	}
}

func TestQuietHours_IsQuiet(t *testing.T) {
	var nilQH *usersettingsutil.QuietHours
	if nilQH.IsQuiet(time.Date(2026, 6, 15, 23, 0, 0, 0, time.UTC)) {
		t.Fatal("nil QuietHours must never be quiet")
	}

	disabled := &usersettingsutil.QuietHours{Enabled: false, StartMinute: 1320, EndMinute: 420}
	if disabled.IsQuiet(time.Date(2026, 6, 15, 23, 0, 0, 0, time.UTC)) {
		t.Fatal("disabled QuietHours must never be quiet")
	}

	// Overnight window: 22:00 (1320) -> 07:00 (420) in UTC-5 (-300 min).
	overnight := &usersettingsutil.QuietHours{
		Enabled:          true,
		StartMinute:      22 * 60,
		EndMinute:        7 * 60,
		UTCOffsetMinutes: -300,
	}
	for _, tc := range []struct {
		name string
		utc  time.Time
		want bool
	}{
		{"21:59 local", time.Date(2026, 6, 16, 2, 59, 0, 0, time.UTC), false},
		{"22:00 local start inclusive", time.Date(2026, 6, 16, 3, 0, 0, 0, time.UTC), true},
		{"00:30 local midnight", time.Date(2026, 6, 16, 5, 30, 0, 0, time.UTC), true},
		{"06:59 local", time.Date(2026, 6, 16, 11, 59, 0, 0, time.UTC), true},
		{"07:00 local end exclusive", time.Date(2026, 6, 16, 12, 0, 0, 0, time.UTC), false},
		{"14:00 local", time.Date(2026, 6, 16, 19, 0, 0, 0, time.UTC), false},
	} {
		if got := overnight.IsQuiet(tc.utc); got != tc.want {
			t.Errorf("overnight %s: IsQuiet = %v, want %v", tc.name, got, tc.want)
		}
	}

	// Same-day window: 09:00 (540) -> 17:00 (1020) in UTC+5:30 (+330 min).
	sameDay := &usersettingsutil.QuietHours{
		Enabled:          true,
		StartMinute:      9 * 60,
		EndMinute:        17 * 60,
		UTCOffsetMinutes: 330,
	}
	for _, tc := range []struct {
		name string
		utc  time.Time
		want bool
	}{
		{"08:59 local", time.Date(2026, 6, 15, 3, 29, 0, 0, time.UTC), false},
		{"09:00 local start inclusive", time.Date(2026, 6, 15, 3, 30, 0, 0, time.UTC), true},
		{"13:00 local", time.Date(2026, 6, 15, 7, 30, 0, 0, time.UTC), true},
		{"17:00 local end exclusive", time.Date(2026, 6, 15, 11, 30, 0, 0, time.UTC), false},
	} {
		if got := sameDay.IsQuiet(tc.utc); got != tc.want {
			t.Errorf("sameDay %s: IsQuiet = %v, want %v", tc.name, got, tc.want)
		}
	}
}

func TestQuietHoursAndFeedMute_RoundTrip(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	id := addUser(t, queries, "alice")
	want := usersettingsutil.Settings{
		DisabledNotifications: []usersettingsutil.NotificationType{usersettingsutil.NotificationTypeFeedNewEntries},
		NotificationQuietHours: &usersettingsutil.QuietHours{
			Enabled:          true,
			StartMinute:      22 * 60,
			EndMinute:        7 * 60,
			UTCOffsetMinutes: -480,
		},
	}
	if _, err := usersettingsutil.Save(context.Background(), usersettingsutil.SaveParams{
		Queries:  queries,
		UserID:   id,
		Settings: want,
	}); err != nil {
		t.Fatal(err)
	}
	loaded, err := usersettingsutil.Load(context.Background(), usersettingsutil.LoadParams{
		Queries: queries,
		UserID:  id,
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(loaded.Settings.DisabledNotifications) != 1 ||
		loaded.Settings.DisabledNotifications[0] != usersettingsutil.NotificationTypeFeedNewEntries {
		t.Fatalf("DisabledNotifications = %v", loaded.Settings.DisabledNotifications)
	}
	if loaded.Settings.NotificationQuietHours == nil || *loaded.Settings.NotificationQuietHours != *want.NotificationQuietHours {
		t.Fatalf("NotificationQuietHours = %+v, want %+v", loaded.Settings.NotificationQuietHours, want.NotificationQuietHours)
	}
}
