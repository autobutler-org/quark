package dbtest_test

import (
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
)

// The point of running the real migrations is that tests get the real
// constraints: an orphan insert must be rejected, and a cascade must run.
func TestNewDBEnforcesForeignKeys(t *testing.T) {
	database := dbtest.NewDB(t)

	if _, err := database.Db.Exec(
		`INSERT INTO sessions (token, user_id, expires_at) VALUES ('t', 999, CURRENT_TIMESTAMP)`,
	); err == nil {
		t.Fatal("inserted a session for a user that does not exist")
	}

	if _, err := database.Db.Exec(
		`INSERT INTO users (username, password_hash, recovery_phrase_hash) VALUES ('u', 'h', 'r')`,
	); err != nil {
		t.Fatalf("insert user: %v", err)
	}
	if _, err := database.Db.Exec(
		`INSERT INTO sessions (token, user_id, expires_at)
		 SELECT 't', id, CURRENT_TIMESTAMP FROM users WHERE username = 'u'`,
	); err != nil {
		t.Fatalf("insert session: %v", err)
	}
	if _, err := database.Db.Exec(`DELETE FROM users WHERE username = 'u'`); err != nil {
		t.Fatalf("delete user: %v", err)
	}

	var sessions int
	if err := database.Db.QueryRow(`SELECT COUNT(*) FROM sessions`).Scan(&sessions); err != nil {
		t.Fatalf("count sessions: %v", err)
	}
	if sessions != 0 {
		t.Fatalf("ON DELETE CASCADE did not run: %d sessions left", sessions)
	}
}

// Tests share one server, so what one of them writes must not reach the next.
func TestNewDBIsTheTestsOwn(t *testing.T) {
	var name string
	t.Run("first", func(t *testing.T) {
		database := dbtest.NewDB(t)
		if _, err := database.Db.Exec(
			`INSERT INTO users (username, password_hash, recovery_phrase_hash) VALUES ('u', 'h', 'r')`,
		); err != nil {
			t.Fatalf("insert user: %v", err)
		}
		if err := database.Db.QueryRow(`SELECT current_database()`).Scan(&name); err != nil {
			t.Fatal(err)
		}
	})

	var users, left int
	if err := dbtest.NewDB(t).Db.QueryRow(
		`SELECT (SELECT COUNT(*) FROM users), (SELECT COUNT(*) FROM pg_database WHERE datname = $1)`, name,
	).Scan(&users, &left); err != nil {
		t.Fatal(err)
	}
	if users != 0 || left != 0 {
		t.Fatalf("found %d users of the test before, and %d databases named %s", users, left, name)
	}
}
