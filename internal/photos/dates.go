package photos

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// The actions AdjustDates takes on a capture date (#4174).
const (
	// DateActionSet gives every photo one date: the first photo gets
	// TakenAt, each later one a second more, so a box of scans keeps the
	// order it was chosen in under the Taken sort.
	DateActionSet = "set"
	// DateActionShift moves every photo's date by ShiftSeconds and keeps its
	// time zone, so the gaps between photos stay as they were.
	DateActionShift = "shift"
	// DateActionZone says every photo was taken in OffsetMinutes. The moment
	// stays; the clock time shown moves with the zone, so "from UTC-5 to
	// UTC+1" shows six hours later.
	DateActionZone = "zone"
	// DateActionRevert drops the correction, so the camera's date shows again.
	DateActionRevert = "revert"
	// DateActionRestore puts back each photo's correction, or none, from
	// Previous: what Undo sends.
	DateActionRestore = "restore"
)

// MaxDatePhotos caps the photos one AdjustDates call changes, so one request
// never holds the write transaction for long. A client splits a larger
// selection.
const MaxDatePhotos = 5000

// SkipNoDate is the reason a photo with no capture date at all is skipped by
// a shift or a zone change: there is nothing to move.
const SkipNoDate = "no_date"

// ErrInvalidDateRequest wraps an AdjustDates request that can never succeed:
// an unknown action, no photos or too many, or a field the action needs
// missing or out of range. Handlers answer it 400.
var ErrInvalidDateRequest = errors.New("invalid date request")

// PhotoRef names one photo by device serial and path.
type PhotoRef struct {
	Serial  string `json:"serial"`
	RelPath string `json:"relPath"`
}

// PhotoDate is a capture date: the moment, and the time zone it was taken
// in when known.
type PhotoDate struct {
	// TakenAt is the moment the photo was taken.
	TakenAt time.Time
	// OffsetMinutes is the time zone, minutes east of UTC. Nil when unknown.
	OffsetMinutes *int
}

// PhotoDateEdit is one photo's correction, or nil Edit for none. AdjustDates
// returns these for the photos it changed, as they were before, and takes
// them back under DateActionRestore.
type PhotoDateEdit struct {
	Photo PhotoRef
	Edit  *PhotoDate
}

// SkippedPhoto is a photo AdjustDates left as it was, and why.
type SkippedPhoto struct {
	Photo  PhotoRef
	Reason string
}

// AdjustDatesParams is one change to the capture dates of a set of photos.
// The caller has checked that it may write to every one of them.
type AdjustDatesParams struct {
	// Ctx bounds the file reads and the database writes.
	Ctx context.Context
	// Database holds the corrections; every write lands in one transaction.
	Database *db.DatabaseSqlc
	// Registry reads a photo's EXIF date, the starting point of a shift or a
	// zone change for a photo with no correction yet.
	Registry vfs.Registry
	// UserID is the account making the change, recorded as the edit's
	// updated_by. Zero records none.
	UserID int64
	// Action is one of the DateAction constants.
	Action string
	// Photos are the photos to change. Restore reads Previous instead.
	Photos []PhotoRef
	// TakenAt is the date DateActionSet gives; its zone is the time zone.
	TakenAt time.Time
	// ShiftSeconds is how far DateActionShift moves each date.
	ShiftSeconds int64
	// OffsetMinutes is the time zone DateActionZone sets, minutes east of UTC.
	OffsetMinutes int
	// Previous is what DateActionRestore puts back.
	Previous []PhotoDateEdit
}

// AdjustDatesResult says what AdjustDates changed.
type AdjustDatesResult struct {
	// Changed is how many photos now carry a different date.
	Changed int
	// Skipped are the photos left as they were.
	Skipped []SkippedPhoto
	// Previous is each changed photo's correction before this call, nil for
	// none: sent back as DateActionRestore, it undoes this call exactly.
	Previous []PhotoDateEdit
	// Changes are the changed photos, for the caller's event.
	Changes []PhotoRef
}

// AdjustDates corrects, shifts or reverts the capture date of every photo in
// params.Photos without touching a file (#4174). The correction is stored
// beside the photo's path and wins everywhere a capture date is read
// (TakenDates); the camera's date stays in the file and in photo_hashes, so a
// revert only drops the correction. The writes are all-or-nothing.
func AdjustDates(params AdjustDatesParams) (AdjustDatesResult, error) {
	targets, err := dateTargets(params)
	if err != nil {
		return AdjustDatesResult{}, err
	}
	queries := params.Database.Queries

	result := AdjustDatesResult{Skipped: []SkippedPhoto{}, Previous: []PhotoDateEdit{}, Changes: []PhotoRef{}}
	type write struct {
		photo PhotoRef
		edit  *PhotoDate
	}
	var writes []write
	for i, target := range targets {
		photo := target.Photo
		current, err := DateOverride(params.Ctx, queries, photo.Serial, photo.RelPath)
		if err != nil {
			return AdjustDatesResult{}, err
		}
		var next *PhotoDate
		switch params.Action {
		case DateActionSet:
			_, offset := params.TakenAt.Zone()
			minutes := offset / 60
			next = &PhotoDate{TakenAt: params.TakenAt.Add(time.Duration(i) * time.Second), OffsetMinutes: &minutes}
		case DateActionShift, DateActionZone:
			base := current
			if base == nil {
				if base, err = originalDate(params.Ctx, queries, params.Registry, photo.Serial, photo.RelPath); err != nil {
					return AdjustDatesResult{}, err
				}
			}
			if base == nil {
				result.Skipped = append(result.Skipped, SkippedPhoto{Photo: photo, Reason: SkipNoDate})
				continue
			}
			next = &PhotoDate{TakenAt: base.TakenAt, OffsetMinutes: base.OffsetMinutes}
			if params.Action == DateActionShift {
				next.TakenAt = next.TakenAt.Add(time.Duration(params.ShiftSeconds) * time.Second)
			} else {
				minutes := params.OffsetMinutes
				next.OffsetMinutes = &minutes
			}
		case DateActionRevert:
			if current == nil {
				continue
			}
		case DateActionRestore:
			next = target.Edit
		}
		if sameDate(current, next) {
			continue
		}
		writes = append(writes, write{photo: photo, edit: next})
		result.Previous = append(result.Previous, PhotoDateEdit{Photo: photo, Edit: current})
		result.Changes = append(result.Changes, photo)
	}

	err = db.InTx(params.Ctx, params.Database.Db, func(q db.Querier) error {
		for _, w := range writes {
			if err := saveDateEdit(params.Ctx, q, params.UserID, w.photo, w.edit); err != nil {
				return err
			}
		}
		return nil
	})
	if err != nil {
		return AdjustDatesResult{}, err
	}
	result.Changed = len(writes)
	return result, nil
}

// DateOverride returns a photo's corrected capture date, nil when it has
// none.
func DateOverride(ctx context.Context, q db.Querier, serial, relPath string) (*PhotoDate, error) {
	row, err := q.GetPhotoDateEdit(ctx, db.GetPhotoDateEditParams{
		DeviceSerial: serial, RelPath: accessutil.Canonical(relPath),
	})
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("read corrected date of %q: %w", relPath, err)
	}
	date := &PhotoDate{TakenAt: row.TakenAt.Time.UTC()}
	if row.TakenOffsetMinutes.Valid {
		minutes := int(row.TakenOffsetMinutes.Int64)
		date.OffsetMinutes = &minutes
	}
	return date, nil
}

// originalDate is a photo's capture date before any correction here: the
// date a Takeout import pinned (#4446), whose time zone is unknown, or else
// the one the file itself records, with its zone when the file says. Nil
// when there is neither.
func originalDate(ctx context.Context, q db.Querier, registry vfs.Registry, serial, relPath string) (*PhotoDate, error) {
	pinned, err := q.GetPinnedPhotoTakenAt(ctx, db.GetPinnedPhotoTakenAtParams{
		DeviceSerial: serial, RelPath: accessutil.Canonical(relPath),
	})
	switch {
	case err == nil && pinned.Valid:
		return &PhotoDate{TakenAt: pinned.Time.UTC()}, nil
	case err != nil && !errors.Is(err, sql.ErrNoRows):
		return nil, fmt.Errorf("read the pinned capture date of %q: %w", relPath, err)
	}
	format := ImageFormatFromPath(relPath)
	if format == 0 {
		return nil, nil
	}
	fsys, err := vfs.FilesFS(registry, serial)
	if err != nil {
		return nil, err
	}
	f, err := fsys.Open(ctx, relPath)
	if err != nil {
		return nil, fmt.Errorf("open %q: %w", relPath, err)
	}
	defer f.Close()
	data, err := DecodeExif(f, format)
	if err != nil || data == nil || data.DateTaken == nil {
		// An unreadable header is a photo with no date, as the scan treats it.
		return nil, nil
	}
	return &PhotoDate{TakenAt: *data.DateTaken, OffsetMinutes: data.DateTakenOffset}, nil
}

// FormatPhotoDate writes a capture date as RFC 3339 in the zone it was taken
// in, or in UTC when that is unknown.
func FormatPhotoDate(d PhotoDate) string {
	if d.OffsetMinutes == nil {
		return d.TakenAt.UTC().Format(time.RFC3339)
	}
	return d.TakenAt.In(time.FixedZone("", *d.OffsetMinutes*60)).Format(time.RFC3339)
}

// ParseOffset reads a time zone offset written "+05:30", "-04:00", "+0100"
// or "Z", as minutes east of UTC. Anything else, or an offset beyond ±14
// hours, is nil.
func ParseOffset(s string) *int {
	s = strings.TrimSpace(s)
	if s == "Z" {
		zero := 0
		return &zero
	}
	if len(s) < 3 || (s[0] != '+' && s[0] != '-') {
		return nil
	}
	digits := strings.ReplaceAll(s[1:], ":", "")
	if len(digits) != 4 && len(digits) != 2 {
		return nil
	}
	hours, err := strconv.Atoi(digits[:2])
	if err != nil {
		return nil
	}
	mins := 0
	if len(digits) == 4 {
		if mins, err = strconv.Atoi(digits[2:]); err != nil || mins >= 60 {
			return nil
		}
	}
	total := hours*60 + mins
	if total > maxOffsetMinutes {
		return nil
	}
	if s[0] == '-' {
		total = -total
	}
	return &total
}

// maxOffsetMinutes bounds a time zone: the real ones run from UTC-12 to
// UTC+14.
const maxOffsetMinutes = 14 * 60

// dateTargets checks params and lists the photos it changes, each once, in
// the order given, with the correction restore puts back.
func dateTargets(params AdjustDatesParams) ([]PhotoDateEdit, error) {
	invalid := func(format string, args ...any) error {
		return fmt.Errorf("%w: %s", ErrInvalidDateRequest, fmt.Sprintf(format, args...))
	}
	var targets []PhotoDateEdit
	if params.Action == DateActionRestore {
		for _, p := range params.Previous {
			if p.Edit != nil && p.Edit.OffsetMinutes != nil && !validOffset(*p.Edit.OffsetMinutes) {
				return nil, invalid("offset out of range for %q", p.Photo.RelPath)
			}
			targets = append(targets, p)
		}
	} else {
		for _, p := range params.Photos {
			targets = append(targets, PhotoDateEdit{Photo: p})
		}
	}
	switch params.Action {
	case DateActionSet:
		if params.TakenAt.IsZero() {
			return nil, invalid("takenAt is required")
		}
		if _, offset := params.TakenAt.Zone(); offset%60 != 0 || !validOffset(offset/60) {
			return nil, invalid("takenAt's time zone is out of range")
		}
	case DateActionShift:
		if params.ShiftSeconds == 0 {
			return nil, invalid("shiftSeconds is required")
		}
	case DateActionZone:
		if !validOffset(params.OffsetMinutes) {
			return nil, invalid("offsetMinutes is out of range")
		}
	case DateActionRevert, DateActionRestore:
	default:
		return nil, invalid("unknown action %q", params.Action)
	}
	if len(targets) == 0 {
		return nil, invalid("no photos")
	}
	if len(targets) > MaxDatePhotos {
		return nil, invalid("more than %d photos", MaxDatePhotos)
	}
	seen := make(map[DuplicatePhoto]bool, len(targets))
	unique := targets[:0]
	for _, t := range targets {
		key := DuplicatePhoto{DeviceSerial: t.Photo.Serial, RelPath: accessutil.Canonical(t.Photo.RelPath)}
		if key.RelPath == "" {
			return nil, invalid("a photo has no path")
		}
		if seen[key] {
			continue
		}
		seen[key] = true
		unique = append(unique, t)
	}
	return unique, nil
}

// validOffset reports whether minutes is a time zone some place uses.
func validOffset(minutes int) bool {
	return minutes >= -maxOffsetMinutes && minutes <= maxOffsetMinutes
}

// sameDate reports whether two corrections, either of them nil, say the same.
func sameDate(a, b *PhotoDate) bool {
	if a == nil || b == nil {
		return a == b
	}
	if !a.TakenAt.Truncate(time.Second).Equal(b.TakenAt.Truncate(time.Second)) {
		return false
	}
	if a.OffsetMinutes == nil || b.OffsetMinutes == nil {
		return a.OffsetMinutes == b.OffsetMinutes
	}
	return *a.OffsetMinutes == *b.OffsetMinutes
}

// saveDateEdit stores a photo's correction on its photo_edits row, or
// clears it when edit is nil and deletes the row if no other edit is left.
func saveDateEdit(ctx context.Context, q db.Querier, userID int64, photo PhotoRef, edit *PhotoDate) error {
	relPath := accessutil.Canonical(photo.RelPath)
	updatedBy := sql.NullInt64{Int64: userID, Valid: userID != 0}
	if edit == nil {
		if err := q.RevertPhotoDateEdit(ctx, db.RevertPhotoDateEditParams{
			DeviceSerial: photo.Serial, RelPath: relPath, UpdatedBy: updatedBy,
		}); err != nil {
			return fmt.Errorf("revert the date of %q: %w", relPath, err)
		}
		if err := q.DeleteEmptyPhotoEdit(ctx, db.DeleteEmptyPhotoEditParams{
			DeviceSerial: photo.Serial, RelPath: relPath,
		}); err != nil {
			return fmt.Errorf("revert the date of %q: %w", relPath, err)
		}
		return nil
	}
	offset := sql.NullInt64{}
	if edit.OffsetMinutes != nil {
		offset = sql.NullInt64{Int64: int64(*edit.OffsetMinutes), Valid: true}
	}
	if err := q.SetPhotoDateEdit(ctx, db.SetPhotoDateEditParams{
		DeviceSerial: photo.Serial, RelPath: relPath,
		TakenAt:            sql.NullTime{Time: edit.TakenAt.UTC(), Valid: true},
		TakenOffsetMinutes: offset,
		UpdatedBy:          updatedBy,
	}); err != nil {
		return fmt.Errorf("store the date of %q: %w", relPath, err)
	}
	return nil
}
