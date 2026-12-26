package feeds

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/gin-gonic/gin"
)

func httpFetcherForServer(t *testing.T, host string, srv *httptest.Server, nowFn func() time.Time) safeFetcher {
	t.Helper()
	return safeFetcher{
		lookup: publicLookup(t, host),
		dial: func(ctx context.Context, network, addr string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, network, srv.Listener.Addr().String())
		},
		now: nowFn,
	}
}

func addTestFeed(t *testing.T, queries db.Querier, userID int64, rawURL string, lookup IPLookup) Feed {
	t.Helper()
	res, err := Add(AddParams{
		Ctx:     context.Background(),
		Queries: queries,
		UserID:  userID,
		URL:     rawURL,
		Lookup:  lookup,
	})
	if err != nil {
		t.Fatalf("Add(%s): %v", rawURL, err)
	}
	return res.Feed
}

func drainBus(ch <-chan eventbus.Event) []eventbus.Event {
	var out []eventbus.Event
	for {
		select {
		case evt := <-ch:
			out = append(out, evt)
		default:
			return out
		}
	}
}

func TestSyncEngine_ConditionalGETAndCacheControlAndJitter(t *testing.T) {
	database := dbtest.NewDB(t)
	bob := newAccount(t, database, "bob")
	bus := eventbus.New()
	events, unsub := bus.Subscribe("sync-cond")
	defer unsub()

	now := time.Date(2026, 6, 15, 10, 0, 0, 0, time.UTC)
	var step atomic.Int32
	var gotIfNoneMatch, gotIfModifiedSince string

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch step.Load() {
		case 0:
			w.Header().Set("Content-Type", "application/rss+xml")
			w.Header().Set("ETag", `"v1"`)
			w.Header().Set("Last-Modified", "Mon, 15 Jun 2026 09:55:00 GMT")
			w.Header().Set("Cache-Control", "public, max-age=60")
			_, _ = io.WriteString(w, `<rss version="2.0"><channel>
				<title>Site Title</title>
				<link>https://feeds.example/</link>
				<image><url>https://feeds.example/icon.png</url></image>
				<item><guid>g1</guid><title>Post 1</title><link>https://feeds.example/1</link><description>Body 1</description></item>
			</channel></rss>`)
		case 1:
			gotIfNoneMatch = r.Header.Get("If-None-Match")
			gotIfModifiedSince = r.Header.Get("If-Modified-Since")
			w.Header().Set("Cache-Control", "max-age=7200")
			w.WriteHeader(http.StatusNotModified)
			// Any accidental body on 304 must never be parsed.
			_, _ = io.WriteString(w, "<broken")
		default:
			w.Header().Set("Cache-Control", "max-age=99999999")
			w.WriteHeader(http.StatusNotModified)
		}
	}))
	t.Cleanup(srv.Close)

	lookup := publicLookup(t, "feeds.example")
	feed := addTestFeed(t, database.Queries, bob, "http://feeds.example/rss.xml?token=secret-tok", lookup)

	engine := NewSyncEngine(SyncConfig{
		Database:        database,
		EventBus:        bus,
		PollInterval:    time.Hour,
		MaxPollInterval: 24 * time.Hour,
		PollJitter:      10 * time.Minute,
		Lookup:          lookup,
		Fetcher:         httpFetcherForServer(t, "feeds.example", srv, func() time.Time { return now }),
		Now:             func() time.Time { return now },
		RandFloat64:     func() float64 { return 0.5 }, // 5 minutes jitter
	})

	// First sync: 200 OK, fills empty metadata, stores validators, honors floor max(1h, 60s) + 5m jitter.
	ctx := context.Background()
	sum1, err := engine.SyncDue(ctx)
	if err != nil {
		t.Fatalf("first SyncDue: %v", err)
	}
	if sum1.FeedsPolled != 1 || sum1.NewEntries != 1 || sum1.NotModified != 0 || sum1.Failures != 0 || !sum1.Feeds[0].FirstSync {
		t.Fatalf("sum1 = %+v", sum1)
	}

	got1, err := Get(GetParams{Ctx: ctx, Queries: database.Queries, UserID: bob, ID: feed.ID})
	if err != nil {
		t.Fatal(err)
	}
	if got1.Feed.Title != "Site Title" || got1.Feed.SiteLink != "https://feeds.example/" || got1.Feed.Icon != "https://feeds.example/icon.png" {
		t.Fatalf("metadata = %+v", got1.Feed)
	}
	if got1.Feed.ETag != `"v1"` || got1.Feed.LastModified != "Mon, 15 Jun 2026 09:55:00 GMT" {
		t.Fatalf("validators = %+v", got1.Feed)
	}
	wantNext1 := now.Add(time.Hour + 5*time.Minute)
	if got1.Feed.NextFetchAt == nil || !got1.Feed.NextFetchAt.Equal(wantNext1) {
		t.Fatalf("nextFetchAt = %v, want %v", got1.Feed.NextFetchAt, wantNext1)
	}

	// Verify SyncDue skips feed before next_fetch_at.
	now = now.Add(30 * time.Minute)
	skipped, err := engine.SyncDue(ctx)
	if err != nil || skipped.FeedsPolled != 0 {
		t.Fatalf("early SyncDue = %+v %v", skipped, err)
	}

	// Second sync: due now; server answers 304 with max-age=7200 and omits validators (must keep existing).
	step.Store(1)
	now = wantNext1
	sum2, err := engine.SyncDue(ctx)
	if err != nil {
		t.Fatalf("second SyncDue: %v", err)
	}
	if gotIfNoneMatch != `"v1"` || gotIfModifiedSince != "Mon, 15 Jun 2026 09:55:00 GMT" {
		t.Fatalf("conditional headers = %q / %q", gotIfNoneMatch, gotIfModifiedSince)
	}
	if sum2.FeedsPolled != 1 || sum2.NotModified != 1 || sum2.NewEntries != 0 || sum2.Feeds[0].FirstSync {
		t.Fatalf("sum2 = %+v", sum2)
	}
	got2, _ := Get(GetParams{Ctx: ctx, Queries: database.Queries, UserID: bob, ID: feed.ID})
	if got2.Feed.ETag != `"v1"` || got2.Feed.LastModified != "Mon, 15 Jun 2026 09:55:00 GMT" {
		t.Fatalf("validators lost on 304: %+v", got2.Feed)
	}
	wantNext2 := now.Add(2*time.Hour + 5*time.Minute)
	if !got2.Feed.NextFetchAt.Equal(wantNext2) {
		t.Fatalf("nextFetchAt after 2h max-age = %v, want %v", got2.Feed.NextFetchAt, wantNext2)
	}

	// Third sync: huge max-age must clamp at MaxPollInterval (24h) + jitter.
	step.Store(2)
	now = wantNext2
	if _, err := engine.SyncDue(ctx); err != nil {
		t.Fatal(err)
	}
	got3, _ := Get(GetParams{Ctx: ctx, Queries: database.Queries, UserID: bob, ID: feed.ID})
	wantNext3 := now.Add(24*time.Hour + 5*time.Minute)
	if !got3.Feed.NextFetchAt.Equal(wantNext3) {
		t.Fatalf("nextFetchAt clamped = %v, want %v", got3.Feed.NextFetchAt, wantNext3)
	}

	streamEvents := drainBus(events)
	var syncedEvents []eventbus.FeedSynced
	var changedEvents []eventbus.FeedChanged
	for _, ev := range streamEvents {
		switch ev.Kind {
		case eventbus.EventFeedSynced:
			syncedEvents = append(syncedEvents, ev.Data.(eventbus.FeedSynced))
		case eventbus.EventFeedChanged:
			changedEvents = append(changedEvents, ev.Data.(eventbus.FeedChanged))
		}
	}
	if len(syncedEvents) != 3 || len(changedEvents) != 1 {
		t.Fatalf("syncedEvents=%d changedEvents=%d", len(syncedEvents), len(changedEvents))
	}
}

func TestSyncEngine_BackoffRetryAfterFailingAndRecovery(t *testing.T) {
	database := dbtest.NewDB(t)
	bob := newAccount(t, database, "bob")
	bus := eventbus.New()
	events, unsub := bus.Subscribe("sync-backoff")
	defer unsub()

	now := time.Date(2026, 6, 15, 10, 0, 0, 0, time.UTC)
	var mode atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch mode.Load() {
		case 0: // 500 -> exponential base (15m)
			w.WriteHeader(http.StatusInternalServerError)
		case 1: // 429 with delta-seconds Retry-After (7200s = 2h > 30m backoff)
			w.Header().Set("Retry-After", "7200")
			w.WriteHeader(http.StatusTooManyRequests)
		case 2: // 503 with HTTP-date Retry-After (3h > 1h backoff)
			w.Header().Set("Retry-After", now.Add(3*time.Hour).UTC().Format(http.TimeFormat))
			w.WriteHeader(http.StatusServiceUnavailable)
		default:
			w.WriteHeader(http.StatusNotModified)
		}
	}))
	t.Cleanup(srv.Close)

	lookup := publicLookup(t, "feeds.example")
	feed := addTestFeed(t, database.Queries, bob, "http://feeds.example/rss.xml?token=secret-tok", lookup)

	engine := NewSyncEngine(SyncConfig{
		Database:         database,
		EventBus:         bus,
		PollInterval:     time.Hour,
		PollJitter:       -1, // disable jitter for exact backoff assertions
		BackoffBase:      15 * time.Minute,
		BackoffMax:       24 * time.Hour,
		FailureThreshold: 3,
		Lookup:           lookup,
		Fetcher:          httpFetcherForServer(t, "feeds.example", srv, func() time.Time { return now }),
		Now:              func() time.Time { return now },
	})

	ctx := context.Background()

	// Failure 1 (500): 15m backoff, failing=false.
	mode.Store(0)
	s1, _ := engine.SyncDue(ctx)
	if s1.Failures != 1 || s1.Feeds[0].Failing {
		t.Fatalf("failure 1 summary = %+v", s1)
	}
	f1, _ := Get(GetParams{Ctx: ctx, Queries: database.Queries, UserID: bob, ID: feed.ID})
	if f1.Feed.ConsecutiveFailures != 1 || f1.Feed.Failing || f1.Feed.LastError != "server returned HTTP 500" || !f1.Feed.NextFetchAt.Equal(now.Add(15*time.Minute)) {
		t.Fatalf("feed after failure 1 = %+v", f1.Feed)
	}

	// Failure 2 (429 Retry-After: 7200): 2h floor overrides 30m exponential backoff.
	mode.Store(1)
	now = *f1.Feed.NextFetchAt
	_, _ = engine.SyncDue(ctx)
	f2, _ := Get(GetParams{Ctx: ctx, Queries: database.Queries, UserID: bob, ID: feed.ID})
	if f2.Feed.ConsecutiveFailures != 2 || f2.Feed.Failing || !f2.Feed.NextFetchAt.Equal(now.Add(2*time.Hour)) {
		t.Fatalf("feed after failure 2 = %+v", f2.Feed)
	}

	// Failure 3 (503 Retry-After HTTP-date +3h): reaches FailureThreshold=3 -> failing=true.
	mode.Store(2)
	now = *f2.Feed.NextFetchAt
	s3, _ := engine.SyncDue(ctx)
	if !s3.Feeds[0].Failed || !s3.Feeds[0].Failing {
		t.Fatalf("failure 3 summary = %+v", s3)
	}
	f3, _ := Get(GetParams{Ctx: ctx, Queries: database.Queries, UserID: bob, ID: feed.ID})
	if f3.Feed.ConsecutiveFailures != 3 || !f3.Feed.Failing || !f3.Feed.NextFetchAt.Equal(now.Add(3*time.Hour)) {
		t.Fatalf("feed after failure 3 = %+v", f3.Feed)
	}

	// Recovery on 304: resets failures, failing=false, last_error="".
	mode.Store(3)
	now = *f3.Feed.NextFetchAt
	s4, _ := engine.SyncDue(ctx)
	if s4.NotModified != 1 || s4.Failures != 0 || s4.Feeds[0].Failing {
		t.Fatalf("recovery summary = %+v", s4)
	}
	f4, _ := Get(GetParams{Ctx: ctx, Queries: database.Queries, UserID: bob, ID: feed.ID})
	if f4.Feed.ConsecutiveFailures != 0 || f4.Feed.Failing || f4.Feed.LastError != "" || !f4.Feed.NextFetchAt.Equal(now.Add(time.Hour)) {
		t.Fatalf("feed after recovery = %+v", f4.Feed)
	}

	// Check emitted EventFeedChanged on initial failure, failing transition, and recovery.
	var changedCount int
	for _, ev := range drainBus(events) {
		if ev.Kind == eventbus.EventFeedChanged {
			changedCount++
		}
	}
	if changedCount < 3 {
		t.Fatalf("expected >=3 EventFeedChanged events on error/failing/recovery transitions, got %d", changedCount)
	}
}

func TestSyncEngine_ParseFailureIsolatedAndNoTokenLeak(t *testing.T) {
	database := dbtest.NewDB(t)
	bob := newAccount(t, database, "bob")
	bus := eventbus.New()
	events, unsub := bus.Subscribe("sync-privacy")
	defer unsub()

	const secretTok = "super-secret-feed-token"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/broken":
			w.Header().Set("Content-Type", "application/xml")
			_, _ = io.WriteString(w, `<html><body>Maintenance</body></html>`)
		case "/healthy":
			w.Header().Set("Content-Type", "application/rss+xml")
			_, _ = io.WriteString(w, `<rss version="2.0"><channel><title>Healthy</title><item><guid>h1</guid><title>OK</title></item></channel></rss>`)
		case "/err500":
			w.WriteHeader(http.StatusInternalServerError)
		}
	}))
	t.Cleanup(srv.Close)

	now := time.Date(2026, 6, 15, 10, 0, 0, 0, time.UTC)
	lookup := publicLookup(t, "feeds.example")
	broken := addTestFeed(t, database.Queries, bob, "http://feeds.example/broken?token="+secretTok, lookup)
	healthy := addTestFeed(t, database.Queries, bob, "http://feeds.example/healthy?token="+secretTok, lookup)
	err500 := addTestFeed(t, database.Queries, bob, "http://feeds.example/err500?token="+secretTok, lookup)

	engine := NewSyncEngine(SyncConfig{
		Database:         database,
		EventBus:         bus,
		PollJitter:       -1,
		FailureThreshold: 1,
		Lookup:           lookup,
		Fetcher:          httpFetcherForServer(t, "feeds.example", srv, func() time.Time { return now }),
		Now:              func() time.Time { return now },
	})

	sum, err := engine.SyncDue(context.Background())
	if err != nil {
		t.Fatalf("SyncDue: %v", err)
	}
	if sum.FeedsPolled != 3 || sum.Failures != 2 || sum.NewEntries != 1 {
		t.Fatalf("sum = %+v", sum)
	}

	brokenRow, _ := Get(GetParams{Ctx: context.Background(), Queries: database.Queries, UserID: bob, ID: broken.ID})
	errRow, _ := Get(GetParams{Ctx: context.Background(), Queries: database.Queries, UserID: bob, ID: err500.ID})
	healthyRow, _ := Get(GetParams{Ctx: context.Background(), Queries: database.Queries, UserID: bob, ID: healthy.ID})
	if !brokenRow.Feed.Failing || brokenRow.Feed.LastError != "could not parse feed" {
		t.Fatalf("broken feed = %+v", brokenRow.Feed)
	}
	if !errRow.Feed.Failing || errRow.Feed.LastError != "server returned HTTP 500" {
		t.Fatalf("500 feed = %+v", errRow.Feed)
	}
	if healthyRow.Feed.Failing || healthyRow.Feed.Title != "Healthy" {
		t.Fatalf("healthy feed = %+v", healthyRow.Feed)
	}

	sumRaw, _ := json.Marshal(sum)
	if strings.Contains(string(sumRaw), secretTok) || strings.Contains(string(sumRaw), "feeds.example") {
		t.Fatalf("SyncSummary leaked URL/token: %s", sumRaw)
	}
	for _, ev := range drainBus(events) {
		raw, _ := json.Marshal(ev)
		if strings.Contains(string(raw), secretTok) || strings.Contains(string(raw), "feeds.example") || strings.Contains(string(raw), "Healthy") {
			t.Fatalf("event leaked URL/token/title: %s", raw)
		}
	}
}

func TestSyncEngine_DedupeSanitizeAndImages(t *testing.T) {
	database := dbtest.NewDB(t)
	bob := newAccount(t, database, "bob")

	var buildNum atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		n := buildNum.Load()
		w.Header().Set("Content-Type", "application/rss+xml")
		_, _ = fmt.Fprintf(w, `<rss version="2.0"><channel><title>Tech</title>
			<item>
				<guid>stable-1</guid>
				<title>Stable GUID Post</title>
				<link>https://feeds.example/posts/stable</link>
				<description><![CDATA[<p>Hello <script>evil()</script><img src="/img/pic.png" alt="Pic"></p>]]></description>
			</item>
			<item>
				<guid>regen-build-%d</guid>
				<title>Regenerated GUID Post</title>
				<link>https://feeds.example/posts/regen</link>
				<description><![CDATA[<p>Same body across builds</p>]]></description>
			</item>
			<item>
				<title>No GUID Post</title>
				<link>https://feeds.example/posts/noguid</link>
				<description><![CDATA[<p>Hash fallback body</p>]]></description>
			</item>
		</channel></rss>`, n)
	}))
	t.Cleanup(srv.Close)

	now := time.Date(2026, 6, 15, 10, 0, 0, 0, time.UTC)
	lookup := publicLookup(t, "feeds.example")
	feed := addTestFeed(t, database.Queries, bob, "http://feeds.example/feed.xml?token=priv", lookup)

	engine := NewSyncEngine(SyncConfig{
		Database:   database,
		PollJitter: -1,
		Lookup:     lookup,
		Fetcher:    httpFetcherForServer(t, "feeds.example", srv, func() time.Time { return now }),
		Now:        func() time.Time { return now },
	})

	ctx := context.Background()
	s1, err := engine.SyncFeed(ctx, bob, feed.ID, false)
	if err != nil || s1.NewEntries != 3 {
		t.Fatalf("first sync = %+v %v", s1, err)
	}

	// Second build regenerates GUID of item 2, omits GUID of item 3, keeps item 1 GUID.
	buildNum.Store(2)
	s2, err := engine.SyncFeed(ctx, bob, feed.ID, false)
	if err != nil || s2.NewEntries != 0 {
		t.Fatalf("second sync inserted duplicates: %+v %v", s2, err)
	}

	entries, err := database.Queries.ListFeedEntries(ctx, feed.ID)
	if err != nil || len(entries) != 3 {
		t.Fatalf("stored entries = %d %v", len(entries), err)
	}

	var stable db.FeedEntry
	var noGUID db.FeedEntry
	for _, e := range entries {
		switch e.Title {
		case "Stable GUID Post":
			stable = e
		case "No GUID Post":
			noGUID = e
		}
	}
	if strings.Contains(stable.Content, "<script") || strings.Contains(stable.Content, "src=") || !strings.Contains(stable.Content, "data-quark-image=") {
		t.Fatalf("sanitized content = %q", stable.Content)
	}
	if strings.Contains(stable.Content, "priv") || strings.Contains(stable.Url, "priv") {
		t.Fatalf("content/url leaked token: %q %q", stable.Content, stable.Url)
	}
	if !strings.HasPrefix(noGUID.Guid, "hash:") {
		t.Fatalf("missing guid did not get synthetic hash: %q", noGUID.Guid)
	}

	imgs, err := database.Queries.ListFeedEntryImages(ctx, stable.ID)
	if err != nil || len(imgs) != 1 {
		t.Fatalf("entry images = %+v %v", imgs, err)
	}
	if imgs[0].OriginalUrl != "https://feeds.example/img/pic.png" || !strings.Contains(stable.Content, imgs[0].ImageKey) {
		t.Fatalf("image row = %+v content=%q", imgs[0], stable.Content)
	}

	// Deleting feed cascades cleanly through feed_entries and feed_entry_images.
	if _, err := Delete(DeleteParams{Ctx: ctx, Queries: database.Queries, UserID: bob, ID: feed.ID}); err != nil {
		t.Fatal(err)
	}
	leftImgs, err := database.Queries.ListFeedEntryImages(ctx, stable.ID)
	if err != nil || len(leftImgs) != 0 {
		t.Fatalf("images survived feed delete: %+v %v", leftImgs, err)
	}
}

func TestSyncEngine_RetentionCountAndAgeExemptsStarred(t *testing.T) {
	database := dbtest.NewDB(t)
	bob := newAccount(t, database, "bob")

	now := time.Date(2026, 6, 15, 10, 0, 0, 0, time.UTC)
	var batch atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/rss+xml")
		if batch.Load() == 0 {
			_, _ = io.WriteString(w, `<rss version="2.0"><channel><title>Cap</title>
				<item><guid>e1</guid><title>Oldest</title><pubDate>Mon, 01 Jun 2026 10:00:00 +0000</pubDate></item>
				<item><guid>e2</guid><title>Old 2</title><pubDate>Mon, 02 Jun 2026 10:00:00 +0000</pubDate></item>
				<item><guid>e3</guid><title>Mid</title><pubDate>Mon, 03 Jun 2026 10:00:00 +0000</pubDate></item>
				<item><guid>e4</guid><title>Newest</title><pubDate>Mon, 04 Jun 2026 10:00:00 +0000</pubDate></item>
			</channel></rss>`)
			return
		}
		_, _ = io.WriteString(w, `<rss version="2.0"><channel><title>Cap</title>
			<item><guid>e5</guid><title>Fresh</title><pubDate>Mon, 10 Sep 2026 10:00:00 +0000</pubDate></item>
		</channel></rss>`)
	}))
	t.Cleanup(srv.Close)

	lookup := publicLookup(t, "feeds.example")
	feed := addTestFeed(t, database.Queries, bob, "http://feeds.example/rss.xml", lookup)

	// First sync without cap so we can star e1 before retention runs.
	seedEngine := NewSyncEngine(SyncConfig{
		Database:          database,
		PollJitter:        -1,
		MaxEntriesPerFeed: -1,
		MaxEntryAge:       -1,
		Lookup:            lookup,
		Fetcher:           httpFetcherForServer(t, "feeds.example", srv, func() time.Time { return now }),
		Now:               func() time.Time { return now },
	})
	ctx := context.Background()
	if _, err := seedEngine.SyncFeed(ctx, bob, feed.ID, false); err != nil {
		t.Fatal(err)
	}
	seeded, _ := database.Queries.ListFeedEntries(ctx, feed.ID)
	if len(seeded) != 4 {
		t.Fatalf("seeded = %d, want 4", len(seeded))
	}
	var e1ID int64
	for _, e := range seeded {
		if e.Guid == "e1" {
			e1ID = e.ID
		}
	}
	if err := database.Queries.UpsertFeedEntryStarred(ctx, db.UpsertFeedEntryStarredParams{
		UserID: bob, EntryID: e1ID, Starred: true,
	}); err != nil {
		t.Fatal(err)
	}

	// Count cap = 2 unstarred entries + starred e1 must survive!
	capEngine := NewSyncEngine(SyncConfig{
		Database:          database,
		PollJitter:        -1,
		MaxEntriesPerFeed: 2,
		MaxEntryAge:       90 * 24 * time.Hour,
		Lookup:            lookup,
		Fetcher:           httpFetcherForServer(t, "feeds.example", srv, func() time.Time { return now }),
		Now:               func() time.Time { return now },
	})
	if _, err := capEngine.SyncFeed(ctx, bob, feed.ID, false); err != nil {
		t.Fatal(err)
	}
	afterCap, _ := database.Queries.ListFeedEntries(ctx, feed.ID)
	gotGUIDs := map[string]bool{}
	for _, e := range afterCap {
		gotGUIDs[e.Guid] = true
	}
	if len(afterCap) != 3 || !gotGUIDs["e1"] || !gotGUIDs["e3"] || !gotGUIDs["e4"] || gotGUIDs["e2"] {
		t.Fatalf("after count cap = %+v", gotGUIDs)
	}

	// Advance clock past 90d age window and sync batch 1: e3/e4 expire, starred e1 + fresh e5 stay.
	batch.Store(1)
	now = time.Date(2026, 9, 15, 10, 0, 0, 0, time.UTC)
	ageEngine := NewSyncEngine(SyncConfig{
		Database:          database,
		PollJitter:        -1,
		MaxEntriesPerFeed: 2,
		MaxEntryAge:       90 * 24 * time.Hour,
		Lookup:            lookup,
		Fetcher:           httpFetcherForServer(t, "feeds.example", srv, func() time.Time { return now }),
		Now:               func() time.Time { return now },
	})
	if _, err := ageEngine.SyncFeed(ctx, bob, feed.ID, false); err != nil {
		t.Fatal(err)
	}
	afterAge, _ := database.Queries.ListFeedEntries(ctx, feed.ID)
	ageGUIDs := map[string]bool{}
	for _, e := range afterAge {
		ageGUIDs[e.Guid] = true
	}
	if len(afterAge) != 2 || !ageGUIDs["e1"] || !ageGUIDs["e5"] {
		t.Fatalf("after age cap = %+v", ageGUIDs)
	}
}

type gatedFakeFetcher struct {
	mu       sync.Mutex
	inFlight int
	maxSeen  int
	twoHit   chan struct{}
	release  chan struct{}
	once     sync.Once
}

func (g *gatedFakeFetcher) FetchFeed(ctx context.Context, req feedFetchRequest) (feedFetchResponse, error) {
	g.mu.Lock()
	g.inFlight++
	if g.inFlight > g.maxSeen {
		g.maxSeen = g.inFlight
	}
	if g.inFlight == 2 {
		g.once.Do(func() { close(g.twoHit) })
	}
	g.mu.Unlock()

	defer func() {
		g.mu.Lock()
		g.inFlight--
		g.mu.Unlock()
	}()

	select {
	case <-ctx.Done():
		return feedFetchResponse{}, ctx.Err()
	case <-g.release:
	}

	return feedFetchResponse{
		FinalURL:    req.URL,
		StatusCode:  http.StatusOK,
		ContentType: "application/rss+xml",
		Body:        []byte(`<rss version="2.0"><channel><title>Concurrent</title></channel></rss>`),
	}, nil
}

func TestSyncEngine_BoundedConcurrencyAndCancellation(t *testing.T) {
	database := dbtest.NewDB(t)
	bob := newAccount(t, database, "bob")
	lookup := publicLookup(t, "feeds.example")

	for i := range 8 {
		addTestFeed(t, database.Queries, bob, fmt.Sprintf("http://feeds.example/feed-%d.xml", i), lookup)
	}

	fetcher := &gatedFakeFetcher{
		twoHit:  make(chan struct{}),
		release: make(chan struct{}),
	}
	engine := NewSyncEngine(SyncConfig{
		Database:    database,
		Concurrency: 2,
		PollJitter:  -1,
		Lookup:      lookup,
		Fetcher:     fetcher,
	})

	done := make(chan SyncSummary, 1)
	go func() {
		sum, err := engine.SyncDue(context.Background())
		if err != nil {
			t.Errorf("SyncDue: %v", err)
		}
		done <- sum
	}()

	select {
	case <-fetcher.twoHit:
	case <-time.After(3 * time.Second):
		t.Fatal("workers did not reach concurrency 2")
	}
	// Give workers a brief moment to prove they stay bounded at 2 before releasing.
	time.Sleep(30 * time.Millisecond)
	close(fetcher.release)

	sum := <-done
	if sum.FeedsPolled != 8 {
		t.Fatalf("polled = %d, want 8", sum.FeedsPolled)
	}
	if fetcher.maxSeen != 2 {
		t.Fatalf("peak concurrency = %d, want 2", fetcher.maxSeen)
	}

	// Cancellation aborts in-flight HTTP fetch without recording failure.
	inFlightStarted := make(chan struct{})
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(inFlightStarted)
		<-r.Context().Done()
	}))
	t.Cleanup(srv.Close)

	carol := newAccount(t, database, "carol")
	cFeed := addTestFeed(t, database.Queries, carol, "http://feeds.example/slow.xml", lookup)

	cancelEngine := NewSyncEngine(SyncConfig{
		Database:    database,
		Concurrency: 1,
		PollJitter:  -1,
		Lookup:      lookup,
		Fetcher:     httpFetcherForServer(t, "feeds.example", srv, time.Now),
	})

	ctx, cancel := context.WithCancel(context.Background())
	errCh := make(chan error, 1)
	go func() {
		_, err := cancelEngine.SyncFeed(ctx, carol, cFeed.ID, false)
		errCh <- err
	}()
	select {
	case <-inFlightStarted:
	case <-time.After(2 * time.Second):
		t.Fatal("in-flight HTTP request never reached server")
	}
	cancel()
	select {
	case err := <-errCh:
		if !errors.Is(err, context.Canceled) {
			t.Fatalf("cancel SyncFeed err = %v, want context.Canceled", err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("SyncFeed did not abort promptly on cancel")
	}

	afterCancel, _ := Get(GetParams{Ctx: context.Background(), Queries: database.Queries, UserID: carol, ID: cFeed.ID})
	if afterCancel.Feed.ConsecutiveFailures != 0 || afterCancel.Feed.Failing || afterCancel.Feed.LastError != "" {
		t.Fatalf("canceled sync recorded failure: %+v", afterCancel.Feed)
	}
}

func TestSyncRoutes_ManualSyncOwnershipAndResponses(t *testing.T) {
	database := dbtest.NewDB(t)
	bob := newAccount(t, database, "bob")
	carol := newAccount(t, database, "carol")
	admin := newAccount(t, database, "admin")
	users := map[string]int64{"bob": bob, "carol": carol, "admin": admin}

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/rss+xml")
		_, _ = io.WriteString(w, `<rss version="2.0"><channel><title>Route Feed</title><item><guid>r1</guid><title>Item</title></item></channel></rss>`)
	}))
	t.Cleanup(srv.Close)

	lookup := publicLookup(t, "feeds.example")
	bobFeed := addTestFeed(t, database.Queries, bob, "http://feeds.example/bob.xml", lookup)
	carolFeed := addTestFeed(t, database.Queries, carol, "http://feeds.example/carol.xml", lookup)

	bus, events := testkit.NewEventBus(t)
	syncEngine := NewSyncEngine(SyncConfig{
		Database:   database,
		EventBus:   bus,
		PollJitter: -1,
		Lookup:     lookup,
		Fetcher:    httpFetcherForServer(t, "feeds.example", srv, time.Now),
	})

	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(c *gin.Context) accessutil.Principal {
			as := c.Query("as")
			return accessutil.Principal{UserID: users[as], IsAdmin: as == "admin"}
		}),
		testkit.WithRouter(NewRouter(Deps{
			Database:   database,
			EventBus:   bus,
			SyncEngine: syncEngine,
		})),
	)
	ts := testkit.NewServer(t, engine)

	call := func(method, path, as string) (int, []byte) {
		req, err := http.NewRequest(method, ts.URL+"/api/v1"+path+"?as="+as, nil)
		if err != nil {
			t.Fatal(err)
		}
		res, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer func() { _ = res.Body.Close() }()
		raw, _ := io.ReadAll(res.Body)
		return res.StatusCode, raw
	}

	// Unauthenticated and cross-account isolation.
	if code, _ := call(http.MethodPost, "/feeds/sync", "stranger"); code != http.StatusUnauthorized {
		t.Fatalf("stranger /feeds/sync = %d, want 401", code)
	}
	if code, _ := call(http.MethodPost, fmt.Sprintf("/feeds/%d/sync", bobFeed.ID), "carol"); code != http.StatusNotFound {
		t.Fatalf("carol sync bob feed = %d, want 404", code)
	}
	if code, _ := call(http.MethodPost, fmt.Sprintf("/feeds/%d/sync", bobFeed.ID), "admin"); code != http.StatusNotFound {
		t.Fatalf("admin sync bob feed = %d, want 404", code)
	}

	// Bob syncs single feed.
	code, raw := call(http.MethodPost, fmt.Sprintf("/feeds/%d/sync", bobFeed.ID), "bob")
	if code != http.StatusOK {
		t.Fatalf("bob sync feed = %d %s", code, raw)
	}
	var one FeedSyncSummary
	if err := json.Unmarshal(raw, &one); err != nil {
		t.Fatal(err)
	}
	if one.FeedID != bobFeed.ID || one.NewEntries != 1 || !one.FirstSync {
		t.Fatalf("single sync summary = %+v", one)
	}

	// Carol syncs all her feeds — only carolFeed is polled.
	code, raw = call(http.MethodPost, "/feeds/sync", "carol")
	if code != http.StatusOK {
		t.Fatalf("carol /feeds/sync = %d %s", code, raw)
	}
	var all SyncSummary
	if err := json.Unmarshal(raw, &all); err != nil {
		t.Fatal(err)
	}
	if all.FeedsPolled != 1 || all.NewEntries != 1 || all.Feeds[0].FeedID != carolFeed.ID {
		t.Fatalf("carol /feeds/sync = %+v", all)
	}

	// Both sync runs published EventFeedSynced.
	var syncedCount int
	for _, ev := range drainBus(events) {
		if ev.Kind == eventbus.EventFeedSynced {
			syncedCount++
		}
	}
	if syncedCount != 2 {
		t.Fatalf("EventFeedSynced count = %d, want 2", syncedCount)
	}
}
