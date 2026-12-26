package chat

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"log"
	"net/http"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

// Auto-delete (#4361): a channel or direct message may keep its messages for
// a set number of days, after which the hourly sweep deletes them for
// everyone through the same path as a delete by hand.
const (
	// MinRetentionDays is the shortest auto-delete period.
	MinRetentionDays = 1
	// MaxRetentionDays is the longest, about ten years.
	MaxRetentionDays = 3650
	// DefaultPurgeBatchSize is how many messages the sweep deletes in one
	// channel before reading the next batch, so years of history never turn
	// into one long read on a small device.
	DefaultPurgeBatchSize = 100
	// ChannelEventRetentionDays bounds how long system events in
	// chat_channel_events are kept before the sweep deletes them (#3555, #5552).
	ChannelEventRetentionDays = 90
)

// ErrInvalidRetention reports an auto-delete period that is neither 0 (off)
// nor MinRetentionDays to MaxRetentionDays.
var ErrInvalidRetention error = serverutil.NewHttpError(http.StatusBadRequest,
	fmt.Sprintf("auto-delete is off (0) or %d to %d days", MinRetentionDays, MaxRetentionDays))

// retentionEventPayload is a retention_set event's payload: the new period,
// 0 for forever.
type retentionEventPayload struct {
	Days int64 `json:"days"`
}

// SetRetentionParams sets how long a channel keeps its messages.
type SetRetentionParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_channel_changed. Nil skips it.
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	ChannelID int64
	// Days is the new period, MinRetentionDays to MaxRetentionDays, or 0 to
	// keep messages forever.
	Days int64
}

// SetRetentionResult is the channel as it now stands and the retention_set
// event the change recorded, for the caller's client to sign. Event is nil
// when Days was already the period, which records nothing.
type SetRetentionResult struct {
	Channel Channel       `json:"channel"`
	Event   *ChannelEvent `json:"event,omitempty"`
}

// SetRetention sets a channel's auto-delete period and records the change as
// a retention_set system line, for a holder of manage_channel or an admin, as
// a rename is. A direct message has no managers, so either of its members may
// set it, and nobody else, admins included. A period outside 0 and
// MinRetentionDays to MaxRetentionDays is ErrInvalidRetention. The other
// access errors are UpdateChannel's. The sweep, PurgeExpiredMessages, does
// the deleting; nothing goes here.
func SetRetention(params SetRetentionParams) (SetRetentionResult, error) {
	if params.Database == nil {
		return SetRetentionResult{}, accessutil.ErrNoDatabase
	}
	if params.Days != 0 && (params.Days < MinRetentionDays || params.Days > MaxRetentionDays) {
		return SetRetentionResult{}, ErrInvalidRetention
	}
	queries := params.Database.Queries
	// A direct message needs only membership; anything else manage_channel.
	current, perms, err := authorize(params.Ctx, queries, params.Principal, params.ChannelID, 0)
	if err == nil && current.Kind != KindDirect {
		current, perms, err = authorize(params.Ctx, queries, params.Principal, params.ChannelID, PermManageChannel)
	}
	if err != nil {
		return SetRetentionResult{}, err
	}
	p, err := loadPseudonyms(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return SetRetentionResult{}, err
	}
	row := current
	var event *ChannelEvent
	if current.RetentionDays.Int64 != params.Days {
		err = db.InTx(params.Ctx, params.Database.Db, func(q db.Querier) error {
			var err error
			row, err = q.SetChatChannelRetention(params.Ctx, db.SetChatChannelRetentionParams{
				ID:            params.ChannelID,
				RetentionDays: sql.NullInt64{Int64: params.Days, Valid: params.Days != 0},
			})
			if err != nil {
				return err
			}
			recorded, err := recordEvent(params.Ctx, q, params.ChannelID, EventRetentionSet, params.Principal.UserID,
				retentionEventPayload{Days: params.Days})
			event = &recorded
			return err
		})
		if err != nil {
			return SetRetentionResult{}, err
		}
		audience, err := memberIDs(params.Ctx, queries, params.ChannelID)
		if err != nil {
			return SetRetentionResult{}, err
		}
		publish(params.EventBus, params.ChannelID, audience)
		event.ActorID = p.id(event.ActorID)
	}
	private, err := isPrivate(params.Ctx, queries, row.ID)
	if err != nil {
		return SetRetentionResult{}, err
	}
	channel := channelFromRow(row, perms, private)
	if channel.Kind == KindDirect {
		if channel.Members, err = directMembers(params.Ctx, queries, channel.ID); err != nil {
			return SetRetentionResult{}, err
		}
	}
	if err := viewChannel(params.Ctx, queries, params.Principal, &channel); err != nil {
		return SetRetentionResult{}, err
	}
	return SetRetentionResult{Channel: channel, Event: event}, p.done()
}

// PurgeExpiredMessagesParams runs one auto-delete sweep.
type PurgeExpiredMessagesParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_message_deleted for every message. Nil skips it.
	EventBus *eventbus.Bus
	// DataDir is the Quark's data directory (storageutil.GetDataDir). Empty
	// leaves attachment files, as DeleteMessage does.
	DataDir string
	// Now is the sweep's clock; nil is time.Now.
	Now func() time.Time
	// BatchSize is how many messages are read and deleted at a time in one
	// channel; 0 is DefaultPurgeBatchSize.
	BatchSize int
}

// PurgeExpiredMessagesResult counts what one sweep did.
type PurgeExpiredMessagesResult struct {
	// Deleted is how many messages became tombstones.
	Deleted int
	// DeletedNotices is how many expired local system notices were pruned.
	DeletedNotices int
	// DeletedEvents is how many channel events older than
	// ChannelEventRetentionDays were trimmed (#5552).
	DeletedEvents int
	// FailedChannels is how many channels stopped early on an error, which
	// was logged; the next sweep tries them again.
	FailedChannels int
}

// PurgeExpiredMessages deletes, in every channel and direct message with
// auto-delete on, each live message sent longer ago than its period
// (#4361). Age counts from when a message was sent, so an edit never
// extends it. Each goes through the same path as a delete by hand: its
// ciphertext is wiped, its attachments, reactions and poll go, and
// chat_message_deleted reaches every open client. A tombstone is never
// touched again, and a channel with auto-delete off is never read. Messages
// are deleted in batches of BatchSize. A failure in one channel is logged and
// the sweep goes on to the next; only failing to list the channels is
// returned.
func PurgeExpiredMessages(params PurgeExpiredMessagesParams) (PurgeExpiredMessagesResult, error) {
	var result PurgeExpiredMessagesResult
	if params.Database == nil {
		return result, accessutil.ErrNoDatabase
	}
	now := time.Now
	if params.Now != nil {
		now = params.Now
	}
	batch := params.BatchSize
	if batch <= 0 {
		batch = DefaultPurgeBatchSize
	}
	channels, err := params.Database.Queries.ListChatChannelRetentions(params.Ctx)
	if err != nil {
		return result, err
	}
	for _, channel := range channels {
		if err := params.Ctx.Err(); err != nil {
			return result, err
		}
		cutoff := now().Add(-time.Duration(channel.RetentionDays) * 24 * time.Hour)
		deleted, err := purgeChannel(params, channel.ID, cutoff, batch)
		result.Deleted += deleted
		if err != nil {
			result.FailedChannels++
			log.Printf("[chat] auto-delete in channel %d stopped after %d message(s): %v", channel.ID, deleted, err)
			continue
		}
		prunedNotices, err := params.Database.Queries.DeleteChannelSystemNoticesOlderThan(params.Ctx, db.DeleteChannelSystemNoticesOlderThanParams{
			ChannelID: channel.ID,
			Cutoff:    cutoff,
		})
		result.DeletedNotices += int(prunedNotices)
		if err != nil {
			result.FailedChannels++
			log.Printf("[chat] auto-delete system notices in channel %d failed: %v", channel.ID, err)
		}
	}
	noticeCutoff := now().Add(-time.Duration(DefaultSystemNoticeRetentionDays) * 24 * time.Hour)
	prunedGlobal, err := params.Database.Queries.DeleteChatSystemNoticesOlderThan(params.Ctx, noticeCutoff)
	result.DeletedNotices += int(prunedGlobal)
	if err != nil {
		log.Printf("[chat] global system notice retention sweep failed: %v", err)
	}
	if err := params.Ctx.Err(); err != nil {
		return result, err
	}
	eventCutoff := now().Add(-ChannelEventRetentionDays * 24 * time.Hour)
	deletedEvents, err := params.Database.Queries.DeleteChatChannelEventsOlderThan(params.Ctx, eventCutoff)
	if err != nil {
		return result, err
	}
	result.DeletedEvents = int(deletedEvents)
	return result, nil
}

// purgeChannel deletes channel's live messages sent before cutoff, batch at a
// time, and returns how many it deleted.
func purgeChannel(params PurgeExpiredMessagesParams, channelID int64, cutoff time.Time, batch int) (int, error) {
	deleted := 0
	for {
		ids, err := params.Database.Queries.ListExpiredChatMessageIDs(params.Ctx, db.ListExpiredChatMessageIDsParams{
			ChannelID: channelID, Cutoff: cutoff, MaxRows: int32(batch),
		})
		if err != nil {
			return deleted, err
		}
		for _, id := range ids {
			if _, err := tombstoneMessage(params.Ctx, params.Database, params.EventBus, params.DataDir, id); err != nil {
				if errors.Is(err, sql.ErrNoRows) {
					// Deleted along with its channel since the list was read.
					continue
				}
				return deleted, err
			}
			deleted++
		}
		if len(ids) < batch {
			return deleted, nil
		}
	}
}
