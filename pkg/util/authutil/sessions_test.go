package authutil_test

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// setupUserWithSessions creates a user and N sessions, returning the user ID
// and the raw session tokens so callers can compute expected IDs.
func setupUserWithSessions(t *testing.T, q db.Querier, n int) (int64, []string) {
	t.Helper()
	ctx := context.Background()

	user, err := q.CreateUser(ctx, db.CreateUserParams{
		Username:           "testuser",
		PasswordHash:       "hash",
		RecoveryPhraseHash: "rphash",
	})
	if err != nil {
		t.Fatalf("CreateUser: %v", err)
	}

	tokens := make([]string, n)
	for i := range n {
		tok, err := authutil.GenerateSessionToken()
		if err != nil {
			t.Fatalf("GenerateSessionToken: %v", err)
		}
		_, err = q.CreateSession(ctx, db.CreateSessionParams{
			Token:     tok,
			UserID:    user.ID,
			ExpiresAt: time.Now().Add(24 * time.Hour),
		})
		if err != nil {
			t.Fatalf("CreateSession: %v", err)
		}
		tokens[i] = tok
	}
	return user.ID, tokens
}

func TestListActiveSessions(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	q := database.Queries
	ctx := context.Background()
	userID, _ := setupUserWithSessions(t, q, 3)

	sessions, err := authutil.ListActiveSessions(ctx, q, userID, "")
	if err != nil {
		t.Fatalf("ListActiveSessions: %v", err)
	}
	if len(sessions) != 3 {
		t.Errorf("expected 3 sessions, got %d", len(sessions))
	}
	for _, s := range sessions {
		if s.ID == "" {
			t.Error("session ID should not be empty")
		}
		if s.ExpiresAt.IsZero() {
			t.Error("session ExpiresAt should not be zero")
		}
	}
}

func TestListActiveSessions_Empty(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	q := database.Queries
	ctx := context.Background()
	userID, _ := setupUserWithSessions(t, q, 0)

	sessions, err := authutil.ListActiveSessions(ctx, q, userID, "")
	if err != nil {
		t.Fatalf("ListActiveSessions: %v", err)
	}
	if len(sessions) != 0 {
		t.Errorf("expected 0 sessions, got %d", len(sessions))
	}
}

func TestRevokeSession(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	q := database.Queries
	ctx := context.Background()
	userID, _ := setupUserWithSessions(t, q, 2)

	sessions, err := authutil.ListActiveSessions(ctx, q, userID, "")
	if err != nil {
		t.Fatalf("ListActiveSessions: %v", err)
	}
	if len(sessions) != 2 {
		t.Fatalf("expected 2 sessions before revoke, got %d", len(sessions))
	}

	targetID := sessions[0].ID
	deleted, err := authutil.RevokeSession(ctx, q, userID, targetID)
	if err != nil {
		t.Fatalf("RevokeSession: %v", err)
	}
	if !deleted {
		t.Error("expected deleted=true")
	}

	remaining, err := authutil.ListActiveSessions(ctx, q, userID, "")
	if err != nil {
		t.Fatalf("ListActiveSessions after revoke: %v", err)
	}
	if len(remaining) != 1 {
		t.Errorf("expected 1 session after revoke, got %d", len(remaining))
	}
	if remaining[0].ID == targetID {
		t.Error("revoked session still present")
	}
}

func TestRevokeSession_NotFound(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	q := database.Queries
	ctx := context.Background()
	userID, _ := setupUserWithSessions(t, q, 1)

	deleted, err := authutil.RevokeSession(ctx, q, userID, "nonexistent-hash")
	if err != nil {
		t.Fatalf("RevokeSession: %v", err)
	}
	if deleted {
		t.Error("expected deleted=false for unknown session ID")
	}
}

func TestRevokeSession_WrongUser(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	q := database.Queries
	ctx := context.Background()
	userID, _ := setupUserWithSessions(t, q, 1)

	sessions, _ := authutil.ListActiveSessions(ctx, q, userID, "")
	targetID := sessions[0].ID

	// Try to revoke with a different userID.
	deleted, err := authutil.RevokeSession(ctx, q, userID+99, targetID)
	if err != nil {
		t.Fatalf("RevokeSession: %v", err)
	}
	if deleted {
		t.Error("should not delete another user's session")
	}
}

func TestRevokeAllSessions(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	q := database.Queries
	ctx := context.Background()
	userID, _ := setupUserWithSessions(t, q, 4)

	if err := authutil.RevokeAllSessions(ctx, q, userID); err != nil {
		t.Fatalf("RevokeAllSessions: %v", err)
	}

	remaining, err := authutil.ListActiveSessions(ctx, q, userID, "")
	if err != nil {
		t.Fatalf("ListActiveSessions after revoke-all: %v", err)
	}
	if len(remaining) != 0 {
		t.Errorf("expected 0 sessions after revoke-all, got %d", len(remaining))
	}
}

// TestListActiveSessions_MarksCurrentAndLastUsed verifies the listing carries
// each session's last use and flags only the session the caller named.
func TestListActiveSessions_MarksCurrentAndLastUsed(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	q := database.Queries
	ctx := context.Background()
	userID, _ := setupUserWithSessions(t, q, 1)

	lastUsed := time.Now().Add(-time.Hour).UTC().Truncate(time.Second)
	if _, err := q.CreateSession(ctx, db.CreateSessionParams{
		Token:      "current-digest",
		UserID:     userID,
		ExpiresAt:  time.Now().Add(time.Hour),
		LastUsedAt: lastUsed,
	}); err != nil {
		t.Fatalf("CreateSession: %v", err)
	}

	sessions, err := authutil.ListActiveSessions(ctx, q, userID, "current-digest")
	if err != nil {
		t.Fatalf("ListActiveSessions: %v", err)
	}
	if len(sessions) != 2 {
		t.Fatalf("expected 2 sessions, got %d", len(sessions))
	}
	for _, s := range sessions {
		if s.Current != (s.ID == "current-digest") {
			t.Errorf("session %q: Current = %v", s.ID, s.Current)
		}
		if s.ID == "current-digest" && !s.LastUsedAt.Equal(lastUsed) {
			t.Errorf("LastUsedAt = %v, want %v", s.LastUsedAt, lastUsed)
		}
	}
}

// TestRevokeOtherSessions verifies every session but the named one goes, and
// that another user's sessions are left alone.
func TestRevokeOtherSessions(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	q := database.Queries
	ctx := context.Background()
	userID, tokens := setupUserWithSessions(t, q, 3)

	other, err := q.CreateUser(ctx, db.CreateUserParams{
		Username:           "other",
		PasswordHash:       "hash",
		RecoveryPhraseHash: "rphash",
	})
	if err != nil {
		t.Fatalf("CreateUser: %v", err)
	}
	if _, err := q.CreateSession(ctx, db.CreateSessionParams{
		Token:     "other-digest",
		UserID:    other.ID,
		ExpiresAt: time.Now().Add(time.Hour),
	}); err != nil {
		t.Fatalf("CreateSession: %v", err)
	}

	// setupUserWithSessions stores each token as given, so it is its own id.
	if err := authutil.RevokeOtherSessions(ctx, q, userID, tokens[1]); err != nil {
		t.Fatalf("RevokeOtherSessions: %v", err)
	}

	remaining, err := authutil.ListActiveSessions(ctx, q, userID, tokens[1])
	if err != nil {
		t.Fatalf("ListActiveSessions: %v", err)
	}
	if len(remaining) != 1 || remaining[0].ID != tokens[1] {
		t.Errorf("expected only the kept session to remain, got %+v", remaining)
	}
	if theirs, _ := authutil.ListActiveSessions(ctx, q, other.ID, ""); len(theirs) != 1 {
		t.Errorf("expected the other user's session to survive, got %d", len(theirs))
	}
}

// TestSessionID verifies a token's id is the digest its session is stored
// under, which is what lets the middleware name the caller's own session.
func TestSessionID(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	ctx := context.Background()
	result, err := authutil.Setup(ctx, authutil.SetupParams{
		Database: database, Files: vfstest.NewMemVFS("files"),
		Username: "admin", AuthKey: dbtest.AuthKey("SecurePass1!"), SaltSecret: dbtest.SaltSecret,
	})
	if err != nil {
		t.Fatalf("Setup: %v", err)
	}
	user, err := database.Queries.GetUserByUsername(ctx, "admin")
	if err != nil {
		t.Fatalf("GetUserByUsername: %v", err)
	}
	sessions, err := authutil.ListActiveSessions(ctx, database.Queries, user.ID, authutil.SessionID(result.SessionToken))
	if err != nil {
		t.Fatalf("ListActiveSessions: %v", err)
	}
	if len(sessions) != 1 || !sessions[0].Current {
		t.Errorf("expected the setup session to be current, got %+v", sessions)
	}
}

// Sliding session expiry (#1647). expires_at used to be stamped once at login
// and never written again, so a user who opened the app every day was still
// forced back to the login screen on day 31.
//
// These tests drive authutil.SetNow rather than sleeping, and none of them may
// run in parallel — the clock is package state.

// newRenewalTestDB returns both handles: the raw *sql.DB to backdate session
// rows into shapes login cannot produce, and the queries the code under test
// uses.
//
// Note for anyone adding cases here: GetSession filters with
// `expires_at > datetime('now')`, a text comparison. Since #1650 both sides are
// SQLite's canonical UTC format, so that sorts correctly at any resolution --
// the day-either-side margin these cases use is no longer required, only
// habit.
func newRenewalTestDB(t *testing.T) (*sql.DB, db.Querier) {
	t.Helper()
	database := dbtest.NewDB(t)
	return database.Db, database.Queries
}

// newSignedInUser sets up the first user and returns their raw session token.
func newSignedInUser(t *testing.T, sqlDB *sql.DB, queries db.Querier) string {
	t.Helper()
	res, err := authutil.Setup(context.Background(), authutil.SetupParams{
		Database: &db.DatabaseSqlc{Db: sqlDB, Queries: queries},
		Files:    vfstest.NewMemVFS("files"),
		Username: "testuser",
		AuthKey:  dbtest.AuthKey("testpassword"), SaltSecret: dbtest.SaltSecret,
	})
	if err != nil {
		t.Fatalf("setup: %v", err)
	}
	return res.SessionToken
}

// digest mirrors how sessions are keyed at rest — the raw token is never stored.
func digest(rawToken string) string {
	sum := sha256.Sum256([]byte(rawToken))
	return hex.EncodeToString(sum[:])
}

type sessionRow struct {
	createdAt  time.Time
	expiresAt  time.Time
	lastUsedAt time.Time
}

func readSession(t *testing.T, sqlDB *sql.DB, rawToken string) sessionRow {
	t.Helper()
	var row sessionRow
	err := sqlDB.QueryRow(
		`SELECT created_at, expires_at, last_used_at FROM sessions WHERE token = $1`,
		digest(rawToken),
	).Scan(&row.createdAt, &row.expiresAt, &row.lastUsedAt)
	if err != nil {
		t.Fatalf("read session: %v", err)
	}
	return row
}

// backdate rewrites a session into a shape login cannot produce — an old
// session, one near its cap, one already dead.
func backdate(t *testing.T, sqlDB *sql.DB, rawToken string, createdAt, expiresAt, lastUsedAt time.Time) {
	t.Helper()
	res, err := sqlDB.Exec(
		`UPDATE sessions SET created_at = $1, expires_at = $2, last_used_at = $3 WHERE token = $4`,
		createdAt, expiresAt, lastUsedAt, digest(rawToken),
	)
	if err != nil {
		t.Fatalf("backdate session: %v", err)
	}
	if n, _ := res.RowsAffected(); n != 1 {
		t.Fatalf("backdate session: updated %d rows, want 1", n)
	}
}

// assertNear tolerates the sub-second drift between the pinned Go clock and
// what SQLite stores.
func assertNear(t *testing.T, got, want time.Time, what string) {
	t.Helper()
	if d := got.Sub(want); d > time.Second || d < -time.Second {
		t.Errorf("%s = %v, want ~%v (off by %v)", what, got, want, d)
	}
}

// The point of the whole change: using a session pushes its expiry out.
func TestValidateSession_RenewsExpiryOnUse(t *testing.T) {
	sqlDB, queries := newRenewalTestDB(t)
	token := newSignedInUser(t, sqlDB, queries)
	before := readSession(t, sqlDB, token)

	// Past the debounce window, so the next use renews.
	later := time.Now().Add(2 * time.Hour)
	defer authutil.SetNow(later)()

	if _, _, err := authutil.ValidateSession(context.Background(), queries, token); err != nil {
		t.Fatalf("validate: %v", err)
	}

	after := readSession(t, sqlDB, token)
	if !after.expiresAt.After(before.expiresAt) {
		t.Errorf("expires_at did not move: %v -> %v", before.expiresAt, after.expiresAt)
	}
	assertNear(t, after.expiresAt, later.Add(authutil.SessionDuration), "expires_at")
	assertNear(t, after.lastUsedAt, later, "last_used_at")
}

// Renewing on every request would make each authenticated call a write.
func TestValidateSession_DebouncesRenewal(t *testing.T) {
	sqlDB, queries := newRenewalTestDB(t)
	token := newSignedInUser(t, sqlDB, queries)
	before := readSession(t, sqlDB, token)

	// Well inside the debounce window.
	defer authutil.SetNow(time.Now().Add(authutil.SessionRenewInterval / 2))()

	for range 3 {
		if _, _, err := authutil.ValidateSession(context.Background(), queries, token); err != nil {
			t.Fatalf("validate: %v", err)
		}
	}

	after := readSession(t, sqlDB, token)
	assertNear(t, after.expiresAt, before.expiresAt, "expires_at")
	assertNear(t, after.lastUsedAt, before.lastUsedAt, "last_used_at")
}

// "Stay signed in" must not mean "signed in forever": renewal is clamped to
// SessionMaxLifetime past creation, so a leaked token still dies on schedule.
func TestValidateSession_ClampsRenewalToMaxLifetime(t *testing.T) {
	sqlDB, queries := newRenewalTestDB(t)
	token := newSignedInUser(t, sqlDB, queries)

	// A long-lived session near its cap. expires_at stays in the future so
	// GetSession still finds it.
	pinned := time.Now()
	createdAt := pinned.Add(-authutil.SessionMaxLifetime + 24*time.Hour)
	backdate(t, sqlDB, token, createdAt, pinned.Add(24*time.Hour), pinned.Add(-48*time.Hour))

	defer authutil.SetNow(pinned)()

	if _, _, err := authutil.ValidateSession(context.Background(), queries, token); err != nil {
		t.Fatalf("validate: %v", err)
	}

	after := readSession(t, sqlDB, token)
	maxExpiry := createdAt.Add(authutil.SessionMaxLifetime)
	assertNear(t, after.expiresAt, maxExpiry, "expires_at")
	if unclamped := pinned.Add(authutil.SessionDuration); !after.expiresAt.Before(unclamped) {
		t.Errorf("expires_at %v was not clamped below the unclamped %v", after.expiresAt, unclamped)
	}
}

// At the cap the expiry stops moving, and we stop writing the same value.
func TestValidateSession_StopsRenewingAtCap(t *testing.T) {
	sqlDB, queries := newRenewalTestDB(t)
	token := newSignedInUser(t, sqlDB, queries)

	// Already pinned to its cap, with the cap still a couple of days out — see
	// the note on newRenewalTestDB about staying clear of same-day expiries.
	pinned := time.Now()
	createdAt := pinned.Add(-authutil.SessionMaxLifetime + 48*time.Hour)
	staleUse := pinned.Add(-48 * time.Hour)
	backdate(t, sqlDB, token, createdAt, createdAt.Add(authutil.SessionMaxLifetime), staleUse)
	before := readSession(t, sqlDB, token)

	defer authutil.SetNow(pinned)()

	if _, _, err := authutil.ValidateSession(context.Background(), queries, token); err != nil {
		t.Fatalf("validate: %v", err)
	}

	after := readSession(t, sqlDB, token)
	assertNear(t, after.expiresAt, before.expiresAt, "expires_at")
	// last_used_at untouched proves no write happened at all, rather than a
	// write that happened to store the same expiry.
	assertNear(t, after.lastUsedAt, staleUse, "last_used_at")
}

// Renewal must never resurrect a dead session: GetSession filters it out
// before renewal is reached.
func TestValidateSession_ExpiredSessionStaysExpired(t *testing.T) {
	sqlDB, queries := newRenewalTestDB(t)
	token := newSignedInUser(t, sqlDB, queries)

	pinned := time.Now()
	expired := pinned.Add(-48 * time.Hour)
	backdate(t, sqlDB, token, pinned.Add(-31*24*time.Hour), expired, pinned.Add(-72*time.Hour))

	defer authutil.SetNow(pinned)()

	if _, _, err := authutil.ValidateSession(context.Background(), queries, token); err == nil {
		t.Fatal("expected an expired session to be rejected")
	}

	after := readSession(t, sqlDB, token)
	assertNear(t, after.expiresAt, expired, "expires_at")
}

// A session nobody uses still expires on the original fixed window.
func TestNewSession_UnusedSessionKeepsFixedWindow(t *testing.T) {
	sqlDB, queries := newRenewalTestDB(t)

	pinned := time.Now()
	restore := authutil.SetNow(pinned)
	token := newSignedInUser(t, sqlDB, queries)
	restore()

	row := readSession(t, sqlDB, token)
	assertNear(t, row.expiresAt, pinned.Add(authutil.SessionDuration), "expires_at")
	// A new session counts as just used, so the first renewal is a full
	// interval away rather than firing on the very next request.
	assertNear(t, row.lastUsedAt, pinned, "last_used_at")
}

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
