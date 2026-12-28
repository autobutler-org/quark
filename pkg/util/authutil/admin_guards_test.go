package authutil_test

import (
	"context"
	"database/sql"
	"errors"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// mkUser inserts a user and optionally promotes them to admin.
func mkUser(t *testing.T, q db.Querier, name string, admin bool) {
	t.Helper()
	hash := dbtest.BcryptHash(t, "pw")
	if _, err := q.CreateUser(context.Background(), db.CreateUserParams{
		Username:           name,
		PasswordHash:       hash,
		RecoveryPhraseHash: hash,
	}); err != nil {
		t.Fatalf("create %s: %v", name, err)
	}
	if admin {
		if err := authutil.PromoteToAdmin(context.Background(), q, name); err != nil {
			t.Fatalf("promote %s: %v", name, err)
		}
	}
}

func TestIsAdmin(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	q := database.Queries
	ctx := context.Background()
	mkUser(t, q, "boss", true)
	mkUser(t, q, "peon", false)

	for _, tc := range []struct {
		name, user string
		want       bool
	}{
		{"admin user", "boss", true},
		{"non-admin user", "peon", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got, err := authutil.IsAdmin(ctx, q, tc.user)
			if err != nil {
				t.Fatalf("IsAdmin: %v", err)
			}
			if got != tc.want {
				t.Errorf("IsAdmin(%q) = %v, want %v", tc.user, got, tc.want)
			}
		})
	}
}

// TestIsAdmin_UnknownUser checks that an unknown username returns false and a
// wrapped sql.ErrNoRows error.
func TestIsAdmin_UnknownUser(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	q := database.Queries
	got, err := authutil.IsAdmin(context.Background(), q, "ghost")
	if got {
		t.Error("unknown user must never be reported as admin")
	}
	if !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("IsAdmin(ghost) error = %v, want wrapped sql.ErrNoRows", err)
	}
}

func TestPromoteToAdmin_Idempotent(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	q := database.Queries
	ctx := context.Background()
	mkUser(t, q, "u", false)

	for i := 0; i < 2; i++ {
		if err := authutil.PromoteToAdmin(ctx, q, "u"); err != nil {
			t.Fatalf("promote #%d: %v", i+1, err)
		}
	}
	isAdmin, err := authutil.IsAdmin(ctx, q, "u")
	if err != nil || !isAdmin {
		t.Errorf("expected admin after repeated promote, got %v (err %v)", isAdmin, err)
	}
	count, err := q.CountActiveAdmins(ctx)
	if err != nil {
		t.Fatalf("count: %v", err)
	}
	if count != 1 {
		t.Errorf("expected 1 admin, got %d", count)
	}
}

func TestDemoteFromAdmin_RefusesLastAdmin(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	q := database.Queries
	ctx := context.Background()
	mkUser(t, q, "only", true)

	err := authutil.DemoteFromAdmin(ctx, database, "only")
	if err == nil {
		t.Fatal("expected demoting the last admin to fail")
	}
	// The account must still be admin — a refused demote may not partially apply.
	isAdmin, checkErr := authutil.IsAdmin(ctx, q, "only")
	if checkErr != nil {
		t.Fatalf("IsAdmin: %v", checkErr)
	}
	if !isAdmin {
		t.Error("refused demote still removed admin — lockout")
	}
}

func TestDemoteFromAdmin_AllowsWhenAnotherAdminExists(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	q := database.Queries
	ctx := context.Background()
	mkUser(t, q, "a", true)
	mkUser(t, q, "b", true)

	if err := authutil.DemoteFromAdmin(ctx, database, "a"); err != nil {
		t.Fatalf("demote with 2 admins should succeed: %v", err)
	}
	isAdmin, err := authutil.IsAdmin(ctx, q, "a")
	if err != nil {
		t.Fatalf("IsAdmin: %v", err)
	}
	if isAdmin {
		t.Error("expected 'a' to be demoted")
	}
	count, err := q.CountActiveAdmins(ctx)
	if err != nil {
		t.Fatalf("count: %v", err)
	}
	if count != 1 {
		t.Errorf("expected 1 admin remaining, got %d", count)
	}
}

// TestDemoteFromAdmin_GuardChecksTheTarget checks the last-admin guard looks at
// the account named. It used to count every admin and refuse any demote while
// only one existed, so demoting a non-admin beside a single admin failed with
// an error about an account the caller did not name. The shared guard (#1909)
// refuses only when the target itself is the only active admin.
func TestDemoteFromAdmin_GuardChecksTheTarget(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	q := database.Queries
	ctx := context.Background()
	mkUser(t, q, "boss", true)
	mkUser(t, q, "peon", false)

	if err := authutil.DemoteFromAdmin(ctx, database, "peon"); err != nil {
		t.Errorf("demote a non-admin beside one admin = %v, want nil", err)
	}
	if err := authutil.DemoteFromAdmin(ctx, database, "boss"); !errors.Is(err, authutil.ErrLastAdmin) {
		t.Errorf("demote the only admin = %v, want ErrLastAdmin", err)
	}

	count, cErr := q.CountActiveAdmins(ctx)
	if cErr != nil {
		t.Fatalf("count: %v", cErr)
	}
	if count != 1 {
		t.Errorf("admin count should be 1, got %d", count)
	}
}

// TestDemoteFromAdmin_UnknownUserSucceedsSilently records that demoting a
// username with no row reports success. Callers get 200 for a user that does
// not exist, which is misleading for an admin UI.
func TestDemoteFromAdmin_UnknownUserSucceedsSilently(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	q := database.Queries
	ctx := context.Background()
	mkUser(t, q, "boss", true)
	mkUser(t, q, "second", true)

	err := authutil.DemoteFromAdmin(ctx, database, "does-not-exist")
	if err != nil {
		t.Logf("demote of unknown user returned: %v", err)
	}
	count, cErr := q.CountActiveAdmins(ctx)
	if cErr != nil {
		t.Fatalf("count: %v", cErr)
	}
	if count != 2 {
		t.Errorf("admin count must be unchanged at 2, got %d", count)
	}
}

// TestLogin_GuardLocksOutAfterFailures: once an address has missed the
// threshold, even the right password is refused with the time to wait, and
// the lockout lifts when that time has passed (#1861).
func TestLogin_GuardLocksOutAfterFailures(t *testing.T) {
	ctx := context.Background()
	database := newTestDB(t)
	if _, err := authutil.Setup(ctx, authutil.SetupParams{Database: database, Files: vfstest.NewMemVFS("files"), Username: "admin", AuthKey: dbtest.AuthKey("mypassword"), SaltSecret: dbtest.SaltSecret}); err != nil {
		t.Fatal(err)
	}
	now := time.Unix(1_000_000, 0)
	guard := ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{Now: func() time.Time { return now }, PairThreshold: 3, BaseLockout: time.Minute})
	login := func(password string) error {
		_, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{Username: "admin", AuthKey: dbtest.AuthKey(password), Guard: guard, ClientIP: "1.2.3.4"})
		return err
	}

	for range 3 {
		if err := login("wrong"); err == nil || err.Error() != "invalid credentials" {
			t.Fatalf("wrong password: %v", err)
		}
	}
	var locked *authutil.TooManyAttemptsError
	if err := login("mypassword"); !errors.As(err, &locked) || locked.RetryAfter != time.Minute {
		t.Fatalf("right password during lockout: %v", err)
	}

	now = now.Add(time.Minute)
	if err := login("mypassword"); err != nil {
		t.Fatalf("right password after lockout: %v", err)
	}
	// The success cleared the pair, so three fresh misses are needed again.
	for range 2 {
		_ = login("wrong")
	}
	if err := login("mypassword"); err != nil {
		t.Fatalf("locked again before the threshold: %v", err)
	}
}

// TestLogin_GuardTreatsUnknownUsernamesAlike: guessing at a username that
// does not exist locks out exactly like guessing at one that does, so the
// lockout reveals nothing about which accounts are real.
func TestLogin_GuardTreatsUnknownUsernamesAlike(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := newTestDB(t)
	if _, err := authutil.Setup(ctx, authutil.SetupParams{Database: database, Files: vfstest.NewMemVFS("files"), Username: "admin", AuthKey: dbtest.AuthKey("mypassword"), SaltSecret: dbtest.SaltSecret}); err != nil {
		t.Fatal(err)
	}
	now := time.Unix(1_000_000, 0)
	guard := ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{Now: func() time.Time { return now }, PairThreshold: 3, BaseLockout: time.Minute})

	var errs []error
	for _, username := range []string{"admin", "ghost"} {
		for range 4 {
			_, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{Username: username, AuthKey: dbtest.AuthKey("wrong"), Guard: guard, ClientIP: "1.2.3.4"})
			errs = append(errs, err)
		}
	}
	for i, err := range errs {
		if err == nil || err.Error() != errs[i%4].Error() {
			t.Fatalf("attempt %d: %v, want the same answer as attempt %d (%v)", i, err, i%4, errs[i%4])
		}
	}
	var locked *authutil.TooManyAttemptsError
	if !errors.As(errs[7], &locked) {
		t.Fatalf("unknown username was never locked out: %v", errs[7])
	}
}

// TestLookupFailureIsUnavailable is #2858: a credential the database says
// does not exist is a wrong credential, and one it could not be asked about is
// ErrUnavailable, on every check a request's sign-in goes through. The failed
// lookup is not counted toward a lockout, and the session and the account are
// as they were once the database answers again.
func TestLookupFailureIsUnavailable(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := newTestDB(t)
	q := database.Queries
	key := dbtest.AuthKey("mypassword")
	setup, err := authutil.Setup(ctx, authutil.SetupParams{Database: database, Files: vfstest.NewMemVFS("files"), Username: "admin", AuthKey: key, SaltSecret: dbtest.SaltSecret})
	if err != nil {
		t.Fatal(err)
	}
	// One miss locks the pair out, so a failed lookup counted as a miss shows.
	guard := ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{PairThreshold: 1, BaseLockout: time.Minute})

	session := func(token string) error {
		_, _, err := authutil.ValidateSession(ctx, q, token)
		return err
	}
	status := func(token string) (authutil.GetAuthStatusResult, error) {
		return authutil.GetAuthStatus(ctx, q, authutil.GetAuthStatusParams{SessionToken: token})
	}
	reconfirm := func(username string) error {
		_, _, err := authutil.ValidateBasicAuth(ctx, q, username, key)
		return err
	}
	login := func() error {
		_, err := authutil.Login(ctx, q, authutil.LoginParams{Username: "admin", AuthKey: key, SaltSecret: dbtest.SaltSecret, Guard: guard, ClientIP: "1.2.3.4"})
		return err
	}
	basic := func() error {
		_, err := authutil.AuthenticateBasic(ctx, authutil.AuthenticateBasicParams{Queries: q, Username: "admin", Password: key, Guard: guard, ClientIP: "1.2.3.4"})
		return err
	}
	wrong := func(name string, err error) {
		t.Helper()
		if err == nil || errors.Is(err, authutil.ErrUnavailable) {
			t.Errorf("%s = %v, want a wrong credential", name, err)
		}
	}
	unavailable := func(name string, err error) {
		t.Helper()
		if !errors.Is(err, authutil.ErrUnavailable) {
			t.Errorf("%s = %v, want ErrUnavailable", name, err)
		}
	}

	wrong("a token with no session", session("no-such-token"))
	wrong("a username with no account", reconfirm("nobody"))
	if got, err := status("no-such-token"); err != nil || got.Authenticated {
		t.Errorf("status of a token with no session = %+v, %v; want anonymous", got, err)
	}

	restore := dbtest.HideTable(t, database.Db, "sessions")
	unavailable("ValidateSession", session(setup.SessionToken))
	unavailable("ValidateSession of a token with no session", session("no-such-token"))
	_, err = status(setup.SessionToken)
	unavailable("GetAuthStatus", err)
	restore()
	if err := session(setup.SessionToken); err != nil {
		t.Errorf("the session once the database answers: %v", err)
	}

	restore = dbtest.HideTable(t, database.Db, "users")
	unavailable("Login", login())
	unavailable("AuthenticateBasic", basic())
	unavailable("ValidateBasicAuth", reconfirm("admin"))
	restore()
	if err := login(); err != nil {
		t.Errorf("Login once the database answers: %v", err)
	}
	if err := basic(); err != nil {
		t.Errorf("AuthenticateBasic once the database answers: %v", err)
	}
	if err := reconfirm("admin"); err != nil {
		t.Errorf("ValidateBasicAuth once the database answers: %v", err)
	}
}
