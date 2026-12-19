package authutil_test

import (
	"context"
	"slices"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// holdAppsLock takes the apps lock in a transaction of its own and returns
// the function that releases it (#5132).
func holdAppsLock(t *testing.T, database *db.DatabaseSqlc) (release func()) {
	t.Helper()
	tx, err := database.Db.BeginTx(context.Background(), nil)
	if err != nil {
		t.Fatal(err)
	}
	if err := db.New(tx).LockAppGrants(context.Background()); err != nil {
		t.Fatal(err)
	}
	released := false
	release = func() {
		if !released {
			released = true
			_ = tx.Rollback()
		}
	}
	t.Cleanup(release)
	return release
}

// cspell:ignore locktype objsubid datname objid

// appsLockWaiters counts the transactions waiting on this schema's apps lock.
func appsLockWaiters(t *testing.T, database *db.DatabaseSqlc) int {
	t.Helper()
	var n int
	if err := database.Db.QueryRow(`SELECT COUNT(*) FROM pg_locks
		WHERE locktype = 'advisory' AND NOT granted AND objsubid = 1
			AND database = (SELECT oid FROM pg_database WHERE datname = current_database())
			AND objid = CAST(hashtext(current_schema() || ':user_app_grants')::BIGINT & 4294967295 AS OID)`).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}

// startQueued runs write in the background and returns once it waits on the
// held apps lock behind waiting others, failing if it finishes first: a writer
// that never takes the lock. The returned channel carries its error.
func startQueued(t *testing.T, database *db.DatabaseSqlc, waiting int, write func() error) <-chan error {
	t.Helper()
	done := make(chan error, 1)
	go func() { done <- write() }()
	deadline := time.Now().Add(10 * time.Second)
	for appsLockWaiters(t, database) <= waiting {
		select {
		case err := <-done:
			t.Fatalf("finished (%v) while another transaction held the apps lock: it does not take it", err)
		default:
		}
		if time.Now().After(deadline) {
			t.Fatal("never waited on the apps lock")
		}
		time.Sleep(5 * time.Millisecond)
	}
	return done
}

func wait(t *testing.T, done <-chan error) {
	t.Helper()
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(10 * time.Second):
		t.Fatal("still waiting after the apps lock was released")
	}
}

func newAccountParams(database *db.DatabaseSqlc, username string) authutil.CreateUserParams {
	return authutil.CreateUserParams{Database: database, Files: vfstest.NewMemVFS("files"), Username: username,
		AuthKey: dbtest.AuthKey(username + "-password"), SaltSecret: dbtest.SaltSecret}
}

// TestAppWriters_TakeTheAppsLock: every writer of user_app_grants and
// users.apps_customized waits on the apps lock (#5132).
func TestAppWriters_TakeTheAppsLock(t *testing.T) {
	ctx := context.Background()
	writers := map[string]func(t *testing.T, database *db.DatabaseSqlc) func() error{
		"SetDefaultApps": func(_ *testing.T, database *db.DatabaseSqlc) func() error {
			return func() error { _, err := authutil.SetDefaultApps(ctx, database, []string{"files"}); return err }
		},
		"SetUserApps": func(t *testing.T, database *db.DatabaseSqlc) func() error {
			mkStatusUser(t, database.Queries, "bob", authutil.StatusActive)
			return func() error {
				_, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{Database: database, Username: "bob", Apps: []string{"chat"}})
				return err
			}
		},
		"ResetUserApps": func(t *testing.T, database *db.DatabaseSqlc) func() error {
			mkStatusUser(t, database.Queries, "bob", authutil.StatusActive)
			return func() error { _, err := authutil.ResetUserApps(ctx, database, "bob"); return err }
		},
		"DeleteUser": func(t *testing.T, database *db.DatabaseSqlc) func() error {
			mkStatusUser(t, database.Queries, "bob", authutil.StatusActive)
			return func() error {
				_, err := authutil.DeleteUser(ctx, authutil.DeleteUserParams{Database: database, Username: "bob"})
				return err
			}
		},
		"CreateUser": func(_ *testing.T, database *db.DatabaseSqlc) func() error {
			return func() error { _, err := authutil.CreateUser(ctx, newAccountParams(database, "bob")); return err }
		},
		"ApproveRequest": func(t *testing.T, database *db.DatabaseSqlc) func() error {
			mkStatusUser(t, database.Queries, "bob", authutil.StatusPending)
			return func() error {
				_, err := authutil.ApproveRequest(ctx, authutil.ApproveRequestParams{Database: database, Username: "bob", Files: vfstest.NewMemVFS("files")})
				return err
			}
		},
		"Setup": func(_ *testing.T, database *db.DatabaseSqlc) func() error {
			return func() error {
				_, err := authutil.Setup(ctx, authutil.SetupParams{Database: database, Files: vfstest.NewMemVFS("files"),
					Username: "owner", AuthKey: dbtest.AuthKey("owner-password"), SaltSecret: dbtest.SaltSecret})
				return err
			}
		},
	}
	for name, writer := range writers {
		t.Run(name, func(t *testing.T) {
			database := newTestDB(t)
			write := writer(t, database)
			release := holdAppsLock(t, database)
			done := startQueued(t, database, 0, write)
			release()
			wait(t, done)
		})
	}
}

// TestSetDefaultApps_ThenCustomize is a default change and an admin
// customizing a follower at once (#5132): the account ends up with exactly the
// apps chosen for it, never the default's as well.
func TestSetDefaultApps_ThenCustomize(t *testing.T) {
	ctx := context.Background()
	database := newTestDB(t)
	for _, name := range []string{"bob", "amy"} {
		mkStatusUser(t, database.Queries, name, authutil.StatusActive)
		if _, err := authutil.ResetUserApps(ctx, database, name); err != nil {
			t.Fatal(err)
		}
	}
	release := holdAppsLock(t, database)
	setDefault := startQueued(t, database, 0, func() error {
		_, err := authutil.SetDefaultApps(ctx, database, []string{"photos", "docs"})
		return err
	})
	customize := startQueued(t, database, 1, func() error {
		_, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{Database: database, Username: "bob", Apps: []string{"chat"}})
		return err
	})
	release()
	wait(t, setDefault)
	wait(t, customize)

	if apps, customized := appsOf(t, database, "bob"); !customized || !slices.Equal(apps, []string{"chat"}) {
		t.Errorf("bob = %v customized %v; want [chat] customized", apps, customized)
	}
	if apps, customized := appsOf(t, database, "amy"); customized || !slices.Equal(apps, []string{"photos", "docs"}) {
		t.Errorf("amy = %v customized %v; want [photos docs] following", apps, customized)
	}
}

// TestResetUserApps_ThenSetDefaultApps: a reset racing a default change leaves
// the account with the new default (#5132).
func TestResetUserApps_ThenSetDefaultApps(t *testing.T) {
	ctx := context.Background()
	database := newTestDB(t)
	mkStatusUser(t, database.Queries, "bob", authutil.StatusActive)
	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{Database: database, Username: "bob", Apps: []string{"chat"}}); err != nil {
		t.Fatal(err)
	}
	release := holdAppsLock(t, database)
	reset := startQueued(t, database, 0, func() error { _, err := authutil.ResetUserApps(ctx, database, "bob"); return err })
	setDefault := startQueued(t, database, 1, func() error {
		_, err := authutil.SetDefaultApps(ctx, database, []string{"files"})
		return err
	})
	release()
	wait(t, reset)
	wait(t, setDefault)

	if apps, customized := appsOf(t, database, "bob"); customized || !slices.Equal(apps, []string{"files"}) {
		t.Errorf("bob = %v customized %v; want [files] following", apps, customized)
	}
}

// TestCreateUser_RacesSetDefaultApps: an account created while the default
// changes follows the new default, whichever goes first (#5132).
func TestCreateUser_RacesSetDefaultApps(t *testing.T) {
	ctx := context.Background()
	for _, createFirst := range []bool{true, false} {
		database := newTestDB(t)
		create := func() error { _, err := authutil.CreateUser(ctx, newAccountParams(database, "bob")); return err }
		setDefault := func() error { _, err := authutil.SetDefaultApps(ctx, database, []string{"files"}); return err }
		if !createFirst {
			create, setDefault = setDefault, create
		}
		release := holdAppsLock(t, database)
		first := startQueued(t, database, 0, create)
		second := startQueued(t, database, 1, setDefault)
		release()
		wait(t, first)
		wait(t, second)

		if apps, customized := appsOf(t, database, "bob"); customized || !slices.Equal(apps, []string{"files"}) {
			t.Errorf("create first %v: bob = %v customized %v; want [files] following", createFirst, apps, customized)
		}
	}
}

// TestSetDefaultApps_ThenDeleteUser is a default change and a deletion of a
// follower at once (#5164): the deletion waits for the default change, which
// never sees the account disappear mid-write.
func TestSetDefaultApps_ThenDeleteUser(t *testing.T) {
	ctx := context.Background()
	database := newTestDB(t)
	for _, name := range []string{"bob", "amy"} {
		mkStatusUser(t, database.Queries, name, authutil.StatusActive)
		if _, err := authutil.ResetUserApps(ctx, database, name); err != nil {
			t.Fatal(err)
		}
	}
	release := holdAppsLock(t, database)
	setDefault := startQueued(t, database, 0, func() error {
		_, err := authutil.SetDefaultApps(ctx, database, []string{"files"})
		return err
	})
	deleteBob := startQueued(t, database, 1, func() error {
		_, err := authutil.DeleteUser(ctx, authutil.DeleteUserParams{Database: database, Username: "bob"})
		return err
	})
	release()
	wait(t, setDefault)
	wait(t, deleteBob)

	if apps, customized := appsOf(t, database, "amy"); customized || !slices.Equal(apps, []string{"files"}) {
		t.Errorf("amy = %v customized %v; want [files] following", apps, customized)
	}
}
