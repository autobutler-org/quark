package authutil_test

import (
	"context"
	"database/sql"
	"errors"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/authutil"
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
