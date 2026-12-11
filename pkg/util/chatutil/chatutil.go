// Package chatutil manages chat channels and who belongs to them (#2415).
//
// A Quark hosts one chat server, and the server has channels. A channel's
// members are rows naming one account or one group, each with a set of
// permissions (Perms), and the built-in everyone group reaches every active
// account. An account's effective set on a channel is the union of every row
// that reaches it; ResolvePerms works it out, and every check in this package
// goes through it. A channel is visible to anyone whose effective set is
// non-empty and a 404 to everyone else. general is seeded with the Member set
// for everyone, can't be deleted, and everyone can't leave it or drop below
// Viewer there.
//
// Changing membership needs PermManageMembers and is bounded without roles:
// you grant only what you hold, and you remove or downgrade only someone
// whose effective set is a strict subset of yours, unless you hold
// PermManageChannel. Only an admin removes or downgrades the creator's row,
// and only an admin may leave a channel that still has members without a
// holder of manage_channel (ErrLastOwner).
//
// Admins do not gain content: a channel they are not in stays out of their
// list unless they ask for every channel, and then it comes with an empty
// set, because its content is end-to-end encrypted and they could not read it
// anyway. They may still manage any channel, past every rule above: rename or
// delete it, and list or change its members. Any active account may create a
// channel and holds every permission on it.
//
// A direct message (#2423) is a channel of KindDirect with no name and a fixed
// set of accounts, each holding the Member set; OpenDirectMessage finds or
// makes the one for a set. It answers only to its members: admins get no
// pass on it, and nothing changes its name or its people.
//
// Every change publishes chat_channel_changed to the channel's members, before
// and after the change; accessutil.FilterEvent keeps it from everyone else.
//
// Channel keys (#2417) are made and shared by clients, never the Quark. A
// channel has key versions; a member holds a version through a grant, the key
// sealed to their X25519 key and signed by whoever granted it. The Quark works
// out who is missing a grant (holders of read_messages with published keys
// lacking a version; read_messages is the only permission that maps to the
// key) and whether the key needs rotating (someone without read_messages holds
// the current version), and tells the members who can act with
// chat_key_needed.
// Membership and key changes are also recorded as channel events, which the
// actor's client signs.
//
// Messages (#2418) are ciphertext under a channel key version; the Quark
// stores, pages and tombstones them and never opens one. Its author may
// replace one's ciphertext (#2426), which sets editedAt and keeps no earlier
// version. Posting, editing and deleting publish chat_message_created,
// chat_message_edited and chat_message_deleted to the channel's
// readers, the holders of read_messages, alone: delegated managers and admins
// who aren't readers hear neither, and like everyone else get
// ErrChannelNotFound for its messages.
//
// Reactions (#2426) are ciphertext too, one row per account, message and
// emoji; the Quark sees who reacted to what and when, not with what. Adding
// one needs add_reactions, removing your own the same, and removing someone
// else's manage_reactions. Both publish chat_reaction_changed to the readers
// alone, and a deleted message's reactions go with its tombstone.
//
// Attachments (#2425) are ciphertext the client sealed under a key the
// message carries. The Quark stores the bytes and which channel and account
// uploaded them, never the name, the media type or the key. Uploading needs
// PermAttachFiles. A post binds the ids it names; until then only the
// uploader can read one back. Deleting the message or the channel removes
// the files.
//
// Read markers (#2424) record how far each account has read in each channel,
// and never move backward. ListChannels counts what is unread past the
// caller's from message ids alone: messages someone else wrote that nobody
// deleted, in channels the caller holds read_messages on. MarkRead moves a
// marker and publishes chat_read_marker_changed to that account's own
// sessions, so reading on one clears the count on the others.
package chatutil

import (
	"bytes"
	"cmp"
	"context"
	"database/sql"
	"encoding/binary"
	"encoding/json"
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
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"github.com/danielgtaylor/huma/v2"
	"golang.org/x/crypto/blake2b"
)

// MaxNameLength and MaxTopicLength cap a channel's name and topic, in
// characters.
const (
	MaxNameLength  = 64
	MaxTopicLength = 512
)

// MaxSlowModeSeconds is the longest slow mode a channel may set: six hours
// between two posts by the same member (#4434).
const MaxSlowModeSeconds = 6 * 60 * 60

// The sentinels' text is written for the app to show, so handlers send it out
// unwrapped. Grants reuse accessutil's ErrGrantTarget and ErrPrincipalNotFound.
var (
	// ErrChannelNotFound reports a channel that doesn't exist or on which the
	// caller's set is empty, so a non-member can't learn a channel's name.
	ErrChannelNotFound error = serverutil.NewHttpError(http.StatusNotFound, "no channel has that id")
	// ErrForbidden reports a member without the permission a change needs.
	ErrForbidden error = serverutil.NewHttpError(http.StatusForbidden, "you don't have the permission this needs in this channel")
	// ErrNotHeld reports granting a permission the caller doesn't hold.
	ErrNotHeld error = serverutil.NewHttpError(http.StatusForbidden, "you can only grant permissions you hold")
	// ErrNotSubset reports removing or downgrading a member whose set isn't a
	// strict subset of the caller's, for a caller without manage_channel.
	ErrNotSubset error = serverutil.NewHttpError(http.StatusForbidden, "you can only remove or demote members who hold less than you do")
	// ErrCreatorRow reports anyone but an admin removing or downgrading the
	// row of the account that created the channel.
	ErrCreatorRow error = serverutil.NewHttpError(http.StatusForbidden, "only an admin can remove or demote the channel's creator")
	// ErrInvalidPerms reports a set of permissions that is unknown or
	// incoherent; the wrapping error names the problem.
	ErrInvalidPerms error = serverutil.NewHttpError(http.StatusUnprocessableEntity, "that set of permissions isn't valid")
	// ErrNoPerms reports giving a member the empty set, which is removing
	// them.
	ErrNoPerms error = serverutil.NewHttpError(http.StatusUnprocessableEntity, "a member needs at least one permission; remove them instead")
	// ErrInvalidName reports a name that is empty, too long, or holds a
	// control character once trimmed.
	ErrInvalidName error = serverutil.NewHttpError(http.StatusBadRequest, "a channel name has 1 to 64 characters and no line breaks or tabs")
	// ErrInvalidTopic reports a topic that is too long.
	ErrInvalidTopic error = serverutil.NewHttpError(http.StatusBadRequest, "a channel topic has at most 512 characters")
	// ErrInvalidSlowMode reports a slow mode below 0 or over
	// MaxSlowModeSeconds, or one set on a direct message.
	ErrInvalidSlowMode error = serverutil.NewHttpError(http.StatusBadRequest, "slow mode is 0 to 21600 seconds")
	// ErrNameTaken reports a name another channel already has, ignoring case.
	ErrNameTaken error = serverutil.NewHttpError(http.StatusConflict, "a channel with that name already exists")
	// ErrDefaultChannel reports deleting general.
	ErrDefaultChannel error = serverutil.NewHttpError(http.StatusBadRequest, "the general channel can't be deleted")
	// ErrDefaultEveryone reports removing everyone from general, or leaving it
	// without read_messages there.
	ErrDefaultEveryone error = serverutil.NewHttpError(http.StatusBadRequest, "everyone stays in the general channel and can always read it")
	// ErrMemberNotFound reports removing an account or group that has no row
	// on the channel.
	ErrMemberNotFound error = serverutil.NewHttpError(http.StatusNotFound, "that account or group isn't a member of this channel")
	// ErrLastOwner reports a member who isn't an admin removing, demoting or
	// leaving as the last holder of manage_channel on a channel that still has
	// members, which would leave no one but admins able to manage it.
	ErrLastOwner error = serverutil.NewHttpError(http.StatusBadRequest, "this would leave no one who can manage the channel; give someone else manage_channel first")
	// ErrAdminOnly reports a member who isn't an admin asking for every
	// channel.
	ErrAdminOnly error = serverutil.NewHttpError(http.StatusForbidden, "only an admin can list every channel")
)

// Perms is a set of chat channel permissions (#2415), stored in
// chat_channel_members.permissions as a bitmask. A bit's meaning is permanent:
// a retired permission keeps its bit forever. The API never shows the
// integer; a Perms travels as a JSON array of names.
//
// Seeing a channel is not a permission: a channel is visible to anyone whose
// effective set on it is non-empty. The message permissions need
// PermReadMessages (Validate); the management ones need nothing, so a
// manage-only set is a delegated manager, who runs a channel without being in
// the conversation or holding its key.
//
// Reserved for a later phase, with no bit yet: pin_messages.
type Perms uint64

// The permissions, in bit order.
const (
	// PermReadMessages sees the channel and reads it: its name, topic,
	// members, history and live messages. The one permission that entitles a
	// key grant (#2417).
	PermReadMessages Perms = 1 << iota
	// PermSendMessages posts a message.
	PermSendMessages
	// PermAddReactions reacts to a message (#2426).
	PermAddReactions
	// PermDeleteMessages deletes other people's messages. Authors may delete
	// their own while they hold PermReadMessages.
	PermDeleteMessages
	// PermManageChannel renames the channel, changes its topic, deletes it.
	PermManageChannel
	// PermManageMembers adds and removes members and edits their sets.
	PermManageMembers
	// PermManageReactions removes other people's reactions (#2426). Anyone
	// with PermAddReactions may remove their own.
	PermManageReactions
	// PermAttachFiles uploads a file into the channel (#2425).
	PermAttachFiles
	// PermMentionEveryone makes @everyone mention every member (#4293).
	// Messages are end-to-end encrypted, so the Quark never sees the
	// mention: each reader's device honors it only when the author holds
	// this bit on the channel.
	PermMentionEveryone
)

// The presets the app offers (#2415). The Quark stores and serves only
// expanded sets and never tells a preset from a custom set; these name the
// sets it seeds and grants.
const (
	PresetViewer    = PermReadMessages
	PresetMember    = PresetViewer | PermSendMessages | PermAddReactions | PermAttachFiles
	PresetModerator = PresetMember | PermDeleteMessages | PermManageReactions | PermManageMembers | PermMentionEveryone
	PresetOwner     = PresetModerator | PermManageChannel
	// PermsAll is every permission.
	PermsAll = PresetOwner
)

// permNames is each permission's name in bit order, as the API and swagger
// speak them.
var permNames = []string{
	"read_messages",
	"send_messages",
	"add_reactions",
	"delete_messages",
	"manage_channel",
	"manage_members",
	"manage_reactions",
	"attach_files",
	"mention_everyone",
}

// ParsePerms reads a list of permission names. An unknown name is
// ErrInvalidPerms; a repeated one is harmless. It checks no dependency; that
// is Validate.
func ParsePerms(names []string) (Perms, error) {
	var perms Perms
	for _, name := range names {
		i := slices.Index(permNames, name)
		if i < 0 {
			return 0, fmt.Errorf("%w: %q is not a permission", ErrInvalidPerms, name)
		}
		perms |= 1 << i
	}
	return perms, nil
}

// Has reports whether p holds every permission in q.
func (p Perms) Has(q Perms) bool { return p&q == q }

// Names lists p's permissions by name in bit order; never nil.
func (p Perms) Names() []string {
	names := []string{}
	for i, name := range permNames {
		if p&(1<<i) != 0 {
			names = append(names, name)
		}
	}
	return names
}

// String is p's names joined by commas.
func (p Perms) String() string { return strings.Join(p.Names(), ",") }

// Validate checks p is a set a member can hold: no bit outside PermsAll, and
// every message permission alongside PermReadMessages, since a client without
// the channel key can't read or encrypt a message. The error wraps
// ErrInvalidPerms and names the missing prerequisite. The empty set passes;
// whether it is allowed is the caller's to say.
func (p Perms) Validate() error {
	if p&^PermsAll != 0 {
		return fmt.Errorf("%w: unknown permission bits", ErrInvalidPerms)
	}
	if p.Has(PermReadMessages) {
		return nil
	}
	for _, needsRead := range []Perms{PermSendMessages, PermAddReactions, PermDeleteMessages, PermManageReactions, PermAttachFiles, PermMentionEveryone} {
		if p.Has(needsRead) {
			return fmt.Errorf("%w: %s needs read_messages", ErrInvalidPerms, needsRead)
		}
	}
	return nil
}

// MarshalJSON writes p as an array of names.
func (p Perms) MarshalJSON() ([]byte, error) { return json.Marshal(p.Names()) }

// UnmarshalJSON reads an array of names with ParsePerms.
func (p *Perms) UnmarshalJSON(data []byte) error {
	var names []string
	if err := json.Unmarshal(data, &names); err != nil {
		return err
	}
	parsed, err := ParsePerms(names)
	if err != nil {
		return err
	}
	*p = parsed
	return nil
}

// Schema describes Perms for OpenAPI 3.1 as an array of permission names.
func (Perms) Schema(_ huma.Registry) *huma.Schema {
	enum := make([]any, len(permNames))
	for i, name := range permNames {
		enum[i] = name
	}
	return &huma.Schema{
		Type:  huma.TypeArray,
		Items: &huma.Schema{Type: huma.TypeString, Enum: enum},
	}
}

// Channel is one channel as the caller sees it.
type Channel struct {
	ID       int64 `json:"id"`
	ServerID int64 `json:"serverId"`
	// Kind is channel, or dm for a direct message (#2423).
	Kind  string `json:"kind" enum:"channel,dm"`
	Name  string `json:"name"`
	Topic string `json:"topic"`
	// IsDefault marks general.
	IsDefault bool `json:"isDefault"`
	// IsPrivate is whether everyone has no row on the channel.
	IsPrivate bool `json:"isPrivate"`
	// Permissions is the caller's effective set: the union of every row that
	// reaches them. Empty for an admin managing a channel they are not in.
	Permissions Perms `json:"permissions"`
	// CreatedBy is the account that created the channel; absent for general
	// and for a channel whose creator was deleted.
	CreatedBy int64     `json:"createdBy,omitempty"`
	CreatedAt time.Time `json:"createdAt"`
	// UnreadCount is how many messages after the caller's read marker someone
	// else wrote and nobody deleted (#2424). It is 0 without read_messages,
	// so 0 on every channel an admin lists without being in it.
	UnreadCount int64 `json:"unreadCount"`
	// BranchUnreadCount is how many side-conversation replies there the
	// caller has not read, in branches they are involved in: they wrote the
	// root or have a live reply (#4349). It counts toward the channel's badge.
	// 0 without read_messages.
	BranchUnreadCount int64 `json:"branchUnreadCount"`
	// OtherBranchUnreadCount is the same count in every other branch, which
	// counts toward nothing unless a reply there mentions the caller, which
	// only their device can tell (#4349). 0 without read_messages.
	OtherBranchUnreadCount int64 `json:"otherBranchUnreadCount"`
	// LastReadMessageID is the caller's read marker there, as PUT
	// /chat/channels/{id}/read leaves it, so a session that missed
	// chat_read_marker_changed can restore it (#3543). It is 0 before the
	// first read and without read_messages.
	LastReadMessageID int64 `json:"lastReadMessageId"`
	// Members are a direct message's accounts, the caller included, by
	// username; absent for a named channel.
	Members []MemberUser `json:"members,omitempty"`
	// Forked marks a direct message started by adding people to an earlier
	// one, whose messages stay there; false for anything else.
	Forked bool `json:"forked,omitempty"`
	// Anonymous marks a channel whose members see each other only by
	// pseudonym (#2949). It is set when the channel is created and never
	// changes; a direct message is never anonymous.
	Anonymous bool `json:"anonymous"`
	// HideHistory marks a channel whose new members read only what is sent
	// from when they joined (#4426), enforced by its keys: a newcomer is never
	// granted a key version made before they joined. False, what every
	// channel did before, gives them the whole history. A direct message
	// never sets it.
	HideHistory bool `json:"hideHistory"`
	// SelfID is the caller's own pseudonym in an anonymous channel they are
	// in, the id the app binds in place of its account id wherever a channel
	// signs or encrypts one. Absent otherwise.
	SelfID int64 `json:"selfId,omitempty"`
	// SlowModeSeconds is how long each member waits between two posts there,
	// replies included, or 0 when slow mode is off (#4434).
	SlowModeSeconds int64 `json:"slowModeSeconds"`
	// SlowModeExempt is whether slow mode leaves the caller out: an admin, or
	// a holder of manage_channel or delete_messages.
	SlowModeExempt bool `json:"slowModeExempt"`
	// NextPostAt is when slow mode next lets the caller post there. Absent
	// when they may post now, are exempt, or slow mode is off.
	NextPostAt *time.Time `json:"nextPostAt,omitempty"`
}

// Member is one row on a channel: an account or a group.
type Member struct {
	// UserID is set for an account.
	UserID int64 `json:"userId,omitempty"`
	// GroupID is set for a group.
	GroupID int64 `json:"groupId,omitempty"`
	// Name is the account's username or the group's name.
	Name string `json:"name"`
	// Builtin marks the everyone group.
	Builtin bool `json:"builtin"`
	// Permissions is this row's set, not anyone's effective one.
	Permissions Perms `json:"permissions"`
	// AvatarUpdatedAt is an account's profile picture version in Unix
	// milliseconds, absent when it has none.
	AvatarUpdatedAt int64 `json:"avatarUpdatedAt,omitempty"`
	// Users are the active accounts in a group, everyone's being every active
	// account. Absent for an account or an empty group, and in an anonymous
	// channel for a caller who is neither an admin nor a holder of
	// manage_members, who gets each account a group reaches as an account
	// row instead.
	Users []MemberUser `json:"users,omitempty"`
	// PseudonymID and Alias are an account's pseudonym and the name it goes
	// by in an anonymous channel (#2949), absent in any other. To a caller
	// who is neither an admin nor a holder of manage_members, UserID and Name
	// are those too, AvatarUpdatedAt is absent, and Permissions is the
	// account's effective set: every active account the rows reach has one
	// such row, whether or not it has a row of its own.
	PseudonymID int64  `json:"pseudonymId,omitempty"`
	Alias       string `json:"alias,omitempty"`
}

// MemberUser is an account inside a group row.
type MemberUser struct {
	ID       int64  `json:"id"`
	Username string `json:"username"`
	// AvatarUpdatedAt is the profile picture version in Unix milliseconds,
	// absent when it has none.
	AvatarUpdatedAt int64 `json:"avatarUpdatedAt,omitempty"`
	// PseudonymID and Alias are as on Member: in an anonymous channel, a
	// caller who isn't privileged gets them as ID and Username too.
	PseudonymID int64  `json:"pseudonymId,omitempty"`
	Alias       string `json:"alias,omitempty"`
}

// ResolvedUser is an active account a channel's rows reach, with its
// effective set.
type ResolvedUser struct {
	UserID   int64
	Username string
	Perms    Perms
}

// ResolvePermsParams names an account and a channel.
type ResolvePermsParams struct {
	Ctx       context.Context
	Database  *db.DatabaseSqlc
	ChannelID int64
	Principal accessutil.Principal
}

// ResolvePermsResult is the account's effective set on the channel.
type ResolvePermsResult struct {
	Perms Perms
}

// ResolvePerms is an account's effective set on a channel: the union of its
// own row, the row of each group it is in, and everyone's row. Empty for a
// non-member, a missing channel, and a principal with no account. Admins get
// no more than their rows give them.
func ResolvePerms(params ResolvePermsParams) (ResolvePermsResult, error) {
	if params.Database == nil {
		return ResolvePermsResult{}, accessutil.ErrNoDatabase
	}
	perms, err := resolvePerms(params.Ctx, params.Database.Queries, params.ChannelID, params.Principal.UserID)
	return ResolvePermsResult{Perms: perms}, err
}

// ListChannelsParams asks for the caller's channels.
type ListChannelsParams struct {
	Ctx       context.Context
	Database  *db.DatabaseSqlc
	Principal accessutil.Principal
	// All adds, for an admin, the channels they are not a member of
	// (ErrAdminOnly for anyone else).
	All bool
}

// ListChannelsResult is the caller's channels, general first, then by name.
type ListChannelsResult struct {
	Channels []Channel `json:"channels"`
}

// ListChannels lists the channels the caller has a non-empty set on, directly,
// through a group, or through everyone, each with that set. Admins get only
// their own channels too, unless they ask for All: then the channels they are
// not in follow, in the same order, with an empty set, so they can manage them
// without reading them. Direct messages come only to their members, with
// their Members filled in.
func ListChannels(params ListChannelsParams) (ListChannelsResult, error) {
	if params.Database == nil {
		return ListChannelsResult{}, accessutil.ErrNoDatabase
	}
	if params.All && !params.Principal.IsAdmin {
		return ListChannelsResult{}, ErrAdminOnly
	}
	rows, err := params.Database.Queries.ListChatChannelsForUser(params.Ctx,
		sql.NullInt64{Int64: params.Principal.UserID, Valid: true})
	if err != nil {
		return ListChannelsResult{}, err
	}
	// One row per membership row: union each channel's, keeping the query's
	// order.
	channels := []Channel{}
	for _, row := range rows {
		if n := len(channels); n > 0 && channels[n-1].ID == row.ID {
			channels[n-1].Permissions |= Perms(row.Permissions)
			continue
		}
		channels = append(channels, Channel{
			ID:              row.ID,
			ServerID:        row.ServerID,
			Kind:            row.Kind,
			Name:            row.Name,
			Topic:           row.Topic,
			IsDefault:       row.IsDefault != 0,
			IsPrivate:       row.IsPrivate != 0,
			Permissions:     Perms(row.Permissions),
			CreatedBy:       row.CreatedBy.Int64,
			CreatedAt:       row.CreatedAt,
			Forked:          row.Forked != 0,
			Anonymous:       row.Anonymous != 0,
			HideHistory:     row.HideHistory != 0,
			SlowModeSeconds: row.SlowModeSeconds,
		})
	}
	for i := range channels {
		if channels[i].Kind != KindDirect {
			continue
		}
		if channels[i].Members, err = directMembers(params.Ctx, params.Database.Queries, channels[i].ID); err != nil {
			return ListChannelsResult{}, err
		}
	}
	if err := attachReadState(params.Ctx, params.Database.Queries, params.Principal.UserID, channels); err != nil {
		return ListChannelsResult{}, err
	}
	if !params.All {
		return ListChannelsResult{Channels: channels}, viewChannels(params.Ctx, params.Database.Queries, params.Principal, channels)
	}
	all, err := params.Database.Queries.ListAllChatChannels(params.Ctx)
	if err != nil {
		return ListChannelsResult{}, err
	}
	for _, row := range all {
		if slices.ContainsFunc(channels, func(c Channel) bool { return c.ID == row.ID }) {
			continue
		}
		channels = append(channels, Channel{
			ID:              row.ID,
			ServerID:        row.ServerID,
			Kind:            row.Kind,
			Name:            row.Name,
			Topic:           row.Topic,
			IsDefault:       row.IsDefault != 0,
			IsPrivate:       row.IsPrivate != 0,
			CreatedBy:       row.CreatedBy.Int64,
			CreatedAt:       row.CreatedAt,
			Anonymous:       row.Anonymous != 0,
			HideHistory:     row.HideHistory != 0,
			SlowModeSeconds: row.SlowModeSeconds,
		})
	}
	return ListChannelsResult{Channels: channels}, viewChannels(params.Ctx, params.Database.Queries, params.Principal, channels)
}

// CreateChannelParams creates a channel owned by the caller.
type CreateChannelParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_channel_changed. Nil skips it.
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	Name      string
	Topic     string
	// Anonymous makes the channel anonymous (#2949), for good.
	Anonymous bool
}

// CreateChannelResult is the new channel.
type CreateChannelResult struct {
	Channel Channel
}

// CreateChannel creates a private channel on the Quark's server and gives the
// caller every permission on it. The name is trimmed and must be unique
// ignoring case (ErrNameTaken). An anonymous channel stays anonymous: nothing
// changes that later.
func CreateChannel(params CreateChannelParams) (CreateChannelResult, error) {
	name, topic, err := validate(params.Name, params.Topic)
	if err != nil {
		return CreateChannelResult{}, err
	}
	if params.Database == nil {
		return CreateChannelResult{}, accessutil.ErrNoDatabase
	}
	if params.Principal.UserID == 0 {
		return CreateChannelResult{}, accessutil.ErrPrincipalNotFound
	}
	creator := sql.NullInt64{Int64: params.Principal.UserID, Valid: true}
	var row db.ChatChannel
	err = db.InTx(params.Ctx, params.Database.Db, func(q db.Querier) error {
		var err error
		var anonymous int64
		if params.Anonymous {
			anonymous = 1
		}
		row, err = q.CreateChatChannel(params.Ctx, db.CreateChatChannelParams{Name: name, Topic: topic, CreatedBy: creator, Anonymous: anonymous})
		if err != nil {
			return err
		}
		return q.SetChatChannelUserMember(params.Ctx, db.SetChatChannelUserMemberParams{
			ChannelID: row.ID, UserID: creator, Permissions: int64(PermsAll),
		})
	})
	if sqlutil.IsUniqueConstraintErr(err) {
		return CreateChannelResult{}, ErrNameTaken
	}
	if err != nil {
		return CreateChannelResult{}, err
	}
	publish(params.EventBus, row.ID, []int64{params.Principal.UserID})
	channel := channelFromRow(row, PermsAll, true)
	err = viewChannel(params.Ctx, params.Database.Queries, params.Principal, &channel)
	return CreateChannelResult{Channel: channel}, err
}

// UpdateChannelParams renames a channel, changes its topic, sets its slow
// mode, or turns hiding its history from new members on or off. A nil field
// is left as it is.
type UpdateChannelParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_channel_changed, and chat_key_needed when members
	// are now owed versions. Nil skips both.
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	ChannelID int64
	Name      *string
	Topic     *string
	// SlowModeSeconds is how long each member waits between two posts, 0 to
	// MaxSlowModeSeconds, 0 turning slow mode off (#4434).
	SlowModeSeconds *int64
	// HideHistory turns hiding earlier messages from new members on or off
	// (#4426).
	HideHistory *bool
}

// UpdateChannelResult is the channel as it now stands.
type UpdateChannelResult struct {
	Channel Channel
}

// UpdateChannel renames a channel, changes its topic, sets its slow mode, or
// turns hiding its history from new members on or off, for a holder of
// manage_channel or an admin. A slow mode outside 0 to MaxSlowModeSeconds is
// ErrInvalidSlowMode. Turning hiding on lets everyone already in keep the
// whole history, and only those who join later start from a new key version.
// Turning it off takes nothing back, and makes anyone who joined while it was
// on pending for the earlier versions too (#4426). Anyone with an empty set
// who isn't an admin gets
// ErrChannelNotFound, and a member without manage_channel ErrForbidden. A
// direct message is ErrChannelNotFound to everyone outside it, admins
// included, and ErrDirectMessage to its members, here and in DeleteChannel
// and SetMember.
func UpdateChannel(params UpdateChannelParams) (UpdateChannelResult, error) {
	if params.Database == nil {
		return UpdateChannelResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	current, perms, err := authorize(params.Ctx, queries, params.Principal, params.ChannelID, PermManageChannel)
	if err != nil {
		return UpdateChannelResult{}, err
	}
	name, topic, slowMode := current.Name, current.Topic, current.SlowModeSeconds
	if params.Name != nil {
		name = *params.Name
	}
	if params.Topic != nil {
		topic = *params.Topic
	}
	if params.SlowModeSeconds != nil {
		slowMode = *params.SlowModeSeconds
	}
	if name, topic, err = validate(name, topic); err != nil {
		return UpdateChannelResult{}, err
	}
	if slowMode < 0 || slowMode > MaxSlowModeSeconds {
		return UpdateChannelResult{}, ErrInvalidSlowMode
	}
	audience, err := memberIDs(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return UpdateChannelResult{}, err
	}
	var row db.ChatChannel
	err = db.InTx(params.Ctx, params.Database.Db, func(q db.Querier) error {
		var err error
		row, err = q.UpdateChatChannel(params.Ctx, db.UpdateChatChannelParams{
			ID: params.ChannelID, Name: name, Topic: topic, SlowModeSeconds: slowMode,
		})
		if err != nil {
			return err
		}
		if params.HideHistory == nil || *params.HideHistory == (row.HideHistory != 0) {
			return nil
		}
		row, err = setHideHistory(params.Ctx, q, params.ChannelID, *params.HideHistory)
		return err
	})
	if sqlutil.IsUniqueConstraintErr(err) {
		return UpdateChannelResult{}, ErrNameTaken
	}
	if err != nil {
		return UpdateChannelResult{}, err
	}
	private, err := isPrivate(params.Ctx, queries, row.ID)
	if err != nil {
		return UpdateChannelResult{}, err
	}
	publish(params.EventBus, row.ID, audience)
	if _, err := notifyChannel(params.Ctx, queries, params.EventBus, row.ID); err != nil {
		return UpdateChannelResult{}, err
	}
	channel := channelFromRow(row, perms, private)
	err = viewChannel(params.Ctx, queries, params.Principal, &channel)
	return UpdateChannelResult{Channel: channel}, err
}

// DeleteChannelParams deletes a channel.
type DeleteChannelParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_channel_changed. Nil skips it.
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	ChannelID int64
	// DataDir is the Quark's data directory (storageutil.GetDataDir). Empty
	// skips removing attachment files.
	DataDir string
}

// DeleteChannelResult reports the deleted channel.
type DeleteChannelResult struct {
	ChannelID int64
}

// DeleteChannel deletes a channel and its members, for a holder of
// manage_channel or an admin. general can't be deleted (ErrDefaultChannel).
// When DataDir is set, the channel's attachment files go with it. An empty
// DataDir leaves them, which is what a caller that has none does. Access
// errors are UpdateChannel's.
func DeleteChannel(params DeleteChannelParams) (DeleteChannelResult, error) {
	if params.Database == nil {
		return DeleteChannelResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	current, _, err := authorize(params.Ctx, queries, params.Principal, params.ChannelID, PermManageChannel)
	if err != nil {
		return DeleteChannelResult{}, err
	}
	if current.IsDefault != 0 {
		return DeleteChannelResult{}, ErrDefaultChannel
	}
	audience, err := memberIDs(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return DeleteChannelResult{}, err
	}
	var attachmentIDs []string
	if params.DataDir != "" {
		attachmentIDs, err = queries.ListChatAttachmentIDsByChannel(params.Ctx, params.ChannelID)
		if err != nil {
			return DeleteChannelResult{}, err
		}
	}
	if _, err := queries.DeleteChatChannel(params.Ctx, params.ChannelID); err != nil {
		return DeleteChannelResult{}, err
	}
	if params.DataDir != "" {
		// The channel row is already gone. A file that will not delete is
		// logged and the members still hear the channel went away.
		if err := RemoveChannelAttachmentFiles(RemoveChannelAttachmentFilesParams{
			DataDir: params.DataDir, ChannelID: params.ChannelID, IDs: attachmentIDs,
		}); err != nil {
			log.Printf("chat: remove attachments for channel %d: %v", params.ChannelID, err)
		}
	}
	publish(params.EventBus, params.ChannelID, audience)
	return DeleteChannelResult{ChannelID: params.ChannelID}, nil
}

// ListMembersParams asks who belongs to a channel.
type ListMembersParams struct {
	Ctx       context.Context
	Database  *db.DatabaseSqlc
	Principal accessutil.Principal
	ChannelID int64
	// DataDir is the Quark's data directory, where profile pictures are
	// (storageutil.GetDataDir).
	DataDir string
}

// ListMembersResult is a channel's rows: groups first, then accounts, each by
// name.
type ListMembersResult struct {
	Members []Member `json:"members"`
	// Event is the member_set or member_removed event SetMember and
	// RemoveMember recorded, for the caller to sign; absent from ListMembers.
	Event *ChannelEvent `json:"event,omitempty"`
}

// ListMembers lists a channel's rows, each group with the active accounts in
// it, for anyone with a non-empty set on the channel, delegated managers
// included, or an admin. Anyone else gets ErrChannelNotFound. In an anonymous
// channel each account carries its pseudonym and alias, and a caller who is
// neither an admin nor a holder of manage_members sees only those, with no
// group's accounts: every account the rows reach is its own row.
func ListMembers(params ListMembersParams) (ListMembersResult, error) {
	if params.Database == nil {
		return ListMembersResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	channel, perms, err := authorize(params.Ctx, queries, params.Principal, params.ChannelID, 0)
	if err != nil {
		return ListMembersResult{}, err
	}
	p, err := pseudonymsOf(params.Ctx, queries, channel)
	if err != nil {
		return ListMembersResult{}, err
	}
	result, err := listMembers(params.Ctx, queries, params.ChannelID, params.DataDir)
	if err != nil {
		return ListMembersResult{}, err
	}
	p.members(&result, privileged(params.Principal, perms))
	return result, p.done()
}

// SetMemberParams gives one account or group a set on a channel. Exactly one
// of UserID and GroupID is set.
type SetMemberParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_channel_changed, and chat_key_needed when a member
	// now lacks a key the holders can fill. Nil skips both.
	EventBus    *eventbus.Bus
	Principal   accessutil.Principal
	ChannelID   int64
	UserID      int64
	GroupID     int64
	Permissions Perms
	// DataDir is where profile pictures are, for the returned members.
	DataDir string
}

// SetMember adds an account or group to a channel, or replaces its row's set,
// and returns the channel's members as they now stand. The set must be
// coherent and non-empty (ErrInvalidPerms, ErrNoPerms). It answers to a holder
// of manage_members, within the escalation bound, or an admin: granting a
// permission the caller lacks is ErrNotHeld; taking one away from a row is a
// downgrade, allowed only when the target's set is a strict subset of the
// caller's or the caller holds manage_channel (ErrNotSubset), and never on
// the creator's row (ErrCreatorRow). everyone keeps read_messages on general
// (ErrDefaultEveryone). Other access errors are UpdateChannel's; the account
// must be active and the group must exist (accessutil.ErrPrincipalNotFound).
func SetMember(params SetMemberParams) (ListMembersResult, error) {
	if (params.UserID == 0) == (params.GroupID == 0) {
		return ListMembersResult{}, accessutil.ErrGrantTarget
	}
	if err := params.Permissions.Validate(); err != nil {
		return ListMembersResult{}, err
	}
	if params.Permissions == 0 {
		return ListMembersResult{}, ErrNoPerms
	}
	if params.Database == nil {
		return ListMembersResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	channel, callerPerms, err := authorize(params.Ctx, queries, params.Principal, params.ChannelID, PermManageMembers)
	if err != nil {
		return ListMembersResult{}, err
	}
	p, err := pseudonymsOf(params.Ctx, queries, channel)
	if err != nil {
		return ListMembersResult{}, err
	}
	params.UserID = p.user(params.UserID)
	if err := ensurePrincipal(params.Ctx, queries, params.UserID, params.GroupID); err != nil {
		return ListMembersResult{}, err
	}
	if channel.IsDefault != 0 && params.GroupID != 0 && !params.Permissions.Has(PresetViewer) {
		everyone, err := isEveryone(params.Ctx, queries, params.GroupID)
		if err != nil {
			return ListMembersResult{}, err
		}
		if everyone {
			return ListMembersResult{}, ErrDefaultEveryone
		}
	}
	if !params.Principal.IsAdmin {
		if params.Permissions&^callerPerms != 0 {
			return ListMembersResult{}, ErrNotHeld
		}
		row, err := memberRow(params.Ctx, queries, params.ChannelID, params.UserID, params.GroupID)
		if err != nil {
			return ListMembersResult{}, err
		}
		if row&^params.Permissions != 0 {
			if err := mayDemote(params.Ctx, queries, params.Principal, channel, callerPerms, params.UserID, row); err != nil {
				return ListMembersResult{}, err
			}
		}
	}
	before, err := memberIDs(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return ListMembersResult{}, err
	}
	err = keepingAnOwner(params.Ctx, params.Database, params.Principal, params.ChannelID, func(q db.Querier) error {
		if params.UserID != 0 {
			return q.SetChatChannelUserMember(params.Ctx, db.SetChatChannelUserMemberParams{
				ChannelID:   params.ChannelID,
				UserID:      sql.NullInt64{Int64: params.UserID, Valid: true},
				Permissions: int64(params.Permissions),
			})
		}
		return q.SetChatChannelGroupMember(params.Ctx, db.SetChatChannelGroupMemberParams{
			ChannelID:   params.ChannelID,
			GroupID:     sql.NullInt64{Int64: params.GroupID, Valid: true},
			Permissions: int64(params.Permissions),
		})
	})
	if err != nil {
		return ListMembersResult{}, err
	}
	payload, err := memberPayload(params.Ctx, queries, p, params.UserID, params.GroupID, params.Permissions)
	if err != nil {
		return ListMembersResult{}, err
	}
	return afterMembershipChange(params.Ctx, queries, params.EventBus, params.ChannelID, before, params.DataDir,
		EventMemberSet, params.Principal, payload, p)
}

// RemoveMemberParams removes one account's or group's row from a channel.
// Exactly one of UserID and GroupID is set.
type RemoveMemberParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_channel_changed, and chat_key_needed when the key
	// now needs rotating. Nil skips both.
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	ChannelID int64
	UserID    int64
	GroupID   int64
	// DataDir is where profile pictures are, for the returned members.
	DataDir string
}

// RemoveMember removes a row from a channel and returns the channel's members
// as they now stand. Any member may remove their own account's row, which is
// leaving. Removing anyone else needs manage_members and the same bound as a
// downgrade in SetMember (ErrNotSubset, ErrCreatorRow); admins are exempt.
// everyone can't be removed from general (ErrDefaultEveryone), and a principal
// with no row is ErrMemberNotFound. Nobody leaves or is removed from a direct
// message (ErrDirectMessage). Other access errors are UpdateChannel's.
func RemoveMember(params RemoveMemberParams) (ListMembersResult, error) {
	if (params.UserID == 0) == (params.GroupID == 0) {
		return ListMembersResult{}, accessutil.ErrGrantTarget
	}
	if params.Database == nil {
		return ListMembersResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	// A pseudonym is mapped before anything is checked, and one nobody holds
	// stays a negative id, so the answer is the one any stranger's id gets.
	p, err := loadPseudonyms(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return ListMembersResult{}, err
	}
	params.UserID = p.user(params.UserID)
	leaving := params.UserID != 0 && params.UserID == params.Principal.UserID
	required := PermManageMembers
	if leaving {
		required = 0
	}
	channel, callerPerms, err := authorize(params.Ctx, queries, params.Principal, params.ChannelID, required)
	if err != nil {
		return ListMembersResult{}, err
	}
	if channel.Kind == KindDirect {
		// Leaving needs no permission, so authorize let it through.
		return ListMembersResult{}, ErrDirectMessage
	}
	if channel.IsDefault != 0 && params.GroupID != 0 {
		everyone, err := isEveryone(params.Ctx, queries, params.GroupID)
		if err != nil {
			return ListMembersResult{}, err
		}
		if everyone {
			return ListMembersResult{}, ErrDefaultEveryone
		}
	}
	row, err := memberRow(params.Ctx, queries, params.ChannelID, params.UserID, params.GroupID)
	if err != nil {
		return ListMembersResult{}, err
	}
	if row == 0 {
		return ListMembersResult{}, ErrMemberNotFound
	}
	if !leaving && !params.Principal.IsAdmin {
		if err := mayDemote(params.Ctx, queries, params.Principal, channel, callerPerms, params.UserID, row); err != nil {
			return ListMembersResult{}, err
		}
	}
	before, err := memberIDs(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return ListMembersResult{}, err
	}
	payload, err := memberPayload(params.Ctx, queries, p, params.UserID, params.GroupID, 0)
	if errors.Is(err, sql.ErrNoRows) {
		return ListMembersResult{}, ErrMemberNotFound
	}
	if err != nil {
		return ListMembersResult{}, err
	}
	err = keepingAnOwner(params.Ctx, params.Database, params.Principal, params.ChannelID, func(q db.Querier) error {
		var deleted int64
		var err error
		if params.UserID != 0 {
			deleted, err = q.DeleteChatChannelUserMember(params.Ctx, db.DeleteChatChannelUserMemberParams{
				ChannelID: params.ChannelID,
				UserID:    sql.NullInt64{Int64: params.UserID, Valid: true},
			})
		} else {
			deleted, err = q.DeleteChatChannelGroupMember(params.Ctx, db.DeleteChatChannelGroupMemberParams{
				ChannelID: params.ChannelID,
				GroupID:   sql.NullInt64{Int64: params.GroupID, Valid: true},
			})
		}
		if err == nil && deleted == 0 {
			err = ErrMemberNotFound
		}
		return err
	})
	if err != nil {
		return ListMembersResult{}, err
	}
	return afterMembershipChange(params.Ctx, queries, params.EventBus, params.ChannelID, before, params.DataDir,
		EventMemberRemoved, params.Principal, payload, p)
}

// Sizes a stored chat identity must have (#2416). The public keys are X25519
// and Ed25519, and the salts are libsodium's crypto_pwhash_SALTBYTES. A
// wrapped key is nonce, ciphertext and tag, which the Quark can't open, so it
// is only bounded.
const (
	PublicKeyBytes      = 32
	SaltBytes           = 16
	MaxWrappedKeyBytes  = 512
	MaxKdfParamsBytes   = 512
	MaxKeysRequestBytes = 8 << 10
)

var (
	// ErrKeysNotFound reports an account with no chat identity yet, or asking
	// for the public keys of an account that doesn't exist or isn't active.
	ErrKeysNotFound error = serverutil.NewHttpError(http.StatusNotFound, "no chat keys for that account")
	// ErrInvalidKeys reports keys of the wrong size or shape.
	ErrInvalidKeys error = serverutil.NewHttpError(http.StatusBadRequest, "chat keys have the wrong size or shape")
)

// Keys is an account's stored chat identity: its public keys, and its private
// seeds wrapped on the client under the login password and, optionally, the
// recovery phrase. The Quark stores the bytes and never opens them. Byte
// fields travel as base64.
type Keys struct {
	BoxPublicKey      []byte `json:"boxPublicKey"`
	SignPublicKey     []byte `json:"signPublicKey"`
	WrappedByPassword []byte `json:"wrappedByPassword"`
	SaltPw            []byte `json:"saltPw"`
	// WrappedByPhrase and SaltRp are both present or both absent.
	WrappedByPhrase []byte `json:"wrappedByPhrase,omitempty"`
	SaltRp          []byte `json:"saltRp,omitempty"`
	// KdfParams is the client's JSON object recording the Argon2id cost.
	KdfParams json.RawMessage `json:"kdfParams"`
	CreatedAt time.Time       `json:"createdAt"`
	UpdatedAt time.Time       `json:"updatedAt"`
}

// PublicKeys is the half of an account's chat identity anyone signed in may
// read.
type PublicKeys struct {
	UserID        int64  `json:"userId"`
	BoxPublicKey  []byte `json:"boxPublicKey"`
	SignPublicKey []byte `json:"signPublicKey"`
}

// ValidateKeys checks the sizes and shape of keys a client sent, so a
// malformed upload is refused before anything is stored.
func ValidateKeys(keys Keys) error {
	wrapped := func(b []byte) bool { return len(b) > 0 && len(b) <= MaxWrappedKeyBytes }
	var params map[string]any
	switch {
	case len(keys.BoxPublicKey) != PublicKeyBytes, len(keys.SignPublicKey) != PublicKeyBytes,
		!wrapped(keys.WrappedByPassword), len(keys.SaltPw) != SaltBytes,
		(keys.WrappedByPhrase == nil) != (keys.SaltRp == nil),
		keys.WrappedByPhrase != nil && (!wrapped(keys.WrappedByPhrase) || len(keys.SaltRp) != SaltBytes),
		len(keys.KdfParams) > MaxKdfParamsBytes, json.Unmarshal(keys.KdfParams, &params) != nil, params == nil:
		return ErrInvalidKeys
	}
	return nil
}

// GetKeysParams asks for an account's own stored chat identity.
type GetKeysParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
}

// GetKeysResult is the account's stored chat identity.
type GetKeysResult struct {
	Keys Keys
}

// GetKeys returns an account's own chat identity, wrapped seeds included, or
// ErrKeysNotFound. Serve it only to that account.
func GetKeys(params GetKeysParams) (GetKeysResult, error) {
	row, err := params.Queries.GetUserChatKeys(params.Ctx, params.UserID)
	if errors.Is(err, sql.ErrNoRows) {
		return GetKeysResult{}, ErrKeysNotFound
	}
	if err != nil {
		return GetKeysResult{}, err
	}
	return GetKeysResult{Keys: keysFromRow(row)}, nil
}

// PutKeysParams creates or replaces an account's chat identity. Queries may
// be a transaction's, so account recovery can store re-wrapped keys in the
// same transaction that resets the password.
type PutKeysParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
	Keys    Keys
}

// PutKeysResult is the identity as stored.
type PutKeysResult struct {
	Keys Keys
}

// PutKeys validates and stores an account's chat identity, replacing any it
// had. A new X25519 key drops the account's key grants, which were sealed to
// the old one; call NotifyKeyNeeded afterward so members refill them. A new
// identity also clears the keys the account published for each anonymous
// channel, which were derived from the old one.
func PutKeys(params PutKeysParams) (PutKeysResult, error) {
	if err := ValidateKeys(params.Keys); err != nil {
		return PutKeysResult{}, err
	}
	k := params.Keys
	// Grants sealed to an old X25519 key can't be opened any more, so they go
	// and the account becomes pending again: members refill them, history
	// included.
	existing, err := params.Queries.GetUserChatKeys(params.Ctx, params.UserID)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return PutKeysResult{}, err
	}
	if err == nil && !bytes.Equal(existing.BoxPublicKey, k.BoxPublicKey) {
		if err := params.Queries.DeleteUserChatKeyGrants(params.Ctx, sql.NullInt64{Int64: params.UserID, Valid: true}); err != nil {
			return PutKeysResult{}, fmt.Errorf("drop chat key grants: %w", err)
		}
	}
	// The keys published for each anonymous channel are derived from the
	// identity (#2949), so a new one makes them stale: the app publishes them
	// again, derived from the new one.
	if err != nil || !bytes.Equal(existing.BoxPublicKey, k.BoxPublicKey) || !bytes.Equal(existing.SignPublicKey, k.SignPublicKey) {
		if err := params.Queries.ClearChatChannelPseudonymKeysForUser(params.Ctx, params.UserID); err != nil {
			return PutKeysResult{}, fmt.Errorf("clear channel keys: %w", err)
		}
	}
	row, err := params.Queries.UpsertUserChatKeys(params.Ctx, db.UpsertUserChatKeysParams{
		UserID:            params.UserID,
		BoxPublicKey:      k.BoxPublicKey,
		SignPublicKey:     k.SignPublicKey,
		WrappedByPassword: k.WrappedByPassword,
		SaltPw:            k.SaltPw,
		WrappedByPhrase:   k.WrappedByPhrase,
		SaltRp:            k.SaltRp,
		KdfParams:         string(k.KdfParams),
	})
	if err != nil {
		return PutKeysResult{}, fmt.Errorf("store chat keys: %w", err)
	}
	return PutKeysResult{Keys: keysFromRow(row)}, nil
}

// GetPublicKeysParams asks for another account's public chat keys.
type GetPublicKeysParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
}

// GetPublicKeysResult is the account's public chat keys.
type GetPublicKeysResult struct {
	PublicKeys PublicKeys
}

// GetPublicKeys returns an active account's public chat keys, and never its
// wrapped seeds, or ErrKeysNotFound.
func GetPublicKeys(params GetPublicKeysParams) (GetPublicKeysResult, error) {
	row, err := params.Queries.GetUserChatPublicKeys(params.Ctx, params.UserID)
	if errors.Is(err, sql.ErrNoRows) {
		return GetPublicKeysResult{}, ErrKeysNotFound
	}
	if err != nil {
		return GetPublicKeysResult{}, err
	}
	return GetPublicKeysResult{PublicKeys: PublicKeys{
		UserID:        row.UserID,
		BoxPublicKey:  row.BoxPublicKey,
		SignPublicKey: row.SignPublicKey,
	}}, nil
}

// Sizes a key grant must have (#2417). A sealed channel key is the 32-byte
// XChaCha20-Poly1305 key plus the 48 bytes crypto_box_seal adds; a signature is
// Ed25519's 64 bytes.
const (
	SealedKeyBytes = 80
	SignatureBytes = 64
	// MaxGrantsPerUpload bounds one UploadGrants call.
	MaxGrantsPerUpload = 256
	// MaxEventsPage is the most events ListEvents returns at once.
	MaxEventsPage = 200
	// MaxGrantsRequestBytes caps a grant upload's body.
	MaxGrantsRequestBytes = 128 << 10
)

// Event kinds a channel's system events carry.
const (
	EventMemberSet     = "member_set"
	EventMemberRemoved = "member_removed"
	EventKeyCreated    = "key_created"
)

var (
	// ErrNotHolder reports granting a key version the caller holds no grant
	// for.
	ErrNotHolder error = serverutil.NewHttpError(http.StatusForbidden, "you don't hold that version of the channel key")
	// ErrVersionConflict reports creating a key version that isn't the next
	// one, usually because another member created it first.
	ErrVersionConflict error = serverutil.NewHttpError(http.StatusConflict, "another member already created that key version")
	// ErrRotationNotNeeded reports creating a key version after the first
	// while nobody outside the channel holds the current one.
	ErrRotationNotNeeded error = serverutil.NewHttpError(http.StatusConflict, "the channel key doesn't need rotating")
	// ErrRegenerateForbidden reports a member who isn't an admin asking to
	// create the next key version without a rotation (#3455).
	ErrRegenerateForbidden error = serverutil.NewHttpError(http.StatusForbidden, "only an admin can regenerate a channel's keys")
	// ErrInvalidGrant reports a grant of the wrong size, or for an account
	// that isn't a member with published chat keys.
	ErrInvalidGrant error = serverutil.NewHttpError(http.StatusBadRequest, "that key grant is malformed or names someone who can't receive it")
	// ErrGrantSignature reports a grant whose signature doesn't verify
	// against the caller's published signing key.
	ErrGrantSignature error = serverutil.NewHttpError(http.StatusBadRequest, "that key grant's signature doesn't match your chat keys")
	// ErrGrantNotFound reports rejecting a grant the caller doesn't have.
	ErrGrantNotFound error = serverutil.NewHttpError(http.StatusNotFound, "you have no grant of that key version")
	// ErrEventNotFound reports an event that doesn't exist on the channel or
	// wasn't the caller's to sign.
	ErrEventNotFound error = serverutil.NewHttpError(http.StatusNotFound, "no event with that id for you to sign")
	// ErrEventSigned reports signing an event that already has a signature.
	ErrEventSigned error = serverutil.NewHttpError(http.StatusConflict, "that event is already signed")
)

// KeyVersion is one version of a channel's key. The key itself never reaches
// the Quark.
type KeyVersion struct {
	Version int64 `json:"version"`
	// CreatedBy is absent when the account that created it was deleted.
	CreatedBy int64     `json:"createdBy,omitempty"`
	CreatedAt time.Time `json:"createdAt"`
}

// KeyGrant is one version of a channel key sealed to one member. Byte fields
// travel as base64.
type KeyGrant struct {
	Version int64 `json:"version"`
	UserID  int64 `json:"userId"`
	// SealedKey is crypto_box_seal of the channel key to the member's X25519
	// key.
	SealedKey []byte `json:"sealedKey"`
	// GrantedBy is absent when the granter's account was deleted.
	GrantedBy int64 `json:"grantedBy,omitempty"`
	// GranterSignKey is the granter's published Ed25519 key when the grant was
	// uploaded, which Signature verifies against.
	GranterSignKey []byte `json:"granterSignKey"`
	// Signature is the granter's Ed25519 signature over the grant's canonical
	// bytes (docs/chat-security.md).
	Signature []byte    `json:"signature"`
	CreatedAt time.Time `json:"createdAt"`
}

// GrantUpload is one grant a client sealed and signed.
type GrantUpload struct {
	Version   int64  `json:"version"`
	UserID    int64  `json:"userId"`
	SealedKey []byte `json:"sealedKey"`
	Signature []byte `json:"signature"`
}

// GrantMessage is the bytes a grant's signature covers (#2417):
//
//	"quark-chat-grant-v1" 0x00 || be64(channelId) || be64(version) ||
//	be64(recipientUserId) || BLAKE2b-256(sealedKey)
//
// It must match the app's ChatCrypto.grantMessage byte for byte.
func GrantMessage(channelID, version, userID int64, sealedKey []byte) []byte {
	msg := append([]byte("quark-chat-grant-v1"), 0)
	for _, n := range []int64{channelID, version, userID} {
		msg = binary.BigEndian.AppendUint64(msg, uint64(n))
	}
	sum := blake2b.Sum256(sealedKey)
	return append(msg, sum[:]...)
}

// PendingGrant is a member missing a version of the key, and the X25519 key to
// seal it to.
type PendingGrant struct {
	Version      int64  `json:"version"`
	UserID       int64  `json:"userId"`
	BoxPublicKey []byte `json:"boxPublicKey"`
}

// ChannelEvent is a membership or key change, shown as a system line. The
// Quark writes Payload, a JSON object; the actor's client signs it afterward
// (SignEvent), and an event without a signature is shown as unverified.
type ChannelEvent struct {
	ID        int64 `json:"id"`
	ChannelID int64 `json:"channelId"`
	// Kind is member_set, member_removed or key_created.
	Kind string `json:"kind"`
	// ActorID is who made the change; absent once that account is deleted.
	// In an anonymous channel it is the actor's pseudonym, which is also what
	// the signature covers.
	ActorID int64 `json:"actorId,omitempty"`
	// Payload is the JSON the signature covers, byte for byte: for a member
	// change {"userId"|"groupId", "name", "permissions"}, for a key {"version"}.
	// In an anonymous channel an account's userId and name are its pseudonym
	// and its alias at the time.
	Payload string `json:"payload"`
	// Signature and SignerSignKey are both absent until the actor signs.
	Signature     []byte    `json:"signature,omitempty"`
	SignerSignKey []byte    `json:"signerSignKey,omitempty"`
	CreatedAt     time.Time `json:"createdAt"`
}

// GetChannelKeysParams asks for a channel's key versions and the caller's own
// grants.
type GetChannelKeysParams struct {
	Ctx       context.Context
	Database  *db.DatabaseSqlc
	Principal accessutil.Principal
	ChannelID int64
}

// GetChannelKeysResult is what a member needs to open a channel.
type GetChannelKeysResult struct {
	// CurrentVersion is the newest version, 0 before any exists: the first
	// member client to open the channel then creates version 1.
	CurrentVersion int64        `json:"currentVersion"`
	Versions       []KeyVersion `json:"versions"`
	// Grants are the caller's own, one per version it has been given.
	Grants []KeyGrant `json:"grants"`
	// RotationNeeded is set when someone holding the current version no longer
	// holds read_messages; the next member client online creates the next one.
	RotationNeeded bool `json:"rotationNeeded"`
}

// GetChannelKeys returns a channel's key versions and the caller's grants,
// for holders of read_messages only: anyone else, delegated managers and
// admins included, gets ErrChannelNotFound.
func GetChannelKeys(params GetChannelKeysParams) (GetChannelKeysResult, error) {
	if params.Database == nil {
		return GetChannelKeysResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	if err := requireMember(params.Ctx, queries, params.Principal, params.ChannelID); err != nil {
		return GetChannelKeysResult{}, err
	}
	state, err := loadKeyState(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return GetChannelKeysResult{}, err
	}
	rows, err := queries.ListChatKeyGrantsForUser(params.Ctx, db.ListChatKeyGrantsForUserParams{
		ChannelID: params.ChannelID, UserID: sql.NullInt64{Int64: params.Principal.UserID, Valid: true},
	})
	if err != nil {
		return GetChannelKeysResult{}, err
	}
	grants := make([]KeyGrant, 0, len(rows))
	for _, row := range rows {
		grants = append(grants, grantFromRow(row))
	}
	p, err := loadPseudonyms(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return GetChannelKeysResult{}, err
	}
	p.keys(state.versions, grants)
	return GetChannelKeysResult{
		CurrentVersion: state.current,
		Versions:       state.versions,
		Grants:         grants,
		RotationNeeded: state.rotationNeeded(),
	}, p.done()
}

// ListPendingGrantsParams asks what grants the caller could fill.
type ListPendingGrantsParams struct {
	Ctx       context.Context
	Database  *db.DatabaseSqlc
	Principal accessutil.Principal
	ChannelID int64
}

// ListPendingGrantsResult is the grants the caller can fill, by version then
// account.
type ListPendingGrantsResult struct {
	Pending        []PendingGrant `json:"pending"`
	CurrentVersion int64          `json:"currentVersion"`
	RotationNeeded bool           `json:"rotationNeeded"`
}

// ListPendingGrants lists the members, directly, through a group or through
// everyone, who have published chat keys but lack a version of the channel key
// the caller holds. Needs read_messages; access errors are GetChannelKeys'.
func ListPendingGrants(params ListPendingGrantsParams) (ListPendingGrantsResult, error) {
	if params.Database == nil {
		return ListPendingGrantsResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	if err := requireMember(params.Ctx, queries, params.Principal, params.ChannelID); err != nil {
		return ListPendingGrantsResult{}, err
	}
	state, err := loadKeyState(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return ListPendingGrantsResult{}, err
	}
	p, err := loadPseudonyms(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return ListPendingGrantsResult{}, err
	}
	pending := []PendingGrant{}
	for _, grant := range state.pending() {
		if state.holders[grant.Version][params.Principal.UserID] {
			grant.UserID = p.id(grant.UserID)
			pending = append(pending, grant)
		}
	}
	// By version then pseudonym, so the order says nothing of account ids.
	slices.SortFunc(pending, func(a, b PendingGrant) int {
		return cmp.Or(cmp.Compare(a.Version, b.Version), cmp.Compare(a.UserID, b.UserID))
	})
	return ListPendingGrantsResult{Pending: pending, CurrentVersion: state.current, RotationNeeded: state.rotationNeeded()}, p.done()
}

// UploadGrantsParams stores grants the caller sealed and signed.
type UploadGrantsParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_key_granted. Nil skips it.
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	ChannelID int64
	Grants    []GrantUpload
}

// UploadGrantsResult is the stored grant for each upload: the caller's, or
// the one that got there first.
type UploadGrantsResult struct {
	Grants []KeyGrant `json:"grants"`
}

// UploadGrants stores grants from a member who holds each version, to members
// with published chat keys. The first grant for a member and version wins and
// later ones are ignored. In a channel that hides its history, a version made
// before the recipient joined is ErrInvalidGrant (#4426). The caller's
// published signing key is recorded with each grant. Publishes chat_key_granted to the recipients. In an anonymous
// channel a grant names, and its signature covers, the recipient's pseudonym;
// an account id there is ErrInvalidGrant. There the signing key is the one the
// caller published for the channel, and a grant is sealed to the recipient's
// channel key (#2949).
func UploadGrants(params UploadGrantsParams) (UploadGrantsResult, error) {
	if len(params.Grants) == 0 || len(params.Grants) > MaxGrantsPerUpload {
		return UploadGrantsResult{}, ErrInvalidGrant
	}
	if params.Database == nil {
		return UploadGrantsResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	if err := requireMember(params.Ctx, queries, params.Principal, params.ChannelID); err != nil {
		return UploadGrantsResult{}, err
	}
	p, err := loadPseudonyms(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return UploadGrantsResult{}, err
	}
	signKey, err := callerSignKey(params.Ctx, queries, params.Principal, p)
	if err != nil {
		return UploadGrantsResult{}, err
	}
	state, err := loadKeyState(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return UploadGrantsResult{}, err
	}
	recipients := make([]int64, 0, len(params.Grants))
	for _, g := range params.Grants {
		recipient := p.user(g.UserID)
		if !state.holders[g.Version][params.Principal.UserID] {
			return UploadGrantsResult{}, ErrNotHolder
		}
		// In a channel that hides its history, a version made before the
		// recipient joined is not theirs to hold (#4426).
		if !validGrant(g.SealedKey, g.Signature) || state.boxKeys[recipient] == nil || (p != nil && g.UserID > 0) ||
			g.Version < state.firstVersion(recipient) {
			return UploadGrantsResult{}, ErrInvalidGrant
		}
		if !grantSigned(signKey, params.ChannelID, g) {
			return UploadGrantsResult{}, ErrGrantSignature
		}
		recipients = append(recipients, recipient)
	}
	stored := make([]KeyGrant, 0, len(params.Grants))
	for i, g := range params.Grants {
		g.UserID = recipients[i]
		row, err := insertGrant(params.Ctx, queries, params.ChannelID, g, params.Principal.UserID, signKey)
		if err != nil {
			return UploadGrantsResult{}, err
		}
		stored = append(stored, grantFromRow(row))
	}
	p.keys(nil, stored)
	publishTo(params.EventBus, eventbus.EventChatKeyGranted, params.ChannelID, recipients)
	return UploadGrantsResult{Grants: stored}, p.done()
}

// RejectGrantParams drops the caller's own grant of one key version.
type RejectGrantParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_key_needed, so a holder refills the grant. Nil
	// skips it.
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	ChannelID int64
	Version   int64
}

// RejectGrantResult is the version the caller is pending for again.
type RejectGrantResult struct {
	Version int64 `json:"version"`
}

// RejectGrant lets a recipient drop a grant addressed to them that they can't
// open or verify (#2486). Grants are first-write-wins, so without this a
// member could squat a victim's grant with a signed but useless sealed key.
// The caller is pending again, and the holders hear chat_key_needed. A grant
// the caller doesn't have is ErrGrantNotFound; access errors are
// GetChannelKeys'.
func RejectGrant(params RejectGrantParams) (RejectGrantResult, error) {
	if params.Database == nil {
		return RejectGrantResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	if err := requireMember(params.Ctx, queries, params.Principal, params.ChannelID); err != nil {
		return RejectGrantResult{}, err
	}
	n, err := queries.DeleteChatKeyGrant(params.Ctx, db.DeleteChatKeyGrantParams{
		ChannelID: params.ChannelID, Version: params.Version,
		UserID: sql.NullInt64{Int64: params.Principal.UserID, Valid: true},
	})
	if err != nil {
		return RejectGrantResult{}, err
	}
	if n == 0 {
		return RejectGrantResult{}, ErrGrantNotFound
	}
	if _, err := notifyChannel(params.Ctx, queries, params.EventBus, params.ChannelID); err != nil {
		return RejectGrantResult{}, err
	}
	return RejectGrantResult{Version: params.Version}, nil
}

// CreateKeyVersionParams creates the next version of a channel's key, with the
// caller's own grant of it.
type CreateKeyVersionParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_key_needed, since the other members now lack the
	// new version. Nil skips it.
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	ChannelID int64
	// Version must be one more than the newest, or 1 for a channel with none.
	Version   int64
	SealedKey []byte
	Signature []byte
	// Regenerate lets an admin create the next version even when rotation
	// isn't needed (#3455). A non-admin is ErrRegenerateForbidden. The
	// ordinary route leaves this false.
	Regenerate bool
}

// CreateKeyVersionResult is the new version, the caller's grant and the
// key_created event for the caller to sign.
type CreateKeyVersionResult struct {
	Version KeyVersion   `json:"version"`
	Grant   KeyGrant     `json:"grant"`
	Event   ChannelEvent `json:"event"`
}

// CreateKeyVersion lets any member start a channel's key, or rotate it once
// rotation is needed (ErrRotationNotNeeded otherwise), storing the caller's
// grant of the new key with it; the caller then fills the other members'
// grants through UploadGrants. With Regenerate set, an admin who holds
// read_messages may create that next version even when rotation isn't
// needed (#3455); anyone else is ErrRegenerateForbidden. A version that isn't the
// next one is ErrVersionConflict, so two clients racing to rotate leave one
// winner. Access errors are GetChannelKeys'.
func CreateKeyVersion(params CreateKeyVersionParams) (CreateKeyVersionResult, error) {
	if !validGrant(params.SealedKey, params.Signature) {
		return CreateKeyVersionResult{}, ErrInvalidGrant
	}
	if params.Database == nil {
		return CreateKeyVersionResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	if err := requireMember(params.Ctx, queries, params.Principal, params.ChannelID); err != nil {
		return CreateKeyVersionResult{}, err
	}
	// In an anonymous channel the caller's own grant is signed over their
	// pseudonym, made here, before the transaction, if it is their first,
	// with the key they published for the channel.
	p, err := loadPseudonyms(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return CreateKeyVersionResult{}, err
	}
	own := GrantUpload{Version: params.Version, UserID: p.id(params.Principal.UserID), SealedKey: params.SealedKey, Signature: params.Signature}
	if err := p.done(); err != nil {
		return CreateKeyVersionResult{}, err
	}
	signKey, err := callerSignKey(params.Ctx, queries, params.Principal, p)
	if err != nil {
		return CreateKeyVersionResult{}, err
	}
	if !grantSigned(signKey, params.ChannelID, own) {
		return CreateKeyVersionResult{}, ErrGrantSignature
	}
	own.UserID = params.Principal.UserID
	// A non-member already failed requireMember. A member who isn't an
	// admin cannot use Regenerate; the ordinary route leaves it false.
	if params.Regenerate && !params.Principal.IsAdmin {
		return CreateKeyVersionResult{}, ErrRegenerateForbidden
	}
	var result CreateKeyVersionResult
	err = db.InTx(params.Ctx, params.Database.Db, func(q db.Querier) error {
		// Lock before reading, so a second creator waits under busy_timeout
		// and then answers ErrVersionConflict. A read that comes first fails
		// SQLITE_BUSY the moment it tries to write (#3188).
		if err := q.LockChatChannel(params.Ctx, params.ChannelID); err != nil {
			return err
		}
		state, err := loadKeyState(params.Ctx, q, params.ChannelID)
		if err != nil {
			return err
		}
		if params.Version != int64(len(state.versions))+1 {
			return ErrVersionConflict
		}
		// Only a removal rotates the key (#2485): without one, a member could
		// mint versions at will and bury the channel's history under them.
		// An admin regenerating a stuck channel is the exception (#3455),
		// and that route is rate-limited with this one.
		if state.current > 0 && !state.rotationNeeded() && !params.Regenerate {
			return ErrRotationNotNeeded
		}
		actor := sql.NullInt64{Int64: params.Principal.UserID, Valid: true}
		key, err := q.CreateChatChannelKey(params.Ctx, db.CreateChatChannelKeyParams{
			ChannelID: params.ChannelID, Version: params.Version, CreatedBy: actor,
		})
		if err != nil {
			return err
		}
		if err := recordJoins(params.Ctx, q, params.ChannelID, state, params.Version); err != nil {
			return err
		}
		grant, err := insertGrant(params.Ctx, q, params.ChannelID, own, params.Principal.UserID, signKey)
		if err != nil {
			return err
		}
		event, err := recordEvent(params.Ctx, q, params.ChannelID, EventKeyCreated, params.Principal.UserID, keyEventPayload{Version: params.Version})
		if err != nil {
			return err
		}
		result = CreateKeyVersionResult{Version: versionFromRow(key), Grant: grantFromRow(grant), Event: event}
		return nil
	})
	if sqlutil.IsUniqueConstraintErr(err) {
		return CreateKeyVersionResult{}, ErrVersionConflict
	}
	if err != nil {
		return CreateKeyVersionResult{}, err
	}
	if _, err := notifyChannel(params.Ctx, queries, params.EventBus, params.ChannelID); err != nil {
		return CreateKeyVersionResult{}, err
	}
	result.Version.CreatedBy = p.id(result.Version.CreatedBy)
	result.Grant.UserID, result.Grant.GrantedBy = p.id(result.Grant.UserID), p.id(result.Grant.GrantedBy)
	result.Event.ActorID = p.id(result.Event.ActorID)
	return result, p.done()
}

// ListEventsParams pages a channel's system events.
type ListEventsParams struct {
	Ctx       context.Context
	Database  *db.DatabaseSqlc
	Principal accessutil.Principal
	ChannelID int64
	// After is the last event id already seen; 0 starts at the beginning.
	After int64
	// Limit is capped at MaxEventsPage; 0 means MaxEventsPage.
	Limit int64
}

// ListEventsResult is a page of events, oldest first.
type ListEventsResult struct {
	Events []ChannelEvent `json:"events"`
}

// ListEvents pages a channel's membership and key events for a member.
// Access errors are GetChannelKeys'.
func ListEvents(params ListEventsParams) (ListEventsResult, error) {
	if params.Database == nil {
		return ListEventsResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	if err := requireMember(params.Ctx, queries, params.Principal, params.ChannelID); err != nil {
		return ListEventsResult{}, err
	}
	limit := params.Limit
	if limit <= 0 || limit > MaxEventsPage {
		limit = MaxEventsPage
	}
	rows, err := queries.ListChatChannelEvents(params.Ctx, db.ListChatChannelEventsParams{
		ChannelID: params.ChannelID, ID: params.After, Limit: limit,
	})
	if err != nil {
		return ListEventsResult{}, err
	}
	p, err := loadPseudonyms(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return ListEventsResult{}, err
	}
	events := make([]ChannelEvent, 0, len(rows))
	for _, row := range rows {
		event := eventFromRow(row)
		event.ActorID = p.id(event.ActorID)
		events = append(events, event)
	}
	return ListEventsResult{Events: events}, p.done()
}

// SignEventParams attaches the actor's signature to an event.
type SignEventParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_channel_changed, so members showing the event as
	// unverified refetch it (#2418). Nil skips it.
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	ChannelID int64
	EventID   int64
	Signature []byte
}

// SignEventResult is the event as now stored.
type SignEventResult struct {
	Event ChannelEvent
}

// SignEvent stores the caller's signature on an event the caller made, once,
// with the caller's published signing key beside it, and tells the members with
// chat_channel_changed. In an anonymous channel that key is the one the caller
// published for the channel (#2949). An event that isn't the caller's is ErrEventNotFound,
// and one already signed ErrEventSigned. The actor needn't be a member any
// more: leaving, or an admin managing a channel they are not in, makes an event
// its actor can only sign from outside (#2422). Anyone else learns nothing,
// since only the actor's own events answer anything but ErrEventNotFound.
func SignEvent(params SignEventParams) (SignEventResult, error) {
	if len(params.Signature) != SignatureBytes {
		return SignEventResult{}, ErrInvalidGrant
	}
	if params.Database == nil {
		return SignEventResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	if params.Principal.UserID == 0 {
		return SignEventResult{}, ErrEventNotFound
	}
	p, err := loadPseudonyms(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return SignEventResult{}, err
	}
	// Someone with no pseudonym in an anonymous channel made none of its
	// events, and learns no more than anyone else.
	if p != nil {
		if _, held := p.byUser[params.Principal.UserID]; !held {
			return SignEventResult{}, ErrEventNotFound
		}
	}
	signKey, err := callerSignKey(params.Ctx, queries, params.Principal, p)
	if err != nil {
		return SignEventResult{}, err
	}
	signed, err := queries.SignChatChannelEvent(params.Ctx, db.SignChatChannelEventParams{
		Signature: params.Signature, SignerSignKey: signKey, ID: params.EventID, ChannelID: params.ChannelID,
		ActorID: sql.NullInt64{Int64: params.Principal.UserID, Valid: true},
	})
	if err != nil {
		return SignEventResult{}, err
	}
	row, err := queries.GetChatChannelEvent(params.Ctx, db.GetChatChannelEventParams{ID: params.EventID, ChannelID: params.ChannelID})
	switch {
	case errors.Is(err, sql.ErrNoRows) || (err == nil && row.ActorID.Int64 != params.Principal.UserID):
		return SignEventResult{}, ErrEventNotFound
	case err != nil:
		return SignEventResult{}, err
	case signed == 0:
		return SignEventResult{}, ErrEventSigned
	}
	members, err := memberIDs(params.Ctx, queries, params.ChannelID)
	if err != nil {
		log.Printf("chat: event %d signed but not announced: %v", params.EventID, err)
	}
	announce(params.Ctx, queries, params.EventBus, params.ChannelID, members)
	event := eventFromRow(row)
	event.ActorID = p.id(event.ActorID)
	return SignEventResult{Event: event}, p.done()
}

// NotifyKeyNeededParams asks the Quark to look for grants that need filling.
type NotifyKeyNeededParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	EventBus *eventbus.Bus
}

// NotifyKeyNeededResult names the channels chat_key_needed went out for.
type NotifyKeyNeededResult struct {
	ChannelIDs []int64
}

// NotifyKeyNeeded publishes chat_key_needed, for every channel where a member
// with published chat keys lacks a version or the key needs rotating, to the
// members who hold a version and so can fill it. Clients also check when they
// open a channel, so a missed event only delays a grant.
func NotifyKeyNeeded(params NotifyKeyNeededParams) (NotifyKeyNeededResult, error) {
	if params.Database == nil {
		return NotifyKeyNeededResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	ids, err := queries.ListChatChannelIDs(params.Ctx)
	if err != nil {
		return NotifyKeyNeededResult{}, err
	}
	notified := []int64{}
	for _, id := range ids {
		sent, err := notifyChannel(params.Ctx, queries, params.EventBus, id)
		if err != nil {
			return NotifyKeyNeededResult{}, err
		}
		if sent {
			notified = append(notified, id)
		}
	}
	return NotifyKeyNeededResult{ChannelIDs: notified}, nil
}

// PublishChannelsChangedParams asks for every channel's members to be told
// it changed.
type PublishChannelsChangedParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	EventBus *eventbus.Bus
}

// PublishChannelsChanged publishes chat_channel_changed for every channel to
// its members, for a change made underneath the chat, such as a restore from
// a backup (#2428). Each open client reloads its channels and members, and
// WatchKeyNeeds asks the key holders to fill any grant the change left out.
// Call it once the change has committed. A nil bus publishes nothing.
func PublishChannelsChanged(params PublishChannelsChangedParams) error {
	if params.EventBus == nil {
		return nil
	}
	if params.Database == nil {
		return accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	ids, err := queries.ListChatChannelIDs(params.Ctx)
	if err != nil {
		return err
	}
	for _, id := range ids {
		members, err := memberIDs(params.Ctx, queries, id)
		if err != nil {
			return err
		}
		announce(params.Ctx, queries, params.EventBus, id, members)
	}
	return nil
}

// WatchKeyNeedsParams runs the Quark's key-need watcher.
type WatchKeyNeedsParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	EventBus *eventbus.Bus
}

// WatchKeyNeeds runs NotifyKeyNeeded whenever membership may have changed
// underneath a channel: access_changed (a group gained or lost an account),
// account_changed (an account was created, approved, turned off or deleted),
// and chat_channel_changed. It returns when Ctx is done; run it in its own
// goroutine for the life of the server.
func WatchKeyNeeds(params WatchKeyNeedsParams) {
	if params.EventBus == nil || params.Database == nil {
		return
	}
	events, unsubscribe := params.EventBus.Subscribe("chat-key-needs")
	defer unsubscribe()
	for {
		select {
		case <-params.Ctx.Done():
			return
		case evt, ok := <-events:
			if !ok {
				return
			}
			switch evt.Kind {
			case eventbus.EventAccessChanged, eventbus.EventAccountChanged, eventbus.EventChatChannelChanged,
				eventbus.EventResync:
				// ponytail: every membership event scans every channel again. Fine
				// for a household; debounce if bursts ever show up.
				if _, err := NotifyKeyNeeded(NotifyKeyNeededParams(params)); err != nil {
					log.Printf("[chatutil] key needs: %v", err)
				}
			}
		}
	}
}

// Message limits (#2418). A message's ciphertext is the NonceBytes nonce,
// the encrypted body and the 16-byte tag, so anything shorter than
// MinCiphertext can't be one.
const (
	NonceBytes         = 24
	MaxCiphertextBytes = 16 << 10
	MinCiphertextBytes = NonceBytes + 16
	// MaxMessageRequestBytes caps a post's body: the ciphertext in base64
	// plus room for the JSON around it.
	MaxMessageRequestBytes = 24 << 10
	// MaxClientMessageIDBytes caps the id a client names a send with: a
	// UUID is 36.
	MaxClientMessageIDBytes = 64
	// DefaultMessagesPage and MaxMessagesPage bound one ListMessages page.
	DefaultMessagesPage = 50
	MaxMessagesPage     = 200
)

var (
	// ErrMessageTooLarge reports ciphertext over MaxCiphertextBytes.
	ErrMessageTooLarge error = serverutil.NewHttpError(http.StatusRequestEntityTooLarge, "a message can be at most 16 KiB once encrypted")
	// ErrInvalidMessage reports ciphertext too short to be one, or a key
	// version the channel doesn't have.
	ErrInvalidMessage error = serverutil.NewHttpError(http.StatusBadRequest, "a message needs ciphertext under one of the channel's key versions")
	// ErrInvalidClientMessageID reports a client message id over
	// MaxClientMessageIDBytes.
	ErrInvalidClientMessageID error = serverutil.NewHttpError(http.StatusBadRequest, "a client message id can be at most 64 bytes")
	// ErrReadOnly reports a post from a member without send_messages.
	ErrReadOnly error = serverutil.NewHttpError(http.StatusForbidden, "you can read this channel but not send messages in it")
	// ErrMessageNotFound reports a message that doesn't exist or is in a
	// channel the caller doesn't read.
	ErrMessageNotFound error = serverutil.NewHttpError(http.StatusNotFound, "no message has that id")
	// ErrNotMessageAuthor reports deleting someone else's message without
	// delete_messages.
	ErrNotMessageAuthor error = serverutil.NewHttpError(http.StatusForbidden, "only its author or a member with delete_messages can delete a message")
	// ErrDuplicateMessage reports a post whose nonce the channel already
	// holds under that key version (#2487): a replay of another message,
	// deleted ones included, or a client reusing a nonce.
	ErrDuplicateMessage error = serverutil.NewHttpError(http.StatusConflict, "this channel already has a message with that nonce; encrypt it again to send it")
	// ErrRootNotFound reports a reply whose root doesn't exist or is in
	// another channel (#4345). A root the caller can't read is in a channel
	// they don't read, so it is this too.
	ErrRootNotFound error = serverutil.NewHttpError(http.StatusNotFound, "no message in this channel has that id to reply to")
	// ErrNestedReply reports a reply to a message that is itself a reply:
	// side conversations are one level deep.
	ErrNestedReply error = serverutil.NewHttpError(http.StatusConflict, "a reply in a side conversation can't start one of its own")
	// ErrPollReply reports a poll posted as a reply in a side conversation.
	ErrPollReply error = serverutil.NewHttpError(http.StatusBadRequest, "a poll can't be posted in a side conversation")
	// ErrSlowMode reports a post sooner after the poster's previous one in
	// the channel than its slow mode allows (#4434). PostMessage returns it
	// as a *SlowModeError, which says when they may post again.
	ErrSlowMode error = serverutil.NewHttpError(http.StatusTooManyRequests, "slow mode is on in this channel; wait before posting again")
)

// SlowModeError is ErrSlowMode with the time slow mode next lets the poster
// post.
type SlowModeError struct {
	NextPostAt time.Time
}

// Error is ErrSlowMode's message.
func (e *SlowModeError) Error() string { return ErrSlowMode.Error() }

// Unwrap is ErrSlowMode, so errors.Is matches it.
func (e *SlowModeError) Unwrap() error { return ErrSlowMode }

// Message is one stored chat message. The Quark sees who sent it, when, and
// under which key version, never what it says. Byte fields travel as base64.
type Message struct {
	ID        int64 `json:"id"`
	ChannelID int64 `json:"channelId"`
	// AuthorID is absent once the author's account is deleted.
	AuthorID   int64 `json:"authorId,omitempty"`
	KeyVersion int64 `json:"keyVersion"`
	// Ciphertext is nonce || XChaCha20-Poly1305 output under the channel key
	// of KeyVersion, with the channel id and key version as additional data
	// (docs/chat-security.md). Absent once deleted.
	Ciphertext []byte     `json:"ciphertext,omitempty"`
	CreatedAt  time.Time  `json:"createdAt"`
	EditedAt   *time.Time `json:"editedAt,omitempty"`
	DeletedAt  *time.Time `json:"deletedAt,omitempty"`
	// RootID is the channel message a side conversation's reply belongs to
	// (#4345), absent on a channel message. Ciphertext of a reply carries it
	// in its additional data too.
	RootID int64 `json:"rootId,omitempty"`
	// Reactions are the message's reactions, oldest first, in a
	// ListMessages page. A deleted message has none: they go with its
	// ciphertext.
	Reactions []Reaction `json:"reactions,omitempty"`
	// Poll is set when the message is a poll (#3893): its settings, whether
	// it is closed, and in a ListMessages page the answers the caller may
	// see. A deleted poll has none of it.
	Poll *Poll `json:"poll,omitempty"`
	// Branch summarizes the message's side conversation in a ListMessages
	// page (#4346). It is absent when no reply to it is live.
	Branch *Branch `json:"branch,omitempty"`
}

// Branch is a channel message's side conversation as the channel sees it
// (#4346): how many of its replies are live and when the newest of them was
// posted. Both follow from root_id, so they say nothing it did not.
type Branch struct {
	ReplyCount  int64     `json:"replyCount"`
	LastReplyAt time.Time `json:"lastReplyAt"`
	// UnreadCount is how many live replies after the caller's marker in the
	// branch someone else wrote (#4349).
	UnreadCount int64 `json:"unreadCount"`
	// Involved is whether the caller wrote the root or has a live reply in
	// the branch, which is when its unread replies count toward the channel's
	// badge (#4349).
	Involved bool `json:"involved"`
}

// PostMessageParams posts ciphertext to a channel.
type PostMessageParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_message_created. Nil skips it.
	EventBus   *eventbus.Bus
	Principal  accessutil.Principal
	ChannelID  int64
	KeyVersion int64
	Ciphertext []byte
	// ClientMessageID, when set, is the client's own name for this send
	// (#3531). A retry encrypts the text again under a fresh nonce, so this,
	// not the ciphertext, is what tells the Quark it already has the message.
	ClientMessageID string
	// Poll, when set, makes the message a poll with these settings (#3893),
	// stored in the same transaction as the message.
	Poll *PollSettings
	// AttachmentIDs names files already uploaded to the channel by the caller
	// and not yet bound to a message. Empty leaves the post unchanged.
	AttachmentIDs []string
	// RootID, when set, posts the message as a reply in the side conversation
	// of that channel message (#4345).
	RootID int64
	// DataDir holds the poll voter key an anonymous poll's answers need.
	DataDir string
}

// PostMessageResult is the message as stored.
type PostMessageResult struct {
	Message Message
	// Repeated is true when the caller had already posted this message,
	// under the same ClientMessageID or as exactly this ciphertext, so
	// nothing new was stored or announced and Message is the first post: a
	// retried request, not a second message.
	Repeated bool
}

// PostMessage stores a message from a member holding send_messages and sends
// it to the channel's readers as chat_message_created. Ciphertext over the cap
// is ErrMessageTooLarge, a reader without send_messages gets ErrReadOnly, and
// anyone without read_messages, delegated managers and admins included,
// ErrChannelNotFound. A nonce the channel already holds under KeyVersion is
// ErrDuplicateMessage, unless the caller is repeating its own live post byte
// for byte, which returns that post as Repeated. So does a ClientMessageID the
// caller already sent to the channel, whatever the ciphertext, deleted posts
// included: the retry of a send the user deleted stays deleted. A poll whose
// closesAt is not after the post, or is more than MaxPollClosesAfter ahead,
// is ErrPollClosesAt. That check runs only once the message row is in, so a
// retry of a post already stored comes back as Repeated even when the close
// time on the retry would no longer pass. AttachmentIDs, when set, are bound
// to the new message in that same transaction. More than
// MaxAttachmentsPerMessage is ErrTooManyAttachments, an id that is not 64
// lowercase hex characters is ErrInvalidAttachment, and an id that is
// missing, in another channel, uploaded by someone else, or already bound is
// ErrAttachmentNotFound, which stores nothing. A retry already treated as
// Repeated does not fail when those ids are bound to that same message, nor
// when that message was deleted and its attachment rows went with it. Ids
// bound to a different message are ErrAttachmentNotFound. RootID, when set,
// makes the post a reply in that message's side conversation (#4345): a root
// that is missing or in another channel is ErrRootNotFound, one that is itself
// a reply ErrNestedReply, and a poll ErrPollReply. A deleted root is fine.
// In a channel with slow mode (#4434), a post sooner than SlowModeSeconds
// after the caller's previous one there, reply or deleted message included,
// is a *SlowModeError and stores nothing, unless the caller is exempt
// (Channel.SlowModeExempt). A retry the Quark already has is Repeated before
// slow mode is judged.
func PostMessage(params PostMessageParams) (PostMessageResult, error) {
	if len(params.Ciphertext) > MaxCiphertextBytes {
		return PostMessageResult{}, ErrMessageTooLarge
	}
	if len(params.Ciphertext) < MinCiphertextBytes {
		return PostMessageResult{}, ErrInvalidMessage
	}
	if len(params.ClientMessageID) > MaxClientMessageIDBytes {
		return PostMessageResult{}, ErrInvalidClientMessageID
	}
	if err := validateAttachmentIDs(params.AttachmentIDs); err != nil {
		return PostMessageResult{}, err
	}
	if params.RootID != 0 && params.Poll != nil {
		return PostMessageResult{}, ErrPollReply
	}
	if params.Database == nil {
		return PostMessageResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	perms, err := memberPerms(params.Ctx, queries, params.Principal, params.ChannelID)
	if err != nil {
		return PostMessageResult{}, err
	}
	if !perms.Has(PermSendMessages) {
		return PostMessageResult{}, ErrReadOnly
	}
	if len(params.AttachmentIDs) > 0 && !perms.Has(PermAttachFiles) {
		return PostMessageResult{}, ErrCannotAttach
	}
	if err := checkRoot(params.Ctx, queries, params.ChannelID, params.RootID); err != nil {
		return PostMessageResult{}, err
	}
	versions, err := queries.ListChatChannelKeys(params.Ctx, params.ChannelID)
	if err != nil {
		return PostMessageResult{}, err
	}
	if !slices.ContainsFunc(versions, func(k db.ChatChannelKey) bool { return k.Version == params.KeyVersion }) {
		return PostMessageResult{}, ErrInvalidMessage
	}
	var row db.ChatMessage
	err = db.InTx(params.Ctx, params.Database.Db, func(tx db.Querier) error {
		var err error
		row, err = tx.CreateChatMessage(params.Ctx, db.CreateChatMessageParams{
			ChannelID:  params.ChannelID,
			AuthorID:   sql.NullInt64{Int64: params.Principal.UserID, Valid: true},
			KeyVersion: params.KeyVersion,
			Ciphertext: params.Ciphertext,
			Nonce:      params.Ciphertext[:NonceBytes],
			ClientMessageID: sql.NullString{
				String: params.ClientMessageID, Valid: params.ClientMessageID != "",
			},
			RootID: sql.NullInt64{Int64: params.RootID, Valid: params.RootID != 0},
		})
		if err != nil {
			return err
		}
		// A retry hits the unique index on the insert above and never gets
		// here, so slow mode does not refuse it. Ids it already bound are
		// checked on that path.
		if err := checkSlowMode(params.Ctx, tx, params.Principal, perms, row); err != nil {
			return err
		}
		if err := bindMessageAttachments(params.Ctx, tx, params, row.ID); err != nil {
			return err
		}
		if params.Poll == nil {
			return nil
		}
		// A retry never gets here, so its close time is not judged again (#3944).
		if err := pollClosesAt(params.Poll.ClosesAt, time.Now()); err != nil {
			return err
		}
		closesAt := sql.NullTime{Valid: params.Poll.ClosesAt != nil}
		if closesAt.Valid {
			closesAt.Time = params.Poll.ClosesAt.UTC()
		}
		return tx.CreateChatPoll(params.Ctx, db.CreateChatPollParams{
			MessageID:         row.ID,
			ClosesAt:          closesAt,
			AllowChange:       params.Poll.AllowChange,
			Anonymous:         params.Poll.Anonymous,
			ResultsAfterClose: params.Poll.ResultsAfterClose,
		})
	})
	if sqlutil.IsUniqueConstraintErr(err) {
		result, err := repeatedPost(params)
		if err != nil {
			return PostMessageResult{}, err
		}
		if err := repeatedAttachments(params.Ctx, queries, params, result.Message); err != nil {
			return PostMessageResult{}, err
		}
		if result.Message, err = withPoll(params.Ctx, queries, params.DataDir, params.Principal.UserID, result.Message); err != nil {
			return PostMessageResult{}, err
		}
		result.Message, err = viewMessage(params.Ctx, queries, result.Message)
		return result, err
	}
	if err != nil {
		return PostMessageResult{}, err
	}
	message, err := withPoll(params.Ctx, queries, params.DataDir, params.Principal.UserID, messageFromRow(row))
	if err != nil {
		return PostMessageResult{}, err
	}
	if message, err = viewMessage(params.Ctx, queries, message); err != nil {
		return PostMessageResult{}, err
	}
	if err := publishMessage(params.Ctx, queries, params.EventBus, eventbus.EventChatMessageCreated, message); err != nil {
		log.Printf("chat: message %d stored but not announced: %v", row.ID, err)
	}
	return PostMessageResult{Message: message}, nil
}

// ListMessagesParams pages a channel's messages. Forward pages after After;
// otherwise the page ends before Before, or at the newest when Before is 0.
type ListMessagesParams struct {
	Ctx       context.Context
	Database  *db.DatabaseSqlc
	Principal accessutil.Principal
	ChannelID int64
	Before    int64
	After     int64
	Forward   bool
	// Limit is capped at MaxMessagesPage; 0 means DefaultMessagesPage.
	Limit int64
	// DataDir holds the poll voter key an anonymous poll's answers need.
	DataDir string
}

// ListMessagesResult is a page of messages, oldest first, tombstones
// included, each with its reactions, its side conversation's Branch when it
// has live replies, and, for a poll, the answers the caller may see.
type ListMessagesResult struct {
	Messages []Message `json:"messages"`
}

// ListMessages pages a channel's messages for a holder of read_messages.
// Access errors are GetChannelKeys'.
func ListMessages(params ListMessagesParams) (ListMessagesResult, error) {
	if params.Database == nil {
		return ListMessagesResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	if _, err := memberPerms(params.Ctx, queries, params.Principal, params.ChannelID); err != nil {
		return ListMessagesResult{}, err
	}
	start, err := historyStart(params.Ctx, queries, params.ChannelID, params.Principal.UserID)
	if err != nil {
		return ListMessagesResult{}, err
	}
	messages, err := pageMessages(params.Forward, params.Before, params.After, params.Limit,
		func(id, limit int64) ([]db.ChatMessage, error) {
			return queries.ListChatMessagesBefore(params.Ctx, db.ListChatMessagesBeforeParams{ChannelID: params.ChannelID, KeyVersion: start, ID: id, Limit: limit})
		},
		func(id, limit int64) ([]db.ChatMessage, error) {
			return queries.ListChatMessagesAfter(params.Ctx, db.ListChatMessagesAfterParams{ChannelID: params.ChannelID, KeyVersion: start, ID: id, Limit: limit})
		})
	if err != nil {
		return ListMessagesResult{}, err
	}
	if err := attachReactions(params.Ctx, queries, params.ChannelID, messages); err != nil {
		return ListMessagesResult{}, err
	}
	if err := attachPolls(params.Ctx, queries, params.DataDir, params.ChannelID, params.Principal.UserID, messages); err != nil {
		return ListMessagesResult{}, err
	}
	if err := attachBranches(params.Ctx, queries, params.Principal.UserID, params.ChannelID, messages); err != nil {
		return ListMessagesResult{}, err
	}
	p, err := loadPseudonyms(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return ListMessagesResult{}, err
	}
	for i := range messages {
		p.message(&messages[i])
	}
	return ListMessagesResult{Messages: messages}, p.done()
}

// ListRepliesParams pages the side conversation of one channel message, its
// root. Before, After, Forward and Limit work as ListMessagesParams' do.
type ListRepliesParams struct {
	Ctx       context.Context
	Database  *db.DatabaseSqlc
	Principal accessutil.Principal
	MessageID int64
	Before    int64
	After     int64
	Forward   bool
	// Limit is capped at MaxMessagesPage; 0 means DefaultMessagesPage.
	Limit int64
}

// ListReplies pages the replies to a message (#4345), oldest first,
// tombstones included, each with its reactions, for a holder of read_messages
// on the message's channel. A message that doesn't exist or that the caller
// doesn't read is ErrMessageNotFound, admins included. A message no one
// replied to, a deleted one among them, has an empty page.
func ListReplies(params ListRepliesParams) (ListMessagesResult, error) {
	if params.Database == nil {
		return ListMessagesResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	root, _, err := readableMessage(params.Ctx, queries, params.Principal, params.MessageID)
	if err != nil {
		return ListMessagesResult{}, err
	}
	rootID := sql.NullInt64{Int64: root.ID, Valid: true}
	start, err := historyStart(params.Ctx, queries, root.ChannelID, params.Principal.UserID)
	if err != nil {
		return ListMessagesResult{}, err
	}
	messages, err := pageMessages(params.Forward, params.Before, params.After, params.Limit,
		func(id, limit int64) ([]db.ChatMessage, error) {
			return queries.ListChatRepliesBefore(params.Ctx, db.ListChatRepliesBeforeParams{RootID: rootID, KeyVersion: start, ID: id, Limit: limit})
		},
		func(id, limit int64) ([]db.ChatMessage, error) {
			return queries.ListChatRepliesAfter(params.Ctx, db.ListChatRepliesAfterParams{RootID: rootID, KeyVersion: start, ID: id, Limit: limit})
		})
	if err != nil {
		return ListMessagesResult{}, err
	}
	// A reply is never a poll (ErrPollReply), so only reactions are filled in.
	if err := attachReactions(params.Ctx, queries, root.ChannelID, messages); err != nil {
		return ListMessagesResult{}, err
	}
	p, err := loadPseudonyms(params.Ctx, queries, root.ChannelID)
	if err != nil {
		return ListMessagesResult{}, err
	}
	for i := range messages {
		p.message(&messages[i])
	}
	return ListMessagesResult{Messages: messages}, p.done()
}

// ListBranchesParams pages a channel's side conversations (#4351). Before is
// the NextBefore of the page above, 0 for the newest.
type ListBranchesParams struct {
	Ctx       context.Context
	Database  *db.DatabaseSqlc
	Principal accessutil.Principal
	ChannelID int64
	Before    int64
	// Limit is capped at MaxMessagesPage; 0 means DefaultMessagesPage.
	Limit int64
}

// ListBranchesResult is one page of a channel's side conversations: each
// root, a tombstone when it was deleted, with its Branch, newest last reply
// first. NextBefore is the Before of the next page, absent on a short page,
// which is the last.
type ListBranchesResult struct {
	Messages   []Message `json:"messages"`
	NextBefore int64     `json:"nextBefore,omitempty"`
}

// ListBranches pages the messages of a channel that have at least one live
// reply (#4351), for a holder of read_messages. Their reactions and poll
// answers are left out: the list shows a branch, not the message. Access
// errors are GetChannelKeys'.
func ListBranches(params ListBranchesParams) (ListBranchesResult, error) {
	if params.Database == nil {
		return ListBranchesResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	if _, err := memberPerms(params.Ctx, queries, params.Principal, params.ChannelID); err != nil {
		return ListBranchesResult{}, err
	}
	limit := params.Limit
	if limit <= 0 {
		limit = DefaultMessagesPage
	}
	limit = min(limit, MaxMessagesPage)
	before := params.Before
	if before <= 0 {
		before = math.MaxInt64
	}
	rows, err := queries.ListChatBranchesBefore(params.Ctx, db.ListChatBranchesBeforeParams{
		UserID: params.Principal.UserID, ChannelID: params.ChannelID, Before: before, Limit: limit,
	})
	if err != nil {
		return ListBranchesResult{}, err
	}
	p, err := loadPseudonyms(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return ListBranchesResult{}, err
	}
	result := ListBranchesResult{Messages: make([]Message, 0, len(rows))}
	for _, row := range rows {
		message := messageFromRow(row.ChatMessage)
		message.Branch = &Branch{
			ReplyCount: row.ReplyCount, LastReplyAt: row.LastReplyAt, UnreadCount: row.UnreadCount, Involved: row.Involved,
		}
		p.message(&message)
		result.Messages = append(result.Messages, message)
	}
	if int64(len(rows)) == limit {
		result.NextBefore = rows[len(rows)-1].NewestID
	}
	return result, p.done()
}

// MaxMarkReadRequestBytes caps a mark-read request's body.
const MaxMarkReadRequestBytes = 1 << 10

// MarkReadParams moves the caller's read marker in a channel.
type MarkReadParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_read_marker_changed. Nil skips it.
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	ChannelID int64
	// MessageID is the newest message the caller has read there.
	MessageID int64
}

// MarkReadResult is where the caller's marker stands and what is still
// unread past it.
type MarkReadResult struct {
	ChannelID int64 `json:"channelId"`
	// RootID names the side conversation of a branch marker (#4349); absent
	// for a channel's.
	RootID            int64 `json:"rootId,omitempty"`
	LastReadMessageID int64 `json:"lastReadMessageId"`
	UnreadCount       int64 `json:"unreadCount"`
}

// MarkRead moves the caller's read marker in a channel up to a message
// there, for a holder of read_messages (#2424). The marker never moves
// backward: an id at or before it changes nothing and returns the marker as
// it stands. A move publishes chat_read_marker_changed to the caller's own
// sessions. Access errors are GetChannelKeys'; an id that names no message in
// the channel is ErrMessageNotFound, and a deleted message's id is fine.
func MarkRead(params MarkReadParams) (MarkReadResult, error) {
	if params.Database == nil {
		return MarkReadResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	userID := params.Principal.UserID
	if _, err := memberPerms(params.Ctx, queries, params.Principal, params.ChannelID); err != nil {
		return MarkReadResult{}, err
	}
	message, err := queries.GetChatMessage(params.Ctx, params.MessageID)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && message.ChannelID != params.ChannelID) {
		return MarkReadResult{}, ErrMessageNotFound
	}
	if err != nil {
		return MarkReadResult{}, err
	}
	moved, err := queries.SetChatReadMarker(params.Ctx, db.SetChatReadMarkerParams{
		UserID: userID, ChannelID: params.ChannelID, LastReadMessageID: params.MessageID,
	})
	if err != nil {
		return MarkReadResult{}, err
	}
	marker, err := queries.GetChatReadMarker(params.Ctx, db.GetChatReadMarkerParams{UserID: userID, ChannelID: params.ChannelID})
	if err != nil {
		return MarkReadResult{}, err
	}
	unread, err := unreadCounts(params.Ctx, queries, userID)
	if err != nil {
		return MarkReadResult{}, err
	}
	result := MarkReadResult{ChannelID: params.ChannelID, LastReadMessageID: marker, UnreadCount: unread[params.ChannelID]}
	publishReadMarker(params.EventBus, moved, userID, result)
	return result, nil
}

// MarkBranchReadParams moves the caller's read marker in a side conversation.
type MarkBranchReadParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_read_marker_changed. Nil skips it.
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	// RootID is the channel message the side conversation branches from.
	RootID int64
	// MessageID is the newest reply the caller has read there.
	MessageID int64
}

// MarkBranchRead moves the caller's read marker in the side conversation of
// RootID up to a reply there, for a holder of read_messages (#4349). As
// MarkRead does for a channel, it never moves the marker backward, and a move
// publishes chat_read_marker_changed, with the root, to the caller's own
// sessions. UnreadCount is the branch's. A root the caller can't read, and a
// MessageID that is no reply to it, a deleted one aside, are
// ErrMessageNotFound.
func MarkBranchRead(params MarkBranchReadParams) (MarkReadResult, error) {
	if params.Database == nil {
		return MarkReadResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	userID := params.Principal.UserID
	root, _, err := readableMessage(params.Ctx, queries, params.Principal, params.RootID)
	if err != nil {
		return MarkReadResult{}, err
	}
	message, err := queries.GetChatMessage(params.Ctx, params.MessageID)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && message.RootID.Int64 != root.ID) {
		return MarkReadResult{}, ErrMessageNotFound
	}
	if err != nil {
		return MarkReadResult{}, err
	}
	moved, err := queries.SetChatBranchReadMarker(params.Ctx, db.SetChatBranchReadMarkerParams{
		UserID: userID, RootID: root.ID, LastReadMessageID: params.MessageID,
	})
	if err != nil {
		return MarkReadResult{}, err
	}
	marker, err := queries.GetChatBranchReadMarker(params.Ctx, db.GetChatBranchReadMarkerParams{UserID: userID, RootID: root.ID})
	if err != nil {
		return MarkReadResult{}, err
	}
	branch := []Message{{ID: root.ID}}
	if err := attachBranches(params.Ctx, queries, userID, root.ChannelID, branch); err != nil {
		return MarkReadResult{}, err
	}
	result := MarkReadResult{ChannelID: root.ChannelID, RootID: root.ID, LastReadMessageID: marker}
	if branch[0].Branch != nil {
		result.UnreadCount = branch[0].Branch.UnreadCount
	}
	publishReadMarker(params.EventBus, moved, userID, result)
	return result, nil
}

// TypingParams says the caller is typing in a channel.
type TypingParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_typing. Nil skips it.
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	ChannelID int64
}

// TypingResult is empty: typing leaves nothing behind.
type TypingResult struct{}

// Typing tells the channel's other readers, with chat_typing, that the
// caller is typing there (#2426). It is ephemeral: nothing is stored or
// logged, and it carries who and where, never what. It needs send_messages:
// a reader without it gets ErrReadOnly, and anyone without read_messages,
// delegated managers and admins included, ErrChannelNotFound.
func Typing(params TypingParams) (TypingResult, error) {
	if params.Database == nil {
		return TypingResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	perms, err := memberPerms(params.Ctx, queries, params.Principal, params.ChannelID)
	if err != nil {
		return TypingResult{}, err
	}
	if !perms.Has(PermSendMessages) {
		return TypingResult{}, ErrReadOnly
	}
	if params.EventBus == nil {
		return TypingResult{}, nil
	}
	audience, err := readers(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return TypingResult{}, err
	}
	p, err := loadPseudonyms(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return TypingResult{}, err
	}
	typist := p.id(params.Principal.UserID)
	if err := p.done(); err != nil {
		return TypingResult{}, err
	}
	params.EventBus.Publish(eventbus.Event{Kind: eventbus.EventChatTyping, Data: eventbus.ChatTyping{
		ChannelID: params.ChannelID,
		UserID:    typist,
		Audience:  slices.DeleteFunc(audience, func(id int64) bool { return id == params.Principal.UserID }),
	}})
	return TypingResult{}, nil
}

// DeleteMessageParams deletes one message.
type DeleteMessageParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_message_deleted. Nil skips it.
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	MessageID int64
	// DataDir is the Quark's data directory (storageutil.GetDataDir). Empty
	// skips removing attachment files.
	DataDir string
}

// DeleteMessageResult is the tombstone left behind.
type DeleteMessageResult struct {
	Message Message
}

// DeleteMessage wipes a message's ciphertext and marks it deleted, for its
// author or a holder of delete_messages, and tells the readers. Either must
// hold read_messages now: anyone without it, an author who was removed or
// demoted to a manage-only set and admins included, gets ErrMessageNotFound,
// and a reader who is neither ErrNotMessageAuthor. The attachment rows bound
// to it are deleted in the same transaction: a tombstone does not fire
// ON DELETE CASCADE. When DataDir is set, those files are removed after the
// transaction commits. A file that will not delete is logged and the delete
// still succeeds. An empty DataDir leaves the files.
func DeleteMessage(params DeleteMessageParams) (DeleteMessageResult, error) {
	if params.Database == nil {
		return DeleteMessageResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	row, err := queries.GetChatMessage(params.Ctx, params.MessageID)
	if errors.Is(err, sql.ErrNoRows) {
		return DeleteMessageResult{}, ErrMessageNotFound
	}
	if err != nil {
		return DeleteMessageResult{}, err
	}
	perms, err := memberPerms(params.Ctx, queries, params.Principal, row.ChannelID)
	if errors.Is(err, ErrChannelNotFound) {
		return DeleteMessageResult{}, ErrMessageNotFound
	}
	if err != nil {
		return DeleteMessageResult{}, err
	}
	if row.AuthorID.Int64 != params.Principal.UserID && !perms.Has(PermDeleteMessages) {
		return DeleteMessageResult{}, ErrNotMessageAuthor
	}
	var attachmentIDs []string
	err = db.InTx(params.Ctx, params.Database.Db, func(tx db.Querier) error {
		var err error
		row, err = tx.TombstoneChatMessage(params.Ctx, params.MessageID)
		if err != nil {
			return err
		}
		bound := sql.NullInt64{Int64: params.MessageID, Valid: true}
		if params.DataDir != "" {
			attachmentIDs, err = tx.ListChatAttachmentIDsByMessage(params.Ctx, bound)
			if err != nil {
				return err
			}
		}
		return tx.DeleteChatAttachmentsByMessage(params.Ctx, bound)
	})
	if err != nil {
		return DeleteMessageResult{}, err
	}
	if params.DataDir != "" {
		// The tombstone is already stored. A file that will not delete is
		// logged and the readers still hear the message went away.
		if err := RemoveChannelAttachmentFiles(RemoveChannelAttachmentFilesParams{
			DataDir: params.DataDir, ChannelID: row.ChannelID, IDs: attachmentIDs,
		}); err != nil {
			log.Printf("chat: remove attachments for message %d: %v", params.MessageID, err)
		}
	}
	message, err := viewMessage(params.Ctx, queries, messageFromRow(row))
	if err != nil {
		return DeleteMessageResult{}, err
	}
	if err := publishMessage(params.Ctx, queries, params.EventBus, eventbus.EventChatMessageDeleted, message); err != nil {
		log.Printf("chat: message %d deleted but not announced: %v", row.ID, err)
	}
	return DeleteMessageResult{Message: message}, nil
}

var (
	// ErrNotEditAuthor reports editing someone else's message. Editing is
	// authorship, not a permission: no set lets anyone else do it.
	ErrNotEditAuthor error = serverutil.NewHttpError(http.StatusForbidden, "only its author can edit a message")
	// ErrPollNotEditable reports editing a poll, whose answers were given to
	// the question as it was posted.
	ErrPollNotEditable error = serverutil.NewHttpError(http.StatusConflict, "a poll can't be edited")
)

// EditMessageParams replaces one message's ciphertext.
type EditMessageParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_message_edited. Nil skips it.
	EventBus   *eventbus.Bus
	Principal  accessutil.Principal
	MessageID  int64
	KeyVersion int64
	Ciphertext []byte
}

// EditMessageResult is the message as edited, without its reactions.
type EditMessageResult struct {
	Message Message
}

// EditMessage replaces a message's ciphertext with its author's new one, sets
// editedAt, and sends the row to the channel's readers as chat_message_edited
// (#2426). No earlier version is kept. Only the author edits, and only while
// they hold read_messages: anyone without it, an author who was removed or
// demoted to a manage-only set included, gets ErrMessageNotFound, and another
// reader ErrNotEditAuthor. send_messages is not needed. A deleted message is
// ErrMessageDeleted and a poll ErrPollNotEditable. The ciphertext is checked
// like a post's, its nonce included: one the channel already holds under
// KeyVersion on another message is ErrDuplicateMessage.
func EditMessage(params EditMessageParams) (EditMessageResult, error) {
	if len(params.Ciphertext) > MaxCiphertextBytes {
		return EditMessageResult{}, ErrMessageTooLarge
	}
	if len(params.Ciphertext) < MinCiphertextBytes {
		return EditMessageResult{}, ErrInvalidMessage
	}
	if params.Database == nil {
		return EditMessageResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	row, _, err := readableMessage(params.Ctx, queries, params.Principal, params.MessageID)
	if err != nil {
		return EditMessageResult{}, err
	}
	if !row.AuthorID.Valid || row.AuthorID.Int64 != params.Principal.UserID {
		return EditMessageResult{}, ErrNotEditAuthor
	}
	if row.DeletedAt.Valid {
		return EditMessageResult{}, ErrMessageDeleted
	}
	if _, err := queries.GetChatPoll(params.Ctx, row.ID); err == nil {
		return EditMessageResult{}, ErrPollNotEditable
	} else if !errors.Is(err, sql.ErrNoRows) {
		return EditMessageResult{}, err
	}
	versions, err := queries.ListChatChannelKeys(params.Ctx, row.ChannelID)
	if err != nil {
		return EditMessageResult{}, err
	}
	if !slices.ContainsFunc(versions, func(k db.ChatChannelKey) bool { return k.Version == params.KeyVersion }) {
		return EditMessageResult{}, ErrInvalidMessage
	}
	row, err = queries.EditChatMessage(params.Ctx, db.EditChatMessageParams{
		ID: row.ID, KeyVersion: params.KeyVersion, Ciphertext: params.Ciphertext, Nonce: params.Ciphertext[:NonceBytes],
	})
	switch {
	case errors.Is(err, sql.ErrNoRows):
		// Deleted between the read above and the update.
		return EditMessageResult{}, ErrMessageDeleted
	case sqlutil.IsUniqueConstraintErr(err):
		return EditMessageResult{}, ErrDuplicateMessage
	case err != nil:
		return EditMessageResult{}, err
	}
	message, err := viewMessage(params.Ctx, queries, messageFromRow(row))
	if err != nil {
		return EditMessageResult{}, err
	}
	if err := publishMessage(params.Ctx, queries, params.EventBus, eventbus.EventChatMessageEdited, message); err != nil {
		log.Printf("chat: message %d edited but not announced: %v", row.ID, err)
	}
	return EditMessageResult{Message: message}, nil
}

// Reaction limits (#2426). A reaction's ciphertext is a padded emoji under
// the channel key, so it is small; MaxReactionsPerUser bounds how many rows
// one account can pile onto a message, since the Quark can't tell two of
// them apart.
const (
	MaxReactionCiphertextBytes = 256
	// MaxReactionRequestBytes caps an add's body: the ciphertext in base64
	// plus room for the JSON around it.
	MaxReactionRequestBytes = 1 << 10
	MaxReactionsPerUser     = 20
)

var (
	// ErrInvalidReaction reports ciphertext too short or too long to be a
	// reaction, or a key version the channel doesn't have.
	ErrInvalidReaction error = serverutil.NewHttpError(http.StatusBadRequest, "a reaction needs ciphertext under one of the channel's key versions")
	// ErrNoReactions reports a reader without add_reactions reacting, or
	// removing a reaction of their own.
	ErrNoReactions error = serverutil.NewHttpError(http.StatusForbidden, "you can read this channel but not react in it")
	// ErrTooManyReactions reports an account at MaxReactionsPerUser on one
	// message.
	ErrTooManyReactions error = serverutil.NewHttpError(http.StatusConflict, "you have reacted to this message as many times as you can")
	// ErrMessageDeleted reports reacting to a deleted message.
	ErrMessageDeleted error = serverutil.NewHttpError(http.StatusConflict, "that message was deleted")
	// ErrReactionNotFound reports a reaction that doesn't exist or is in a
	// channel the caller doesn't read.
	ErrReactionNotFound error = serverutil.NewHttpError(http.StatusNotFound, "no reaction has that id")
	// ErrNotReactionAuthor reports removing someone else's reaction without
	// manage_reactions.
	ErrNotReactionAuthor error = serverutil.NewHttpError(http.StatusForbidden, "only its author or a member with manage_reactions can remove a reaction")
)

// Reaction is one stored reaction. The Quark sees who reacted to which
// message and when, never with what. Byte fields travel as base64.
type Reaction struct {
	ID        int64 `json:"id"`
	MessageID int64 `json:"messageId"`
	UserID    int64 `json:"userId"`
	// KeyVersion is the channel key the reaction was encrypted under, which
	// needn't be its message's.
	KeyVersion int64 `json:"keyVersion"`
	// Ciphertext is nonce || XChaCha20-Poly1305 output under the channel key
	// of KeyVersion, with the channel, key version, message and reacting
	// account as additional data (docs/chat-security.md).
	Ciphertext []byte    `json:"ciphertext"`
	CreatedAt  time.Time `json:"createdAt"`
}

// AddReactionParams reacts to a message with ciphertext.
type AddReactionParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_reaction_changed. Nil skips it.
	EventBus   *eventbus.Bus
	Principal  accessutil.Principal
	MessageID  int64
	KeyVersion int64
	Ciphertext []byte
}

// AddReactionResult is the reaction as stored.
type AddReactionResult struct {
	Reaction Reaction
}

// AddReaction stores a reaction from a reader holding add_reactions and sends
// it to the channel's readers as chat_reaction_changed. Anyone without
// read_messages, delegated managers and admins included, gets
// ErrMessageNotFound; a reader without add_reactions ErrNoReactions; a
// deleted message ErrMessageDeleted; and an account already at
// MaxReactionsPerUser on the message ErrTooManyReactions.
func AddReaction(params AddReactionParams) (AddReactionResult, error) {
	if len(params.Ciphertext) < MinCiphertextBytes || len(params.Ciphertext) > MaxReactionCiphertextBytes {
		return AddReactionResult{}, ErrInvalidReaction
	}
	if params.Database == nil {
		return AddReactionResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	message, perms, err := readableMessage(params.Ctx, queries, params.Principal, params.MessageID)
	if err != nil {
		return AddReactionResult{}, err
	}
	if !perms.Has(PermAddReactions) {
		return AddReactionResult{}, ErrNoReactions
	}
	if message.DeletedAt.Valid {
		return AddReactionResult{}, ErrMessageDeleted
	}
	versions, err := queries.ListChatChannelKeys(params.Ctx, message.ChannelID)
	if err != nil {
		return AddReactionResult{}, err
	}
	if !slices.ContainsFunc(versions, func(k db.ChatChannelKey) bool { return k.Version == params.KeyVersion }) {
		return AddReactionResult{}, ErrInvalidReaction
	}
	held, err := queries.CountUserChatReactions(params.Ctx, db.CountUserChatReactionsParams{
		MessageID: params.MessageID, UserID: params.Principal.UserID,
	})
	if err != nil {
		return AddReactionResult{}, err
	}
	if held >= MaxReactionsPerUser {
		return AddReactionResult{}, ErrTooManyReactions
	}
	row, err := queries.CreateChatReaction(params.Ctx, db.CreateChatReactionParams{
		MessageID:  params.MessageID,
		UserID:     params.Principal.UserID,
		KeyVersion: params.KeyVersion,
		Ciphertext: params.Ciphertext,
	})
	if errors.Is(err, sql.ErrNoRows) {
		// Deleted between the read above and the insert.
		return AddReactionResult{}, ErrMessageDeleted
	}
	if err != nil {
		return AddReactionResult{}, err
	}
	reaction, err := viewReaction(params.Ctx, queries, message.ChannelID, reactionFromRow(row))
	if err != nil {
		return AddReactionResult{}, err
	}
	if err := publishReaction(params.Ctx, queries, params.EventBus, message.ChannelID, reaction.MessageID, reaction.ID, &reaction); err != nil {
		log.Printf("chat: reaction %d stored but not announced: %v", row.ID, err)
	}
	return AddReactionResult{Reaction: reaction}, nil
}

// RemoveReactionParams removes one reaction.
type RemoveReactionParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_reaction_changed. Nil skips it.
	EventBus   *eventbus.Bus
	Principal  accessutil.Principal
	ReactionID int64
}

// RemoveReactionResult is the reaction that was removed.
type RemoveReactionResult struct {
	Reaction Reaction
}

// RemoveReaction deletes a reaction and tells the channel's readers with a
// chat_reaction_changed that carries no reaction. Removing your own needs
// add_reactions (ErrNoReactions) and someone else's manage_reactions
// (ErrNotReactionAuthor); either way the caller must hold read_messages now,
// or gets ErrReactionNotFound, delegated managers and admins included.
func RemoveReaction(params RemoveReactionParams) (RemoveReactionResult, error) {
	if params.Database == nil {
		return RemoveReactionResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	row, err := queries.GetChatReaction(params.Ctx, params.ReactionID)
	if errors.Is(err, sql.ErrNoRows) {
		return RemoveReactionResult{}, ErrReactionNotFound
	}
	if err != nil {
		return RemoveReactionResult{}, err
	}
	message, perms, err := readableMessage(params.Ctx, queries, params.Principal, row.MessageID)
	if errors.Is(err, ErrMessageNotFound) {
		return RemoveReactionResult{}, ErrReactionNotFound
	}
	if err != nil {
		return RemoveReactionResult{}, err
	}
	switch {
	case row.UserID == params.Principal.UserID && !perms.Has(PermAddReactions):
		return RemoveReactionResult{}, ErrNoReactions
	case row.UserID != params.Principal.UserID && !perms.Has(PermManageReactions):
		return RemoveReactionResult{}, ErrNotReactionAuthor
	}
	if err := queries.DeleteChatReaction(params.Ctx, row.ID); err != nil {
		return RemoveReactionResult{}, err
	}
	if err := publishReaction(params.Ctx, queries, params.EventBus, message.ChannelID, row.MessageID, row.ID, nil); err != nil {
		log.Printf("chat: reaction %d removed but not announced: %v", row.ID, err)
	}
	reaction, err := viewReaction(params.Ctx, queries, message.ChannelID, reactionFromRow(row))
	return RemoveReactionResult{Reaction: reaction}, err
}

// Poll limits (#3893). An answer's plaintext is padded to
// PollAnswerPlaintextBytes before it is encrypted, so every answer has
// exactly PollAnswerCiphertextBytes of ciphertext and its size says nothing
// about what it chose.
const (
	PollAnswerPlaintextBytes  = 4 << 10
	PollAnswerCiphertextBytes = NonceBytes + PollAnswerPlaintextBytes + 16
	// MaxPollAnswerRequestBytes caps an answer's body: the ciphertext in
	// base64 plus room for the JSON around it.
	MaxPollAnswerRequestBytes = 8 << 10
	// MaxPollClosesAfter is how far ahead of a post a poll may set closesAt
	// (#3944): a year. A close time that is not after the post, or further
	// ahead than this, is ErrPollClosesAt.
	MaxPollClosesAfter = 365 * 24 * time.Hour
)

var (
	// ErrNotPoll reports a message that isn't a poll, or a poll deleted with
	// its message.
	ErrNotPoll error = serverutil.NewHttpError(http.StatusNotFound, "that message isn't a poll")
	// ErrPollClosed reports answering a poll its author closed or whose
	// closing time has passed.
	ErrPollClosed error = serverutil.NewHttpError(http.StatusConflict, "that poll is closed")
	// ErrAlreadyAnswered reports a second answer to a poll that doesn't allow
	// changing one.
	ErrAlreadyAnswered error = serverutil.NewHttpError(http.StatusConflict, "you already answered this poll, and it doesn't allow changing an answer")
	// ErrInvalidPollAnswer reports ciphertext that isn't exactly
	// PollAnswerCiphertextBytes, or a key version the channel doesn't have.
	ErrInvalidPollAnswer error = serverutil.NewHttpError(http.StatusBadRequest, "a poll answer needs a padded answer encrypted under one of the channel's key versions")
	// ErrNoAnswers reports a reader without add_reactions answering a poll.
	ErrNoAnswers error = serverutil.NewHttpError(http.StatusForbidden, "you can read this channel but not answer polls in it")
	// ErrNotPollAuthor reports closing someone else's poll.
	ErrNotPollAuthor error = serverutil.NewHttpError(http.StatusForbidden, "only its author can close a poll")
	// ErrMalformedPoll reports poll settings that are not the object a post
	// takes: a field of the wrong type, or one the Quark does not know
	// (#3944). The text is the whole answer a client sees.
	ErrMalformedPoll error = serverutil.NewHttpError(http.StatusBadRequest, "poll settings are malformed")
	// ErrPollClosesAt reports a closesAt that is not after the post, or is
	// more than MaxPollClosesAfter ahead of it (#3944).
	ErrPollClosesAt error = serverutil.NewHttpError(http.StatusBadRequest, "a poll's close time has to be in the future and at most a year away")
)

// PollSettings are the rules the Quark enforces on a poll. Its question and
// options are in the message's ciphertext, which the Quark never opens.
type PollSettings struct {
	// ClosesAt, when set, is when the poll stops taking answers. Posting
	// refuses a time in the past or more than a year ahead.
	ClosesAt *time.Time `json:"closesAt,omitempty"`
	// AllowChange lets an account replace its answer; without it a second
	// answer is refused.
	AllowChange bool `json:"allowChange"`
	// Anonymous serves answers without the account that gave them, and without
	// the time they arrived, to everyone, the author included. The Quark
	// still knows.
	Anonymous bool `json:"anonymous"`
	// ResultsAfterClose shows the answers only to the author until the poll
	// closes; everyone else sees only their own.
	ResultsAfterClose bool `json:"resultsAfterClose"`
}

// Poll is a poll message's settings and state.
type Poll struct {
	PollSettings
	// ClosedAt is when the author closed the poll by hand.
	ClosedAt *time.Time `json:"closedAt,omitempty"`
	// Closed is whether the poll has stopped taking answers: ClosedAt is set
	// or ClosesAt has passed.
	Closed bool `json:"closed"`
	// Answers are the answers the caller may see in a ListMessages page, oldest
	// first, or by ciphertext when the poll is anonymous.
	Answers []PollAnswer `json:"answers,omitempty"`
}

// AnonymousResultsWindow is how wide a bucket an anonymous results-after-close
// poll uses before it tells its author that answers changed (#3943). The note
// waits until a bucket boundary at least this long away, so it is not a fixed
// offset from an answer. Tests shorten it.
var AnonymousResultsWindow = time.Minute

// PollAnswer is one stored answer. The Quark sees who answered which poll
// and when, never what; on an anonymous poll its database holds a voter tag
// in place of the account (#3942). Byte fields travel as base64. On an
// anonymous poll the id is not the row id, and createdAt and updatedAt are
// left out.
type PollAnswer struct {
	// ID is the stored row on a poll that names who answered. On an anonymous
	// poll it is an opaque id, stable when that account changes its answer,
	// that does not follow arrival order.
	ID        int64 `json:"id"`
	MessageID int64 `json:"messageId"`
	// UserID is who answered, absent when the poll is anonymous.
	UserID int64 `json:"userId,omitempty"`
	// Mine is whether the caller gave this answer. It is false on an event.
	Mine       bool  `json:"mine"`
	KeyVersion int64 `json:"keyVersion"`
	// Ciphertext is nonce || XChaCha20-Poly1305 output over the answer
	// padded to PollAnswerPlaintextBytes, under the channel key of
	// KeyVersion (docs/chat-security.md).
	Ciphertext []byte `json:"ciphertext"`
	// CreatedAt is when the answer was stored, omitted on an anonymous poll.
	CreatedAt time.Time `json:"createdAt,omitzero"`
	// UpdatedAt is when the answer last changed, omitted on an anonymous poll.
	UpdatedAt time.Time `json:"updatedAt,omitzero"`
}

// AnswerPollParams answers a poll with ciphertext.
type AnswerPollParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_poll_answer_changed, or chat_poll_answers_changed
	// when the poll is anonymous. Nil skips it.
	EventBus   *eventbus.Bus
	Principal  accessutil.Principal
	MessageID  int64
	KeyVersion int64
	Ciphertext []byte
	// DataDir holds the poll voter key an anonymous poll's answer is stored
	// under.
	DataDir string
}

// AnswerPollResult is the caller's answer as stored.
type AnswerPollResult struct {
	Answer PollAnswer
}

// AnswerPoll stores the caller's answer to a poll, or replaces it when the
// poll allows changing one, and tells the readers who may see it. A poll that
// names who answered sends chat_poll_answer_changed with the answer. An
// anonymous poll sends chat_poll_answers_changed with no answer. Anyone
// without read_messages gets ErrMessageNotFound; a reader without
// add_reactions ErrNoAnswers; a message that isn't a poll ErrNotPoll; a
// closed poll ErrPollClosed; and a second answer to a poll without
// AllowChange ErrAlreadyAnswered.
func AnswerPoll(params AnswerPollParams) (AnswerPollResult, error) {
	if len(params.Ciphertext) != PollAnswerCiphertextBytes {
		return AnswerPollResult{}, ErrInvalidPollAnswer
	}
	if params.Database == nil {
		return AnswerPollResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	userID := params.Principal.UserID
	message, perms, err := readableMessage(params.Ctx, queries, params.Principal, params.MessageID)
	if err != nil {
		return AnswerPollResult{}, err
	}
	if !perms.Has(PermAddReactions) {
		return AnswerPollResult{}, ErrNoAnswers
	}
	poll, err := readPoll(params.Ctx, queries, params.MessageID)
	if err != nil {
		return AnswerPollResult{}, err
	}
	now := time.Now()
	if pollClosed(poll, now) {
		return AnswerPollResult{}, ErrPollClosed
	}
	var key []byte
	if poll.Anonymous {
		if key, err = voterKey(params.DataDir); err != nil {
			return AnswerPollResult{}, err
		}
	}
	versions, err := queries.ListChatChannelKeys(params.Ctx, message.ChannelID)
	if err != nil {
		return AnswerPollResult{}, err
	}
	if !slices.ContainsFunc(versions, func(k db.ChatChannelKey) bool { return k.Version == params.KeyVersion }) {
		return AnswerPollResult{}, ErrInvalidPollAnswer
	}
	// An anonymous poll's row holds the voter tag, never the account (#3942).
	write := db.SetChatPollAnswerParams{
		MessageID: params.MessageID, UserID: userID, KeyVersion: params.KeyVersion, Ciphertext: params.Ciphertext,
	}
	anonymous := db.SetChatPollAnonymousAnswerParams{
		MessageID: params.MessageID, VoterTag: voterTag(key, params.MessageID, userID), KeyVersion: params.KeyVersion, Ciphertext: params.Ciphertext,
	}
	var row db.ChatPollAnswer
	switch {
	case poll.Anonymous && poll.AllowChange:
		row, err = queries.SetChatPollAnonymousAnswer(params.Ctx, anonymous)
	case poll.Anonymous:
		row, err = queries.CreateChatPollAnonymousAnswer(params.Ctx, db.CreateChatPollAnonymousAnswerParams(anonymous))
	case poll.AllowChange:
		row, err = queries.SetChatPollAnswer(params.Ctx, write)
	default:
		row, err = queries.CreateChatPollAnswer(params.Ctx, db.CreateChatPollAnswerParams(write))
	}
	switch {
	case errors.Is(err, sql.ErrNoRows) && !poll.AllowChange:
		return AnswerPollResult{}, ErrAlreadyAnswered
	case errors.Is(err, sql.ErrNoRows):
		// Deleted between the read above and the write.
		return AnswerPollResult{}, ErrNotPoll
	case err != nil:
		return AnswerPollResult{}, err
	}
	p, err := loadPseudonyms(params.Ctx, queries, message.ChannelID)
	if err != nil {
		return AnswerPollResult{}, err
	}
	if err := publishPollAnswer(params.Ctx, queries, params.EventBus, p, message, poll, row, userID, now); err != nil {
		log.Printf("chat: poll answer %d stored but not announced: %v", row.ID, err)
	}
	answer := answerFor(poll, row, userID, key)
	answer.UserID = p.id(answer.UserID)
	return AnswerPollResult{Answer: answer}, p.done()
}

// ListPollAnswersParams reads a poll's answers.
type ListPollAnswersParams struct {
	Ctx       context.Context
	Database  *db.DatabaseSqlc
	Principal accessutil.Principal
	MessageID int64
	// DataDir holds the poll voter key an anonymous poll's answers need.
	DataDir string
}

// ListPollAnswersResult is the answers the caller may see, oldest first, or
// by ciphertext when the poll is anonymous.
type ListPollAnswersResult struct {
	Answers []PollAnswer `json:"answers"`
}

// ListPollAnswers is every answer to a poll the caller may see, for a holder
// of read_messages: all of them, unless the poll shows results after close
// and is still open, when anyone but its author sees only their own. An
// anonymous poll's answers carry no account and no timestamps, under an id
// that does not follow arrival, ordered by ciphertext; the caller's own is
// Mine. Anyone without read_messages gets ErrMessageNotFound and a message
// that isn't a poll ErrNotPoll.
func ListPollAnswers(params ListPollAnswersParams) (ListPollAnswersResult, error) {
	if params.Database == nil {
		return ListPollAnswersResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	message, _, err := readableMessage(params.Ctx, queries, params.Principal, params.MessageID)
	if err != nil {
		return ListPollAnswersResult{}, err
	}
	poll, err := readPoll(params.Ctx, queries, params.MessageID)
	if err != nil {
		return ListPollAnswersResult{}, err
	}
	rows, err := queries.ListChatPollAnswers(params.Ctx, params.MessageID)
	if err != nil {
		return ListPollAnswersResult{}, err
	}
	var key []byte
	if poll.Anonymous {
		if key, err = voterKey(params.DataDir); err != nil {
			return ListPollAnswersResult{}, err
		}
	}
	p, err := loadPseudonyms(params.Ctx, queries, message.ChannelID)
	if err != nil {
		return ListPollAnswersResult{}, err
	}
	answers := visibleAnswers(poll, message.AuthorID.Int64, params.Principal.UserID, rows, time.Now(), key)
	for i := range answers {
		answers[i].UserID = p.id(answers[i].UserID)
	}
	return ListPollAnswersResult{Answers: answers}, p.done()
}

// ClosePollParams closes a poll by hand.
type ClosePollParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_poll_closed. Nil skips it.
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	MessageID int64
}

// ClosePollResult is the poll once closed.
type ClosePollResult struct {
	Poll Poll
}

// ClosePoll closes a poll for its author, who must still hold read_messages,
// and tells the channel's readers with chat_poll_closed. Closing a closed
// poll changes nothing and announces nothing. Anyone without read_messages
// gets ErrMessageNotFound, a message that isn't a poll ErrNotPoll, and anyone
// but the author ErrNotPollAuthor.
func ClosePoll(params ClosePollParams) (ClosePollResult, error) {
	if params.Database == nil {
		return ClosePollResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	message, _, err := readableMessage(params.Ctx, queries, params.Principal, params.MessageID)
	if err != nil {
		return ClosePollResult{}, err
	}
	if _, err := readPoll(params.Ctx, queries, params.MessageID); err != nil {
		return ClosePollResult{}, err
	}
	if message.AuthorID.Int64 != params.Principal.UserID {
		return ClosePollResult{}, ErrNotPollAuthor
	}
	closed, err := queries.CloseChatPoll(params.Ctx, params.MessageID)
	if err != nil {
		return ClosePollResult{}, err
	}
	poll, err := readPoll(params.Ctx, queries, params.MessageID)
	if err != nil {
		return ClosePollResult{}, err
	}
	if closed > 0 && params.EventBus != nil {
		audience, err := readers(params.Ctx, queries, message.ChannelID)
		if err != nil {
			log.Printf("chat: poll %d closed but not announced: %v", message.ID, err)
		} else {
			params.EventBus.Publish(eventbus.Event{Kind: eventbus.EventChatPollClosed, Data: eventbus.ChatMessageChanged{
				ChannelID: message.ChannelID, MessageID: message.ID, Audience: audience,
			}})
		}
	}
	return ClosePollResult{Poll: pollFromRow(poll, time.Now())}, nil
}
