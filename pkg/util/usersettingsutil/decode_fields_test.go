package usersettingsutil_test

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

// TestDecode_ChatAlerts: Do Not Disturb and a list of distinct positive
// channel ids are kept; any other list is ErrInvalid (#2427).
func TestDecode_ChatAlerts(t *testing.T) {
	s, err := usersettingsutil.Decode(strings.NewReader(`{"chatDoNotDisturb":true,"mutedChatChannels":[3,7],"mentionsOnlyChatChannels":[5]}`))
	if err != nil {
		t.Fatal(err)
	}
	if !s.ChatDoNotDisturb {
		t.Error("ChatDoNotDisturb = false, want true")
	}
	if !slices.Equal(s.MutedChatChannels, []int64{3, 7}) {
		t.Errorf("MutedChatChannels = %v, want [3 7]", s.MutedChatChannels)
	}

	if !slices.Equal(s.MentionsOnlyChatChannels, []int64{5}) {
		t.Errorf("MentionsOnlyChatChannels = %v, want [5]", s.MentionsOnlyChatChannels)
	}

	for name, body := range map[string]string{
		"zero":     `{"mutedChatChannels":[0]}`,
		"negative": `{"mutedChatChannels":[-2]}`,
		"repeated": `{"mutedChatChannels":[4,4]}`,
		"not ids":  `{"mutedChatChannels":["family"]}`,

		"mentions-only zero":     `{"mentionsOnlyChatChannels":[0]}`,
		"mentions-only repeated": `{"mentionsOnlyChatChannels":[4,4]}`,
	} {
		if _, err := usersettingsutil.Decode(strings.NewReader(body)); !errors.Is(err, usersettingsutil.ErrInvalid) {
			t.Errorf("%s: err = %v, want ErrInvalid", name, err)
		}
	}

	many := make([]int64, usersettingsutil.MaxMutedChatChannels+1)
	for i := range many {
		many[i] = int64(i + 1)
	}
	if err := (usersettingsutil.Settings{MutedChatChannels: many}).Validate(); !errors.Is(err, usersettingsutil.ErrInvalid) {
		t.Errorf("too many: err = %v, want ErrInvalid", err)
	}
}

// TestPushesChatChannel: a push goes out only for a channel at the default
// level, since the Quark cannot tell whether a message mentions anyone (#5629).
func TestPushesChatChannel(t *testing.T) {
	s := usersettingsutil.Settings{MutedChatChannels: []int64{1}, MentionsOnlyChatChannels: []int64{2}}
	for id, want := range map[int64]bool{1: false, 2: false, 3: true} {
		if got := s.PushesChatChannel(id); got != want {
			t.Errorf("PushesChatChannel(%d) = %v, want %v", id, got, want)
		}
	}
	s.ChatDoNotDisturb = true
	if s.PushesChatChannel(3) {
		t.Error("PushesChatChannel(3) = true with Do Not Disturb on")
	}
}

// TestCopy_LeavesOutChatAlerts checks a new account does not start silenced
// because the admin it was started from is (#2427).
func TestCopy_LeavesOutChatAlerts(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	admin, member := addUser(t, queries, "admin"), addUser(t, queries, "member")
	save(t, queries, admin, usersettingsutil.Settings{ThemeMode: ptr("dark"), ChatDoNotDisturb: true, MutedChatChannels: []int64{1}, MentionsOnlyChatChannels: []int64{2}, ChatAlertsHideNames: true})
	if !copySettings(t, queries, admin, member) {
		t.Fatal("Copy reported nothing copied")
	}
	if got, want := load(t, queries, member), (usersettingsutil.Settings{ThemeMode: ptr("dark")}); !reflect.DeepEqual(got, want) {
		t.Errorf("copied settings = %+v, want %+v", got, want)
	}
}

// TestResolveDownloadStrip checks who decides what a download strips: the
// request when it chooses, the account when the copy is leaving, and nobody
// (the stored bytes) otherwise.
func TestResolveDownloadStrip(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	fresh := addUser(t, queries, "fresh")
	keeps := addUser(t, queries, "keeps")
	save(t, queries, keeps, usersettingsutil.Settings{RemoveDownloadLocation: ptr(false), RemoveDownloadCamera: ptr(true)})

	for _, tc := range []struct {
		name          string
		user          int64
		location, cam string
		leaving       bool
		want          usersettingsutil.StripOptions
	}{
		{name: "an account that never chose removes location when leaving", user: fresh, leaving: true, want: usersettingsutil.StripOptions{Location: true}},
		{name: "the app reading a file strips nothing", user: fresh, want: usersettingsutil.StripOptions{}},
		{name: "the account's choice stands in when leaving", user: keeps, leaving: true, want: usersettingsutil.StripOptions{Camera: true}},
		{name: "the request overrides the account", user: keeps, location: "true", cam: "false", leaving: true, want: usersettingsutil.StripOptions{Location: true}},
		{name: "the request alone decides outside a leaving copy", user: fresh, location: "true", want: usersettingsutil.StripOptions{Location: true}},
		{name: "one choice in the request, the other from the account", user: keeps, location: "true", leaving: true, want: usersettingsutil.StripOptions{Location: true, Camera: true}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got, err := usersettingsutil.ResolveDownloadStrip(usersettingsutil.ResolveDownloadStripParams{
				Ctx: context.Background(), Queries: queries, UserID: tc.user,
				StripLocation: tc.location, StripCamera: tc.cam, Leaving: tc.leaving,
			})
			if err != nil {
				t.Fatal(err)
			}
			if got.Options != tc.want {
				t.Errorf("got %+v, want %+v", got.Options, tc.want)
			}
		})
	}

	_, err := usersettingsutil.ResolveDownloadStrip(usersettingsutil.ResolveDownloadStripParams{
		Ctx: context.Background(), Queries: queries, UserID: fresh, StripLocation: "1",
	})
	if !errors.Is(err, usersettingsutil.ErrInvalid) {
		t.Errorf("stripLocation=1: err = %v, want ErrInvalid", err)
	}
}

// TestDecode_DrawerOrder: a list of distinct app names is kept, one this
// Quark does not know included; anything else is ErrInvalid (#5264).
func TestDecode_DrawerOrder(t *testing.T) {
	s, err := usersettingsutil.Decode(strings.NewReader(`{"drawerOrder":["music","files","new-app"]}`))
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(s.DrawerOrder, []string{"music", "files", "new-app"}) {
		t.Errorf("DrawerOrder = %v, want [music files new-app]", s.DrawerOrder)
	}

	tooMany := make([]string, usersettingsutil.MaxDrawerOrder+1)
	for i := range tooMany {
		tooMany[i] = fmt.Sprintf("%q", fmt.Sprintf("app%d", i))
	}
	for name, body := range map[string]string{
		"empty name": `{"drawerOrder":[""]}`,
		"not a name": `{"drawerOrder":["Files & more"]}`,
		"too long":   `{"drawerOrder":["` + strings.Repeat("a", 33) + `"]}`,
		"repeated":   `{"drawerOrder":["files","files"]}`,
		"not names":  `{"drawerOrder":[1]}`,
		"too many":   `{"drawerOrder":[` + strings.Join(tooMany, ",") + `]}`,
	} {
		if _, err := usersettingsutil.Decode(strings.NewReader(body)); !errors.Is(err, usersettingsutil.ErrInvalid) {
			t.Errorf("%s: err = %v, want ErrInvalid", name, err)
		}
	}
}

// TestDecode_HiddenCalendars: a list of distinct positive calendar ids is
// kept; anything else is ErrInvalid (#4885).
func TestDecode_HiddenCalendars(t *testing.T) {
	s, err := usersettingsutil.Decode(strings.NewReader(`{"hiddenCalendars":[3,7]}`))
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(s.HiddenCalendars, []int64{3, 7}) {
		t.Errorf("HiddenCalendars = %v, want [3 7]", s.HiddenCalendars)
	}

	for name, body := range map[string]string{
		"zero":     `{"hiddenCalendars":[0]}`,
		"negative": `{"hiddenCalendars":[-2]}`,
		"repeated": `{"hiddenCalendars":[4,4]}`,
		"not ids":  `{"hiddenCalendars":["school"]}`,
	} {
		if _, err := usersettingsutil.Decode(strings.NewReader(body)); !errors.Is(err, usersettingsutil.ErrInvalid) {
			t.Errorf("%s: err = %v, want ErrInvalid", name, err)
		}
	}

	many := make([]int64, usersettingsutil.MaxHiddenCalendars+1)
	for i := range many {
		many[i] = int64(i + 1)
	}
	if err := (usersettingsutil.Settings{HiddenCalendars: many}).Validate(); !errors.Is(err, usersettingsutil.ErrInvalid) {
		t.Errorf("too many: err = %v, want ErrInvalid", err)
	}
}

// TestDecode_NewEventReminders: each kind of event takes its own listed
// reminders or none; anything else is ErrInvalid (#4850).
func TestDecode_NewEventReminders(t *testing.T) {
	s, err := usersettingsutil.Decode(strings.NewReader(`{"newEventReminders":{"timed":15,"allDay":-540}}`))
	if err != nil {
		t.Fatal(err)
	}
	if r := s.NewEventReminders; r == nil || r.Timed == nil || *r.Timed != 15 || r.AllDay == nil || *r.AllDay != -540 {
		t.Errorf("NewEventReminders = %+v, want timed 15 and all-day -540", r)
	}

	none, err := usersettingsutil.Decode(strings.NewReader(`{"newEventReminders":{"timed":null,"allDay":null}}`))
	if err != nil {
		t.Fatal(err)
	}
	if r := none.NewEventReminders; r == nil || r.Timed != nil || r.AllDay != nil {
		t.Errorf("NewEventReminders = %+v, want chosen with no reminders", r)
	}

	unset, err := usersettingsutil.Decode(strings.NewReader(`{}`))
	if err != nil {
		t.Fatal(err)
	}
	if unset.NewEventReminders != nil {
		t.Errorf("NewEventReminders = %+v, want never chosen", unset.NewEventReminders)
	}

	for name, body := range map[string]string{
		"timed off the list":           `{"newEventReminders":{"timed":30,"allDay":null}}`,
		"timed negative":               `{"newEventReminders":{"timed":-540,"allDay":null}}`,
		"all-day off the list":         `{"newEventReminders":{"timed":60,"allDay":900}}`,
		"all-day given a timed choice": `{"newEventReminders":{"timed":60,"allDay":60}}`,
		"unknown field":                `{"newEventReminders":{"timed":60,"later":true}}`,
		"not minutes":                  `{"newEventReminders":{"timed":"1h"}}`,
	} {
		if _, err := usersettingsutil.Decode(strings.NewReader(body)); !errors.Is(err, usersettingsutil.ErrInvalid) {
			t.Errorf("%s: err = %v, want ErrInvalid", name, err)
		}
	}
}

func TestDecode_Subtitles(t *testing.T) {
	for _, tc := range []struct {
		name, body string
		want       *usersettingsutil.Subtitles
		valid      bool
	}{
		{"never chosen", `{}`, nil, true},
		{"off with a look", `{"subtitles":{"size":"large","color":"yellow","edge":"box"}}`,
			&usersettingsutil.Subtitles{Size: "large", Color: "yellow", Edge: "box"}, true},
		{"a language", `{"subtitles":{"language":"pt-br"}}`, &usersettingsutil.Subtitles{Language: "pt-br"}, true},
		{"untagged", `{"subtitles":{"language":"und"}}`, &usersettingsutil.Subtitles{Language: "und"}, true},
		{"uppercase language", `{"subtitles":{"language":"EN"}}`, nil, false},
		{"language with a dot", `{"subtitles":{"language":"en.forced"}}`, nil, false},
		{"long language", `{"subtitles":{"language":"` + strings.Repeat("a", 36) + `"}}`, nil, false},
		{"unknown size", `{"subtitles":{"size":"huge"}}`, nil, false},
		{"unknown color", `{"subtitles":{"color":"red"}}`, nil, false},
		{"unknown edge", `{"subtitles":{"edge":"shadow"}}`, nil, false},
		{"unknown field", `{"subtitles":{"font":"serif"}}`, nil, false},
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
		if (got.Subtitles == nil) != (tc.want == nil) || (got.Subtitles != nil && *got.Subtitles != *tc.want) {
			t.Errorf("%s: Subtitles = %+v, want %+v", tc.name, got.Subtitles, tc.want)
		}
	}
}

// TestDecode_TripHomeAndOverrides: a home on the globe with a sane radius and
// overrides keyed by day are kept; anything else is ErrInvalid (#4187).
func TestDecode_TripHomeAndOverrides(t *testing.T) {
	ok := `{"tripHome":{"lat":55.95,"lon":-3.19,"radiusKm":50},"tripOverrides":{"2025-06-12":{"name":"Lisbon","hidden":true}}}`
	s, err := usersettingsutil.Decode(strings.NewReader(ok))
	if err != nil {
		t.Fatal(err)
	}
	if s.TripHome == nil || s.TripHome.RadiusKm != 50 || s.TripOverrides["2025-06-12"].Name != "Lisbon" {
		t.Errorf("decoded = %+v", s)
	}

	many := map[string]usersettingsutil.TripOverride{}
	for i := range usersettingsutil.MaxTripOverrides + 1 {
		many[fmt.Sprintf("%04d-01-01", 1000+i)] = usersettingsutil.TripOverride{Hidden: true}
	}
	for name, body := range map[string]string{
		"latitude off the globe": `{"tripHome":{"lat":91,"lon":0,"radiusKm":50}}`,
		"zero radius":            `{"tripHome":{"lat":1,"lon":1,"radiusKm":0}}`,
		"radius too wide":        `{"tripHome":{"lat":1,"lon":1,"radiusKm":2001}}`,
		"id not a day":           `{"tripOverrides":{"lisbon":{"hidden":true}}}`,
		"name too long":          `{"tripOverrides":{"2025-06-12":{"name":"` + strings.Repeat("a", usersettingsutil.MaxTripNameBytes+1) + `"}}}`,
		"control character":      `{"tripOverrides":{"2025-06-12":{"name":"a\nb"}}}`,
	} {
		if _, err := usersettingsutil.Decode(strings.NewReader(body)); !errors.Is(err, usersettingsutil.ErrInvalid) {
			t.Errorf("%s: err = %v, want ErrInvalid", name, err)
		}
	}
	if err := (usersettingsutil.Settings{TripOverrides: many}).Validate(); !errors.Is(err, usersettingsutil.ErrInvalid) {
		t.Errorf("too many overrides: err = %v, want ErrInvalid", err)
	}
}

// TestResolvePhotoMap checks an account's own choice wins over the Quark's
// default, and that a tile source it may not use or cannot use is the
// Quark's own.
func TestResolvePhotoMap(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	queries := dbtest.NewDB(t).Queries
	settings := settingsutil.NewStore(queries)
	fresh := addUser(t, queries, "fresh")
	off := addUser(t, queries, "off")
	osm := addUser(t, queries, "osm")
	custom := addUser(t, queries, "custom")
	blank := addUser(t, queries, "blank")
	save(t, queries, off, usersettingsutil.Settings{PhotoMapEnabled: ptr(false)})
	save(t, queries, osm, usersettingsutil.Settings{PhotoMapEnabled: ptr(true), PhotoMapTiles: ptr("openStreetMap")})
	save(t, queries, custom, usersettingsutil.Settings{PhotoMapTiles: ptr("custom"), PhotoMapCustomTileURL: ptr("https://tiles.example/{z}/{x}/{y}.png")})
	save(t, queries, blank, usersettingsutil.Settings{PhotoMapTiles: ptr("custom"), PhotoMapCustomTileURL: ptr("")})

	resolve := func(user int64) usersettingsutil.ResolvePhotoMapResult {
		t.Helper()
		got, err := usersettingsutil.ResolvePhotoMap(usersettingsutil.ResolvePhotoMapParams{Ctx: context.Background(), Queries: queries, UserID: user})
		if err != nil {
			t.Fatal(err)
		}
		return got
	}
	check := func(name string, user int64, enabled bool, tiles string) {
		t.Helper()
		if got := resolve(user); got.Enabled != enabled || got.Tiles != tiles {
			t.Errorf("%s: got enabled=%v tiles=%q, want %v %q", name, got.Enabled, got.Tiles, enabled, tiles)
		}
	}

	check("never chose, default on", fresh, true, "quark")
	check("turned off", off, false, "quark")
	check("OpenStreetMap allowed", osm, true, "openStreetMap")
	check("custom server", custom, true, "custom")
	check("custom with no URL", blank, true, "quark")

	if err := settings.SetPhotoMapDefaults(settingsutil.PhotoMapDefaults{Enabled: false, OpenStreetMapAllowed: false}); err != nil {
		t.Fatal(err)
	}
	check("never chose, default off", fresh, false, "quark")
	check("own choice beats the default", osm, true, "quark")
	check("custom is not OpenStreetMap", custom, false, "custom")
}

// TestResolvePhotoMap_InvalidStoredCustomTileURL checks an invalid stored
// custom tile URL is cleared on read and falls back to the Quark's own tiles.
func TestResolvePhotoMap_InvalidStoredCustomTileURL(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	queries := dbtest.NewDB(t).Queries

	for _, tc := range []struct {
		name  string
		tiles string
		url   string
	}{
		{"javascript scheme", usersettingsutil.PhotoMapTilesCustom, "javascript:{z}{x}{y}"},
		{"missing y placeholder", usersettingsutil.PhotoMapTilesCustom, "https://tiles.example/{z}/{x}.png"},
		{"empty hostname with port", usersettingsutil.PhotoMapTilesCustom, "https://:8080/{z}/{x}/{y}.png"},
		{"invalid URL with quark tiles", usersettingsutil.PhotoMapTilesQuark, "javascript:{z}{x}{y}"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			user := addUser(t, queries, tc.name)
			raw, err := json.Marshal(usersettingsutil.Settings{
				PhotoMapTiles:         ptr(tc.tiles),
				PhotoMapCustomTileURL: ptr(tc.url),
			})
			if err != nil {
				t.Fatal(err)
			}
			if err := queries.SetUserSettings(context.Background(), db.SetUserSettingsParams{
				UserID:   user,
				Settings: string(raw),
			}); err != nil {
				t.Fatal(err)
			}
			got, err := usersettingsutil.ResolvePhotoMap(usersettingsutil.ResolvePhotoMapParams{
				Ctx:     context.Background(),
				Queries: queries,
				UserID:  user,
			})
			if err != nil {
				t.Fatal(err)
			}
			if got.Tiles != usersettingsutil.PhotoMapTilesQuark || got.CustomTileURL != "" {
				t.Errorf("got tiles=%q customTileURL=%q, want %q and empty", got.Tiles, got.CustomTileURL, usersettingsutil.PhotoMapTilesQuark)
			}
		})
	}
}

// TestPhotoMapSettings_Validate checks the tile source and URL are refused
// unless well-formed.
func TestPhotoMapSettings_Validate(t *testing.T) {
	const (
		prefix = "https://tiles.example/"
		suffix = "/{z}/{x}/{y}.png"
	)
	atLimit := prefix + strings.Repeat("a", usersettingsutil.MaxPhotoMapCustomTileURLBytes-len(prefix)-len(suffix)) + suffix
	overLimit := atLimit + "a"

	for _, tc := range []struct {
		name string
		s    usersettingsutil.Settings
		ok   bool
	}{
		{"every source", usersettingsutil.Settings{PhotoMapTiles: ptr("quark")}, true},
		{"unknown source", usersettingsutil.Settings{PhotoMapTiles: ptr("bing")}, false},
		{"empty URL", usersettingsutil.Settings{PhotoMapCustomTileURL: ptr("")}, true},
		{"http template", usersettingsutil.Settings{PhotoMapCustomTileURL: ptr("http://192.168.1.2:8080/{z}/{x}/{y}.png")}, true},
		{"missing y", usersettingsutil.Settings{PhotoMapCustomTileURL: ptr("https://tiles.example/{z}/{x}.png")}, false},
		{"no host", usersettingsutil.Settings{PhotoMapCustomTileURL: ptr("https:///{z}/{x}/{y}.png")}, false},
		{"empty host with port", usersettingsutil.Settings{PhotoMapCustomTileURL: ptr("https://:8080/{z}/{x}/{y}.png")}, false},
		{"empty host with bare colon", usersettingsutil.Settings{PhotoMapCustomTileURL: ptr("https://:/{z}/{x}/{y}.png")}, false},
		{"javascript", usersettingsutil.Settings{PhotoMapCustomTileURL: ptr("javascript:{z}{x}{y}")}, false},
		{"data scheme", usersettingsutil.Settings{PhotoMapCustomTileURL: ptr("data:text/plain,{z}/{x}/{y}")}, false},
		{"space in path", usersettingsutil.Settings{PhotoMapCustomTileURL: ptr("https://tiles.example/my tiles/{z}/{x}/{y}.png")}, false},
		{"space in query", usersettingsutil.Settings{PhotoMapCustomTileURL: ptr("https://tiles.example/{z}/{x}/{y}.png?q=a b")}, false},
		{"trailing space", usersettingsutil.Settings{PhotoMapCustomTileURL: ptr("https://tiles.example/{z}/{x}/{y}.png ")}, false},
		{"unicode whitespace", usersettingsutil.Settings{PhotoMapCustomTileURL: ptr("https://tiles.example/{z}/{x}/{y}.png\u00a0")}, false},
		{"ascii control", usersettingsutil.Settings{PhotoMapCustomTileURL: ptr("https://tiles.example/{z}/{x}/{y}.png\x1f")}, false},
		{"c1 control nel", usersettingsutil.Settings{PhotoMapCustomTileURL: ptr("https://tiles.example/{z}/{x}/{y}.png\u0085")}, false},
		{"c1 control dcs", usersettingsutil.Settings{PhotoMapCustomTileURL: ptr("https://tiles.example/{z}/{x}/{y}.png\u0090")}, false},
		{"exact length limit", usersettingsutil.Settings{PhotoMapCustomTileURL: ptr(atLimit)}, true},
		{"over length limit", usersettingsutil.Settings{PhotoMapCustomTileURL: ptr(overLimit)}, false},
	} {
		if err := tc.s.Validate(); (err == nil) != tc.ok {
			t.Errorf("%s: Validate() = %v, want ok=%v", tc.name, err, tc.ok)
		}
	}
}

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
