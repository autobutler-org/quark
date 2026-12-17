package reading

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"path"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

// Bounds on recorded reading time (#4917).
const (
	// MaxReadingTimeCallSeconds caps one POST /reading/time increment (10 minutes).
	MaxReadingTimeCallSeconds int64 = 600
	// MaxReadingTimeDaySeconds caps one account's total reading time in one
	// calendar day across all books (24 hours).
	MaxReadingTimeDaySeconds int64 = 86400
	// MaxTitleBytes caps an explicit title passed to POST /reading/time.
	MaxTitleBytes = 512

	dayLayout = "2006-01-02"
)

// RecordedTime reports the outcome of recording reading time for a book on one
// local calendar day after applying per-call and per-day clamps.
type RecordedTime struct {
	// Day is the reader's local date, YYYY-MM-DD.
	Day string `json:"day"`
	// DeviceSerial is the drive the book is on, empty for the internal drive.
	DeviceSerial string `json:"deviceSerial"`
	// RelPath is the book's canonical files-relative path.
	RelPath string `json:"relPath"`
	// Title is the book's title stored with the reading day.
	Title string `json:"title"`
	// AddedSeconds is how many seconds were actually stored after the per-call
	// and per-day clamps (0 when history is off or the day is full).
	AddedSeconds int64 `json:"addedSeconds"`
	// BookSeconds is the caller's total seconds on this book for Day.
	BookSeconds int64 `json:"bookSeconds"`
	// DaySeconds is the caller's total seconds across all books for Day.
	DaySeconds int64 `json:"daySeconds"`
	// Recorded is false when the caller has readingHistoryEnabled turned off.
	Recorded bool `json:"recorded"`
}

// DayTotal is one account's total reading seconds on one local calendar day.
type DayTotal struct {
	// Day is the reader's local date, YYYY-MM-DD.
	Day string `json:"day"`
	// Seconds is the total seconds read across all books on Day.
	Seconds int64 `json:"seconds"`
}

// BookTotal is one account's total reading seconds in one book over a date
// range. Deleted books keep their seconds under Title with Deleted true and
// empty DeviceSerial and RelPath.
type BookTotal struct {
	// DeviceSerial is the drive the book is on; empty for the internal drive
	// or for a deleted book.
	DeviceSerial string `json:"deviceSerial"`
	// RelPath is the book's files-relative path; empty for a deleted book.
	RelPath string `json:"relPath"`
	// Title is the book's title (from book_library when live, or its last
	// known title when not indexed or deleted).
	Title string `json:"title"`
	// Seconds is the total seconds read in this book over the range.
	Seconds int64 `json:"seconds"`
	// Deleted is true when the book file was deleted and its past seconds are
	// kept under its last known title.
	Deleted bool `json:"deleted"`
}

// FinishedBook is a book the caller finished during a stats date range.
type FinishedBook struct {
	// DeviceSerial is the drive the book is on, empty for the internal drive.
	DeviceSerial string `json:"deviceSerial"`
	// RelPath is the book's files-relative path.
	RelPath string `json:"relPath"`
	// Name is the last element of RelPath.
	Name string `json:"name"`
	// Title is the book's title from book_library, or its file name stem.
	Title string `json:"title"`
	// FinishedAt is when the book was finished, RFC 3339 in UTC.
	FinishedAt string `json:"finishedAt"`
}

// Stats is the caller's reading statistics for an inclusive [From, To] range,
// alongside their overall current and longest reading streaks.
type Stats struct {
	// From and To are the inclusive YYYY-MM-DD bounds requested.
	From string `json:"from"`
	To   string `json:"to"`
	// Days is the caller's reading seconds per day in [From, To], ascending by
	// day, omitting days with no reading.
	Days []DayTotal `json:"days"`
	// Books is the caller's reading seconds per book in [From, To], most read
	// first. Deleted books keep their totals under Title with Deleted true.
	Books []BookTotal `json:"books"`
	// CurrentStreakDays is the caller's consecutive days with reading ending
	// on To (or the day before To if To has none yet).
	CurrentStreakDays int `json:"currentStreakDays"`
	// LongestStreakDays is the caller's longest consecutive run of days with
	// reading across all recorded history.
	LongestStreakDays int `json:"longestStreakDays"`
	// FinishedBooks is the books finished in [From, To], most recently
	// finished first, excluding books that are gone or unreadable.
	FinishedBooks []FinishedBook `json:"finishedBooks"`
}

// RecordTimeParams adds reading seconds to a book on one local day for an
// account.
type RecordTimeParams struct {
	DB           *sql.DB
	UserID       int64
	DeviceSerial string
	RelPath      string
	Day          string
	Seconds      int64
	// Title is optional; when empty, RecordTime looks up book_library.title
	// and falls back to the file name stem.
	Title string
}

// RecordTimeResult is the outcome of RecordTime.
type RecordTimeResult struct {
	Recorded RecordedTime
}

// GetStatsParams queries one account's reading statistics over [From, To].
type GetStatsParams struct {
	Queries db.Querier
	UserID  int64
	From    string
	To      string
	// CanRead reports whether the account may still read a live book path.
	// When false for a live reading_days entry, its path is withheld and its
	// seconds are reported under Title as deleted=true. Nil treats all live
	// paths as readable.
	CanRead func(deviceSerial, relPath string) bool
	// KeepFinished decides whether a finished reading_state row still belongs
	// in FinishedBooks (exists and is readable by the account). Nil keeps all.
	KeepFinished func(deviceSerial, relPath string) (bool, error)
}

// GetStatsResult holds the caller's computed reading statistics.
type GetStatsResult struct {
	Stats Stats
}

// RecordTime records reading seconds for one book on one local YYYY-MM-DD day.
// Invalid dates, negative seconds, empty paths, or over-long titles return
// ErrInvalid. When the account has readingHistoryEnabled turned off, nothing
// is stored and Recorded is false. Otherwise a single call is clamped to
// MaxReadingTimeCallSeconds and each day's total across all books to
// MaxReadingTimeDaySeconds.
func RecordTime(ctx context.Context, params RecordTimeParams) (RecordTimeResult, error) {
	if _, err := parseDay(params.Day); err != nil {
		return RecordTimeResult{}, err
	}
	if params.Seconds < 0 {
		return RecordTimeResult{}, fmt.Errorf("%w: seconds must be non-negative", ErrInvalid)
	}
	relPath := accessutil.Canonical(params.RelPath)
	if relPath == "" {
		return RecordTimeResult{}, fmt.Errorf("%w: relPath is required", ErrInvalid)
	}
	explicitTitle := strings.TrimSpace(params.Title)
	if len(explicitTitle) > MaxTitleBytes {
		return RecordTimeResult{}, fmt.Errorf("%w: title is over %d bytes", ErrInvalid, MaxTitleBytes)
	}

	var out RecordedTime
	err := db.InTx(ctx, params.DB, func(q db.Querier) error {
		loaded, err := usersettingsutil.Load(ctx, usersettingsutil.LoadParams{
			Queries: q,
			UserID:  params.UserID,
		})
		if err != nil {
			return err
		}
		if !loaded.Settings.KeepsReadingHistory() {
			out = RecordedTime{
				Day:          params.Day,
				DeviceSerial: params.DeviceSerial,
				RelPath:      relPath,
				Recorded:     false,
			}
			return nil
		}

		if err := q.LockReadingDay(ctx, db.LockReadingDayParams{
			UserID: params.UserID,
			Day:    params.Day,
		}); err != nil {
			return err
		}
		dayTotal, err := q.GetReadingDayTotal(ctx, db.GetReadingDayTotalParams{
			UserID: params.UserID,
			Day:    params.Day,
		})
		if err != nil {
			return err
		}

		title := explicitTitle
		if title == "" {
			libTitle, err := q.GetBookTitleForReading(ctx, db.GetBookTitleForReadingParams{
				DeviceSerial: params.DeviceSerial,
				RelPath:      relPath,
			})
			if err != nil && !errors.Is(err, sql.ErrNoRows) {
				return err
			}
			title = strings.TrimSpace(libTitle)
		}
		fallbackTitle := titleFromPath(relPath)

		add := min(params.Seconds, MaxReadingTimeCallSeconds)
		remaining := max(MaxReadingTimeDaySeconds-dayTotal, 0)
		add = min(add, remaining)

		if add == 0 {
			existing, err := q.GetActiveReadingDayBook(ctx, db.GetActiveReadingDayBookParams{
				UserID:       params.UserID,
				Day:          params.Day,
				DeviceSerial: params.DeviceSerial,
				RelPath:      relPath,
			})
			if err != nil && !errors.Is(err, sql.ErrNoRows) {
				return err
			}
			bookTitle := existing.Title
			if bookTitle == "" {
				bookTitle = title
				if bookTitle == "" {
					bookTitle = fallbackTitle
				}
			}
			out = RecordedTime{
				Day:          params.Day,
				DeviceSerial: params.DeviceSerial,
				RelPath:      relPath,
				Title:        bookTitle,
				AddedSeconds: 0,
				BookSeconds:  existing.Seconds,
				DaySeconds:   dayTotal,
				Recorded:     true,
			}
			return nil
		}

		row, err := q.AddReadingDaySeconds(ctx, db.AddReadingDaySecondsParams{
			UserID:        params.UserID,
			Day:           params.Day,
			DeviceSerial:  params.DeviceSerial,
			RelPath:       relPath,
			Title:         title,
			FallbackTitle: fallbackTitle,
			Seconds:       add,
		})
		if err != nil {
			return err
		}
		out = RecordedTime{
			Day:          row.Day,
			DeviceSerial: row.DeviceSerial,
			RelPath:      row.RelPath,
			Title:        row.Title,
			AddedSeconds: add,
			BookSeconds:  row.Seconds,
			DaySeconds:   dayTotal + add,
			Recorded:     true,
		}
		return nil
	})
	if err != nil {
		return RecordTimeResult{}, err
	}
	return RecordTimeResult{Recorded: out}, nil
}

// GetStats returns one account's reading statistics for the inclusive
// [From, To] YYYY-MM-DD range and their overall streaks.
func GetStats(ctx context.Context, params GetStatsParams) (GetStatsResult, error) {
	fromDate, err := parseDay(params.From)
	if err != nil {
		return GetStatsResult{}, fmt.Errorf("%w: invalid from date", err)
	}
	toDate, err := parseDay(params.To)
	if err != nil {
		return GetStatsResult{}, fmt.Errorf("%w: invalid to date", err)
	}
	if fromDate.After(toDate) {
		return GetStatsResult{}, fmt.Errorf("%w: from must be on or before to", ErrInvalid)
	}

	dayRows, err := params.Queries.ListReadingDayTotals(ctx, db.ListReadingDayTotalsParams{
		UserID:  params.UserID,
		FromDay: params.From,
		ToDay:   params.To,
	})
	if err != nil {
		return GetStatsResult{}, err
	}
	days := make([]DayTotal, 0, len(dayRows))
	for _, row := range dayRows {
		days = append(days, DayTotal{
			Day:     row.Day,
			Seconds: row.Seconds,
		})
	}

	bookRows, err := params.Queries.ListReadingBookTotals(ctx, db.ListReadingBookTotalsParams{
		UserID:  params.UserID,
		FromDay: params.From,
		ToDay:   params.To,
	})
	if err != nil {
		return GetStatsResult{}, err
	}
	books := make([]BookTotal, 0, len(bookRows))
	for _, row := range bookRows {
		title := row.Title
		if title == "" && row.RelPath != "" {
			title = titleFromPath(row.RelPath)
		}
		deleted := row.Deleted
		deviceSerial := row.DeviceSerial
		relPath := row.RelPath
		if !deleted && params.CanRead != nil && !params.CanRead(deviceSerial, relPath) {
			deleted = true
			deviceSerial = ""
			relPath = ""
		}
		books = append(books, BookTotal{
			DeviceSerial: deviceSerial,
			RelPath:      relPath,
			Title:        title,
			Seconds:      row.Seconds,
			Deleted:      deleted,
		})
	}

	allDays, err := params.Queries.ListAllReadingDays(ctx, params.UserID)
	if err != nil {
		return GetStatsResult{}, err
	}
	currentStreak, longestStreak := computeStreaks(allDays, toDate)

	finishedRows, err := params.Queries.ListFinishedBooksInRange(ctx, db.ListFinishedBooksInRangeParams{
		UserID:          params.UserID,
		FromTime:        sql.NullTime{Time: fromDate, Valid: true},
		ToTimeExclusive: sql.NullTime{Time: toDate.AddDate(0, 0, 1), Valid: true},
	})
	if err != nil {
		return GetStatsResult{}, err
	}
	finished := make([]FinishedBook, 0, len(finishedRows))
	for _, row := range finishedRows {
		if params.KeepFinished != nil {
			ok, err := params.KeepFinished(row.DeviceSerial, row.RelPath)
			if err != nil {
				return GetStatsResult{}, err
			}
			if !ok {
				continue
			}
		}
		title := row.Title
		if title == "" {
			title = titleFromPath(row.RelPath)
		}
		finished = append(finished, FinishedBook{
			DeviceSerial: row.DeviceSerial,
			RelPath:      row.RelPath,
			Name:         path.Base(row.RelPath),
			Title:        title,
			FinishedAt:   formatTime(row.FinishedAt.Time),
		})
	}

	return GetStatsResult{
		Stats: Stats{
			From:              params.From,
			To:                params.To,
			Days:              days,
			Books:             books,
			CurrentStreakDays: currentStreak,
			LongestStreakDays: longestStreak,
			FinishedBooks:     finished,
		},
	}, nil
}

// ClearHistory deletes all reading_days rows for one account.
func ClearHistory(ctx context.Context, queries db.Querier, userID int64) error {
	return queries.DeleteUserReadingDays(ctx, userID)
}

func parseDay(s string) (time.Time, error) {
	if len(s) != len(dayLayout) {
		return time.Time{}, fmt.Errorf("%w: date %q must be YYYY-MM-DD", ErrInvalid, s)
	}
	t, err := time.Parse(dayLayout, s)
	if err != nil || t.Format(dayLayout) != s {
		return time.Time{}, fmt.Errorf("%w: date %q must be YYYY-MM-DD", ErrInvalid, s)
	}
	return t.UTC(), nil
}

func titleFromPath(relPath string) string {
	base := path.Base(relPath)
	stem := strings.TrimSuffix(base, path.Ext(base))
	if stem == "" {
		return base
	}
	return stem
}

// computeStreaks computes the consecutive-day streak anchored at asOf (ending
// on asOf or asOf-1 day) and the all-time longest consecutive-day streak from
// ascending YYYY-MM-DD day strings.
func computeStreaks(days []string, asOf time.Time) (current int, longest int) {
	if len(days) == 0 {
		return 0, 0
	}
	parsed := make([]time.Time, 0, len(days))
	hasDay := make(map[string]struct{}, len(days))
	for _, s := range days {
		d, err := parseDay(s)
		if err != nil {
			continue
		}
		if _, dup := hasDay[s]; dup {
			continue
		}
		hasDay[s] = struct{}{}
		parsed = append(parsed, d)
	}
	if len(parsed) == 0 {
		return 0, 0
	}

	run := 0
	var prev time.Time
	for i, d := range parsed {
		if i > 0 && d.Equal(prev.AddDate(0, 0, 1)) {
			run++
		} else {
			run = 1
		}
		if run > longest {
			longest = run
		}
		prev = d
	}

	cursor := asOf.UTC()
	if _, ok := hasDay[cursor.Format(dayLayout)]; !ok {
		cursor = cursor.AddDate(0, 0, -1)
		if _, ok := hasDay[cursor.Format(dayLayout)]; !ok {
			return 0, longest
		}
	}
	for {
		if _, ok := hasDay[cursor.Format(dayLayout)]; !ok {
			break
		}
		current++
		cursor = cursor.AddDate(0, 0, -1)
	}
	return current, longest
}
