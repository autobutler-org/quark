package feeds

import (
	"context"
	"database/sql"
	"errors"
	"log/slog"
	"maps"
	"slices"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
)

// DismissNotificationsParams configures DismissNotifications.
type DismissNotificationsParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
	FeedID  *int64
	Now     func() time.Time
}

// DismissNotificationsResult is the response of POST /feeds/notifications/dismiss.
type DismissNotificationsResult struct {
	DismissedCount int64 `json:"dismissedCount"`
}

// DismissNotifications marks active feed entry notification batches for UserID
// as dismissed. When FeedID is provided, only batches targeting that feed are
// dismissed.
func DismissNotifications(params DismissNotificationsParams) (DismissNotificationsResult, error) {
	if params.UserID <= 0 {
		return DismissNotificationsResult{}, ErrNotFound
	}
	if params.Queries == nil {
		return DismissNotificationsResult{}, ErrStoreFailed
	}
	var feedFilter sql.NullInt64
	if params.FeedID != nil {
		if *params.FeedID <= 0 {
			return DismissNotificationsResult{}, ErrInvalidQuery
		}
		feedFilter = sql.NullInt64{Int64: *params.FeedID, Valid: true}
	}
	n, err := params.Queries.DismissFeedNotificationBatches(params.Ctx, db.DismissFeedNotificationBatchesParams{
		DismissedAt: utcNow(params.Now),
		UserID:      params.UserID,
		FeedID:      feedFilter,
	})
	if err != nil {
		return DismissNotificationsResult{}, scrubStore(err)
	}
	return DismissNotificationsResult{DismissedCount: n}, nil
}

// feedDisplayName picks the human-facing feed label or title, never falling
// back to a feed URL (which may carry private query tokens).
func feedDisplayName(name, title, metaTitle string) string {
	for _, candidate := range []string{name, title, metaTitle} {
		if trimmed := strings.TrimSpace(candidate); trimmed != "" {
			return trimmed
		}
	}
	return ""
}

func (e *SyncEngine) recordNotificationBatches(ctx context.Context, outcomes []syncOutcome, now time.Time) {
	if e == nil || e.queries == nil || len(outcomes) == 0 {
		return
	}
	type userBuckets struct {
		all    []syncOutcome
		digest []syncOutcome
	}
	byUser := map[int64]*userBuckets{}
	for _, o := range outcomes {
		// A published feed notifies nobody (#5175).
		if o.summary.Published || o.summary.Failed || o.summary.NotModified || o.summary.FirstSync || o.summary.DedupeAnomaly || o.summary.NewEntries <= 0 {
			continue
		}
		if o.notifyMode != NotifyModeAll && o.notifyMode != NotifyModeDigest {
			continue
		}
		b := byUser[o.summary.UserID]
		if b == nil {
			b = &userBuckets{}
			byUser[o.summary.UserID] = b
		}
		if o.notifyMode == NotifyModeAll {
			b.all = append(b.all, o)
		} else {
			b.digest = append(b.digest, o)
		}
	}
	if len(byUser) == 0 {
		return
	}

	userIDs := slices.Sorted(maps.Keys(byUser))
	for _, userID := range userIDs {
		b := byUser[userID]
		if len(b.all) > 0 {
			if err := e.createBatch(ctx, userID, NotifyModeAll, b.all, now); err != nil {
				slog.Warn("feeds: record all-mode notification batch failed", "user_id", userID, "err", err)
			}
		}
		if len(b.digest) > 0 {
			if err := e.coalesceDigestBatch(ctx, userID, b.digest, now); err != nil {
				slog.Warn("feeds: record digest notification batch failed", "user_id", userID, "err", err)
			}
		}
	}
}

func summarizeBatchTargets(outcomes []syncOutcome) (entryCount, feedCount int64, feedID sql.NullInt64, feedName string) {
	for _, o := range outcomes {
		entryCount += int64(o.summary.NewEntries)
	}
	feedCount = int64(len(outcomes))
	if feedCount == 1 {
		feedID = sql.NullInt64{Int64: outcomes[0].summary.FeedID, Valid: true}
		feedName = outcomes[0].displayName
	}
	return entryCount, feedCount, feedID, feedName
}

func (e *SyncEngine) createBatch(ctx context.Context, userID int64, mode string, outcomes []syncOutcome, now time.Time) error {
	entryCount, feedCount, feedID, feedName := summarizeBatchTargets(outcomes)
	_, err := e.queries.CreateFeedNotificationBatch(ctx, db.CreateFeedNotificationBatchParams{
		UserID:     userID,
		Mode:       mode,
		EntryCount: entryCount,
		FeedCount:  feedCount,
		FeedID:     feedID,
		FeedName:   feedName,
		CreatedAt:  now,
	})
	return err
}

func (e *SyncEngine) coalesceDigestBatch(ctx context.Context, userID int64, outcomes []syncOutcome, now time.Time) error {
	runEntries, runFeeds, runFeedID, runFeedName := summarizeBatchTargets(outcomes)
	return e.withTx(ctx, func(q db.Querier) error {
		existing, err := q.GetActiveFeedNotificationBatchByMode(ctx, db.GetActiveFeedNotificationBatchByModeParams{
			UserID: userID,
			Mode:   NotifyModeDigest,
		})
		if errors.Is(err, sql.ErrNoRows) {
			_, createErr := q.CreateFeedNotificationBatch(ctx, db.CreateFeedNotificationBatchParams{
				UserID:     userID,
				Mode:       NotifyModeDigest,
				EntryCount: runEntries,
				FeedCount:  runFeeds,
				FeedID:     runFeedID,
				FeedName:   runFeedName,
				CreatedAt:  now,
			})
			return createErr
		}
		if err != nil {
			return err
		}

		nextEntries := existing.EntryCount + runEntries
		var nextFeeds int64
		var nextFeedID sql.NullInt64
		var nextFeedName string

		switch {
		case existing.FeedCount == 1 && existing.FeedID.Valid && runFeeds == 1 && outcomes[0].summary.FeedID == existing.FeedID.Int64:
			nextFeeds = 1
			nextFeedID = existing.FeedID
			nextFeedName = runFeedName
			if nextFeedName == "" {
				nextFeedName = existing.FeedName
			}
		case existing.FeedID.Valid:
			matchesExisting := false
			for _, o := range outcomes {
				if o.summary.FeedID == existing.FeedID.Int64 {
					matchesExisting = true
					break
				}
			}
			if matchesExisting {
				nextFeeds = runFeeds
			} else {
				nextFeeds = 1 + runFeeds
			}
		default:
			digestSubCount, countErr := q.CountUserFeedsByNotifyMode(ctx, db.CountUserFeedsByNotifyModeParams{
				UserID:     userID,
				NotifyMode: NotifyModeDigest,
			})
			if countErr != nil {
				return countErr
			}
			upper := max(digestSubCount, max(existing.FeedCount, runFeeds))
			nextFeeds = min(existing.FeedCount+runFeeds, upper)
		}

		_, updErr := q.UpdateFeedNotificationBatch(ctx, db.UpdateFeedNotificationBatchParams{
			ID:         existing.ID,
			UserID:     userID,
			EntryCount: nextEntries,
			FeedCount:  nextFeeds,
			FeedID:     nextFeedID,
			FeedName:   nextFeedName,
			CreatedAt:  now,
		})
		return updErr
	})
}
