package db_test

import (
	"os"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
)

// TestMigration104_UpgradeKeepsEveryAccountsApps runs migration 104 over
// accounts as an upgrade finds them (#5132): one holding every app follows
// the default, and the others, with fewer or none, keep their own grants.
func TestMigration104_UpgradeKeepsEveryAccountsApps(t *testing.T) {
	database := dbtest.NewDB(t)
	run := func(file string) {
		t.Helper()
		body, err := os.ReadFile("migrations/" + file)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := database.Db.Exec(string(body)); err != nil {
			t.Fatalf("%s: %v", file, err)
		}
	}
	run("104_user_apps_customized.down.sql")
	for _, stmt := range []string{
		`INSERT INTO users (id, username, password_hash, recovery_phrase_hash) VALUES (1, 'all', 'p', 'r'), (2, 'some', 'p', 'r'), (3, 'none', 'p', 'r')`,
		`INSERT INTO user_app_grants (user_id, app_id)
			SELECT 1, a FROM unnest(ARRAY['files', 'photos', 'calendar', 'docs', 'sheets', 'slides', 'books', 'chat', 'vault']) AS a`,
		`INSERT INTO user_app_grants (user_id, app_id) VALUES (2, 'files'), (2, 'chat')`,
	} {
		if _, err := database.Db.Exec(stmt); err != nil {
			t.Fatalf("%s: %v", stmt, err)
		}
	}
	run("104_user_apps_customized.up.sql")

	want := map[string]bool{"all": false, "some": true, "none": true}
	for username, customized := range want {
		var got bool
		if err := database.Db.QueryRow(`SELECT apps_customized FROM users WHERE username = $1`, username).Scan(&got); err != nil {
			t.Fatal(err)
		}
		if got != customized {
			t.Errorf("%s apps_customized = %v, want %v", username, got, customized)
		}
	}
	var grants int
	if err := database.Db.QueryRow(`SELECT COUNT(*) FROM user_app_grants`).Scan(&grants); err != nil || grants != 11 {
		t.Errorf("grants = %d, %v; want 11, untouched", grants, err)
	}
}
