package usersettingsutil_test

import (
	"context"
	"encoding/json"
	"path/filepath"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

// TestResolvePhotoMap checks an account's own choice wins over the Quark's
// default, and that a tile source it may not use or cannot use is the
// Quark's own.
func TestResolvePhotoMap(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	settingsutil.ResetForTesting(filepath.Join(t.TempDir(), "settings.json"))
	t.Cleanup(func() { settingsutil.ResetForTesting("") })
	queries := dbtest.NewDB(t).Queries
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

	if err := settingsutil.SetPhotoMapDefaults(settingsutil.PhotoMapDefaults{Enabled: false, OpenStreetMapAllowed: false}); err != nil {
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
	settingsutil.ResetForTesting(filepath.Join(t.TempDir(), "settings.json"))
	t.Cleanup(func() { settingsutil.ResetForTesting("") })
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
