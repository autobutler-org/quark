package eventbus

import (
	"context"
	"crypto/rand"
	"database/sql"
	"errors"
	"fmt"
	"log/slog"
	"sync"
	"sync/atomic"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/stdlib"
)

const (
	defaultRelayQueueSize     = 1024
	defaultRelayMinBackoff    = 200 * time.Millisecond
	defaultRelayMaxBackoff    = 5 * time.Second
	defaultRelayPingInterval  = 30 * time.Second
	defaultRelayNotifyTimeout = 5 * time.Second
	defaultRelayDialTimeout   = 5 * time.Second
	defaultRelayCloseTimeout  = 2 * time.Second
)

// PostgresRelayConfig configures a PostgreSQL LISTEN/NOTIFY cross-instance
// event relay (#2965).
type PostgresRelayConfig struct {
	// Bus is the local event bus wired to this relay. Required.
	Bus *Bus
	// DB is the PostgreSQL connection pool used for pg_notify and (when
	// ConnConfig is nil) to discover the listener's connection config and
	// active schema.
	DB *sql.DB
	// ConnConfig optionally supplies the pgx connection config for the
	// dedicated LISTEN connection. When nil, Run derives it from DB.
	ConnConfig *pgx.ConnConfig
	// Channel is the PostgreSQL LISTEN/NOTIFY channel name. Defaults to
	// DefaultRelayChannel ("quark_events").
	Channel string
	// Schema scopes notifications so isolated PostgreSQL schemas sharing one
	// database do not cross-deliver events. When empty and DB is set, Run
	// reads current_schema() from PostgreSQL.
	Schema string
	// OriginID uniquely identifies this instance so notifications it published
	// itself are ignored. It must be unique to this start of the process; the
	// server passes storageutil.InstanceOwner (#3088). Defaults to a random ID.
	OriginID string
	// QueueSize bounds the outbound NOTIFY queue. Defaults to 1024.
	QueueSize int
	// OnResync is invoked before publishing a local EventResync whenever the
	// listener reconnects after a drop or receives a remote resync envelope.
	OnResync func()
}

// PostgresRelay forwards locally published Bus events to peer instances via
// PostgreSQL pg_notify and delivers remote LISTEN notifications back into the
// local Bus via PublishLocal.
type PostgresRelay struct {
	bus      *Bus
	db       *sql.DB
	channel  string
	originID string
	onResync func()

	mu         sync.RWMutex
	connConfig *pgx.ConnConfig
	schema     string

	outbound     chan Event
	resyncNeeded atomic.Bool
	resyncWake   chan struct{}
	ready        chan struct{}
	readyOnce    sync.Once

	minBackoff    time.Duration
	maxBackoff    time.Duration
	pingInterval  time.Duration
	notifyTimeout time.Duration

	// Test hooks; nil in production.
	notifyFn        func(ctx context.Context, channel, payload string) error
	listenSessionFn func(ctx context.Context, onReady func(), onPayload func(string)) error
}

// NewPostgresRelay returns a PostgreSQL LISTEN/NOTIFY relay configured by cfg.
// Call Run to start listening and publishing.
func NewPostgresRelay(cfg PostgresRelayConfig) *PostgresRelay {
	channel := cfg.Channel
	if channel == "" {
		channel = DefaultRelayChannel
	}
	originID := cfg.OriginID
	if originID == "" {
		originID = rand.Text()
	}
	queueSize := cfg.QueueSize
	if queueSize <= 0 {
		queueSize = defaultRelayQueueSize
	}
	var connCfg *pgx.ConnConfig
	if cfg.ConnConfig != nil {
		connCfg = cfg.ConnConfig.Copy()
	}
	return &PostgresRelay{
		bus:           cfg.Bus,
		db:            cfg.DB,
		channel:       channel,
		originID:      originID,
		onResync:      cfg.OnResync,
		connConfig:    connCfg,
		schema:        cfg.Schema,
		outbound:      make(chan Event, queueSize),
		resyncWake:    make(chan struct{}, 1),
		ready:         make(chan struct{}),
		minBackoff:    defaultRelayMinBackoff,
		maxBackoff:    defaultRelayMaxBackoff,
		pingInterval:  defaultRelayPingInterval,
		notifyTimeout: defaultRelayNotifyTimeout,
	}
}

// OriginID returns this relay's unique instance identifier.
func (r *PostgresRelay) OriginID() string { return r.originID }

// WaitReady blocks until the initial LISTEN succeeds or ctx is done.
func (r *PostgresRelay) WaitReady(ctx context.Context) error {
	select {
	case <-r.ready:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

// Enqueue queues a locally published event for cross-instance delivery. It
// never blocks; if the outbound queue is full, it coalesces into a resync
// signal.
func (r *PostgresRelay) Enqueue(evt Event) {
	select {
	case r.outbound <- evt:
		return
	default:
	}
	r.signalResync()
}

// Run attaches the relay to its Bus, runs the outbound pg_notify worker and
// the dedicated PostgreSQL LISTEN loop until ctx is canceled, and detaches on
// exit.
func (r *PostgresRelay) Run(ctx context.Context) {
	if r.bus == nil {
		return
	}
	// Resolve schema and listener config upfront when DB is ready so the first
	// published notification already carries the right schema tag.
	if r.listenSessionFn == nil && (r.currentConnConfig() == nil || r.currentSchema() == "") && r.db != nil {
		if err := r.discoverPostgres(ctx); err != nil && ctx.Err() == nil {
			slog.Warn("eventbus: initial PostgreSQL relay config discovery failed", "err", err)
		}
	}

	r.bus.SetRelay(r)
	defer r.bus.clearRelay(r)

	var wg sync.WaitGroup
	wg.Add(2)
	go func() {
		defer wg.Done()
		r.publishLoop(ctx)
	}()
	go func() {
		defer wg.Done()
		r.listenLoop(ctx)
	}()
	wg.Wait()
}

func (r *PostgresRelay) signalResync() {
	r.resyncNeeded.Store(true)
	select {
	case r.resyncWake <- struct{}{}:
	default:
	}
}

func (r *PostgresRelay) markReady() {
	r.readyOnce.Do(func() { close(r.ready) })
}

func (r *PostgresRelay) currentSchema() string {
	r.mu.RLock()
	defer r.mu.RUnlock()
	return r.schema
}

func (r *PostgresRelay) currentConnConfig() *pgx.ConnConfig {
	r.mu.RLock()
	defer r.mu.RUnlock()
	if r.connConfig == nil {
		return nil
	}
	return r.connConfig.Copy()
}

func (r *PostgresRelay) discoverPostgres(ctx context.Context) error {
	if r.db == nil {
		return errors.New("eventbus: PostgreSQL database is nil")
	}
	dialCtx, cancel := context.WithTimeout(ctx, defaultRelayDialTimeout)
	defer cancel()
	cfg, schema, err := extractPostgresConfig(dialCtx, r.db)
	if err != nil {
		return err
	}
	r.mu.Lock()
	if r.connConfig == nil {
		r.connConfig = cfg
	}
	if r.schema == "" {
		r.schema = schema
	}
	r.mu.Unlock()
	return nil
}

func (r *PostgresRelay) publishLoop(ctx context.Context) {
	backoff := r.minBackoff
	for {
		if r.resyncNeeded.Swap(false) {
			dropped := 1 + r.drainOutbound()
			if err := r.notifyResync(ctx, dropped); err != nil {
				if ctx.Err() != nil {
					return
				}
				slog.Warn("eventbus: relay resync notify failed", "channel", r.channel, "err", err)
				r.resyncNeeded.Store(true)
				if !sleepContext(ctx, backoff) {
					return
				}
				backoff = min(backoff*2, r.maxBackoff)
				continue
			}
			backoff = r.minBackoff
			continue
		}
		select {
		case <-ctx.Done():
			return
		case <-r.resyncWake:
		case evt := <-r.outbound:
			if err := r.notifyEvent(ctx, evt); err != nil {
				if ctx.Err() != nil {
					return
				}
				slog.Warn("eventbus: relay notify failed; coalescing resync", "kind", evt.Kind, "err", err)
				r.resyncNeeded.Store(true)
				if !sleepContext(ctx, backoff) {
					return
				}
				backoff = min(backoff*2, r.maxBackoff)
				continue
			}
			backoff = r.minBackoff
		}
	}
}

func (r *PostgresRelay) drainOutbound() int {
	drained := 0
	for {
		select {
		case <-r.outbound:
			drained++
		default:
			return drained
		}
	}
}

func (r *PostgresRelay) notifyEvent(ctx context.Context, evt Event) error {
	payload, err := EncodeRelayPayload(r.originID, r.currentSchema(), evt)
	if err != nil {
		slog.Warn("eventbus: failed to encode event for relay; sending resync", "kind", evt.Kind, "err", err)
		return r.notifyResync(ctx, 1)
	}
	return r.sendNotify(ctx, string(payload))
}

func (r *PostgresRelay) notifyResync(ctx context.Context, dropped int) error {
	payload, err := EncodeResyncPayload(r.originID, r.currentSchema(), dropped)
	if err != nil {
		return err
	}
	return r.sendNotify(ctx, string(payload))
}

func (r *PostgresRelay) sendNotify(ctx context.Context, payload string) error {
	notifyCtx, cancel := context.WithTimeout(ctx, r.notifyTimeout)
	defer cancel()
	if r.notifyFn != nil {
		return r.notifyFn(notifyCtx, r.channel, payload)
	}
	if r.db == nil {
		return errors.New("eventbus: PostgreSQL database is nil")
	}
	// Raw SQL exception: PostgreSQL's built-in pg_notify(channel, payload)
	// function is runtime pub/sub transport with no backing schema table.
	_, err := r.db.ExecContext(notifyCtx, `SELECT pg_notify($1, $2)`, r.channel, payload)
	return err
}

func (r *PostgresRelay) listenLoop(ctx context.Context) {
	backoff := r.minBackoff
	needsResync := false
	for ctx.Err() == nil {
		connected := false
		err := r.runListenSession(ctx, func() {
			connected = true
			backoff = r.minBackoff
			if needsResync {
				needsResync = false
				r.triggerLocalResync(1)
			}
			r.markReady()
		}, r.handleNotification)
		if ctx.Err() != nil {
			return
		}
		if err != nil {
			slog.Warn("eventbus: relay listener disconnected", "channel", r.channel, "err", err)
		}
		// Any drop or failed connect means peer events may have been missed
		// while not listening, so the next successful LISTEN triggers a local
		// resync (multi-instance audit E4, E11).
		needsResync = true
		if connected {
			backoff = r.minBackoff
		}
		if !sleepContext(ctx, backoff) {
			return
		}
		backoff = min(backoff*2, r.maxBackoff)
	}
}

func (r *PostgresRelay) runListenSession(ctx context.Context, onReady func(), onPayload func(string)) error {
	if r.listenSessionFn != nil {
		return r.listenSessionFn(ctx, onReady, onPayload)
	}
	connCfg := r.currentConnConfig()
	if connCfg == nil {
		if err := r.discoverPostgres(ctx); err != nil {
			return err
		}
		connCfg = r.currentConnConfig()
	}
	// Clear any inherited OnNotification callback (for example from a cloned
	// stdlib connection) so pgx.ConnectConfig binds its own notification buffer
	// to this dedicated LISTEN connection.
	connCfg.OnNotification = nil
	dialCtx, cancel := context.WithTimeout(ctx, defaultRelayDialTimeout)
	conn, err := pgx.ConnectConfig(dialCtx, connCfg)
	cancel()
	if err != nil {
		return fmt.Errorf("connect LISTEN connection: %w", err)
	}
	defer func() {
		closeCtx, closeCancel := context.WithTimeout(context.Background(), defaultRelayCloseTimeout)
		_ = conn.Close(closeCtx)
		closeCancel()
	}()

	listenCtx, listenCancel := context.WithTimeout(ctx, defaultRelayDialTimeout)
	_, err = conn.Exec(listenCtx, "LISTEN "+pgx.Identifier{r.channel}.Sanitize())
	listenCancel()
	if err != nil {
		return fmt.Errorf("LISTEN %s: %w", r.channel, err)
	}
	onReady()

	for {
		waitCtx, waitCancel := context.WithTimeout(ctx, r.pingInterval)
		notification, err := conn.WaitForNotification(waitCtx)
		waitCancel()
		if err != nil {
			if ctx.Err() != nil {
				return ctx.Err()
			}
			if errors.Is(err, context.DeadlineExceeded) && !conn.IsClosed() {
				pingCtx, pingCancel := context.WithTimeout(ctx, r.notifyTimeout)
				pingErr := conn.Ping(pingCtx)
				pingCancel()
				if pingErr != nil {
					return fmt.Errorf("ping LISTEN connection: %w", pingErr)
				}
				continue
			}
			return fmt.Errorf("wait for notification: %w", err)
		}
		if notification != nil {
			onPayload(notification.Payload)
		}
	}
}

func (r *PostgresRelay) handleNotification(payload string) {
	env, evt, err := DecodeRelayPayload([]byte(payload))
	if err != nil {
		slog.Warn("eventbus: failed to decode relayed payload; triggering resync", "err", err)
		r.triggerLocalResync(1)
		return
	}
	if env.OriginID == r.originID {
		return
	}
	schema := r.currentSchema()
	if schema != "" && env.Schema != "" && env.Schema != schema {
		return
	}
	if evt.Kind == EventResync {
		dropped := 1
		if resync, ok := evt.Data.(Resync); ok && resync.Dropped > 0 {
			dropped = resync.Dropped
		}
		r.triggerLocalResync(dropped)
		return
	}
	r.bus.PublishLocal(evt)
}

func (r *PostgresRelay) triggerLocalResync(dropped int) {
	if dropped <= 0 {
		dropped = 1
	}
	if r.onResync != nil {
		r.onResync()
	}
	r.bus.PublishLocal(Event{
		Kind: EventResync,
		Data: Resync{Dropped: dropped},
	})
}

func extractPostgresConfig(ctx context.Context, sqlDB *sql.DB) (*pgx.ConnConfig, string, error) {
	conn, err := sqlDB.Conn(ctx)
	if err != nil {
		return nil, "", fmt.Errorf("acquire PostgreSQL connection: %w", err)
	}
	defer conn.Close()

	var schema string
	if err := conn.QueryRowContext(ctx, `SELECT current_schema()`).Scan(&schema); err != nil {
		return nil, "", fmt.Errorf("read current PostgreSQL schema: %w", err)
	}
	var cfg *pgx.ConnConfig
	if err := conn.Raw(func(driverConn any) error {
		stdlibConn, ok := driverConn.(*stdlib.Conn)
		if !ok {
			return errors.New("unexpected database driver connection type")
		}
		cfg = stdlibConn.Conn().Config().Copy()
		cfg.OnNotification = nil
		return nil
	}); err != nil {
		return nil, "", fmt.Errorf("read PostgreSQL connection config: %w", err)
	}
	return cfg, schema, nil
}

func sleepContext(ctx context.Context, d time.Duration) bool {
	timer := time.NewTimer(d)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return false
	case <-timer.C:
		return true
	}
}
