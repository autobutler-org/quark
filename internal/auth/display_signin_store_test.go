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
