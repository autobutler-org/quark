package auth

import (
	"errors"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
)

func TestDBDisplaySignIns_SharedAcrossInstances(t *testing.T) {
	database := dbtest.NewDB(t)
	clock := time.Date(2026, 12, 17, 12, 0, 0, 0, time.UTC)
	now := func() time.Time { return clock }

	displayA := newDBSignInStore(displaySignInTTL, pendingKindDisplay, database)
	displayB := newDBSignInStore(displaySignInTTL, pendingKindDisplay, database)
	displayA.now, displayB.now = now, now

	// Start on A, check waiting on B, approve on B, claim once on A.
	code, poll, err := displayA.start(false)
	if err != nil {
		t.Fatalf("start on A: %v", err)
	}

	// Raw secrets must never be stored in PostgreSQL.
	var rawMatches int
	if err := database.Db.QueryRow(
		`SELECT COUNT(*) FROM auth_pending_codes WHERE poll_hash = $1 OR code_hash = $2`, poll, code,
	).Scan(&rawMatches); err != nil || rawMatches != 0 {
		t.Fatalf("raw display secrets stored in DB: count=%d err=%v", rawMatches, err)
	}

	if userID, unlock, err := displayB.claim(poll); err != nil || userID != 0 || unlock {
		t.Fatalf("waiting claim on B = %d, %v, %v; want 0, false, nil", userID, unlock, err)
	}
	if err := displayB.approve("  "+code+"\n", 42, false); err != nil {
		t.Fatalf("approve on B: %v", err)
	}
	// Approving twice must fail on A.
	if err := displayA.approve(code, 42, false); !errors.Is(err, errDisplayCodeInvalid) {
		t.Fatalf("second approve on A = %v, want errDisplayCodeInvalid", err)
	}
	if userID, unlock, err := displayA.claim(poll); err != nil || userID != 42 || unlock {
		t.Fatalf("claim on A = %d, %v, %v; want 42, false, nil", userID, unlock, err)
	}
	// Second claim on B must fail.
	if _, _, err := displayB.claim(poll); !errors.Is(err, errDisplayCodeInvalid) {
		t.Fatalf("second claim on B = %v, want errDisplayCodeInvalid", err)
	}
}

func TestDBConnectCodes_SharedAcrossInstancesAndIsolatedFromDisplay(t *testing.T) {
	database := dbtest.NewDB(t)
	clock := time.Date(2026, 12, 17, 12, 0, 0, 0, time.UTC)
	now := func() time.Time { return clock }

	connectA := newDBSignInStore(connectCodeTTL, pendingKindConnect, database)
	connectB := newDBSignInStore(connectCodeTTL, pendingKindConnect, database)
	displayA := newDBSignInStore(displaySignInTTL, pendingKindDisplay, database)
	connectA.now, connectB.now, displayA.now = now, now, now

	code, err := connectA.issue(7, "sess-123")
	if err != nil {
		t.Fatalf("issue on A: %v", err)
	}
	// Connect code cannot be claimed as a display sign-in.
	if _, _, err := displayA.claim(code); !errors.Is(err, errDisplayCodeInvalid) {
		t.Fatalf("claim connect code on display store = %v, want errDisplayCodeInvalid", err)
	}
	// Redeem once on B.
	got, err := connectB.redeem(code)
	if err != nil || got != "sess-123" {
		t.Fatalf("redeem on B = %q, %v; want sess-123", got, err)
	}
	// Second redeem on A fails.
	if _, err := connectA.redeem(code); !errors.Is(err, errDisplayCodeInvalid) {
		t.Fatalf("second redeem on A = %v, want errDisplayCodeInvalid", err)
	}

	// Cap of 64 is shared across A and B.
	for range maxPendingDisplaySignIns / 2 {
		if _, err := connectA.issue(7, "sess-a"); err != nil {
			t.Fatalf("issue A: %v", err)
		}
		if _, err := connectB.issue(7, "sess-b"); err != nil {
			t.Fatalf("issue B: %v", err)
		}
	}
	if _, err := connectA.issue(7, "sess-over"); !errors.Is(err, errDisplaySignInsFull) {
		t.Fatalf("65th connect code across A+B = %v, want errDisplaySignInsFull", err)
	}
	// Advancing past TTL frees slots on B.
	clock = clock.Add(connectCodeTTL)
	if _, err := connectB.issue(7, "sess-fresh"); err != nil {
		t.Fatalf("issue on B after expiry: %v", err)
	}
}
