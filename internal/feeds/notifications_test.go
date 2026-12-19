package feeds

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/gin-gonic/gin"
)

func buildRSSDocument(title string, itemCount int, guidPrefix string) string {
	var b strings.Builder
	fmt.Fprintf(&b, `<rss version="2.0"><channel><title>%s</title><link>https://feeds.example/</link>`, title)
	for i := 1; i <= itemCount; i++ {
		fmt.Fprintf(
			&b,
			`<item><guid>%s-%d</guid><title>Secret Article Title %s-%d</title><link>https://feeds.example/%s/%d</link><description>Body %d</description></item>`,
			guidPrefix, i, guidPrefix, i, guidPrefix, i, i,
		)
	}
	b.WriteString(`</channel></rss>`)
	return b.String()
}

func TestFeedNotifyMode_DefaultsOffAndValidatesPatch(t *testing.T) {
	database := dbtest.NewDB(t)
	bob := newAccount(t, database, "bob")
	carol := newAccount(t, database, "carol")
	ctx := context.Background()

	added, err := Add(AddParams{
		Ctx:     ctx,
		Queries: database.Queries,
		UserID:  bob,
		URL:     "https://203.0.113.5/feed.xml?token=secret-tok",
		Name:    "Morning",
	})
	if err != nil {
		t.Fatal(err)
	}
	if added.Feed.NotifyMode != NotifyModeOff || added.Feed.DedupeAnomaly {
		t.Fatalf("new feed = %+v, want notifyMode=off dedupeAnomaly=false", added.Feed)
	}

	// OPML imports also default to notifyMode=off.
	opmlRes, err := ImportOPML(OPMLImportParams{
		Ctx:     ctx,
		Queries: database.Queries,
		UserID:  bob,
		Reader:  strings.NewReader(`<opml version="2.0"><body><outline title="Imported" xmlUrl="https://203.0.113.6/rss.xml" /></body></opml>`),
		Lookup:  allowNames("203.0.113.6"),
	})
	if err != nil || opmlRes.Added != 1 {
		t.Fatalf("ImportOPML = %+v, %v", opmlRes, err)
	}
	imported, err := Get(GetParams{Ctx: ctx, Queries: database.Queries, UserID: bob, ID: opmlRes.Items[0].FeedID})
	if err != nil {
		t.Fatal(err)
	}
	if imported.Feed.NotifyMode != NotifyModeOff {
		t.Fatalf("imported notifyMode = %q, want off", imported.Feed.NotifyMode)
	}

	// Update validates mode and keeps name/folder intact.
	bus, _ := testkit.NewEventBus(t)
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(c *gin.Context) accessutil.Principal {
			switch c.Query("as") {
			case "bob":
				return accessutil.Principal{UserID: bob}
			case "carol":
				return accessutil.Principal{UserID: carol}
			default:
				return accessutil.Principal{}
			}
		}),
		testkit.WithRouter(NewRouter(Deps{Database: database, EventBus: bus})),
	)
	ts := testkit.NewServer(t, engine)

	patch := func(as string, id int64, body string) (int, []byte) {
		req, err := http.NewRequest(http.MethodPatch, fmt.Sprintf("%s/api/v0/feeds/%d?as=%s", ts.URL, id, as), strings.NewReader(body))
		if err != nil {
			t.Fatal(err)
		}
		req.Header.Set("Content-Type", "application/json")
		res, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer func() { _ = res.Body.Close() }()
		raw, _ := io.ReadAll(res.Body)
		return res.StatusCode, raw
	}

	if code, raw := patch("bob", added.Feed.ID, `{"notifyMode":"all"}`); code != http.StatusOK {
		t.Fatalf("PATCH notifyMode=all = %d %s", code, raw)
	} else {
		var updated Feed
		if err := json.Unmarshal(raw, &updated); err != nil {
			t.Fatal(err)
		}
		if updated.NotifyMode != NotifyModeAll || updated.Name != "Morning" {
			t.Fatalf("updated = %+v", updated)
		}
	}

	if code, raw := patch("bob", added.Feed.ID, `{"notifyMode":"digest"}`); code != http.StatusOK {
		t.Fatalf("PATCH notifyMode=digest = %d %s", code, raw)
	} else {
		var updated Feed
		if err := json.Unmarshal(raw, &updated); err != nil {
			t.Fatal(err)
		}
		if updated.NotifyMode != NotifyModeDigest {
			t.Fatalf("updated = %+v", updated)
		}
	}

	if code, _ := patch("bob", added.Feed.ID, `{"notifyMode":"spam"}`); code != http.StatusBadRequest {
		t.Fatalf("PATCH invalid notifyMode = %d, want 400", code)
	}
	if code, _ := patch("carol", added.Feed.ID, `{"notifyMode":"all"}`); code != http.StatusNotFound {
		t.Fatalf("PATCH other user's feed = %d, want 404", code)
	}
}

func TestSyncNotifications_BatchingFirstSyncCoalescingAndPrivacy(t *testing.T) {
	database := dbtest.NewDB(t)
	bob := newAccount(t, database, "bob")
	carol := newAccount(t, database, "carol")
	ctx := context.Background()

	var mu sync.Mutex
	docs := map[string]string{
		"/off.xml":     buildRSSDocument("Quiet Feed", 2, "off-v1"),
		"/all1.xml":    buildRSSDocument("Publisher One", 2, "all1-v1"),
		"/all2.xml":    buildRSSDocument("Publisher Two", 2, "all2-v1"),
		"/digest1.xml": buildRSSDocument("Digest One", 2, "dig1-v1"),
		"/digest2.xml": buildRSSDocument("Digest Two", 2, "dig2-v1"),
		"/carol.xml":   buildRSSDocument("Carol Feed", 2, "carol-v1"),
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		body := docs[r.URL.Path]
		mu.Unlock()
		w.Header().Set("Content-Type", "application/rss+xml")
		_, _ = io.WriteString(w, body)
	}))
	t.Cleanup(srv.Close)

	lookup := publicLookup(t, "feeds.example")
	feedOff := addTestFeed(t, database.Queries, bob, "http://feeds.example/off.xml?token=secret-off", lookup)
	feedAll1 := addTestFeed(t, database.Queries, bob, "http://feeds.example/all1.xml?token=secret-a1", lookup)
	feedAll2 := addTestFeed(t, database.Queries, bob, "http://feeds.example/all2.xml?token=secret-a2", lookup)
	feedDig1 := addTestFeed(t, database.Queries, bob, "http://feeds.example/digest1.xml?token=secret-d1", lookup)
	feedDig2 := addTestFeed(t, database.Queries, bob, "http://feeds.example/digest2.xml?token=secret-d2", lookup)
	feedCarol := addTestFeed(t, database.Queries, carol, "http://feeds.example/carol.xml?token=secret-c", lookup)

	// Opt feeds in before first sync to verify first sync NEVER notifies.
	for _, tc := range []struct {
		userID int64
		feed   Feed
		mode   string
		name   string
	}{
		{bob, feedAll1, NotifyModeAll, "Alpha Label"},
		{bob, feedAll2, NotifyModeAll, ""},
		{bob, feedDig1, NotifyModeDigest, "Digest Label"},
		{bob, feedDig2, NotifyModeDigest, ""},
		{carol, feedCarol, NotifyModeAll, "Carol Custom"},
	} {
		mode := tc.mode
		var namePtr *string
		if tc.name != "" {
			n := tc.name
			namePtr = &n
		}
		if _, err := Update(UpdateParams{
			Ctx:        ctx,
			Queries:    database.Queries,
			UserID:     tc.userID,
			ID:         tc.feed.ID,
			Name:       namePtr,
			NotifyMode: &mode,
		}); err != nil {
			t.Fatal(err)
		}
	}

	now := time.Date(2026, 7, 1, 10, 0, 0, 0, time.UTC)
	bus := eventbus.New()
	eventsCh, unsub := bus.Subscribe("notification-batch-order")
	defer unsub()

	engine := NewSyncEngine(SyncConfig{
		Database:     database,
		EventBus:     bus,
		PollInterval: time.Hour,
		PollJitter:   -1,
		Lookup:       lookup,
		Fetcher:      httpFetcherForServer(t, "feeds.example", srv, func() time.Time { return now }),
		Now:          func() time.Time { return now },
	})

	// Run 1 (first sync for all feeds): must produce ZERO notification batches!
	sum1, err := engine.SyncDue(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if sum1.NewEntries != 12 {
		t.Fatalf("sum1.NewEntries = %d, want 12", sum1.NewEntries)
	}
	bobBatches, err := database.Queries.ListActiveFeedNotificationBatches(ctx, bob)
	if err != nil {
		t.Fatal(err)
	}
	if len(bobBatches) != 0 {
		t.Fatalf("first sync created bob batches = %+v, want none", bobBatches)
	}
	carolBatches, err := database.Queries.ListActiveFeedNotificationBatches(ctx, carol)
	if err != nil {
		t.Fatal(err)
	}
	if len(carolBatches) != 0 {
		t.Fatalf("first sync created carol batches = %+v, want none", carolBatches)
	}
	drainBus(eventsCh)

	// Run 2: single 'all' feed + single 'digest' feed + 'off' feed + carol feed all get new entries.
	now = now.Add(2 * time.Hour)
	mu.Lock()
	docs["/off.xml"] = buildRSSDocument("Quiet Feed", 5, "off-v2")
	docs["/all1.xml"] = buildRSSDocument("Publisher One", 3, "all1-v2")
	docs["/digest1.xml"] = buildRSSDocument("Digest One", 2, "dig1-v2")
	docs["/carol.xml"] = buildRSSDocument("Carol Feed", 4, "carol-v2")
	mu.Unlock()

	if _, err := engine.SyncDue(ctx); err != nil {
		t.Fatal(err)
	}

	// Verify batches exist immediately upon receiving EventFeedSynced (no race).
	var sawSynced bool
	for _, ev := range drainBus(eventsCh) {
		if ev.Kind == eventbus.EventFeedSynced {
			sawSynced = true
		}
	}
	if !sawSynced {
		t.Fatal("expected EventFeedSynced after run 2")
	}

	bobBatches, err = database.Queries.ListActiveFeedNotificationBatches(ctx, bob)
	if err != nil {
		t.Fatal(err)
	}
	if len(bobBatches) != 2 {
		t.Fatalf("bob batches after run 2 = %+v, want 2 (1 all, 1 digest)", bobBatches)
	}
	for _, b := range bobBatches {
		switch b.Mode {
		case NotifyModeAll:
			if b.EntryCount != 3 || b.FeedCount != 1 || !b.FeedID.Valid || b.FeedID.Int64 != feedAll1.ID || b.FeedName != "Alpha Label" {
				t.Fatalf("unexpected single all batch = %+v", b)
			}
		case NotifyModeDigest:
			if b.EntryCount != 2 || b.FeedCount != 1 || !b.FeedID.Valid || b.FeedID.Int64 != feedDig1.ID || b.FeedName != "Digest Label" {
				t.Fatalf("unexpected single digest batch = %+v", b)
			}
		}
		if strings.Contains(b.FeedName, "Secret Article") || strings.Contains(b.FeedName, "secret-") || strings.Contains(b.FeedName, "://") {
			t.Fatalf("batch leaked title or URL: %+v", b)
		}
	}

	// Run 3: two 'all' feeds (feedAll1 + feedAll2) and second 'digest' feed (feedDig2).
	// Verify 'all' feeds batch into ONE row with feed_id=NULL/feed_name="", and
	// 'digest' coalesces into the EXISTING active digest batch instead of inserting a second row!
	now = now.Add(2 * time.Hour)
	mu.Lock()
	docs["/all1.xml"] = buildRSSDocument("Publisher One", 4, "all1-v3")
	docs["/all2.xml"] = buildRSSDocument("Publisher Two", 5, "all2-v3")
	docs["/digest2.xml"] = buildRSSDocument("Digest Two", 3, "dig2-v3")
	mu.Unlock()

	if _, err := engine.SyncDue(ctx); err != nil {
		t.Fatal(err)
	}

	bobBatches, err = database.Queries.ListActiveFeedNotificationBatches(ctx, bob)
	if err != nil {
		t.Fatal(err)
	}
	var allCount, digestCount int
	var latestAll, latestDigest db.FeedNotificationBatch
	for _, b := range bobBatches {
		switch b.Mode {
		case NotifyModeAll:
			allCount++
			if allCount == 1 {
				latestAll = b
			}
		case NotifyModeDigest:
			digestCount++
			latestDigest = b
		}
	}
	if allCount != 2 {
		t.Fatalf("all batches = %d, want 2 (run 2 + run 3)", allCount)
	}
	if latestAll.EntryCount != 9 || latestAll.FeedCount != 2 || latestAll.FeedID.Valid || latestAll.FeedName != "" {
		t.Fatalf("multi-feed all batch = %+v, want entryCount=9 feedCount=2 feedID=null feedName=''", latestAll)
	}
	if digestCount != 1 {
		t.Fatalf("digest batches = %d, want 1 coalesced batch", digestCount)
	}
	if latestDigest.EntryCount != 5 || latestDigest.FeedCount != 2 || latestDigest.FeedID.Valid || latestDigest.FeedName != "" {
		t.Fatalf("coalesced digest batch = %+v, want entryCount=5 feedCount=2 feedID=null feedName=''", latestDigest)
	}

	// Ensure off feed never produced a batch.
	_ = feedOff

	// OPML-imported feed opted into 'all' before its first poll also suppresses notifications on first sync.
	mu.Lock()
	docs["/opml.xml"] = buildRSSDocument("OPML Feed", 3, "opml-v1")
	mu.Unlock()
	opmlRes, err := ImportOPML(OPMLImportParams{
		Ctx:     ctx,
		Queries: database.Queries,
		UserID:  bob,
		Reader:  strings.NewReader(`<opml version="2.0"><body><outline title="OPML Feed" xmlUrl="http://feeds.example/opml.xml" /></body></opml>`),
		Lookup:  lookup,
	})
	if err != nil || opmlRes.Added != 1 {
		t.Fatalf("ImportOPML = %+v, %v", opmlRes, err)
	}
	modeAll := NotifyModeAll
	opmlFeedID := opmlRes.Items[0].FeedID
	if _, err := Update(UpdateParams{
		Ctx:        ctx,
		Queries:    database.Queries,
		UserID:     bob,
		ID:         opmlFeedID,
		NotifyMode: &modeAll,
	}); err != nil {
		t.Fatal(err)
	}
	resOPML, err := engine.SyncFeed(ctx, bob, opmlFeedID, false)
	if err != nil || !resOPML.FirstSync || resOPML.NewEntries != 3 {
		t.Fatalf("OPML first sync = %+v, %v", resOPML, err)
	}
	afterOPMLBatches, err := database.Queries.ListActiveFeedNotificationBatches(ctx, bob)
	if err != nil {
		t.Fatal(err)
	}
	if len(afterOPMLBatches) != len(bobBatches) {
		t.Fatalf("OPML first sync changed batches: got %d want %d", len(afterOPMLBatches), len(bobBatches))
	}
}

func TestSyncNotifications_DedupeAnomalySuppressesAndClears(t *testing.T) {
	database := dbtest.NewDB(t)
	bob := newAccount(t, database, "bob")
	ctx := context.Background()

	var mu sync.Mutex
	doc := buildRSSDocument("Anomaly Feed", 5, "init")
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		body := doc
		mu.Unlock()
		if body == "304" {
			w.WriteHeader(http.StatusNotModified)
			return
		}
		w.Header().Set("Content-Type", "application/rss+xml")
		_, _ = io.WriteString(w, body)
	}))
	t.Cleanup(srv.Close)

	lookup := publicLookup(t, "feeds.example")
	feed := addTestFeed(t, database.Queries, bob, "http://feeds.example/anomaly.xml", lookup)
	modeAll := NotifyModeAll
	if _, err := Update(UpdateParams{
		Ctx: ctx, Queries: database.Queries, UserID: bob, ID: feed.ID, NotifyMode: &modeAll,
	}); err != nil {
		t.Fatal(err)
	}

	now := time.Date(2026, 7, 2, 10, 0, 0, 0, time.UTC)
	bus := eventbus.New()
	eventsCh, unsub := bus.Subscribe("anomaly-sub")
	defer unsub()

	engine := NewSyncEngine(SyncConfig{
		Database:                database,
		EventBus:                bus,
		PollInterval:            time.Hour,
		PollJitter:              -1,
		DedupeAnomalyMinEntries: 10,
		DedupeAnomalyCap:        20,
		Lookup:                  lookup,
		Fetcher:                 httpFetcherForServer(t, "feeds.example", srv, func() time.Time { return now }),
		Now:                     func() time.Time { return now },
	})

	// 1. First sync stores 5 entries, FirstSync=true, no anomaly, no notification.
	res1, err := engine.SyncFeed(ctx, bob, feed.ID, false)
	if err != nil || !res1.FirstSync || res1.DedupeAnomaly || res1.NewEntries != 5 {
		t.Fatalf("first sync = %+v, %v", res1, err)
	}
	drainBus(eventsCh)

	// 2. Non-first sync regenerates GUIDs for 12 entries (100% new >= 10 min & >= 80%): triggers dedupe anomaly!
	now = now.Add(2 * time.Hour)
	mu.Lock()
	doc = buildRSSDocument("Anomaly Feed", 12, "regen")
	mu.Unlock()

	res2, err := engine.SyncFeed(ctx, bob, feed.ID, false)
	if err != nil {
		t.Fatal(err)
	}
	if !res2.DedupeAnomaly || res2.NewEntries != 12 {
		t.Fatalf("anomaly sync = %+v, want DedupeAnomaly=true NewEntries=12", res2)
	}
	gotFeed, err := Get(GetParams{Ctx: ctx, Queries: database.Queries, UserID: bob, ID: feed.ID})
	if err != nil || !gotFeed.Feed.DedupeAnomaly {
		t.Fatalf("feed after anomaly = %+v, %v; want DedupeAnomaly=true", gotFeed.Feed, err)
	}
	batches, err := database.Queries.ListActiveFeedNotificationBatches(ctx, bob)
	if err != nil || len(batches) != 0 {
		t.Fatalf("batches during anomaly = %+v, %v; want none", batches, err)
	}
	var syncedEvent eventbus.FeedSynced
	for _, ev := range drainBus(eventsCh) {
		if ev.Kind == eventbus.EventFeedSynced {
			syncedEvent = ev.Data.(eventbus.FeedSynced)
		}
	}
	if len(syncedEvent.Feeds) != 1 || !syncedEvent.Feeds[0].DedupeAnomaly {
		t.Fatalf("EventFeedSynced = %+v, want DedupeAnomaly=true", syncedEvent)
	}

	// 3. Subsequent 304 Not Modified clears dedupe_anomaly = false.
	now = now.Add(2 * time.Hour)
	mu.Lock()
	doc = "304"
	mu.Unlock()
	res3, err := engine.SyncFeed(ctx, bob, feed.ID, false)
	if err != nil || !res3.NotModified || res3.DedupeAnomaly {
		t.Fatalf("304 sync = %+v, %v", res3, err)
	}
	gotFeed, err = Get(GetParams{Ctx: ctx, Queries: database.Queries, UserID: bob, ID: feed.ID})
	if err != nil || gotFeed.Feed.DedupeAnomaly {
		t.Fatalf("feed after 304 = %+v, %v; want DedupeAnomaly=false", gotFeed.Feed, err)
	}

	// 4. Subsequent normal sync (1 new entry out of 13) notifies normally and stays non-anomalous.
	now = now.Add(2 * time.Hour)
	mu.Lock()
	doc = buildRSSDocument("Anomaly Feed", 12, "regen")
	doc = strings.Replace(doc, "</channel>", `<item><guid>normal-13</guid><title>Normal 13</title><link>https://feeds.example/13</link><description>Body</description></item></channel>`, 1)
	mu.Unlock()
	res4, err := engine.SyncFeed(ctx, bob, feed.ID, false)
	if err != nil || res4.DedupeAnomaly || res4.NewEntries != 1 {
		t.Fatalf("normal sync = %+v, %v", res4, err)
	}
	batches, err = database.Queries.ListActiveFeedNotificationBatches(ctx, bob)
	if err != nil || len(batches) != 1 || batches[0].EntryCount != 1 {
		t.Fatalf("batches after normal sync = %+v, %v", batches, err)
	}

	// 5. Hard cap trigger: 13 existing items + 20 new = 33 parsed (60% new < 80%, newEntries == 20 >= DedupeAnomalyCap).
	now = now.Add(2 * time.Hour)
	mu.Lock()
	var extraItems strings.Builder
	for i := 1; i <= 20; i++ {
		fmt.Fprintf(&extraItems, `<item><guid>cap-%d</guid><title>Cap %d</title><link>https://feeds.example/cap/%d</link><description>Body</description></item>`, i, i, i)
	}
	doc = strings.Replace(doc, "</channel>", extraItems.String()+"</channel>", 1)
	mu.Unlock()
	res5, err := engine.SyncFeed(ctx, bob, feed.ID, false)
	if err != nil {
		t.Fatal(err)
	}
	if !res5.DedupeAnomaly || res5.NewEntries != 20 {
		t.Fatalf("cap anomaly sync = %+v, want DedupeAnomaly=true NewEntries=20", res5)
	}
	batches, err = database.Queries.ListActiveFeedNotificationBatches(ctx, bob)
	if err != nil || len(batches) != 1 || batches[0].EntryCount != 1 {
		t.Fatalf("batches after cap anomaly = %+v, %v", batches, err)
	}
}

func TestSyncNotifications_DismissAndMarkRead(t *testing.T) {
	database := dbtest.NewDB(t)
	bob := newAccount(t, database, "bob")
	carol := newAccount(t, database, "carol")
	ctx := context.Background()

	feed1 := addTestFeed(t, database.Queries, bob, "https://203.0.113.5/1.xml", allowNames("203.0.113.5"))
	feed2 := addTestFeed(t, database.Queries, bob, "https://203.0.113.6/2.xml", allowNames("203.0.113.6"))
	feedCarol := addTestFeed(t, database.Queries, carol, "https://203.0.113.7/c.xml", allowNames("203.0.113.7"))
	now := time.Now().UTC()

	for _, args := range []db.CreateFeedNotificationBatchParams{
		{UserID: bob, Mode: NotifyModeAll, EntryCount: 2, FeedCount: 1, FeedID: sql.NullInt64{Int64: feed1.ID, Valid: true}, FeedName: "One", CreatedAt: now},
		{UserID: bob, Mode: NotifyModeDigest, EntryCount: 3, FeedCount: 1, FeedID: sql.NullInt64{Int64: feed2.ID, Valid: true}, FeedName: "Two", CreatedAt: now},
		{UserID: carol, Mode: NotifyModeAll, EntryCount: 4, FeedCount: 1, FeedID: sql.NullInt64{Int64: feedCarol.ID, Valid: true}, FeedName: "Carol", CreatedAt: now},
	} {
		if _, err := database.Queries.CreateFeedNotificationBatch(ctx, args); err != nil {
			t.Fatal(err)
		}
	}

	// Marking feed1 read dismisses only feed1's batch.
	out, err := MarkAllRead(MarkAllReadParams{
		Ctx: ctx, Database: database, Queries: database.Queries, UserID: bob, FeedID: &feed1.ID,
	})
	if err != nil || out.DismissedNotifications != 1 {
		t.Fatalf("MarkAllRead(feed1) = %+v, %v", out, err)
	}
	bobBatches, _ := database.Queries.ListActiveFeedNotificationBatches(ctx, bob)
	if len(bobBatches) != 1 || bobBatches[0].FeedID.Int64 != feed2.ID {
		t.Fatalf("remaining bob batches = %+v", bobBatches)
	}

	// HTTP POST /feeds/notifications/dismiss dismisses remaining bob batches without touching carol's.
	bus, eventsCh := testkit.NewEventBus(t)
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(c *gin.Context) accessutil.Principal {
			switch c.Query("as") {
			case "bob":
				return accessutil.Principal{UserID: bob}
			case "carol":
				return accessutil.Principal{UserID: carol}
			default:
				return accessutil.Principal{}
			}
		}),
		testkit.WithRouter(NewRouter(Deps{Database: database, EventBus: bus})),
	)
	ts := testkit.NewServer(t, engine)

	postDismiss := func(as, body string) (int, []byte) {
		var r io.Reader
		if body != "" {
			r = strings.NewReader(body)
		}
		req, _ := http.NewRequest(http.MethodPost, ts.URL+"/api/v0/feeds/notifications/dismiss?as="+as, r)
		req.Header.Set("Content-Type", "application/json")
		res, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer func() { _ = res.Body.Close() }()
		raw, _ := io.ReadAll(res.Body)
		return res.StatusCode, raw
	}

	if code, _ := postDismiss("stranger", `{}`); code != http.StatusUnauthorized {
		t.Fatalf("unauth dismiss = %d, want 401", code)
	}
	if code, _ := postDismiss("bob", `{"feedId":0}`); code != http.StatusBadRequest {
		t.Fatalf("invalid feedId dismiss = %d, want 400", code)
	}
	if code, raw := postDismiss("bob", ``); code != http.StatusOK {
		t.Fatalf("bob dismiss = %d %s", code, raw)
	} else {
		var res DismissNotificationsResult
		if err := json.Unmarshal(raw, &res); err != nil {
			t.Fatal(err)
		}
		if res.DismissedCount != 1 {
			t.Fatalf("dismissed = %+v, want 1", res)
		}
	}

	bobBatches, _ = database.Queries.ListActiveFeedNotificationBatches(ctx, bob)
	if len(bobBatches) != 0 {
		t.Fatalf("bob batches after dismiss = %+v, want none", bobBatches)
	}
	carolBatches, _ := database.Queries.ListActiveFeedNotificationBatches(ctx, carol)
	if len(carolBatches) != 1 {
		t.Fatalf("carol batches touched by bob = %+v", carolBatches)
	}

	// Verify dismiss published EventFeedStateChanged for bob.
	var sawStateChanged bool
	for _, ev := range drainBus(eventsCh) {
		if ev.Kind == eventbus.EventFeedStateChanged {
			data := ev.Data.(eventbus.FeedStateChanged)
			if data.UserID == bob {
				sawStateChanged = true
			}
		}
	}
	if !sawStateChanged {
		t.Fatal("expected EventFeedStateChanged on dismiss")
	}
}
