// Package audit is the household's audit log (#5416): one append-only row
// for each administrative or cross-account action, kept so the account it
// affected and the admins can see who did what and when. Nothing here edits
// or deletes a row on request; only the retention sweep removes old ones.
//
// The design is docs/design/admin-access-to-accounts.md.
package audit

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"time"
	"unicode/utf8"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/gin-gonic/gin"
)

// The actions an event records. Each is "<what>.<what happened to it>".
const (
	ActionAccountCreated       = "account.created"
	ActionAccountApproved      = "account.approved"
	ActionAccountDenied        = "account.denied"
	ActionAccountPromotedAdmin = "account.promoted_admin"
	ActionAccountDemotedAdmin  = "account.demoted_admin"
	ActionAccountDisabled      = "account.disabled"
	ActionAccountEnabled       = "account.enabled"
	ActionAccountDeleted       = "account.deleted"
	ActionAccountAppsChanged   = "account.apps_changed"
	ActionGroupMemberAdded     = "group.member_added"
	ActionGroupMemberRemoved   = "group.member_removed"

	ActionPasswordChanged    = "auth.password_changed"
	ActionRecoveryCompleted  = "auth.recovery_completed"
	ActionRecoveryKeyRotated = "auth.recovery_key_rotated"

	ActionPathAccessAdminChanged = "path_access.admin_changed"
	ActionShareLinkAdminRevoked  = "share_link.admin_revoked"
)

const (
	// MaxReasonLength is how many characters a reason may have.
	MaxReasonLength = 500
	// CoalesceWindow is how long reads of one folder keep counting into the
	// same event before a new one starts.
	CoalesceWindow = 5 * time.Minute
	// Retention is how long an event is kept.
	Retention = 365 * 24 * time.Hour
	// RetentionKeep is how many of the newest events are kept whatever their
	// age.
	RetentionKeep = 10000
	// MaxPageSize is the most events one List call returns.
	MaxPageSize = 200
)

// ErrActionRequired reports an entry with no action.
var ErrActionRequired = errors.New("audit: action is required")

// ErrReasonTooLong reports a reason over MaxReasonLength characters.
var ErrReasonTooLong = errors.New("audit: reason is too long")

// ErrReadAccounts reports a coalesced read that does not name both accounts.
var ErrReadAccounts = errors.New("audit: a read names the account reading and the account read")

// Account names an account in an event. The zero value is no account: the
// Quark itself as actor, or the whole Quark as target. An ID of zero with a
// username is an account that no longer exists.
type Account struct {
	ID       int64
	Username string
}

// Entry is an action to record.
type Entry struct {
	// Actor is who did it.
	Actor Account
	// Target is the account it was done to.
	Target Account
	// Action is one of the Action constants.
	Action string
	// Scope says what was acted on in a few plain words: a path, or
	// "group:Parents".
	Scope string
	// Reason is a note the actor wrote, at most MaxReasonLength characters.
	Reason string
	// Metadata is structured detail. Never a secret or a token.
	Metadata map[string]any
	// OccurredAt is when it happened. Zero means now.
	OccurredAt time.Time
}

// Event is a recorded action.
type Event struct {
	// ID grows with every event, so it pages a list.
	ID         int64
	OccurredAt time.Time
	Actor      Account
	Target     Account
	Action     string
	Scope      string
	Reason     string
	// Metadata is never nil.
	Metadata map[string]any
}

// Append records an action and returns the event's id.
func Append(ctx context.Context, queries db.Querier, entry Entry) (int64, error) {
	if entry.Action == "" {
		return 0, ErrActionRequired
	}
	if utf8.RuneCountInString(entry.Reason) > MaxReasonLength {
		return 0, ErrReasonTooLong
	}
	metadata := entry.Metadata
	if metadata == nil {
		metadata = map[string]any{}
	}
	encoded, err := json.Marshal(metadata)
	if err != nil {
		return 0, fmt.Errorf("encode audit metadata: %w", err)
	}
	occurredAt := entry.OccurredAt
	if occurredAt.IsZero() {
		occurredAt = time.Now()
	}
	id, err := queries.AppendAuditEvent(ctx, db.AppendAuditEventParams{
		OccurredAt:     occurredAt.UTC(),
		ActorUserID:    nullID(entry.Actor.ID),
		ActorUsername:  entry.Actor.Username,
		TargetUserID:   nullID(entry.Target.ID),
		TargetUsername: entry.Target.Username,
		Action:         entry.Action,
		Scope:          entry.Scope,
		Reason:         entry.Reason,
		MetadataJson:   string(encoded),
	})
	if err != nil {
		return 0, fmt.Errorf("append audit event: %w", err)
	}
	return id, nil
}

// Log records an action that has already happened. It cannot be taken back,
// so an event that cannot be written is logged rather than failing the
// request.
func Log(ctx context.Context, queries db.Querier, entry Entry) {
	if _, err := Append(ctx, queries, entry); err != nil {
		slog.Error("audit: could not record an event", "action", entry.Action, "actor", entry.Actor.Username, "target", entry.Target.Username, "err", err)
	}
}

// AppendRead records that the actor read items things in a folder of the
// target's. Reads of the same folder within CoalesceWindow of the event's
// start count into one event, whose metadata carries itemCount and lastAt, so
// opening a folder of 500 photos is one line and not 500. The entry's Scope is
// the folder.
func AppendRead(ctx context.Context, queries db.Querier, entry Entry, items int64) error {
	if entry.Actor.ID == 0 || entry.Target.ID == 0 {
		return ErrReadAccounts
	}
	now := entry.OccurredAt
	if now.IsZero() {
		now = time.Now()
	}
	now = now.UTC()
	lastAt := now.Format(time.RFC3339)
	_, err := queries.CoalesceAuditRead(ctx, db.CoalesceAuditReadParams{
		Items:        items,
		LastAt:       lastAt,
		ActorUserID:  nullID(entry.Actor.ID),
		TargetUserID: nullID(entry.Target.ID),
		Action:       entry.Action,
		Scope:        entry.Scope,
		Since:        now.Add(-CoalesceWindow),
	})
	if err == nil {
		return nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return fmt.Errorf("coalesce audit read: %w", err)
	}
	metadata := map[string]any{}
	for key, value := range entry.Metadata {
		metadata[key] = value
	}
	metadata["itemCount"] = items
	metadata["lastAt"] = lastAt
	entry.Metadata = metadata
	entry.OccurredAt = now
	_, err = Append(ctx, queries, entry)
	return err
}

// ListParams pages a list of events, newest first.
type ListParams struct {
	// BeforeID is the id of the last event of the page before, or zero for
	// the newest events.
	BeforeID int64
	// Limit is how many events to return, at most MaxPageSize. Zero or less
	// means MaxPageSize.
	Limit int64
	// Account keeps the events this username did or that were done to it,
	// by the name recorded at the time. Empty keeps every account's. Only
	// List reads it.
	Account string
	// Actions keeps the events with one of these actions. Empty keeps them
	// all. Only List reads it.
	Actions []string
}

// ListForAccount returns the events done to one account, newest first and
// never nil. It is what that account may read: nothing about anyone else.
func ListForAccount(ctx context.Context, queries db.Querier, userID int64, params ListParams) ([]Event, error) {
	rows, err := queries.ListAuditEventsForTarget(ctx, db.ListAuditEventsForTargetParams{
		TargetUserID: nullID(userID),
		BeforeID:     params.BeforeID,
		Limit:        pageSize(params.Limit),
	})
	if err != nil {
		return nil, fmt.Errorf("list audit events for account: %w", err)
	}
	events := make([]Event, 0, len(rows))
	for _, row := range rows {
		events = append(events, fromRow(db.ListAuditEventsRow(row)))
	}
	return events, nil
}

// List returns every account's events, newest first and never nil. It is for
// admins.
func List(ctx context.Context, queries db.Querier, params ListParams) ([]Event, error) {
	rows, err := queries.ListAuditEvents(ctx, db.ListAuditEventsParams{
		BeforeID: params.BeforeID,
		Account:  params.Account,
		Actions:  db.MarshalStringList(params.Actions),
		Limit:    pageSize(params.Limit),
	})
	if err != nil {
		return nil, fmt.Errorf("list audit events: %w", err)
	}
	events := make([]Event, 0, len(rows))
	for _, row := range rows {
		events = append(events, fromRow(row))
	}
	return events, nil
}

// Sweep deletes events older than Retention as of now, always keeping the
// newest RetentionKeep, and returns how many it deleted.
func Sweep(ctx context.Context, queries db.Querier, now time.Time) (int64, error) {
	deleted, err := queries.TrimAuditEvents(ctx, db.TrimAuditEventsParams{
		Cutoff: now.UTC().Add(-Retention),
		Keep:   RetentionKeep,
	})
	if err != nil {
		return 0, fmt.Errorf("trim audit events: %w", err)
	}
	return deleted, nil
}

// Caller is the signed-in account a request acts as, for an entry's Actor.
func Caller(c *gin.Context) Account {
	username, _ := ctxutil.Get[string](c, "username")
	return Account{ID: apiutil.OptionalCallerID(c), Username: username}
}

// AccountNamed is the account with a username, for an entry's Target. An
// account that does not exist, or no longer does, keeps the name and has no
// id.
func AccountNamed(ctx context.Context, queries db.Querier, username string) Account {
	user, err := queries.GetUserByUsername(ctx, username)
	if err != nil {
		return Account{Username: username}
	}
	return Account{ID: user.ID, Username: user.Username}
}

// AccountWithID is the account with an id, for an entry's Target. An account
// that does not exist is the zero Account.
func AccountWithID(ctx context.Context, queries db.Querier, userID int64) Account {
	user, err := queries.GetUserByID(ctx, userID)
	if err != nil {
		return Account{}
	}
	return Account{ID: user.ID, Username: user.Username}
}

func nullID(id int64) sql.NullInt64 {
	return sql.NullInt64{Int64: id, Valid: id != 0}
}

func pageSize(limit int64) int64 {
	if limit <= 0 || limit > MaxPageSize {
		return MaxPageSize
	}
	return limit
}

func fromRow(row db.ListAuditEventsRow) Event {
	metadata := map[string]any{}
	// The column is JSONB written by Append, so it always decodes.
	_ = json.Unmarshal([]byte(row.MetadataJson), &metadata)
	return Event{
		ID:         row.ID,
		OccurredAt: row.OccurredAt.UTC(),
		Actor:      Account{ID: row.ActorUserID.Int64, Username: row.ActorUsername},
		Target:     Account{ID: row.TargetUserID.Int64, Username: row.TargetUsername},
		Action:     row.Action,
		Scope:      row.Scope,
		Reason:     row.Reason,
		Metadata:   metadata,
	}
}
