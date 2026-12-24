package calendar

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// MaxClientUIDLength bounds the optional clientUid sent on POST /calendar/events
// for idempotent offline retries (#4890).
const MaxClientUIDLength = 255

// syncCursorVersion is the current wire format version encoded in opaque
// GET /calendar/sync cursors (#4890).
const syncCursorVersion = 1

// ErrSyncConflict reports that an event's syncVersion moved ahead of the
// caller's expectedSyncVersion (#4890).
var ErrSyncConflict = errors.New("event was changed since your last sync")

// ErrInvalidSyncCursor reports a malformed cursor passed to GET /calendar/sync.
var ErrInvalidSyncCursor error = serverutil.NewHttpError(http.StatusBadRequest, "invalid sync cursor")

// SyncConflictError carries the live server Event alongside ErrSyncConflict so
// a syncing client can perform a three-way merge cleanly (#4890).
type SyncConflictError struct {
	Current Event
}

func (e *SyncConflictError) Error() string {
	return ErrSyncConflict.Error()
}

func (e *SyncConflictError) Unwrap() error {
	return ErrSyncConflict
}

// HTTPStatus marks SyncConflictError as a 409 Conflict for serverutil helpers.
func (e *SyncConflictError) HTTPStatus() int {
	return http.StatusConflict
}

// SyncEventsJSON is the response to GET /calendar/sync (#4890).
type SyncEventsJSON struct {
	// Cursor is the opaque sync token to pass on the next sync request.
	Cursor string `json:"cursor"`
	// Reset is true when the supplied cursor was older than the 30-day
	// tombstone window, had a different scope, or could not be continued
	// incrementally; events then holds the full current in-scope set.
	Reset bool `json:"reset"`
	// Events holds every in-scope household event created or changed since
	// the previous cursor (or the full in-scope set on initial sync or reset).
	Events []EventJSON `json:"events"`
	// RemovedIDs lists event IDs deleted, purged, flipped to private by
	// another owner, or moved out of the requested scope since cursor.
	RemovedIDs []int64 `json:"removedIds"`
}

// SyncConflictJSON is the 409 Conflict body returned when expectedSyncVersion
// does not match the event's current syncVersion (#4890).
type SyncConflictJSON struct {
	Error string    `json:"error"`
	Event EventJSON `json:"event"`
}

// syncCursor is the payload encoded inside an opaque GET /calendar/sync cursor.
type syncCursor struct {
	Version int    `json:"v"`
	Seq     int64  `json:"seq"`
	Scope   string `json:"s"`
	Issued  int64  `json:"t"`
}

// SyncEventsParams reads either the initial in-scope household events or the
// incremental delta since Cursor for CallerID (#4890).
type SyncEventsParams struct {
	// Database, when provided, runs the sync queries inside a single
	// REPEATABLE READ READ ONLY transaction so watermark, events, and
	// tombstones share one consistent snapshot.
	Database *db.DatabaseSqlc
	// Queries is used directly when Database is nil (for unit tests).
	Queries         db.Querier
	CallerID        int64
	Cursor          string
	IncludeEveryone bool
	IncludePrivate  bool
	// Now overrides time.Now for tests; nil uses time.Now.
	Now func() time.Time
}

// SyncEventsResult carries the delta or full snapshot for GET /calendar/sync.
type SyncEventsResult struct {
	Cursor     string
	Reset      bool
	Events     []Event
	RemovedIDs []int64
}

// SyncEvents computes a full or incremental phone-calendar sync response for
// CallerID over the household calendar (never followed calendars) (#4890).
func SyncEvents(ctx context.Context, params SyncEventsParams) (SyncEventsResult, error) {
	nowFn := params.Now
	if nowFn == nil {
		nowFn = time.Now
	}
	now := nowFn().UTC()

	var parsed syncCursor
	hasCursor := params.Cursor != ""
	if hasCursor {
		var err error
		parsed, err = decodeSyncCursor(params.Cursor)
		if err != nil {
			return SyncEventsResult{}, err
		}
	}

	run := func(q db.Querier) (SyncEventsResult, error) {
		return syncEventsSnapshot(ctx, q, params.CallerID, hasCursor, parsed, params.IncludeEveryone, params.IncludePrivate, now)
	}

	if params.Database != nil && params.Database.Db != nil {
		tx, err := params.Database.Db.BeginTx(ctx, &sql.TxOptions{
			Isolation: sql.LevelRepeatableRead,
			ReadOnly:  true,
		})
		if err != nil {
			return SyncEventsResult{}, err
		}
		defer func() { _ = tx.Rollback() }()
		res, err := run(db.New(tx))
		if err != nil {
			return SyncEventsResult{}, err
		}
		if err := tx.Commit(); err != nil {
			return SyncEventsResult{}, err
		}
		return res, nil
	}
	if params.Queries == nil {
		return SyncEventsResult{}, errors.New("calendar sync needs a database")
	}
	return run(params.Queries)
}

func syncEventsSnapshot(
	ctx context.Context,
	q db.Querier,
	callerID int64,
	hasCursor bool,
	parsed syncCursor,
	includeEveryone bool,
	includePrivate bool,
	now time.Time,
) (SyncEventsResult, error) {
	cal, err := q.GetDefaultCalendar(ctx)
	if err != nil {
		return SyncEventsResult{}, err
	}
	watermark, err := q.GetCalendarSyncWatermark(ctx, db.GetCalendarSyncWatermarkParams{
		CalendarID: cal.ID,
		ViewerID:   callerID,
	})
	if err != nil {
		return SyncEventsResult{}, err
	}

	scope := syncScopeHash(callerID, includeEveryone, includePrivate)
	fullSync := !hasCursor
	reset := false
	if hasCursor {
		expired := now.Sub(time.Unix(parsed.Issued, 0).UTC()) >= DeletedRetention
		if parsed.Version != syncCursorVersion || parsed.Scope != scope || expired || parsed.Seq > watermark {
			fullSync = true
			reset = true
		}
	}

	if fullSync {
		rows, err := q.ListCalendarEventsSinceSyncVersion(ctx, db.ListCalendarEventsSinceSyncVersionParams{
			CalendarID:     cal.ID,
			SinceVersion:   0,
			IncludeDeleted: false,
			ViewerID:       callerID,
		})
		if err != nil {
			return SyncEventsResult{}, err
		}
		newSeq := watermark
		events := make([]Event, 0, len(rows))
		for _, row := range rows {
			if row.CalendarEvent.SyncVersion > newSeq {
				newSeq = row.CalendarEvent.SyncVersion
			}
			event, err := fromRow(row.CalendarEvent, row.OwnerName, row.People)
			if err != nil {
				return SyncEventsResult{}, err
			}
			if eventMatchesSyncScope(event, callerID, includeEveryone, includePrivate) {
				events = append(events, event)
			}
		}
		return SyncEventsResult{
			Cursor: encodeSyncCursor(syncCursor{
				Version: syncCursorVersion,
				Seq:     newSeq,
				Scope:   scope,
				Issued:  now.Unix(),
			}),
			Reset:      reset,
			Events:     events,
			RemovedIDs: []int64{},
		}, nil
	}

	rows, err := q.ListCalendarEventsSinceSyncVersion(ctx, db.ListCalendarEventsSinceSyncVersionParams{
		CalendarID:     cal.ID,
		SinceVersion:   parsed.Seq,
		IncludeDeleted: true,
		ViewerID:       callerID,
	})
	if err != nil {
		return SyncEventsResult{}, err
	}
	tombstones, err := q.ListCalendarSyncTombstonesSince(ctx, db.ListCalendarSyncTombstonesSinceParams{
		SinceVersion: parsed.Seq,
		ViewerID:     callerID,
	})
	if err != nil {
		return SyncEventsResult{}, err
	}

	newSeq := max(parsed.Seq, watermark)
	events := make([]Event, 0, len(rows))
	liveInScope := make(map[int64]bool, len(rows))
	removedSet := make(map[int64]bool)

	for _, row := range rows {
		if row.CalendarEvent.SyncVersion > newSeq {
			newSeq = row.CalendarEvent.SyncVersion
		}
		if row.CalendarEvent.DeletedAt.Valid {
			removedSet[row.CalendarEvent.ID] = true
			continue
		}
		event, err := fromRow(row.CalendarEvent, row.OwnerName, row.People)
		if err != nil {
			return SyncEventsResult{}, err
		}
		if eventMatchesSyncScope(event, callerID, includeEveryone, includePrivate) {
			events = append(events, event)
			liveInScope[event.ID] = true
		} else {
			removedSet[event.ID] = true
		}
	}

	for _, ts := range tombstones {
		if ts.SyncVersion > newSeq {
			newSeq = ts.SyncVersion
		}
		if !liveInScope[ts.EventID] {
			removedSet[ts.EventID] = true
		}
	}

	removedIDs := make([]int64, 0, len(removedSet))
	for id := range removedSet {
		if !liveInScope[id] {
			removedIDs = append(removedIDs, id)
		}
	}
	slices.Sort(removedIDs)

	return SyncEventsResult{
		Cursor: encodeSyncCursor(syncCursor{
			Version: syncCursorVersion,
			Seq:     newSeq,
			Scope:   scope,
			Issued:  now.Unix(),
		}),
		Reset:      false,
		Events:     events,
		RemovedIDs: removedIDs,
	}, nil
}

// eventMatchesSyncScope reports whether a live household event belongs in the
// caller's requested phone sync scope (#4890).
func eventMatchesSyncScope(e Event, callerID int64, includeEveryone, includePrivate bool) bool {
	if !e.VisibleTo(callerID) {
		return false
	}
	if e.Private && !includePrivate {
		return false
	}
	if !includeEveryone && !e.IsFor(callerID) {
		return false
	}
	return true
}

func syncScopeHash(callerID int64, includeEveryone, includePrivate bool) string {
	sum := sha256.Sum256([]byte(fmt.Sprintf("v1:%d:%t:%t", callerID, includeEveryone, includePrivate)))
	return hex.EncodeToString(sum[:8])
}

func encodeSyncCursor(c syncCursor) string {
	raw, _ := json.Marshal(c)
	return base64.RawURLEncoding.EncodeToString(raw)
}

func decodeSyncCursor(token string) (syncCursor, error) {
	raw, err := base64.RawURLEncoding.DecodeString(token)
	if err != nil {
		return syncCursor{}, ErrInvalidSyncCursor
	}
	var c syncCursor
	if err := json.Unmarshal(raw, &c); err != nil {
		return syncCursor{}, ErrInvalidSyncCursor
	}
	if c.Version <= 0 {
		return syncCursor{}, ErrInvalidSyncCursor
	}
	if c.Version == syncCursorVersion && (c.Seq < 0 || c.Issued <= 0 || c.Scope == "") {
		return syncCursor{}, ErrInvalidSyncCursor
	}
	return c, nil
}

// validateClientUID normalizes and checks an optional idempotency UID sent on
// POST /calendar/events (#4890).
func validateClientUID(raw string) (string, error) {
	uid := strings.TrimSpace(raw)
	if uid == "" {
		return "", nil
	}
	if utf8.RuneCountInString(uid) > MaxClientUIDLength || len(uid) > MaxClientUIDLength {
		return "", invalid(fmt.Sprintf("clientUid can be at most %d characters", MaxClientUIDLength))
	}
	for _, r := range uid {
		if r < 0x20 || r == 0x7f {
			return "", invalid("clientUid cannot contain control characters")
		}
	}
	return uid, nil
}

// clientExternalUID namespaces a caller's clientUid per account so two
// accounts using the same clientUid never collide or reveal each other's
// private events (#4890).
func clientExternalUID(ownerID int64, clientUID string) string {
	return fmt.Sprintf("client:%d:%s", ownerID, clientUID)
}

func findEventByClientUID(ctx context.Context, q db.Querier, calendarID, callerID int64, clientUID string) (Event, bool, error) {
	row, err := q.GetCalendarEventByExternalUID(ctx, db.GetCalendarEventByExternalUIDParams{
		CalendarID:  calendarID,
		ExternalUid: clientExternalUID(callerID, clientUID),
		ViewerID:    callerID,
	})
	if errors.Is(err, sql.ErrNoRows) {
		return Event{}, false, nil
	}
	if err != nil {
		return Event{}, false, err
	}
	event, err := fromRow(row.CalendarEvent, row.OwnerName, row.People)
	if err != nil {
		return Event{}, false, err
	}
	event.ReadOnly = row.Followed
	return event, true, nil
}

// recordHardDeleteTombstone logs a sync tombstone for a hard-deleted household
// calendar event (such as an iCalendar cancellation) without revealing private
// event IDs to other accounts (#4890).
func recordHardDeleteTombstone(ctx context.Context, q db.Querier, eventID int64, private bool, ownerID int64) error {
	var owner sql.NullInt64
	if private && ownerID != 0 {
		owner = sql.NullInt64{Int64: ownerID, Valid: true}
	}
	return q.RecordCalendarSyncTombstone(ctx, db.RecordCalendarSyncTombstoneParams{
		EventID:            eventID,
		SyncVersion:        0,
		HiddenFromNonOwner: false,
		OwnerID:            owner,
	})
}

func parseOptionalBoolQuery(c *gin.Context, name string) (bool, error) {
	raw := c.Query(name)
	if raw == "" {
		return false, nil
	}
	v, err := strconv.ParseBool(raw)
	if err != nil {
		return false, errors.New(name + " must be true or false")
	}
	return v, nil
}

func (r *router) syncEvents(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	caller, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	includeEveryone, err := parseOptionalBoolQuery(c, "includeEveryone")
	if err != nil {
		return serverutil.BadRequest(err)
	}
	includePrivate, err := parseOptionalBoolQuery(c, "includePrivate")
	if err != nil {
		return serverutil.BadRequest(err)
	}

	result, err := SyncEvents(c.Request.Context(), SyncEventsParams{
		Database:        r.deps.Database,
		CallerID:        caller,
		Cursor:          c.Query("cursor"),
		IncludeEveryone: includeEveryone,
		IncludePrivate:  includePrivate,
	})
	if err != nil {
		return eventError(err)
	}
	colors, err := r.personColors(c)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	events := make([]EventJSON, 0, len(result.Events))
	for _, e := range result.Events {
		events = append(events, toEventJSON(e, caller, colors))
	}
	removed := result.RemovedIDs
	if removed == nil {
		removed = []int64{}
	}
	return serverutil.Ok().WithData(SyncEventsJSON{
		Cursor:     result.Cursor,
		Reset:      result.Reset,
		Events:     events,
		RemovedIDs: removed,
	})
}

func (r *router) syncConflictResponse(c *gin.Context, caller int64, conflict *SyncConflictError) *serverutil.Response {
	colors, err := r.personColors(c)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusConflict).WithData(SyncConflictJSON{
		Error: conflict.Error(),
		Event: toEventJSON(conflict.Current, caller, colors),
	})
}
