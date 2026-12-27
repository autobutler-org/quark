package auth

import (
	"errors"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
)

// A code that has run out cannot be approved, and a screen that waited too
// long cannot collect its session: both read as an expired code.
func TestDisplaySignIns_Expire(t *testing.T) {
	clock := time.Date(2026, 12, 12, 9, 0, 0, 0, time.UTC)
	store := newDisplaySignIns()
	store.now = func() time.Time { return clock }

	code, _, err := store.start(false)
	if err != nil {
		t.Fatal(err)
	}
	clock = clock.Add(displaySignInTTL)
	if err := store.approve(code, 1, false); !errors.Is(err, errDisplayCodeInvalid) {
		t.Errorf("approve after %v = %v, want expired", displaySignInTTL, err)
	}

	code, poll, err := store.start(false)
	if err != nil {
		t.Fatal(err)
	}
	if err := store.approve(code, 1, false); err != nil {
		t.Fatal(err)
	}
	clock = clock.Add(displaySignInTTL)
	if _, _, err := store.claim(poll); !errors.Is(err, errDisplayCodeInvalid) {
		t.Errorf("claim after %v = %v, want expired", displaySignInTTL, err)
	}
}

// Anyone on the network can start a sign-in, so the store is bounded, and a
// slot frees up when its code runs out.
func TestDisplaySignIns_Bounded(t *testing.T) {
	clock := time.Date(2026, 12, 12, 9, 0, 0, 0, time.UTC)
	store := newDisplaySignIns()
	store.now = func() time.Time { return clock }
	for range maxPendingDisplaySignIns {
		if _, _, err := store.start(false); err != nil {
			t.Fatal(err)
		}
	}
	if _, _, err := store.start(false); !errors.Is(err, errDisplaySignInsFull) {
		t.Fatalf("start past the cap = %v, want full", err)
	}
	clock = clock.Add(displaySignInTTL)
	if _, _, err := store.start(false); err != nil {
		t.Errorf("start once the others expired = %v", err)
	}
}

// A code is matched however the phone's copy is cased or padded, since it
// may arrive typed or pasted.
func TestDisplaySignIns_CodeIsForgiving(t *testing.T) {
	store := newDisplaySignIns()
	code, poll, err := store.start(false)
	if err != nil {
		t.Fatal(err)
	}
	if err := store.approve("  "+code+"\n", 7, false); err != nil {
		t.Fatalf("approve padded code = %v", err)
	}
	if user, unlock, err := store.claim(poll); err != nil || user != 7 || unlock {
		t.Fatalf("claim = %d, %v; want 7", user, err)
	}
}

// A connect code (#2345) redeems once and runs out after connectCodeTTL.
func TestConnectCodes_OnceAndExpire(t *testing.T) {
	clock := time.Date(2026, 12, 15, 9, 0, 0, 0, time.UTC)
	store := newSignInStore(connectCodeTTL)
	store.now = func() time.Time { return clock }

	code, err := store.issue(7, "browser-session")
	if err != nil {
		t.Fatal(err)
	}
	if session, err := store.redeem(code); err != nil || session != "browser-session" {
		t.Fatalf("redeem = %q, %v; want browser-session", session, err)
	}
	if _, err := store.redeem(code); !errors.Is(err, errDisplayCodeInvalid) {
		t.Errorf("redeem again = %v, want used up", err)
	}

	code, err = store.issue(7, "browser-session")
	if err != nil {
		t.Fatal(err)
	}
	clock = clock.Add(connectCodeTTL)
	if _, err := store.redeem(code); !errors.Is(err, errDisplayCodeInvalid) {
		t.Errorf("redeem after %v = %v, want expired", connectCodeTTL, err)
	}
}

// A connect code is never a screen's session, and a screen's poll token never
// redeems as a connect code, even were both in one store.
func TestConnectCodes_KindsDoNotCross(t *testing.T) {
	store := newDisplaySignIns()
	code, err := store.issue(7, "browser-session")
	if err != nil {
		t.Fatal(err)
	}
	if _, _, err := store.claim(code); !errors.Is(err, errDisplayCodeInvalid) {
		t.Errorf("claim a connect code = %v, want invalid", err)
	}
	screenCode, poll, err := store.start(false)
	if err != nil {
		t.Fatal(err)
	}
	if err := store.approve(screenCode, 7, false); err != nil {
		t.Fatal(err)
	}
	if _, err := store.redeem(poll); !errors.Is(err, errDisplayCodeInvalid) {
		t.Errorf("redeem a screen's poll token = %v, want invalid", err)
	}
}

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
