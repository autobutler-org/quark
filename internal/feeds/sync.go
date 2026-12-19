package feeds

import (
	"cmp"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"math/rand/v2"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

const (
	// DefaultPollInterval is the baseline interval between successful feed polls.
	DefaultPollInterval = time.Hour
	// DefaultMaxPollInterval caps Cache-Control: max-age so an extreme header
	// cannot freeze a subscription indefinitely.
	DefaultMaxPollInterval = 24 * time.Hour
	// DefaultPollJitter adds bounded randomness to scheduled poll times so
	// feeds do not fire on the same second.
	DefaultPollJitter = 5 * time.Minute
	// DefaultBackoffBase is the first retry delay after a failed feed sync.
	DefaultBackoffBase = 15 * time.Minute
	// DefaultBackoffMax caps exponential failure backoff and Retry-After floors.
	DefaultBackoffMax = 24 * time.Hour
	// DefaultFailureThreshold is the consecutive failure count at which a feed
	// is marked failing = true.
	DefaultFailureThreshold = 5
	// DefaultMaxEntriesPerFeed caps stored unstarred entries retained per feed.
	DefaultMaxEntriesPerFeed = 500
	// DefaultMaxEntryAge is the retention window for unstarred entries.
	DefaultMaxEntryAge = 90 * 24 * time.Hour
	// DefaultSyncConcurrency bounds simultaneous outbound feed requests.
	DefaultSyncConcurrency = 4
	// DefaultDedupeAnomalyMinEntries is the minimum new entries in a non-first
	// sync that triggers dedupe-anomaly suppression when matched with
	// DefaultDedupeAnomalyRatioPercent.
	DefaultDedupeAnomalyMinEntries = 25
	// DefaultDedupeAnomalyRatioPercent is the percentage of parsed entries
	// appearing new in a non-first sync that triggers dedupe-anomaly suppression
	// alongside DefaultDedupeAnomalyMinEntries.
	DefaultDedupeAnomalyRatioPercent = 80
	// DefaultDedupeAnomalyCap is the absolute new-entry count in a non-first
	// sync above which dedupe-anomaly suppression triggers unconditionally.
	DefaultDedupeAnomalyCap = 50
)

// SyncConfig configures a SyncEngine. Zero-valued fields use defaults; set
// PollJitter, MaxEntriesPerFeed, or MaxEntryAge to a negative value to disable
// jitter or that retention rule explicitly.
type SyncConfig struct {
	Database                *db.DatabaseSqlc
	Queries                 db.Querier
	EventBus                *eventbus.Bus
	PollInterval            time.Duration
	MaxPollInterval         time.Duration
	PollJitter              time.Duration
	BackoffBase             time.Duration
	BackoffMax              time.Duration
	FailureThreshold        int
	MaxEntriesPerFeed       int
	MaxEntryAge             time.Duration
	Concurrency             int
	MaxFeedBytes            int64
	FetchTimeout            time.Duration
	DedupeAnomalyMinEntries int
	DedupeAnomalyCap        int
	Lookup                  IPLookup
	Fetcher                 feedFetcher
	Now                     func() time.Time
	RandFloat64             func() float64
}

// DefaultSyncConfig returns the production sync settings bound to database and bus.
func DefaultSyncConfig(database *db.DatabaseSqlc, bus *eventbus.Bus) SyncConfig {
	return SyncConfig{
		Database:                database,
		EventBus:                bus,
		PollInterval:            DefaultPollInterval,
		MaxPollInterval:         DefaultMaxPollInterval,
		PollJitter:              DefaultPollJitter,
		BackoffBase:             DefaultBackoffBase,
		BackoffMax:              DefaultBackoffMax,
		FailureThreshold:        DefaultFailureThreshold,
		MaxEntriesPerFeed:       DefaultMaxEntriesPerFeed,
		MaxEntryAge:             DefaultMaxEntryAge,
		Concurrency:             DefaultSyncConcurrency,
		MaxFeedBytes:            DefaultFeedBytesLimit,
		FetchTimeout:            defaultFeedFetchTimeout,
		DedupeAnomalyMinEntries: DefaultDedupeAnomalyMinEntries,
		DedupeAnomalyCap:        DefaultDedupeAnomalyCap,
	}
}

// FeedSyncSummary summarizes the outcome of syncing a single subscription.
// It carries IDs and counts only — never feed URLs, tokens, or titles.
type FeedSyncSummary struct {
	FeedID int64 `json:"feedId"`
	UserID int64 `json:"-"`
	// Published and Audience say whether the feed is published to groups
	// and, when it is, everyone it reaches (#5175).
	Published     bool    `json:"-"`
	Audience      []int64 `json:"-"`
	NewEntries    int     `json:"newEntries"`
	FirstSync     bool    `json:"firstSync"`
	NotModified   bool    `json:"notModified"`
	Failed        bool    `json:"failed"`
	Failing       bool    `json:"failing"`
	DedupeAnomaly bool    `json:"dedupeAnomaly"`
}

type syncOutcome struct {
	summary     FeedSyncSummary
	notifyMode  string
	displayName string
}

// SyncSummary summarizes a sync run across zero or more subscriptions.
type SyncSummary struct {
	StartedAt   time.Time         `json:"startedAt"`
	FinishedAt  time.Time         `json:"finishedAt"`
	FeedsPolled int               `json:"feedsPolled"`
	NotModified int               `json:"notModified"`
	NewEntries  int               `json:"newEntries"`
	Failures    int               `json:"failures"`
	Feeds       []FeedSyncSummary `json:"feeds"`
}

// SyncEngine polls subscriptions politely with conditional GET, parses entries,
// deduplicates by GUID and content hash, sanitizes HTML with proxy image
// rewriting, enforces retention, and publishes per-run EventFeedSynced events.
type SyncEngine struct {
	database                *db.DatabaseSqlc
	queries                 db.Querier
	bus                     *eventbus.Bus
	pollInterval            time.Duration
	maxPollInterval         time.Duration
	pollJitter              time.Duration
	backoffBase             time.Duration
	backoffMax              time.Duration
	failureThreshold        int
	maxEntriesPerFeed       int
	maxEntryAge             time.Duration
	concurrency             int
	dedupeAnomalyMinEntries int
	dedupeAnomalyCap        int
	lookup                  IPLookup
	fetcher                 feedFetcher
	now                     func() time.Time
	randFloat64             func() float64
}

// NewSyncEngine constructs a SyncEngine from cfg with safe defaults.
func NewSyncEngine(cfg SyncConfig) *SyncEngine {
	queries := cfg.Queries
	if queries == nil && cfg.Database != nil {
		queries = cfg.Database.Queries
	}
	pollInterval := cfg.PollInterval
	if pollInterval <= 0 {
		pollInterval = DefaultPollInterval
	}
	maxPollInterval := cfg.MaxPollInterval
	if maxPollInterval <= 0 {
		maxPollInterval = DefaultMaxPollInterval
	}
	if maxPollInterval < pollInterval {
		maxPollInterval = pollInterval
	}
	pollJitter := cfg.PollJitter
	switch {
	case pollJitter < 0:
		pollJitter = 0
	case pollJitter == 0:
		pollJitter = DefaultPollJitter
	}
	backoffBase := cfg.BackoffBase
	if backoffBase <= 0 {
		backoffBase = DefaultBackoffBase
	}
	backoffMax := cfg.BackoffMax
	if backoffMax <= 0 {
		backoffMax = DefaultBackoffMax
	}
	if backoffMax < backoffBase {
		backoffMax = backoffBase
	}
	failureThreshold := cfg.FailureThreshold
	if failureThreshold <= 0 {
		failureThreshold = DefaultFailureThreshold
	}
	maxEntries := cfg.MaxEntriesPerFeed
	switch {
	case maxEntries < 0:
		maxEntries = 0
	case maxEntries == 0:
		maxEntries = DefaultMaxEntriesPerFeed
	}
	maxAge := cfg.MaxEntryAge
	switch {
	case maxAge < 0:
		maxAge = 0
	case maxAge == 0:
		maxAge = DefaultMaxEntryAge
	}
	concurrency := cfg.Concurrency
	if concurrency <= 0 {
		concurrency = DefaultSyncConcurrency
	}
	dedupeMin := cfg.DedupeAnomalyMinEntries
	if dedupeMin <= 0 {
		dedupeMin = DefaultDedupeAnomalyMinEntries
	}
	dedupeCap := cfg.DedupeAnomalyCap
	if dedupeCap <= 0 {
		dedupeCap = DefaultDedupeAnomalyCap
	}
	nowFn := cfg.Now
	if nowFn == nil {
		nowFn = time.Now
	}
	randFn := cfg.RandFloat64
	if randFn == nil {
		randFn = rand.Float64
	}
	fetcher := cfg.Fetcher
	if fetcher == nil {
		fetcher = safeFetcher{
			lookup:       cfg.Lookup,
			maxFeedBytes: cfg.MaxFeedBytes,
			timeout:      cfg.FetchTimeout,
			now:          nowFn,
		}
	}
	return &SyncEngine{
		database:                cfg.Database,
		queries:                 queries,
		bus:                     cfg.EventBus,
		pollInterval:            pollInterval,
		maxPollInterval:         maxPollInterval,
		pollJitter:              pollJitter,
		backoffBase:             backoffBase,
		backoffMax:              backoffMax,
		failureThreshold:        failureThreshold,
		maxEntriesPerFeed:       maxEntries,
		maxEntryAge:             maxAge,
		concurrency:             concurrency,
		dedupeAnomalyMinEntries: dedupeMin,
		dedupeAnomalyCap:        dedupeCap,
		lookup:                  cfg.Lookup,
		fetcher:                 fetcher,
		now:                     nowFn,
		randFloat64:             randFn,
	}
}

// SyncDue polls every subscription whose next_fetch_at is unset or due at now.
// A published feed is one row, so it is fetched once for every account.
func (e *SyncEngine) SyncDue(ctx context.Context) (SyncSummary, error) {
	if e == nil || e.queries == nil {
		return SyncSummary{Feeds: []FeedSyncSummary{}}, ErrStoreFailed
	}
	if err := ctx.Err(); err != nil {
		return SyncSummary{Feeds: []FeedSyncSummary{}}, err
	}
	rows, err := e.queries.ListDueFeeds(ctx, e.now().UTC())
	if err != nil {
		return SyncSummary{Feeds: []FeedSyncSummary{}}, scrubStore(err)
	}
	return e.syncFeeds(ctx, rows)
}

// SyncFeed polls a single account-owned subscription immediately, or a
// published feed the account sees when isAdmin (ErrAdminOnly otherwise).
func (e *SyncEngine) SyncFeed(ctx context.Context, userID, feedID int64, isAdmin bool) (FeedSyncSummary, error) {
	if userID <= 0 || feedID <= 0 {
		return FeedSyncSummary{}, ErrNotFound
	}
	if e == nil || e.queries == nil {
		return FeedSyncSummary{}, ErrStoreFailed
	}
	found, err := e.queries.GetFeed(ctx, db.GetFeedParams{ID: feedID, UserID: userID})
	if err != nil {
		return FeedSyncSummary{}, notFound(err)
	}
	if found.Published && !isAdmin {
		return FeedSyncSummary{}, ErrAdminOnly
	}
	summary, syncErr := e.syncFeeds(ctx, []db.Feed{found.Feed})
	if len(summary.Feeds) == 0 {
		if syncErr != nil {
			return FeedSyncSummary{}, syncErr
		}
		return FeedSyncSummary{}, ErrFetchFailed
	}
	return summary.Feeds[0], syncErr
}

// SyncUserFeeds polls all personal subscriptions belonging to userID
// immediately, and every published feed when isAdmin.
func (e *SyncEngine) SyncUserFeeds(ctx context.Context, userID int64, isAdmin bool) (SyncSummary, error) {
	if userID <= 0 {
		return SyncSummary{Feeds: []FeedSyncSummary{}}, ErrNotFound
	}
	if e == nil || e.queries == nil {
		return SyncSummary{Feeds: []FeedSyncSummary{}}, ErrStoreFailed
	}
	rows, err := e.queries.ListFeeds(ctx, userID)
	if err != nil {
		return SyncSummary{Feeds: []FeedSyncSummary{}}, scrubStore(err)
	}
	if isAdmin {
		published, err := e.queries.ListPublishedFeeds(ctx)
		if err != nil {
			return SyncSummary{Feeds: []FeedSyncSummary{}}, scrubStore(err)
		}
		rows = append(rows, published...)
	}
	return e.syncFeeds(ctx, rows)
}

func (e *SyncEngine) syncFeeds(ctx context.Context, rows []db.Feed) (SyncSummary, error) {
	started := e.now().UTC()
	summary := SyncSummary{
		StartedAt: started,
		Feeds:     []FeedSyncSummary{},
	}
	if len(rows) == 0 {
		summary.FinishedAt = e.now().UTC()
		return summary, ctx.Err()
	}

	workers := e.concurrency
	if len(rows) < workers {
		workers = len(rows)
	}

	jobs := make(chan db.Feed)
	results := make(chan syncOutcome, len(rows))

	var wg sync.WaitGroup
	for range workers {
		wg.Go(func() {
			for {
				var row db.Feed
				var ok bool
				select {
				case <-ctx.Done():
					return
				case row, ok = <-jobs:
					if !ok {
						return
					}
				}
				if ctx.Err() != nil {
					return
				}
				if out, done := e.syncOne(ctx, row); done {
					results <- out
				}
			}
		})
	}

dispatch:
	for _, row := range rows {
		select {
		case <-ctx.Done():
			break dispatch
		case jobs <- row:
		}
	}
	close(jobs)
	wg.Wait()
	close(results)

	var outcomes []syncOutcome
	for out := range results {
		outcomes = append(outcomes, out)
		res := out.summary
		summary.Feeds = append(summary.Feeds, res)
		if res.NotModified {
			summary.NotModified++
		}
		summary.NewEntries += res.NewEntries
		if res.Failed {
			summary.Failures++
		}
	}
	slices.SortFunc(summary.Feeds, func(a, b FeedSyncSummary) int {
		return cmp.Compare(a.FeedID, b.FeedID)
	})
	slices.SortFunc(outcomes, func(a, b syncOutcome) int {
		return cmp.Compare(a.summary.FeedID, b.summary.FeedID)
	})
	summary.FeedsPolled = len(summary.Feeds)
	summary.FinishedAt = e.now().UTC()

	if summary.FeedsPolled > 0 {
		// Persist notification batches before publishing EventFeedSynced so SSE
		// clients refetching GET /notifications immediately observe them.
		e.recordNotificationBatches(ctx, outcomes, summary.FinishedAt)
		e.publishSynced(summary)
	}
	return summary, ctx.Err()
}

func (e *SyncEngine) syncOne(ctx context.Context, row db.Feed) (syncOutcome, bool) {
	firstSync := !row.LastFetchedAt.Valid
	notifyMode := row.NotifyMode
	if notifyMode == "" {
		notifyMode = NotifyModeOff
	}
	res := FeedSyncSummary{
		FeedID:    row.ID,
		UserID:    row.UserID,
		FirstSync: firstSync,
	}
	// A feed whose audience cannot be read is treated as personal: its
	// events reach its row's account alone, never a wider one.
	if reach, published, err := audience(ctx, e.queries, row.ID); err == nil && published {
		res.Published, res.Audience = true, reach
	}
	outcome := syncOutcome{
		summary:     res,
		notifyMode:  notifyMode,
		displayName: feedDisplayName(row.Name, row.Title, ""),
	}

	feedURL, err := checkAddress(ctx, row.Url, e.lookup)
	if err != nil {
		if ctx.Err() != nil {
			return syncOutcome{}, false
		}
		failing := e.recordFailure(ctx, row, res.Audience, err, feedFetchResponse{})
		outcome.summary.Failed = true
		outcome.summary.Failing = failing
		return outcome, true
	}

	resp, err := e.fetcher.FetchFeed(ctx, feedFetchRequest{
		URL:          feedURL,
		ETag:         row.Etag,
		LastModified: row.LastModified,
	})
	if err != nil {
		if ctx.Err() != nil {
			return syncOutcome{}, false
		}
		failing := e.recordFailure(ctx, row, res.Audience, err, resp)
		outcome.summary.Failed = true
		outcome.summary.Failing = failing
		return outcome, true
	}

	now := e.now().UTC()
	nextFetch := now.Add(e.nextPollDelay(resp.CacheMaxAge))

	if resp.NotModified {
		etag := resp.ETag
		if etag == "" {
			etag = row.Etag
		}
		lastMod := resp.LastModified
		if lastMod == "" {
			lastMod = row.LastModified
		}
		if _, err := e.queries.RecordFeedSyncSuccess(ctx, db.RecordFeedSyncSuccessParams{
			Etag:          etag,
			LastModified:  lastMod,
			LastFetchedAt: now,
			NextFetchAt:   nextFetch,
			DedupeAnomaly: false,
			ID:            row.ID,
		}); err != nil {
			if ctx.Err() != nil {
				return syncOutcome{}, false
			}
			outcome.summary.Failed = true
			outcome.summary.Failing = row.Failing
			return outcome, true
		}
		if row.Failing || row.LastError != "" || row.ConsecutiveFailures > 0 || row.DedupeAnomaly {
			PublishChanged(PublishChangedParams{EventBus: e.bus, UserID: row.UserID, FeedID: row.ID, Audience: res.Audience})
		}
		outcome.summary.NotModified = true
		return outcome, true
	}

	parsed, err := parseFeedDocument(resp.Body, resp.ContentType)
	if err != nil {
		failing := e.recordFailure(ctx, row, res.Audience, err, resp)
		outcome.summary.Failed = true
		outcome.summary.Failing = failing
		return outcome, true
	}

	baseURL := resp.FinalURL
	if baseURL == nil {
		baseURL = feedURL
	}
	metaTitle := cleanTitle(parsed.Title)
	metaSite := cleanFeedMetadataURL(ctx, baseURL, parsed.SiteLink, e.lookup)
	metaIcon := cleanFeedMetadataURL(ctx, baseURL, parsed.Icon, e.lookup)
	contentBase := stripURLCredentialsAndQuery(baseURL)
	outcome.displayName = feedDisplayName(row.Name, row.Title, metaTitle)

	prepared := e.prepareEntries(parsed.Entries, contentBase, now)

	var newEntries int
	var dedupeAnomaly bool
	err = e.withTx(ctx, func(q db.Querier) error {
		var existingCount int64
		if !firstSync {
			var countErr error
			existingCount, countErr = q.CountFeedEntries(ctx, row.ID)
			if countErr != nil {
				return countErr
			}
		}

		for _, entry := range prepared {
			_, findErr := q.FindFeedEntryByGuidOrHash(ctx, db.FindFeedEntryByGuidOrHashParams{
				FeedID:      row.ID,
				Guid:        entry.guid,
				ContentHash: entry.contentHash,
			})
			if findErr == nil {
				continue
			}
			if !errors.Is(findErr, sql.ErrNoRows) {
				return findErr
			}

			entryID, insErr := q.InsertFeedEntryIfAbsent(ctx, db.InsertFeedEntryIfAbsentParams{
				FeedID:      row.ID,
				Guid:        entry.guid,
				Url:         entry.url,
				Title:       entry.title,
				Author:      entry.author,
				PublishedAt: entry.publishedAt,
				FetchedAt:   now,
				Content:     entry.content,
				ContentHash: entry.contentHash,
			})
			if errors.Is(insErr, sql.ErrNoRows) {
				continue
			}
			if insErr != nil {
				return insErr
			}
			newEntries++
			for _, img := range entry.images {
				if imgErr := q.InsertFeedEntryImage(ctx, db.InsertFeedEntryImageParams{
					EntryID:     entryID,
					ImageKey:    img.Key,
					OriginalUrl: img.OriginalURL,
				}); imgErr != nil {
					return imgErr
				}
			}
		}
		if e.maxEntryAge > 0 {
			if _, ageErr := q.PruneFeedEntriesByAge(ctx, db.PruneFeedEntriesByAgeParams{
				FeedID: row.ID,
				Cutoff: now.Add(-e.maxEntryAge),
			}); ageErr != nil {
				return ageErr
			}
		}
		if e.maxEntriesPerFeed > 0 {
			if _, capErr := q.PruneFeedEntriesByCap(ctx, db.PruneFeedEntriesByCapParams{
				FeedID:     row.ID,
				MaxEntries: int64(e.maxEntriesPerFeed),
			}); capErr != nil {
				return capErr
			}
		}
		if !firstSync && existingCount > 0 && newEntries > 0 {
			if newEntries >= e.dedupeAnomalyCap ||
				(len(prepared) > 0 &&
					newEntries >= e.dedupeAnomalyMinEntries &&
					newEntries*100/len(prepared) >= DefaultDedupeAnomalyRatioPercent) {
				dedupeAnomaly = true
			}
		}
		_, updErr := q.RecordFeedSyncSuccess(ctx, db.RecordFeedSyncSuccessParams{
			Title:         metaTitle,
			SiteLink:      metaSite,
			Icon:          metaIcon,
			Etag:          resp.ETag,
			LastModified:  resp.LastModified,
			LastFetchedAt: now,
			NextFetchAt:   nextFetch,
			DedupeAnomaly: dedupeAnomaly,
			ID:            row.ID,
		})
		return updErr
	})
	if err != nil {
		if ctx.Err() != nil {
			return syncOutcome{}, false
		}
		outcome.summary.Failed = true
		outcome.summary.Failing = row.Failing
		return outcome, true
	}

	metadataUpdated := (row.Title == "" && metaTitle != "") ||
		(row.SiteLink == "" && metaSite != "") ||
		(row.Icon == "" && metaIcon != "")
	recovered := row.Failing || row.LastError != "" || row.ConsecutiveFailures > 0
	if newEntries > 0 || metadataUpdated || recovered || dedupeAnomaly != row.DedupeAnomaly {
		PublishChanged(PublishChangedParams{EventBus: e.bus, UserID: row.UserID, FeedID: row.ID, Audience: res.Audience})
	}

	outcome.summary.NewEntries = newEntries
	outcome.summary.DedupeAnomaly = dedupeAnomaly
	return outcome, true
}

type preparedEntry struct {
	guid        string
	url         string
	title       string
	author      string
	publishedAt sql.NullTime
	content     string
	contentHash string
	images      []entryImage
}

func (e *SyncEngine) prepareEntries(entries []parsedEntry, contentBase *url.URL, now time.Time) []preparedEntry {
	var ageCutoff time.Time
	if e.maxEntryAge > 0 {
		ageCutoff = now.Add(-e.maxEntryAge)
	}
	seenGUIDs := make(map[string]bool, len(entries))
	seenHashes := make(map[string]bool, len(entries))
	out := make([]preparedEntry, 0, len(entries))

	for _, item := range entries {
		if e.maxEntryAge > 0 && item.PublishedAt != nil && item.PublishedAt.Before(ageCutoff) {
			continue
		}
		entryURL := resolveEntryLink(contentBase, item.URL, false)
		entryBase := contentBase
		if entryURL != "" {
			if parsed, err := url.Parse(entryURL); err == nil {
				entryBase = parsed
			}
		}
		sanitizedContent, images := sanitizeEntryHTML(item.Content, item.IsHTML, entryBase)
		title := cleanEntryTitle(item.Title)
		author := cleanTitle(item.Author)
		contentHash := computeEntryContentHash(entryURL, title, sanitizedContent)

		guid := strings.TrimSpace(cleanControlChars(item.GUID))
		switch {
		case guid == "":
			guid = "hash:" + contentHash
		case len(guid) > 2048:
			guid = "hash:" + sha256Hex(guid)
		}

		if seenGUIDs[guid] || seenHashes[contentHash] {
			continue
		}
		seenGUIDs[guid] = true
		seenHashes[contentHash] = true

		var pub sql.NullTime
		if item.PublishedAt != nil {
			pub = sql.NullTime{Time: item.PublishedAt.UTC(), Valid: true}
		}
		out = append(out, preparedEntry{
			guid:        guid,
			url:         entryURL,
			title:       title,
			author:      author,
			publishedAt: pub,
			content:     sanitizedContent,
			contentHash: contentHash,
			images:      images,
		})
	}
	return out
}

func (e *SyncEngine) recordFailure(ctx context.Context, row db.Feed, reach []int64, err error, resp feedFetchResponse) bool {
	failures := row.ConsecutiveFailures + 1
	failing := failures >= int64(e.failureThreshold)
	var retryAfter time.Duration
	if resp.StatusCode == http.StatusTooManyRequests || resp.StatusCode == http.StatusServiceUnavailable {
		retryAfter = resp.RetryAfter
	}
	nextFetch := e.now().UTC().Add(e.nextFailureDelay(failures, retryAfter))
	safeMsg := formatSafeFeedError(err, row.Url)

	updated, dbErr := e.queries.RecordFeedSyncFailure(ctx, db.RecordFeedSyncFailureParams{
		LastError:           safeMsg,
		ConsecutiveFailures: failures,
		Failing:             failing,
		NextFetchAt:         nextFetch,
		ID:                  row.ID,
	})
	if dbErr != nil {
		return failing
	}
	if updated.Failing != row.Failing || updated.LastError != row.LastError {
		PublishChanged(PublishChangedParams{EventBus: e.bus, UserID: row.UserID, FeedID: row.ID, Audience: reach})
	}
	return updated.Failing
}

func (e *SyncEngine) nextPollDelay(cacheMaxAge time.Duration) time.Duration {
	interval := e.pollInterval
	if cacheMaxAge > interval {
		interval = cacheMaxAge
	}
	if interval > e.maxPollInterval {
		interval = e.maxPollInterval
	}
	return interval + e.jitterDuration()
}

func (e *SyncEngine) nextFailureDelay(consecutiveFailures int64, retryAfter time.Duration) time.Duration {
	shift := consecutiveFailures - 1
	if shift < 0 {
		shift = 0
	}
	if shift > 30 {
		shift = 30
	}
	delay := e.backoffBase
	for range shift {
		if delay >= e.backoffMax/2 {
			delay = e.backoffMax
			break
		}
		delay *= 2
	}
	if retryAfter > 0 {
		ra := retryAfter
		if ra > e.backoffMax {
			ra = e.backoffMax
		}
		if ra > delay {
			delay = ra
		}
	}
	return delay + e.jitterDuration()
}

func (e *SyncEngine) jitterDuration() time.Duration {
	if e.pollJitter <= 0 {
		return 0
	}
	r := e.randFloat64()
	if r < 0 {
		r = 0
	}
	if r > 1 {
		r = 1
	}
	return time.Duration(r * float64(e.pollJitter))
}

func (e *SyncEngine) withTx(ctx context.Context, fn func(db.Querier) error) error {
	if e.database != nil && e.database.Db != nil {
		return db.InTx(ctx, e.database.Db, fn)
	}
	return fn(e.queries)
}

func (e *SyncEngine) publishSynced(summary SyncSummary) {
	if e.bus == nil {
		return
	}
	results := make([]eventbus.FeedSyncResult, len(summary.Feeds))
	for i, f := range summary.Feeds {
		results[i] = eventbus.FeedSyncResult{
			FeedID:        f.FeedID,
			UserID:        f.UserID,
			NewEntries:    f.NewEntries,
			FirstSync:     f.FirstSync,
			NotModified:   f.NotModified,
			Failed:        f.Failed,
			Failing:       f.Failing,
			DedupeAnomaly: f.DedupeAnomaly,
			Audience:      f.Audience,
		}
	}
	e.bus.Publish(eventbus.Event{
		Kind: eventbus.EventFeedSynced,
		Data: eventbus.FeedSynced{
			StartedAt:   summary.StartedAt,
			FinishedAt:  summary.FinishedAt,
			FeedsPolled: summary.FeedsPolled,
			NotModified: summary.NotModified,
			NewEntries:  summary.NewEntries,
			Failures:    summary.Failures,
			Feeds:       results,
		},
	})
}

func computeEntryContentHash(entryURL, title, sanitizedContent string) string {
	payload := strings.TrimSpace(entryURL) + "\n" + strings.TrimSpace(title) + "\n" + strings.TrimSpace(sanitizedContent)
	return sha256Hex(payload)
}

func sha256Hex(s string) string {
	sum := sha256.Sum256([]byte(s))
	return hex.EncodeToString(sum[:])
}

func cleanControlChars(s string) string {
	return strings.Map(func(r rune) rune {
		if r < 0x20 || r == 0x7f {
			return -1
		}
		return r
	}, strings.TrimSpace(s))
}

func cleanEntryTitle(s string) string {
	clean := cleanControlChars(s)
	runes := []rune(clean)
	if len(runes) <= 2000 {
		return clean
	}
	return string(runes[:2000])
}

func cleanFeedMetadataURL(ctx context.Context, base *url.URL, raw string, lookup IPLookup) string {
	resolved := resolveEntryLink(base, raw, false)
	if resolved == "" {
		return ""
	}
	checked, err := checkAddress(ctx, resolved, lookup)
	if err != nil {
		return ""
	}
	return checked.String()
}

func stripURLCredentialsAndQuery(u *url.URL) *url.URL {
	if u == nil {
		return nil
	}
	cp := *u
	cp.User = nil
	cp.RawQuery = ""
	cp.Fragment = ""
	cp.RawFragment = ""
	return &cp
}

func formatSafeFeedError(err error, feedURL string) string {
	var msg string
	var statusErr httpStatusError
	switch {
	case errors.Is(err, ErrForbiddenAddress):
		msg = "feed address is not allowed"
	case errors.Is(err, ErrUnresolved):
		msg = "feed address could not be resolved"
	case errors.Is(err, ErrInvalidURL):
		msg = "feed address is not valid"
	case errors.Is(err, ErrFeedTooLarge):
		msg = "feed response exceeded size limit"
	case errors.Is(err, ErrParseFailed):
		msg = "could not parse feed"
	case errors.As(err, &statusErr):
		msg = fmt.Sprintf("server returned HTTP %d", statusErr.code)
	default:
		msg = "could not fetch feed"
	}
	if feedURL != "" && strings.Contains(msg, feedURL) {
		return "could not fetch feed"
	}
	if strings.Contains(msg, "://") {
		return "could not fetch feed"
	}
	return msg
}
