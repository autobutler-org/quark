package db_test

import (
	"context"
	"database/sql"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
)

func TestConnectToDatabaseOpensWhatTheEnvironmentNames(t *testing.T) {
	t.Run("missing URL is refused", func(t *testing.T) {
		t.Setenv(db.DatabaseURLEnv, "")
		if database, err := db.ConnectToDatabase(); err == nil || !strings.Contains(err.Error(), db.DatabaseURLEnv) {
			t.Fatalf("ConnectToDatabase() = %v, %v, want a refusal naming %s", database, err, db.DatabaseURLEnv)
		}
	})
	t.Run("postgres", func(t *testing.T) {
		databaseURL := dbtest.PostgresURL(t)
		t.Setenv(db.DatabaseURLEnv, databaseURL)
		database, err := db.ConnectToDatabase()
		if err != nil {
			t.Fatal(err)
		}
		defer database.Db.Close()
		if _, err := database.Queries.GetInstallID(context.Background()); err != nil {
			t.Errorf("GetInstallID: %v", err)
		}
	})
}

// The reset an admin asks for drops and recreates the schema in one
// transaction while keeping settings and account request history, issues a new
// install id, and leaves the open pool usable.
func TestResetDatabaseOnPostgres(t *testing.T) {
	t.Parallel()
	databaseURL := dbtest.PostgresURL(t)
	database := connectToPostgres(t, databaseURL)
	ctx := context.Background()
	q := database.Queries

	installID, err := q.GetInstallID(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := q.CreateUser(ctx, db.CreateUserParams{Username: "ada"}); err != nil {
		t.Fatal(err)
	}
	if err := q.SetSetting(ctx, db.SetSettingParams{Key: "deviceId", Value: `"abc"`}); err != nil {
		t.Fatal(err)
	}
	decided := time.Date(2026, 1, 2, 3, 4, 5, 0, time.UTC)
	for _, username := range []string{"first", "second"} {
		if err := q.AddAccountRequestDecision(ctx, db.AddAccountRequestDecisionParams{
			Username: username, Outcome: "approved", DecidedBy: "ada", DecidedAt: decided,
		}); err != nil {
			t.Fatal(err)
		}
	}

	if err := db.ResetDatabase(database); err != nil {
		t.Fatalf("ResetDatabase: %v", err)
	}

	if _, err := q.GetUserByUsername(ctx, "ada"); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("after the reset the account is still there: %v", err)
	}
	if got, err := q.GetInstallID(ctx); err != nil || got == "" || got == installID {
		t.Errorf("after the reset the install id is %q (%v), want a new one in place of %q", got, err, installID)
	}
	if got, err := q.GetSetting(ctx, "deviceId"); err != nil || got != `"abc"` {
		t.Errorf("after the reset the setting is %q (%v), want it kept", got, err)
	}
	// The history is kept, and its id sequence was moved past the kept rows:
	// AddAccountRequestDecision is ON CONFLICT DO NOTHING, so a third decision
	// handed an id a kept row holds would vanish without an error.
	if err := q.AddAccountRequestDecision(ctx, db.AddAccountRequestDecisionParams{
		Username: "third", Outcome: "denied", DecidedBy: "ada", DecidedAt: decided,
	}); err != nil {
		t.Fatal(err)
	}
	history, err := q.ListAccountRequestHistory(ctx, 10)
	if err != nil {
		t.Fatal(err)
	}
	usernames := []string{}
	for _, row := range history {
		usernames = append(usernames, row.Username)
	}
	if got := strings.Join(usernames, ","); got != "third,second,first" {
		t.Errorf("after the reset the request history is %q, want third,second,first", got)
	}
	// The seed rows came back with the schema.
	if groups, err := q.ListGroups(ctx); err != nil || len(groups) != 1 {
		t.Errorf("after the reset there are %d groups (%v), want the built-in one", len(groups), err)
	}

	// The recorded migration versions are untouched, so the next start has
	// nothing to do and finds the database it left.
	var version int
	if err := database.Db.QueryRow(`SELECT MAX(version) FROM quark_migrations`).Scan(&version); err != nil || version < 32 {
		t.Fatalf("quark_migrations max version = %d, %v", version, err)
	}
	again := connectToPostgres(t, databaseURL)
	if got, err := again.Queries.GetSetting(ctx, "deviceId"); err != nil || got != `"abc"` {
		t.Errorf("after a restart the setting is %q (%v)", got, err)
	}
}
