package feeds

import (
	"context"
	"database/sql"
	"errors"
	"net/http"
	"slices"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

const (
	defaultEntryLimit = 50
	maxEntryLimit     = 200
	maxReconcileItems = 1000
)

var (
	// ErrEntryNotFound reports an entry id the account does not own or that does
	// not exist, another account's included.
	ErrEntryNotFound error = serverutil.NewHttpError(http.StatusNotFound, "feed entry not found")
	// ErrInvalidQuery reports an invalid query parameter value.
	ErrInvalidQuery error = serverutil.NewHttpError(http.StatusBadRequest, "invalid query parameter")
	// ErrBatchTooLarge reports a reconciliation batch exceeding maxReconcileItems.
	ErrBatchTooLarge error = serverutil.NewHttpError(http.StatusBadRequest, "too many items in reconciliation batch")
)

// FeedEntryImage names a rewritten proxy image key for a feed entry. Original
// third-party URLs stay on the server so clients never fetch them directly.
type FeedEntryImage struct {
	ImageKey string `json:"imageKey"`
}

// FeedEntry is one stored article entry paired with the caller's read and
// starred state.
type FeedEntry struct {
	ID          int64            `json:"id"`
	FeedID      int64            `json:"feedId"`
	GUID        string           `json:"guid"`
	URL         string           `json:"url"`
	Title       string           `json:"title"`
	Author      string           `json:"author"`
	PublishedAt *time.Time       `json:"publishedAt"`
	FetchedAt   time.Time        `json:"fetchedAt"`
	Content     string           `json:"content"`
	Read        bool             `json:"read"`
	ReadAt      *time.Time       `json:"readAt"`
	Starred     bool             `json:"starred"`
	Images      []FeedEntryImage `json:"images,omitempty"`
}

// EntryListParams configures ListEntries.
type EntryListParams struct {
	Ctx         context.Context
	Queries     db.Querier
	UserID      int64
	FeedID      *int64
	Folder      *string
	UnreadOnly  bool
	StarredOnly bool
	Limit       int64
	Offset      int64
}

// EntryListResult is a paginated slice of entries and the matching total count.
type EntryListResult struct {
	Entries []FeedEntry `json:"entries"`
	Total   int64       `json:"total"`
	Limit   int64       `json:"limit"`
	Offset  int64       `json:"offset"`
}

// GetEntryParams identifies one entry owned by UserID.
type GetEntryParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
	ID      int64
}

// EntryState is an account's per-entry read and starred state.
type EntryState struct {
	EntryID   int64      `json:"entryId"`
	FeedID    int64      `json:"feedId"`
	Read      bool       `json:"read"`
	ReadAt    *time.Time `json:"readAt"`
	Starred   bool       `json:"starred"`
	UpdatedAt time.Time  `json:"updatedAt"`
}

// UpdateEntryStateParams configures an explicit online read/starred update.
type UpdateEntryStateParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	Queries  db.Querier
	UserID   int64
	EntryID  int64
	Read     *bool
	Starred  *bool
	Now      func() time.Time
}

// UpdateEntryStateOutcome carries the updated state and feed unread count.
type UpdateEntryStateOutcome struct {
	State       EntryState
	UnreadCount int64
}

// ReconcileItem is one offline read/starred operation for reconciliation.
type ReconcileItem struct {
	EntryID int64 `json:"entryId"`
	Read    *bool `json:"read,omitempty"`
	Starred *bool `json:"starred,omitempty"`
}

// ReconcileEntryStatesParams configures offline batch state reconciliation.
type ReconcileEntryStatesParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	Queries  db.Querier
	UserID   int64
	Items    []ReconcileItem
	Now      func() time.Time
}

// ReconcileResult is the response of POST /feeds/entries/state/reconcile.
type ReconcileResult struct {
	States  []EntryState `json:"states"`
	Changed int          `json:"changed"`
}

// ReconcileOutcome carries the API result plus event payload details for
// entries whose state actually changed on the server.
type ReconcileOutcome struct {
	Result       ReconcileResult
	Changes      []eventbus.FeedEntryStateChange
	UnreadCounts map[int64]int64
}

// MarkAllReadParams configures a single-statement mark-all-read operation.
type MarkAllReadParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	Queries  db.Querier
	UserID   int64
	FeedID   *int64
	Folder   *string
	Before   *time.Time
	Now      func() time.Time
}

// MarkAllReadResult is the response of POST /feeds/mark-read.
type MarkAllReadResult struct {
	MarkedCount int64 `json:"markedCount"`
}

// MarkAllReadOutcome carries the marked count plus event payload metadata.
type MarkAllReadOutcome struct {
	Result                 MarkAllReadResult
	Folder                 *string
	UnreadCounts           map[int64]int64
	DismissedNotifications int64
}

// ListEntries returns an account's stored entries matching the requested filters,
// ordered newest-first.
func ListEntries(params EntryListParams) (EntryListResult, error) {
	if params.UserID <= 0 {
		return EntryListResult{}, ErrNotFound
	}
	if params.Queries == nil {
		return EntryListResult{}, ErrStoreFailed
	}
	if params.Offset < 0 {
		return EntryListResult{}, ErrInvalidQuery
	}
	limit := params.Limit
	if limit <= 0 {
		limit = defaultEntryLimit
	}
	if limit > maxEntryLimit {
		limit = maxEntryLimit
	}

	var feedFilter sql.NullInt64
	if params.FeedID != nil {
		if *params.FeedID <= 0 {
			return EntryListResult{}, ErrInvalidQuery
		}
		feedFilter = sql.NullInt64{Int64: *params.FeedID, Valid: true}
	}

	var folderFilter sql.NullString
	if params.Folder != nil {
		cleaned, err := cleanLabel(*params.Folder)
		if err != nil {
			return EntryListResult{}, err
		}
		folderFilter = sql.NullString{String: cleaned, Valid: true}
	}

	rows, err := params.Queries.ListFeedEntriesForUser(params.Ctx, db.ListFeedEntriesForUserParams{
		UserID:      params.UserID,
		FeedID:      feedFilter,
		Folder:      folderFilter,
		UnreadOnly:  params.UnreadOnly,
		StarredOnly: params.StarredOnly,
		Offset:      params.Offset,
		Limit:       limit,
	})
	if err != nil {
		return EntryListResult{}, scrubStore(err)
	}

	total, err := params.Queries.CountFeedEntriesForUser(params.Ctx, db.CountFeedEntriesForUserParams{
		UserID:      params.UserID,
		FeedID:      feedFilter,
		Folder:      folderFilter,
		UnreadOnly:  params.UnreadOnly,
		StarredOnly: params.StarredOnly,
	})
	if err != nil {
		return EntryListResult{}, scrubStore(err)
	}

	entries := make([]FeedEntry, 0, len(rows))
	for _, row := range rows {
		entries = append(entries, entryFromListRow(row))
	}
	return EntryListResult{
		Entries: entries,
		Total:   total,
		Limit:   limit,
		Offset:  params.Offset,
	}, nil
}

// GetEntry returns one entry owned by UserID with its rewritten proxy image keys.
func GetEntry(params GetEntryParams) (FeedEntry, error) {
	if params.UserID <= 0 || params.ID <= 0 {
		return FeedEntry{}, ErrEntryNotFound
	}
	if params.Queries == nil {
		return FeedEntry{}, ErrStoreFailed
	}
	row, err := params.Queries.GetFeedEntryForUser(params.Ctx, db.GetFeedEntryForUserParams{
		UserID: params.UserID,
		ID:     params.ID,
	})
	if err != nil {
		return FeedEntry{}, notEntryFound(err)
	}
	imgs, err := params.Queries.ListFeedEntryImages(params.Ctx, row.ID)
	if err != nil {
		return FeedEntry{}, scrubStore(err)
	}
	entry := entryFromGetRow(row)
	if len(imgs) > 0 {
		entry.Images = make([]FeedEntryImage, 0, len(imgs))
		for _, img := range imgs {
			entry.Images = append(entry.Images, FeedEntryImage{ImageKey: img.ImageKey})
		}
	}
	return entry, nil
}

// UpdateEntryState performs an explicit online read/starred toggle for one owned
// entry. Missing or unowned entries return ErrEntryNotFound.
func UpdateEntryState(params UpdateEntryStateParams) (UpdateEntryStateOutcome, error) {
	if params.Read == nil && params.Starred == nil {
		return UpdateEntryStateOutcome{}, ErrNoChange
	}
	if params.UserID <= 0 || params.EntryID <= 0 {
		return UpdateEntryStateOutcome{}, ErrEntryNotFound
	}
	now := utcNow(params.Now)

	var outcome UpdateEntryStateOutcome
	err := withFeedTx(params.Ctx, params.Database, params.Queries, func(q db.Querier) error {
		cur, err := q.GetFeedEntryState(params.Ctx, db.GetFeedEntryStateParams{
			UserID:  params.UserID,
			EntryID: params.EntryID,
		})
		if err != nil {
			return notEntryFound(err)
		}

		nextReadAt := cur.ReadAt
		if params.Read != nil {
			if *params.Read {
				if !nextReadAt.Valid {
					nextReadAt = sql.NullTime{Time: now, Valid: true}
				}
			} else {
				nextReadAt = sql.NullTime{}
			}
		}
		nextStarred := cur.Starred
		if params.Starred != nil {
			nextStarred = *params.Starred
		}

		stored, err := q.UpsertFeedEntryState(params.Ctx, db.UpsertFeedEntryStateParams{
			UserID:  params.UserID,
			EntryID: params.EntryID,
			ReadAt:  nextReadAt,
			Starred: nextStarred,
		})
		if err != nil {
			return scrubStore(err)
		}
		unread, err := q.CountUnreadForFeed(params.Ctx, db.CountUnreadForFeedParams{
			UserID: params.UserID,
			FeedID: cur.FeedID,
		})
		if err != nil {
			return scrubStore(err)
		}
		outcome = UpdateEntryStateOutcome{
			State:       stateFromRow(stored, cur.FeedID),
			UnreadCount: unread,
		}
		return nil
	})
	if err != nil {
		return UpdateEntryStateOutcome{}, err
	}
	return outcome, nil
}

// ReconcileEntryStates reconciles queued offline entry state operations under
// #3719's conflict rule (read wins over unread; starred wins over unstarred).
// Missing or unowned entry IDs are skipped safely.
func ReconcileEntryStates(params ReconcileEntryStatesParams) (ReconcileOutcome, error) {
	if params.UserID <= 0 {
		return ReconcileOutcome{}, ErrNotFound
	}
	if len(params.Items) > maxReconcileItems {
		return ReconcileOutcome{}, ErrBatchTooLarge
	}
	merged := mergeReconcileItems(params.Items)
	if len(merged) == 0 {
		return ReconcileOutcome{
			Result: ReconcileResult{States: []EntryState{}, Changed: 0},
		}, nil
	}

	now := utcNow(params.Now)
	states := make([]EntryState, 0, len(merged))
	var changes []eventbus.FeedEntryStateChange
	affectedFeeds := map[int64]bool{}
	var unreadCounts map[int64]int64
	var changed int

	err := withFeedTx(params.Ctx, params.Database, params.Queries, func(q db.Querier) error {
		for _, item := range merged {
			cur, err := q.GetFeedEntryState(params.Ctx, db.GetFeedEntryStateParams{
				UserID:  params.UserID,
				EntryID: item.EntryID,
			})
			if errors.Is(err, sql.ErrNoRows) {
				continue
			}
			if err != nil {
				return scrubStore(err)
			}

			var reqReadAt sql.NullTime
			if item.Read != nil && *item.Read {
				reqReadAt = sql.NullTime{Time: now, Valid: true}
			}
			reqStarred := item.Starred != nil && *item.Starred

			stored, err := q.ReconcileFeedEntryState(params.Ctx, db.ReconcileFeedEntryStateParams{
				UserID:  params.UserID,
				ReadAt:  reqReadAt,
				Starred: reqStarred,
				EntryID: item.EntryID,
			})
			if errors.Is(err, sql.ErrNoRows) {
				continue
			}
			if err != nil {
				return scrubStore(err)
			}

			states = append(states, stateFromRow(stored, cur.FeedID))
			if cur.ReadAt.Valid != stored.ReadAt.Valid || cur.Starred != stored.Starred {
				changed++
				changes = append(changes, eventbus.FeedEntryStateChange{
					FeedID:  cur.FeedID,
					EntryID: stored.EntryID,
					Read:    stored.ReadAt.Valid,
					Starred: stored.Starred,
				})
				affectedFeeds[cur.FeedID] = true
			}
		}

		if len(affectedFeeds) > 0 {
			counts, err := q.CountUnreadByFeedForUser(params.Ctx, params.UserID)
			if err != nil {
				return scrubStore(err)
			}
			byFeed := make(map[int64]int64, len(counts))
			for _, c := range counts {
				byFeed[c.FeedID] = c.UnreadCount
			}
			unreadCounts = make(map[int64]int64, len(affectedFeeds))
			for feedID := range affectedFeeds {
				unreadCounts[feedID] = byFeed[feedID]
			}
		}
		return nil
	})
	if err != nil {
		return ReconcileOutcome{}, err
	}

	return ReconcileOutcome{
		Result: ReconcileResult{
			States:  states,
			Changed: changed,
		},
		Changes:      changes,
		UnreadCounts: unreadCounts,
	}, nil
}

// MarkAllRead marks matching unread entries read in a single SQL statement
// while preserving starred flags and existing read_at timestamps.
func MarkAllRead(params MarkAllReadParams) (MarkAllReadOutcome, error) {
	if params.UserID <= 0 {
		return MarkAllReadOutcome{}, ErrNotFound
	}
	var feedFilter sql.NullInt64
	if params.FeedID != nil {
		if *params.FeedID <= 0 {
			return MarkAllReadOutcome{}, ErrNotFound
		}
		feedFilter = sql.NullInt64{Int64: *params.FeedID, Valid: true}
	}

	var folderFilter sql.NullString
	var cleanedFolder *string
	if params.Folder != nil {
		cleaned, err := cleanLabel(*params.Folder)
		if err != nil {
			return MarkAllReadOutcome{}, err
		}
		folderFilter = sql.NullString{String: cleaned, Valid: true}
		cleanedFolder = &cleaned
	}

	var beforeFilter sql.NullTime
	if params.Before != nil {
		beforeFilter = sql.NullTime{Time: params.Before.UTC(), Valid: true}
	}

	now := utcNow(params.Now)
	var marked int64
	var dismissed int64
	var unreadCounts map[int64]int64

	err := withFeedTx(params.Ctx, params.Database, params.Queries, func(q db.Querier) error {
		if params.FeedID != nil {
			if _, err := q.GetFeed(params.Ctx, db.GetFeedParams{
				ID:     *params.FeedID,
				UserID: params.UserID,
			}); err != nil {
				return notFound(err)
			}
		}

		var err error
		marked, err = q.MarkAllFeedEntriesRead(params.Ctx, db.MarkAllFeedEntriesReadParams{
			UserID: params.UserID,
			ReadAt: now,
			FeedID: feedFilter,
			Folder: folderFilter,
			Before: beforeFilter,
		})
		if err != nil {
			return scrubStore(err)
		}

		if params.Before == nil {
			switch {
			case params.FeedID != nil:
				n, err := q.DismissFeedNotificationBatches(params.Ctx, db.DismissFeedNotificationBatchesParams{
					DismissedAt: now,
					UserID:      params.UserID,
					FeedID:      sql.NullInt64{Int64: *params.FeedID, Valid: true},
				})
				if err != nil {
					return scrubStore(err)
				}
				dismissed += n
			case params.Folder == nil:
				n, err := q.DismissFeedNotificationBatches(params.Ctx, db.DismissFeedNotificationBatchesParams{
					DismissedAt: now,
					UserID:      params.UserID,
				})
				if err != nil {
					return scrubStore(err)
				}
				dismissed += n
			default:
				feedsInAccount, err := q.ListFeeds(params.Ctx, params.UserID)
				if err != nil {
					return scrubStore(err)
				}
				for _, f := range feedsInAccount {
					if f.Folder != *cleanedFolder {
						continue
					}
					n, err := q.DismissFeedNotificationBatches(params.Ctx, db.DismissFeedNotificationBatchesParams{
						DismissedAt: now,
						UserID:      params.UserID,
						FeedID:      sql.NullInt64{Int64: f.ID, Valid: true},
					})
					if err != nil {
						return scrubStore(err)
					}
					dismissed += n
				}
				counts, err := q.CountUnreadByFeedForUser(params.Ctx, params.UserID)
				if err != nil {
					return scrubStore(err)
				}
				// Batches only name personal feeds, so unread published
				// entries do not keep them.
				personal := make(map[int64]bool, len(feedsInAccount))
				for _, f := range feedsInAccount {
					personal[f.ID] = true
				}
				if !slices.ContainsFunc(counts, func(c db.CountUnreadByFeedForUserRow) bool { return personal[c.FeedID] }) {
					n, err := q.DismissFeedNotificationBatches(params.Ctx, db.DismissFeedNotificationBatchesParams{
						DismissedAt: now,
						UserID:      params.UserID,
					})
					if err != nil {
						return scrubStore(err)
					}
					dismissed += n
				}
			}
		}

		if marked == 0 {
			return nil
		}

		if params.FeedID != nil {
			unread, err := q.CountUnreadForFeed(params.Ctx, db.CountUnreadForFeedParams{
				UserID: params.UserID,
				FeedID: *params.FeedID,
			})
			if err != nil {
				return scrubStore(err)
			}
			unreadCounts = map[int64]int64{*params.FeedID: unread}
			return nil
		}

		feeds, err := q.ListFeedsForUser(params.Ctx, params.UserID)
		if err != nil {
			return scrubStore(err)
		}
		counts, err := q.CountUnreadByFeedForUser(params.Ctx, params.UserID)
		if err != nil {
			return scrubStore(err)
		}
		byFeed := make(map[int64]int64, len(counts))
		for _, c := range counts {
			byFeed[c.FeedID] = c.UnreadCount
		}
		unreadCounts = make(map[int64]int64)
		for _, f := range feeds {
			if f.Hidden || (cleanedFolder != nil && f.Feed.Folder != *cleanedFolder) {
				continue
			}
			unreadCounts[f.Feed.ID] = byFeed[f.Feed.ID]
		}
		return nil
	})
	if err != nil {
		return MarkAllReadOutcome{}, err
	}

	return MarkAllReadOutcome{
		Result:                 MarkAllReadResult{MarkedCount: marked},
		Folder:                 cleanedFolder,
		UnreadCounts:           unreadCounts,
		DismissedNotifications: dismissed,
	}, nil
}

// PublishStateChanged emits an EventFeedStateChanged for the owning account's
// sessions. A nil bus or zero UserID publishes nothing.
func PublishStateChanged(bus *eventbus.Bus, data eventbus.FeedStateChanged) {
	if bus == nil || data.UserID == 0 {
		return
	}
	bus.Publish(eventbus.Event{
		Kind: eventbus.EventFeedStateChanged,
		Data: data,
	})
}

func mergeReconcileItems(items []ReconcileItem) []ReconcileItem {
	if len(items) == 0 {
		return nil
	}
	order := make([]int64, 0, len(items))
	merged := make(map[int64]ReconcileItem, len(items))
	for _, item := range items {
		if item.EntryID <= 0 || (item.Read == nil && item.Starred == nil) {
			continue
		}
		prev, exists := merged[item.EntryID]
		if !exists {
			order = append(order, item.EntryID)
			merged[item.EntryID] = ReconcileItem{
				EntryID: item.EntryID,
				Read:    copyBoolPtr(item.Read),
				Starred: copyBoolPtr(item.Starred),
			}
			continue
		}
		prev.Read = mergeWinBool(prev.Read, item.Read)
		prev.Starred = mergeWinBool(prev.Starred, item.Starred)
		merged[item.EntryID] = prev
	}
	out := make([]ReconcileItem, 0, len(order))
	for _, id := range order {
		out = append(out, merged[id])
	}
	return out
}

func mergeWinBool(a, b *bool) *bool {
	if (a != nil && *a) || (b != nil && *b) {
		v := true
		return &v
	}
	if a != nil {
		return copyBoolPtr(a)
	}
	return copyBoolPtr(b)
}

func copyBoolPtr(p *bool) *bool {
	if p == nil {
		return nil
	}
	v := *p
	return &v
}

func entryFromListRow(row db.ListFeedEntriesForUserRow) FeedEntry {
	return buildFeedEntry(row.ID, row.FeedID, row.Guid, row.Url, row.Title, row.Author, row.PublishedAt, row.FetchedAt, row.Content, row.ReadAt, row.Starred)
}

func entryFromGetRow(row db.GetFeedEntryForUserRow) FeedEntry {
	return buildFeedEntry(row.ID, row.FeedID, row.Guid, row.Url, row.Title, row.Author, row.PublishedAt, row.FetchedAt, row.Content, row.ReadAt, row.Starred)
}

func buildFeedEntry(id, feedID int64, guid, entryURL, title, author string, publishedAt sql.NullTime, fetchedAt time.Time, content string, readAt sql.NullTime, starred bool) FeedEntry {
	return FeedEntry{
		ID:          id,
		FeedID:      feedID,
		GUID:        guid,
		URL:         entryURL,
		Title:       title,
		Author:      author,
		PublishedAt: nullTimePtr(publishedAt),
		FetchedAt:   fetchedAt.UTC(),
		Content:     content,
		Read:        readAt.Valid,
		ReadAt:      nullTimePtr(readAt),
		Starred:     starred,
	}
}

func stateFromRow(row db.FeedEntryState, feedID int64) EntryState {
	return EntryState{
		EntryID:   row.EntryID,
		FeedID:    feedID,
		Read:      row.ReadAt.Valid,
		ReadAt:    nullTimePtr(row.ReadAt),
		Starred:   row.Starred,
		UpdatedAt: row.UpdatedAt.UTC(),
	}
}

func nullTimePtr(nt sql.NullTime) *time.Time {
	if !nt.Valid {
		return nil
	}
	t := nt.Time.UTC()
	return &t
}

func notEntryFound(err error) error {
	if errors.Is(err, sql.ErrNoRows) {
		return ErrEntryNotFound
	}
	return scrubStore(err)
}

func withFeedTx(ctx context.Context, database *db.DatabaseSqlc, queries db.Querier, fn func(db.Querier) error) error {
	if database != nil && database.Db != nil {
		return db.InTx(ctx, database.Db, fn)
	}
	if queries == nil {
		return ErrStoreFailed
	}
	return fn(queries)
}

func utcNow(nowFn func() time.Time) time.Time {
	if nowFn == nil {
		return time.Now().UTC()
	}
	return nowFn().UTC()
}
