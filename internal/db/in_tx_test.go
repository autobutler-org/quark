package db_test

import (
	"context"
	"database/sql"
	"errors"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
)

// writeKey is the write every test here makes inside its transaction.
func writeKey(ctx context.Context, q db.Querier, key string) error {
	return q.UpsertPlaybackState(ctx, db.UpsertPlaybackStateParams{
		UserID:       1,
		DeviceSerial: "",
		RelPath:      key,
		PositionMs:   1000,
		DurationMs:   5000,
		Watched:      false,
		UpdatedAt:    time.Now().UTC().Truncate(time.Second),
	})
}

// keys lists what is stored outside any transaction, so it sees only what was
// committed.
func keys(t *testing.T, database *db.DatabaseSqlc) []string {
	t.Helper()
	rows, err := database.Db.QueryContext(context.Background(), `SELECT rel_path FROM playback_state WHERE user_id = 1 ORDER BY rel_path`)
	if err != nil {
		t.Fatalf("list playback state: %v", err)
	}
	defer rows.Close()
	var found []string
	for rows.Next() {
		var p string
		if err := rows.Scan(&p); err != nil {
			t.Fatalf("scan rel_path: %v", err)
		}
		found = append(found, p)
	}
	if err := rows.Err(); err != nil {
		t.Fatalf("rows: %v", err)
	}
	return found
}

func TestInTx_CommitsWhenFnReturnsNil(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	ctx := context.Background()

	err := db.InTx(ctx, database.Db, func(q db.Querier) error {
		// Read before writing inside the same transaction so GetPlaybackState
		// stays covered in this package after removing the SQLite holdover.
		if _, err := q.GetPlaybackState(ctx, db.GetPlaybackStateParams{UserID: 1, DeviceSerial: "", RelPath: "kept"}); !errors.Is(err, sql.ErrNoRows) {
			t.Errorf("GetPlaybackState before write = %v, want sql.ErrNoRows", err)
		}
		return writeKey(ctx, q, "kept")
	})
	if err != nil {
		t.Fatalf("InTx: %v", err)
	}
	if got := keys(t, database); len(got) != 1 || got[0] != "kept" {
		t.Errorf("stored keys = %v, want [kept]", got)
	}
}

func TestInTx_RollsBackAndReturnsFnErrorUnwrapped(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	ctx := context.Background()
	errSentinel := errors.New("sentinel")

	err := db.InTx(ctx, database.Db, func(q db.Querier) error {
		if err := writeKey(ctx, q, "dropped"); err != nil {
			return err
		}
		return errSentinel
	})
	// Identity, not errors.Is: callers get the callback's error itself.
	if err != errSentinel {
		t.Errorf("InTx error = %v, want the callback's own error", err)
	}
	if got := keys(t, database); len(got) != 0 {
		t.Errorf("stored keys = %v, want none after a rollback", got)
	}
}

func TestInTx_RollsBackWhenFnPanics(t *testing.T) {
	database := dbtest.NewDB(t)
	ctx := context.Background()

	func() {
		defer func() {
			if recover() == nil {
				t.Error("the panic did not propagate out of InTx")
			}
		}()
		_ = db.InTx(ctx, database.Db, func(q db.Querier) error {
			if err := writeKey(ctx, q, "dropped"); err != nil {
				t.Fatalf("write: %v", err)
			}
			panic("boom")
		})
	}()

	if got := keys(t, database); len(got) != 0 {
		t.Errorf("stored keys = %v, want none after a panic", got)
	}
	// A transaction left open would still hold the write lock, and this would
	// fail busy.
	if err := writeKey(ctx, database.Queries, "after"); err != nil {
		t.Errorf("write after the panic: %v", err)
	}
}

func TestInTx_WrapsBeginFailure(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	ctx, cancel := context.WithCancel(context.Background())
	cancel()

	called := false
	err := db.InTx(ctx, database.Db, func(db.Querier) error {
		called = true
		return nil
	})
	if !errors.Is(err, context.Canceled) {
		t.Errorf("InTx error = %v, want one wrapping context.Canceled", err)
	}
	if called {
		t.Error("the callback ran without a transaction")
	}
}
