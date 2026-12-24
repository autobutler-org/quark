// Package reading keeps each account's place in each book (#4847), so any
// device can resume a book and the library can show how far along it is.
//
// The state lives in the reading_state table, one row per account and book
// file keyed by (user_id, device_serial, rel_path), the key book_library uses
// beside the account. No row is an unread book, a row with finished false is
// one being read, and finished true is a finished one; updated_at is when it
// was last read. The books listing joins the table on that key for its
// status filter and recent sort.
//
// Each account's bookmarks and highlights, a note optionally on either, live
// in book_annotations (#4868), one row per mark under the UUID the client
// made for it. Every read and write names the account, so no account sees or
// changes another's marks.
//
// Both, the items of each account's book collections (#4894, owned by
// internal/books), each account's daily reading time in reading_days (#4917),
// and the corrections in book_edits (#5228, owned by internal/books) follow a
// moved file ([MovePath]). On delete ([DeleteUnder]),
// state, marks and collection items are dropped while reading_days rows are
// archived under the book's last known title so past totals never shrink.
package reading

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"math"
	"path"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// MaxLocatorBytes and MaxDeviceNameBytes bound what a client may store. The
// locator is opaque to the server: each reader stores its own form of a place.
const (
	MaxLocatorBytes    = 512
	MaxDeviceNameBytes = 128
)

// ErrInvalid reports a place that cannot be stored: progress outside 0..1, or
// a locator or device name over its limit.
var ErrInvalid = errors.New("invalid reading state")

// State is one account's place in one book. The zero State is an unread book.
type State struct {
	// Locator is the reader's own spelling of the place, empty when none was
	// saved.
	Locator string `json:"locator"`
	// Progress is how far through the book the place is, 0 to 1.
	Progress float64 `json:"progress"`
	// Finished stays set until the book is marked unread.
	Finished bool `json:"finished"`
	// DeviceName is the name the client that last saved the state gave.
	DeviceName string `json:"deviceName"`
	// StartedAt, FinishedAt and UpdatedAt are RFC 3339 in UTC, empty when
	// unset. UpdatedAt is when the book was last read.
	StartedAt  string `json:"startedAt,omitempty"`
	FinishedAt string `json:"finishedAt,omitempty"`
	UpdatedAt  string `json:"updatedAt,omitempty"`
}

// Recent is a book an account has started and not finished: one entry of a
// "Continue reading" row.
type Recent struct {
	// DeviceSerial is the drive the book is on, empty for the internal drive.
	DeviceSerial string `json:"deviceSerial"`
	// RelPath is the book's files-relative path.
	RelPath string `json:"relPath"`
	// Name is the last element of RelPath.
	Name string `json:"name"`
	State
}

// MaxRecent is the most entries ListRecent returns, and recentScan how many
// stored rows it reads to find them: rows whose file is gone or unreadable
// are skipped, and the scan stops there.
const (
	MaxRecent  = 50
	recentScan = 200
)

// GetParams names the account and the book whose state to read.
type GetParams struct {
	Queries      db.Querier
	UserID       int64
	DeviceSerial string
	RelPath      string
}

// GetResult is the stored state, zero when there is none.
type GetResult struct {
	State State
}

// SaveParams is where an account has got to in a book.
type SaveParams struct {
	Queries      db.Querier
	UserID       int64
	DeviceSerial string
	RelPath      string
	Locator      string
	Progress     float64
	DeviceName   string
	// ClientUpdatedAt is the optional timestamp when the client recorded the
	// place (for offline sync). It is clamped to <= server now so a fast clock
	// cannot override later reads; an older timestamp leaves a newer stored
	// state untouched and returns the winning state.
	ClientUpdatedAt *time.Time
}

// SaveResult is the state as stored.
type SaveResult struct {
	State State
}

// SetFinishedParams marks a book finished or unread for an account.
type SetFinishedParams struct {
	Queries      db.Querier
	UserID       int64
	DeviceSerial string
	RelPath      string
	Finished     bool
	DeviceName   string
}

// SetFinishedResult is the state as stored, zero after marking it unread.
type SetFinishedResult struct {
	State State
}

// ListRecentParams names the account whose books in progress to list.
type ListRecentParams struct {
	Queries db.Querier
	UserID  int64
	// Limit outside 1..MaxRecent is MaxRecent.
	Limit int
	// Keep decides whether a stored book still belongs in the list (it exists
	// and the account may read it); an error from Keep ends the listing.
	Keep func(deviceSerial, relPath string) (bool, error)
}

// ListRecentResult is the books in progress, the most recently read first.
type ListRecentResult struct {
	Books []Recent
}

// Get returns an account's state for a book, the zero State when it has none.
func Get(ctx context.Context, params GetParams) (GetResult, error) {
	row, err := params.Queries.GetReadingState(ctx, db.GetReadingStateParams{
		UserID:       params.UserID,
		DeviceSerial: params.DeviceSerial,
		RelPath:      accessutil.Canonical(params.RelPath),
	})
	if errors.Is(err, sql.ErrNoRows) {
		return GetResult{}, nil
	}
	return GetResult{State: fromRow(row)}, err
}

// Save stores an account's place in a book. Progress 1 marks the book
// finished; an earlier place keeps a finished book finished. Progress outside
// 0..1, or a locator or device name over its limit, is ErrInvalid. When
// ClientUpdatedAt is set, it is clamped to <= server now and applied with
// last-write-wins semantics: if a newer state is already stored, the stored
// state is returned unchanged.
func Save(ctx context.Context, params SaveParams) (SaveResult, error) {
	if math.IsNaN(params.Progress) || params.Progress < 0 || params.Progress > 1 {
		return SaveResult{}, fmt.Errorf("%w: progress must be between 0 and 1", ErrInvalid)
	}
	if len(params.Locator) > MaxLocatorBytes {
		return SaveResult{}, fmt.Errorf("%w: locator is over %d bytes", ErrInvalid, MaxLocatorBytes)
	}
	if err := checkDeviceName(params.DeviceName); err != nil {
		return SaveResult{}, err
	}
	serverNow := now()
	effectiveNow := serverNow
	hasClientTime := params.ClientUpdatedAt != nil && !params.ClientUpdatedAt.IsZero()
	if hasClientTime {
		clientTime := params.ClientUpdatedAt.UTC().Truncate(time.Second)
		if clientTime.Before(serverNow) {
			effectiveNow = clientTime
		}
	}
	relPath := accessutil.Canonical(params.RelPath)
	var (
		row db.ReadingState
		err error
	)
	if hasClientTime {
		row, err = params.Queries.SaveReadingPlaceIfNewer(ctx, db.SaveReadingPlaceIfNewerParams{
			UserID:       params.UserID,
			DeviceSerial: params.DeviceSerial,
			RelPath:      relPath,
			Locator:      params.Locator,
			Progress:     params.Progress,
			Finished:     params.Progress == 1,
			DeviceName:   params.DeviceName,
			Now:          effectiveNow,
		})
	} else {
		row, err = params.Queries.SaveReadingPlace(ctx, db.SaveReadingPlaceParams{
			UserID:       params.UserID,
			DeviceSerial: params.DeviceSerial,
			RelPath:      relPath,
			Locator:      params.Locator,
			Progress:     params.Progress,
			Finished:     params.Progress == 1,
			DeviceName:   params.DeviceName,
			Now:          effectiveNow,
		})
	}
	if errors.Is(err, sql.ErrNoRows) {
		existing, getErr := params.Queries.GetReadingState(ctx, db.GetReadingStateParams{
			UserID:       params.UserID,
			DeviceSerial: params.DeviceSerial,
			RelPath:      relPath,
		})
		if getErr != nil {
			return SaveResult{}, getErr
		}
		return SaveResult{State: fromRow(existing)}, nil
	}
	if err != nil {
		return SaveResult{}, err
	}
	if err := params.Queries.DeleteKOReaderSyncState(ctx, db.DeleteKOReaderSyncStateParams{
		UserID:       params.UserID,
		DeviceSerial: params.DeviceSerial,
		RelPath:      relPath,
	}); err != nil {
		return SaveResult{}, err
	}
	return SaveResult{State: fromRow(row)}, nil
}

// SetFinished marks a book finished, keeping its place, or unread, which
// forgets the state entirely.
func SetFinished(ctx context.Context, params SetFinishedParams) (SetFinishedResult, error) {
	relPath := accessutil.Canonical(params.RelPath)
	if !params.Finished {
		if err := params.Queries.DeleteReadingState(ctx, db.DeleteReadingStateParams{
			UserID:       params.UserID,
			DeviceSerial: params.DeviceSerial,
			RelPath:      relPath,
		}); err != nil {
			return SetFinishedResult{}, err
		}
		return SetFinishedResult{}, params.Queries.DeleteKOReaderSyncState(ctx, db.DeleteKOReaderSyncStateParams{
			UserID:       params.UserID,
			DeviceSerial: params.DeviceSerial,
			RelPath:      relPath,
		})
	}
	if err := checkDeviceName(params.DeviceName); err != nil {
		return SetFinishedResult{}, err
	}
	row, err := params.Queries.MarkReadingFinished(ctx, db.MarkReadingFinishedParams{
		UserID:       params.UserID,
		DeviceSerial: params.DeviceSerial,
		RelPath:      relPath,
		DeviceName:   params.DeviceName,
		Now:          now(),
	})
	if err != nil {
		return SetFinishedResult{}, err
	}
	if err := params.Queries.DeleteKOReaderSyncState(ctx, db.DeleteKOReaderSyncStateParams{
		UserID:       params.UserID,
		DeviceSerial: params.DeviceSerial,
		RelPath:      relPath,
	}); err != nil {
		return SetFinishedResult{}, err
	}
	return SetFinishedResult{State: fromRow(row)}, nil
}

// ListRecent returns an account's started, unfinished books that Keep keeps,
// the most recently read first.
func ListRecent(ctx context.Context, params ListRecentParams) (ListRecentResult, error) {
	limit := params.Limit
	if limit <= 0 || limit > MaxRecent {
		limit = MaxRecent
	}
	rows, err := params.Queries.ListRecentReading(ctx, db.ListRecentReadingParams{UserID: params.UserID, Limit: recentScan})
	if err != nil {
		return ListRecentResult{}, err
	}
	books := []Recent{}
	for _, row := range rows {
		if len(books) == limit {
			break
		}
		ok, err := params.Keep(row.DeviceSerial, row.RelPath)
		if err != nil {
			return ListRecentResult{}, err
		}
		if ok {
			books = append(books, Recent{
				DeviceSerial: row.DeviceSerial,
				RelPath:      row.RelPath,
				Name:         path.Base(row.RelPath),
				State:        fromRow(row),
			})
		}
	}
	return ListRecentResult{Books: books}, nil
}

// MovePath points every account's state, marks, collection items (#4894) and
// active reading days (#4917), and any correction ([MoveBookEdits]), for a
// moved book, or for every book under a moved folder, at the new path. A state row whose account already has state
// at the destination, or an item whose collection already holds it, is dropped:
// the file it named is gone. Any active reading_days rows already at the
// destination are archived under their last known title first so overwriting a
// book preserves its past seconds and never collides.
func MovePath(ctx context.Context, queries db.Querier, oldSerial, oldPath, newSerial, newPath string) error {
	oldPath, newPath = accessutil.Canonical(oldPath), accessutil.Canonical(newPath)
	if oldPath == "" || newPath == "" || (oldSerial == newSerial && oldPath == newPath) {
		return nil
	}
	if err := queries.MoveReadingState(ctx, db.MoveReadingStateParams{
		OldDeviceSerial: oldSerial, OldRelPath: oldPath,
		NewDeviceSerial: newSerial, NewRelPath: newPath,
	}); err != nil {
		return err
	}
	if err := queries.MoveKOReaderSyncState(ctx, db.MoveKOReaderSyncStateParams{
		OldDeviceSerial: oldSerial, OldRelPath: oldPath,
		NewDeviceSerial: newSerial, NewRelPath: newPath,
	}); err != nil {
		return err
	}
	if err := queries.MoveBookAnnotations(ctx, db.MoveBookAnnotationsParams{
		OldDeviceSerial: oldSerial, OldRelPath: oldPath,
		NewDeviceSerial: newSerial, NewRelPath: newPath,
	}); err != nil {
		return err
	}
	if err := queries.MoveBookCollectionItems(ctx, db.MoveBookCollectionItemsParams{
		OldDeviceSerial: oldSerial, OldRelPath: oldPath,
		NewDeviceSerial: newSerial, NewRelPath: newPath,
	}); err != nil {
		return err
	}
	if err := MoveBookEdits(ctx, queries, oldSerial, oldPath, newSerial, newPath); err != nil {
		return err
	}
	if err := queries.ArchiveReadingDaysUnder(ctx, db.ArchiveReadingDaysUnderParams{
		DeviceSerial: newSerial, RelPath: newPath,
	}); err != nil {
		return err
	}
	if err := queries.MoveReadingDays(ctx, db.MoveReadingDaysParams{
		OldDeviceSerial: oldSerial, OldRelPath: oldPath,
		NewDeviceSerial: newSerial, NewRelPath: newPath,
	}); err != nil {
		return err
	}
	return DeleteUnder(ctx, queries, oldSerial, oldPath)
}

// MoveBookEdits points the corrections to a moved book's details (#5228), or
// to every book under a moved folder, at the new path. A correction describes
// the book rather than an account, so the moved book's replaces whatever was
// stored at the destination, even when it has none of its own.
//
// The trash uses it on its own: a trashed book keeps its correction under its
// path in the trash, so restoring the book brings it back.
func MoveBookEdits(ctx context.Context, queries db.Querier, oldSerial, oldPath, newSerial, newPath string) error {
	oldPath, newPath = accessutil.Canonical(oldPath), accessutil.Canonical(newPath)
	if oldPath == "" || newPath == "" || (oldSerial == newSerial && oldPath == newPath) {
		return nil
	}
	if err := queries.DeleteBookEditsUnder(ctx, db.DeleteBookEditsUnderParams{DeviceSerial: newSerial, RelPath: newPath}); err != nil {
		return err
	}
	return queries.MoveBookEdits(ctx, db.MoveBookEditsParams{
		OldDeviceSerial: oldSerial, OldRelPath: oldPath,
		NewDeviceSerial: newSerial, NewRelPath: newPath,
	})
}

// DeleteUnder drops every account's state, marks and collection items for a
// deleted book, or for every book under a deleted folder, and archives active
// reading_days rows under each book's last known title so past totals never
// shrink (#4917). The device root is never matched. Corrections (#5228) are not
// dropped here: they go into the trash with the book ([MoveBookEdits]), and a
// restore may already have brought them back.
func DeleteUnder(ctx context.Context, queries db.Querier, serial, relPath string) error {
	relPath = accessutil.Canonical(relPath)
	if relPath == "" {
		return nil
	}
	if err := queries.DeleteReadingStateUnder(ctx, db.DeleteReadingStateUnderParams{DeviceSerial: serial, RelPath: relPath}); err != nil {
		return err
	}
	if err := queries.DeleteKOReaderSyncStateUnder(ctx, db.DeleteKOReaderSyncStateUnderParams{DeviceSerial: serial, RelPath: relPath}); err != nil {
		return err
	}
	if err := queries.DeleteBookAnnotationsUnder(ctx, db.DeleteBookAnnotationsUnderParams{DeviceSerial: serial, RelPath: relPath}); err != nil {
		return err
	}
	if err := queries.DeleteBookCollectionItemsUnder(ctx, db.DeleteBookCollectionItemsUnderParams{DeviceSerial: serial, RelPath: relPath}); err != nil {
		return err
	}
	return queries.ArchiveReadingDaysUnder(ctx, db.ArchiveReadingDaysUnderParams{DeviceSerial: serial, RelPath: relPath})
}

func checkDeviceName(name string) error {
	if len(name) > MaxDeviceNameBytes {
		return fmt.Errorf("%w: deviceName is over %d bytes", ErrInvalid, MaxDeviceNameBytes)
	}
	return nil
}

func now() time.Time {
	return time.Now().UTC().Truncate(time.Second)
}

func formatTime(t time.Time) string {
	return t.UTC().Format(time.RFC3339)
}

func fromRow(row db.ReadingState) State {
	state := State{
		Locator:    row.Locator,
		Progress:   row.Progress,
		Finished:   row.Finished,
		DeviceName: row.DeviceName,
		StartedAt:  formatTime(row.StartedAt),
		UpdatedAt:  formatTime(row.UpdatedAt),
	}
	if row.FinishedAt.Valid {
		state.FinishedAt = formatTime(row.FinishedAt.Time)
	}
	return state
}
