package accessutil_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"sync"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
)

// get asks the cache for the fixture's account as of seq.
func (f fixture) get(t *testing.T, cache *accessutil.Cache, bus *eventbus.Bus, userID int64, seq uint64) accessutil.CacheGetResult {
	t.Helper()
	result, err := cache.Get(accessutil.CacheGetParams{
		Ctx:      context.Background(),
		Database: f.database,
		Storage:  f.storage,
		Bus:      bus,
		UserID:   userID,
		Seq:      seq,
	})
	if err != nil {
		t.Fatalf("Get: %v", err)
	}
	return result
}

// Two hundred sockets of one account hearing the same change go to the
// database once between them (#2764). Run under -race.
func TestCacheOneRefillPerChange(t *testing.T) {
	f := newFixture(t)
	f.grant(t, f.userID, "", "shared", accessutil.Read)
	bus := eventbus.New()
	cache := accessutil.NewCache(accessutil.CacheParams{})
	bus.Publish(eventbus.Event{Kind: eventbus.EventAccessChanged})
	seq := bus.Seq()

	var wg sync.WaitGroup
	for range 200 {
		wg.Go(func() {
			result, err := cache.Get(accessutil.CacheGetParams{
				Ctx: context.Background(), Database: f.database, Storage: f.storage,
				Bus: bus, UserID: f.userID, Seq: seq,
			})
			if err != nil || !result.Active || !result.Access.Check("", "shared", accessutil.Read).Readable {
				t.Errorf("Get = %+v, %v; want bob active and able to read shared", result, err)
			}
		})
	}
	wg.Wait()
	if got := cache.Refills(); got != 1 {
		t.Fatalf("Refills() = %d after one change, want 1", got)
	}

	// An event published before that refill started needs nothing new.
	f.get(t, cache, bus, f.userID, seq-1)
	if got := cache.Refills(); got != 1 {
		t.Fatalf("Refills() = %d for an older event, want still 1", got)
	}
}

// A grant revoked and announced is gone from the next answer for the event
// that announced it: the cache never hands back a snapshot older than the
// event it is asked about.
func TestCacheRevocationTakesEffectAtItsEvent(t *testing.T) {
	f := newFixture(t)
	f.grant(t, f.userID, "", "shared", accessutil.Read)
	bus := eventbus.New()
	cache := accessutil.NewCache(accessutil.CacheParams{})
	bus.Publish(eventbus.Event{Kind: eventbus.EventAccessChanged})
	if !f.get(t, cache, bus, f.userID, bus.Seq()).Access.Check("", "shared", accessutil.Read).Readable {
		t.Fatal("bob cannot read shared before the revocation")
	}

	if _, err := f.database.Queries.DeleteUserPathAccess(context.Background(), db.DeleteUserPathAccessParams{
		UserID: sql.NullInt64{Int64: f.userID, Valid: true}, RelPath: "shared",
	}); err != nil {
		t.Fatal(err)
	}
	bus.Publish(eventbus.Event{Kind: eventbus.EventAccessChanged, Path: "shared"})
	if f.get(t, cache, bus, f.userID, bus.Seq()).Access.Check("", "shared", accessutil.Read).Readable {
		t.Fatal("bob can still read shared after the access_changed that revoked it")
	}
}

// An account turned off, or whose role changed, reads as such from the next
// answer, so its streams can close.
func TestCacheReportsStatusAndRole(t *testing.T) {
	f := newFixture(t)
	bus := eventbus.New()
	cache := accessutil.NewCache(accessutil.CacheParams{})
	bus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	if got := f.get(t, cache, bus, f.userID, bus.Seq()); !got.Active || got.Access.Principal().IsAdmin {
		t.Fatalf("got %+v, want bob active and not an admin", got)
	}

	ctx := context.Background()
	if err := f.database.Queries.SetUserAdmin(ctx, db.SetUserAdminParams{IsAdmin: 1, Username: "bob"}); err != nil {
		t.Fatal(err)
	}
	bus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	if got := f.get(t, cache, bus, f.userID, bus.Seq()); !got.Active || !got.Access.Principal().IsAdmin {
		t.Fatalf("got %+v, want bob active and an admin", got)
	}

	if _, err := f.database.Queries.SetUserStatus(ctx, db.SetUserStatusParams{
		ToStatus: authutil.StatusDisabled, Username: "bob", FromStatus: authutil.StatusActive,
	}); err != nil {
		t.Fatal(err)
	}
	bus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	if got := f.get(t, cache, bus, f.userID, bus.Seq()); got.Active {
		t.Fatalf("got %+v, want bob inactive once disabled", got)
	}

	if got := f.get(t, cache, bus, 9999, bus.Seq()); got.Active {
		t.Fatalf("got %+v for an account that does not exist, want inactive", got)
	}
}

// A load that fails is an error for everyone waiting on it and is not kept:
// a stream fails closed rather than filter against nothing.
func TestCacheFailsClosed(t *testing.T) {
	f := newFixture(t)
	bus := eventbus.New()
	cache := accessutil.NewCache(accessutil.CacheParams{})
	bus.Publish(eventbus.Event{Kind: eventbus.EventAccessChanged})
	_, err := cache.Get(accessutil.CacheGetParams{
		Ctx: context.Background(), Bus: bus, UserID: f.userID, Seq: bus.Seq(),
	})
	if err == nil {
		t.Fatal("Get with no database succeeded")
	}
	if got := f.get(t, cache, bus, f.userID, bus.Seq()); !got.Active {
		t.Fatalf("got %+v after a failed load, want a fresh load", got)
	}
}

// The cache holds at most Capacity accounts; one pushed out loads again.
func TestCacheIsBounded(t *testing.T) {
	f := newFixture(t)
	carol := createUser(t, f.database, "carol")
	bus := eventbus.New()
	cache := accessutil.NewCache(accessutil.CacheParams{Capacity: 1})
	bus.Publish(eventbus.Event{Kind: eventbus.EventAccessChanged})
	seq := bus.Seq()

	f.get(t, cache, bus, f.userID, seq)
	f.get(t, cache, bus, carol, seq)
	f.get(t, cache, bus, f.userID, seq)
	if got := cache.Refills(); got != 3 {
		t.Fatalf("Refills() = %d, want 3: bob was evicted for carol", got)
	}
}

// TestCacheHoldsUpToItsCapacity: a cache of two keeps two accounts, so asking
// for both again goes to the database for neither.
func TestCacheHoldsUpToItsCapacity(t *testing.T) {
	f := newFixture(t)
	carol := createUser(t, f.database, "carol")
	bus := eventbus.New()
	cache := accessutil.NewCache(accessutil.CacheParams{Capacity: 2})
	bus.Publish(eventbus.Event{Kind: eventbus.EventAccessChanged})
	seq := bus.Seq()

	f.get(t, cache, bus, f.userID, seq)
	f.get(t, cache, bus, carol, seq)
	f.get(t, cache, bus, f.userID, seq)
	f.get(t, cache, bus, carol, seq)
	if got := cache.Refills(); got != 2 {
		t.Fatalf("Refills() = %d, want 2: both accounts fit", got)
	}
}

// TestCacheRefillCoversEventsAlreadyOnTheBus: a refill asked for an older
// event is tagged with the newest one already published, so asking about that
// newest event next needs no second load.
func TestCacheRefillCoversEventsAlreadyOnTheBus(t *testing.T) {
	f := newFixture(t)
	bus := eventbus.New()
	cache := accessutil.NewCache(accessutil.CacheParams{})
	for range 3 {
		bus.Publish(eventbus.Event{Kind: eventbus.EventAccessChanged})
	}

	f.get(t, cache, bus, f.userID, bus.Seq()-2)
	f.get(t, cache, bus, f.userID, bus.Seq())
	if got := cache.Refills(); got != 1 {
		t.Fatalf("Refills() = %d, want 1: the first load already saw every event", got)
	}
}

// TestCacheInvalidateDropsCachedSnapshots verifies that Invalidate forces a
// fresh database reload even when the caller asks for the same sequence number
// (#2965).
func TestCacheInvalidateDropsCachedSnapshots(t *testing.T) {
	f := newFixture(t)
	f.grant(t, f.userID, "", "shared", accessutil.Read)
	bus := eventbus.New()
	cache := accessutil.NewCache(accessutil.CacheParams{})
	bus.Publish(eventbus.Event{Kind: eventbus.EventAccessChanged})
	seq := bus.Seq()

	if !f.get(t, cache, bus, f.userID, seq).Access.Check("", "shared", accessutil.Read).Readable {
		t.Fatal("bob cannot read shared before revoke")
	}
	if _, err := f.database.Queries.DeleteUserPathAccess(context.Background(), db.DeleteUserPathAccessParams{
		UserID: sql.NullInt64{Int64: f.userID, Valid: true}, RelPath: "shared",
	}); err != nil {
		t.Fatal(err)
	}

	cache.Invalidate()
	if f.get(t, cache, bus, f.userID, seq).Access.Check("", "shared", accessutil.Read).Readable {
		t.Fatal("bob can still read shared after Cache.Invalidate()")
	}
	if got := cache.Refills(); got != 2 {
		t.Fatalf("Refills() = %d, want 2 after Invalidate", got)
	}
}

// TestFilterEventAfterRelayRoundTrip proves audit E3: private Audience,
// Direct, and UserID fields survive the PostgreSQL NOTIFY wire envelope so
// FilterEvent scopes relayed chat, job, vault, and feed events identically on
// peer instances (#2965).
func TestFilterEventAfterRelayRoundTrip(t *testing.T) {
	f := newFixture(t)
	otherID := createUser(t, f.database, "carol")
	adminID := createUser(t, f.database, "admin-u")
	f.grant(t, f.userID, "", "shared/clip.mkv", accessutil.Read)

	bob := f.load(t, accessutil.Principal{UserID: f.userID})
	carol := f.load(t, accessutil.Principal{UserID: otherID})
	admin := f.load(t, accessutil.Principal{UserID: adminID, IsAdmin: true})

	roundTrip := func(evt eventbus.Event) eventbus.Event {
		t.Helper()
		raw, err := eventbus.EncodeRelayPayload("origin-a", "public", evt)
		if err != nil {
			t.Fatalf("EncodeRelayPayload(%s): %v", evt.Kind, err)
		}
		_, decoded, err := eventbus.DecodeRelayPayload(raw)
		if err != nil {
			t.Fatalf("DecodeRelayPayload(%s): %v", evt.Kind, err)
		}
		return decoded
	}

	chatMsg := roundTrip(eventbus.Event{
		Kind: eventbus.EventChatMessageCreated,
		Data: eventbus.ChatMessageChanged{ChannelID: 5, MessageID: 9, Audience: []int64{f.userID}},
	})
	if !accessutil.FilterEvent(accessutil.FilterEventParams{Access: bob, Event: chatMsg}).Deliver {
		t.Fatal("relayed chat_message_created did not reach audience member bob")
	}
	if accessutil.FilterEvent(accessutil.FilterEventParams{Access: carol, Event: chatMsg}).Deliver {
		t.Fatal("relayed chat_message_created leaked to non-member carol")
	}
	if accessutil.FilterEvent(accessutil.FilterEventParams{Access: admin, Event: chatMsg}).Deliver {
		t.Fatal("relayed chat_message_created leaked to non-member admin")
	}

	directChan := roundTrip(eventbus.Event{
		Kind: eventbus.EventChatChannelChanged,
		Data: eventbus.ChatChannelChanged{ChannelID: 6, Audience: []int64{f.userID}, Direct: true},
	})
	if !accessutil.FilterEvent(accessutil.FilterEventParams{Access: bob, Event: directChan}).Deliver {
		t.Fatal("relayed direct chat_channel_changed did not reach bob")
	}
	if accessutil.FilterEvent(accessutil.FilterEventParams{Access: admin, Event: directChan}).Deliver {
		t.Fatal("relayed direct chat_channel_changed leaked to non-member admin")
	}

	jobEvt := roundTrip(eventbus.Event{
		Kind: eventbus.EventJobCompleted,
		Data: jobutil.Job{
			ID:     11,
			Kind:   "video_transcode",
			Status: jobutil.StatusCompleted,
			Params: json.RawMessage(`{"serial":"","relPath":"shared/clip.mkv"}`),
			Error:  "host diagnostic",
			UserID: f.userID,
		},
	})
	bobJob := accessutil.FilterEvent(accessutil.FilterEventParams{Access: bob, Event: jobEvt})
	if !bobJob.Deliver {
		t.Fatal("relayed job_completed did not reach its creator bob")
	}
	if got, ok := bobJob.Event.Data.(jobutil.Job); !ok || got.Error != "" {
		t.Fatalf("bob got %#v, want jobutil.Job with redacted error", bobJob.Event.Data)
	}
	if accessutil.FilterEvent(accessutil.FilterEventParams{Access: carol, Event: jobEvt}).Deliver {
		t.Fatal("relayed job_completed leaked to carol")
	}
	adminJob := accessutil.FilterEvent(accessutil.FilterEventParams{Access: admin, Event: jobEvt})
	if !adminJob.Deliver || adminJob.Event.Data.(jobutil.Job).Error != "host diagnostic" {
		t.Fatalf("admin got %+v, want job with full error", adminJob)
	}

	feedSynced := roundTrip(eventbus.Event{
		Kind: eventbus.EventFeedSynced,
		Data: eventbus.FeedSynced{
			FeedsPolled: 2,
			NewEntries:  5,
			Feeds: []eventbus.FeedSyncResult{
				{FeedID: 1, UserID: f.userID, NewEntries: 2},
				{FeedID: 2, UserID: otherID, NewEntries: 3},
			},
		},
	})
	bobFeed := accessutil.FilterEvent(accessutil.FilterEventParams{Access: bob, Event: feedSynced})
	if !bobFeed.Deliver {
		t.Fatal("relayed feed_synced did not reach bob")
	}
	if synced := bobFeed.Event.Data.(eventbus.FeedSynced); len(synced.Feeds) != 1 || synced.Feeds[0].FeedID != 1 || synced.NewEntries != 2 {
		t.Fatalf("bob got %+v, want only feed 1 with 2 new entries", synced)
	}

	vaultEvt := roundTrip(eventbus.Event{
		Kind: eventbus.EventVaultChanged,
		Data: eventbus.VaultChanged{ItemID: 4, UserID: f.userID},
	})
	if !accessutil.FilterEvent(accessutil.FilterEventParams{Access: bob, Event: vaultEvt}).Deliver {
		t.Fatal("relayed vault_changed did not reach bob")
	}
	if accessutil.FilterEvent(accessutil.FilterEventParams{Access: admin, Event: vaultEvt}).Deliver {
		t.Fatal("relayed vault_changed leaked to admin")
	}
}
