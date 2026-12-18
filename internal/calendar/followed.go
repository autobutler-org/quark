package calendar

// cspell:ignore webcal

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/feeds"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
)

// The rules a followed calendar is held to (#4882).
const (
	// MaxFollowedCalendars is how many calendars one account can follow.
	MaxFollowedCalendars = 20
	// MaxCalendarNameLength bounds a followed calendar's name.
	MaxCalendarNameLength = 200
	// DefaultFollowedRefresh is how often a calendar that names no interval
	// is read again.
	DefaultFollowedRefresh = 6 * time.Hour
	// MinFollowedRefresh and MaxFollowedRefresh bound the interval a calendar
	// asks for.
	MinFollowedRefresh = time.Hour
	MaxFollowedRefresh = 24 * time.Hour
	// followedRetryBase is the first wait after a failed read; it doubles
	// with each failure in a row, up to MaxFollowedRefresh.
	followedRetryBase = 15 * time.Minute
	// followedFetchTimeout bounds one read, the body included: a calendar
	// can be the whole 8 MiB.
	followedFetchTimeout = time.Minute
	// maxExternalUIDLength is the longest event id stored as it is; a longer
	// one is stored as its hash.
	maxExternalUIDLength = 512
)

// Errors a followed calendar answers with. None repeats the address, which
// may carry a secret.
var (
	// ErrFollowedNotFound reports a followed calendar id that does not exist.
	ErrFollowedNotFound error = serverutil.NewHttpError(http.StatusNotFound, "calendar not found")
	// ErrFollowLimit refuses a follow past MaxFollowedCalendars.
	ErrFollowLimit error = serverutil.NewHttpError(http.StatusConflict, fmt.Sprintf("you can follow at most %d calendars", MaxFollowedCalendars))
	// ErrAlreadyFollowed refuses a second follow of the same address.
	ErrAlreadyFollowed error = serverutil.NewHttpError(http.StatusConflict, "that calendar is already followed")
	// ErrNotACalendar reports an address whose document is not an iCalendar.
	ErrNotACalendar error = serverutil.NewHttpError(http.StatusBadRequest, "that address is not a calendar")
	// ErrCalendarTooLarge reports a calendar over the import's 8 MiB.
	ErrCalendarTooLarge error = serverutil.NewHttpError(http.StatusBadRequest, "the calendar is larger than 8 MiB")
	// ErrCalendarUnreachable reports a calendar that could not be read.
	ErrCalendarUnreachable error = serverutil.NewHttpError(http.StatusBadRequest, "could not read that calendar")
	// ErrInvalidCalendarName reports a name that is too long or holds a
	// control character.
	ErrInvalidCalendarName error = serverutil.NewHttpError(http.StatusBadRequest, fmt.Sprintf("the name can be at most %d characters, with no control characters", MaxCalendarNameLength))
	// ErrInvalidCalendarColor reports a color outside the app's palette.
	ErrInvalidCalendarColor error = serverutil.NewHttpError(http.StatusBadRequest, fmt.Sprintf("the color must be between 0 and %d", ColorCount-1))
)

// FollowedCalendar is a calendar read from an outside address.
type FollowedCalendar struct {
	ID         int64
	Name       string
	URL        string
	ColorIndex int
	// AddedBy is the account that followed it, 0 once that account is gone.
	AddedBy     int64
	AddedByName string
	// LastFetchedAt is the last good read, nil before the first.
	LastFetchedAt *time.Time
	// LastError is why the last read failed, empty after a good one.
	LastError string
}

// FollowerConfig wires a Follower. Fetcher, Lookup and Now are nil in
// production; tests set them so nothing touches the network.
type FollowerConfig struct {
	Database *db.DatabaseSqlc
	EventBus *eventbus.Bus
	Fetcher  feeds.Fetcher
	Lookup   feeds.IPLookup
	Now      func() time.Time
}

// Follower adds followed calendars and keeps them current. It reads through
// the feeds fetcher, so an address is held to the rules news feeds are, and
// the server's worker runs SyncDue beside the feed sync.
type Follower struct {
	database *db.DatabaseSqlc
	bus      *eventbus.Bus
	fetcher  feeds.Fetcher
	lookup   feeds.IPLookup
	now      func() time.Time
}

// NewFollower returns a Follower for cfg.
func NewFollower(cfg FollowerConfig) *Follower {
	f := &Follower{database: cfg.Database, bus: cfg.EventBus, fetcher: cfg.Fetcher, lookup: cfg.Lookup, now: cfg.Now}
	if f.fetcher == nil {
		f.fetcher = feeds.NewFetcher(cfg.Lookup, followedFetchTimeout)
	}
	if f.now == nil {
		f.now = time.Now
	}
	return f
}

// Follow reads the calendar at rawURL and, when it is one, stores it with its
// events for account userID. An empty name takes the calendar's own, or the
// address's host. webcal:// is read as https://.
func (f *Follower) Follow(ctx context.Context, userID int64, name, rawURL string, colorIndex int) (FollowedCalendar, error) {
	name, err := checkCalendarLabel(name, colorIndex)
	if err != nil {
		return FollowedCalendar{}, err
	}
	address, err := feeds.CheckAddress(ctx, webcalToHTTPS(rawURL), f.lookup)
	if err != nil {
		return FollowedCalendar{}, err
	}
	q := f.database.Queries
	if count, err := q.CountFollowedCalendarsByUser(ctx, sql.NullInt64{Int64: userID, Valid: userID != 0}); err != nil {
		return FollowedCalendar{}, err
	} else if count >= MaxFollowedCalendars {
		return FollowedCalendar{}, ErrFollowLimit
	}
	read, err := f.read(ctx, address.String(), "", "")
	if err != nil {
		return FollowedCalendar{}, err
	}
	if name == "" {
		// The calendar's own name is the file's to choose: cut it to fit.
		name = truncateRunes(strings.TrimSpace(strings.Map(func(r rune) rune {
			if unicode.IsControl(r) {
				return -1
			}
			return r
		}, read.calendar.name)), MaxCalendarNameLength)
	}
	if name == "" {
		name = address.Hostname()
	}

	now := f.now().UTC()
	var id int64
	err = db.InTx(ctx, f.database.Db, func(q db.Querier) error {
		row, err := q.CreateFollowedCalendar(ctx, db.CreateFollowedCalendarParams{
			Name:       name,
			Url:        address.String(),
			AddedBy:    sql.NullInt64{Int64: userID, Valid: userID != 0},
			ColorIndex: int64(colorIndex),
		})
		if err != nil {
			return err
		}
		id = row.ID
		if _, err := applyFollowedEvents(ctx, q, row.ID, colorIndex, read.calendar.events); err != nil {
			return err
		}
		return q.RecordFollowedCalendarSuccess(ctx, successParams(row.ID, read, now, refreshInterval(read.calendar.refresh)))
	})
	if sqlutil.IsUniqueConstraintErr(err) {
		return FollowedCalendar{}, ErrAlreadyFollowed
	}
	if err != nil {
		return FollowedCalendar{}, err
	}
	f.publish()
	return GetFollowedCalendar(ctx, q, id)
}

// GetFollowedCalendar reads one followed calendar; a missing one is
// ErrFollowedNotFound.
func GetFollowedCalendar(ctx context.Context, q db.Querier, id int64) (FollowedCalendar, error) {
	row, err := q.GetFollowedCalendar(ctx, id)
	if errors.Is(err, sql.ErrNoRows) {
		return FollowedCalendar{}, ErrFollowedNotFound
	}
	if err != nil {
		return FollowedCalendar{}, err
	}
	return toFollowed(row.Calendar, row.AddedByName), nil
}

// ListFollowedCalendars lists every followed calendar, by name.
func ListFollowedCalendars(ctx context.Context, q db.Querier) ([]FollowedCalendar, error) {
	rows, err := q.ListFollowedCalendars(ctx)
	if err != nil {
		return nil, err
	}
	out := make([]FollowedCalendar, len(rows))
	for i, row := range rows {
		out[i] = toFollowed(row.Calendar, row.AddedByName)
	}
	return out, nil
}

// UpdateFollowed renames or recolors a followed calendar; a nil field keeps
// its value. A recolor repaints the calendar's events.
func (f *Follower) UpdateFollowed(ctx context.Context, id int64, name *string, colorIndex *int) (FollowedCalendar, error) {
	current, err := GetFollowedCalendar(ctx, f.database.Queries, id)
	if err != nil {
		return FollowedCalendar{}, err
	}
	newName, newColor := current.Name, current.ColorIndex
	if colorIndex != nil {
		newColor = *colorIndex
	}
	if name != nil {
		newName = *name
	}
	newName, err = checkCalendarLabel(newName, newColor)
	if err != nil {
		return FollowedCalendar{}, err
	}
	if newName == "" {
		return FollowedCalendar{}, ErrInvalidCalendarName
	}
	err = db.InTx(ctx, f.database.Db, func(q db.Querier) error {
		if _, err := q.UpdateFollowedCalendar(ctx, db.UpdateFollowedCalendarParams{ID: id, Name: newName, ColorIndex: int64(newColor)}); err != nil {
			return err
		}
		if newColor == current.ColorIndex {
			return nil
		}
		return q.SetCalendarEventsColor(ctx, db.SetCalendarEventsColorParams{CalendarID: id, ColorIndex: sql.NullInt64{Int64: int64(newColor), Valid: true}})
	})
	if errors.Is(err, sql.ErrNoRows) {
		return FollowedCalendar{}, ErrFollowedNotFound
	}
	if err != nil {
		return FollowedCalendar{}, err
	}
	f.publish()
	return GetFollowedCalendar(ctx, f.database.Queries, id)
}

// Unfollow removes a followed calendar and its events.
func (f *Follower) Unfollow(ctx context.Context, id int64) error {
	n, err := f.database.Queries.DeleteFollowedCalendar(ctx, id)
	if err != nil {
		return err
	}
	if n == 0 {
		return ErrFollowedNotFound
	}
	f.publish()
	return nil
}

// SyncSummary counts what one SyncDue did.
type SyncSummary struct {
	Read    int
	Changed int
	Failed  int
}

// SyncDue reads every followed calendar whose time has come, one after
// another, and stops early when ctx ends.
func (f *Follower) SyncDue(ctx context.Context) (SyncSummary, error) {
	var summary SyncSummary
	rows, err := f.database.Queries.ListDueFollowedCalendars(ctx, sql.NullTime{Time: f.now().UTC(), Valid: true})
	if err != nil {
		return summary, err
	}
	for _, row := range rows {
		if ctx.Err() != nil {
			return summary, ctx.Err()
		}
		changed, err := f.Refresh(ctx, row)
		summary.Read++
		switch {
		case err != nil:
			summary.Failed++
		case changed:
			summary.Changed++
		}
	}
	return summary, nil
}

// Refresh reads one followed calendar with the conditional headers its
// server gave, and adds, updates and removes its events to match, in one
// transaction. A failed read keeps the last good events and records why. It
// publishes calendar_changed when anything a client shows changed, and
// reports whether the events did.
func (f *Follower) Refresh(ctx context.Context, row db.Calendar) (bool, error) {
	now := f.now().UTC()
	read, err := f.read(ctx, row.Url, row.Etag, row.LastModified)
	if err != nil {
		if ctx.Err() != nil {
			return false, ctx.Err()
		}
		failures := row.ConsecutiveFailures + 1
		if recErr := f.database.Queries.RecordFollowedCalendarFailure(ctx, db.RecordFollowedCalendarFailureParams{
			ID:                  row.ID,
			LastError:           err.Error(),
			ConsecutiveFailures: failures,
			NextFetchAt:         sql.NullTime{Time: now.Add(retryDelay(failures)), Valid: true},
		}); recErr != nil {
			return false, recErr
		}
		if row.LastError != err.Error() {
			f.publish()
		}
		return false, err
	}

	var counts applyCounts
	err = db.InTx(ctx, f.database.Db, func(q db.Querier) error {
		interval := keptInterval(row)
		if !read.notModified {
			var err error
			if counts, err = applyFollowedEvents(ctx, q, row.ID, int(row.ColorIndex), read.calendar.events); err != nil {
				return err
			}
			interval = refreshInterval(read.calendar.refresh)
		}
		if read.etag == "" && read.notModified {
			read.etag = row.Etag
		}
		if read.lastModified == "" && read.notModified {
			read.lastModified = row.LastModified
		}
		return q.RecordFollowedCalendarSuccess(ctx, successParams(row.ID, read, now, interval))
	})
	if err != nil {
		return false, err
	}
	changed := counts.added+counts.updated+counts.removed > 0
	if changed || row.LastError != "" {
		f.publish()
	}
	return changed, nil
}

// followedRead is one read of a followed calendar's address.
type followedRead struct {
	calendar     icalCalendar
	notModified  bool
	etag         string
	lastModified string
}

// read fetches address under the feed rules and parses the body as it
// arrives, capped at maxICalBytes. Every error is one of a fixed set, none
// of which repeats the address.
func (f *Follower) read(ctx context.Context, address, etag, lastModified string) (followedRead, error) {
	u, err := feeds.CheckAddress(ctx, address, f.lookup)
	if err != nil {
		return followedRead{}, err
	}
	resp, err := f.fetcher.Open(ctx, feeds.ConditionalRequest{
		URL:          u,
		ETag:         etag,
		LastModified: lastModified,
		Accept:       "text/calendar, */*;q=0.1",
	})
	if err != nil {
		if ctx.Err() != nil {
			return followedRead{}, ctx.Err()
		}
		return followedRead{}, readError(err, resp.StatusCode)
	}
	if resp.NotModified {
		return followedRead{notModified: true, etag: resp.ETag, lastModified: resp.LastModified}, nil
	}
	defer resp.Body.Close()
	body := &countingReader{r: io.LimitReader(resp.Body, maxICalBytes+1)}
	parsed, err := parseICalCalendar(body)
	switch {
	case body.n > maxICalBytes:
		return followedRead{}, ErrCalendarTooLarge
	case errors.Is(err, ErrInvalidICal):
		return followedRead{}, ErrNotACalendar
	case err != nil:
		if ctx.Err() != nil {
			return followedRead{}, ctx.Err()
		}
		return followedRead{}, ErrCalendarUnreachable
	}
	return followedRead{calendar: parsed, etag: resp.ETag, lastModified: resp.LastModified}, nil
}

// readError maps a fetch failure onto an error that is safe to show and to
// store: the address rules' own sentinels, the status the server answered,
// or ErrCalendarUnreachable.
func readError(err error, status int) error {
	for _, known := range []error{feeds.ErrInvalidURL, feeds.ErrForbiddenAddress, feeds.ErrUnresolved} {
		if errors.Is(err, known) {
			return known
		}
	}
	if status != 0 {
		return serverutil.NewHttpError(http.StatusBadRequest, fmt.Sprintf("the calendar's server answered HTTP %d", status))
	}
	return ErrCalendarUnreachable
}

// countingReader counts the bytes read through it.
type countingReader struct {
	r io.Reader
	n int64
}

func (c *countingReader) Read(p []byte) (int, error) {
	n, err := c.r.Read(p)
	c.n += int64(n)
	return n, err
}

// webcalToHTTPS reads a webcal:// address as https://, which is what every
// calendar app does with one.
func webcalToHTTPS(raw string) string {
	raw = strings.TrimSpace(raw)
	if len(raw) >= len("webcal://") && strings.EqualFold(raw[:len("webcal://")], "webcal://") {
		return "https://" + raw[len("webcal://"):]
	}
	return raw
}

// checkCalendarLabel trims name and holds it and colorIndex to the rules. An
// empty name is allowed here; the caller decides what stands in for it.
func checkCalendarLabel(name string, colorIndex int) (string, error) {
	name = strings.TrimSpace(name)
	if colorIndex < 0 || colorIndex >= ColorCount {
		return "", ErrInvalidCalendarColor
	}
	if utf8.RuneCountInString(name) > MaxCalendarNameLength || strings.ContainsFunc(name, unicode.IsControl) {
		return "", ErrInvalidCalendarName
	}
	return name, nil
}

// refreshInterval is how long to wait before reading a calendar again: the
// interval it asks for, held between an hour and a day, or six hours.
func refreshInterval(asked time.Duration) time.Duration {
	if asked <= 0 {
		return DefaultFollowedRefresh
	}
	return min(max(asked, MinFollowedRefresh), MaxFollowedRefresh)
}

// keptInterval is the interval the last good read chose, for an unchanged
// calendar, whose body (and so its asked interval) was not sent again.
func keptInterval(row db.Calendar) time.Duration {
	if !row.LastFetchedAt.Valid || !row.NextFetchAt.Valid || row.ConsecutiveFailures > 0 {
		return DefaultFollowedRefresh
	}
	return refreshInterval(row.NextFetchAt.Time.Sub(row.LastFetchedAt.Time))
}

// retryDelay is the wait after failures failed reads in a row.
func retryDelay(failures int64) time.Duration {
	delay := followedRetryBase
	for i := int64(1); i < failures && delay < MaxFollowedRefresh; i++ {
		delay *= 2
	}
	return min(delay, MaxFollowedRefresh)
}

func successParams(id int64, read followedRead, now time.Time, interval time.Duration) db.RecordFollowedCalendarSuccessParams {
	return db.RecordFollowedCalendarSuccessParams{
		ID:            id,
		Etag:          read.etag,
		LastModified:  read.lastModified,
		LastFetchedAt: sql.NullTime{Time: now, Valid: true},
		NextFetchAt:   sql.NullTime{Time: now.Add(interval), Valid: true},
	}
}

func toFollowed(row db.Calendar, addedByName string) FollowedCalendar {
	var fetched *time.Time
	if row.LastFetchedAt.Valid {
		t := row.LastFetchedAt.Time
		fetched = &t
	}
	return FollowedCalendar{
		ID:            row.ID,
		Name:          row.Name,
		URL:           row.Url,
		ColorIndex:    int(row.ColorIndex),
		AddedBy:       row.AddedBy.Int64,
		AddedByName:   addedByName,
		LastFetchedAt: fetched,
		LastError:     row.LastError,
	}
}

func (f *Follower) publish() {
	if f.bus != nil {
		f.bus.Publish(eventbus.Event{Kind: eventbus.EventCalendarChanged, Data: int64(0)})
	}
}

// applyCounts is what a refresh did to a calendar's events.
type applyCounts struct {
	added, updated, removed int
}

// applyFollowedEvents makes calendarID's events match events, matching each
// by its own id: a new one is added, a changed one updated in place, and one
// the file no longer has removed. Events the presets cannot express or that
// break an event rule are left out, as an import leaves them out. Reminders
// are ignored, and every event takes the calendar's color.
func applyFollowedEvents(ctx context.Context, q db.Querier, calendarID int64, colorIndex int, events []icalEvent) (applyCounts, error) {
	var counts applyCounts
	rows, err := q.ListCalendarEvents(ctx, db.ListCalendarEventsParams{CalendarID: calendarID})
	if err != nil {
		return counts, err
	}
	existing := make(map[string]db.CalendarEvent, len(rows))
	for _, row := range rows {
		existing[row.CalendarEvent.ExternalUid] = row.CalendarEvent
	}
	seen := make(map[string]bool, len(events))
	for _, event := range events {
		if event.skip != "" {
			continue
		}
		input := event.input
		input.ReminderMinutes = nil
		input.ColorIndex = &colorIndex
		input, err := validate(input)
		if err != nil {
			continue
		}
		key := externalUID(event, input)
		if seen[key] {
			continue
		}
		seen[key] = true
		want := createParams(calendarID, input)
		want.ExternalUid = key
		old, ok := existing[key]
		switch {
		case !ok:
			if _, err := q.CreateCalendarEvent(ctx, want); err != nil {
				return counts, err
			}
			counts.added++
		case !sameStoredEvent(old, want):
			if _, err := q.UpdateCalendarEvent(ctx, updateParams(old.ID, input)); err != nil {
				return counts, err
			}
			counts.updated++
		}
	}
	for key, old := range existing {
		if seen[key] {
			continue
		}
		if _, err := q.DeleteCalendarEvent(ctx, db.DeleteCalendarEventParams{ID: old.ID}); err != nil {
			return counts, err
		}
		counts.removed++
	}
	return counts, nil
}

// externalUID is the key an event is matched by on the next refresh: its UID,
// plus the occurrence it changes for a modified occurrence. An event with no
// UID is keyed by its content, and a very long UID by its hash.
func externalUID(event icalEvent, input EventInput) string {
	uid := strings.TrimSpace(event.uid)
	if uid == "" {
		return "hash:" + sha256Hex(fmt.Sprintf("%s\n%s\n%s\n%t", input.Title, formatTime(input.Start), formatTime(input.End), input.AllDay))
	}
	if event.recurrenceID != nil {
		uid += "|" + formatTime(*event.recurrenceID)
	}
	if len(uid) > maxExternalUIDLength || !utf8.ValidString(uid) {
		return "hash:" + sha256Hex(uid)
	}
	return uid
}

func sha256Hex(s string) string {
	sum := sha256.Sum256([]byte(s))
	return hex.EncodeToString(sum[:])
}

// sameStoredEvent reports whether row already holds want's fields.
func sameStoredEvent(row db.CalendarEvent, want db.CreateCalendarEventParams) bool {
	return row.Title == want.Title &&
		row.Notes == want.Notes &&
		row.Location == want.Location &&
		row.StartsAt == want.StartsAt &&
		row.EndsAt == want.EndsAt &&
		row.AllDay == want.AllDay &&
		row.TimeZone == want.TimeZone &&
		row.Repeat == want.Repeat &&
		row.RepeatInterval == want.RepeatInterval &&
		row.RepeatWeekdays == want.RepeatWeekdays &&
		row.RepeatMonthlyBy == want.RepeatMonthlyBy &&
		row.RepeatUntil == want.RepeatUntil &&
		row.ReminderMinutes == want.ReminderMinutes &&
		row.ColorIndex == want.ColorIndex &&
		row.ExcludedStarts == want.ExcludedStarts &&
		row.Kind == want.Kind
}
