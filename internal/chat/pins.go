package chat

import (
	"cmp"
	"context"
	"database/sql"
	"errors"
	"net/http"
	"slices"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

// Pinned messages (#5497) keep a channel's standing facts — Wi-Fi details,
// gate codes, household notes — one tap away for everyone who reads the
// channel. A pin names a message; its ciphertext stays sealed as the author's
// client wrote it, so the Quark stores zero plaintext.

const (
	// MaxPinsPerChannel caps how many live pinned messages one channel may
	// hold at once (#5497).
	MaxPinsPerChannel = 25

	// MaxPinRequestBytes caps a pin request's JSON body.
	MaxPinRequestBytes = 1 << 10
)

// ErrPinLimitReached reports pinning a 26th distinct message in a channel.
var ErrPinLimitReached error = serverutil.NewHttpError(
	http.StatusConflict,
	"This channel already has 25 pinned messages. Unpin one to add another.",
)

// PinnedMessage is one entry of a channel's pin list (#5497): when it was
// pinned, who pinned it, and the sealed message as the channel's members see
// it.
type PinnedMessage struct {
	PinnedAt time.Time `json:"pinnedAt"`
	// PinnedBy is the account that pinned the message (or its pseudonym in
	// an anonymous channel); absent once that account is deleted.
	PinnedBy int64 `json:"pinnedBy,omitempty"`
	// PinnedByName is the pinner's username (or alias in an anonymous
	// channel); absent once that account is deleted.
	PinnedByName string  `json:"pinnedByName,omitempty"`
	Message      Message `json:"message"`
}

// ListPinsParams lists a channel's pinned messages.
type ListPinsParams struct {
	Ctx       context.Context
	Database  *db.DatabaseSqlc
	Principal accessutil.Principal
	ChannelID int64
}

// ListPinsResult is a channel's live pinned messages, most recently pinned
// first, capped at MaxPinsPerChannel.
type ListPinsResult struct {
	Pins             []PinnedMessage `json:"pins"`
	PinnedMessageIDs []int64         `json:"pinnedMessageIds"`
	MaxPins          int64           `json:"maxPins"`
}

// ListPins returns a channel's live pinned messages, most recently pinned
// first, for a holder of read_messages (#5497). Anyone without read_messages
// gets ErrChannelNotFound, delegated managers and admins included. On a
// normal channel (hideHistory off), a member who joined later is served every
// sealed pin so their device shows an honest key-waiting state until a holder
// grants them that keyVersion; on a hidden-history channel (#4426), pins
// sealed before the caller's join point are left out.
func ListPins(params ListPinsParams) (ListPinsResult, error) {
	if params.Database == nil {
		return ListPinsResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	if _, err := memberPerms(params.Ctx, queries, params.Principal, params.ChannelID); err != nil {
		return ListPinsResult{}, err
	}
	start, err := historyStart(params.Ctx, queries, params.ChannelID, params.Principal.UserID)
	if err != nil {
		return ListPinsResult{}, err
	}
	rows, err := queries.ListChatPinnedMessages(params.Ctx, db.ListChatPinnedMessagesParams{
		ChannelID:  params.ChannelID,
		KeyVersion: start,
	})
	if err != nil {
		return ListPinsResult{}, err
	}
	p, err := loadPseudonyms(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return ListPinsResult{}, err
	}
	result := ListPinsResult{
		Pins:             make([]PinnedMessage, 0, len(rows)),
		PinnedMessageIDs: make([]int64, 0, len(rows)),
		MaxPins:          MaxPinsPerChannel,
	}
	for _, row := range rows {
		pin := pinnedFromRow(row.PinnedAt, row.PinnedBy, row.PinnedByName, row.ChatMessage, p)
		result.Pins = append(result.Pins, pin)
		result.PinnedMessageIDs = append(result.PinnedMessageIDs, pin.Message.ID)
	}
	return result, p.done()
}

// PinMessageParams pins a message in its channel.
type PinMessageParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_pins_changed. Nil skips it.
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	ChannelID int64
	MessageID int64
}

// PinMessage pins a live message in its channel (#5497). Needs read_messages
// and at least one of send_messages, delete_messages or manage_channel: a
// read-only Viewer gets ErrForbidden, and anyone without read_messages gets
// ErrChannelNotFound, admins included. Pinning an already-pinned message is
// idempotent and publishes nothing. At MaxPinsPerChannel live pins, pinning a
// new message fails with ErrPinLimitReached (409).
func PinMessage(params PinMessageParams) (PinnedMessage, error) {
	if params.Database == nil {
		return PinnedMessage{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	perms, err := memberPerms(params.Ctx, queries, params.Principal, params.ChannelID)
	if err != nil {
		return PinnedMessage{}, err
	}
	if !canPin(perms) {
		return PinnedMessage{}, ErrForbidden
	}
	if params.MessageID <= 0 {
		return PinnedMessage{}, ErrMessageNotFound
	}
	var row db.GetChatPinnedMessageRow
	var changed int64
	err = db.InTx(params.Ctx, params.Database.Db, func(tx db.Querier) error {
		if _, err := tx.LockChatChannelForPins(params.Ctx, params.ChannelID); err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return ErrChannelNotFound
			}
			return err
		}
		msg, err := tx.GetChatMessage(params.Ctx, params.MessageID)
		if errors.Is(err, sql.ErrNoRows) || (err == nil && (msg.ChannelID != params.ChannelID || msg.DeletedAt.Valid)) {
			return ErrMessageNotFound
		}
		if err != nil {
			return err
		}
		start, err := historyStart(params.Ctx, tx, params.ChannelID, params.Principal.UserID)
		if err != nil {
			return err
		}
		if msg.KeyVersion < start {
			return ErrMessageNotFound
		}
		already, err := tx.ChatMessageIsPinned(params.Ctx, db.ChatMessageIsPinnedParams{
			ChannelID: params.ChannelID,
			MessageID: params.MessageID,
		})
		if err != nil {
			return err
		}
		if !already {
			count, err := tx.CountChatPinnedMessages(params.Ctx, params.ChannelID)
			if err != nil {
				return err
			}
			if count >= MaxPinsPerChannel {
				return ErrPinLimitReached
			}
			changed, err = tx.PinChatMessage(params.Ctx, db.PinChatMessageParams{
				ChannelID: params.ChannelID,
				MessageID: params.MessageID,
				PinnedBy:  sql.NullInt64{Int64: params.Principal.UserID, Valid: params.Principal.UserID != 0},
			})
			if err != nil {
				return err
			}
		}
		row, err = tx.GetChatPinnedMessage(params.Ctx, db.GetChatPinnedMessageParams{
			ChannelID: params.ChannelID,
			MessageID: params.MessageID,
		})
		return err
	})
	if err != nil {
		return PinnedMessage{}, err
	}
	p, err := loadPseudonyms(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return PinnedMessage{}, err
	}
	pinned := pinnedFromRow(row.PinnedAt, row.PinnedBy, row.PinnedByName, row.ChatMessage, p)
	if err := p.done(); err != nil {
		return PinnedMessage{}, err
	}
	if changed > 0 {
		if err := publishPinsChanged(params.Ctx, queries, params.EventBus, params.ChannelID, params.MessageID, true); err != nil {
			return PinnedMessage{}, err
		}
	}
	return pinned, nil
}

// UnpinMessageParams removes a message from its channel's pin list.
type UnpinMessageParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_pins_changed. Nil skips it.
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	ChannelID int64
	MessageID int64
}

// UnpinMessage removes a message from its channel's pin list (#5497).
// Permission checks match PinMessage. Unpinning a message in the channel that
// is already unpinned changes nothing and publishes nothing.
func UnpinMessage(params UnpinMessageParams) error {
	if params.Database == nil {
		return accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	perms, err := memberPerms(params.Ctx, queries, params.Principal, params.ChannelID)
	if err != nil {
		return err
	}
	if !canPin(perms) {
		return ErrForbidden
	}
	if params.MessageID <= 0 {
		return ErrMessageNotFound
	}
	msg, err := queries.GetChatMessage(params.Ctx, params.MessageID)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && msg.ChannelID != params.ChannelID) {
		return ErrMessageNotFound
	}
	if err != nil {
		return err
	}
	changed, err := queries.UnpinChatMessage(params.Ctx, db.UnpinChatMessageParams{
		ChannelID: params.ChannelID,
		MessageID: params.MessageID,
	})
	if err != nil {
		return err
	}
	if changed > 0 {
		return publishPinsChanged(params.Ctx, queries, params.EventBus, params.ChannelID, params.MessageID, false)
	}
	return nil
}

// canPin reports whether a channel reader's effective set may pin or unpin
// messages in the channel (#5497).
func canPin(perms Perms) bool {
	return perms.Has(PermReadMessages) &&
		(perms.Has(PermSendMessages) || perms.Has(PermDeleteMessages) || perms.Has(PermManageChannel))
}

func pinnedFromRow(pinnedAt time.Time, pinnedBy sql.NullInt64, pinnedByName string, msgRow db.ChatMessage, p *pseudonyms) PinnedMessage {
	message := messageFromRow(msgRow)
	message.Pinned = true
	p.message(&message)
	var byID int64
	var byName string
	if pinnedBy.Valid {
		if p != nil {
			byID = p.id(pinnedBy.Int64)
			byName = p.alias(pinnedBy.Int64)
		} else {
			byID = pinnedBy.Int64
			byName = pinnedByName
		}
	}
	return PinnedMessage{
		PinnedAt:     pinnedAt,
		PinnedBy:     byID,
		PinnedByName: byName,
		Message:      message,
	}
}

// attachPinned sets Pinned on each of messages, one page of a channel's
// messages sorted by id, that is pinned in channelID.
func attachPinned(ctx context.Context, queries db.Querier, channelID int64, messages []Message) error {
	if len(messages) == 0 {
		return nil
	}
	ids, err := queries.ListChatPinnedMessageIDsBetween(ctx, db.ListChatPinnedMessageIDsBetweenParams{
		ChannelID: channelID, FirstID: messages[0].ID, LastID: messages[len(messages)-1].ID,
	})
	if err != nil {
		return err
	}
	for _, id := range ids {
		i, found := slices.BinarySearchFunc(messages, id, func(m Message, id int64) int { return cmp.Compare(m.ID, id) })
		if found {
			messages[i].Pinned = true
		}
	}
	return nil
}

// publishPinsChanged tells a channel's readers that its pin list changed.
func publishPinsChanged(ctx context.Context, queries db.Querier, bus *eventbus.Bus, channelID, messageID int64, pinned bool) error {
	if bus == nil {
		return nil
	}
	audience, err := readers(ctx, queries, channelID)
	if err != nil {
		return err
	}
	bus.Publish(eventbus.Event{
		Kind: eventbus.EventChatPinsChanged,
		Data: eventbus.ChatPinsChanged{
			ChannelID: channelID,
			MessageID: messageID,
			Pinned:    pinned,
			Audience:  audience,
		},
	})
	return nil
}
