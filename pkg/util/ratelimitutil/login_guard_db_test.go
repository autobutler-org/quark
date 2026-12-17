package ratelimitutil_test

import (
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
)

func newDBGuards(t *testing.T) (*ratelimitutil.LoginGuard, *ratelimitutil.LoginGuard, *fakeClock, func(string) bool) {
	t.Helper()
	database := dbtest.NewDB(t)
	clock := &fakeClock{now: time.Date(2026, 12, 17, 12, 0, 0, 0, time.UTC)}
	params := ratelimitutil.LoginGuardParams{
		Database:         database,
		Now:              clock.Now,
		PairThreshold:    3,
		IPThreshold:      6,
		AccountThreshold: 10,
		BaseLockout:      time.Minute,
		MaxLockout:       8 * time.Minute,
		FailureReset:     time.Hour,
	}
	a := ratelimitutil.NewLoginGuard(params)
	b := ratelimitutil.NewLoginGuard(params)

	containsPlaintext := func(needle string) bool {
		rows, err := database.Db.Query(`SELECT key_hash FROM login_guard_records UNION ALL SELECT pair_hash FROM login_guard_known`)
		if err != nil {
			t.Fatalf("inspect guard tables: %v", err)
		}
		defer rows.Close()
		for rows.Next() {
			var v string
			if err := rows.Scan(&v); err != nil {
				t.Fatalf("scan: %v", err)
			}
			if strings.Contains(strings.ToLower(v), strings.ToLower(needle)) {
				return true
			}
		}
		return false
	}
	return a, b, clock, containsPlaintext
}

func TestDBLoginGuard_SharedLockoutAndHashedStorage(t *testing.T) {
	guardA, guardB, clock, containsPlaintext := newDBGuards(t)
	attempt := ratelimitutil.LoginAttempt{Account: "Carol", IP: "198.51.100.42"}

	// Split 3 failures across A, B, A.
	guardA.RecordFailure(attempt)
	guardB.RecordFailure(attempt)
	if got := guardA.Check(attempt).RetryAfter; got != 0 {
		t.Fatalf("locked after 2 failures: %v", got)
	}
	guardA.RecordFailure(attempt)

	if got := guardB.Check(attempt).RetryAfter; got != time.Minute {
		t.Fatalf("B retry after = %v, want 1m", got)
	}
	if got := guardA.Check(ratelimitutil.LoginAttempt{Account: "carol", IP: "198.51.100.42"}).RetryAfter; got != time.Minute {
		t.Fatalf("case-folded A retry after = %v, want 1m", got)
	}

	// Plaintext username and IP must never appear in the DB.
	if containsPlaintext("carol") || containsPlaintext("198.51.100.42") {
		t.Fatalf("plaintext username or IP found in login_guard tables")
	}

	// Next failure after lockout doubles to 2m across instances.
	clock.Advance(time.Minute)
	guardB.RecordFailure(attempt)
	if got := guardA.Check(attempt).RetryAfter; got != 2*time.Minute {
		t.Fatalf("A retry after 4th failure = %v, want 2m", got)
	}

	// Success on B clears pair count and records 30-day known address.
	clock.Advance(2 * time.Minute)
	guardB.RecordSuccess(attempt)
	if got := guardA.Check(attempt).RetryAfter; got != 0 {
		t.Fatalf("still locked after RecordSuccess: %v", got)
	}

	// Account-wide lockout from other IPs spares the known IP on A.
	for i := range 10 {
		guardB.RecordFailure(ratelimitutil.LoginAttempt{Account: "carol", IP: fmt.Sprintf("203.0.113.%d", i+1)})
	}
	if got := guardA.Check(ratelimitutil.LoginAttempt{Account: "carol", IP: "203.0.113.99"}).RetryAfter; got == 0 {
		t.Fatalf("unknown IP was not locked by account threshold on A")
	}
	if got := guardA.Check(attempt).RetryAfter; got != 0 {
		t.Fatalf("known IP was locked out on A: %v", got)
	}

	// Known address expires after DefaultKnownAddressTTL (30 days).
	clock.Advance(ratelimitutil.DefaultKnownAddressTTL + time.Second)
	for i := range 10 {
		guardA.RecordFailure(ratelimitutil.LoginAttempt{Account: "carol", IP: fmt.Sprintf("203.0.113.%d", i+50)})
	}
	if got := guardB.Check(attempt).RetryAfter; got == 0 {
		t.Fatalf("expired known IP was still exempted after 30 days")
	}
}
