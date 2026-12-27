package db

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"log/slog"
	"time"

	"github.com/jackc/pgx/v5/stdlib"
)

const (
	// instanceLockWait covers a restart whose predecessor is still going down,
	// and one whose host vanished: the database notices that within about 30 s
	// (DetectDeadInstanceSession).
	instanceLockWait = 45 * time.Second
	// instanceLockRetry is how often a taken lock is tried again.
	instanceLockRetry = 500 * time.Millisecond
	// instanceLockCheck is how often a held lock's connection is checked.
	instanceLockCheck = 10 * time.Second
)

// ErrInstanceIDInUse says another running process holds the instance id.
var ErrInstanceIDInUse = errors.New("another running instance uses this instance id")

// InstanceLock holds one instance id for the life of the process, as a
// PostgreSQL session advisory lock on a connection of its own. The database
// frees it when that connection ends, however the process went.
type InstanceLock struct {
	cancel context.CancelFunc
	done   chan struct{}
}

// LockInstanceIDParams configures [LockInstanceID].
type LockInstanceIDParams struct {
	Database   *DatabaseSqlc
	InstanceID string
	// Wait is how long to wait for a taken id. Zero means 45 s.
	Wait time.Duration
}

// LockInstanceID claims an instance id for this process (#5625), so a second
// process started with the same one cannot delete the first one's scratch
// files. It returns [ErrInstanceIDInUse] when the id is still taken after
// Wait.
func LockInstanceID(ctx context.Context, params LockInstanceIDParams) (*InstanceLock, error) {
	wait := params.Wait
	if wait == 0 {
		wait = instanceLockWait
	}
	deadline := time.Now().Add(wait)
	waiting := false
	for {
		conn, err := claimInstanceID(ctx, params.Database.Db, params.InstanceID)
		if err == nil {
			holdCtx, cancel := context.WithCancel(context.WithoutCancel(ctx))
			lock := &InstanceLock{cancel: cancel, done: make(chan struct{})}
			go lock.hold(holdCtx, params.Database.Db, conn, params.InstanceID)
			return lock, nil
		}
		if !errors.Is(err, ErrInstanceIDInUse) || time.Now().After(deadline) {
			return nil, err
		}
		if !waiting {
			waiting = true
			slog.Warn("instance: the instance id is in use; waiting for the other process to stop",
				"id", params.InstanceID, "wait", wait)
		}
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-time.After(instanceLockRetry):
		}
	}
}

// Release frees the id and waits until its connection is closed.
func (l *InstanceLock) Release() {
	if l == nil {
		return
	}
	l.cancel()
	<-l.done
}

// hold keeps the lock's connection until ctx is done, and claims the id again
// when the connection breaks, as when the database restarts. An id someone
// else took in between is logged and tried again rather than fatal: it may be
// this process's own old session, which the database has not given up yet.
func (l *InstanceLock) hold(ctx context.Context, sqlDB *sql.DB, conn *sql.Conn, id string) {
	defer close(l.done)
	defer func() { endSession(conn) }() // conn changes when the id is claimed again
	ticker := time.NewTicker(instanceLockCheck)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
		if conn != nil {
			if conn.PingContext(ctx) == nil || ctx.Err() != nil {
				continue
			}
			endSession(conn)
			conn = nil
		}
		again, err := claimInstanceID(ctx, sqlDB, id)
		if err != nil {
			if ctx.Err() == nil {
				slog.Warn("instance: the instance id is not locked right now; trying again", "id", id, "err", err)
			}
			continue
		}
		conn = again
	}
}

// claimInstanceID takes the lock on a connection it returns, which holds it.
func claimInstanceID(ctx context.Context, sqlDB *sql.DB, id string) (*sql.Conn, error) {
	conn, err := sqlDB.Conn(ctx)
	if err != nil {
		return nil, fmt.Errorf("lock the instance id: %w", err)
	}
	queries := New(conn)
	err = queries.DetectDeadInstanceSession(ctx)
	locked := false
	if err == nil {
		locked, err = queries.TryLockInstanceID(ctx, id)
	}
	switch {
	case err != nil:
		err = fmt.Errorf("lock the instance id: %w", err)
	case !locked:
		err = ErrInstanceIDInUse
	default:
		return conn, nil
	}
	endSession(conn)
	return nil, err
}

// endSession closes the connection itself, which frees its lock and drops its
// session settings. The pool finds it closed and opens another in its place.
func endSession(conn *sql.Conn) {
	if conn == nil {
		return
	}
	_ = conn.Raw(func(driverConn any) error {
		if c, ok := driverConn.(*stdlib.Conn); ok {
			return c.Close()
		}
		return nil
	})
	_ = conn.Close()
}
