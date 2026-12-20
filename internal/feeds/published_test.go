package feeds

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

const publishedURL = "https://203.0.113.5/news.xml?token=published-secret"

func (h entryHarness) feedEvents() []eventbus.FeedChanged {
	var out []eventbus.FeedChanged
	for _, evt := range drainBus(h.events) {
		if data, ok := evt.Data.(eventbus.FeedChanged); ok && evt.Kind == eventbus.EventFeedChanged {
			out = append(out, data)
		}
	}
	return out
}

// audienceOf returns the accounts the one feed_changed event heard since the
// last drain reaches: its audience, or its account when it has none.
func (h entryHarness) audienceOf(t *testing.T) []int64 {
	t.Helper()
	heard := h.feedEvents()
	if len(heard) != 1 {
		t.Fatalf("feed_changed events = %+v, want 1", heard)
	}
	if heard[0].Audience == nil {
		return []int64{heard[0].UserID}
	}
	return heard[0].Audience
}

func (h entryHarness) ids(names ...string) []int64 {
	out := make([]int64, 0, len(names))
	for _, n := range names {
		out = append(out, h.users[n])
	}
	slices.Sort(out)
	return out
}

func countRows(t *testing.T, database *db.DatabaseSqlc, query string, args ...any) int {
	t.Helper()
	var n int
	if err := database.Db.QueryRow(query, args...).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}

func findFeed(list []Feed, id int64) (Feed, bool) {
	for _, f := range list {
		if f.ID == id {
			return f, true
		}
	}
	return Feed{}, false
}

func promote(t *testing.T, database *db.DatabaseSqlc, userID int64) {
	t.Helper()
	if _, err := database.Db.Exec(`UPDATE users SET is_admin = 1 WHERE id = $1`, userID); err != nil {
		t.Fatal(err)
	}
}

func newGroup(t *testing.T, database *db.DatabaseSqlc, name string, members ...int64) int64 {
	t.Helper()
	ctx := context.Background()
	g, err := database.Queries.CreateGroup(ctx, name)
	if err != nil {
		t.Fatal(err)
	}
	for _, m := range members {
		if _, err := database.Queries.AddGroupMember(ctx, db.AddGroupMemberParams{GroupID: g.ID, UserID: m}); err != nil {
			t.Fatal(err)
		}
	}
	return g.ID
}

func everyoneID(t *testing.T, database *db.DatabaseSqlc) int64 {
	t.Helper()
	var id int64
	if err := database.Db.QueryRow(`SELECT id FROM groups WHERE name = 'everyone' AND builtin = 1`).Scan(&id); err != nil {
		t.Fatal(err)
	}
	return id
}

// sees reports whether as finds the feed in its list, by id, and in its
// entries, and fails when those disagree.
func (h entryHarness) sees(t *testing.T, as string, feedID int64) bool {
	t.Helper()
	var list []Feed
	h.expect(t, http.StatusOK, http.MethodGet, "/feeds", as, "", &list)
	_, inList := findFeed(list, feedID)
	want := http.StatusNotFound
	if inList {
		want = http.StatusOK
	}
	h.expect(t, want, http.MethodGet, fmt.Sprintf("/feeds/%d", feedID), as, "", nil)
	return inList
}

// TestPublished_AdminOnlyAndAddress covers publishing with POST /feeds, the
// admin-only rule on every mutating route, unknown groups, and that a
// non-admin never receives the address or the group names.
func TestPublished_AdminOnlyAndAddress(t *testing.T) {
	h := newEntryHarness(t)
	everyone := everyoneID(t, h.database)
	family := newGroup(t, h.database, "family", h.users["bob"])
	body := fmt.Sprintf(`{"url":"%s","name":"Town news","folder":"Local","groupIds":[%d,%d]}`, publishedURL, family, everyone)

	h.expect(t, http.StatusForbidden, http.MethodPost, "/feeds", "bob", body, nil)
	h.expect(t, http.StatusNotFound, http.MethodPost, "/feeds", "admin", fmt.Sprintf(`{"url":"%s","groupIds":[%d,999999]}`, publishedURL, family), nil)
	if n := countRows(t, h.database, `SELECT COUNT(*) FROM feeds`); n != 0 {
		t.Fatalf("refused publishes stored %d rows", n)
	}
	if heard := h.feedEvents(); len(heard) != 0 {
		t.Fatalf("refused publishes published %v", heard)
	}

	var published Feed
	h.expect(t, http.StatusCreated, http.MethodPost, "/feeds", "admin", body, &published)
	if !published.Published || published.URL != publishedURL || published.NotifyMode != NotifyModeOff || published.Hidden {
		t.Fatalf("published = %+v", published)
	}
	if len(published.Groups) != 2 || published.Groups[0] != (FeedGroup{ID: everyone, Name: "everyone"}) || published.Groups[1] != (FeedGroup{ID: family, Name: "family"}) {
		t.Fatalf("groups = %+v, want everyone then family", published.Groups)
	}
	h.audienceOf(t)

	// Bob sees it without its address or its groups.
	var bobList []Feed
	h.expect(t, http.StatusOK, http.MethodGet, "/feeds", "bob", "", &bobList)
	got, ok := findFeed(bobList, published.ID)
	if !ok || !got.Published || got.URL != "" || len(got.Groups) != 0 || got.Name != "Town news" {
		t.Fatalf("bob list = %+v", bobList)
	}
	path := fmt.Sprintf("/feeds/%d", published.ID)
	raw := h.expect(t, http.StatusOK, http.MethodGet, path, "bob", "", nil)
	if strings.Contains(raw, "published-secret") || strings.Contains(raw, "family") {
		t.Fatalf("bob get = %s", raw)
	}
	var adminGet Feed
	h.expect(t, http.StatusOK, http.MethodGet, path, "admin", "", &adminGet)
	if adminGet.URL != publishedURL || len(adminGet.Groups) != 2 {
		t.Fatalf("admin get = %+v", adminGet)
	}

	// Only an admin changes, regroups, syncs or removes it.
	var bobOwn Feed
	h.expect(t, http.StatusCreated, http.MethodPost, "/feeds", "bob", `{"url":"https://203.0.113.5/bob.xml"}`, &bobOwn)
	_ = h.feedEvents()
	h.expect(t, http.StatusForbidden, http.MethodPatch, path, "bob", `{"name":"Mine"}`, nil)
	h.expect(t, http.StatusForbidden, http.MethodPatch, path, "bob", `{"groupIds":[]}`, nil)
	h.expect(t, http.StatusForbidden, http.MethodDelete, path, "bob", "", nil)
	h.expect(t, http.StatusForbidden, http.MethodPost, path+"/sync", "bob", "", nil)
	h.expect(t, http.StatusForbidden, http.MethodPatch, fmt.Sprintf("/feeds/%d", bobOwn.ID), "bob", fmt.Sprintf(`{"groupIds":[%d]}`, everyone), nil)
	h.expect(t, http.StatusBadRequest, http.MethodPatch, path, "admin", `{"notifyMode":"all"}`, nil)
	h.expect(t, http.StatusNotFound, http.MethodPatch, path, "admin", `{"groupIds":[999999]}`, nil)
	if heard := h.feedEvents(); len(heard) != 0 {
		t.Fatalf("refused changes published %v", heard)
	}
	h.expect(t, http.StatusOK, http.MethodGet, path, "admin", "", &adminGet)
	if len(adminGet.Groups) != 2 {
		t.Fatalf("a refused regroup changed the groups: %+v", adminGet.Groups)
	}

	// Another account's personal feed is still not found, for an admin too.
	h.expect(t, http.StatusNotFound, http.MethodPatch, fmt.Sprintf("/feeds/%d", bobOwn.ID), "admin", `{"groupIds":[]}`, nil)
	h.expect(t, http.StatusNotFound, http.MethodGet, fmt.Sprintf("/feeds/%d", bobOwn.ID), "carol", "", nil)

	h.expect(t, http.StatusNoContent, http.MethodDelete, path, "admin", "", nil)
	if n := countRows(t, h.database, `SELECT COUNT(*) FROM feed_groups`); n != 0 {
		t.Fatalf("feed_groups rows after removal = %d", n)
	}
	h.expect(t, http.StatusNotFound, http.MethodGet, path, "bob", "", nil)
}

// TestPublished_VisibilityByGroup covers who sees a published feed: a member,
// not a non-member, a member of one of several groups, the publisher outside
// its groups, another admin outside its groups, and a pending account through
// the everyone group, and that hiding is per account.
func TestPublished_VisibilityByGroup(t *testing.T) {
	h := newEntryHarness(t)
	h.users["admin2"] = newAccount(t, h.database, "admin2")
	promote(t, h.database, h.users["admin2"])
	family := newGroup(t, h.database, "family", h.users["bob"])
	work := newGroup(t, h.database, "work", h.users["carol"])

	var feed Feed
	h.expect(t, http.StatusCreated, http.MethodPost, "/feeds", "admin", fmt.Sprintf(`{"url":"%s","groupIds":[%d]}`, publishedURL, family), &feed)
	now := time.Now().UTC()
	e1 := seedEntry(t, h.database.Queries, feed.ID, "g1", "One", now.Add(-time.Hour), now)

	if !h.sees(t, "bob", feed.ID) || h.sees(t, "carol", feed.ID) {
		t.Fatal("family-only feed: bob should see it and carol should not")
	}
	if !h.sees(t, "admin", feed.ID) || !h.sees(t, "admin2", feed.ID) {
		t.Fatal("the publisher and another admin, neither in family, should see it")
	}
	h.expect(t, http.StatusNotFound, http.MethodGet, fmt.Sprintf("/feeds/entries/%d", e1), "carol", "", nil)
	h.expect(t, http.StatusNotFound, http.MethodPut, fmt.Sprintf("/feeds/%d/hidden", feed.ID), "carol", "", nil)
	var carolEntries EntryListResult
	h.expect(t, http.StatusOK, http.MethodGet, "/feeds/entries", "carol", "", &carolEntries)
	if carolEntries.Total != 0 {
		t.Fatalf("carol sees entries of a feed she is not published to: %+v", carolEntries)
	}

	// Another admin manages it.
	h.expect(t, http.StatusOK, http.MethodPatch, fmt.Sprintf("/feeds/%d", feed.ID), "admin2", fmt.Sprintf(`{"groupIds":[%d,%d]}`, family, work), nil)
	if !h.sees(t, "carol", feed.ID) || !h.sees(t, "bob", feed.ID) {
		t.Fatal("published to family and work: bob and carol should both see it")
	}
	h.expect(t, http.StatusOK, http.MethodPatch, fmt.Sprintf("/feeds/%d", feed.ID), "admin", fmt.Sprintf(`{"groupIds":[%d]}`, work), nil)
	if h.sees(t, "bob", feed.ID) || !h.sees(t, "carol", feed.ID) {
		t.Fatal("moved to work: bob should lose it and carol keep it")
	}

	// A pending account in no group sees a feed published to everyone,
	// as path access treats it: everyone needs no membership row.
	h.users["erin"] = newAccount(t, h.database, "erin")
	if _, err := h.database.Db.Exec(`UPDATE users SET status = 'pending' WHERE id = $1`, h.users["erin"]); err != nil {
		t.Fatal(err)
	}
	if h.sees(t, "erin", feed.ID) {
		t.Fatal("erin sees a feed published to work")
	}
	h.expect(t, http.StatusOK, http.MethodPatch, fmt.Sprintf("/feeds/%d", feed.ID), "admin", fmt.Sprintf(`{"groupIds":[%d]}`, everyoneID(t, h.database)), nil)
	if !h.sees(t, "erin", feed.ID) || !h.sees(t, "bob", feed.ID) {
		t.Fatal("published to everyone: erin and bob should see it")
	}

	// Hiding is per account and idempotent, and the publisher may hide it.
	hidden := fmt.Sprintf("/feeds/%d/hidden", feed.ID)
	_ = h.feedEvents()
	h.expect(t, http.StatusNoContent, http.MethodPut, hidden, "bob", "", nil)
	h.expect(t, http.StatusNoContent, http.MethodPut, hidden, "bob", "", nil)
	if heard := h.feedEvents(); len(heard) != 2 || heard[0].Audience != nil || heard[0].UserID != h.users["bob"] {
		t.Fatalf("hide events = %+v, want bob's alone", heard)
	}
	var bobList []Feed
	h.expect(t, http.StatusOK, http.MethodGet, "/feeds", "bob", "", &bobList)
	if got, ok := findFeed(bobList, feed.ID); !ok || !got.Hidden || got.UnreadCount != 0 {
		t.Fatalf("bob's hidden feed = %+v %v", got, ok)
	}
	h.expect(t, http.StatusNotFound, http.MethodGet, fmt.Sprintf("/feeds/entries/%d", e1), "bob", "", nil)
	h.expect(t, http.StatusNoContent, http.MethodPut, hidden, "admin", "", nil)
	var carolList []Feed
	h.expect(t, http.StatusOK, http.MethodGet, "/feeds", "carol", "", &carolList)
	if got, _ := findFeed(carolList, feed.ID); got.Hidden || got.UnreadCount != 1 {
		t.Fatalf("carol affected by others' hides: %+v", got)
	}
	h.expect(t, http.StatusNoContent, http.MethodDelete, hidden, "bob", "", nil)
	h.expect(t, http.StatusOK, http.MethodGet, "/feeds", "bob", "", &bobList)
	if got, _ := findFeed(bobList, feed.ID); got.Hidden || got.UnreadCount != 1 {
		t.Fatalf("bob's shown feed = %+v", got)
	}

	// Hide applies only to a published feed.
	var bobOwn Feed
	h.expect(t, http.StatusCreated, http.MethodPost, "/feeds", "bob", `{"url":"https://203.0.113.5/bob.xml"}`, &bobOwn)
	h.expect(t, http.StatusNotFound, http.MethodPut, fmt.Sprintf("/feeds/%d/hidden", bobOwn.ID), "bob", "", nil)
	h.expect(t, http.StatusNotFound, http.MethodDelete, "/feeds/999999/hidden", "bob", "", nil)
}

// TestPublished_UnpublishAndAddressCollision covers publishing an existing
// personal feed, taking it back with an empty list, that the publisher
// cannot also hold a personal subscription to the address (so an unpublish
// cannot collide with one), and that an address is published once.
func TestPublished_UnpublishAndAddressCollision(t *testing.T) {
	h := newEntryHarness(t)
	h.users["admin2"] = newAccount(t, h.database, "admin2")
	promote(t, h.database, h.users["admin2"])
	everyone := everyoneID(t, h.database)
	publish := fmt.Sprintf(`{"url":"%s","groupIds":[%d]}`, publishedURL, everyone)

	var own Feed
	h.expect(t, http.StatusCreated, http.MethodPost, "/feeds", "admin", `{"url":"`+publishedURL+`"}`, &own)
	h.expect(t, http.StatusConflict, http.MethodPost, "/feeds", "admin", publish, nil)
	path := fmt.Sprintf("/feeds/%d", own.ID)
	h.expect(t, http.StatusOK, http.MethodPatch, path, "admin", `{"notifyMode":"all"}`, nil)
	_ = h.feedEvents()

	var converted Feed
	h.expect(t, http.StatusOK, http.MethodPatch, path, "admin", fmt.Sprintf(`{"groupIds":[%d]}`, everyone), &converted)
	if !converted.Published || converted.NotifyMode != NotifyModeOff || converted.ID != own.ID {
		t.Fatalf("converted = %+v", converted)
	}
	if got := h.audienceOf(t); !slices.Equal(got, h.ids("admin", "admin2", "bob", "carol")) {
		t.Fatalf("publish audience = %v", got)
	}
	h.expect(t, http.StatusConflict, http.MethodPost, "/feeds", "admin", `{"url":"`+publishedURL+`"}`, nil)
	h.expect(t, http.StatusConflict, http.MethodPost, "/feeds", "admin2", publish, nil)
	var admin2Own Feed
	h.expect(t, http.StatusCreated, http.MethodPost, "/feeds", "admin2", `{"url":"`+publishedURL+`"}`, &admin2Own)
	h.expect(t, http.StatusConflict, http.MethodPatch, fmt.Sprintf("/feeds/%d", admin2Own.ID), "admin2", fmt.Sprintf(`{"groupIds":[%d]}`, everyone), nil)

	now := time.Now().UTC()
	e1 := seedEntry(t, h.database.Queries, own.ID, "g1", "One", now, now)
	h.expect(t, http.StatusOK, http.MethodPatch, fmt.Sprintf("/feeds/entries/%d/state", e1), "bob", `{"read":true,"starred":true}`, nil)
	h.expect(t, http.StatusNoContent, http.MethodPut, path+"/hidden", "admin", "", nil)
	_ = h.feedEvents()

	var unpublished Feed
	h.expect(t, http.StatusOK, http.MethodPatch, path, "admin2", `{"groupIds":[]}`, &unpublished)
	if unpublished.Published || len(unpublished.Groups) != 0 || unpublished.URL != publishedURL {
		t.Fatalf("unpublished = %+v", unpublished)
	}
	if got := h.audienceOf(t); !slices.Equal(got, h.ids("admin", "admin2", "bob", "carol")) {
		t.Fatalf("unpublish audience = %v, want everyone who saw it", got)
	}
	if h.sees(t, "bob", own.ID) || h.sees(t, "admin2", own.ID) {
		t.Fatal("bob and admin2 still see a feed unpublished back to admin")
	}
	var adminList []Feed
	h.expect(t, http.StatusOK, http.MethodGet, "/feeds", "admin", "", &adminList)
	if got, ok := findFeed(adminList, own.ID); !ok || got.Hidden || got.Published || got.UnreadCount != 1 {
		t.Fatalf("admin's feed after unpublish = %+v %v (the hide must not stick)", got, ok)
	}
	if n := countRows(t, h.database, `SELECT COUNT(*) FROM feed_entry_states WHERE user_id = $1 AND entry_id = $2 AND read_at IS NOT NULL AND starred`, h.users["bob"], e1); n != 1 {
		t.Fatal("bob's read state was lost on unpublish")
	}

	// Publishing again brings bob's state back, and an empty list on a
	// personal feed changes nothing.
	h.expect(t, http.StatusOK, http.MethodPatch, path, "admin", `{"groupIds":[]}`, nil)
	h.expect(t, http.StatusOK, http.MethodPatch, path, "admin", fmt.Sprintf(`{"groupIds":[%d]}`, everyone), nil)
	var entry FeedEntry
	h.expect(t, http.StatusOK, http.MethodGet, fmt.Sprintf("/feeds/entries/%d", e1), "bob", "", &entry)
	if !entry.Read || !entry.Starred {
		t.Fatalf("bob's entry after republish = %+v", entry)
	}
}

// TestPublished_GroupDeletionAndLeaving covers that deleting a group gives a
// feed published only to it back to its publisher with its entries and read
// state, a feed published to other groups too just loses the group, and a
// person who leaves a group stops seeing its feed but keeps their hide.
func TestPublished_GroupDeletionAndLeaving(t *testing.T) {
	h := newEntryHarness(t)
	ctx := context.Background()
	family := newGroup(t, h.database, "family", h.users["bob"], h.users["carol"])
	work := newGroup(t, h.database, "work", h.users["carol"])

	var only, both Feed
	h.expect(t, http.StatusCreated, http.MethodPost, "/feeds", "admin", fmt.Sprintf(`{"url":"%s","groupIds":[%d]}`, publishedURL, family), &only)
	h.expect(t, http.StatusCreated, http.MethodPost, "/feeds", "admin", fmt.Sprintf(`{"url":"https://203.0.113.5/both.xml","groupIds":[%d,%d]}`, family, work), &both)
	now := time.Now().UTC()
	e1 := seedEntry(t, h.database.Queries, only.ID, "g1", "One", now, now)
	h.expect(t, http.StatusOK, http.MethodPatch, fmt.Sprintf("/feeds/entries/%d/state", e1), "bob", `{"starred":true}`, nil)
	h.expect(t, http.StatusNoContent, http.MethodPut, fmt.Sprintf("/feeds/%d/hidden", both.ID), "bob", "", nil)

	audience, err := h.database.Queries.ListGroupFeedAudience(ctx, family)
	if err != nil || !slices.Equal(audience, h.ids("admin", "bob", "carol")) {
		t.Fatalf("family's feed audience = %v %v", audience, err)
	}

	// Leaving: bob is out of family and sees neither feed; his hide stays.
	if _, err := h.database.Queries.RemoveGroupMember(ctx, db.RemoveGroupMemberParams{GroupID: family, UserID: h.users["bob"]}); err != nil {
		t.Fatal(err)
	}
	if h.sees(t, "bob", only.ID) || h.sees(t, "bob", both.ID) {
		t.Fatal("bob still sees family's feeds after leaving")
	}
	if n := countRows(t, h.database, `SELECT COUNT(*) FROM feed_hides WHERE user_id = $1`, h.users["bob"]); n != 1 {
		t.Fatalf("bob's hide rows = %d, want 1", n)
	}
	if _, err := h.database.Queries.AddGroupMember(ctx, db.AddGroupMemberParams{GroupID: family, UserID: h.users["bob"]}); err != nil {
		t.Fatal(err)
	}
	var bobList []Feed
	h.expect(t, http.StatusOK, http.MethodGet, "/feeds", "bob", "", &bobList)
	if got, ok := findFeed(bobList, both.ID); !ok || !got.Hidden {
		t.Fatalf("bob rejoined and lost his hide: %+v %v", got, ok)
	}

	if n, err := h.database.Queries.DeleteGroup(ctx, family); err != nil || n != 1 {
		t.Fatalf("DeleteGroup = %d %v", n, err)
	}
	var adminGet Feed
	h.expect(t, http.StatusOK, http.MethodGet, fmt.Sprintf("/feeds/%d", only.ID), "admin", "", &adminGet)
	if adminGet.Published || len(adminGet.Groups) != 0 || adminGet.URL != publishedURL {
		t.Fatalf("only-family feed after deleting family = %+v", adminGet)
	}
	if h.sees(t, "bob", only.ID) || h.sees(t, "carol", only.ID) {
		t.Fatal("members still see a feed whose only group was deleted")
	}
	if n := countRows(t, h.database, `SELECT COUNT(*) FROM feed_entries WHERE feed_id = $1`, only.ID); n != 1 {
		t.Fatalf("entries after group deletion = %d, want 1", n)
	}
	if n := countRows(t, h.database, `SELECT COUNT(*) FROM feed_entry_states WHERE user_id = $1 AND entry_id = $2 AND starred`, h.users["bob"], e1); n != 1 {
		t.Fatal("bob's state was lost with the group")
	}
	h.expect(t, http.StatusOK, http.MethodGet, fmt.Sprintf("/feeds/%d", both.ID), "admin", "", &adminGet)
	if !adminGet.Published || len(adminGet.Groups) != 1 || adminGet.Groups[0].ID != work {
		t.Fatalf("family-and-work feed after deleting family = %+v", adminGet)
	}
	if h.sees(t, "bob", both.ID) || !h.sees(t, "carol", both.ID) {
		t.Fatal("after deleting family only carol (work) should see the shared feed")
	}
}

// TestPublished_EventAudience covers who a change to or a sync of a feed
// reaches: the publisher, admins and the members of its groups, never anyone
// else, and that no event carries the address.
func TestPublished_EventAudience(t *testing.T) {
	h := newEntryHarness(t)
	family := newGroup(t, h.database, "family", h.users["bob"])
	var feed Feed
	h.expect(t, http.StatusCreated, http.MethodPost, "/feeds", "admin", fmt.Sprintf(`{"url":"%s","groupIds":[%d]}`, publishedURL, family), &feed)
	if got := h.audienceOf(t); !slices.Equal(got, h.ids("admin", "bob")) {
		t.Fatalf("publish audience = %v, want admin and bob", got)
	}
	path := fmt.Sprintf("/feeds/%d", feed.ID)
	h.expect(t, http.StatusOK, http.MethodPatch, path, "admin", `{"name":"Town"}`, nil)
	if got := h.audienceOf(t); !slices.Equal(got, h.ids("admin", "bob")) {
		t.Fatalf("rename audience = %v", got)
	}
	h.expect(t, http.StatusOK, http.MethodPatch, path, "admin", fmt.Sprintf(`{"groupIds":[%d]}`, everyoneID(t, h.database)), nil)
	if got := h.audienceOf(t); !slices.Equal(got, h.ids("admin", "bob", "carol")) {
		t.Fatalf("regroup audience = %v, want before and after", got)
	}
	var personal Feed
	h.expect(t, http.StatusCreated, http.MethodPost, "/feeds", "carol", `{"url":"https://203.0.113.5/carol.xml"}`, &personal)
	if got := h.audienceOf(t); !slices.Equal(got, h.ids("carol")) {
		t.Fatalf("personal subscribe audience = %v", got)
	}
	h.expect(t, http.StatusNoContent, http.MethodDelete, path, "admin", "", nil)
	if got := h.audienceOf(t); !slices.Equal(got, h.ids("admin", "bob", "carol")) {
		t.Fatalf("remove audience = %v", got)
	}
}

// TestPublished_SyncNotificationsOPMLAndEvents covers that a published feed is
// fetched once, notifies nobody, is left out of OPML, and that its sync
// result reaches its audience.
func TestPublished_SyncNotificationsOPMLAndEvents(t *testing.T) {
	h := newEntryHarness(t)
	ctx := context.Background()
	admin, bob := h.users["admin"], h.users["bob"]
	family := newGroup(t, h.database, "family", bob)

	var mu sync.Mutex
	var fetches int
	doc := buildRSSDocument("Town", 2, "v1")
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		fetches++
		body := doc
		mu.Unlock()
		w.Header().Set("Content-Type", "application/rss+xml")
		_, _ = io.WriteString(w, body)
	}))
	t.Cleanup(srv.Close)
	lookup := publicLookup(t, "feeds.example")
	const feedURL = "http://feeds.example/town.xml?token=town-secret"

	if _, err := Add(AddParams{Ctx: ctx, Queries: h.database.Queries, UserID: bob, URL: feedURL, Lookup: lookup, GroupIDs: []int64{family}}); err != ErrAdminOnly {
		t.Fatalf("non-admin Add with groups err = %v, want ErrAdminOnly", err)
	}
	res, err := Add(AddParams{Ctx: ctx, Database: h.database, Queries: h.database.Queries, UserID: admin, URL: feedURL, Lookup: lookup, GroupIDs: []int64{family}, IsAdmin: true})
	if err != nil {
		t.Fatal(err)
	}
	feed := res.Feed
	// Even a notify_mode left on (by an older release, say) notifies nobody.
	if _, err := h.database.Db.Exec(`UPDATE feeds SET notify_mode = 'all' WHERE id = $1`, feed.ID); err != nil {
		t.Fatal(err)
	}
	bobFeed := addTestFeed(t, h.database.Queries, bob, "http://feeds.example/town.xml?token=bob", lookup)

	engine := NewSyncEngine(SyncConfig{
		Database:   h.database,
		EventBus:   h.bus,
		PollJitter: -1,
		Lookup:     lookup,
		Fetcher:    httpFetcherForServer(t, "feeds.example", srv, time.Now),
	})
	_ = drainBus(h.events)

	if _, err := engine.SyncFeed(ctx, bob, feed.ID, false); err != ErrAdminOnly {
		t.Fatalf("bob SyncFeed published err = %v, want ErrAdminOnly", err)
	}
	bobRun, err := engine.SyncUserFeeds(ctx, bob, false)
	if err != nil || bobRun.FeedsPolled != 1 || bobRun.Feeds[0].FeedID != bobFeed.ID {
		t.Fatalf("bob SyncUserFeeds = %+v %v", bobRun, err)
	}
	adminRun, err := engine.SyncUserFeeds(ctx, admin, true)
	if err != nil || adminRun.FeedsPolled != 1 || adminRun.Feeds[0].FeedID != feed.ID {
		t.Fatalf("admin SyncUserFeeds = %+v %v", adminRun, err)
	}
	var publishedAudience, personalAudience []int64
	for _, evt := range drainBus(h.events) {
		if synced, ok := evt.Data.(eventbus.FeedSynced); ok {
			for _, f := range synced.Feeds {
				if f.FeedID == feed.ID {
					publishedAudience = f.Audience
				} else {
					personalAudience = f.Audience
				}
			}
		}
	}
	if !slices.Equal(publishedAudience, h.ids("admin", "bob")) || personalAudience != nil {
		t.Fatalf("feed_synced audiences = %v (published), %v (personal)", publishedAudience, personalAudience)
	}

	// New entries on a later background run: still one fetch per row, and
	// no notification batch for anyone.
	mu.Lock()
	doc = buildRSSDocument("Town", 4, "v2")
	fetches = 0
	mu.Unlock()
	if _, err := h.database.Db.Exec(`UPDATE feeds SET next_fetch_at = NULL`); err != nil {
		t.Fatal(err)
	}
	due, err := engine.SyncDue(ctx)
	if err != nil || due.FeedsPolled != 2 || fetches != 2 {
		t.Fatalf("SyncDue = %+v %v, fetches %d", due, err, fetches)
	}
	if n := countRows(t, h.database, `SELECT COUNT(*) FROM feed_notification_batches`); n != 0 {
		t.Fatalf("notification batches = %d, want 0", n)
	}
	if n := countRows(t, h.database, `SELECT COUNT(*) FROM feed_entries WHERE feed_id = $1`, feed.ID); n != 6 {
		t.Fatalf("published entries = %d, want 6", n)
	}

	// OPML export is personal feeds only, the admin's too.
	var buf bytes.Buffer
	if err := ExportOPML(ExportOPMLParams{Ctx: ctx, Queries: h.database.Queries, UserID: admin, Writer: &buf}); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(buf.String(), "town-secret") || strings.Contains(buf.String(), "<outline") {
		t.Fatalf("admin OPML includes the published feed: %s", buf.String())
	}

	// Bob importing the published address makes a personal subscription.
	opml := `<?xml version="1.0"?><opml version="2.0"><body><outline type="rss" text="Town" xmlUrl="http://feeds.example/town.xml?token=town-secret"/></body></opml>`
	imported, err := ImportOPML(OPMLImportParams{Ctx: ctx, Queries: h.database.Queries, UserID: bob, Reader: strings.NewReader(opml), Lookup: lookup})
	if err != nil || imported.Added != 1 {
		t.Fatalf("import = %+v %v", imported, err)
	}
	if n := countRows(t, h.database, `SELECT COUNT(*) FROM feeds WHERE url = $1`, feedURL); n != 2 {
		t.Fatalf("rows for the address = %d, want 2", n)
	}
}

// publishAs stores a feed for userID and publishes it to groupIDs straight
// through the queries, as an account that was an admin when it published.
func publishAs(t *testing.T, database *db.DatabaseSqlc, userID int64, url, siteLink string, groupIDs ...int64) int64 {
	t.Helper()
	ctx := context.Background()
	row, err := database.Queries.CreateFeed(ctx, db.CreateFeedParams{UserID: userID, Url: url, SiteLink: siteLink})
	if err != nil {
		t.Fatal(err)
	}
	encoded := "["
	for i, id := range groupIDs {
		if i > 0 {
			encoded += ","
		}
		encoded += fmt.Sprint(id)
	}
	if _, err := database.Queries.AddFeedGroups(ctx, db.AddFeedGroupsParams{FeedID: row.ID, GroupIds: encoded + "]"}); err != nil {
		t.Fatal(err)
	}
	return row.ID
}

// TestPublished_MemberOfTwoGroupsSeesEachEntryOnce: a member of two of a
// feed's groups gets the feed once and each of its entries once, in the
// list, the count, the unread count and mark-read.
func TestPublished_MemberOfTwoGroupsSeesEachEntryOnce(t *testing.T) {
	h := newEntryHarness(t)
	family := newGroup(t, h.database, "family", h.users["bob"])
	work := newGroup(t, h.database, "work", h.users["bob"])
	feedID := publishAs(t, h.database, h.users["admin"], publishedURL, "", family, work, everyoneID(t, h.database))
	now := time.Now().UTC()
	seedEntry(t, h.database.Queries, feedID, "g1", "One", now.Add(-time.Hour), now)
	seedEntry(t, h.database.Queries, feedID, "g2", "Two", now, now)

	var list []Feed
	h.expect(t, http.StatusOK, http.MethodGet, "/feeds", "bob", "", &list)
	if len(list) != 1 || list[0].UnreadCount != 2 {
		t.Fatalf("bob's feeds = %+v, want the feed once with 2 unread", list)
	}
	var entries EntryListResult
	h.expect(t, http.StatusOK, http.MethodGet, "/feeds/entries", "bob", "", &entries)
	if entries.Total != 2 || len(entries.Entries) != 2 {
		t.Fatalf("bob's entries = %+v, want 2", entries)
	}
	var marked MarkAllReadResult
	h.expect(t, http.StatusOK, http.MethodPost, "/feeds/mark-read", "bob", `{}`, &marked)
	if marked.MarkedCount != 2 {
		t.Fatalf("mark-read = %+v, want 2", marked)
	}
}

// TestPublished_SiteLinkForNonAdmins: a published feed's site link reaches a
// non-admin without its query, fragment or userinfo, which can carry the
// same token as the address; admins and a personal feed's owner get it whole.
func TestPublished_SiteLinkForNonAdmins(t *testing.T) {
	h := newEntryHarness(t)
	const site = "https://user:pw@203.0.113.5/news/?key=site-secret#top"
	feedID := publishAs(t, h.database, h.users["admin"], publishedURL, site, everyoneID(t, h.database))
	path := fmt.Sprintf("/feeds/%d", feedID)

	var got Feed
	h.expect(t, http.StatusOK, http.MethodGet, path, "bob", "", &got)
	if got.SiteLink != "https://203.0.113.5/news/" {
		t.Fatalf("bob's site link = %q", got.SiteLink)
	}
	var list []Feed
	h.expect(t, http.StatusOK, http.MethodGet, "/feeds", "bob", "", &list)
	if f, _ := findFeed(list, feedID); f.SiteLink != "https://203.0.113.5/news/" {
		t.Fatalf("bob's listed site link = %q", f.SiteLink)
	}
	h.expect(t, http.StatusOK, http.MethodGet, path, "admin", "", &got)
	if got.SiteLink != site {
		t.Fatalf("admin's site link = %q, want it whole", got.SiteLink)
	}

	own := publishAs(t, h.database, h.users["bob"], "https://203.0.113.5/bob.xml", site)
	if _, err := h.database.Db.Exec(`DELETE FROM feed_groups WHERE feed_id = $1`, own); err != nil {
		t.Fatal(err)
	}
	h.expect(t, http.StatusOK, http.MethodGet, fmt.Sprintf("/feeds/%d", own), "bob", "", &got)
	if got.SiteLink != site {
		t.Fatalf("bob's own site link = %q, want it whole", got.SiteLink)
	}
}

// TestPublished_DemotedPublisher: an account that published a feed and is no
// longer an admin is a member like any other: no address, 403 on every
// change, and 409 following the same address, which its row still holds.
func TestPublished_DemotedPublisher(t *testing.T) {
	h := newEntryHarness(t)
	h.users["dave"] = newAccount(t, h.database, "dave")
	feedID := publishAs(t, h.database, h.users["dave"], publishedURL, "", everyoneID(t, h.database))
	path := fmt.Sprintf("/feeds/%d", feedID)

	var got Feed
	h.expect(t, http.StatusOK, http.MethodGet, path, "dave", "", &got)
	if !got.Published || got.URL != "" {
		t.Fatalf("demoted publisher's feed = %+v, want published without its address", got)
	}
	h.expect(t, http.StatusForbidden, http.MethodPatch, path, "dave", `{"name":"Mine"}`, nil)
	h.expect(t, http.StatusForbidden, http.MethodPatch, path, "dave", `{"groupIds":[]}`, nil)
	h.expect(t, http.StatusForbidden, http.MethodDelete, path, "dave", "", nil)
	h.expect(t, http.StatusForbidden, http.MethodPost, path+"/sync", "dave", "", nil)
	h.expect(t, http.StatusConflict, http.MethodPost, "/feeds", "dave", `{"url":"`+publishedURL+`"}`, nil)
	if n := countRows(t, h.database, `SELECT COUNT(*) FROM feed_groups WHERE feed_id = $1`, feedID); n != 1 {
		t.Fatalf("a refused change touched the groups: %d rows", n)
	}
}

// TestPublished_NonViewerGetsNotFound: an account that does not see a
// published feed gets the same 404 as for an id that names nothing, on every
// entry route, and writes no state.
func TestPublished_NonViewerGetsNotFound(t *testing.T) {
	h := newEntryHarness(t)
	family := newGroup(t, h.database, "family", h.users["bob"])
	feedID := publishAs(t, h.database, h.users["admin"], publishedURL, "", family)
	now := time.Now().UTC()
	entryID := seedEntry(t, h.database.Queries, feedID, "g1", "One", now, now)
	if err := h.database.Queries.InsertFeedEntryImage(context.Background(), db.InsertFeedEntryImageParams{EntryID: entryID, ImageKey: "k1", OriginalUrl: "https://203.0.113.5/a.png"}); err != nil {
		t.Fatal(err)
	}

	same := func(name, method, seen, missing, body string) {
		t.Helper()
		got := h.expect(t, http.StatusNotFound, method, seen, "carol", body, nil)
		want := h.expect(t, http.StatusNotFound, method, missing, "carol", body, nil)
		if got != want {
			t.Errorf("%s: carol got %q, a missing id %q", name, got, want)
		}
	}
	same("state", http.MethodPatch, fmt.Sprintf("/feeds/entries/%d/state", entryID), "/feeds/entries/999999/state", `{"read":true,"starred":true}`)
	same("image", http.MethodGet, fmt.Sprintf("/feeds/entries/%d/images/k1", entryID), "/feeds/entries/999999/images/k1", "")
	got := h.expect(t, http.StatusNotFound, http.MethodPost, "/feeds/mark-read", "carol", fmt.Sprintf(`{"feedId":%d}`, feedID), nil)
	if want := h.expect(t, http.StatusNotFound, http.MethodPost, "/feeds/mark-read", "carol", `{"feedId":999999}`, nil); got != want {
		t.Errorf("mark-read: carol got %q, a missing id %q", got, want)
	}

	var res ReconcileResult
	h.expect(t, http.StatusOK, http.MethodPost, "/feeds/entries/state/reconcile", "carol", fmt.Sprintf(`{"items":[{"entryId":%d,"read":true,"starred":true}]}`, entryID), &res)
	if res.Changed != 0 || len(res.States) != 0 {
		t.Fatalf("carol's reconcile = %+v, want nothing", res)
	}
	if n := countRows(t, h.database, `SELECT COUNT(*) FROM feed_entry_states WHERE user_id = $1`, h.users["carol"]); n != 0 {
		t.Fatalf("carol wrote %d state rows to a feed she does not see", n)
	}
}

// cspell:ignore locktype objsubid datname objid

// publishLockWaiters counts the transactions waiting on this schema's
// publish lock for url.
func publishLockWaiters(t *testing.T, database *db.DatabaseSqlc, url string) int {
	t.Helper()
	var n int
	if err := database.Db.QueryRow(`SELECT COUNT(*) FROM pg_locks
		WHERE locktype = 'advisory' AND NOT granted AND objsubid = 1
			AND database = (SELECT oid FROM pg_database WHERE datname = current_database())
			AND objid = CAST(hashtext(current_schema() || ':feed-publish:' || $1)::BIGINT & 4294967295 AS OID)`, url).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}

// TestPublish_TakesTheAddressLock: two admins publishing one address at once
// both queue on the publish lock for it, and once it is released exactly one
// publishes and the other is told it is already published.
func TestPublish_TakesTheAddressLock(t *testing.T) {
	h := newEntryHarness(t)
	ctx := context.Background()
	h.users["admin2"] = newAccount(t, h.database, "admin2")
	promote(t, h.database, h.users["admin2"])
	everyone := everyoneID(t, h.database)
	lookup := publicLookup(t, "feeds.example")
	const url = "http://feeds.example/town.xml?token=town-secret"

	tx, err := h.database.Db.BeginTx(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = tx.Rollback() })
	if err := db.New(tx).LockFeedPublish(ctx, url); err != nil {
		t.Fatal(err)
	}

	done := make(chan error, 2)
	for i, as := range []string{"admin", "admin2"} {
		go func() {
			_, err := Add(AddParams{Ctx: ctx, Database: h.database, Queries: h.database.Queries, UserID: h.users[as], URL: url, Lookup: lookup, GroupIDs: []int64{everyone}, IsAdmin: true})
			done <- err
		}()
		deadline := time.Now().Add(10 * time.Second)
		for publishLockWaiters(t, h.database, url) <= i {
			select {
			case err := <-done:
				t.Fatalf("%s finished (%v) while the publish lock was held: it does not take it", as, err)
			default:
			}
			if time.Now().After(deadline) {
				t.Fatalf("%s never waited on the publish lock", as)
			}
			time.Sleep(5 * time.Millisecond)
		}
	}
	if err := tx.Rollback(); err != nil {
		t.Fatal(err)
	}

	var won, refused int
	for range 2 {
		select {
		case err := <-done:
			switch {
			case err == nil:
				won++
			case errors.Is(err, ErrAlreadyPublished):
				refused++
			default:
				t.Fatalf("publish err = %v", err)
			}
		case <-time.After(10 * time.Second):
			t.Fatal("still waiting after the publish lock was released")
		}
	}
	if won != 1 || refused != 1 {
		t.Fatalf("won %d, refused %d; want one of each", won, refused)
	}
	if n := countRows(t, h.database, `SELECT COUNT(*) FROM feeds AS f WHERE f.url = $1 AND EXISTS (SELECT 1 FROM feed_groups AS fg WHERE fg.feed_id = f.id)`, url); n != 1 {
		t.Fatalf("published rows for the address = %d, want 1", n)
	}
}
