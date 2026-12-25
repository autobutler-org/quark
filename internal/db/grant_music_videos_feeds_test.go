package db_test

import (
	"encoding/json"
	"os"
	"slices"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
)

// TestMigration126_UpgradeKeepsEveryMenu runs migration 126 over accounts, a
// stored default and invitations as an upgrade finds them (#5325): each gains
// exactly the apps it already saw through its other grants.
func TestMigration126_UpgradeKeepsEveryMenu(t *testing.T) {
	want := map[string][]string{
		`["files"]`:          {"feeds", "files", "music", "videos"},
		`["photos"]`:         {"feeds", "photos", "videos"},
		`["chat", "vault"]`:  {"chat", "feeds", "vault"},
		`[]`:                 {},
		`["files", "music"]`: {"feeds", "files", "music", "videos"},
	}
	for apps, wantApps := range want {
		t.Run(apps, func(t *testing.T) {
			database := dbtest.NewDB(t)
			exec := func(query string, args ...any) {
				t.Helper()
				if _, err := database.Db.Exec(query, args...); err != nil {
					t.Fatalf("%s: %v", query, err)
				}
			}
			run := func(file string) {
				t.Helper()
				body, err := os.ReadFile("migrations/" + file)
				if err != nil {
					t.Fatal(err)
				}
				exec(string(body))
			}
			check := func(when, query string, want []string) {
				t.Helper()
				var raw string
				if err := database.Db.QueryRow(query).Scan(&raw); err != nil {
					t.Fatalf("%s: %v", query, err)
				}
				var got []string
				if err := json.Unmarshal([]byte(raw), &got); err != nil {
					t.Fatal(err)
				}
				slices.Sort(got)
				if got = slices.Compact(got); !slices.Equal(got, want) {
					t.Errorf("%s: %s = %v, want %v", when, query, got, want)
				}
			}
			run("126_grant_music_videos_feeds.down.sql")
			exec(`INSERT INTO users (id, username, password_hash, recovery_phrase_hash) VALUES (1, 'u', 'p', 'r')`)
			exec(`INSERT INTO user_app_grants (user_id, app_id) SELECT 1, jsonb_array_elements_text($1::TEXT::JSONB)`, apps)
			exec(`INSERT INTO settings (key, value) VALUES ('default_apps', $1)`, apps)
			exec(`INSERT INTO user_invitations (code_hash, username, created_by, apps, expires_at) VALUES ('a', 'x', 1, $1, NOW()), ('b', 'y', 1, NULL, NOW())`, apps)

			sources := []string{
				`SELECT COALESCE(jsonb_agg(app_id), '[]')::TEXT FROM user_app_grants`,
				`SELECT value FROM settings WHERE key = 'default_apps'`,
				`SELECT apps FROM user_invitations WHERE code_hash = 'a'`,
			}
			run("126_grant_music_videos_feeds.up.sql")
			for _, source := range sources {
				check("up", source, wantApps)
			}
			var untouched bool
			if err := database.Db.QueryRow(`SELECT apps IS NULL FROM user_invitations WHERE code_hash = 'b'`).Scan(&untouched); err != nil || !untouched {
				t.Errorf("an invitation following the default was given its own apps (%v)", err)
			}

			run("126_grant_music_videos_feeds.down.sql")
			before := slices.DeleteFunc(slices.Clone(wantApps), func(app string) bool {
				return app == "music" || app == "videos" || app == "feeds"
			})
			for _, source := range sources {
				check("down", source, before)
			}
		})
	}
}
