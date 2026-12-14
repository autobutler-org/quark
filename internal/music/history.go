package music

import (
	"context"
	"database/sql"
	"errors"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// HistorySort orders a caller's play history listing.
type HistorySort string

const (
	// HistorySortRecent lists the most recently played tracks first.
	HistorySortRecent HistorySort = "recent"
	// HistorySortMost lists the most played tracks first, breaking ties by recency.
	HistorySortMost HistorySort = "most"
)

// ErrInvalidHistorySort is returned for a HistorySort that is not one of the
// named sorts.
var ErrInvalidHistorySort = errors.New("music: unknown history sort")

// ErrInvalidPlay is returned when a play report does not name a file.
var ErrInvalidPlay = errors.New("music: relPath is required")

// HistoryEntry is one played track in a caller's history along with how many
// times they have played it and when they last played it.
type HistoryEntry struct {
	Track        Track     `json:"track"`
	PlayCount    int64     `json:"playCount"`
	LastPlayedAt time.Time `json:"lastPlayedAt"`
}

// RecordPlayParams records one completed play threshold for an account.
type RecordPlayParams struct {
	Ctx      context.Context
	DB       *sql.DB
	UserID   int64
	Serial   string
	RelPath  string
	PlayedAt time.Time
}

// RecordPlay increments the play count and updates lastPlayedAt for (UserID,
// Serial, RelPath). An empty or root path returns ErrInvalidPlay.
func RecordPlay(params RecordPlayParams) error {
	relPath := accessutil.Canonical(params.RelPath)
	if relPath == "" {
		return ErrInvalidPlay
	}
	playedAt := params.PlayedAt
	if playedAt.IsZero() {
		playedAt = time.Now().UTC()
	} else {
		playedAt = playedAt.UTC()
	}
	return db.NewQueries(params.DB).RecordMusicPlay(params.Ctx, db.RecordMusicPlayParams{
		UserID:   params.UserID,
		Serial:   params.Serial,
		RelPath:  relPath,
		PlayedAt: playedAt,
	})
}

// ListHistoryParams queries one caller's play history.
type ListHistoryParams struct {
	Ctx    context.Context
	DB     *sql.DB
	Access accessutil.Access
	// UserID names the account whose history is read. Zero defaults to Access's principal.
	UserID int64
	Sort   HistorySort
	// Limit is DefaultLimit when zero or less and at most MaxLimit.
	Limit int
}

// ListHistoryResult is the caller's readable played tracks in the requested order.
type ListHistoryResult struct {
	Tracks []HistoryEntry
}

type historyRow struct {
	track        db.MusicTrack
	playCount    int64
	lastPlayedAt time.Time
}

// ListHistory returns the caller's play history ordered by recent or most
// played, omitting tracks that are no longer indexed or that the caller can no
// longer read.
func ListHistory(params ListHistoryParams) (ListHistoryResult, error) {
	sort := params.Sort
	if sort == "" {
		sort = HistorySortRecent
	}
	userID := params.UserID
	if userID == 0 {
		userID = params.Access.Principal().UserID
	}
	rows, err := fetchHistoryRows(params.Ctx, params.DB, userID, sort)
	if err != nil {
		return ListHistoryResult{}, err
	}
	limit := clampLimit(params.Limit)
	entries := make([]HistoryEntry, 0)
	for _, row := range rows {
		if !readable(params.Access, row.track) {
			continue
		}
		entries = append(entries, HistoryEntry{
			Track:        trackFromRow(row.track),
			PlayCount:    row.playCount,
			LastPlayedAt: row.lastPlayedAt.UTC(),
		})
		if len(entries) == limit {
			break
		}
	}
	return ListHistoryResult{Tracks: entries}, nil
}

func fetchHistoryRows(ctx context.Context, sqlDB *sql.DB, userID int64, sort HistorySort) ([]historyRow, error) {
	q := db.NewQueries(sqlDB)
	switch sort {
	case HistorySortRecent:
		raw, err := q.ListMusicPlayHistoryRecent(ctx, userID)
		if err != nil {
			return nil, err
		}
		rows := make([]historyRow, len(raw))
		for i, r := range raw {
			rows[i] = historyRow{track: r.MusicTrack, playCount: r.PlayCount, lastPlayedAt: r.LastPlayedAt}
		}
		return rows, nil
	case HistorySortMost:
		raw, err := q.ListMusicPlayHistoryMost(ctx, userID)
		if err != nil {
			return nil, err
		}
		rows := make([]historyRow, len(raw))
		for i, r := range raw {
			rows[i] = historyRow{track: r.MusicTrack, playCount: r.PlayCount, lastPlayedAt: r.LastPlayedAt}
		}
		return rows, nil
	default:
		return nil, ErrInvalidHistorySort
	}
}
