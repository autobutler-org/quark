// Package feeds owns RSS/Atom subscription fetching, parsing, storage, and HTTP routes.
package feeds

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"net"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"time"
	"unicode/utf8"
)

// Bounds a subscription stays inside. A feed URL is short even with a token.
// A name or folder is a label, not a document.
const (
	maxURLLength   = 4096
	maxLabelLength = 200
	maxPageBytes   = 1 << 20
	maxRedirects   = 5
	maxCandidates  = 20
)

// Supported per-feed notification modes (#3717).
const (
	NotifyModeOff    = "off"
	NotifyModeAll    = "all"
	NotifyModeDigest = "digest"
)

// Sentinel errors the caller maps onto a status code. Their text is written
// for a person to read, and none of it contains the address they sent.
var (
	// ErrInvalidURL reports an address that is not an http or https URL.
	ErrInvalidURL error = serverutil.NewHttpError(http.StatusBadRequest, "that address is not a valid http or https url")
	// ErrForbiddenAddress reports an address that resolves to a private,
	// loopback or link-local range, or that is not a public address at all.
	ErrForbiddenAddress error = serverutil.NewHttpError(http.StatusBadRequest, "that address is not allowed")
	// ErrUnresolved reports a hostname that did not resolve.
	ErrUnresolved error = serverutil.NewHttpError(http.StatusBadRequest, "that address could not be resolved")
	// ErrFetchFailed reports a page that could not be fetched. The address
	// itself was allowed.
	ErrFetchFailed error = serverutil.NewHttpError(http.StatusBadRequest, "could not fetch that page")
	// ErrNoFeed reports a page with no feed link.
	ErrNoFeed error = serverutil.NewHttpError(http.StatusBadRequest, "no feed was found on that page")
	// ErrSeveralFeeds reports a page that offers more than one feed. The
	// result's Candidates are the ones to subscribe to by URL.
	ErrSeveralFeeds = errors.New("that page offers several feeds")
	// ErrAlreadySubscribed reports a second subscription of the same feed
	// URL for one account.
	ErrAlreadySubscribed error = serverutil.NewHttpError(http.StatusConflict, "you already subscribe to that feed")
	// ErrNotFound reports a subscription id the account does not have,
	// another account's included.
	ErrNotFound error = serverutil.NewHttpError(http.StatusNotFound, "feed not found")
	// ErrInvalidLabel reports a name or folder containing a control character.
	ErrInvalidLabel error = serverutil.NewHttpError(http.StatusBadRequest, "the name or folder is not valid")
	// ErrLabelTooLong reports a name or folder over the length limit.
	ErrLabelTooLong error = serverutil.NewHttpError(http.StatusBadRequest, "the name or folder is too long")
	// ErrInvalidNotifyMode reports an unrecognized per-feed notification mode.
	ErrInvalidNotifyMode error = serverutil.NewHttpError(http.StatusBadRequest, "notify mode must be off, all, or digest")
	// ErrNoChange reports an update that names no name, folder, notifyMode or groupIds.
	ErrNoChange error = serverutil.NewHttpError(http.StatusBadRequest, "nothing to change")
	// ErrAdminOnly reports a non-admin publishing a feed to groups, or
	// changing, regrouping, syncing or removing one that is (#5175).
	ErrAdminOnly error = serverutil.NewHttpError(http.StatusForbidden, "only an admin can publish or change a published feed")
	// ErrAlreadyPublished reports publishing an address another published
	// feed already has: add groups to that feed instead.
	ErrAlreadyPublished error = serverutil.NewHttpError(http.StatusConflict, "that feed is already published; add groups to it instead")
	// ErrPublishedNotify reports a notification mode other than off on a
	// published feed, which notifies nobody.
	ErrPublishedNotify error = serverutil.NewHttpError(http.StatusBadRequest, "a published feed cannot notify")
	// ErrGroupNotFound reports a group id that names no group.
	ErrGroupNotFound error = serverutil.NewHttpError(http.StatusNotFound, "no group has that id")
	// ErrStoreFailed reports a failure while saving a subscription. It is
	// what a database error becomes when its text would repeat a feed URL.
	ErrStoreFailed = errors.New("could not save the feed")
	// ErrFeedTooLarge reports a feed response exceeding the maximum byte cap.
	ErrFeedTooLarge = errors.New("feed response exceeded size limit")
	// ErrParseFailed reports a feed response whose body could not be parsed
	// as RSS, Atom, RDF, or JSON Feed.
	ErrParseFailed = errors.New("could not parse feed")
)

// Feed is one account's subscription, or a feed an admin published to groups
// (Published), as the API serves it to that account. URL is empty and Groups
// is empty on a published feed served to an account that is not an admin: the
// address can carry a token, and the groups name other people's.
type Feed struct {
	ID                  int64       `json:"id"`
	URL                 string      `json:"url"`
	Published           bool        `json:"published"`
	Groups              []FeedGroup `json:"groups"`
	Hidden              bool        `json:"hidden"`
	Title               string      `json:"title"`
	Name                string      `json:"name"`
	SiteLink            string      `json:"siteLink"`
	Icon                string      `json:"icon"`
	Folder              string      `json:"folder"`
	ETag                string      `json:"etag"`
	LastModified        string      `json:"lastModified"`
	LastFetchedAt       *time.Time  `json:"lastFetchedAt"`
	NextFetchAt         *time.Time  `json:"nextFetchAt"`
	LastError           string      `json:"lastError"`
	ConsecutiveFailures int64       `json:"consecutiveFailures"`
	Failing             bool        `json:"failing"`
	NotifyMode          string      `json:"notifyMode"`
	DedupeAnomaly       bool        `json:"dedupeAnomaly"`
	UnreadCount         int64       `json:"unreadCount"`
	CreatedAt           time.Time   `json:"createdAt"`
	UpdatedAt           time.Time   `json:"updatedAt"`
}

// FeedGroup is a group a feed is published to.
type FeedGroup struct {
	ID   int64  `json:"id"`
	Name string `json:"name"`
}

// Candidate is one feed a site page offered. URL is absolute.
type Candidate struct {
	URL   string `json:"url"`
	Title string `json:"title"`
	Type  string `json:"type"`
}

// IPLookup resolves a hostname to the addresses it publishes. A nil lookup
// uses the system resolver.
type IPLookup func(ctx context.Context, host string) ([]net.IP, error)

// AddParams subscribes the account to a feed.
type AddParams struct {
	Ctx context.Context
	// Database runs a publish in one transaction. Nil runs it on Queries.
	Database *db.DatabaseSqlc
	Queries  db.Querier
	UserID   int64
	URL      string
	Name     string
	Folder   string
	Discover bool
	// GroupIDs publishes the feed to those groups; only an admin may
	// (IsAdmin), and its notification mode stays off. Empty subscribes.
	GroupIDs []int64
	IsAdmin  bool
	// Lookup and Fetch are nil in production. Tests set them so a
	// subscription can be checked without the network.
	Lookup IPLookup
	Fetch  pageFetcher
}

// AddResult is the subscription, or the candidates when a site offers several
// and nothing was stored. Audience is everyone a published feed reaches, and
// nil for a subscription.
type AddResult struct {
	Feed       Feed
	Candidates []Candidate
	Audience   []int64
}

// Add subscribes the account to a feed URL. When Discover is set, URL is a
// site page: it is fetched, and a single feed link is subscribed to. Several
// links return ErrSeveralFeeds and the candidates, and store nothing. No
// feed's entries are read.
func Add(params AddParams) (AddResult, error) {
	if params.UserID <= 0 {
		return AddResult{}, ErrNotFound
	}
	if len(params.GroupIDs) > 0 && !params.IsAdmin {
		return AddResult{}, ErrAdminOnly
	}
	name, err := cleanLabel(params.Name)
	if err != nil {
		return AddResult{}, err
	}
	folder, err := cleanLabel(params.Folder)
	if err != nil {
		return AddResult{}, err
	}
	pageURL, err := checkAddress(params.Ctx, params.URL, params.Lookup)
	if err != nil {
		return AddResult{}, err
	}
	if !params.Discover {
		return insertFeed(params, pageURL.String(), "", "", "", name, folder)
	}

	fetcher := params.Fetch
	if fetcher == nil {
		fetcher = safeFetcher{lookup: params.Lookup}
	}
	page, err := fetcher.Fetch(params.Ctx, pageURL)
	if err != nil {
		return AddResult{}, scrubFetch(err)
	}
	found := candidatesFromPage(page)
	kept := keepPublic(params, found.candidates)
	switch len(kept) {
	case 0:
		return AddResult{}, ErrNoFeed
	case 1:
		return insertFeed(params, kept[0].URL, kept[0].Title, siteLink(params, page, found.feedDocument), checkedIcon(params, found.icon), name, folder)
	default:
		return AddResult{Candidates: kept}, ErrSeveralFeeds
	}
}

// ListParams names whose feed list to return. IsAdmin keeps the address and
// groups of a published feed in the result.
type ListParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
	IsAdmin bool
}

// ListResult is an account's feed list, an empty slice when it has none.
type ListResult struct {
	Feeds []Feed
}

// List returns the account's personal subscriptions and the published feeds
// it sees, hidden ones included and marked, folders first.
func List(params ListParams) (ListResult, error) {
	rows, err := params.Queries.ListFeedsForUser(params.Ctx, params.UserID)
	if err != nil {
		return ListResult{}, scrubStore(err)
	}
	unreadByFeed := map[int64]int64{}
	if len(rows) > 0 {
		counts, countErr := params.Queries.CountUnreadByFeedForUser(params.Ctx, params.UserID)
		if countErr != nil {
			return ListResult{}, scrubStore(countErr)
		}
		unreadByFeed = make(map[int64]int64, len(counts))
		for _, c := range counts {
			unreadByFeed[c.FeedID] = c.UnreadCount
		}
	}
	groups, err := feedGroups(params.Ctx, params.Queries, 0, params.IsAdmin)
	if err != nil {
		return ListResult{}, err
	}
	feeds := make([]Feed, 0, len(rows))
	for _, row := range rows {
		feed := fromRow(row.Feed, row.Published, row.Hidden).forCaller(params.IsAdmin, groups[row.Feed.ID])
		feed.UnreadCount = unreadByFeed[row.Feed.ID]
		feeds = append(feeds, feed)
	}
	return ListResult{Feeds: feeds}, nil
}

// GetParams names one feed an account sees. IsAdmin keeps the address and
// groups of a published feed in the result.
type GetParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
	ID      int64
	IsAdmin bool
}

// GetResult is that subscription.
type GetResult struct {
	Feed Feed
}

// Get returns one of the account's subscriptions or a published feed it
// sees, or ErrNotFound.
func Get(params GetParams) (GetResult, error) {
	feed, err := getForCaller(params.Ctx, params.Queries, params.UserID, params.ID, params.IsAdmin)
	return GetResult{Feed: feed}, err
}

// getForCaller reads one feed userID sees and serves it: its published and
// hidden flags, its unread count, and its address and groups only if the
// caller may see them.
func getForCaller(ctx context.Context, queries db.Querier, userID, id int64, isAdmin bool) (Feed, error) {
	row, err := queries.GetFeed(ctx, db.GetFeedParams{ID: id, UserID: userID})
	if err != nil {
		return Feed{}, notFound(err)
	}
	return serve(ctx, queries, userID, row.Feed, row.Published, row.Hidden, isAdmin)
}

// serve turns row into what userID is shown: its groups and address only for
// an admin, and its unread count, which is 0 for a feed userID does not see.
func serve(ctx context.Context, queries db.Querier, userID int64, row db.Feed, published, hidden, isAdmin bool) (Feed, error) {
	groups, err := feedGroups(ctx, queries, row.ID, isAdmin)
	if err != nil {
		return Feed{}, err
	}
	feed := fromRow(row, published, hidden).forCaller(isAdmin, groups[row.ID])
	unread, err := queries.CountUnreadForFeed(ctx, db.CountUnreadForFeedParams{UserID: userID, FeedID: row.ID})
	if err != nil {
		return Feed{}, scrubStore(err)
	}
	feed.UnreadCount = unread
	return feed, nil
}

// feedGroups maps each published feed, or only feedID when it is set, to the
// groups it reaches. Only an admin is shown them, so for anyone else it reads
// nothing.
func feedGroups(ctx context.Context, queries db.Querier, feedID int64, isAdmin bool) (map[int64][]FeedGroup, error) {
	out := map[int64][]FeedGroup{}
	if !isAdmin {
		return out, nil
	}
	rows, err := queries.ListFeedGroups(ctx, sql.NullInt64{Int64: feedID, Valid: feedID != 0})
	if err != nil {
		return nil, scrubStore(err)
	}
	for _, row := range rows {
		out[row.FeedID] = append(out[row.FeedID], FeedGroup{ID: row.ID, Name: row.Name})
	}
	return out, nil
}

// UpdateParams renames a feed, moves it to a folder, updates its notification
// mode, or sets the groups it is published to (GroupIDs). A nil field is left
// as it is. A pointer to an empty string clears Name or Folder, and a pointer
// to an empty slice unpublishes the feed back to its publisher. IsAdmin is
// required to set groups and to change a published feed.
type UpdateParams struct {
	Ctx context.Context
	// Database runs the change in one transaction. Nil runs it on Queries.
	Database   *db.DatabaseSqlc
	Queries    db.Querier
	UserID     int64
	ID         int64
	Name       *string
	Folder     *string
	NotifyMode *string
	GroupIDs   *[]int64
	IsAdmin    bool
}

// UpdateResult is the feed as the caller now sees it, and everyone a change
// reaches: who saw it before or sees it after.
type UpdateResult struct {
	Feed     Feed
	Audience []int64
}

// Update renames one of the account's subscriptions or a published feed it
// sees, files it in a folder, updates its notification mode, publishes the
// account's own subscription to groups, or changes or clears a published
// feed's groups. A published feed changes for everyone, only an admin changes
// it, and it cannot notify. Clearing its groups makes it its publisher's
// personal feed again, entries and read state kept.
func Update(params UpdateParams) (UpdateResult, error) {
	if params.Name == nil && params.Folder == nil && params.NotifyMode == nil && params.GroupIDs == nil {
		return UpdateResult{}, ErrNoChange
	}
	found, err := params.Queries.GetFeed(params.Ctx, db.GetFeedParams{ID: params.ID, UserID: params.UserID})
	if err != nil {
		return UpdateResult{}, notFound(err)
	}
	row := found.Feed
	publishing := params.GroupIDs != nil && len(*params.GroupIDs) > 0
	if (found.Published || params.GroupIDs != nil) && !params.IsAdmin {
		return UpdateResult{}, ErrAdminOnly
	}
	published := publishing || (found.Published && params.GroupIDs == nil)
	name, folder, notifyMode := row.Name, row.Folder, row.NotifyMode
	if notifyMode == "" {
		notifyMode = NotifyModeOff
	}
	if params.Name != nil {
		if name, err = cleanLabel(*params.Name); err != nil {
			return UpdateResult{}, err
		}
	}
	if params.Folder != nil {
		if folder, err = cleanLabel(*params.Folder); err != nil {
			return UpdateResult{}, err
		}
	}
	if params.NotifyMode != nil {
		if notifyMode, err = cleanNotifyMode(*params.NotifyMode); err != nil {
			return UpdateResult{}, err
		}
		if published && notifyMode != NotifyModeOff {
			return UpdateResult{}, ErrPublishedNotify
		}
	}
	if published {
		notifyMode = NotifyModeOff
	}
	before, _, err := audience(params.Ctx, params.Queries, params.ID)
	if err != nil {
		return UpdateResult{}, err
	}
	var updated db.Feed
	err = withFeedTx(params.Ctx, params.Database, params.Queries, func(q db.Querier) error {
		var err error
		updated, err = q.UpdateFeed(params.Ctx, db.UpdateFeedParams{
			Name: name, Folder: folder, NotifyMode: notifyMode, ID: params.ID, UserID: params.UserID,
		})
		if err != nil {
			return notFound(err)
		}
		if params.GroupIDs == nil {
			return nil
		}
		if err := q.ClearFeedGroups(params.Ctx, params.ID); err != nil {
			return scrubStore(err)
		}
		return publishTo(params.Ctx, q, row, *params.GroupIDs)
	})
	if err != nil {
		return UpdateResult{}, err
	}
	// Served from the row, not reread: an admin who unpublished another
	// admin's feed no longer sees it.
	feed, err := serve(params.Ctx, params.Queries, params.UserID, updated, published, found.Hidden && published, params.IsAdmin)
	if err != nil {
		return UpdateResult{}, err
	}
	after, _, err := audience(params.Ctx, params.Queries, params.ID)
	if err != nil {
		return UpdateResult{}, err
	}
	return UpdateResult{Feed: feed, Audience: union(before, after)}, nil
}

// publishTo gives row the groups in groupIDs, which may be empty. An address
// another published feed has is ErrAlreadyPublished, and an id naming no
// group ErrGroupNotFound; either leaves the caller's transaction to roll back.
func publishTo(ctx context.Context, q db.Querier, row db.Feed, groupIDs []int64) error {
	ids := map[int64]bool{}
	for _, id := range groupIDs {
		ids[id] = true
	}
	if len(ids) == 0 {
		return nil
	}
	// The lock holds until the caller's transaction ends, so a second admin
	// publishing the address waits and then finds it taken.
	if err := q.LockFeedPublish(ctx, row.Url); err != nil {
		return scrubStore(err, row.Url)
	}
	taken, err := q.PublishedFeedHasURL(ctx, db.PublishedFeedHasURLParams{Url: row.Url, ID: row.ID})
	if err != nil {
		return scrubStore(err, row.Url)
	}
	if taken {
		return ErrAlreadyPublished
	}
	encoded, err := json.Marshal(groupIDs)
	if err != nil {
		return err
	}
	added, err := q.AddFeedGroups(ctx, db.AddFeedGroupsParams{FeedID: row.ID, GroupIds: string(encoded)})
	if err != nil {
		return scrubStore(err)
	}
	if added != int64(len(ids)) {
		return ErrGroupNotFound
	}
	return nil
}

// DeleteParams names the subscription to remove. IsAdmin is required to
// remove a published feed.
type DeleteParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
	ID      int64
	IsAdmin bool
}

// Delete unsubscribes the account, or removes a published feed for everyone,
// or returns ErrNotFound. It returns everyone who saw the feed.
func Delete(params DeleteParams) ([]int64, error) {
	found, err := params.Queries.GetFeed(params.Ctx, db.GetFeedParams{ID: params.ID, UserID: params.UserID})
	if err != nil {
		return nil, notFound(err)
	}
	if found.Published && !params.IsAdmin {
		return nil, ErrAdminOnly
	}
	saw, _, err := audience(params.Ctx, params.Queries, params.ID)
	if err != nil {
		return nil, err
	}
	n, err := params.Queries.DeleteFeed(params.Ctx, db.DeleteFeedParams{ID: params.ID, UserID: params.UserID})
	if err != nil {
		return nil, scrubStore(err)
	}
	if n == 0 {
		return nil, ErrNotFound
	}
	return saw, nil
}

// SetHiddenParams hides a published feed from one account, or shows it again.
type SetHiddenParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
	ID      int64
	Hidden  bool
}

// SetHidden hides or shows a published feed the account sees, for the
// account only; its publisher and admins may hide it too. Doing it twice is
// not an error. Any other id, a personal feed included, is ErrNotFound.
func SetHidden(params SetHiddenParams) error {
	found, err := params.Queries.GetFeed(params.Ctx, db.GetFeedParams{ID: params.ID, UserID: params.UserID})
	if err != nil {
		return notFound(err)
	}
	if !found.Published {
		return ErrNotFound
	}
	if params.Hidden {
		err = params.Queries.HideFeed(params.Ctx, db.HideFeedParams{UserID: params.UserID, FeedID: params.ID})
	} else {
		err = params.Queries.ShowFeed(params.Ctx, db.ShowFeedParams{UserID: params.UserID, FeedID: params.ID})
	}
	return scrubStore(err)
}

// audience returns every account that sees a feed, from the same feed_viewers
// rule the per-account queries use, and whether it is published. A feed that
// is gone has none.
func audience(ctx context.Context, queries db.Querier, feedID int64) ([]int64, bool, error) {
	rows, err := queries.ListFeedAudience(ctx, feedID)
	if err != nil {
		return nil, false, scrubStore(err)
	}
	ids := make([]int64, 0, len(rows))
	for _, row := range rows {
		ids = append(ids, row.UserID)
	}
	return ids, len(rows) > 0 && rows[0].Published, nil
}

// union returns the sorted ids in a or b, each once.
func union(a, b []int64) []int64 {
	out := slices.Concat(a, b)
	slices.Sort(out)
	return slices.Compact(out)
}

// PublishChangedParams names whose subscription changed. Audience, when set,
// sends the event to those accounts instead of UserID's alone.
type PublishChangedParams struct {
	EventBus *eventbus.Bus
	UserID   int64
	FeedID   int64
	Audience []int64
}

// PublishChanged tells the account's other sessions that a subscription
// changed, or every account in Audience that a feed it sees did. The event
// names the row, never the feed URL. Call it once the change has committed.
// A nil bus publishes nothing.
func PublishChanged(params PublishChangedParams) {
	if params.EventBus == nil || (params.UserID == 0 && len(params.Audience) == 0) {
		return
	}
	params.EventBus.Publish(eventbus.Event{
		Kind: eventbus.EventFeedChanged,
		Data: eventbus.FeedChanged{FeedID: params.FeedID, UserID: params.UserID, Audience: params.Audience},
	})
}

// pageBody is one fetched page. URL is the final address after redirects.
type pageBody struct {
	URL         *url.URL
	ContentType string
	Body        []byte
}

// pageFetcher fetches one page. The production fetcher refuses a private,
// loopback or link-local address. Tests pass a fake.
type pageFetcher interface {
	Fetch(ctx context.Context, page *url.URL) (pageBody, error)
}

// pageFeeds is what a fetched page offered.
type pageFeeds struct {
	candidates   []Candidate
	icon         string
	feedDocument bool
}

func fromRow(row db.Feed, published, hidden bool) Feed {
	var fetched *time.Time
	if row.LastFetchedAt.Valid {
		t := row.LastFetchedAt.Time.UTC()
		fetched = &t
	}
	var nextFetch *time.Time
	if row.NextFetchAt.Valid {
		t := row.NextFetchAt.Time.UTC()
		nextFetch = &t
	}
	notifyMode := row.NotifyMode
	if notifyMode == "" {
		notifyMode = NotifyModeOff
	}
	return Feed{
		ID:                  row.ID,
		URL:                 row.Url,
		Published:           published,
		Groups:              []FeedGroup{},
		Hidden:              hidden,
		Title:               row.Title,
		Name:                row.Name,
		SiteLink:            row.SiteLink,
		Icon:                row.Icon,
		Folder:              row.Folder,
		ETag:                row.Etag,
		LastModified:        row.LastModified,
		LastFetchedAt:       fetched,
		NextFetchAt:         nextFetch,
		LastError:           row.LastError,
		ConsecutiveFailures: row.ConsecutiveFailures,
		Failing:             row.Failing,
		NotifyMode:          notifyMode,
		DedupeAnomaly:       row.DedupeAnomaly,
		CreatedAt:           row.CreatedAt.UTC(),
		UpdatedAt:           row.UpdatedAt.UTC(),
	}
}

// forCaller gives an admin a published feed's groups and, for anyone else,
// blanks its address and cuts its site link to scheme, host and path: the
// address can carry a token, a site link found by discovery is the page the
// admin typed and can carry one too, the group names are other people's
// business, and only admins manage the feed.
func (f Feed) forCaller(isAdmin bool, groups []FeedGroup) Feed {
	switch {
	case isAdmin && groups != nil:
		f.Groups = groups
	case f.Published && !isAdmin:
		f.URL = ""
		f.SiteLink = bareLink(f.SiteLink)
	}
	return f
}

// bareLink is link without userinfo, query or fragment, or "" when it does
// not parse.
func bareLink(link string) string {
	u, err := url.Parse(link)
	if err != nil {
		return ""
	}
	u.User, u.RawQuery, u.ForceQuery, u.Fragment, u.RawFragment = nil, "", false, "", ""
	return u.String()
}

func insertFeed(params AddParams, feedURL, title, site, icon, name, folder string) (AddResult, error) {
	if params.Queries == nil {
		return AddResult{}, ErrStoreFailed
	}
	var row db.Feed
	err := withFeedTx(params.Ctx, params.Database, params.Queries, func(q db.Querier) error {
		var err error
		row, err = q.CreateFeed(params.Ctx, db.CreateFeedParams{
			UserID:   params.UserID,
			Url:      feedURL,
			Title:    title,
			Name:     name,
			SiteLink: site,
			Icon:     icon,
			Folder:   folder,
		})
		if err != nil {
			return scrubStore(err, feedURL, params.URL)
		}
		return publishTo(params.Ctx, q, row, params.GroupIDs)
	})
	if err != nil {
		return AddResult{}, err
	}
	published := len(params.GroupIDs) > 0
	feed, err := serve(params.Ctx, params.Queries, params.UserID, row, published, false, params.IsAdmin)
	if err != nil || !published {
		return AddResult{Feed: feed}, err
	}
	reach, _, err := audience(params.Ctx, params.Queries, row.ID)
	return AddResult{Feed: feed, Audience: reach}, err
}

// keepPublic drops candidates whose address is not allowed and repeats.
func keepPublic(params AddParams, in []Candidate) []Candidate {
	kept := make([]Candidate, 0, len(in))
	seen := map[string]bool{}
	for _, c := range in {
		checked, err := checkAddress(params.Ctx, c.URL, params.Lookup)
		if err != nil {
			continue
		}
		c.URL = checked.String()
		if seen[c.URL] {
			continue
		}
		seen[c.URL] = true
		c.Title = cleanTitle(c.Title)
		kept = append(kept, c)
		if len(kept) == maxCandidates {
			break
		}
	}
	return kept
}

func siteLink(params AddParams, page pageBody, feedDocument bool) string {
	if feedDocument || page.URL == nil {
		return ""
	}
	checked, err := checkAddress(params.Ctx, page.URL.String(), params.Lookup)
	if err != nil {
		return ""
	}
	return checked.String()
}

func checkedIcon(params AddParams, icon string) string {
	if icon == "" {
		return ""
	}
	checked, err := checkAddress(params.Ctx, icon, params.Lookup)
	if err != nil {
		return ""
	}
	return checked.String()
}

func cleanNotifyMode(mode string) (string, error) {
	switch mode {
	case NotifyModeOff, NotifyModeAll, NotifyModeDigest:
		return mode, nil
	default:
		return "", ErrInvalidNotifyMode
	}
}

func cleanLabel(s string) (string, error) {
	s = strings.TrimSpace(s)
	if utf8.RuneCountInString(s) > maxLabelLength {
		return "", ErrLabelTooLong
	}
	for _, r := range s {
		if r < 0x20 || r == 0x7f {
			return "", ErrInvalidLabel
		}
	}
	return s, nil
}

func cleanTitle(s string) string {
	s = strings.TrimSpace(s)
	s = strings.Map(func(r rune) rune {
		if r < 0x20 || r == 0x7f {
			return -1
		}
		return r
	}, s)
	if utf8.RuneCountInString(s) <= maxLabelLength {
		return s
	}
	return string([]rune(s)[:maxLabelLength])
}

func notFound(err error) error {
	if errors.Is(err, sql.ErrNoRows) {
		return ErrNotFound
	}
	return scrubStore(err)
}

// scrubStore hides a database error whose text repeats a feed URL. A unique
// violation becomes ErrAlreadySubscribed before that text is read, which is
// what keeps a PostgreSQL detail line from leaving the process.
func scrubStore(err error, secrets ...string) error {
	if err == nil {
		return nil
	}
	if sqlutil.IsUniqueConstraintErr(err) {
		return ErrAlreadySubscribed
	}
	msg := err.Error()
	for _, secret := range secrets {
		if secret != "" && strings.Contains(msg, secret) {
			return ErrStoreFailed
		}
	}
	if strings.Contains(msg, "://") {
		return ErrStoreFailed
	}
	return err
}

// scrubFetch returns a sentinel. A transport error wraps the address it
// tried, and that wrapper must not be what a caller turns into a response.
func scrubFetch(err error) error {
	switch {
	case errors.Is(err, ErrForbiddenAddress):
		return ErrForbiddenAddress
	case errors.Is(err, ErrUnresolved):
		return ErrUnresolved
	case errors.Is(err, ErrInvalidURL):
		return ErrInvalidURL
	default:
		return ErrFetchFailed
	}
}
