package authutil_test

import (
	"context"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/util/authutil"
)

// Session expiry compared in the wrong zone (#1650). These tests pin
// time.Local to fixed non-UTC zones to verify session validation and stored
// TIMESTAMPTZ values remain anchored in UTC.

func inZone(t *testing.T, name string) {
	t.Helper()
	loc, err := time.LoadLocation(name)
	if err != nil {
		t.Skipf("zone %s unavailable: %v", name, err)
	}
	prev := time.Local
	time.Local = loc
	t.Cleanup(func() { time.Local = prev })
}

func TestValidateSession_ValidWithinUTCOffsetWindow(t *testing.T) {
	for _, zone := range []string{
		"America/Los_Angeles", // west of UTC
		"Pacific/Auckland",    // east of UTC
	} {
		t.Run(zone, func(t *testing.T) {
			inZone(t, zone)

			sqlDB, queries := newRenewalTestDB(t)
			token := newSignedInUser(t, sqlDB, queries)

			row := readSession(t, sqlDB, token)
			backdate(t, sqlDB, token,
				row.createdAt,
				time.Now().Add(time.Hour),
				row.lastUsedAt,
			)

			if _, _, err := authutil.ValidateSession(context.Background(), queries, token); err != nil {
				t.Fatalf("session with an hour left was rejected: %v", err)
			}
		})
	}
}

func TestValidateSession_ExpiredWithinUTCOffsetWindow(t *testing.T) {
	for _, zone := range []string{
		"America/Los_Angeles",
		"Pacific/Auckland",
	} {
		t.Run(zone, func(t *testing.T) {
			inZone(t, zone)

			sqlDB, queries := newRenewalTestDB(t)
			token := newSignedInUser(t, sqlDB, queries)

			row := readSession(t, sqlDB, token)
			backdate(t, sqlDB, token,
				row.createdAt,
				time.Now().Add(-time.Hour),
				row.lastUsedAt,
			)

			if _, _, err := authutil.ValidateSession(context.Background(), queries, token); err == nil {
				t.Fatal("session that expired an hour ago was accepted")
			}
		})
	}
}

func TestSessionTimestampsStoredAsCanonicalUTC(t *testing.T) {
	inZone(t, "America/Los_Angeles")

	sqlDB, queries := newRenewalTestDB(t)
	token := newSignedInUser(t, sqlDB, queries)

	var stored time.Time
	if err := sqlDB.QueryRow(
		`SELECT expires_at FROM sessions WHERE token = $1`, digest(token),
	).Scan(&stored); err != nil {
		t.Fatalf("read expires_at: %v", err)
	}
	if stored.Location() != time.UTC {
		t.Fatalf("expires_at scanned in %v, want UTC", stored.Location())
	}
	if delta := stored.Sub(time.Now().UTC()); delta < 29*24*time.Hour || delta > 31*24*time.Hour {
		t.Fatalf("expires_at %v is %s from now in UTC, want ~30 days — looks like local wall-clock", stored, delta)
	}
}
