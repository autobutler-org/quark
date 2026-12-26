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

type entryHarness struct {
	database *db.DatabaseSqlc
	srv      *httptest.Server
	users    map[string]int64
	bus      *eventbus.Bus
	events   <-chan eventbus.Event
}

func newEntryHarness(t *testing.T) entryHarness {
	t.Helper()
	database := dbtest.NewDB(t)
	users := map[string]int64{
		"admin": newAccount(t, database, "admin"),
		"bob":   newAccount(t, database, "bob"),
		"carol": newAccount(t, database, "carol"),
	}
	promote(t, database, users["admin"])
	bus, events := testkit.NewEventBus(t)
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(c *gin.Context) accessutil.Principal {
			as := c.Query("as")
			return accessutil.Principal{UserID: users[as], IsAdmin: strings.HasPrefix(as, "admin")}
		}),
		testkit.WithRouter(NewRouter(Deps{
			Database: database,
			EventBus: bus,
		})),
	)
	return entryHarness{
		database: database,
		srv:      testkit.NewServer(t, engine),
		users:    users,
		bus:      bus,
		events:   events,
	}
}

func (h entryHarness) expect(t *testing.T, want int, method, path, as, body string, out any) string {
	t.Helper()
	sep := "?"
	if strings.Contains(path, "?") {
		sep = "&"
	}
	var bodyReader io.Reader
	if body != "" {
		bodyReader = strings.NewReader(body)
	}
	req, err := http.NewRequest(method, h.srv.URL+"/api/v1"+path+sep+"as="+as, bodyReader)
	if err != nil {
		t.Fatal(err)
	}
	if body != "" {
		req.Header.Set("Content-Type", "application/json")
	}
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = res.Body.Close() }()
	raw, _ := io.ReadAll(res.Body)
	if res.StatusCode != want {
		t.Fatalf("%s %s as %s = %d %s, want %d", method, path, as, res.StatusCode, raw, want)
	}
	if out != nil {
		if err := json.Unmarshal(raw, out); err != nil {
			t.Fatalf("%s %s: %v in %s", method, path, err, raw)
		}
	}
	return string(raw)
}

func (h entryHarness) stateEvents() []eventbus.FeedStateChanged {
	var out []eventbus.FeedStateChanged
	for _, evt := range drainBus(h.events) {
		if evt.Kind == eventbus.EventFeedStateChanged {
			if data, ok := evt.Data.(eventbus.FeedStateChanged); ok {
				out = append(out, data)
			}
		}
	}
	return out
}

func addTestFeedInFolder(t *testing.T, queries db.Querier, userID int64, rawURL, name, folder string, lookup IPLookup) Feed {
	t.Helper()
	res, err := Add(AddParams{
		Ctx:     context.Background(),
		Queries: queries,
		UserID:  userID,
		URL:     rawURL,
		Name:    name,
		Folder:  folder,
		Lookup:  lookup,
	})
	if err != nil {
		t.Fatalf("Add(%s): %v", rawURL, err)
	}
	return res.Feed
}

func seedEntry(t *testing.T, queries db.Querier, feedID int64, guid, title string, publishedAt time.Time, fetchedAt time.Time) int64 {
	t.Helper()
	id, err := queries.InsertFeedEntryIfAbsent(context.Background(), db.InsertFeedEntryIfAbsentParams{
		FeedID:      feedID,
		Guid:        guid,
		Url:         "https://feeds.example/posts/" + guid,
		Title:       title,
		Author:      "Author",
		PublishedAt: toNullTime(publishedAt),
		FetchedAt:   fetchedAt,
		Content:     "<p>" + title + "</p>",
		ContentHash: sha256Hex(guid + ":" + title),
	})
	if err != nil {
		t.Fatalf("InsertFeedEntryIfAbsent(%s): %v", guid, err)
	}
	return id
}

func TestFeeds_UnreadCountsAndEntryListing(t *testing.T) {
	h := newEntryHarness(t)
	ctx := context.Background()
	bob := h.users["bob"]
	carol := h.users["carol"]

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/rss+xml")
		switch r.URL.Path {
		case "/news.xml":
			_, _ = io.WriteString(w, `<rss version="2.0"><channel><title>News</title>
				<item><guid>n1</guid><title>News Older</title><pubDate>Mon, 01 Jun 2026 10:00:00 +0000</pubDate><description><![CDATA[<p>Body <img src="https://feeds.example/pic.png" alt="Pic"></p>]]></description></item>
				<item><guid>n2</guid><title>News Newer</title><pubDate>Tue, 02 Jun 2026 10:00:00 +0000</pubDate><description>Plain</description></item>
			</channel></rss>`)
		case "/root.xml":
			_, _ = io.WriteString(w, `<rss version="2.0"><channel><title>General</title>
				<item><guid>u1</guid><title>Root Item</title><pubDate>Wed, 03 Jun 2026 10:00:00 +0000</pubDate></item>
			</channel></rss>`)
		case "/carol.xml":
			_, _ = io.WriteString(w, `<rss version="2.0"><channel><title>Carol</title>
				<item><guid>c1</guid><title>Carol Secret</title><pubDate>Thu, 04 Jun 2026 10:00:00 +0000</pubDate></item>
			</channel></rss>`)
		}
	}))
	t.Cleanup(srv.Close)

	lookup := publicLookup(t, "feeds.example")
	now := time.Date(2026, 6, 15, 10, 0, 0, 0, time.UTC)
	newsFeed := addTestFeedInFolder(t, h.database.Queries, bob, "http://feeds.example/news.xml?token=bob-secret", "News Feed", "News", lookup)
	rootFeed := addTestFeedInFolder(t, h.database.Queries, bob, "http://feeds.example/root.xml", "General Feed", "", lookup)
	carolFeed := addTestFeedInFolder(t, h.database.Queries, carol, "http://feeds.example/carol.xml", "Carol Feed", "News", lookup)

	engine := NewSyncEngine(SyncConfig{
		Database:   h.database,
		EventBus:   h.bus,
		PollJitter: -1,
		Lookup:     lookup,
		Fetcher:    httpFetcherForServer(t, "feeds.example", srv, func() time.Time { return now }),
		Now:        func() time.Time { return now },
	})
	if _, err := engine.SyncDue(ctx); err != nil {
		t.Fatalf("SyncDue: %v", err)
	}
	h.stateEvents()

	// GET /feeds and GET /feeds/{id} report unreadCount.
	var bobFeeds []Feed
	h.expect(t, http.StatusOK, http.MethodGet, "/feeds", "bob", "", &bobFeeds)
	if len(bobFeeds) != 2 {
		t.Fatalf("bob feeds = %d, want 2", len(bobFeeds))
	}
	if bobFeeds[0].ID != rootFeed.ID || bobFeeds[0].UnreadCount != 1 {
		t.Fatalf("root feed = %+v, want unreadCount=1", bobFeeds[0])
	}
	if bobFeeds[1].ID != newsFeed.ID || bobFeeds[1].UnreadCount != 2 {
		t.Fatalf("news feed = %+v, want unreadCount=2", bobFeeds[1])
	}

	var gotNews Feed
	h.expect(t, http.StatusOK, http.MethodGet, fmt.Sprintf("/feeds/%d", newsFeed.ID), "bob", "", &gotNews)
	if gotNews.UnreadCount != 2 {
		t.Fatalf("GET /feeds/{id} unreadCount = %d, want 2", gotNews.UnreadCount)
	}

	// Listing entries newest-first across all feeds of bob.
	var allEntries EntryListResult
	h.expect(t, http.StatusOK, http.MethodGet, "/feeds/entries", "bob", "", &allEntries)
	if allEntries.Total != 3 || len(allEntries.Entries) != 3 {
		t.Fatalf("allEntries = %+v", allEntries)
	}
	if allEntries.Entries[0].GUID != "u1" || allEntries.Entries[1].GUID != "n2" || allEntries.Entries[2].GUID != "n1" {
		t.Fatalf("order = [%s, %s, %s]", allEntries.Entries[0].GUID, allEntries.Entries[1].GUID, allEntries.Entries[2].GUID)
	}
	n1ID := allEntries.Entries[2].ID
	n2ID := allEntries.Entries[1].ID

	// Pagination and filtering by feedId and folder (including empty folder).
	var paged EntryListResult
	h.expect(t, http.StatusOK, http.MethodGet, "/feeds/entries?limit=1&offset=1", "bob", "", &paged)
	if paged.Total != 3 || paged.Limit != 1 || paged.Offset != 1 || len(paged.Entries) != 1 || paged.Entries[0].GUID != "n2" {
		t.Fatalf("paged = %+v", paged)
	}
	var byFeed EntryListResult
	h.expect(t, http.StatusOK, http.MethodGet, fmt.Sprintf("/feeds/entries?feedId=%d", newsFeed.ID), "bob", "", &byFeed)
	if byFeed.Total != 2 || len(byFeed.Entries) != 2 {
		t.Fatalf("byFeed = %+v", byFeed)
	}
	var byEmptyFolder EntryListResult
	h.expect(t, http.StatusOK, http.MethodGet, "/feeds/entries?folder=", "bob", "", &byEmptyFolder)
	if byEmptyFolder.Total != 1 || len(byEmptyFolder.Entries) != 1 || byEmptyFolder.Entries[0].GUID != "u1" {
		t.Fatalf("byEmptyFolder = %+v", byEmptyFolder)
	}
	var byNamedFolder EntryListResult
	h.expect(t, http.StatusOK, http.MethodGet, "/feeds/entries?folder=News", "bob", "", &byNamedFolder)
	if byNamedFolder.Total != 2 || len(byNamedFolder.Entries) != 2 {
		t.Fatalf("byNamedFolder = %+v", byNamedFolder)
	}

	// Invalid query params -> 400.
	h.expect(t, http.StatusBadRequest, http.MethodGet, "/feeds/entries?limit=0", "bob", "", nil)
	h.expect(t, http.StatusBadRequest, http.MethodGet, "/feeds/entries?offset=-1", "bob", "", nil)
	h.expect(t, http.StatusBadRequest, http.MethodGet, "/feeds/entries?unreadOnly=maybe", "bob", "", nil)
	h.expect(t, http.StatusBadRequest, http.MethodGet, "/feeds/entries?feedId=abc", "bob", "", nil)

	// GET /feeds/entries/{id} includes rewritten imageKey and never raw originalUrl.
	var detail FeedEntry
	rawDetail := h.expect(t, http.StatusOK, http.MethodGet, fmt.Sprintf("/feeds/entries/%d", n1ID), "bob", "", &detail)
	if len(detail.Images) != 1 || detail.Images[0].ImageKey == "" {
		t.Fatalf("detail images = %+v", detail.Images)
	}
	if strings.Contains(rawDetail, "https://feeds.example/pic.png") || strings.Contains(rawDetail, "originalUrl") {
		t.Fatalf("entry detail leaked original image url: %s", rawDetail)
	}

	// Cross-account & admin isolation.
	h.expect(t, http.StatusUnauthorized, http.MethodGet, "/feeds/entries", "stranger", "", nil)
	h.expect(t, http.StatusNotFound, http.MethodGet, fmt.Sprintf("/feeds/entries/%d", n1ID), "carol", "", nil)
	h.expect(t, http.StatusNotFound, http.MethodGet, fmt.Sprintf("/feeds/entries/%d", n1ID), "admin", "", nil)

	// Mark n2 read and n1 starred, then check unreadOnly / starredOnly / unreadCount / PATCH /feeds/{id}.
	h.expect(t, http.StatusOK, http.MethodPatch, fmt.Sprintf("/feeds/entries/%d/state", n2ID), "bob", `{"read":true}`, nil)
	h.expect(t, http.StatusOK, http.MethodPatch, fmt.Sprintf("/feeds/entries/%d/state", n1ID), "bob", `{"starred":true}`, nil)

	var unreadOnly EntryListResult
	h.expect(t, http.StatusOK, http.MethodGet, fmt.Sprintf("/feeds/entries?feedId=%d&unreadOnly=true", newsFeed.ID), "bob", "", &unreadOnly)
	if unreadOnly.Total != 1 || len(unreadOnly.Entries) != 1 || unreadOnly.Entries[0].ID != n1ID {
		t.Fatalf("unreadOnly = %+v", unreadOnly)
	}
	var starredOnly EntryListResult
	h.expect(t, http.StatusOK, http.MethodGet, "/feeds/entries?starredOnly=true", "bob", "", &starredOnly)
	if starredOnly.Total != 1 || len(starredOnly.Entries) != 1 || starredOnly.Entries[0].ID != n1ID || !starredOnly.Entries[0].Starred {
		t.Fatalf("starredOnly = %+v", starredOnly)
	}

	var renamedNews Feed
	h.expect(t, http.StatusOK, http.MethodPatch, fmt.Sprintf("/feeds/%d", newsFeed.ID), "bob", `{"name":"World News"}`, &renamedNews)
	if renamedNews.UnreadCount != 1 {
		t.Fatalf("renamed unreadCount = %d, want 1", renamedNews.UnreadCount)
	}

	// Carol still sees only her own feed's entries.
	var carolEntries EntryListResult
	h.expect(t, http.StatusOK, http.MethodGet, "/feeds/entries", "carol", "", &carolEntries)
	if carolEntries.Total != 1 || carolEntries.Entries[0].FeedID != carolFeed.ID {
		t.Fatalf("carol entries = %+v", carolEntries)
	}
}

func TestFeeds_UpdateEntryStateAndEvents(t *testing.T) {
	h := newEntryHarness(t)
	bob := h.users["bob"]
	lookup := publicLookup(t, "feeds.example")
	feed := addTestFeedInFolder(t, h.database.Queries, bob, "https://feeds.example/feed.xml?token=secret-tok", "Tech", "News", lookup)
	now := time.Date(2026, 6, 15, 10, 0, 0, 0, time.UTC)
	e1 := seedEntry(t, h.database.Queries, feed.ID, "g1", "Confidential Article Title", now, now)
	_ = seedEntry(t, h.database.Queries, feed.ID, "g2", "Second Article", now.Add(time.Minute), now)
	h.stateEvents()

	// Validation & isolation.
	h.expect(t, http.StatusUnauthorized, http.MethodPatch, fmt.Sprintf("/feeds/entries/%d/state", e1), "stranger", `{"read":true}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPatch, fmt.Sprintf("/feeds/entries/%d/state", e1), "bob", `{}`, nil)
	h.expect(t, http.StatusNotFound, http.MethodPatch, fmt.Sprintf("/feeds/entries/%d/state", e1), "carol", `{"read":true}`, nil)
	h.expect(t, http.StatusNotFound, http.MethodPatch, fmt.Sprintf("/feeds/entries/%d/state", e1), "admin", `{"read":true}`, nil)
	h.expect(t, http.StatusNotFound, http.MethodPatch, "/feeds/entries/999999/state", "bob", `{"read":true}`, nil)
	h.expect(t, http.StatusNotFound, http.MethodPatch, "/feeds/entries/invalid-id/state", "bob", `{"read":true}`, nil)
	if events := h.stateEvents(); len(events) != 0 {
		t.Fatalf("refused requests emitted events: %+v", events)
	}

	// Mark read=true, then starred=true (preserving read), then read=false (explicit online toggle).
	var st EntryState
	h.expect(t, http.StatusOK, http.MethodPatch, fmt.Sprintf("/feeds/entries/%d/state", e1), "bob", `{"read":true}`, &st)
	if !st.Read || st.ReadAt == nil || st.Starred || st.FeedID != feed.ID {
		t.Fatalf("after read=true: %+v", st)
	}
	h.expect(t, http.StatusOK, http.MethodPatch, fmt.Sprintf("/feeds/entries/%d/state", e1), "bob", `{"starred":true}`, &st)
	if !st.Read || st.ReadAt == nil || !st.Starred {
		t.Fatalf("after starred=true: %+v", st)
	}
	h.expect(t, http.StatusOK, http.MethodPatch, fmt.Sprintf("/feeds/entries/%d/state", e1), "bob", `{"read":false}`, &st)
	if st.Read || st.ReadAt != nil || !st.Starred {
		t.Fatalf("after read=false: %+v", st)
	}

	events := h.stateEvents()
	if len(events) != 3 {
		t.Fatalf("events = %d, want 3", len(events))
	}
	if events[0].UnreadCounts[feed.ID] != 1 || events[1].UnreadCounts[feed.ID] != 1 || events[2].UnreadCounts[feed.ID] != 2 {
		t.Fatalf("unread counts in events = %+v %+v %+v", events[0].UnreadCounts, events[1].UnreadCounts, events[2].UnreadCounts)
	}
	for _, ev := range events {
		raw, err := json.Marshal(eventbus.Event{Kind: eventbus.EventFeedStateChanged, Data: ev})
		if err != nil {
			t.Fatal(err)
		}
		s := string(raw)
		if strings.Contains(s, "secret-tok") || strings.Contains(s, "feeds.example") || strings.Contains(s, "Confidential") {
			t.Fatalf("event leaked URL/token/title: %s", s)
		}
	}
}

func TestFeeds_ReconcileConflictRuleAndIsolation(t *testing.T) {
	h := newEntryHarness(t)
	bob := h.users["bob"]
	carol := h.users["carol"]
	lookup := publicLookup(t, "feeds.example")
	bobFeed := addTestFeedInFolder(t, h.database.Queries, bob, "https://feeds.example/bob.xml?token=secret", "Bob", "", lookup)
	carolFeed := addTestFeedInFolder(t, h.database.Queries, carol, "https://feeds.example/carol.xml", "Carol", "", lookup)

	now := time.Date(2026, 6, 15, 10, 0, 0, 0, time.UTC)
	eReadOnServer := seedEntry(t, h.database.Queries, bobFeed.ID, "r1", "Read On Server", now, now)
	eStarOnServer := seedEntry(t, h.database.Queries, bobFeed.ID, "s1", "Star On Server", now.Add(time.Minute), now)
	eFresh := seedEntry(t, h.database.Queries, bobFeed.ID, "f1", "Fresh", now.Add(2*time.Minute), now)
	eCarol := seedEntry(t, h.database.Queries, carolFeed.ID, "c1", "Carol Entry", now, now)

	// Pre-seed server state: eReadOnServer is read; eStarOnServer is starred.
	h.expect(t, http.StatusOK, http.MethodPatch, fmt.Sprintf("/feeds/entries/%d/state", eReadOnServer), "bob", `{"read":true}`, nil)
	h.expect(t, http.StatusOK, http.MethodPatch, fmt.Sprintf("/feeds/entries/%d/state", eStarOnServer), "bob", `{"starred":true}`, nil)
	h.stateEvents()

	// Empty batch -> 200 empty states, no event.
	var emptyRes ReconcileResult
	h.expect(t, http.StatusOK, http.MethodPost, "/feeds/entries/state/reconcile", "bob", `{"items":[]}`, &emptyRes)
	if len(emptyRes.States) != 0 || emptyRes.Changed != 0 {
		t.Fatalf("empty reconcile = %+v", emptyRes)
	}
	if events := h.stateEvents(); len(events) != 0 {
		t.Fatalf("empty reconcile emitted event: %+v", events)
	}

	// Reconcile where:
	// - eReadOnServer gets offline read:false (must stay read:true)
	// - eStarOnServer gets offline starred:false (must stay starred:true)
	// - eFresh gets offline read:true then read:false in the same batch (read wins), plus starred:true
	// - eCarol and 999999 are unowned/missing (must be skipped safely)
	payload := fmt.Sprintf(`{"items":[
		{"entryId":%d,"read":false},
		{"entryId":%d,"starred":false},
		{"entryId":%d,"read":true},
		{"entryId":%d,"read":false,"starred":true},
		{"entryId":%d,"read":true,"starred":true},
		{"entryId":999999,"read":true}
	]}`, eReadOnServer, eStarOnServer, eFresh, eFresh, eCarol)

	var res ReconcileResult
	h.expect(t, http.StatusOK, http.MethodPost, "/feeds/entries/state/reconcile", "bob", payload, &res)
	if res.Changed != 1 || len(res.States) != 3 {
		t.Fatalf("reconcile result = %+v", res)
	}
	byID := map[int64]EntryState{}
	for _, s := range res.States {
		byID[s.EntryID] = s
	}
	if !byID[eReadOnServer].Read || byID[eReadOnServer].ReadAt == nil {
		t.Fatalf("offline read:false cleared server read: %+v", byID[eReadOnServer])
	}
	if !byID[eStarOnServer].Starred {
		t.Fatalf("offline starred:false cleared server starred: %+v", byID[eStarOnServer])
	}
	if !byID[eFresh].Read || !byID[eFresh].Starred {
		t.Fatalf("eFresh did not merge read+starred win: %+v", byID[eFresh])
	}

	// Carol's entry was untouched.
	var carolEntry FeedEntry
	h.expect(t, http.StatusOK, http.MethodGet, fmt.Sprintf("/feeds/entries/%d", eCarol), "carol", "", &carolEntry)
	if carolEntry.Read || carolEntry.Starred {
		t.Fatalf("bob reconcile mutated carol entry: %+v", carolEntry)
	}

	// Exactly one state-changed event with only eFresh and updated unread count (1: eStarOnServer).
	events := h.stateEvents()
	if len(events) != 1 || len(events[0].Entries) != 1 || events[0].Entries[0].EntryID != eFresh || events[0].UnreadCounts[bobFeed.ID] != 1 {
		t.Fatalf("reconcile events = %+v", events)
	}

	// Re-sending the same offline read:false / starred:false does not change server state or emit an event.
	var noopRes ReconcileResult
	h.expect(t, http.StatusOK, http.MethodPost, "/feeds/entries/state/reconcile", "bob",
		fmt.Sprintf(`{"items":[{"entryId":%d,"read":false},{"entryId":%d,"starred":false}]}`, eReadOnServer, eStarOnServer),
		&noopRes)
	if noopRes.Changed != 0 {
		t.Fatalf("noop reconcile changed = %d, want 0", noopRes.Changed)
	}
	if events := h.stateEvents(); len(events) != 0 {
		t.Fatalf("noop reconcile emitted event: %+v", events)
	}

	// Batch > maxReconcileItems -> 400.
	oversized := make([]ReconcileItem, maxReconcileItems+1)
	for i := range oversized {
		oversized[i] = ReconcileItem{EntryID: eFresh, Read: ptrBool(true)}
	}
	bigRaw, _ := json.Marshal(reconcileEntryStatesRequest{Items: oversized})
	h.expect(t, http.StatusBadRequest, http.MethodPost, "/feeds/entries/state/reconcile", "bob", string(bigRaw), nil)
}

func TestFeeds_MarkAllReadSingleOpAndFilters(t *testing.T) {
	h := newEntryHarness(t)
	bob := h.users["bob"]
	carol := h.users["carol"]
	lookup := publicLookup(t, "feeds.example")

	techFeed := addTestFeedInFolder(t, h.database.Queries, bob, "https://feeds.example/tech.xml?token=secret-tok", "Tech", "Tech", lookup)
	newsFeed := addTestFeedInFolder(t, h.database.Queries, bob, "https://feeds.example/news.xml", "News", "News", lookup)
	neglectedFeed := addTestFeedInFolder(t, h.database.Queries, bob, "https://feeds.example/neglected.xml", "Neglected", "", lookup)
	carolFeed := addTestFeedInFolder(t, h.database.Queries, carol, "https://feeds.example/carol.xml", "Carol", "Tech", lookup)

	t0 := time.Date(2026, 6, 1, 10, 0, 0, 0, time.UTC)
	t1 := t0.Add(time.Hour)
	t2 := t0.Add(2 * time.Hour)

	techOldStarred := seedEntry(t, h.database.Queries, techFeed.ID, "to1", "Tech Old Starred", t0, t0)
	techMid := seedEntry(t, h.database.Queries, techFeed.ID, "tm1", "Tech Mid", t1, t1)
	techNew := seedEntry(t, h.database.Queries, techFeed.ID, "tn1", "Tech New", t2, t2)
	newsOld := seedEntry(t, h.database.Queries, newsFeed.ID, "no1", "News Old", t0, t0)
	carolEntry := seedEntry(t, h.database.Queries, carolFeed.ID, "c1", "Carol Item", t0, t0)

	// Star techOldStarred (while unread) and mark techMid already read with an earlier timestamp.
	h.expect(t, http.StatusOK, http.MethodPatch, fmt.Sprintf("/feeds/entries/%d/state", techOldStarred), "bob", `{"starred":true}`, nil)
	h.expect(t, http.StatusOK, http.MethodPatch, fmt.Sprintf("/feeds/entries/%d/state", techMid), "bob", `{"read":true}`, nil)
	var beforeMark EntryState
	h.expect(t, http.StatusOK, http.MethodPatch, fmt.Sprintf("/feeds/entries/%d/state", techMid), "bob", `{"read":true}`, &beforeMark)
	h.stateEvents()

	// Cross-account & invalid feedId -> 404 even for admin.
	h.expect(t, http.StatusNotFound, http.MethodPost, "/feeds/mark-read", "carol", fmt.Sprintf(`{"feedId":%d}`, techFeed.ID), nil)
	h.expect(t, http.StatusNotFound, http.MethodPost, "/feeds/mark-read", "admin", fmt.Sprintf(`{"feedId":%d}`, techFeed.ID), nil)
	h.expect(t, http.StatusNotFound, http.MethodPost, "/feeds/mark-read", "bob", `{"feedId":999999}`, nil)

	// 1) Mark-all-read scoped by feedId + before (t1): only techOldStarred becomes read, preserving starred & techMid's read_at!
	var res1 MarkAllReadResult
	h.expect(t, http.StatusOK, http.MethodPost, "/feeds/mark-read", "bob",
		fmt.Sprintf(`{"feedId":%d,"before":"%s"}`, techFeed.ID, t1.Format(time.RFC3339)),
		&res1)
	if res1.MarkedCount != 1 {
		t.Fatalf("res1.MarkedCount = %d, want 1", res1.MarkedCount)
	}
	var gotStarred FeedEntry
	h.expect(t, http.StatusOK, http.MethodGet, fmt.Sprintf("/feeds/entries/%d", techOldStarred), "bob", "", &gotStarred)
	if !gotStarred.Read || !gotStarred.Starred {
		t.Fatalf("starred flag lost or not read: %+v", gotStarred)
	}
	var gotMid FeedEntry
	h.expect(t, http.StatusOK, http.MethodGet, fmt.Sprintf("/feeds/entries/%d", techMid), "bob", "", &gotMid)
	if gotMid.ReadAt == nil || !gotMid.ReadAt.Equal(*beforeMark.ReadAt) {
		t.Fatalf("existing read_at overwritten: got %v, want %v", gotMid.ReadAt, beforeMark.ReadAt)
	}
	var gotNew FeedEntry
	h.expect(t, http.StatusOK, http.MethodGet, fmt.Sprintf("/feeds/entries/%d", techNew), "bob", "", &gotNew)
	if gotNew.Read {
		t.Fatalf("entry after before cutoff was marked read: %+v", gotNew)
	}

	// 2) Mark-all-read scoped by folder="News": marks newsOld without touching techNew or carol.
	var res2 MarkAllReadResult
	h.expect(t, http.StatusOK, http.MethodPost, "/feeds/mark-read", "bob", `{"folder":"News"}`, &res2)
	if res2.MarkedCount != 1 {
		t.Fatalf("res2.MarkedCount = %d, want 1", res2.MarkedCount)
	}
	var gotNewsOld FeedEntry
	h.expect(t, http.StatusOK, http.MethodGet, fmt.Sprintf("/feeds/entries/%d", newsOld), "bob", "", &gotNewsOld)
	if !gotNewsOld.Read {
		t.Fatalf("newsOld not marked read")
	}

	// 3) Bulk neglected feed test: seed 500 entries and mark all read in one operation.
	for i := range 500 {
		ts := t0.Add(time.Duration(i) * time.Second)
		seedEntry(t, h.database.Queries, neglectedFeed.ID, fmt.Sprintf("bulk-%d", i), fmt.Sprintf("Bulk %d", i), ts, ts)
	}
	var res3 MarkAllReadResult
	h.expect(t, http.StatusOK, http.MethodPost, "/feeds/mark-read", "bob", fmt.Sprintf(`{"feedId":%d}`, neglectedFeed.ID), &res3)
	if res3.MarkedCount != 500 {
		t.Fatalf("bulk MarkedCount = %d, want 500", res3.MarkedCount)
	}
	var gotNeglected Feed
	h.expect(t, http.StatusOK, http.MethodGet, fmt.Sprintf("/feeds/%d", neglectedFeed.ID), "bob", "", &gotNeglected)
	if gotNeglected.UnreadCount != 0 {
		t.Fatalf("neglected unreadCount = %d, want 0", gotNeglected.UnreadCount)
	}

	// 4) Unscoped mark-all-read (empty body) marks remaining techNew read; repeating emits no event.
	var res4 MarkAllReadResult
	h.expect(t, http.StatusOK, http.MethodPost, "/feeds/mark-read", "bob", "", &res4)
	if res4.MarkedCount != 1 {
		t.Fatalf("unscoped MarkedCount = %d, want 1", res4.MarkedCount)
	}
	events := h.stateEvents()
	if len(events) != 4 {
		t.Fatalf("mark-all-read events = %d, want 4", len(events))
	}
	for _, ev := range events {
		if !ev.MarkAllRead {
			t.Fatalf("expected MarkAllRead=true in %+v", ev)
		}
		raw, _ := json.Marshal(ev)
		if strings.Contains(string(raw), "secret-tok") || strings.Contains(string(raw), "feeds.example") {
			t.Fatalf("mark-all-read event leaked URL/token: %s", raw)
		}
	}

	var res5 MarkAllReadResult
	h.expect(t, http.StatusOK, http.MethodPost, "/feeds/mark-read", "bob", "{}", &res5)
	if res5.MarkedCount != 0 {
		t.Fatalf("repeat mark-all-read MarkedCount = %d, want 0", res5.MarkedCount)
	}
	if extra := h.stateEvents(); len(extra) != 0 {
		t.Fatalf("repeat mark-all-read emitted event: %+v", extra)
	}

	// Carol's entry remains unread.
	var gotCarol FeedEntry
	h.expect(t, http.StatusOK, http.MethodGet, fmt.Sprintf("/feeds/entries/%d", carolEntry), "carol", "", &gotCarol)
	if gotCarol.Read {
		t.Fatalf("bob mark-all-read affected carol entry")
	}
}

func TestFeeds_RetentionAgreementWithStateAPI(t *testing.T) {
	h := newEntryHarness(t)
	ctx := context.Background()
	bob := h.users["bob"]

	now := time.Date(2026, 6, 15, 10, 0, 0, 0, time.UTC)
	var batch atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/rss+xml")
		switch batch.Load() {
		case 0:
			_, _ = io.WriteString(w, `<rss version="2.0"><channel><title>Retention</title>
				<item><guid>e1</guid><title>Oldest</title><pubDate>Mon, 01 Jun 2026 10:00:00 +0000</pubDate></item>
				<item><guid>e2</guid><title>Old 2</title><pubDate>Tue, 02 Jun 2026 10:00:00 +0000</pubDate></item>
				<item><guid>e3</guid><title>Mid</title><pubDate>Wed, 03 Jun 2026 10:00:00 +0000</pubDate></item>
				<item><guid>e4</guid><title>Newest</title><pubDate>Thu, 04 Jun 2026 10:00:00 +0000</pubDate></item>
			</channel></rss>`)
		case 1:
			_, _ = io.WriteString(w, `<rss version="2.0"><channel><title>Retention</title>
				<item><guid>e5</guid><title>Fresh</title><pubDate>Thu, 10 Sep 2026 10:00:00 +0000</pubDate></item>
			</channel></rss>`)
		default:
			_, _ = io.WriteString(w, `<rss version="2.0"><channel><title>Retention</title>
				<item><guid>e6</guid><title>Later</title><pubDate>Fri, 11 Sep 2026 10:00:00 +0000</pubDate></item>
			</channel></rss>`)
		}
	}))
	t.Cleanup(srv.Close)

	lookup := publicLookup(t, "feeds.example")
	feed := addTestFeed(t, h.database.Queries, bob, "http://feeds.example/rss.xml", lookup)

	runSync := func(maxEntries int, maxAge time.Duration) {
		t.Helper()
		engine := NewSyncEngine(SyncConfig{
			Database:          h.database,
			PollJitter:        -1,
			MaxEntriesPerFeed: maxEntries,
			MaxEntryAge:       maxAge,
			Lookup:            lookup,
			Fetcher:           httpFetcherForServer(t, "feeds.example", srv, func() time.Time { return now }),
			Now:               func() time.Time { return now },
		})
		if _, err := engine.SyncFeed(ctx, bob, feed.ID, false); err != nil {
			t.Fatalf("SyncFeed: %v", err)
		}
	}

	// Seed e1..e4 without cap.
	runSync(-1, -1)

	var listed EntryListResult
	h.expect(t, http.StatusOK, http.MethodGet, fmt.Sprintf("/feeds/entries?feedId=%d", feed.ID), "bob", "", &listed)
	idByGUID := map[string]int64{}
	for _, e := range listed.Entries {
		idByGUID[e.GUID] = e.ID
	}
	e1ID := idByGUID["e1"]
	e2ID := idByGUID["e2"]

	// Star e1 via PATCH state API and e2 via reconcile API.
	h.expect(t, http.StatusOK, http.MethodPatch, fmt.Sprintf("/feeds/entries/%d/state", e1ID), "bob", `{"starred":true}`, nil)
	h.expect(t, http.StatusOK, http.MethodPost, "/feeds/entries/state/reconcile", "bob",
		fmt.Sprintf(`{"items":[{"entryId":%d,"starred":true}]}`, e2ID), nil)

	// Mark all read via POST /feeds/mark-read — starred flags MUST survive.
	h.expect(t, http.StatusOK, http.MethodPost, "/feeds/mark-read", "bob", fmt.Sprintf(`{"feedId":%d}`, feed.ID), nil)

	// Clear star on e2 online so only e1 stays starred, then run cap = 2.
	h.expect(t, http.StatusOK, http.MethodPatch, fmt.Sprintf("/feeds/entries/%d/state", e2ID), "bob", `{"starred":false}`, nil)
	runSync(2, 90*24*time.Hour)

	afterCap, err := h.database.Queries.ListFeedEntries(ctx, feed.ID)
	if err != nil {
		t.Fatal(err)
	}
	capGUIDs := map[string]bool{}
	for _, e := range afterCap {
		capGUIDs[e.Guid] = true
	}
	if len(afterCap) != 3 || !capGUIDs["e1"] || !capGUIDs["e3"] || !capGUIDs["e4"] || capGUIDs["e2"] {
		t.Fatalf("after count cap = %+v", capGUIDs)
	}

	// Advance clock past 90d age window and sync batch 1: e3/e4 expire, starred e1 + fresh e5 stay.
	batch.Store(1)
	now = time.Date(2026, 9, 15, 10, 0, 0, 0, time.UTC)
	runSync(2, 90*24*time.Hour)

	afterAge, err := h.database.Queries.ListFeedEntries(ctx, feed.ID)
	if err != nil {
		t.Fatal(err)
	}
	ageGUIDs := map[string]bool{}
	for _, e := range afterAge {
		ageGUIDs[e.Guid] = true
	}
	if len(afterAge) != 2 || !ageGUIDs["e1"] || !ageGUIDs["e5"] {
		t.Fatalf("after age prune = %+v", ageGUIDs)
	}

	// Clear star on e1 via state API and re-sync: PruneFeedEntriesByAge now deletes e1.
	h.expect(t, http.StatusOK, http.MethodPatch, fmt.Sprintf("/feeds/entries/%d/state", e1ID), "bob", `{"starred":false}`, nil)
	batch.Store(2)
	runSync(2, 90*24*time.Hour)

	h.expect(t, http.StatusNotFound, http.MethodGet, fmt.Sprintf("/feeds/entries/%d", e1ID), "bob", "", nil)
}

func ptrBool(v bool) *bool { return &v }

func toNullTime(t time.Time) sql.NullTime {
	return sql.NullTime{Time: t.UTC(), Valid: true}
}
