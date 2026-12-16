package playback

import (
	"context"
	"fmt"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/autobutler-org/quark/internal/db"
)

// MaxBookmarks is how many bookmarks one account may keep in one file, and
// MaxBookmarkNoteRunes how long a bookmark's note may be.
const (
	MaxBookmarks         = 500
	MaxBookmarkNoteRunes = 500
)

// Bookmark is a position in an audio file one account marked to come back to
// (#4931), with the note it wrote, if any.
type Bookmark struct {
	// ID names the bookmark for DELETE /playback/bookmarks/{id}.
	ID int64 `json:"id"`
	// PositionMs is the marked position, in milliseconds.
	PositionMs int64 `json:"positionMs"`
	// Note is what the account wrote about it, empty when nothing.
	Note string `json:"note"`
	// CreatedAt is when it was marked, RFC 3339 in UTC.
	CreatedAt string `json:"createdAt"`
}

// ListBookmarksParams names the account and the file whose bookmarks to list.
type ListBookmarksParams struct {
	Queries      db.Querier
	UserID       int64
	DeviceSerial string
	RelPath      string
}

// ListBookmarksResult is the file's bookmarks in position order.
type ListBookmarksResult struct {
	Bookmarks []Bookmark
}

// AddBookmarkParams is a position an account marks in a file.
type AddBookmarkParams struct {
	Queries      db.Querier
	UserID       int64
	DeviceSerial string
	RelPath      string
	PositionMs   int64
	Note         string
}

// AddBookmarkResult is the bookmark as stored.
type AddBookmarkResult struct {
	Bookmark Bookmark
}

// DeleteBookmarkParams names one of an account's bookmarks.
type DeleteBookmarkParams struct {
	Queries db.Querier
	UserID  int64
	ID      int64
}

// DeleteBookmarkResult says whether the account had that bookmark.
type DeleteBookmarkResult struct {
	Found bool
}

// ListBookmarks returns an account's bookmarks in a file, in the order they
// come in it; none is an empty list.
func ListBookmarks(ctx context.Context, params ListBookmarksParams) (ListBookmarksResult, error) {
	rows, err := params.Queries.ListPlaybackBookmarks(ctx, db.ListPlaybackBookmarksParams{
		UserID:       params.UserID,
		DeviceSerial: params.DeviceSerial,
		RelPath:      cleanRelPath(params.RelPath),
	})
	if err != nil {
		return ListBookmarksResult{}, err
	}
	bookmarks := make([]Bookmark, 0, len(rows))
	for _, row := range rows {
		bookmarks = append(bookmarks, bookmarkOf(row))
	}
	return ListBookmarksResult{Bookmarks: bookmarks}, nil
}

// AddBookmark marks a position in a file for an account. The note is trimmed.
// A negative position, a note over MaxBookmarkNoteRunes, or a file that
// already holds MaxBookmarks of the account's is ErrInvalid.
func AddBookmark(ctx context.Context, params AddBookmarkParams) (AddBookmarkResult, error) {
	note := strings.TrimSpace(params.Note)
	if params.PositionMs < 0 {
		return AddBookmarkResult{}, fmt.Errorf("%w: positionMs must not be negative", ErrInvalid)
	}
	if utf8.RuneCountInString(note) > MaxBookmarkNoteRunes {
		return AddBookmarkResult{}, fmt.Errorf("%w: note is longer than %d characters", ErrInvalid, MaxBookmarkNoteRunes)
	}
	relPath := cleanRelPath(params.RelPath)
	// ponytail: count-then-insert without a transaction, so two racing adds
	// can go one past the cap; the cap only keeps a list from growing without
	// end.
	count, err := params.Queries.CountPlaybackBookmarks(ctx, db.CountPlaybackBookmarksParams{
		UserID:       params.UserID,
		DeviceSerial: params.DeviceSerial,
		RelPath:      relPath,
	})
	if err != nil {
		return AddBookmarkResult{}, err
	}
	if count >= MaxBookmarks {
		return AddBookmarkResult{}, fmt.Errorf("%w: a file holds at most %d bookmarks", ErrInvalid, MaxBookmarks)
	}
	row, err := params.Queries.CreatePlaybackBookmark(ctx, db.CreatePlaybackBookmarkParams{
		UserID:       params.UserID,
		DeviceSerial: params.DeviceSerial,
		RelPath:      relPath,
		PositionMs:   params.PositionMs,
		Note:         note,
		CreatedAt:    time.Now().UTC().Truncate(time.Second),
	})
	if err != nil {
		return AddBookmarkResult{}, err
	}
	return AddBookmarkResult{Bookmark: bookmarkOf(row)}, nil
}

// DeleteBookmark removes one of an account's bookmarks. Another account's
// bookmark, or one already gone, is left alone and reported not found.
func DeleteBookmark(ctx context.Context, params DeleteBookmarkParams) (DeleteBookmarkResult, error) {
	n, err := params.Queries.DeletePlaybackBookmark(ctx, db.DeletePlaybackBookmarkParams{
		ID:     params.ID,
		UserID: params.UserID,
	})
	return DeleteBookmarkResult{Found: n > 0}, err
}

func bookmarkOf(row db.PlaybackBookmark) Bookmark {
	return Bookmark{
		ID:         row.ID,
		PositionMs: row.PositionMs,
		Note:       row.Note,
		CreatedAt:  row.CreatedAt.UTC().Format(time.RFC3339),
	}
}
