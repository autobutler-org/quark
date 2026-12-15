// Package feeds owns RSS/Atom subscription fetching, parsing, storage, and HTTP routes.
package feeds

import (
	"context"
	"database/sql"
	"errors"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"net"
	"net/http"
	"net/url"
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
	// ErrNoChange reports an update that names neither a name, folder, nor notifyMode.
	ErrNoChange error = serverutil.NewHttpError(http.StatusBadRequest, "nothing to change")
	// ErrStoreFailed reports a failure while saving a subscription. It is
	// what a database error becomes when its text would repeat a feed URL.
	ErrStoreFailed = errors.New("could not save the feed")
	// ErrFeedTooLarge reports a feed response exceeding the maximum byte cap.
	ErrFeedTooLarge = errors.New("feed response exceeded size limit")
	// ErrParseFailed reports a feed response whose body could not be parsed
	// as RSS, Atom, RDF, or JSON Feed.
	ErrParseFailed = errors.New("could not parse feed")
)

// Feed is one account's subscription, as the API serves it to that account.
type Feed struct {
	ID                  int64      `json:"id"`
	URL                 string     `json:"url"`
	Title               string     `json:"title"`
	Name                string     `json:"name"`
	SiteLink            string     `json:"siteLink"`
	Icon                string     `json:"icon"`
	Folder              string     `json:"folder"`
	ETag                string     `json:"etag"`
	LastModified        string     `json:"lastModified"`
	LastFetchedAt       *time.Time `json:"lastFetchedAt"`
	NextFetchAt         *time.Time `json:"nextFetchAt"`
	LastError           string     `json:"lastError"`
	ConsecutiveFailures int64      `json:"consecutiveFailures"`
	Failing             bool       `json:"failing"`
	NotifyMode          string     `json:"notifyMode"`
	DedupeAnomaly       bool       `json:"dedupeAnomaly"`
	UnreadCount         int64      `json:"unreadCount"`
	CreatedAt           time.Time  `json:"createdAt"`
	UpdatedAt           time.Time  `json:"updatedAt"`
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
	Ctx      context.Context
	Queries  db.Querier
	UserID   int64
	URL      string
	Name     string
	Folder   string
	Discover bool
	// Lookup and Fetch are nil in production. Tests set them so a
	// subscription can be checked without the network.
	Lookup IPLookup
	Fetch  pageFetcher
}

// AddResult is the subscription, or the candidates when a site offers several
// and nothing was stored.
type AddResult struct {
	Feed       Feed
	Candidates []Candidate
}

// Add subscribes the account to a feed URL. When Discover is set, URL is a
// site page: it is fetched, and a single feed link is subscribed to. Several
// links return ErrSeveralFeeds and the candidates, and store nothing. No
// feed's entries are read.
func Add(params AddParams) (AddResult, error) {
	if params.UserID <= 0 {
		return AddResult{}, ErrNotFound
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

// ListParams names whose subscriptions to return.
type ListParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
}

// ListResult is an account's subscriptions, an empty slice when it has none.
type ListResult struct {
	Feeds []Feed
}

// List returns the account's subscriptions, folders first.
func List(params ListParams) (ListResult, error) {
	rows, err := params.Queries.ListFeeds(params.Ctx, params.UserID)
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
	feeds := make([]Feed, 0, len(rows))
	for _, row := range rows {
		feed := fromRow(row)
		feed.UnreadCount = unreadByFeed[row.ID]
		feeds = append(feeds, feed)
	}
	return ListResult{Feeds: feeds}, nil
}

// GetParams names one subscription of an account.
type GetParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
	ID      int64
}

// GetResult is that subscription.
type GetResult struct {
	Feed Feed
}

// Get returns one of the account's subscriptions, or ErrNotFound.
func Get(params GetParams) (GetResult, error) {
	row, err := params.Queries.GetFeed(params.Ctx, db.GetFeedParams{ID: params.ID, UserID: params.UserID})
	if err != nil {
		return GetResult{}, notFound(err)
	}
	feed := fromRow(row)
	unread, err := params.Queries.CountUnreadForFeed(params.Ctx, db.CountUnreadForFeedParams{
		UserID: params.UserID,
		FeedID: row.ID,
	})
	if err != nil {
		return GetResult{}, scrubStore(err)
	}
	feed.UnreadCount = unread
	return GetResult{Feed: feed}, nil
}

// UpdateParams renames a subscription, moves it to a folder, or updates its
// notification mode. A nil field is left as it is. A pointer to an empty
// string clears Name or Folder.
type UpdateParams struct {
	Ctx        context.Context
	Queries    db.Querier
	UserID     int64
	ID         int64
	Name       *string
	Folder     *string
	NotifyMode *string
}

// Update renames one of the account's subscriptions, files it in a folder, or
// updates its notification mode.
func Update(params UpdateParams) (Feed, error) {
	if params.Name == nil && params.Folder == nil && params.NotifyMode == nil {
		return Feed{}, ErrNoChange
	}
	row, err := params.Queries.GetFeed(params.Ctx, db.GetFeedParams{ID: params.ID, UserID: params.UserID})
	if err != nil {
		return Feed{}, notFound(err)
	}
	name, folder, notifyMode := row.Name, row.Folder, row.NotifyMode
	if notifyMode == "" {
		notifyMode = NotifyModeOff
	}
	if params.Name != nil {
		name, err = cleanLabel(*params.Name)
		if err != nil {
			return Feed{}, err
		}
	}
	if params.Folder != nil {
		folder, err = cleanLabel(*params.Folder)
		if err != nil {
			return Feed{}, err
		}
	}
	if params.NotifyMode != nil {
		notifyMode, err = cleanNotifyMode(*params.NotifyMode)
		if err != nil {
			return Feed{}, err
		}
	}
	updated, err := params.Queries.UpdateFeed(params.Ctx, db.UpdateFeedParams{
		Name: name, Folder: folder, NotifyMode: notifyMode, ID: params.ID, UserID: params.UserID,
	})
	if err != nil {
		return Feed{}, notFound(err)
	}
	feed := fromRow(updated)
	unread, err := params.Queries.CountUnreadForFeed(params.Ctx, db.CountUnreadForFeedParams{
		UserID: params.UserID,
		FeedID: updated.ID,
	})
	if err != nil {
		return Feed{}, scrubStore(err)
	}
	feed.UnreadCount = unread
	return feed, nil
}

// DeleteParams names the subscription to remove.
type DeleteParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
	ID      int64
}

// DeleteResult is empty.

// Delete unsubscribes the account, or returns ErrNotFound.
func Delete(params DeleteParams) error {
	n, err := params.Queries.DeleteFeed(params.Ctx, db.DeleteFeedParams{ID: params.ID, UserID: params.UserID})
	if err != nil {
		return scrubStore(err)
	}
	if n == 0 {
		return ErrNotFound
	}
	return nil
}

// PublishChangedParams names whose subscription changed.
type PublishChangedParams struct {
	EventBus *eventbus.Bus
	UserID   int64
	FeedID   int64
}

// PublishChanged tells the account's other sessions that a subscription
// changed. The event names the row and the account, never the feed URL.
// Call it once the change has committed. A nil bus publishes nothing.
func PublishChanged(params PublishChangedParams) {
	if params.EventBus == nil || params.UserID == 0 {
		return
	}
	params.EventBus.Publish(eventbus.Event{
		Kind: eventbus.EventFeedChanged,
		Data: eventbus.FeedChanged{FeedID: params.FeedID, UserID: params.UserID},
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

func fromRow(row db.Feed) Feed {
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

func insertFeed(params AddParams, feedURL, title, site, icon, name, folder string) (AddResult, error) {
	if params.Queries == nil {
		return AddResult{}, ErrStoreFailed
	}
	row, err := params.Queries.CreateFeed(params.Ctx, db.CreateFeedParams{
		UserID:   params.UserID,
		Url:      feedURL,
		Title:    title,
		Name:     name,
		SiteLink: site,
		Icon:     icon,
		Folder:   folder,
	})
	if err != nil {
		return AddResult{}, scrubStore(err, feedURL, params.URL)
	}
	return AddResult{Feed: fromRow(row)}, nil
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
