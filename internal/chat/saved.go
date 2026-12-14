package chat

import (
	"cmp"
	"context"
	"math"
	"slices"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

// Saved messages (#3562) are each account's private list of messages it
// wants to find again. A save names a message; its ciphertext stays exactly
// as the author's client sealed it, and the account's own device opens it.
// Only the account's own requests read or change the list: no route takes
// another account's id, admins included, and the change event reaches the
// account's own sessions alone.

// SaveMessageParams adds a message to, or with Saved false drops it from,
// the caller's saved list.
type SaveMessageParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_saved_changed. Nil skips it.
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	MessageID int64
	Saved     bool
}

// SaveMessage saves a message for the caller or takes it off their list.
// Saving needs read_messages on the message's channel, a live message, and
// one sealed within the history the caller is served; anything else is
// ErrMessageNotFound, admins included. Taking one off needs nothing: it only
// ever touches the caller's own row, so it works after the caller lost the
// channel too. A change publishes chat_saved_changed to the caller's own
// sessions; saving one already saved, or taking off one that is not there,
// publishes nothing.
func SaveMessage(params SaveMessageParams) error {
	if params.Database == nil {
		return accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	userID := params.Principal.UserID
	var channelID int64
	var changed int64
	var err error
	if params.Saved {
		message, _, err := readableMessage(params.Ctx, queries, params.Principal, params.MessageID)
		if err != nil {
			return err
		}
		start, err := historyStart(params.Ctx, queries, message.ChannelID, userID)
		if err != nil {
			return err
		}
		if message.DeletedAt.Valid || message.KeyVersion < start {
			return ErrMessageNotFound
		}
		channelID = message.ChannelID
		changed, err = queries.SaveChatMessage(params.Ctx, db.SaveChatMessageParams{UserID: userID, MessageID: params.MessageID})
		if err != nil {
			return err
		}
	} else {
		changed, err = queries.UnsaveChatMessage(params.Ctx, db.UnsaveChatMessageParams{UserID: userID, MessageID: params.MessageID})
		if err != nil {
			return err
		}
	}
	if changed > 0 && params.EventBus != nil {
		params.EventBus.Publish(eventbus.Event{Kind: eventbus.EventChatSavedChanged, Data: eventbus.ChatSavedChanged{
			MessageID: params.MessageID, ChannelID: channelID, Saved: params.Saved, UserID: userID,
		}})
	}
	return nil
}

// ListSavedParams pages the caller's saved messages. Before is the
// NextBefore of the page above, 0 for the most recently saved.
type ListSavedParams struct {
	Ctx       context.Context
	Database  *db.DatabaseSqlc
	Principal accessutil.Principal
	Before    int64
	// Limit is capped at MaxMessagesPage; 0 means DefaultMessagesPage.
	Limit int64
}

// SavedMessage is one entry of an account's saved list: the save's id, which
// pages the list, when it was saved, and the message as its channel's
// members see it.
type SavedMessage struct {
	ID      int64     `json:"id"`
	SavedAt time.Time `json:"savedAt"`
	Message Message   `json:"message"`
}

// ListSavedResult is one page of the caller's saved list, most recently
// saved first. NextBefore is the Before of the next page, absent on the last.
// A page may hold fewer than the limit and still have a next one: saves the
// caller can no longer read are left out after the page is read.
type ListSavedResult struct {
	Saved      []SavedMessage `json:"saved"`
	NextBefore int64          `json:"nextBefore,omitempty"`
}

// ListSaved pages the caller's saved messages. A message deleted for
// everyone is gone from the list, and so is one in a channel where the
// caller no longer holds read_messages or that was sealed before the
// history the caller is served there. Reactions, polls and side
// conversations are left out: the list points back at the message.
func ListSaved(params ListSavedParams) (ListSavedResult, error) {
	if params.Database == nil {
		return ListSavedResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	limit := params.Limit
	if limit <= 0 {
		limit = DefaultMessagesPage
	}
	limit = min(limit, MaxMessagesPage)
	before := params.Before
	if before <= 0 {
		before = math.MaxInt64
	}
	rows, err := queries.ListChatSavedMessagesBefore(params.Ctx, db.ListChatSavedMessagesBeforeParams{
		UserID: params.Principal.UserID, Before: before, Limit: limit,
	})
	if err != nil {
		return ListSavedResult{}, err
	}
	// Each channel's access and pseudonyms are read once per page.
	views := map[int64]*savedView{}
	result := ListSavedResult{Saved: make([]SavedMessage, 0, len(rows))}
	for _, row := range rows {
		channelID := row.ChatMessage.ChannelID
		view, ok := views[channelID]
		if !ok {
			view, err = savedChannelView(params.Ctx, queries, params.Principal, channelID)
			if err != nil {
				return ListSavedResult{}, err
			}
			views[channelID] = view
		}
		if !view.readable || row.ChatMessage.KeyVersion < view.start {
			continue
		}
		message := messageFromRow(row.ChatMessage)
		view.p.message(&message)
		result.Saved = append(result.Saved, SavedMessage{ID: row.SavedID, SavedAt: row.SavedAt, Message: message})
	}
	for _, view := range views {
		if err := view.p.done(); err != nil {
			return ListSavedResult{}, err
		}
	}
	if int64(len(rows)) == limit {
		result.NextBefore = rows[len(rows)-1].SavedID
	}
	return result, nil
}

// savedView is one channel as a page of the saved list sees it: whether the
// caller reads it, the oldest key version the caller is served there, and
// its pseudonyms.
type savedView struct {
	readable bool
	start    int64
	p        *pseudonyms
}

// savedChannelView reads channelID's savedView for principal.
func savedChannelView(ctx context.Context, queries db.Querier, principal accessutil.Principal, channelID int64) (*savedView, error) {
	view := &savedView{}
	perms, err := resolvePerms(ctx, queries, channelID, principal.UserID)
	if err != nil || !perms.Has(PermReadMessages) {
		return view, err
	}
	if view.start, err = historyStart(ctx, queries, channelID, principal.UserID); err != nil {
		return view, err
	}
	if view.p, err = loadPseudonyms(ctx, queries, channelID); err != nil {
		return view, err
	}
	view.readable = true
	return view, nil
}

// attachSaved sets Saved on each of messages, one page of a channel's
// messages sorted by id, that userID has saved.
func attachSaved(ctx context.Context, queries db.Querier, userID, channelID int64, messages []Message) error {
	if len(messages) == 0 {
		return nil
	}
	ids, err := queries.ListChatSavedMessageIDsBetween(ctx, db.ListChatSavedMessageIDsBetweenParams{
		UserID: userID, ChannelID: channelID, FirstID: messages[0].ID, LastID: messages[len(messages)-1].ID,
	})
	if err != nil {
		return err
	}
	for _, id := range ids {
		i, found := slices.BinarySearchFunc(messages, id, func(m Message, id int64) int { return cmp.Compare(m.ID, id) })
		if found {
			messages[i].Saved = true
		}
	}
	return nil
}

// dropSavedOfLeavers removes channelID's messages from the saved list of
// each account in before that is not in after: an account that leaves a
// channel loses what it saved there (#3562).
func dropSavedOfLeavers(ctx context.Context, queries db.Querier, channelID int64, before, after []int64) error {
	for _, userID := range before {
		if slices.Contains(after, userID) {
			continue
		}
		if err := queries.DeleteChatSavedMessagesInChannel(ctx, db.DeleteChatSavedMessagesInChannelParams{
			UserID: userID, ChannelID: channelID,
		}); err != nil {
			return err
		}
	}
	return nil
}
