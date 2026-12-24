// Package ratelimitutil provides a per-IP token-bucket rate limiter for
// protecting sensitive endpoints (e.g. login, setup, recover) from brute-force
// and credential-stuffing attacks, and LoginGuard, which locks out an address
// or account after repeated failed sign-ins (#1861).
package ratelimitutil

import (
	"context"
	"database/sql"
	"errors"
	"log/slog"
	"net"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"golang.org/x/time/rate"
)

const (
	// DefaultRate is the number of requests allowed per second per IP.
	DefaultRate rate.Limit = 5
	// DefaultBurst is the maximum burst size for a single IP.
	DefaultBurst = 10
	// cleanupInterval is how often expired entries are removed from the map.
	cleanupInterval = 5 * time.Minute
	// ttl is how long an idle IP entry is kept before being removed.
	ttl = 15 * time.Minute
)

// Limiter holds per-IP rate limiters.
type Limiter struct {
	mu      sync.Mutex
	entries map[string]*entry
	r       rate.Limit
	b       int
}

// New returns a Limiter with the default rate and burst.
func New() *Limiter {
	return NewWithRate(DefaultRate, DefaultBurst)
}

// NewWithRate returns a Limiter with custom rate (per second) and burst.
func NewWithRate(r rate.Limit, b int) *Limiter {
	l := &Limiter{
		entries: make(map[string]*entry),
		r:       r,
		b:       b,
	}
	go l.cleanup()
	return l
}

// Allow returns true if the request from ip is within the rate limit.
func (l *Limiter) Allow(ip string) bool {
	l.mu.Lock()
	defer l.mu.Unlock()

	e, ok := l.entries[ip]
	if !ok {
		e = &entry{limiter: rate.NewLimiter(l.r, l.b)}
		l.entries[ip] = e
	}
	e.lastSeen = time.Now()
	return e.limiter.Allow()
}

// AllowN returns true if n tokens are available for ip.
func (l *Limiter) AllowN(ip string, n int) bool {
	l.mu.Lock()
	defer l.mu.Unlock()

	e, ok := l.entries[ip]
	if !ok {
		e = &entry{limiter: rate.NewLimiter(l.r, l.b)}
		l.entries[ip] = e
	}
	e.lastSeen = time.Now()
	return e.limiter.AllowN(time.Now(), n)
}

// cleanup periodically removes entries that haven't been seen for ttl duration.
func (l *Limiter) cleanup() {
	ticker := time.NewTicker(cleanupInterval)
	defer ticker.Stop()
	for range ticker.C {
		l.mu.Lock()
		for ip, e := range l.entries {
			if time.Since(e.lastSeen) > ttl {
				delete(l.entries, ip)
			}
		}
		l.mu.Unlock()
	}
}

// ExtractIP returns the client IP from a raw address string, stripping the port.
// Falls back to the full address if parsing fails.
func ExtractIP(addr string) string {
	if host, _, err := net.SplitHostPort(addr); err == nil {
		return host
	}
	return addr
}

// LoginGuard defaults. A person mistyping a password a few times never meets
// a lockout; a guesser meets one after PairThreshold tries and waits twice as
// long after each further miss, up to MaxLockout.
const (
	// DefaultPairThreshold is the failures one address may make against one
	// account before it is locked out of that account.
	DefaultPairThreshold = 5
	// DefaultIPThreshold is the failures one address may make across every
	// account before it is locked out of all of them.
	DefaultIPThreshold = 20
	// DefaultAccountThreshold is the failures one account may take from every
	// address before addresses it has not signed in from are locked out of it.
	DefaultAccountThreshold = 50
	// DefaultBaseLockout is the first lockout's length.
	DefaultBaseLockout = 30 * time.Second
	// DefaultMaxLockout caps a lockout, so none is permanent.
	DefaultMaxLockout = 15 * time.Minute
	// DefaultFailureReset is how long after its last failure, with no lockout
	// running, a count is forgotten.
	DefaultFailureReset = time.Hour
	// DefaultKnownAddressTTL is how long an account remembers an address it
	// successfully signed in from when backed by PostgreSQL (#2967).
	DefaultKnownAddressTTL = 30 * 24 * time.Hour
	// maxGuardRecords bounds the failure table. An attacker picks the
	// usernames and, on IPv6, a lot of addresses, so a spray can reach the
	// bound; a full table makes room rather than stop counting (#2833).
	maxGuardRecords = 50_000
)

// LoginGuard counts failed sign-ins per (account, address), per address and
// per account, and locks a key out with exponential backoff once its count
// crosses a threshold. Every lockout expires.
//
// When backed by Database, failure counts, lockouts and known sign-in addresses
// are stored in PostgreSQL keyed only by SHA-256 digests so lockout thresholds
// hold identically across instances without persisting plaintext usernames or
// IP addresses (#2967). When Database is nil, state stays in memory.
// Accounts are keyed by the username as typed, whether or not one exists, so
// a lockout says nothing about which usernames are real.
//
// A nil *LoginGuard checks nothing and records nothing.
type LoginGuard struct {
	db        *db.DatabaseSqlc
	mu        sync.Mutex
	now       func() time.Time
	namespace string
	policy    LoginGuardParams
	records   map[string]*guardRecord
	known     map[string]map[string]struct{}
	lastSweep time.Time
}

// LoginGuardParams configures a LoginGuard. A zero field takes its default.
type LoginGuardParams struct {
	// Database, when set, persists hashed lockout state in PostgreSQL so
	// multiple instances enforce shared lockout thresholds (#2967). Nil keeps
	// state in memory.
	Database *db.DatabaseSqlc
	// KeyNamespace isolates lockout counters from other guards sharing the same
	// PostgreSQL tables (e.g. "opds" so a misconfigured reading app never locks
	// out main Quark sign-ins). Empty uses the default namespace.
	KeyNamespace string
	// Now is the clock; nil means time.Now.
	Now              func() time.Time
	PairThreshold    int
	IPThreshold      int
	AccountThreshold int
	BaseLockout      time.Duration
	MaxLockout       time.Duration
	FailureReset     time.Duration
}

// LoginAttempt names who is signing in and from where.
type LoginAttempt struct {
	// Account is the username as the caller typed it.
	Account string
	// IP is the client address, without a port.
	IP string
}

// LoginCheckResult is Check's answer.
type LoginCheckResult struct {
	// RetryAfter is how long until the attempt may be made, zero when it may
	// be made now.
	RetryAfter time.Duration
}

// NewLoginGuard returns an empty LoginGuard.
func NewLoginGuard(params LoginGuardParams) *LoginGuard {
	now := params.Now
	if now == nil {
		now = time.Now
	}
	var database *db.DatabaseSqlc
	if params.Database != nil && params.Database.Db != nil {
		database = params.Database
	}
	return &LoginGuard{
		db:        database,
		now:       now,
		namespace: params.KeyNamespace,
		policy:    withDefaults(params),
		records:   make(map[string]*guardRecord),
		known:     make(map[string]map[string]struct{}),
	}
}

// Check reports how long the attempt must wait: the longest lockout running
// on its pair, its address, or — unless the account has signed in from this
// address before — its account.
func (g *LoginGuard) Check(a LoginAttempt) LoginCheckResult {
	if g == nil {
		return LoginCheckResult{}
	}
	if g.db != nil {
		return g.checkDB(a)
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	now := g.now()
	account, ip := accountKey(a.Account), addressKey(a.IP)
	var wait time.Duration
	for _, key := range g.keysFor(account, ip, true) {
		if r, ok := g.records[key]; ok {
			wait = max(wait, r.lockedUntil.Sub(now))
		}
	}
	return LoginCheckResult{RetryAfter: wait}
}

// RecordFailure counts a failed sign-in against the attempt's pair, address
// and account, starting or lengthening a lockout on any that cross their
// threshold.
func (g *LoginGuard) RecordFailure(a LoginAttempt) {
	if g == nil {
		return
	}
	if g.db != nil {
		g.recordFailureDB(a)
		return
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	now := g.now()
	g.sweep(now)
	account, ip := accountKey(a.Account), addressKey(a.IP)
	thresholds := []int{g.policy.PairThreshold, g.policy.IPThreshold, g.policy.AccountThreshold}
	keys := g.keysFor(account, ip, false)
	if len(g.records)+len(keys) > maxGuardRecords {
		g.evict(now)
	}
	for i, key := range keys {
		r, ok := g.records[key]
		if !ok {
			r = &guardRecord{}
			g.records[key] = r
		}
		if r.stale(now, g.policy.FailureReset) {
			*r = guardRecord{}
		}
		r.failures++
		r.lastFailure = now
		if over := r.failures - thresholds[i]; over >= 0 {
			r.lockedUntil = now.Add(backoff(g.policy.BaseLockout, g.policy.MaxLockout, over))
		}
	}
}

// RecordSuccess forgets the pair's failures and remembers the address as one
// the account signs in from, which exempts it from the account-wide lockout.
// The address's own count stands: one right guess among many wrong ones does
// not clear a sprayer.
func (g *LoginGuard) RecordSuccess(a LoginAttempt) {
	if g == nil {
		return
	}
	if g.db != nil {
		g.recordSuccessDB(a)
		return
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	account, ip := accountKey(a.Account), addressKey(a.IP)
	delete(g.records, g.scopedKey(pairKey(account, ip)))
	if g.known[account] == nil {
		g.known[account] = make(map[string]struct{})
	}
	g.known[account][ip] = struct{}{}
}

// keysFor lists the attempt's pair, address and account keys, in that order.
// When checking, the account key is left out for an address the account has
// signed in from.
func (g *LoginGuard) keysFor(account, ip string, checking bool) []string {
	keys := []string{g.scopedKey(pairKey(account, ip)), g.scopedKey("ip\x00" + ip)}
	if _, known := g.known[account][ip]; checking && known {
		return keys
	}
	return append(keys, g.scopedKey("account\x00"+account))
}

func (g *LoginGuard) scopedKey(key string) string {
	if g.namespace == "" {
		return key
	}
	return g.namespace + "\x00" + key
}

// sweep drops forgotten records, at most once a minute.
func (g *LoginGuard) sweep(now time.Time) {
	if now.Sub(g.lastSweep) < time.Minute {
		return
	}
	g.lastSweep = now
	for key, r := range g.records {
		if r.stale(now, g.policy.FailureReset) {
			delete(g.records, key)
		}
	}
}

func (g *LoginGuard) checkDB(a LoginAttempt) LoginCheckResult {
	ctx := context.Background()
	now := g.now().UTC()
	account, ip := accountKey(a.Account), addressKey(a.IP)
	pairHash := guardDigest(g.scopedKey(pairKey(account, ip)))
	ipHash := guardDigest(g.scopedKey("ip\x00" + ip))
	accountHash := guardDigest(g.scopedKey("account\x00" + account))

	known, err := g.db.Queries.IsLoginGuardKnown(ctx, db.IsLoginGuardKnownParams{
		PairHash: guardDigest(g.scopedKey(knownPairKey(account, ip))),
		Now:      now,
	})
	if err != nil {
		slog.Warn("auth: failed to check known login address", "err", err)
	}
	rows, err := g.db.Queries.GetLoginGuardRecords(ctx, db.GetLoginGuardRecordsParams{
		PairHash:    pairHash,
		IpHash:      ipHash,
		AccountHash: accountHash,
	})
	if err != nil {
		slog.Warn("auth: failed to read login lockout records", "err", err)
		return LoginCheckResult{}
	}
	var wait time.Duration
	for _, row := range rows {
		if known && row.KeyHash == accountHash {
			continue
		}
		wait = max(wait, row.LockedUntil.Sub(now))
	}
	return LoginCheckResult{RetryAfter: wait}
}

func (g *LoginGuard) recordFailureDB(a LoginAttempt) {
	ctx := context.Background()
	now := g.now().UTC()
	account, ip := accountKey(a.Account), addressKey(a.IP)

	type target struct {
		hash      string
		threshold int
	}
	targets := []target{
		{hash: guardDigest(g.scopedKey(pairKey(account, ip))), threshold: g.policy.PairThreshold},
		{hash: guardDigest(g.scopedKey("ip\x00" + ip)), threshold: g.policy.IPThreshold},
		{hash: guardDigest(g.scopedKey("account\x00" + account)), threshold: g.policy.AccountThreshold},
	}
	slices.SortFunc(targets, func(x, y target) int { return strings.Compare(x.hash, y.hash) })

	unlockedEpoch := time.Unix(0, 0).UTC()
	if err := db.InTx(ctx, g.db.Db, func(q db.Querier) error {
		for _, t := range targets {
			rec, err := q.GetLoginGuardRecordForUpdate(ctx, t.hash)
			var failures int64
			lockedUntil := unlockedEpoch
			switch {
			case err == nil:
				r := guardRecord{
					failures:    int(rec.Failures),
					lastFailure: rec.LastFailure,
					lockedUntil: rec.LockedUntil,
				}
				if !r.stale(now, g.policy.FailureReset) {
					failures = rec.Failures
					lockedUntil = rec.LockedUntil
				}
			case !errors.Is(err, sql.ErrNoRows):
				return err
			}
			failures++
			if over := int(failures) - t.threshold; over >= 0 {
				lockedUntil = now.Add(backoff(g.policy.BaseLockout, g.policy.MaxLockout, over))
			}
			if err := q.UpsertLoginGuardRecord(ctx, db.UpsertLoginGuardRecordParams{
				KeyHash:     t.hash,
				Failures:    failures,
				LastFailure: now,
				LockedUntil: lockedUntil,
			}); err != nil {
				return err
			}
		}
		return nil
	}); err != nil {
		slog.Warn("auth: failed to record login failure", "err", err)
	}

	g.maybeSweepDB(ctx, now)
}

func (g *LoginGuard) recordSuccessDB(a LoginAttempt) {
	ctx := context.Background()
	now := g.now().UTC()
	account, ip := accountKey(a.Account), addressKey(a.IP)
	pairHash := guardDigest(g.scopedKey(pairKey(account, ip)))
	knownHash := guardDigest(g.scopedKey(knownPairKey(account, ip)))

	if err := db.InTx(ctx, g.db.Db, func(q db.Querier) error {
		if err := q.DeleteLoginGuardRecord(ctx, pairHash); err != nil {
			return err
		}
		return q.UpsertLoginGuardKnown(ctx, db.UpsertLoginGuardKnownParams{
			PairHash:  knownHash,
			LastSeen:  now,
			ExpiresAt: now.Add(DefaultKnownAddressTTL),
		})
	}); err != nil {
		slog.Warn("auth: failed to record login success", "err", err)
	}
}

func (g *LoginGuard) maybeSweepDB(ctx context.Context, now time.Time) {
	g.mu.Lock()
	due := now.Sub(g.lastSweep) >= time.Minute
	if due {
		g.lastSweep = now
	}
	g.mu.Unlock()
	if !due {
		return
	}
	if err := g.db.Queries.SweepLoginGuardRecords(ctx, db.SweepLoginGuardRecordsParams{
		Now:    now,
		Cutoff: now.Add(-g.policy.FailureReset),
	}); err != nil {
		slog.Warn("auth: failed to sweep login lockout records", "err", err)
	}
	if err := g.db.Queries.SweepLoginGuardKnown(ctx, now); err != nil {
		slog.Warn("auth: failed to sweep known login addresses", "err", err)
	}
	count, err := g.db.Queries.CountLoginGuardRecords(ctx)
	if err != nil {
		return
	}
	if excess := count - (maxGuardRecords - maxGuardRecords/10); count > maxGuardRecords && excess > 0 {
		if err := g.db.Queries.EvictLoginGuardRecords(ctx, db.EvictLoginGuardRecordsParams{
			Now:   now,
			Limit: int32(excess),
		}); err != nil {
			slog.Warn("auth: failed to evict excess login lockout records", "err", err)
		}
	}
}
