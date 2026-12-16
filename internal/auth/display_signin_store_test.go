package auth

import (
	"errors"
	"testing"
	"time"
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
