package chat

import (
	"context"
	"database/sql"
	"slices"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

// PresenceTracker counts each account's live /api/v1/events sockets and says
// who is online (#4636): an account is online from its first socket until
// Grace after its last one closes, so a phone changing networks does not
// flicker. It lives in memory alone. Nothing is stored or logged, and a
// restart starts with everyone offline until their sockets reconnect.
//
// Going online or offline publishes chat_presence_changed to the accounts
// that share a channel or direct message with the account (PresencePeers).
type PresenceTracker struct {
	database *db.DatabaseSqlc
	bus      *eventbus.Bus
	grace    time.Duration

	// publishing serializes publish, so the last event about an account
	// always says what the tracker holds now.
	publishing sync.Mutex
	mu         sync.Mutex
	// sockets is each online account's live socket count; an account in its
	// grace period stays here with 0 and a pending timer in offline.
	sockets map[int64]int
	offline map[int64]*time.Timer
}

// NewPresenceTrackerParams configures a PresenceTracker.
type NewPresenceTrackerParams struct {
	// Database finds who may hear a change. Nil publishes nothing.
	Database *db.DatabaseSqlc
	// EventBus hears chat_presence_changed. Nil publishes nothing.
	EventBus *eventbus.Bus
	// Grace is how long an account stays online after its last socket closes.
	Grace time.Duration
}

// NewPresenceTracker returns a tracker with everyone offline.
func NewPresenceTracker(params NewPresenceTrackerParams) *PresenceTracker {
	return &PresenceTracker{
		database: params.Database,
		bus:      params.EventBus,
		grace:    params.Grace,
		sockets:  map[int64]int{},
		offline:  map[int64]*time.Timer{},
	}
}

// Connect counts one more live socket for userID and returns the function
// that counts it closed, which the caller calls exactly once. A nil tracker,
// or a socket with no account behind it, counts nothing.
func (t *PresenceTracker) Connect(userID int64) (release func()) {
	if t == nil || userID == 0 {
		return func() {}
	}
	t.mu.Lock()
	count, known := t.sockets[userID]
	t.sockets[userID] = count + 1
	if timer, pending := t.offline[userID]; pending {
		timer.Stop()
		delete(t.offline, userID)
	}
	t.mu.Unlock()
	if !known {
		t.publish(userID)
	}
	var once sync.Once
	return func() { once.Do(func() { t.disconnect(userID) }) }
}

// disconnect counts one socket of userID closed, and starts its grace period
// when it was the last.
func (t *PresenceTracker) disconnect(userID int64) {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.sockets[userID]--
	if t.sockets[userID] > 0 {
		return
	}
	var timer *time.Timer
	timer = time.AfterFunc(t.grace, func() {
		t.mu.Lock()
		// A reconnect inside the grace period stopped or replaced this timer.
		if t.offline[userID] != timer {
			t.mu.Unlock()
			return
		}
		delete(t.offline, userID)
		delete(t.sockets, userID)
		t.mu.Unlock()
		t.publish(userID)
	})
	t.offline[userID] = timer
}

// Online returns the online accounts among ids, in their order.
func (t *PresenceTracker) Online(ids []int64) []int64 {
	online := []int64{}
	if t == nil {
		return online
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	for _, id := range ids {
		if _, ok := t.sockets[id]; ok {
			online = append(online, id)
		}
	}
	return online
}

// publish tells userID's peers whether it is online now. It reads the state
// when it sends rather than when it was called, so two changes racing each
// other still end on the right one. A failed lookup publishes nothing: the
// app catches up from GET /chat/presence.
func (t *PresenceTracker) publish(userID int64) {
	if t.database == nil || t.bus == nil {
		return
	}
	t.publishing.Lock()
	defer t.publishing.Unlock()
	peers, err := PresencePeers(context.Background(), t.database.Queries, userID)
	if err != nil || len(peers) == 0 {
		return
	}
	t.mu.Lock()
	_, online := t.sockets[userID]
	t.mu.Unlock()
	t.bus.Publish(eventbus.Event{Kind: eventbus.EventChatPresenceChanged, Data: eventbus.ChatPresenceChanged{
		UserID:   userID,
		Online:   online,
		Audience: peers,
	}})
}

// PresencePeers returns, in id order, the accounts that may see userID's
// presence: the other readers of every channel and direct message userID
// reads. An anonymous channel counts for no one, since a dot that comes and
// goes with an alias would unmask it, and an admin who reads none of them is
// not a peer. The relation is symmetric.
func PresencePeers(ctx context.Context, queries db.Querier, userID int64) ([]int64, error) {
	channels, err := namedReadableChannels(ctx, queries, userID)
	if err != nil {
		return nil, err
	}
	peers := []int64{}
	for _, channelID := range channels {
		audience, err := readers(ctx, queries, channelID)
		if err != nil {
			return nil, err
		}
		for _, id := range audience {
			if id != userID && !slices.Contains(peers, id) {
				peers = append(peers, id)
			}
		}
	}
	slices.Sort(peers)
	return peers, nil
}

// namedReadableChannels lists the channels and direct messages userID reads,
// anonymous ones left out.
func namedReadableChannels(ctx context.Context, queries db.Querier, userID int64) ([]int64, error) {
	rows, err := queries.ListChatChannelsForUser(ctx, sql.NullInt64{Int64: userID, Valid: true})
	if err != nil {
		return nil, err
	}
	// One row per membership row: union each channel's.
	perms := map[int64]Perms{}
	for _, row := range rows {
		if row.Anonymous == 0 {
			perms[row.ID] |= Perms(row.Permissions)
		}
	}
	channels := []int64{}
	for channelID, set := range perms {
		if set.Has(PermReadMessages) {
			channels = append(channels, channelID)
		}
	}
	return channels, nil
}

// PresenceResult is the online accounts the caller may see.
type PresenceResult struct {
	// UserIDs are the online accounts sharing a channel or direct message
	// with the caller, in id order. The caller is never among them.
	UserIDs []int64 `json:"userIds"`
}

// Presence returns the online accounts principal may see: its presence
// peers that the tracker counts online.
func Presence(ctx context.Context, database *db.DatabaseSqlc, tracker *PresenceTracker, principal accessutil.Principal) (PresenceResult, error) {
	if database == nil {
		return PresenceResult{}, accessutil.ErrNoDatabase
	}
	peers, err := PresencePeers(ctx, database.Queries, principal.UserID)
	if err != nil {
		return PresenceResult{}, err
	}
	return PresenceResult{UserIDs: tracker.Online(peers)}, nil
}
