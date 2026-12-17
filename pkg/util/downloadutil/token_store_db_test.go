package downloadutil_test

import (
	"errors"
	"net/http"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/downloadutil"
)

func newDBStores(t *testing.T) (*downloadutil.TokenStore, *downloadutil.TokenStore, *fakeClock, *dbTestInspect) {
	t.Helper()
	database := dbtest.NewDB(t)
	clock := &fakeClock{t: time.Date(2026, 12, 17, 12, 0, 0, 0, time.UTC)}
	a := downloadutil.NewTokenStore(downloadutil.NewTokenStoreParams{
		Database: database,
		TTL:      time.Minute,
		Now:      clock.now,
	})
	b := downloadutil.NewTokenStore(downloadutil.NewTokenStoreParams{
		Database: database,
		TTL:      time.Minute,
		Now:      clock.now,
	})
	return a, b, clock, &dbTestInspect{queryCount: func(query string, args ...any) int {
		var n int
		if err := database.Db.QueryRow(query, args...).Scan(&n); err != nil {
			t.Fatalf("query %s: %v", query, err)
		}
		return n
	}}
}

type dbTestInspect struct {
	queryCount func(query string, args ...any) int
}

func TestDBTokenStore_SharedLifecycleAndHashedStorage(t *testing.T) {
	storeA, storeB, clock, inspect := newDBStores(t)

	issued, err := storeA.IssueToken(downloadutil.IssueTokenParams{
		Username:        "alice",
		UserID:          7,
		FilePath:        "users/video.mp4",
		Serial:          "disk-1",
		PrivateUnlocked: true,
	})
	if err != nil {
		t.Fatalf("IssueToken on A: %v", err)
	}

	// Raw token must never appear in PostgreSQL.
	if got := inspect.queryCount(`SELECT COUNT(*) FROM download_tokens WHERE token_hash = $1`, issued.Token); got != 0 {
		t.Fatalf("raw token was stored in download_tokens")
	}
	if got := inspect.queryCount(`SELECT COUNT(*) FROM download_tokens`); got != 1 {
		t.Fatalf("expected 1 hashed row in download_tokens, got %d", got)
	}

	// Consume on B.
	got, err := storeB.ConsumeToken(downloadutil.ConsumeTokenParams{
		Token: issued.Token, FilePath: "users/video.mp4", Serial: "disk-1",
	})
	if err != nil {
		t.Fatalf("ConsumeToken on B: %v", err)
	}
	if got.Username != "alice" || got.UserID != 7 || !got.PrivateUnlocked {
		t.Fatalf("ConsumeToken on B = %+v", got)
	}

	// While in flight, advancing past 2x idle window and sweeping via IssueToken on A must keep it alive.
	clock.t = clock.t.Add(2 * downloadutil.DefaultIdleWindow)
	if _, err := storeA.IssueToken(downloadutil.IssueTokenParams{Username: "bob", UserID: 8, FilePath: "other.txt"}); err != nil {
		t.Fatalf("sweep IssueToken on A: %v", err)
	}

	// Partial release on B starts the idle window now.
	release(storeB, issued.Token, http.StatusOK, 4, "Accept-Ranges", "bytes", "Content-Length", "10")

	// Resume on A within idle window succeeds.
	clock.t = clock.t.Add(downloadutil.DefaultIdleWindow - time.Second)
	if err := consume(storeA, issued.Token); err != nil {
		t.Fatalf("resume on A within idle window: %v", err)
	}

	// Releasing final byte ends the token on both instances.
	release(storeA, issued.Token, http.StatusPartialContent, 6, "Accept-Ranges", "bytes", "Content-Range", "bytes 4-9/10")
	if err := consume(storeB, issued.Token); !errors.Is(err, downloadutil.ErrInvalidToken) {
		t.Fatalf("consume on B after completion = %v, want ErrInvalidToken", err)
	}
}

func TestDBTokenStore_MismatchRevokesAcrossInstances(t *testing.T) {
	storeA, storeB, _, _ := newDBStores(t)
	tok := issue(t, storeA)

	// Probing wrong path on B immediately revokes the token everywhere.
	_, err := storeB.ConsumeToken(downloadutil.ConsumeTokenParams{
		Token: tok, FilePath: "users/other.mp4", Serial: "disk-1",
	})
	if !errors.Is(err, downloadutil.ErrInvalidToken) {
		t.Fatalf("wrong path on B = %v, want ErrInvalidToken", err)
	}
	if err := consume(storeA, tok); !errors.Is(err, downloadutil.ErrInvalidToken) {
		t.Fatalf("token survived mismatch revocation on A: %v", err)
	}
}

func TestDBTokenStore_UnusedAndIdleExpiry(t *testing.T) {
	storeA, storeB, clock, _ := newDBStores(t)

	// Unused expiry after TTL.
	unused := issue(t, storeA)
	clock.t = clock.t.Add(time.Minute + time.Second)
	if err := consume(storeB, unused); !errors.Is(err, downloadutil.ErrInvalidToken) {
		t.Fatalf("expired unused token on B = %v, want ErrInvalidToken", err)
	}

	// Idle expiry after DefaultIdleWindow.
	started := issue(t, storeA)
	if err := consume(storeB, started); err != nil {
		t.Fatalf("consume: %v", err)
	}
	release(storeB, started, http.StatusOK, 4, "Accept-Ranges", "bytes", "Content-Length", "10")
	clock.t = clock.t.Add(downloadutil.DefaultIdleWindow + time.Second)
	if err := consume(storeA, started); !errors.Is(err, downloadutil.ErrInvalidToken) {
		t.Fatalf("idle token on A = %v, want ErrInvalidToken", err)
	}
}
