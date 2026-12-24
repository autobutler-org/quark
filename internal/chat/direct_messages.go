package chat

import (
	"bytes"
	"context"
	"crypto/rand"
	"database/sql"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"math/big"
	"net/http"
	"slices"
	"strings"
	"unicode"
	"unicode/utf8"
)

// The kinds of channel (#2423).
const (
	// KindChannel is a named channel on the server.
	KindChannel = "channel"
	// KindDirect is a direct message: no name, a fixed set of accounts.
	KindDirect = "dm"
)

// MaxDirectMessageMembers caps how many accounts one direct message holds,
// the opener included.
const MaxDirectMessageMembers = 16

var (
	// ErrDirectMessage reports a change a direct message doesn't take:
	// renaming it, deleting it, or adding, changing or removing a member,
	// leaving included. Its people never change under its history.
	ErrDirectMessage error = serverutil.NewHttpError(http.StatusBadRequest, "a direct message keeps the same people for good; start a new one with the people you want")
	// ErrDirectMessageMembers reports opening a direct message with no one
	// else, or with more accounts than MaxDirectMessageMembers.
	ErrDirectMessageMembers error = serverutil.NewHttpError(http.StatusBadRequest, "a direct message is with 1 to 15 other people")
	// ErrDirectMessageFork reports adding people to a direct message without
	// keeping everyone already in it, or without adding anyone.
	ErrDirectMessageFork error = serverutil.NewHttpError(http.StatusBadRequest, "a new conversation from this one keeps everyone in it and adds someone")
)

// OpenDirectMessageParams names the accounts to message.
type OpenDirectMessageParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_channel_changed when the direct message is new. Nil
	// skips it.
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	// UserIDs are the other accounts. The caller is always in it; repeats and
	// the caller's own id are harmless.
	UserIDs []int64
	// FromChannelID, when set, is the direct message the caller is adding
	// people to. A new one is then marked Forked, so its members are told it
	// started from an earlier conversation whose messages stay there.
	FromChannelID int64
}

// OpenDirectMessageResult is the direct message, and whether this call made
// it.
type OpenDirectMessageResult struct {
	Channel Channel
	Created bool
}

// OpenDirectMessage opens the direct message between the caller and UserIDs
// (#2423): the one these exact accounts already have, or a new one. Its
// members are user rows with the Member set (read, send, react, attach), and
// they never change. Every account must be active
// (accessutil.ErrPrincipalNotFound). The unique dm_key settles two people
// opening the same one at once. A new one publishes chat_channel_changed to
// its members alone; the first member to open it creates its key, as for any
// channel. With FromChannelID, the caller must be in that direct message
// (ErrChannelNotFound otherwise) and the set must keep all of its people and
// add someone (ErrDirectMessageFork); a new one is then marked Forked. One
// these people already have comes back as it is.
func OpenDirectMessage(params OpenDirectMessageParams) (OpenDirectMessageResult, error) {
	if params.Database == nil {
		return OpenDirectMessageResult{}, accessutil.ErrNoDatabase
	}
	if params.Principal.UserID == 0 {
		return OpenDirectMessageResult{}, accessutil.ErrPrincipalNotFound
	}
	members := slices.Compact(slices.Sorted(slices.Values(append([]int64{params.Principal.UserID}, params.UserIDs...))))
	if len(members) < 2 || len(members) > MaxDirectMessageMembers {
		return OpenDirectMessageResult{}, ErrDirectMessageMembers
	}
	queries := params.Database.Queries
	for _, id := range members {
		if err := ensurePrincipal(params.Ctx, queries, id, 0); err != nil {
			return OpenDirectMessageResult{}, err
		}
	}
	var forked int64
	if params.FromChannelID != 0 {
		if err := checkFork(params.Ctx, queries, params.Principal.UserID, params.FromChannelID, members); err != nil {
			return OpenDirectMessageResult{}, err
		}
		forked = 1
	}
	key := sql.NullString{String: dmKey(members), Valid: true}
	row, err := queries.GetChatDirectMessage(params.Ctx, key)
	created := errors.Is(err, sql.ErrNoRows)
	if created {
		err = db.InTx(params.Ctx, params.Database.Db, func(q db.Querier) error {
			var err error
			row, err = q.CreateChatDirectMessage(params.Ctx, db.CreateChatDirectMessageParams{
				CreatedBy: sql.NullInt64{Int64: params.Principal.UserID, Valid: true}, DmKey: key, Forked: forked,
			})
			if errors.Is(err, sql.ErrNoRows) {
				// Someone opened it first: theirs is committed and complete.
				created = false
				row, err = q.GetChatDirectMessage(params.Ctx, key)
				return err
			}
			if err != nil {
				return err
			}
			for _, id := range members {
				if err := q.SetChatChannelUserMember(params.Ctx, db.SetChatChannelUserMemberParams{
					ChannelID: row.ID, UserID: sql.NullInt64{Int64: id, Valid: true}, Permissions: int64(PresetMember),
				}); err != nil {
					return err
				}
			}
			return nil
		})
	}
	if err != nil {
		return OpenDirectMessageResult{}, err
	}
	perms, err := resolvePerms(params.Ctx, queries, row.ID, params.Principal.UserID)
	if err != nil {
		return OpenDirectMessageResult{}, err
	}
	if perms == 0 {
		return OpenDirectMessageResult{}, ErrChannelNotFound
	}
	channel := channelFromRow(row, perms, true)
	if channel.Members, err = directMembers(params.Ctx, queries, row.ID); err != nil {
		return OpenDirectMessageResult{}, err
	}
	if created {
		announce(params.Ctx, queries, params.EventBus, row.ID, members)
	}
	return OpenDirectMessageResult{Channel: channel, Created: created}, nil
}

// MaxAliasLength caps an alias, in characters.
const MaxAliasLength = 32

var (
	// ErrInvalidAlias reports an alias that is empty, too long, or holds a
	// control character once trimmed.
	ErrInvalidAlias error = serverutil.NewHttpError(http.StatusBadRequest, "an alias has 1 to 32 characters and no line breaks or tabs")
	// ErrAliasTaken reports an alias someone else in the channel goes by, or
	// an account's username or nickname, in any case.
	ErrAliasTaken error = serverutil.NewHttpError(http.StatusConflict, "someone already goes by that name")
	// errNoFreePseudonym reports eight draws of a default alias in a row
	// that were all usernames.
	errNoFreePseudonym = errors.New("no default alias left that isn't a username")
	// ErrNotAnonymous reports setting an alias in a channel that isn't
	// anonymous.
	ErrNotAnonymous error = serverutil.NewHttpError(http.StatusBadRequest, "only an anonymous channel has aliases")
	// ErrChannelKeysSet reports publishing channel keys other than the ones
	// the caller already published in that anonymous channel.
	ErrChannelKeysSet error = serverutil.NewHttpError(http.StatusConflict, "you already published other keys for this channel")
)

// PutChannelKeysParams publishes the public keys the caller's app derived for
// one anonymous channel.
type PutChannelKeysParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_key_needed, so the key holders grant the caller.
	// Nil skips it.
	EventBus      *eventbus.Bus
	Principal     accessutil.Principal
	ChannelID     int64
	BoxPublicKey  []byte
	SignPublicKey []byte
	// KemPublicKey is the X-Wing key grants in the channel are sealed to
	// (#5244).
	KemPublicKey []byte
}

// PutChannelKeysResult is the caller's pseudonym in the channel.
type PutChannelKeysResult struct {
	SelfID int64 `json:"selfId"`
}

// PutChannelKeys stores the X25519, Ed25519 and X-Wing public keys the caller's app
// derived for one anonymous channel (#2949), against the caller's pseudonym
// there, made if they have none. In an anonymous channel these, not the
// account's keys, are what grants are sealed to and what grants and events
// are checked against, so nothing a member seals or signs there links the
// pseudonym to an account. The server holds the binding, as it holds the
// account's. Publishing the keys already stored does nothing; other keys are
// ErrChannelKeysSet until the account's chat identity changes, which clears
// them. Keys of the wrong size are ErrInvalidKeys, and a channel that isn't
// anonymous ErrNotAnonymous. Anyone the channel's rows give a set may
// publish, and an admin in any channel but a direct message; anyone else
// gets ErrChannelNotFound. The key holders hear chat_key_needed.
func PutChannelKeys(params PutChannelKeysParams) (PutChannelKeysResult, error) {
	if len(params.BoxPublicKey) != PublicKeyBytes || len(params.SignPublicKey) != PublicKeyBytes ||
		len(params.KemPublicKey) != KemPublicKeyBytes {
		return PutChannelKeysResult{}, ErrInvalidKeys
	}
	if params.Database == nil {
		return PutChannelKeysResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	channel, _, err := authorize(params.Ctx, queries, params.Principal, params.ChannelID, 0)
	if err != nil {
		return PutChannelKeysResult{}, err
	}
	p, err := pseudonymsOf(params.Ctx, queries, channel)
	if err != nil {
		return PutChannelKeysResult{}, err
	}
	if p == nil {
		return PutChannelKeysResult{}, ErrNotAnonymous
	}
	self := p.id(params.Principal.UserID)
	if err := p.done(); err != nil {
		return PutChannelKeysResult{}, err
	}
	stored, err := queries.SetChatChannelPseudonymKeys(params.Ctx, db.SetChatChannelPseudonymKeysParams{
		BoxPublicKey: params.BoxPublicKey, SignPublicKey: params.SignPublicKey, KemPublicKey: params.KemPublicKey,
		ChannelID: params.ChannelID, UserID: params.Principal.UserID,
	})
	if err != nil {
		return PutChannelKeysResult{}, err
	}
	if stored == 0 {
		if err := p.reload(); err != nil {
			return PutChannelKeysResult{}, err
		}
		row := p.byUser[params.Principal.UserID]
		if !bytes.Equal(row.BoxPublicKey, params.BoxPublicKey) || !bytes.Equal(row.SignPublicKey, params.SignPublicKey) ||
			!bytes.Equal(row.KemPublicKey, params.KemPublicKey) {
			return PutChannelKeysResult{}, ErrChannelKeysSet
		}
	}
	if _, err := notifyChannel(params.Ctx, queries, params.EventBus, params.ChannelID); err != nil {
		return PutChannelKeysResult{}, err
	}
	return PutChannelKeysResult{SelfID: self}, nil
}

// SetAliasParams renames one account's pseudonym in an anonymous channel.
type SetAliasParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_channel_changed, so open clients read the members
	// again. Nil skips it.
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	ChannelID int64
	// UserID names the account by its id or its pseudonym.
	UserID int64
	Alias  string
	// DataDir is where profile pictures are, for the returned members.
	DataDir string
}

// SetAlias renames an account's pseudonym in an anonymous channel and returns
// the channel's members as they now stand, as ListMembers shows them to the
// caller. Any member may rename themselves, by account id or pseudonym;
// renaming anyone else needs manage_members or an admin, and a member without
// either who names anyone else gets ErrForbidden, whether or not the id names
// someone. The alias is trimmed and must be valid (ErrInvalidAlias), unique in
// the channel and no account's username or nickname, in any case, the renamed
// account's own included (ErrAliasTaken). A
// channel that isn't anonymous is ErrNotAnonymous, and an account the
// channel's rows don't reach that has no pseudonym there ErrMemberNotFound.
// Other access errors are authorize's.
func SetAlias(params SetAliasParams) (ListMembersResult, error) {
	alias := strings.TrimSpace(params.Alias)
	if alias == "" || utf8.RuneCountInString(alias) > MaxAliasLength || strings.ContainsFunc(alias, unicode.IsControl) {
		return ListMembersResult{}, ErrInvalidAlias
	}
	if params.Database == nil {
		return ListMembersResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	channel, perms, err := authorize(params.Ctx, queries, params.Principal, params.ChannelID, 0)
	if err != nil {
		return ListMembersResult{}, err
	}
	managing := privileged(params.Principal, perms)
	p, err := pseudonymsOf(params.Ctx, queries, channel)
	if err != nil {
		return ListMembersResult{}, err
	}
	if p == nil {
		return ListMembersResult{}, ErrNotAnonymous
	}
	audience, err := memberIDs(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return ListMembersResult{}, err
	}
	userID := p.user(params.UserID)
	// Anyone else, a pseudonym nobody holds included, is a stranger to a
	// member who may only rename themselves.
	if !managing && userID != params.Principal.UserID {
		return ListMembersResult{}, ErrForbidden
	}
	if _, held := p.byUser[userID]; !held && !slices.Contains(audience, userID) {
		return ListMembersResult{}, ErrMemberNotFound
	}
	p.id(userID)
	if err := p.done(); err != nil {
		return ListMembersResult{}, err
	}
	err = db.InTx(params.Ctx, params.Database.Db, func(q db.Querier) error {
		if err := q.LockChatNames(params.Ctx); err != nil {
			return err
		}
		username, err := q.ChatAliasIsUsername(params.Ctx, alias)
		if err != nil {
			return err
		}
		nickname, err := q.ChatNicknameKeyExists(params.Ctx, nameKey(alias))
		if err != nil {
			return err
		}
		if username != 0 || nickname {
			return ErrAliasTaken
		}
		_, err = q.SetChatChannelPseudonymAlias(params.Ctx, db.SetChatChannelPseudonymAliasParams{
			Alias: alias, ChannelID: params.ChannelID, UserID: userID,
		})
		return err
	})
	if sqlutil.IsUniqueConstraintErr(err) {
		return ListMembersResult{}, ErrAliasTaken
	}
	if err != nil {
		return ListMembersResult{}, err
	}
	publish(params.EventBus, params.ChannelID, audience)
	result, err := listMembers(params.Ctx, queries, params.ChannelID, params.DataDir)
	if err != nil {
		return ListMembersResult{}, err
	}
	if err := p.reload(); err != nil {
		return ListMembersResult{}, err
	}
	p.members(&result, managing)
	return result, p.done()
}

// pseudonymsOf is a channel's pseudonyms, nil when it isn't anonymous.
func pseudonymsOf(ctx context.Context, queries db.Querier, channel db.ChatChannel) (*pseudonyms, error) {
	if channel.Anonymous == 0 {
		return nil, nil
	}
	p := &pseudonyms{ctx: ctx, queries: queries, channelID: channel.ID}
	return p, p.reload()
}

// loadPseudonyms is pseudonymsOf for a channel the caller hasn't read. A
// channel that is gone has none.
func loadPseudonyms(ctx context.Context, queries db.Querier, channelID int64) (*pseudonyms, error) {
	channel, err := queries.GetChatChannel(ctx, channelID)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	return pseudonymsOf(ctx, queries, channel)
}

// newPseudonym gives an account a pseudonym in a channel unless it has one:
// a random negative id inside a JSON number's exact integers, and an alias
// with a random number. Each is drawn again when another account in the
// channel already holds it, or the alias is a username. created is false
// when the account already had one, which the caller reads back. It must not
// run inside a transaction: on PostgreSQL the unique violation a redraw
// follows ends one.
func newPseudonym(ctx context.Context, queries db.Querier, channelID, userID int64) (row db.ChatChannelPseudonym, created bool, err error) {
	for range 8 {
		var id, n *big.Int
		if id, err = rand.Int(rand.Reader, big.NewInt(1<<53-1)); err != nil {
			return row, false, err
		}
		if n, err = rand.Int(rand.Reader, big.NewInt(9000)); err != nil {
			return row, false, err
		}
		row = db.ChatChannelPseudonym{
			ChannelID:   channelID,
			UserID:      userID,
			PseudonymID: -(id.Int64() + 1),
			Alias:       fmt.Sprintf("Anonymous %d", n.Int64()+1000),
		}
		var taken, rows int64
		if taken, err = queries.ChatAliasIsUsername(ctx, row.Alias); err != nil {
			return row, false, err
		}
		if taken != 0 {
			err = errNoFreePseudonym
			continue
		}
		rows, err = queries.CreateChatChannelPseudonym(ctx, db.CreateChatChannelPseudonymParams{
			ChannelID: row.ChannelID, UserID: row.UserID, PseudonymID: row.PseudonymID, Alias: row.Alias,
		})
		if !sqlutil.IsUniqueConstraintErr(err) {
			return row, rows > 0, err
		}
	}
	return row, false, err
}

// viewChannel fills in what a channel shows its caller: where slow mode
// leaves them (#4434), and in an anonymous channel their own pseudonym when
// they are in it, and the creator's pseudonym in place of the account to
// anyone who isn't privileged.
func viewChannel(ctx context.Context, queries db.Querier, principal accessutil.Principal, channel *Channel) error {
	if err := slowModeState(ctx, queries, principal, channel); err != nil || !channel.Anonymous {
		return err
	}
	p, err := loadPseudonyms(ctx, queries, channel.ID)
	if err != nil || p == nil {
		return err
	}
	if channel.Permissions != 0 {
		channel.SelfID = p.id(principal.UserID)
	}
	if !privileged(principal, channel.Permissions) {
		channel.CreatedBy = p.id(channel.CreatedBy)
	}
	return p.done()
}

// viewMessage is a message as its channel's members see it.
func viewMessage(ctx context.Context, queries db.Querier, message Message) (Message, error) {
	p, err := loadPseudonyms(ctx, queries, message.ChannelID)
	if err != nil {
		return Message{}, err
	}
	p.message(&message)
	return message, p.done()
}

// viewReaction is a reaction in channelID as its members see it.
func viewReaction(ctx context.Context, queries db.Querier, channelID int64, reaction Reaction) (Reaction, error) {
	p, err := loadPseudonyms(ctx, queries, channelID)
	if err != nil {
		return Reaction{}, err
	}
	reaction.UserID = p.id(reaction.UserID)
	return reaction, p.done()
}

// viewChannels is viewChannel for each of channels.
func viewChannels(ctx context.Context, queries db.Querier, principal accessutil.Principal, channels []Channel) error {
	for i := range channels {
		if err := viewChannel(ctx, queries, principal, &channels[i]); err != nil {
			return err
		}
	}
	return nil
}

// privileged is whether a caller sees who is behind an anonymous channel's
// pseudonyms: an admin, or a holder of manage_members.
func privileged(principal accessutil.Principal, perms Perms) bool {
	return principal.IsAdmin || perms.Has(PermManageMembers)
}
