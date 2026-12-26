package chat

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"log"
	"math"
	"net/http"
	"slices"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

// MaxAdminRequestBytes caps a household chat admin request body.
const MaxAdminRequestBytes = 8 << 10

var (
	// ErrChatAdminOnly reports a non-admin calling a household chat admin route.
	ErrChatAdminOnly error = serverutil.NewHttpError(http.StatusForbidden, "only an admin can manage household chat")
	// ErrSelfOwnershipTransfer reports transferring ownership of a channel to
	// the same account being removed from all channels.
	ErrSelfOwnershipTransfer error = serverutil.NewHttpError(http.StatusBadRequest, "choose a different active account to take ownership")
	// ErrChannelOwnerHandoverRequired reports removing an account from all
	// channels when doing so would leave one or more named channels without an
	// active holder of manage_channel.
	ErrChannelOwnerHandoverRequired error = serverutil.NewHttpError(http.StatusConflict, "transfer channel ownership before removing the sole owner")
)

// AdminChannelOverview summarizes one named channel's metadata, storage, and
// key-grant health (#3555, #5552). It never exposes message text, direct
// messages, or private read markers.
type AdminChannelOverview struct {
	ID                      int64     `json:"id"`
	Name                    string    `json:"name"`
	IsDefault               bool      `json:"isDefault"`
	IsPrivate               bool      `json:"isPrivate"`
	Anonymous               bool      `json:"anonymous"`
	CreatedAt               time.Time `json:"createdAt"`
	MemberCount             int64     `json:"memberCount"`
	OwnerCount              int64     `json:"ownerCount"`
	MessageCount            int64     `json:"messageCount"`
	CiphertextBytes         int64     `json:"ciphertextBytes"`
	AttachmentBytes         int64     `json:"attachmentBytes"`
	TotalBytes              int64     `json:"totalBytes"`
	LatestKeyVersion        int64     `json:"latestKeyVersion"`
	MembersWithLatestKey    int64     `json:"membersWithLatestKey"`
	MembersMissingLatestKey int64     `json:"membersMissingLatestKey"`
	WaitingForKeyHolder     bool      `json:"waitingForKeyHolder"`
	NeedsOwner              bool      `json:"needsOwner"`
}

// AdminMemberOverview summarizes an active household account for ownership
// handover or all-channel removal (#3555, #5552).
type AdminMemberOverview struct {
	UserID             int64  `json:"userId"`
	Username           string `json:"username"`
	DirectChannelCount int64  `json:"directChannelCount"`
}

// AdminOverviewResult is the household chat admin overview (#3555, #5552).
type AdminOverviewResult struct {
	ChannelCount             int64                  `json:"channelCount"`
	TotalMessages            int64                  `json:"totalMessages"`
	TotalStorageBytes        int64                  `json:"totalStorageBytes"`
	ChannelsNeedingAttention int64                  `json:"channelsNeedingAttention"`
	Channels                 []AdminChannelOverview `json:"channels"`
	Members                  []AdminMemberOverview  `json:"members"`
}

// GetAdminOverviewParams asks for the household chat admin overview.
type GetAdminOverviewParams struct {
	Ctx       context.Context
	Database  *db.DatabaseSqlc
	Principal accessutil.Principal
}

// GetAdminOverview returns metadata, aggregate storage, and key health for
// every named channel on the Quark, along with active household accounts
// (#3555, #5552). Direct messages, message ciphertexts, and read markers are
// never read or returned.
func GetAdminOverview(params GetAdminOverviewParams) (AdminOverviewResult, error) {
	if params.Database == nil {
		return AdminOverviewResult{}, accessutil.ErrNoDatabase
	}
	if !params.Principal.IsAdmin {
		return AdminOverviewResult{}, ErrChatAdminOnly
	}
	queries := params.Database.Queries
	rows, err := queries.ListChatAdminChannelStorage(params.Ctx)
	if err != nil {
		return AdminOverviewResult{}, err
	}
	channels := make([]AdminChannelOverview, 0, len(rows))
	var totalMessages, totalStorageBytes, needingAttention int64
	for _, row := range rows {
		users, err := memberUsers(params.Ctx, queries, row.ID)
		if err != nil {
			return AdminOverviewResult{}, err
		}
		var ownerCount int64
		for _, u := range users {
			if u.Perms.Has(PermManageChannel) {
				ownerCount++
			}
		}
		state, err := loadKeyState(params.Ctx, queries, row.ID)
		if err != nil {
			return AdminOverviewResult{}, err
		}
		var withLatest, missingLatest int64
		if state.current > 0 {
			withLatest = int64(len(state.holders[state.current]))
			missingLatest = int64(len(state.members)) - withLatest
		}
		waiting := state.current > 0 && missingLatest > 0
		isDefault := row.IsDefault != 0
		needsOwner := !isDefault && ownerCount == 0
		totalBytes := row.CiphertextBytes + row.AttachmentBytes
		if waiting || needsOwner {
			needingAttention++
		}
		totalMessages += row.MessageCount
		totalStorageBytes += totalBytes
		channels = append(channels, AdminChannelOverview{
			ID:                      row.ID,
			Name:                    row.Name,
			IsDefault:               isDefault,
			IsPrivate:               row.IsPrivate != 0,
			Anonymous:               row.Anonymous != 0,
			CreatedAt:               row.CreatedAt,
			MemberCount:             int64(len(users)),
			OwnerCount:              ownerCount,
			MessageCount:            row.MessageCount,
			CiphertextBytes:         row.CiphertextBytes,
			AttachmentBytes:         row.AttachmentBytes,
			TotalBytes:              totalBytes,
			LatestKeyVersion:        state.current,
			MembersWithLatestKey:    withLatest,
			MembersMissingLatestKey: missingLatest,
			WaitingForKeyHolder:     waiting,
			NeedsOwner:              needsOwner,
		})
	}
	memberRows, err := queries.ListChatAdminActiveMembers(params.Ctx)
	if err != nil {
		return AdminOverviewResult{}, err
	}
	members := make([]AdminMemberOverview, 0, len(memberRows))
	for _, m := range memberRows {
		members = append(members, AdminMemberOverview{
			UserID:             m.UserID,
			Username:           m.Username,
			DirectChannelCount: m.DirectChannelCount,
		})
	}
	return AdminOverviewResult{
		ChannelCount:             int64(len(channels)),
		TotalMessages:            totalMessages,
		TotalStorageBytes:        totalStorageBytes,
		ChannelsNeedingAttention: needingAttention,
		Channels:                 channels,
		Members:                  members,
	}, nil
}

// AdminEvent is one channel metadata event in the household admin activity
// record (#3555, #5552). Events on anonymous channels never expose ActorID or
// ActorName.
type AdminEvent struct {
	ID          int64     `json:"id"`
	ChannelID   int64     `json:"channelId"`
	ChannelName string    `json:"channelName"`
	Kind        string    `json:"kind"`
	ActorID     int64     `json:"actorId,omitempty"`
	ActorName   string    `json:"actorName"`
	Payload     string    `json:"payload"`
	Verified    bool      `json:"verified"`
	CreatedAt   time.Time `json:"createdAt"`
}

// ListAdminEventsParams pages recent named-channel events newest first.
type ListAdminEventsParams struct {
	Ctx       context.Context
	Database  *db.DatabaseSqlc
	Principal accessutil.Principal
	Before    int64
	Limit     int64
}

// ListAdminEventsResult is one page of named-channel events (#3555, #5552).
type ListAdminEventsResult struct {
	Events        []AdminEvent `json:"events"`
	NextBefore    int64        `json:"nextBefore,omitempty"`
	RetentionDays int64        `json:"retentionDays"`
}

// ListAdminEvents pages recent membership, key, and auto-delete events across
// named channels, newest first (#3555, #5552). Unsigned events report Verified
// false, and anonymous channels redact actor identity. Direct messages are
// excluded.
func ListAdminEvents(params ListAdminEventsParams) (ListAdminEventsResult, error) {
	if params.Database == nil {
		return ListAdminEventsResult{}, accessutil.ErrNoDatabase
	}
	if !params.Principal.IsAdmin {
		return ListAdminEventsResult{}, ErrChatAdminOnly
	}
	limit := params.Limit
	if limit <= 0 {
		limit = DefaultMessagesPage
	}
	limit = min(limit, MaxEventsPage)
	before := params.Before
	if before <= 0 {
		before = math.MaxInt64
	}
	rows, err := params.Database.Queries.ListChatAdminEventsBefore(params.Ctx, db.ListChatAdminEventsBeforeParams{
		Before: before,
		Limit:  limit,
	})
	if err != nil {
		return ListAdminEventsResult{}, err
	}
	events := make([]AdminEvent, 0, len(rows))
	for _, row := range rows {
		var actorID int64
		var actorName string
		if row.ChannelAnonymous == 0 {
			actorID = row.ActorID.Int64
			actorName = row.ActorUsername
		}
		events = append(events, AdminEvent{
			ID:          row.ID,
			ChannelID:   row.ChannelID,
			ChannelName: row.ChannelName,
			Kind:        row.Kind,
			ActorID:     actorID,
			ActorName:   actorName,
			Payload:     row.Payload,
			Verified:    len(row.Signature) > 0,
			CreatedAt:   row.CreatedAt,
		})
	}
	var nextBefore int64
	if int64(len(rows)) == limit {
		nextBefore = rows[len(rows)-1].ID
	}
	return ListAdminEventsResult{
		Events:        events,
		NextBefore:    nextBefore,
		RetentionDays: ChannelEventRetentionDays,
	}, nil
}

// TransferChannelOwnershipParams hands full Owner permissions on a named
// channel to an active account (#3555, #5552).
type TransferChannelOwnershipParams struct {
	Ctx       context.Context
	Database  *db.DatabaseSqlc
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	ChannelID int64
	UserID    int64
}

// TransferChannelOwnershipResult reports the ownership handover and the visible
// member_set channel event recorded for members (#3555, #5552).
type TransferChannelOwnershipResult struct {
	ChannelID int64        `json:"channelId"`
	UserID    int64        `json:"userId"`
	Event     ChannelEvent `json:"event"`
}

// TransferChannelOwnership grants full Owner permissions on a named channel to
// UserID under LockChatChannel, records a visible member_set event so the
// handover is never silent, and publishes chat_channel_changed (#3555, #5552).
func TransferChannelOwnership(params TransferChannelOwnershipParams) (TransferChannelOwnershipResult, error) {
	if params.Database == nil {
		return TransferChannelOwnershipResult{}, accessutil.ErrNoDatabase
	}
	if !params.Principal.IsAdmin {
		return TransferChannelOwnershipResult{}, ErrChatAdminOnly
	}
	if params.UserID <= 0 {
		return TransferChannelOwnershipResult{}, accessutil.ErrGrantTarget
	}
	queries := params.Database.Queries
	channel, _, err := authorize(params.Ctx, queries, params.Principal, params.ChannelID, PermManageChannel)
	if err != nil {
		return TransferChannelOwnershipResult{}, err
	}
	if err := ensurePrincipal(params.Ctx, queries, params.UserID, 0); err != nil {
		return TransferChannelOwnershipResult{}, err
	}
	p, err := pseudonymsOf(params.Ctx, queries, channel)
	if err != nil {
		return TransferChannelOwnershipResult{}, err
	}
	// Resolve pseudonyms before opening a transaction: newPseudonym retries on
	// unique violations, which would abort an active PostgreSQL transaction.
	payload, err := memberPayload(params.Ctx, queries, p, params.UserID, 0, PresetOwner)
	if err != nil {
		return TransferChannelOwnershipResult{}, err
	}
	before, err := memberIDs(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return TransferChannelOwnershipResult{}, err
	}
	var event ChannelEvent
	err = db.InTx(params.Ctx, params.Database.Db, func(tx db.Querier) error {
		if err := tx.LockChatChannel(params.Ctx, params.ChannelID); err != nil {
			return err
		}
		if err := ensurePrincipal(params.Ctx, tx, params.UserID, 0); err != nil {
			return err
		}
		if err := tx.SetChatChannelUserMember(params.Ctx, db.SetChatChannelUserMemberParams{
			ChannelID:   params.ChannelID,
			UserID:      sql.NullInt64{Int64: params.UserID, Valid: true},
			Permissions: int64(PresetOwner),
		}); err != nil {
			return err
		}
		var err error
		event, err = recordEvent(params.Ctx, tx, params.ChannelID, EventMemberSet, params.Principal.UserID, payload)
		return err
	})
	if err != nil {
		return TransferChannelOwnershipResult{}, err
	}
	after, err := memberIDs(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return TransferChannelOwnershipResult{}, err
	}
	publish(params.EventBus, params.ChannelID, append(before, after...))
	if _, err := notifyChannel(params.Ctx, queries, params.EventBus, params.ChannelID); err != nil {
		log.Printf("[chat] key needs for channel %d after ownership transfer: %v", params.ChannelID, err)
	}
	event.ActorID = p.id(event.ActorID)
	if err := p.done(); err != nil {
		return TransferChannelOwnershipResult{}, err
	}
	return TransferChannelOwnershipResult{
		ChannelID: params.ChannelID,
		UserID:    params.UserID,
		Event:     event,
	}, nil
}

// RemoveUserFromChannelsParams removes an account's direct membership rows
// across every non-default named channel (#3555, #5552).
type RemoveUserFromChannelsParams struct {
	Ctx                       context.Context
	Database                  *db.DatabaseSqlc
	EventBus                  *eventbus.Bus
	Principal                 accessutil.Principal
	UserID                    int64
	TransferOwnershipToUserID *int64
}

// RemoveUserFromChannelsResult reports which channels the account was removed
// from and which channels had ownership transferred first (#3555, #5552).
type RemoveUserFromChannelsResult struct {
	RemovedChannelIDs     []int64 `json:"removedChannelIds"`
	TransferredChannelIDs []int64 `json:"transferredChannelIds"`
}

// RemoveUserFromChannels removes UserID's direct membership rows, key grants,
// and history join points across all non-default named channels (#3555, #5552).
// If removing UserID would leave any channel with zero active holders of
// manage_channel, TransferOwnershipToUserID must name another active account to
// receive full Owner permissions there first; otherwise the transaction aborts
// with a 409 Conflict naming the affected channels.
func RemoveUserFromChannels(params RemoveUserFromChannelsParams) (RemoveUserFromChannelsResult, error) {
	if params.Database == nil {
		return RemoveUserFromChannelsResult{}, accessutil.ErrNoDatabase
	}
	if !params.Principal.IsAdmin {
		return RemoveUserFromChannelsResult{}, ErrChatAdminOnly
	}
	if params.UserID <= 0 {
		return RemoveUserFromChannelsResult{}, accessutil.ErrPrincipalNotFound
	}
	queries := params.Database.Queries
	if _, err := queries.GetUserByID(params.Ctx, params.UserID); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return RemoveUserFromChannelsResult{}, accessutil.ErrPrincipalNotFound
		}
		return RemoveUserFromChannelsResult{}, err
	}
	var transferTo int64
	if params.TransferOwnershipToUserID != nil {
		transferTo = *params.TransferOwnershipToUserID
		if transferTo <= 0 {
			return RemoveUserFromChannelsResult{}, accessutil.ErrGrantTarget
		}
		if transferTo == params.UserID {
			return RemoveUserFromChannelsResult{}, ErrSelfOwnershipTransfer
		}
		if err := ensurePrincipal(params.Ctx, queries, transferTo, 0); err != nil {
			return RemoveUserFromChannelsResult{}, err
		}
	}

	candidates, err := queries.ListUserDirectNonDefaultChatChannels(params.Ctx, sql.NullInt64{Int64: params.UserID, Valid: true})
	if err != nil {
		return RemoveUserFromChannelsResult{}, err
	}
	if len(candidates) == 0 {
		return RemoveUserFromChannelsResult{
			RemovedChannelIDs:     []int64{},
			TransferredChannelIDs: []int64{},
		}, nil
	}

	type channelPlan struct {
		id              int64
		name            string
		before          []int64
		removePayload   memberEventPayload
		transferPayload memberEventPayload
	}
	plans := make([]channelPlan, 0, len(candidates))
	for _, ch := range candidates {
		p, err := loadPseudonyms(params.Ctx, queries, ch.ID)
		if err != nil {
			return RemoveUserFromChannelsResult{}, err
		}
		removePayload, err := memberPayload(params.Ctx, queries, p, params.UserID, 0, 0)
		if err != nil {
			return RemoveUserFromChannelsResult{}, err
		}
		var transferPayload memberEventPayload
		if transferTo != 0 {
			transferPayload, err = memberPayload(params.Ctx, queries, p, transferTo, 0, PresetOwner)
			if err != nil {
				return RemoveUserFromChannelsResult{}, err
			}
		}
		before, err := memberIDs(params.Ctx, queries, ch.ID)
		if err != nil {
			return RemoveUserFromChannelsResult{}, err
		}
		plans = append(plans, channelPlan{
			id:              ch.ID,
			name:            ch.Name,
			before:          before,
			removePayload:   removePayload,
			transferPayload: transferPayload,
		})
	}

	removedIDs := []int64{}
	transferredIDs := []int64{}
	err = db.InTx(params.Ctx, params.Database.Db, func(tx db.Querier) error {
		for _, plan := range plans {
			if err := tx.LockChatChannel(params.Ctx, plan.id); err != nil {
				return err
			}
		}
		if transferTo != 0 {
			if err := ensurePrincipal(params.Ctx, tx, transferTo, 0); err != nil {
				return err
			}
		}
		targetNull := sql.NullInt64{Int64: params.UserID, Valid: true}
		var stranded []string
		for _, plan := range plans {
			directPerms, err := memberRow(params.Ctx, tx, plan.id, params.UserID, 0)
			if err != nil {
				return err
			}
			if directPerms == 0 {
				continue
			}
			beforeOwners, _, err := ownerCount(params.Ctx, tx, plan.id)
			if err != nil {
				return err
			}
			deleted, err := tx.DeleteChatChannelUserMember(params.Ctx, db.DeleteChatChannelUserMemberParams{
				ChannelID: plan.id,
				UserID:    targetNull,
			})
			if err != nil {
				return err
			}
			if deleted == 0 {
				continue
			}
			afterOwners, _, err := ownerCount(params.Ctx, tx, plan.id)
			if err != nil {
				return err
			}
			if (beforeOwners > 0 || directPerms.Has(PermManageChannel)) && afterOwners == 0 {
				if transferTo == 0 {
					stranded = append(stranded, "#"+plan.name)
					continue
				}
				if err := tx.SetChatChannelUserMember(params.Ctx, db.SetChatChannelUserMemberParams{
					ChannelID:   plan.id,
					UserID:      sql.NullInt64{Int64: transferTo, Valid: true},
					Permissions: int64(PresetOwner),
				}); err != nil {
					return err
				}
				if _, err := recordEvent(params.Ctx, tx, plan.id, EventMemberSet, params.Principal.UserID, plan.transferPayload); err != nil {
					return err
				}
				transferredIDs = append(transferredIDs, plan.id)
			}
			if len(stranded) > 0 {
				continue
			}
			if err := tx.DeleteUserChatKeyGrantsInChannel(params.Ctx, db.DeleteUserChatKeyGrantsInChannelParams{
				ChannelID: plan.id,
				UserID:    targetNull,
			}); err != nil {
				return err
			}
			if err := tx.DeleteChatChannelJoin(params.Ctx, db.DeleteChatChannelJoinParams{
				ChannelID: plan.id,
				UserID:    params.UserID,
			}); err != nil {
				return err
			}
			after, err := memberIDs(params.Ctx, tx, plan.id)
			if err != nil {
				return err
			}
			if err := dropSavedOfLeavers(params.Ctx, tx, plan.id, plan.before, after); err != nil {
				return err
			}
			if _, err := recordEvent(params.Ctx, tx, plan.id, EventMemberRemoved, params.Principal.UserID, plan.removePayload); err != nil {
				return err
			}
			removedIDs = append(removedIDs, plan.id)
		}
		if len(stranded) > 0 {
			return fmt.Errorf("%w: %s", ErrChannelOwnerHandoverRequired, strings.Join(stranded, ", "))
		}
		return nil
	})
	if err != nil {
		return RemoveUserFromChannelsResult{}, err
	}

	for _, plan := range plans {
		if !slices.Contains(removedIDs, plan.id) {
			continue
		}
		after, err := memberIDs(params.Ctx, queries, plan.id)
		if err != nil {
			log.Printf("[chat] list members for channel %d after admin removal: %v", plan.id, err)
			continue
		}
		publish(params.EventBus, plan.id, append(plan.before, after...))
		if _, err := notifyChannel(params.Ctx, queries, params.EventBus, plan.id); err != nil {
			log.Printf("[chat] key needs for channel %d after admin removal: %v", plan.id, err)
		}
	}
	return RemoveUserFromChannelsResult{
		RemovedChannelIDs:     removedIDs,
		TransferredChannelIDs: transferredIDs,
	}, nil
}
