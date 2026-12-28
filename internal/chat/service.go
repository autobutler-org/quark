package chat

import (
	"bytes"
	"cmp"
	"context"
	"crypto/ed25519"
	"crypto/hmac"
	"database/sql"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/avatarutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"github.com/danielgtaylor/huma/v2"
	"golang.org/x/crypto/blake2b"
	"io"
	"log"
	"math"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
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
	// RetentionDays is how many days a message stays before the Quark deletes
	// it for everyone, or 0 when messages are kept forever (#4361).
	RetentionDays int64 `json:"retentionDays"`
	// LastMessageID is the newest message the caller can read there, not a
	// side conversation's reply and not deleted, for the channel list's
	// preview (#4675). The Quark sends only the id and LastMessageAt: the
	// caller's device fetches the message and opens it. Absent with no such
	// message and without read_messages.
	LastMessageID int64 `json:"lastMessageId,omitempty"`
	// LastMessageAt is when LastMessageID was posted; absent with it.
	LastMessageAt *time.Time `json:"lastMessageAt,omitempty"`
	// AreaID is the household area the channel belongs to (#3560, #5535), or
	// null when the channel is ungrouped (including general and direct messages).
	AreaID *int64 `json:"areaId"`
	// AreaPosition orders channels within an area (#3560, #5535), 0 by default.
	AreaPosition int32 `json:"areaPosition"`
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
	// Label is what an account put beside its name in this chat (#5386).
	// Absent when it has none, for a group, and in an anonymous channel.
	Label string `json:"label,omitempty"`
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
	// Label is as on Member. A direct message's members in the channel list
	// come without it.
	Label string `json:"label,omitempty"`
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

// ResolvePerms is an account's effective set on a channel: the union of its
// own row, the row of each group it is in, and everyone's row. Empty for a
// non-member, a missing channel, and a principal with no account. Admins get
// no more than their rows give them.
func ResolvePerms(params ResolvePermsParams) (Perms,

	error) {
	if params.Database == nil {
		return 0,

			accessutil.ErrNoDatabase
	}
	perms, err := resolvePerms(params.Ctx, params.Database.Queries, params.ChannelID, params.Principal.UserID)
	return perms, err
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
			RetentionDays:   row.RetentionDays.Int64,
			AreaID:          nullableInt64Ptr(row.AreaID),
			AreaPosition:    row.AreaPosition,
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
			RetentionDays:   row.RetentionDays.Int64,
			AreaID:          nullableInt64Ptr(row.AreaID),
			AreaPosition:    row.AreaPosition,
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
	// AreaID places the new channel in that household area (#3560, #5535).
	AreaID *int64
	// AreaPosition sets the channel's position within AreaID.
	AreaPosition *int32
}

// CreateChannelResult is the new channel.

// CreateChannel creates a private channel on the Quark's server and gives the
// caller every permission on it. The name is trimmed and must be unique
// ignoring case (ErrNameTaken). An anonymous channel stays anonymous: nothing
// changes that later.
func CreateChannel(params CreateChannelParams) (Channel,

	error) {
	name, topic, err := validate(params.Name, params.Topic)
	if err != nil {
		return Channel{},

			err
	}
	if params.Database == nil {
		return Channel{},

			accessutil.ErrNoDatabase
	}
	if params.Principal.UserID == 0 {
		return Channel{},

			accessutil.ErrPrincipalNotFound
	}
	creator := sql.NullInt64{Int64: params.Principal.UserID, Valid: true}
	var row db.ChatChannel
	err = db.InTx(params.Ctx, params.Database.Db, func(q db.Querier) error {
		serverID, err := q.GetChatServerID(params.Ctx)
		if err != nil {
			return err
		}
		areaID, areaPos, err := resolveChannelArea(params.Ctx, q, serverID, sql.NullInt64{}, 0, false, params.AreaID, false, params.AreaPosition)
		if err != nil {
			return err
		}
		var anonymous int64
		if params.Anonymous {
			anonymous = 1
		}
		row, err = q.CreateChatChannel(params.Ctx, db.CreateChatChannelParams{
			Name: name, Topic: topic, CreatedBy: creator, Anonymous: anonymous,
			AreaID: areaID, AreaPosition: areaPos,
		})
		if err != nil {
			return err
		}
		return q.SetChatChannelUserMember(params.Ctx, db.SetChatChannelUserMemberParams{
			ChannelID: row.ID, UserID: creator, Permissions: int64(PermsAll),
		})
	})
	if sqlutil.IsUniqueConstraintErr(err) {
		return Channel{},

			ErrNameTaken
	}
	if err != nil {
		return Channel{},

			err
	}
	publish(params.EventBus, row.ID, []int64{params.Principal.UserID})
	if row.AreaID.Valid {
		publishAreasChanged(params.EventBus)
	}
	channel := channelFromRow(row, PermsAll, true)
	err = viewChannel(params.Ctx, params.Database.Queries, params.Principal, &channel)
	return channel, err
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
	// AreaID moves the channel into that household area (#3560, #5535); 0 or
	// ClearArea moves it back to ungrouped.
	AreaID       *int64
	ClearArea    bool
	AreaPosition *int32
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
	if errors.Is(err, ErrDirectMessage) && (params.AreaID != nil || params.ClearArea || params.AreaPosition != nil) {
		return UpdateChannelResult{}, ErrDirectChannelArea
	}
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
		nextAreaID, nextAreaPos, err := resolveChannelArea(
			params.Ctx, q, current.ServerID, current.AreaID, current.AreaPosition,
			current.IsDefault != 0, params.AreaID, params.ClearArea, params.AreaPosition,
		)
		if err != nil {
			return err
		}
		row, err = q.UpdateChatChannel(params.Ctx, db.UpdateChatChannelParams{
			ID: params.ChannelID, Name: name, Topic: topic, SlowModeSeconds: slowMode,
			AreaID: nextAreaID, AreaPosition: nextAreaPos,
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
	if row.AreaID != current.AreaID || row.AreaPosition != current.AreaPosition {
		publishAreasChanged(params.EventBus)
	}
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

// DeleteChannel deletes a channel and its members, for a holder of
// manage_channel or an admin. general can't be deleted (ErrDefaultChannel).
// When DataDir is set, the channel's attachment files go with it. An empty
// DataDir leaves them, which is what a caller that has none does. Access
// errors are UpdateChannel's.
func DeleteChannel(params DeleteChannelParams) (int64,

	error) {
	if params.Database == nil {
		return 0, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	current, _, err := authorize(params.Ctx, queries, params.Principal, params.ChannelID, PermManageChannel)
	if err != nil {
		return 0, err
	}
	if current.IsDefault != 0 {
		return 0, ErrDefaultChannel
	}
	audience, err := memberIDs(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return 0, err
	}
	var attachmentIDs []string
	if params.DataDir != "" {
		attachmentIDs, err = queries.ListChatAttachmentIDsByChannel(params.Ctx, params.ChannelID)
		if err != nil {
			return 0, err
		}
	}
	if _, err := queries.DeleteChatChannel(params.Ctx, params.ChannelID); err != nil {
		return 0, err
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
	if current.AreaID.Valid {
		publishAreasChanged(params.EventBus)
	}
	return params.ChannelID, nil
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

// Sizes a stored chat identity must have (#2416). The box and signing keys are
// X25519 and Ed25519, the KEM key is X-Wing's (#5244), and the salts are
// libsodium's crypto_pwhash_SALTBYTES. A wrapped key is nonce, ciphertext and
// tag, which the Quark can't open, so it is only bounded.
const (
	PublicKeyBytes      = 32
	KemPublicKeyBytes   = 1216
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
	BoxPublicKey  []byte `json:"boxPublicKey"`
	SignPublicKey []byte `json:"signPublicKey"`
	// KemPublicKey is the X-Wing (X25519 + ML-KEM-768) key grants are sealed
	// to (#5244). It is absent from a key stored before it existed, until the
	// app publishes it. Sent without one, PutKeys keeps the stored one.
	KemPublicKey      []byte `json:"kemPublicKey,omitempty"`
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
	// KemPublicKey is absent until the account's app publishes one (#5244).
	KemPublicKey []byte `json:"kemPublicKey,omitempty"`
}

// ValidateKeys checks the sizes and shape of keys a client sent, so a
// malformed upload is refused before anything is stored.
func ValidateKeys(keys Keys) error {
	wrapped := func(b []byte) bool { return len(b) > 0 && len(b) <= MaxWrappedKeyBytes }
	var params map[string]any
	switch {
	case len(keys.BoxPublicKey) != PublicKeyBytes, len(keys.SignPublicKey) != PublicKeyBytes,
		keys.KemPublicKey != nil && len(keys.KemPublicKey) != KemPublicKeyBytes,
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

// PutKeys validates and stores an account's chat identity, replacing any it
// had. A new identity drops the account's key grants, which were sealed to
// the old one; call NotifyKeyNeeded afterward so members refill them. It
// also clears the keys the account published for each anonymous channel,
// which were derived from the old one. Publishing the X-Wing key over keys
// stored without one, box and signing keys unchanged, is the same identity
// (#5244). Keys without an X-Wing key keep the stored one when the box key
// is the stored one, as an app from before #5244 re-wraps them for a
// password change or a recovery; otherwise they are ErrInvalidKeys.
func PutKeys(params PutKeysParams) (Keys,

	error) {
	if err := ValidateKeys(params.Keys); err != nil {
		return Keys{},

			err
	}
	k := params.Keys
	// Grants sealed to an old X-Wing key can't be opened any more, so they go
	// and the account becomes pending again: members refill them, history
	// included.
	existing, err := params.Queries.GetUserChatKeys(params.Ctx, params.UserID)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return Keys{},

			err
	}
	found := err == nil
	sameBox := found && bytes.Equal(existing.BoxPublicKey, k.BoxPublicKey)
	if k.KemPublicKey == nil {
		if !sameBox {
			return Keys{}, ErrInvalidKeys
		}
		k.KemPublicKey = existing.KemPublicKey
	}
	same := sameBox && bytes.Equal(existing.SignPublicKey, k.SignPublicKey) &&
		(existing.KemPublicKey == nil || bytes.Equal(existing.KemPublicKey, k.KemPublicKey))
	if found && !same {
		if err := params.Queries.DeleteUserChatKeyGrants(params.Ctx, sql.NullInt64{Int64: params.UserID, Valid: true}); err != nil {
			return Keys{},

				fmt.Errorf("drop chat key grants: %w", err)
		}
	}
	// The keys published for each anonymous channel are derived from the
	// identity (#2949), so a new one makes them stale: the app publishes them
	// again, derived from the new one.
	if !same {
		if err := params.Queries.ClearChatChannelPseudonymKeysForUser(params.Ctx, params.UserID); err != nil {
			return Keys{},

				fmt.Errorf("clear channel keys: %w", err)
		}
	}
	row, err := params.Queries.UpsertUserChatKeys(params.Ctx, db.UpsertUserChatKeysParams{
		UserID:            params.UserID,
		BoxPublicKey:      k.BoxPublicKey,
		SignPublicKey:     k.SignPublicKey,
		KemPublicKey:      k.KemPublicKey,
		WrappedByPassword: k.WrappedByPassword,
		SaltPw:            k.SaltPw,
		WrappedByPhrase:   k.WrappedByPhrase,
		SaltRp:            k.SaltRp,
		KdfParams:         string(k.KdfParams),
	})
	if err != nil {
		return Keys{},

			fmt.Errorf("store chat keys: %w", err)
	}
	return keysFromRow(row), nil
}

// GetPublicKeysParams asks for another account's public chat keys.
type GetPublicKeysParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
}

// GetPublicKeysResult is the account's public chat keys.

// GetPublicKeys returns an active account's public chat keys, and never its
// wrapped seeds, or ErrKeysNotFound.
func GetPublicKeys(params GetPublicKeysParams) (

	PublicKeys, error) {
	row, err := params.Queries.GetUserChatPublicKeys(params.Ctx, params.UserID)
	if errors.Is(err, sql.ErrNoRows) {
		return PublicKeys{}, ErrKeysNotFound
	}
	if err != nil {
		return PublicKeys{}, err
	}
	return PublicKeys{
		UserID:        row.UserID,
		BoxPublicKey:  row.BoxPublicKey,
		SignPublicKey: row.SignPublicKey,
		KemPublicKey:  row.KemPublicKey,
	}, nil
}

// Sizes a key grant must have (#2417). A sealed channel key (#5244) is an
// X-Wing ciphertext (1120 bytes) followed by the 32-byte channel key under
// XChaCha20-Poly1305 with its 16-byte tag; a signature is Ed25519's 64 bytes.
const (
	SealedKeyBytes = 1120 + 32 + 16
	SignatureBytes = 64
	// MaxGrantsPerUpload bounds one UploadGrants call.
	MaxGrantsPerUpload = 256
	// MaxEventsPage is the most events ListEvents returns at once.
	MaxEventsPage = 200
	// MaxGrantsRequestBytes caps a grant upload's body: MaxGrantsPerUpload
	// grants of about 1.7 KiB each in JSON and base64.
	MaxGrantsRequestBytes = 512 << 10
)

// Event kinds a channel's system events carry.
const (
	EventMemberSet     = "member_set"
	EventMemberRemoved = "member_removed"
	EventKeyCreated    = "key_created"
	// EventRetentionSet records a change to how long a channel keeps its
	// messages; its payload is {"days"}, 0 for forever (#4361).
	EventRetentionSet = "retention_set"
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
	// ErrGrantFormat reports rejecting a grant without saying it was read in
	// the current format, as an app from before #5244 does.
	ErrGrantFormat error = serverutil.NewHttpError(http.StatusBadRequest, "update the app: it can't read this channel's key grants")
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
	// SealedKey is the channel key sealed to the member's X-Wing key
	// (docs/chat-security.md).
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
//	"quark-chat-grant-v2" 0x00 || be64(channelId) || be64(version) ||
//	be64(recipientUserId) || BLAKE2b-256(sealedKey)
//
// It must match the app's ChatCrypto.grantMessage byte for byte.
func GrantMessage(channelID, version, userID int64, sealedKey []byte) []byte {
	msg := append([]byte("quark-chat-grant-v2"), 0)
	for _, n := range []int64{channelID, version, userID} {
		msg = binary.BigEndian.AppendUint64(msg, uint64(n))
	}
	sum := blake2b.Sum256(sealedKey)
	return append(msg, sum[:]...)
}

// PendingGrant is a member missing a version of the key, and the X-Wing key to
// seal it to.
type PendingGrant struct {
	Version      int64  `json:"version"`
	UserID       int64  `json:"userId"`
	KemPublicKey []byte `json:"kemPublicKey"`
}

// ChannelEvent is a membership or key change, shown as a system line. The
// Quark writes Payload, a JSON object; the actor's client signs it afterward
// (SignEvent), and an event without a signature is shown as unverified.
type ChannelEvent struct {
	ID        int64 `json:"id"`
	ChannelID int64 `json:"channelId"`
	// Kind is member_set, member_removed, key_created or retention_set.
	Kind string `json:"kind"`
	// ActorID is who made the change; absent once that account is deleted.
	// In an anonymous channel it is the actor's pseudonym, which is also what
	// the signature covers.
	ActorID int64 `json:"actorId,omitempty"`
	// Payload is the JSON the signature covers, byte for byte: for a member
	// change {"userId"|"groupId", "name", "permissions"}, for a key {"version"},
	// for auto-delete {"days"}.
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
	signKey, _, err := callerKeys(params.Ctx, queries, params.Principal, p)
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
		if !validGrant(g.SealedKey, g.Signature) || state.kemKeys[recipient] == nil || (p != nil && g.UserID > 0) ||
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
	// The caller's own grant is sealed to its X-Wing key, so a caller whose
	// app hasn't published one yet can't start a version (#5244).
	signKey, kemKey, err := callerKeys(params.Ctx, queries, params.Principal, p)
	if err == nil && kemKey == nil {
		err = ErrKeysNotFound
	}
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
	signKey, _, err := callerKeys(params.Ctx, queries, params.Principal, p)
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

// NotifyKeyNeeded publishes chat_key_needed, for every channel where a member
// with published chat keys lacks a version or the key needs rotating, to the
// members who hold a version and so can fill it. Clients also check when they
// open a channel, so a missed event only delays a grant.
func NotifyKeyNeeded(params NotifyKeyNeededParams) (

	[]int64, error) {
	if params.Database == nil {
		return nil, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	ids, err := queries.ListChatChannelIDs(params.Ctx)
	if err != nil {
		return nil, err
	}
	notified := []int64{}
	for _, id := range ids {
		sent, err := notifyChannel(params.Ctx, queries, params.EventBus, id)
		if err != nil {
			return nil, err
		}
		if sent {
			notified = append(notified, id)
		}
	}
	return notified, nil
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
	// as a *SlowModeError, which says how long until they may post again.
	ErrSlowMode error = serverutil.NewHttpError(http.StatusTooManyRequests, "slow mode is on in this channel; wait before posting again")
)

// SlowModeError is ErrSlowMode with how long the poster has to wait before
// slow mode lets them post: more than zero, and never more than the channel's
// slow mode.
type SlowModeError struct {
	Wait time.Duration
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
	// Saved is whether the caller has the message on their saved list
	// (#3562), in a ListMessages or ListReplies page only: an event never
	// carries it, so no one else learns it.
	Saved bool `json:"saved,omitempty"`
	// Pinned is whether the message is pinned in its channel (#5497), in a
	// ListMessages or ListReplies page, or on a PinnedMessage entry.
	Pinned bool `json:"pinned,omitempty"`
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
	if err := attachSaved(params.Ctx, queries, params.Principal.UserID, params.ChannelID, messages); err != nil {
		return ListMessagesResult{}, err
	}
	if err := attachPinned(params.Ctx, queries, params.ChannelID, messages); err != nil {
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
	if err := attachSaved(params.Ctx, queries, params.Principal.UserID, root.ChannelID, messages); err != nil {
		return ListMessagesResult{}, err
	}
	if err := attachPinned(params.Ctx, queries, root.ChannelID, messages); err != nil {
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

// Typing tells the channel's other readers, with chat_typing, that the
// caller is typing there (#2426). It is ephemeral: nothing is stored or
// logged, and it carries who and where, never what. It needs send_messages:
// a reader without it gets ErrReadOnly, and anyone without read_messages,
// delegated managers and admins included, ErrChannelNotFound.
func Typing(params TypingParams) error {
	if params.Database == nil {
		return accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	perms, err := memberPerms(params.Ctx, queries, params.Principal, params.ChannelID)
	if err != nil {
		return err
	}
	if !perms.Has(PermSendMessages) {
		return ErrReadOnly
	}
	if params.EventBus == nil {
		return nil
	}
	audience, err := readers(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return err
	}
	p, err := loadPseudonyms(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return err
	}
	typist := p.id(params.Principal.UserID)
	if err := p.done(); err != nil {
		return err
	}
	params.EventBus.Publish(eventbus.Event{Kind: eventbus.EventChatTyping, Data: eventbus.ChatTyping{
		ChannelID: params.ChannelID,
		UserID:    typist,
		Audience:  slices.DeleteFunc(audience, func(id int64) bool { return id == params.Principal.UserID }),
	}})
	return nil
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

// DeleteMessage wipes a message's ciphertext and marks it deleted, for its
// author or a holder of delete_messages, and tells the readers. Either must
// hold read_messages now: anyone without it, an author who was removed or
// demoted to a manage-only set and admins included, gets ErrMessageNotFound,
// and a reader who is neither ErrNotMessageAuthor. The attachment rows bound
// to it are deleted in the same transaction: a tombstone does not fire
// ON DELETE CASCADE. When DataDir is set, those files are removed after the
// transaction commits. A file that will not delete is logged and the delete
// still succeeds. An empty DataDir leaves the files.
func DeleteMessage(params DeleteMessageParams) (Message,

	error) {
	if params.Database == nil {
		return Message{},

			accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	row, err := queries.GetChatMessage(params.Ctx, params.MessageID)
	if errors.Is(err, sql.ErrNoRows) {
		return Message{},

			ErrMessageNotFound
	}
	if err != nil {
		return Message{},

			err
	}
	perms, err := memberPerms(params.Ctx, queries, params.Principal, row.ChannelID)
	if errors.Is(err, ErrChannelNotFound) {
		return Message{},

			ErrMessageNotFound
	}
	if err != nil {
		return Message{},

			err
	}
	if row.AuthorID.Int64 != params.Principal.UserID && !perms.Has(PermDeleteMessages) {
		return Message{},

			ErrNotMessageAuthor
	}
	return tombstoneMessage(params.Ctx, params.Database, params.EventBus, params.DataDir, params.MessageID)
}

// tombstoneMessage is the delete itself, once the caller is allowed it:
// DeleteMessage and the auto-delete sweep (#4361) share it, so a message that
// expires goes exactly as one deleted by hand. It wipes the ciphertext, drops
// the attachment rows bound to the message in the same transaction (a
// tombstone does not fire ON DELETE CASCADE; the reactions and a poll go by
// trigger), removes their files once that commits when dataDir is set, and
// sends chat_message_deleted to the readers.
func tombstoneMessage(ctx context.Context, database *db.DatabaseSqlc, bus *eventbus.Bus, dataDir string, messageID int64) (Message, error) {
	var row db.ChatMessage
	var attachmentIDs []string
	var unpinned int64
	err := db.InTx(ctx, database.Db, func(tx db.Querier) error {
		var err error
		row, err = tx.TombstoneChatMessage(ctx, messageID)
		if err != nil {
			return err
		}
		// A message deleted for everyone leaves every saved list (#3562) and
		// its channel's pin list (#5497), freeing a pin slot.
		if err := tx.DeleteChatSavedMessagesByMessage(ctx, messageID); err != nil {
			return err
		}
		if unpinned, err = tx.DeleteChatPinnedMessagesByMessage(ctx, messageID); err != nil {
			return err
		}
		bound := sql.NullInt64{Int64: messageID, Valid: true}
		if dataDir != "" {
			attachmentIDs, err = tx.ListChatAttachmentIDsByMessage(ctx, bound)
			if err != nil {
				return err
			}
		}
		return tx.DeleteChatAttachmentsByMessage(ctx, bound)
	})
	if err != nil {
		return Message{}, err
	}
	if dataDir != "" {
		// The tombstone is already stored. A file that will not delete is
		// logged and the readers still hear the message went away.
		if err := RemoveChannelAttachmentFiles(RemoveChannelAttachmentFilesParams{
			DataDir: dataDir, ChannelID: row.ChannelID, IDs: attachmentIDs,
		}); err != nil {
			log.Printf("chat: remove attachments for message %d: %v", messageID, err)
		}
	}
	message, err := viewMessage(ctx, database.Queries, messageFromRow(row))
	if err != nil {
		return Message{}, err
	}
	if err := publishMessage(ctx, database.Queries, bus, eventbus.EventChatMessageDeleted, message); err != nil {
		log.Printf("chat: message %d deleted but not announced: %v", row.ID, err)
	}
	if unpinned > 0 {
		if err := publishPinsChanged(ctx, database.Queries, bus, row.ChannelID, row.ID, false); err != nil {
			log.Printf("chat: unpin on delete of message %d not announced: %v", row.ID, err)
		}
	}
	return message, nil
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

// EditMessage replaces a message's ciphertext with its author's new one, sets
// editedAt, and sends the row to the channel's readers as chat_message_edited
// (#2426). No earlier version is kept. Only the author edits, and only while
// they hold read_messages: anyone without it, an author who was removed or
// demoted to a manage-only set included, gets ErrMessageNotFound, and another
// reader ErrNotEditAuthor. send_messages is not needed. A deleted message is
// ErrMessageDeleted and a poll ErrPollNotEditable. The ciphertext is checked
// like a post's, its nonce included: one the channel already holds under
// KeyVersion on another message is ErrDuplicateMessage.
func EditMessage(params EditMessageParams) (Message,

	error) {
	if len(params.Ciphertext) > MaxCiphertextBytes {
		return Message{},

			ErrMessageTooLarge
	}
	if len(params.Ciphertext) < MinCiphertextBytes {
		return Message{},

			ErrInvalidMessage
	}
	if params.Database == nil {
		return Message{},

			accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	row, _, err := readableMessage(params.Ctx, queries, params.Principal, params.MessageID)
	if err != nil {
		return Message{},

			err
	}
	if !row.AuthorID.Valid || row.AuthorID.Int64 != params.Principal.UserID {
		return Message{},

			ErrNotEditAuthor
	}
	if row.DeletedAt.Valid {
		return Message{},

			ErrMessageDeleted
	}
	if _, err := queries.GetChatPoll(params.Ctx, row.ID); err == nil {
		return Message{},

			ErrPollNotEditable
	} else if !errors.Is(err, sql.ErrNoRows) {
		return Message{},

			err
	}
	versions, err := queries.ListChatChannelKeys(params.Ctx, row.ChannelID)
	if err != nil {
		return Message{},

			err
	}
	if !slices.ContainsFunc(versions, func(k db.ChatChannelKey) bool { return k.Version == params.KeyVersion }) {
		return Message{},

			ErrInvalidMessage
	}
	row, err = queries.EditChatMessage(params.Ctx, db.EditChatMessageParams{
		ID: row.ID, KeyVersion: params.KeyVersion, Ciphertext: params.Ciphertext, Nonce: params.Ciphertext[:NonceBytes],
	})
	switch {
	case errors.Is(err, sql.ErrNoRows):
		// Deleted between the read above and the update.
		return Message{},

			ErrMessageDeleted
	case sqlutil.IsUniqueConstraintErr(err):
		return Message{},

			ErrDuplicateMessage
	case err != nil:
		return Message{},

			err
	}
	message, err := viewMessage(params.Ctx, queries, messageFromRow(row))
	if err != nil {
		return Message{},

			err
	}
	if err := publishMessage(params.Ctx, queries, params.EventBus, eventbus.EventChatMessageEdited, message); err != nil {
		log.Printf("chat: message %d edited but not announced: %v", row.ID, err)
	}
	return message, nil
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

// AddReaction stores a reaction from a reader holding add_reactions and sends
// it to the channel's readers as chat_reaction_changed. Anyone without
// read_messages, delegated managers and admins included, gets
// ErrMessageNotFound; a reader without add_reactions ErrNoReactions; a
// deleted message ErrMessageDeleted; and an account already at
// MaxReactionsPerUser on the message ErrTooManyReactions.
func AddReaction(params AddReactionParams) (
	Reaction, error) {
	if len(params.Ciphertext) < MinCiphertextBytes || len(params.Ciphertext) > MaxReactionCiphertextBytes {
		return Reaction{},
			ErrInvalidReaction
	}
	if params.Database == nil {
		return Reaction{},

			accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	message, perms, err := readableMessage(params.Ctx, queries, params.Principal, params.MessageID)
	if err != nil {
		return Reaction{},

			err
	}
	if !perms.Has(PermAddReactions) {
		return Reaction{},

			ErrNoReactions
	}
	if message.DeletedAt.Valid {
		return Reaction{},

			ErrMessageDeleted
	}
	versions, err := queries.ListChatChannelKeys(params.Ctx, message.ChannelID)
	if err != nil {
		return Reaction{},

			err
	}
	if !slices.ContainsFunc(versions, func(k db.ChatChannelKey) bool { return k.Version == params.KeyVersion }) {
		return Reaction{},

			ErrInvalidReaction
	}
	held, err := queries.CountUserChatReactions(params.Ctx, db.CountUserChatReactionsParams{
		MessageID: params.MessageID, UserID: params.Principal.UserID,
	})
	if err != nil {
		return Reaction{},

			err
	}
	if held >= MaxReactionsPerUser {
		return Reaction{},

			ErrTooManyReactions
	}
	row, err := queries.CreateChatReaction(params.Ctx, db.CreateChatReactionParams{
		MessageID:  params.MessageID,
		UserID:     params.Principal.UserID,
		KeyVersion: params.KeyVersion,
		Ciphertext: params.Ciphertext,
	})
	if errors.Is(err, sql.ErrNoRows) {
		// Deleted between the read above and the insert.
		return Reaction{},

			ErrMessageDeleted
	}
	if err != nil {
		return Reaction{},

			err
	}
	reaction, err := viewReaction(params.Ctx, queries, message.ChannelID, reactionFromRow(row))
	if err != nil {
		return Reaction{},

			err
	}
	if err := publishReaction(params.Ctx, queries, params.EventBus, message.ChannelID, reaction.MessageID, reaction.ID, &reaction); err != nil {
		log.Printf("chat: reaction %d stored but not announced: %v", row.ID, err)
	}
	return reaction, nil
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

// RemoveReaction deletes a reaction and tells the channel's readers with a
// chat_reaction_changed that carries no reaction. Removing your own needs
// add_reactions (ErrNoReactions) and someone else's manage_reactions
// (ErrNotReactionAuthor); either way the caller must hold read_messages now,
// or gets ErrReactionNotFound, delegated managers and admins included.
func RemoveReaction(params RemoveReactionParams) (

	Reaction, error) {
	if params.Database == nil {
		return Reaction{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	row, err := queries.GetChatReaction(params.Ctx, params.ReactionID)
	if errors.Is(err, sql.ErrNoRows) {
		return Reaction{}, ErrReactionNotFound
	}
	if err != nil {
		return Reaction{}, err
	}
	message, perms, err := readableMessage(params.Ctx, queries, params.Principal, row.MessageID)
	if errors.Is(err, ErrMessageNotFound) {
		return Reaction{},

			ErrReactionNotFound
	}
	if err != nil {
		return Reaction{},

			err
	}
	switch {
	case row.UserID == params.Principal.UserID && !perms.Has(PermAddReactions):
		return Reaction{},

			ErrNoReactions
	case row.UserID != params.Principal.UserID && !perms.Has(PermManageReactions):
		return Reaction{},

			ErrNotReactionAuthor
	}
	if err := queries.DeleteChatReaction(params.Ctx, row.ID); err != nil {
		return Reaction{},

			err
	}
	if err := publishReaction(params.Ctx, queries, params.EventBus, message.ChannelID, row.MessageID, row.ID, nil); err != nil {
		log.Printf("chat: reaction %d removed but not announced: %v", row.ID, err)
	}
	reaction, err := viewReaction(params.Ctx, queries, message.ChannelID, reactionFromRow(row))
	return reaction, err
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

// AnswerPoll stores the caller's answer to a poll, or replaces it when the
// poll allows changing one, and tells the readers who may see it. A poll that
// names who answered sends chat_poll_answer_changed with the answer. An
// anonymous poll sends chat_poll_answers_changed with no answer. Anyone
// without read_messages gets ErrMessageNotFound; a reader without
// add_reactions ErrNoAnswers; a message that isn't a poll ErrNotPoll; a
// closed poll ErrPollClosed; and a second answer to a poll without
// AllowChange ErrAlreadyAnswered.
func AnswerPoll(params AnswerPollParams) (PollAnswer,

	error) {
	if len(params.Ciphertext) != PollAnswerCiphertextBytes {
		return PollAnswer{},

			ErrInvalidPollAnswer
	}
	if params.Database == nil {
		return PollAnswer{},

			accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	userID := params.Principal.UserID
	message, perms, err := readableMessage(params.Ctx, queries, params.Principal, params.MessageID)
	if err != nil {
		return PollAnswer{},

			err
	}
	if !perms.Has(PermAddReactions) {
		return PollAnswer{},

			ErrNoAnswers
	}
	poll, err := readPoll(params.Ctx, queries, params.MessageID)
	if err != nil {
		return PollAnswer{},

			err
	}
	now := time.Now()
	if pollClosed(poll, now) {
		return PollAnswer{},

			ErrPollClosed
	}
	var key []byte
	if poll.Anonymous {
		if key, err = voterKey(params.DataDir); err != nil {
			return PollAnswer{},

				err
		}
	}
	versions, err := queries.ListChatChannelKeys(params.Ctx, message.ChannelID)
	if err != nil {
		return PollAnswer{},

			err
	}
	if !slices.ContainsFunc(versions, func(k db.ChatChannelKey) bool { return k.Version == params.KeyVersion }) {
		return PollAnswer{},

			ErrInvalidPollAnswer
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
		return PollAnswer{},

			ErrAlreadyAnswered
	case errors.Is(err, sql.ErrNoRows):
		// Deleted between the read above and the write.
		return PollAnswer{},

			ErrNotPoll
	case err != nil:
		return PollAnswer{},

			err
	}
	p, err := loadPseudonyms(params.Ctx, queries, message.ChannelID)
	if err != nil {
		return PollAnswer{},

			err
	}
	if err := publishPollAnswer(params.Ctx, queries, params.EventBus, p, message, poll, row, userID, now); err != nil {
		log.Printf("chat: poll answer %d stored but not announced: %v", row.ID, err)
	}
	answer := answerFor(poll, row, userID, key)
	answer.UserID = p.id(answer.UserID)
	return answer, p.done()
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

// ClosePoll closes a poll for its author, who must still hold read_messages,
// and tells the channel's readers with chat_poll_closed. Closing a closed
// poll changes nothing and announces nothing. Anyone without read_messages
// gets ErrMessageNotFound, a message that isn't a poll ErrNotPoll, and anyone
// but the author ErrNotPollAuthor.
func ClosePoll(params ClosePollParams) (

	Poll, error) {
	if params.Database == nil {
		return Poll{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	message, _, err := readableMessage(params.Ctx, queries, params.Principal, params.MessageID)
	if err != nil {
		return Poll{}, err
	}
	if _, err := readPoll(params.Ctx, queries, params.MessageID); err != nil {
		return Poll{}, err
	}
	if message.AuthorID.Int64 != params.Principal.UserID {
		return Poll{}, ErrNotPollAuthor
	}
	closed, err := queries.CloseChatPoll(params.Ctx, params.MessageID)
	if err != nil {
		return Poll{}, err
	}
	poll, err := readPoll(params.Ctx, queries, params.MessageID)
	if err != nil {
		return Poll{}, err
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
	return pollFromRow(poll, time.Now()), nil
}

// keyState is a channel's key versions against its members, the ground truth
// for pending grants and rotation (#2417).
type keyState struct {
	// current is the newest version, 0 before any.
	current  int64
	versions []KeyVersion
	// members are the active accounts the channel's rows reach with
	// read_messages, the only ones entitled to the key.
	members map[int64]bool
	// kemKeys are the members with published chat keys, by account: the X-Wing
	// key grants are sealed to, in an anonymous channel the one each published
	// for that channel. A member whose app hasn't published one yet has none.
	kemKeys map[int64][]byte
	// holders maps a version to the accounts holding a grant of it.
	holders map[int64]map[int64]bool
	// strangers is whether a current-version grant belongs to an account that
	// is no longer an active member, or was deleted.
	strangers bool
	// unreadable is whether the current version has grants and none of them
	// is SealedKeyBytes long, as the grants of an app from before #5244 are.
	// A rejected or wiped grant leaves no row, so it never counts.
	unreadable bool
	// hidden is whether the channel hides its history from new members
	// (#4426). Then joins is the first version each member may hold, and a
	// member without one joined after the current version was made.
	hidden bool
	joins  map[int64]int64
}

// memberEventPayload is a member_set or member_removed event's payload.
type memberEventPayload struct {
	UserID  int64  `json:"userId,omitempty"`
	GroupID int64  `json:"groupId,omitempty"`
	Name    string `json:"name"`
	// Permissions is the set a member_set gave; absent from member_removed.
	Permissions Perms `json:"permissions,omitempty"`
}

// keyEventPayload is a key_created event's payload.
type keyEventPayload struct {
	Version int64 `json:"version"`
}

// rotationNeeded is whether someone outside the channel holds its current
// key, so the next message needs a new one, or every grant of it is in a
// format from before #5244, which only a new version mends, or, in a channel that hides its
// history (#4426), whether a member with published keys joined after the
// current version was made and may hold only one made from now on.
func (s keyState) rotationNeeded() bool {
	return s.current > 0 && (s.strangers || s.unreadable || len(s.newcomers()) > 0)
}

// newcomers are the members with published keys of a channel that hides its
// history who have no join point yet: they joined after the current version
// was made. Always none in a channel that shows it.
func (s keyState) newcomers() []int64 {
	newcomers := []int64{}
	if !s.hidden {
		return newcomers
	}
	for id := range s.kemKeys {
		if _, ok := s.joins[id]; !ok {
			newcomers = append(newcomers, id)
		}
	}
	slices.Sort(newcomers)
	return newcomers
}

// firstVersion is the oldest version member id may hold: 1 in a channel that
// shows its history, and in one that hides it their join point, or for a
// newcomer the version after the current one.
func (s keyState) firstVersion(id int64) int64 {
	if !s.hidden {
		return 1
	}
	if first, ok := s.joins[id]; ok {
		return first
	}
	return s.current + 1
}

// pending lists every member with published keys who lacks a version, by
// version then account. New members get every version, so they see history,
// unless the channel hides it (#4426): then only the versions from their
// join point on.
func (s keyState) pending() []PendingGrant {
	users := make([]int64, 0, len(s.kemKeys))
	for id := range s.kemKeys {
		users = append(users, id)
	}
	slices.Sort(users)
	pending := []PendingGrant{}
	for _, v := range s.versions {
		for _, id := range users {
			if !s.holders[v.Version][id] && v.Version >= s.firstVersion(id) {
				pending = append(pending, PendingGrant{Version: v.Version, UserID: id, KemPublicKey: s.kemKeys[id]})
			}
		}
	}
	return pending
}

// keyHolders are the members holding any version, who can fill a grant.
func (s keyState) keyHolders() []int64 {
	seen := map[int64]bool{}
	holders := []int64{}
	for _, v := range s.versions {
		for id := range s.holders[v.Version] {
			if !seen[id] {
				seen[id] = true
				holders = append(holders, id)
			}
		}
	}
	slices.Sort(holders)
	return holders
}

// attachmentReader counts the bytes of an upload as they are read, and fails
// with ErrAttachmentTooLarge on the read that passes MaxAttachmentBytes, so an
// oversized upload fails before it is committed to its final path.
type attachmentReader struct {
	r io.Reader
	n int64
}

func (a *attachmentReader) Read(p []byte) (int, error) {
	n, err := a.r.Read(p)
	a.n += int64(n)
	if a.n > MaxAttachmentBytes {
		return n, ErrAttachmentTooLarge
	}
	return n, err
}

// pseudonyms are the per-channel pseudonyms of an anonymous channel (#2949),
// and the one place a real account id is swapped for one. A nil *pseudonyms
// is any other channel, and every method on it leaves ids as they are.
//
// Crypto-bound ids (a reaction's or answer's additional data, a grant's
// recipient, an event's actor) are pseudonyms for every viewer, privileged or
// not, so one ciphertext or signature verifies for everyone. Only the member
// list tells a privileged viewer who is behind each one.
//
// A pseudonym is made the first time it is needed, so err holds the first
// write that failed; callers check it once with done.
type pseudonyms struct {
	ctx       context.Context
	queries   db.Querier
	channelID int64
	byUser    map[int64]db.ChatChannelPseudonym
	byID      map[int64]int64
	err       error
}

// id is the pseudonym of an account, made if it has none. 0 stays 0.
func (p *pseudonyms) id(userID int64) int64 {
	if p == nil || userID == 0 {
		return userID
	}
	if row, ok := p.byUser[userID]; ok {
		return row.PseudonymID
	}
	if p.err != nil {
		return 0
	}
	row, created, err := newPseudonym(p.ctx, p.queries, p.channelID, userID)
	if p.err = err; err != nil {
		return 0
	}
	if !created {
		// Someone else made it first: read theirs.
		if p.err = p.reload(); p.err != nil {
			return 0
		}
		row = p.byUser[userID]
	}
	p.byUser[userID], p.byID[row.PseudonymID] = row, userID
	return row.PseudonymID
}

// alias is the name an account goes by in the channel.
func (p *pseudonyms) alias(userID int64) string {
	p.id(userID)
	return p.byUser[userID].Alias
}

// user is the account behind an id a client sent: a pseudonym is looked up,
// and anything else is returned as it is. A pseudonym nobody holds stays the
// negative id it was, which names no account.
func (p *pseudonyms) user(id int64) int64 {
	if p == nil {
		return id
	}
	if account, ok := p.byID[id]; ok {
		return account
	}
	return id
}

// done is the first error making a pseudonym hit.
func (p *pseudonyms) done() error {
	if p == nil {
		return nil
	}
	return p.err
}

// reload reads the channel's pseudonyms again.
func (p *pseudonyms) reload() error {
	rows, err := p.queries.ListChatChannelPseudonyms(p.ctx, p.channelID)
	if err != nil {
		return err
	}
	p.byUser = make(map[int64]db.ChatChannelPseudonym, len(rows))
	p.byID = make(map[int64]int64, len(rows))
	for _, row := range rows {
		p.byUser[row.UserID] = row
		p.byID[row.PseudonymID] = row.UserID
	}
	return nil
}

// message swaps the author, and the account on each reaction and answer.
func (p *pseudonyms) message(m *Message) {
	if p == nil {
		return
	}
	m.AuthorID = p.id(m.AuthorID)
	for i := range m.Reactions {
		m.Reactions[i].UserID = p.id(m.Reactions[i].UserID)
	}
	if m.Poll != nil {
		for i := range m.Poll.Answers {
			m.Poll.Answers[i].UserID = p.id(m.Poll.Answers[i].UserID)
		}
	}
}

// keys swaps who created each version and who granted and received each
// grant.
func (p *pseudonyms) keys(versions []KeyVersion, grants []KeyGrant) {
	if p == nil {
		return
	}
	for i := range versions {
		versions[i].CreatedBy = p.id(versions[i].CreatedBy)
	}
	for i := range grants {
		grants[i].UserID = p.id(grants[i].UserID)
		grants[i].GrantedBy = p.id(grants[i].GrantedBy)
	}
}

// members shows a channel's rows to a viewer. A privileged viewer gets every
// account's pseudonym and alias beside it, in groups too. Anyone else gets no
// group's users, since a group of one, or the groups a pseudonym sits in, would
// unmask it: the group rows come first, in the order they came, with no users,
// then every active account the rows reach as an account row under its
// pseudonym and alias, with its effective set and no profile picture, by
// alias, so neither the order nor a missing row says anything about accounts.
func (p *pseudonyms) members(result *ListMembersResult, privileged bool) {
	if p == nil {
		return
	}
	if privileged {
		for i := range result.Members {
			m := &result.Members[i]
			if m.UserID != 0 {
				m.PseudonymID, m.Alias = p.id(m.UserID), p.alias(m.UserID)
			}
			for j := range m.Users {
				u := &m.Users[j]
				u.PseudonymID, u.Alias = p.id(u.ID), p.alias(u.ID)
			}
		}
	} else {
		users, err := memberUsers(p.ctx, p.queries, p.channelID)
		if err != nil && p.err == nil {
			p.err = err
		}
		members := make([]Member, 0, len(result.Members)+len(users))
		for _, m := range result.Members {
			if m.GroupID != 0 {
				m.Users = nil
				members = append(members, m)
			}
		}
		groups := len(members)
		for _, u := range users {
			id, alias := p.id(u.UserID), p.alias(u.UserID)
			members = append(members, Member{UserID: id, Name: alias, Permissions: u.Perms, PseudonymID: id, Alias: alias})
		}
		slices.SortFunc(members[groups:], func(a, b Member) int {
			return strings.Compare(strings.ToLower(a.Name), strings.ToLower(b.Name))
		})
		result.Members = members
	}
	if result.Event != nil {
		result.Event.ActorID = p.id(result.Event.ActorID)
	}
}

// resolvePerms is ResolvePerms on a Queries, which may be a transaction's.
// SQLite has no bitwise-OR aggregate, so the rows come back one by one and
// are joined here.
func resolvePerms(ctx context.Context, queries db.Querier, channelID, userID int64) (Perms, error) {
	if userID == 0 {
		return 0, nil
	}
	rows, err := queries.ListChatChannelPermsForUser(ctx, db.ListChatChannelPermsForUserParams{
		ChannelID: channelID,
		UserID:    sql.NullInt64{Int64: userID, Valid: true},
	})
	var perms Perms
	for _, row := range rows {
		perms |= Perms(row)
	}
	return perms, err
}

// authorize loads a channel and the caller's effective set on it, and checks
// the caller holds required. An empty set gets ErrChannelNotFound, so the
// caller can't tell the channel exists; a set without required gets
// ErrForbidden. An admin may manage any channel, never read what is in it,
// which this function never guards; their set is whatever their rows give.
func authorize(ctx context.Context, queries db.Querier, principal accessutil.Principal, channelID int64, required Perms) (db.ChatChannel, Perms, error) {
	channel, err := queries.GetChatChannel(ctx, channelID)
	if errors.Is(err, sql.ErrNoRows) {
		return db.ChatChannel{}, 0, ErrChannelNotFound
	}
	if err != nil {
		return db.ChatChannel{}, 0, err
	}
	perms, err := resolvePerms(ctx, queries, channelID, principal.UserID)
	direct := channel.Kind == KindDirect
	switch {
	case err != nil:
		return db.ChatChannel{}, 0, err
	// A direct message is its members' alone: an admin outside it gets the
	// 404 anyone else does (#2423), and nothing that needs a management
	// permission applies to it.
	case direct && perms == 0:
		return db.ChatChannel{}, 0, ErrChannelNotFound
	case direct && required != 0:
		return db.ChatChannel{}, 0, ErrDirectMessage
	case (principal.IsAdmin && !direct) || (perms != 0 && perms.Has(required)):
		return channel, perms, nil
	case perms == 0:
		return db.ChatChannel{}, 0, ErrChannelNotFound
	default:
		return db.ChatChannel{}, 0, ErrForbidden
	}
}

// memberRow is the set on the row for an account or a group, 0 when it has
// none.
func memberRow(ctx context.Context, queries db.Querier, channelID, userID, groupID int64) (Perms, error) {
	rows, err := queries.ListChatChannelMembers(ctx, channelID)
	if err != nil {
		return 0, err
	}
	for _, row := range rows {
		if (userID != 0 && row.UserID.Int64 == userID) || (groupID != 0 && row.GroupID.Int64 == groupID) {
			return Perms(row.Permissions), nil
		}
	}
	return 0, nil
}

// mayDemote applies the escalation bound to removing or downgrading a row
// (#2415). The target's set is the account's effective one, or the group's
// row: the row is what is being edited. It must be a strict subset of the
// caller's, unless the caller holds manage_channel; the creator's row is
// left to admins, whom the caller has already let through, and to the
// creator themselves.
func mayDemote(ctx context.Context, queries db.Querier, principal accessutil.Principal, channel db.ChatChannel, callerPerms Perms, userID int64, row Perms) error {
	if userID != 0 && channel.CreatedBy.Valid && channel.CreatedBy.Int64 == userID && userID != principal.UserID {
		return ErrCreatorRow
	}
	if callerPerms.Has(PermManageChannel) {
		return nil
	}
	target := row
	if userID != 0 {
		var err error
		if target, err = resolvePerms(ctx, queries, channel.ID, userID); err != nil {
			return err
		}
	}
	if target&^callerPerms != 0 || target == callerPerms {
		return ErrNotSubset
	}
	return nil
}

// validate trims a name and topic and checks them.
func validate(name, topic string) (string, string, error) {
	name, topic = strings.TrimSpace(name), strings.TrimSpace(topic)
	if name == "" || utf8.RuneCountInString(name) > MaxNameLength || strings.ContainsFunc(name, unicode.IsControl) {
		return "", "", ErrInvalidName
	}
	if utf8.RuneCountInString(topic) > MaxTopicLength {
		return "", "", ErrInvalidTopic
	}
	return name, topic, nil
}

// ensurePrincipal checks that an account is active or that a group exists.
func ensurePrincipal(ctx context.Context, queries db.Querier, userID, groupID int64) error {
	if userID != 0 {
		user, err := queries.GetUserByID(ctx, userID)
		if errors.Is(err, sql.ErrNoRows) || (err == nil && user.Status != authutil.StatusActive) {
			return accessutil.ErrPrincipalNotFound
		}
		return err
	}
	_, err := queries.GetGroup(ctx, groupID)
	if errors.Is(err, sql.ErrNoRows) {
		return accessutil.ErrPrincipalNotFound
	}
	return err
}

// isEveryone reports whether a group is the built-in everyone group.
func isEveryone(ctx context.Context, queries db.Querier, groupID int64) (bool, error) {
	group, err := queries.GetGroup(ctx, groupID)
	if errors.Is(err, sql.ErrNoRows) {
		return false, nil
	}
	return err == nil && group.Builtin != 0 && group.Name == "everyone", err
}

// isPrivate reports whether everyone has no row on a channel.
func isPrivate(ctx context.Context, queries db.Querier, channelID int64) (bool, error) {
	rows, err := queries.ListChatChannelMembers(ctx, channelID)
	if err != nil {
		return false, err
	}
	for _, row := range rows {
		if row.Builtin != 0 {
			return false, nil
		}
	}
	return true, nil
}

// channelFromRow is a channel as a caller with perms sees it.
func channelFromRow(row db.ChatChannel, perms Perms, private bool) Channel {
	return Channel{
		ID:              row.ID,
		ServerID:        row.ServerID,
		Kind:            row.Kind,
		Name:            row.Name,
		Topic:           row.Topic,
		IsDefault:       row.IsDefault != 0,
		IsPrivate:       private,
		Permissions:     perms,
		CreatedBy:       row.CreatedBy.Int64,
		CreatedAt:       row.CreatedAt,
		Forked:          row.Forked != 0,
		Anonymous:       row.Anonymous != 0,
		HideHistory:     row.HideHistory != 0,
		SlowModeSeconds: row.SlowModeSeconds,
		RetentionDays:   row.RetentionDays.Int64,
		AreaID:          nullableInt64Ptr(row.AreaID),
		AreaPosition:    row.AreaPosition,
	}
}

func nullableInt64Ptr(v sql.NullInt64) *int64 {
	if !v.Valid {
		return nil
	}
	n := v.Int64
	return &n
}

// slowModeExempt is whether slow mode leaves a poster out (#4434): an admin,
// or a holder of manage_channel or delete_messages, who run the channel.
func slowModeExempt(principal accessutil.Principal, perms Perms) bool {
	return principal.IsAdmin || perms&(PermManageChannel|PermDeleteMessages) != 0
}

// slowModeState sets SlowModeExempt and NextPostAt on a channel the caller
// sees. NextPostAt needs a query, so it runs only where slow mode is on and
// the caller reads the channel and is not exempt.
func slowModeState(ctx context.Context, queries db.Querier, principal accessutil.Principal, channel *Channel) error {
	channel.SlowModeExempt = slowModeExempt(principal, channel.Permissions)
	if channel.SlowModeExempt || channel.SlowModeSeconds == 0 || !channel.Permissions.Has(PermReadMessages) {
		return nil
	}
	next, err := nextPostAt(ctx, queries, principal.UserID, channel.ID, channel.SlowModeSeconds, math.MaxInt64)
	if err != nil || !next.After(time.Now()) {
		return err
	}
	channel.NextPostAt = &next
	return nil
}

// nextPostAt is when slow mode of seconds lets an account post to a channel
// after its last message there before id: the zero time when it has none.
func nextPostAt(ctx context.Context, queries db.Querier, userID, channelID, seconds, id int64) (time.Time, error) {
	previous, err := queries.GetPreviousChatMessageTime(ctx, db.GetPreviousChatMessageTimeParams{
		ChannelID: channelID, AuthorID: sql.NullInt64{Int64: userID, Valid: true}, ID: id,
	})
	if errors.Is(err, sql.ErrNoRows) {
		return time.Time{}, nil
	}
	if err != nil {
		return time.Time{}, err
	}
	return previous.Add(time.Duration(seconds) * time.Second), nil
}

// checkSlowMode refuses message, just inserted, with a *SlowModeError when it
// came sooner after its author's previous one in the channel than the
// channel's slow mode allows (#4434). Both times are the database's, so the
// server's clock enters into neither the decision nor the wait. Of two posts
// stored at once, the later id can have the earlier time, so the wait is capped
// at the slow mode.
func checkSlowMode(ctx context.Context, queries db.Querier, principal accessutil.Principal, perms Perms, message db.ChatMessage) error {
	if slowModeExempt(principal, perms) {
		return nil
	}
	channel, err := queries.GetChatChannel(ctx, message.ChannelID)
	if err != nil || channel.SlowModeSeconds == 0 {
		return err
	}
	next, err := nextPostAt(ctx, queries, principal.UserID, message.ChannelID, channel.SlowModeSeconds, message.ID)
	if err != nil {
		return err
	}
	if wait := next.Sub(message.CreatedAt); wait > 0 {
		return &SlowModeError{Wait: min(wait, time.Duration(channel.SlowModeSeconds)*time.Second)}
	}
	return nil
}

// memberUsers is every active account a channel's rows reach, with its
// effective set, by username. The query returns one row per account and
// membership row; this unions them.
func memberUsers(ctx context.Context, queries db.Querier, channelID int64) ([]ResolvedUser, error) {
	rows, err := queries.ListChatChannelMemberUsers(ctx, channelID)
	if err != nil {
		return nil, err
	}
	users := []ResolvedUser{}
	for _, row := range rows {
		if n := len(users); n > 0 && users[n-1].UserID == row.ID {
			users[n-1].Perms |= Perms(row.Permissions)
			continue
		}
		users = append(users, ResolvedUser{UserID: row.ID, Username: row.Username, Perms: Perms(row.Permissions)})
	}
	return users, nil
}

// memberIDs lists the active accounts a channel's rows reach: everyone who
// sees it.
func memberIDs(ctx context.Context, queries db.Querier, channelID int64) ([]int64, error) {
	users, err := memberUsers(ctx, queries, channelID)
	ids := make([]int64, 0, len(users))
	for _, user := range users {
		ids = append(ids, user.UserID)
	}
	return ids, err
}

// afterMembershipChange records the change as a channel event, tells everyone
// who was or now is a member, asks the key holders to fill a newcomer's grants
// or rotate, and returns the members as they now stand. The ask goes out here
// rather than waiting on WatchKeyNeeds (#2624), which stays as the fallback
// for changes that don't come through SetMember or RemoveMember.
//
// p shows the result to principal as ListMembers would, by the set principal
// holds after the change.
func afterMembershipChange(ctx context.Context, queries db.Querier, bus *eventbus.Bus, channelID int64, before []int64, dataDir string,
	kind string, principal accessutil.Principal, payload memberEventPayload, p *pseudonyms) (ListMembersResult, error) {
	after, err := memberIDs(ctx, queries, channelID)
	if err != nil {
		return ListMembersResult{}, err
	}
	if err := dropSavedOfLeavers(ctx, queries, channelID, before, after); err != nil {
		return ListMembersResult{}, err
	}
	event, err := recordEvent(ctx, queries, channelID, kind, principal.UserID, payload)
	if err != nil {
		return ListMembersResult{}, err
	}
	publish(bus, channelID, append(before, after...))
	// The change is committed: a failure here leaves the grant to the watcher
	// or the next client to open the channel, not the request.
	if _, err := notifyChannel(ctx, queries, bus, channelID); err != nil {
		log.Printf("[chatutil] key needs for channel %d: %v", channelID, err)
	}
	result, err := listMembers(ctx, queries, channelID, dataDir)
	if err != nil {
		return ListMembersResult{}, err
	}
	result.Event = &event
	perms, err := resolvePerms(ctx, queries, channelID, principal.UserID)
	if err != nil {
		return ListMembersResult{}, err
	}
	p.members(&result, privileged(principal, perms))
	return result, p.done()
}

// dmKey is a direct message's dm_key: its accounts' ids, sorted, joined by
// commas.
func dmKey(sorted []int64) string {
	parts := make([]string, len(sorted))
	for i, id := range sorted {
		parts[i] = strconv.FormatInt(id, 10)
	}
	return strings.Join(parts, ",")
}

// directMembers is a direct message's accounts, by username.
func directMembers(ctx context.Context, queries db.Querier, channelID int64) ([]MemberUser, error) {
	rows, err := queries.ListChatChannelMembers(ctx, channelID)
	members := make([]MemberUser, 0, len(rows))
	for _, row := range rows {
		if row.UserID.Valid {
			members = append(members, MemberUser{ID: row.UserID.Int64, Username: row.Name})
		}
	}
	return members, err
}

// checkFork checks that a direct message for the sorted members may be
// started from direct message fromID by userID: they are in it, and the
// members keep everyone in it and add someone.
func checkFork(ctx context.Context, queries db.Querier, userID, fromID int64, members []int64) error {
	from, err := queries.GetChatChannel(ctx, fromID)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && from.Kind != KindDirect) {
		return ErrChannelNotFound
	}
	if err != nil {
		return err
	}
	if perms, err := resolvePerms(ctx, queries, fromID, userID); err != nil || perms == 0 {
		if err == nil {
			err = ErrChannelNotFound
		}
		return err
	}
	were, err := directMembers(ctx, queries, fromID)
	if err != nil {
		return err
	}
	if len(were) >= len(members) {
		return ErrDirectMessageFork
	}
	for _, member := range were {
		if _, found := slices.BinarySearch(members, member.ID); !found {
			return ErrDirectMessageFork
		}
	}
	return nil
}

// announce is publish for a channel whose kind the caller hasn't read: a
// direct message's event is marked Direct, so admins outside it don't hear
// it. A channel it can't read is treated as one.
func announce(ctx context.Context, queries db.Querier, bus *eventbus.Bus, channelID int64, audience []int64) {
	if bus == nil {
		return
	}
	channel, err := queries.GetChatChannel(ctx, channelID)
	bus.Publish(eventbus.Event{
		Kind: eventbus.EventChatChannelChanged,
		Data: eventbus.ChatChannelChanged{ChannelID: channelID, Audience: audience, Direct: err != nil || channel.Kind == KindDirect},
	})
}

// publish sends chat_channel_changed to an audience. Duplicates are harmless.
func publish(bus *eventbus.Bus, channelID int64, audience []int64) {
	if bus == nil {
		return
	}
	bus.Publish(eventbus.Event{
		Kind: eventbus.EventChatChannelChanged,
		Data: eventbus.ChatChannelChanged{ChannelID: channelID, Audience: audience},
	})
}

// listMembers reads a channel's rows and folds each group's accounts into it.
func listMembers(ctx context.Context, queries db.Querier, channelID int64, dataDir string) (ListMembersResult, error) {
	rows, err := queries.ListChatChannelMembers(ctx, channelID)
	if err != nil {
		return ListMembersResult{}, err
	}
	groupUsers, err := queries.ListChatChannelGroupUsers(ctx, channelID)
	if err != nil {
		return ListMembersResult{}, err
	}
	labelRows, err := queries.ListChatChannelLabels(ctx, channelID)
	if err != nil {
		return ListMembersResult{}, err
	}
	labels := make(map[int64]string, len(labelRows))
	for _, row := range labelRows {
		labels[row.UserID] = row.Label
	}
	// ponytail: one stat per account shown, everyone listing every account.
	// Cache versions in memory if a household grows enough for it to show.
	users := map[int64][]MemberUser{}
	for _, row := range groupUsers {
		users[row.GroupID.Int64] = append(users[row.GroupID.Int64], MemberUser{
			ID:              row.UserID,
			Username:        row.Username,
			AvatarUpdatedAt: avatarVersion(dataDir, row.UserID),
			Label:           labels[row.UserID],
		})
	}
	members := make([]Member, 0, len(rows))
	for _, row := range rows {
		member := Member{
			UserID:      row.UserID.Int64,
			GroupID:     row.GroupID.Int64,
			Name:        row.Name,
			Builtin:     row.Builtin != 0,
			Permissions: Perms(row.Permissions),
		}
		if row.UserID.Valid {
			member.AvatarUpdatedAt = avatarVersion(dataDir, row.UserID.Int64)
			member.Label = labels[row.UserID.Int64]
		} else {
			member.Users = users[row.GroupID.Int64]
		}
		members = append(members, member)
	}
	return ListMembersResult{Members: members}, nil
}

// avatarVersion is a user's profile picture version in Unix milliseconds, 0
// when there is none or it can't be read; a missing cache-buster only costs
// the app a refetch.
func avatarVersion(dataDir string, userID int64) int64 {
	if dataDir == "" {
		return 0
	}
	stat, err := avatarutil.Stat(avatarutil.StatParams{DataDir: dataDir, UserID: userID})
	if err != nil || !stat.Exists {
		return 0
	}
	return stat.UpdatedAt.UnixMilli()
}

// keepingAnOwner runs change in one transaction and rolls it back with
// ErrLastOwner when it takes away the channel's last holder of manage_channel
// while other members remain (#2422). Admins may do that, since they can
// manage such a channel, and a channel that had no holder before the change
// is left to them too.
//
// The transaction locks the channel's row before anything else, an admin's
// too, so two changes to one channel's members run one after the other and
// the second counts what the first left (#3171).
func keepingAnOwner(ctx context.Context, database *db.DatabaseSqlc, principal accessutil.Principal, channelID int64, change func(db.Querier) error) error {
	return db.InTx(ctx, database.Db, func(q db.Querier) error {
		if err := q.LockChatChannel(ctx, channelID); err != nil {
			return err
		}
		if principal.IsAdmin {
			return change(q)
		}
		before, _, err := ownerCount(ctx, q, channelID)
		if err != nil {
			return err
		}
		if err := change(q); err != nil {
			return err
		}
		after, members, err := ownerCount(ctx, q, channelID)
		if err == nil && before > 0 && after == 0 && members > 0 {
			return ErrLastOwner
		}
		return err
	})
}

// ownerCount is how many active accounts hold manage_channel on a channel,
// directly or through a group, out of how many members it has.
func ownerCount(ctx context.Context, queries db.Querier, channelID int64) (int, int, error) {
	users, err := memberUsers(ctx, queries, channelID)
	count := 0
	for _, user := range users {
		if user.Perms.Has(PermManageChannel) {
			count++
		}
	}
	return count, len(users), err
}

// keysFromRow maps a user_chat_keys row to the Keys the API serves.
func keysFromRow(row db.UserChatKey) Keys {
	return Keys{
		BoxPublicKey:      row.BoxPublicKey,
		SignPublicKey:     row.SignPublicKey,
		KemPublicKey:      row.KemPublicKey,
		WrappedByPassword: row.WrappedByPassword,
		SaltPw:            row.SaltPw,
		WrappedByPhrase:   row.WrappedByPhrase,
		SaltRp:            row.SaltRp,
		KdfParams:         json.RawMessage(row.KdfParams),
		CreatedAt:         row.CreatedAt,
		UpdatedAt:         row.UpdatedAt,
	}
}

// requireMember checks the caller is in the conversation: holds
// read_messages on the channel. Admins get no pass here: grants, events and
// messages are for members, and anyone else, a delegated manager included,
// gets ErrChannelNotFound.
func requireMember(ctx context.Context, queries db.Querier, principal accessutil.Principal, channelID int64) error {
	_, err := memberPerms(ctx, queries, principal, channelID)
	return err
}

// memberPerms is the caller's effective set on a channel they read, which
// holds read_messages; anyone else, delegated managers and admins included,
// gets ErrChannelNotFound.
func memberPerms(ctx context.Context, queries db.Querier, principal accessutil.Principal, channelID int64) (Perms, error) {
	perms, err := resolvePerms(ctx, queries, channelID, principal.UserID)
	if err != nil {
		return 0, err
	}
	if !perms.Has(PermReadMessages) {
		return 0, ErrChannelNotFound
	}
	return perms, nil
}

// callerKeys are the caller's published Ed25519 key and X-Wing key, the
// latter nil until the caller's app publishes one (#5244), or
// ErrKeysNotFound. In an anonymous channel, whose pseudonyms p holds, they
// are the keys the caller published for that channel alone (#2949).
func callerKeys(ctx context.Context, queries db.Querier, principal accessutil.Principal, p *pseudonyms) (signKey, kemKey []byte, err error) {
	if p != nil {
		row := p.byUser[principal.UserID]
		if row.SignPublicKey == nil {
			return nil, nil, ErrKeysNotFound
		}
		return row.SignPublicKey, row.KemPublicKey, nil
	}
	row, err := queries.GetUserChatPublicKeys(ctx, principal.UserID)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil, ErrKeysNotFound
	}
	if err != nil {
		return nil, nil, err
	}
	return row.SignPublicKey, row.KemPublicKey, nil
}

// validGrant checks a sealed key and signature have the sizes they must.
func validGrant(sealedKey, signature []byte) bool {
	return len(sealedKey) == SealedKeyBytes && len(signature) == SignatureBytes
}

// grantSigned checks a grant's signature against the granter's published
// signing key, over GrantMessage (#2486). The recipient still verifies; this
// keeps garbage out of the table and off the event bus.
func grantSigned(signKey []byte, channelID int64, g GrantUpload) bool {
	if len(signKey) != ed25519.PublicKeySize || len(g.Signature) != ed25519.SignatureSize {
		return false
	}
	return ed25519.Verify(signKey, GrantMessage(channelID, g.Version, g.UserID, g.SealedKey), g.Signature)
}

// loadKeyState reads a channel's versions, members and grants.
func loadKeyState(ctx context.Context, queries db.Querier, channelID int64) (keyState, error) {
	keys, err := queries.ListChatChannelKeys(ctx, channelID)
	if err != nil {
		return keyState{}, err
	}
	users, err := memberUsers(ctx, queries, channelID)
	if err != nil {
		return keyState{}, err
	}
	p, err := loadPseudonyms(ctx, queries, channelID)
	if err != nil {
		return keyState{}, err
	}
	recipients, err := queries.ListChatKeyGrantRecipients(ctx, channelID)
	if err != nil {
		return keyState{}, err
	}
	channel, err := queries.GetChatChannel(ctx, channelID)
	if err != nil {
		return keyState{}, err
	}
	joins, err := queries.ListChatChannelJoins(ctx, channelID)
	if err != nil {
		return keyState{}, err
	}
	state := keyState{
		versions: make([]KeyVersion, 0, len(keys)),
		members:  map[int64]bool{},
		kemKeys:  map[int64][]byte{},
		holders:  map[int64]map[int64]bool{},
		hidden:   channel.HideHistory != 0,
		joins:    make(map[int64]int64, len(joins)),
	}
	for _, join := range joins {
		state.joins[join.UserID] = join.FirstVersion
	}
	for _, key := range keys {
		state.versions = append(state.versions, versionFromRow(key))
		state.current = max(state.current, key.Version)
		state.holders[key.Version] = map[int64]bool{}
	}
	// Only read_messages entitles a key (#2417): a delegated manager is never
	// pending, and losing read_messages makes a holder a stranger, which
	// rotates the key.
	for _, user := range users {
		if user.Perms.Has(PermReadMessages) {
			state.members[user.UserID] = true
		}
	}
	// In an anonymous channel (#2949) a member is sealed to by the key their
	// app published for that channel, and is pending only once it has.
	if p != nil {
		for userID, row := range p.byUser {
			if state.members[userID] && row.KemPublicKey != nil {
				state.kemKeys[userID] = row.KemPublicKey
			}
		}
	} else {
		published, err := queries.ListActiveUserChatPublicKeys(ctx)
		if err != nil {
			return keyState{}, err
		}
		for _, row := range published {
			if state.members[row.UserID] && row.KemPublicKey != nil {
				state.kemKeys[row.UserID] = row.KemPublicKey
			}
		}
	}
	currentRows, currentUsable := 0, 0
	for _, row := range recipients {
		if row.Version == state.current {
			currentRows++
		}
		// A grant in a format from before #5244 can't be opened, so it is
		// as good as none: its member is pending again.
		if row.SealedBytes != SealedKeyBytes {
			continue
		}
		if row.Version == state.current {
			currentUsable++
		}
		if row.Version == state.current && (!row.UserID.Valid || !state.members[row.UserID.Int64]) {
			state.strangers = true
		}
		if row.UserID.Valid && state.members[row.UserID.Int64] {
			state.holders[row.Version][row.UserID.Int64] = true
		}
	}
	state.unreadable = currentRows > 0 && currentUsable == 0
	return state, nil
}

// recordJoins brings a channel's join points up to date as key version
// version is made (#4426): every member without one may hold that version
// on, and an account no longer in loses its own, so coming back starts from
// a later one. A channel that shows its history keeps none.
func recordJoins(ctx context.Context, queries db.Querier, channelID int64, state keyState, version int64) error {
	if !state.hidden {
		return nil
	}
	for id := range state.members {
		if _, ok := state.joins[id]; ok {
			continue
		}
		if err := queries.InsertChatChannelJoin(ctx, db.InsertChatChannelJoinParams{ChannelID: channelID, UserID: id, FirstVersion: version}); err != nil {
			return err
		}
	}
	for id := range state.joins {
		if state.members[id] {
			continue
		}
		if err := queries.DeleteChatChannelJoin(ctx, db.DeleteChatChannelJoinParams{ChannelID: channelID, UserID: id}); err != nil {
			return err
		}
	}
	return nil
}

// setHideHistory turns hiding a channel's history from new members on or off
// (#4426). Turning it on gives every member already reading a join point of
// 1, so they keep the whole history; turning it off drops every join point.
func setHideHistory(ctx context.Context, queries db.Querier, channelID int64, hide bool) (db.ChatChannel, error) {
	var flag int64
	if hide {
		flag = 1
	}
	row, err := queries.SetChatChannelHideHistory(ctx, db.SetChatChannelHideHistoryParams{ID: channelID, HideHistory: flag})
	if err != nil {
		return row, err
	}
	if !hide {
		return row, queries.DeleteChatChannelJoins(ctx, channelID)
	}
	ids, err := readers(ctx, queries, channelID)
	if err != nil {
		return row, err
	}
	for _, id := range ids {
		if err := queries.InsertChatChannelJoin(ctx, db.InsertChatChannelJoinParams{ChannelID: channelID, UserID: id, FirstVersion: 1}); err != nil {
			return row, err
		}
	}
	return row, nil
}

// historyStart is the oldest key version whose messages userID is served on
// a channel (#4426): 0 on one that shows its history, otherwise their join
// point, or for a member who joined after the current version was made, the
// version after it, so nothing sealed before they joined.
func historyStart(ctx context.Context, queries db.Querier, channelID, userID int64) (int64, error) {
	channel, err := queries.GetChatChannel(ctx, channelID)
	if err != nil || channel.HideHistory == 0 {
		return 0, err
	}
	first, err := queries.GetChatChannelJoinVersion(ctx, db.GetChatChannelJoinVersionParams{ChannelID: channelID, UserID: userID})
	if !errors.Is(err, sql.ErrNoRows) {
		return first, err
	}
	keys, err := queries.ListChatChannelKeys(ctx, channelID)
	var current int64
	for _, key := range keys {
		current = max(current, key.Version)
	}
	return current + 1, err
}

// notifyChannel publishes chat_key_needed for one channel when it has pending
// grants or needs rotating, and reports whether it did.
func notifyChannel(ctx context.Context, queries db.Querier, bus *eventbus.Bus, channelID int64) (bool, error) {
	state, err := loadKeyState(ctx, queries, channelID)
	if err != nil {
		return false, err
	}
	if !state.rotationNeeded() && len(state.pending()) == 0 {
		return false, nil
	}
	holders := state.keyHolders()
	if len(holders) == 0 {
		return false, nil
	}
	publishTo(bus, eventbus.EventChatKeyNeeded, channelID, holders)
	return true, nil
}

// insertGrant stores a grant unless the recipient already has that version,
// and returns whichever is stored.
func insertGrant(ctx context.Context, queries db.Querier, channelID int64, g GrantUpload, granter int64, signKey []byte) (db.ChatKeyGrant, error) {
	recipient := sql.NullInt64{Int64: g.UserID, Valid: true}
	err := queries.InsertChatKeyGrant(ctx, db.InsertChatKeyGrantParams{
		ChannelID:      channelID,
		Version:        g.Version,
		UserID:         recipient,
		SealedKey:      g.SealedKey,
		GrantedBy:      sql.NullInt64{Int64: granter, Valid: true},
		GranterSignKey: signKey,
		Signature:      g.Signature,
	})
	if err != nil {
		return db.ChatKeyGrant{}, err
	}
	return queries.GetChatKeyGrant(ctx, db.GetChatKeyGrantParams{ChannelID: channelID, Version: g.Version, UserID: recipient})
}

// recordEvent writes a system event with a JSON payload, for the actor to
// sign.
func recordEvent(ctx context.Context, queries db.Querier, channelID int64, kind string, actor int64, payload any) (ChannelEvent, error) {
	text, err := json.Marshal(payload)
	if err != nil {
		return ChannelEvent{}, err
	}
	row, err := queries.CreateChatChannelEvent(ctx, db.CreateChatChannelEventParams{
		ChannelID: channelID,
		Kind:      kind,
		ActorID:   sql.NullInt64{Int64: actor, Valid: actor != 0},
		Payload:   string(text),
	})
	if err != nil {
		return ChannelEvent{}, err
	}
	return eventFromRow(row), nil
}

// memberPayload describes the account or group a member event is about. In
// an anonymous channel an account is its pseudonym and alias, since every
// member reads the payload and it is signed as it is.
func memberPayload(ctx context.Context, queries db.Querier, p *pseudonyms, userID, groupID int64, perms Perms) (memberEventPayload, error) {
	payload := memberEventPayload{UserID: userID, GroupID: groupID, Permissions: perms}
	if userID != 0 {
		user, err := queries.GetUserByID(ctx, userID)
		if err != nil {
			return payload, err
		}
		payload.Name = user.Username
		if p != nil {
			payload.UserID, payload.Name = p.id(userID), p.alias(userID)
		}
		return payload, p.done()
	}
	group, err := queries.GetGroup(ctx, groupID)
	if err != nil {
		return payload, err
	}
	payload.Name = group.Name
	return payload, nil
}

// publishTo sends a chat event carrying a channel id to an audience.
func publishTo(bus *eventbus.Bus, kind eventbus.EventKind, channelID int64, audience []int64) {
	if bus == nil || len(audience) == 0 {
		return
	}
	bus.Publish(eventbus.Event{Kind: kind, Data: eventbus.ChatChannelChanged{ChannelID: channelID, Audience: audience}})
}

// versionFromRow maps a chat_channel_keys row.
func versionFromRow(row db.ChatChannelKey) KeyVersion {
	return KeyVersion{Version: row.Version, CreatedBy: row.CreatedBy.Int64, CreatedAt: row.CreatedAt}
}

// grantFromRow maps a chat_key_grants row.
func grantFromRow(row db.ChatKeyGrant) KeyGrant {
	return KeyGrant{
		Version:        row.Version,
		UserID:         row.UserID.Int64,
		SealedKey:      row.SealedKey,
		GrantedBy:      row.GrantedBy.Int64,
		GranterSignKey: row.GranterSignKey,
		Signature:      row.Signature,
		CreatedAt:      row.CreatedAt,
	}
}

// eventFromRow maps a chat_channel_events row.
func eventFromRow(row db.ChatChannelEvent) ChannelEvent {
	return ChannelEvent{
		ID:            row.ID,
		ChannelID:     row.ChannelID,
		Kind:          row.Kind,
		ActorID:       row.ActorID.Int64,
		Payload:       row.Payload,
		Signature:     row.Signature,
		SignerSignKey: row.SignerSignKey,
		CreatedAt:     row.CreatedAt,
	}
}

// messageFromRow maps a chat_messages row.
func messageFromRow(row db.ChatMessage) Message {
	message := Message{
		ID:         row.ID,
		ChannelID:  row.ChannelID,
		AuthorID:   row.AuthorID.Int64,
		KeyVersion: row.KeyVersion,
		Ciphertext: row.Ciphertext,
		CreatedAt:  row.CreatedAt,
	}
	if row.EditedAt.Valid {
		message.EditedAt = &row.EditedAt.Time
	}
	if row.DeletedAt.Valid {
		message.DeletedAt = &row.DeletedAt.Time
	}
	message.RootID = row.RootID.Int64
	return message
}

// checkRoot refuses a reply's root (#4345): ErrRootNotFound when it is missing
// or in another channel, ErrNestedReply when it is itself a reply. A rootID
// of 0 is a channel message and passes. A deleted root passes too.
func checkRoot(ctx context.Context, queries db.Querier, channelID, rootID int64) error {
	if rootID == 0 {
		return nil
	}
	root, err := queries.GetChatMessage(ctx, rootID)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && root.ChannelID != channelID) {
		return ErrRootNotFound
	}
	if err != nil {
		return err
	}
	if root.RootID.Valid {
		return ErrNestedReply
	}
	return nil
}

// pageMessages reads one page of messages, oldest first: forward from after
// through newer, or backward from before through older, from the newest when
// before is 0. limit is capped at MaxMessagesPage; 0 means
// DefaultMessagesPage.
func pageMessages(forward bool, before, after, limit int64, older, newer func(id, limit int64) ([]db.ChatMessage, error)) ([]Message, error) {
	if limit <= 0 {
		limit = DefaultMessagesPage
	}
	limit = min(limit, MaxMessagesPage)
	var rows []db.ChatMessage
	var err error
	if forward {
		rows, err = newer(after, limit)
	} else {
		if before <= 0 {
			before = math.MaxInt64
		}
		rows, err = older(before, limit)
		slices.Reverse(rows)
	}
	if err != nil {
		return nil, err
	}
	messages := make([]Message, 0, len(rows))
	for _, row := range rows {
		messages = append(messages, messageFromRow(row))
	}
	return messages, nil
}

// publishMessage tells a channel's readers about a message: the whole row
// when it was created or edited, only its id when deleted.
func publishMessage(ctx context.Context, queries db.Querier, bus *eventbus.Bus, kind eventbus.EventKind, message Message) error {
	if bus == nil {
		return nil
	}
	audience, err := readers(ctx, queries, message.ChannelID)
	if err != nil {
		return err
	}
	data := eventbus.ChatMessageChanged{ChannelID: message.ChannelID, MessageID: message.ID, RootID: message.RootID, Audience: audience}
	if kind != eventbus.EventChatMessageDeleted {
		data.Message = message
	}
	bus.Publish(eventbus.Event{Kind: kind, Data: data})
	if message.RootID == 0 || kind == eventbus.EventChatMessageEdited {
		return nil
	}
	return publishBranch(ctx, queries, bus, message.ChannelID, message.RootID, audience)
}

// publishBranch tells a channel's readers what a root's side conversation
// looks like now that a reply to it was posted or deleted (#4346). A branch
// with no live reply left has a count of 0 and no lastReplyAt.
func publishBranch(ctx context.Context, queries db.Querier, bus *eventbus.Bus, channelID, rootID int64, audience []int64) error {
	// The count and the time are everyone's, so no account's marker is read.
	root := []Message{{ID: rootID}}
	if err := attachBranches(ctx, queries, 0, channelID, root); err != nil {
		return err
	}
	data := eventbus.ChatBranchChanged{ChannelID: channelID, MessageID: rootID, Audience: audience}
	if branch := root[0].Branch; branch != nil {
		data.ReplyCount, data.LastReplyAt = branch.ReplyCount, &branch.LastReplyAt
	}
	bus.Publish(eventbus.Event{Kind: eventbus.EventChatBranchChanged, Data: data})
	return nil
}

// readers is the accounts holding read_messages on a channel, the audience of
// anything carrying ciphertext: never a delegated manager (#2418).
func readers(ctx context.Context, queries db.Querier, channelID int64) ([]int64, error) {
	users, err := memberUsers(ctx, queries, channelID)
	if err != nil {
		return nil, err
	}
	audience := []int64{}
	for _, user := range users {
		if user.Perms.Has(PermReadMessages) {
			audience = append(audience, user.UserID)
		}
	}
	return audience, nil
}

// unreadCounts is an account's unread count in each channel that has one:
// the messages after its read marker that someone else wrote and nobody
// deleted. It covers every channel, readable or not; callers keep only the
// channels the account reads.
func unreadCounts(ctx context.Context, queries db.Querier, userID int64) (map[int64]int64, error) {
	rows, err := queries.CountChatUnreadForUser(ctx, userID)
	counts := make(map[int64]int64, len(rows))
	for _, row := range rows {
		counts[row.ChannelID] = row.Unread
	}
	return counts, err
}

// publishReadMarker tells userID's own sessions where a marker stands after
// a move. moved is how many rows the move changed; 0 publishes nothing.
func publishReadMarker(bus *eventbus.Bus, moved, userID int64, result MarkReadResult) {
	if moved == 0 || bus == nil {
		return
	}
	bus.Publish(eventbus.Event{Kind: eventbus.EventChatReadMarkerChanged, Data: eventbus.ChatReadMarkerChanged{
		ChannelID: result.ChannelID, RootID: result.RootID, LastReadMessageID: result.LastReadMessageID,
		UnreadCount: result.UnreadCount, UserID: userID,
	}})
}

// attachReadState sets UnreadCount, the branch counts (#4349),
// LastReadMessageID and the newest message (#4675) on each channel the
// account reads.
// ponytail: one marker query per readable channel. Fold the markers into
// CountChatUnreadForUser if a long channel list ever makes this slow.
func attachReadState(ctx context.Context, queries db.Querier, userID int64, channels []Channel) error {
	unread, err := unreadCounts(ctx, queries, userID)
	if err != nil {
		return err
	}
	rows, err := queries.CountChatBranchUnreadForUser(ctx, userID)
	if err != nil {
		return err
	}
	branches := make(map[int64]db.CountChatBranchUnreadForUserRow, len(rows))
	for _, row := range rows {
		branches[row.ChannelID] = row
	}
	lastRows, err := queries.ListChatLastMessagesForUser(ctx, userID)
	if err != nil {
		return err
	}
	last := make(map[int64]db.ListChatLastMessagesForUserRow, len(lastRows))
	for _, row := range lastRows {
		last[row.ChannelID] = row
	}
	for i := range channels {
		if !channels[i].Permissions.Has(PermReadMessages) {
			continue
		}
		channels[i].UnreadCount = unread[channels[i].ID]
		branch := branches[channels[i].ID]
		channels[i].BranchUnreadCount, channels[i].OtherBranchUnreadCount = branch.InvolvedUnread, branch.OtherUnread
		marker, err := queries.GetChatReadMarker(ctx, db.GetChatReadMarkerParams{UserID: userID, ChannelID: channels[i].ID})
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return err
		}
		channels[i].LastReadMessageID = marker
		if newest, ok := last[channels[i].ID]; ok {
			channels[i].LastMessageID, channels[i].LastMessageAt = newest.ID, &newest.CreatedAt
		}
	}
	return nil
}

// readableMessage is a message and the caller's set on its channel, or
// ErrMessageNotFound when either the message doesn't exist or the caller
// doesn't hold read_messages there.
func readableMessage(ctx context.Context, queries db.Querier, principal accessutil.Principal, messageID int64) (db.ChatMessage, Perms, error) {
	message, err := queries.GetChatMessage(ctx, messageID)
	if errors.Is(err, sql.ErrNoRows) {
		return db.ChatMessage{}, 0, ErrMessageNotFound
	}
	if err != nil {
		return db.ChatMessage{}, 0, err
	}
	perms, err := memberPerms(ctx, queries, principal, message.ChannelID)
	if errors.Is(err, ErrChannelNotFound) {
		return db.ChatMessage{}, 0, ErrMessageNotFound
	}
	return message, perms, err
}

func reactionFromRow(row db.ChatReaction) Reaction {
	return Reaction{
		ID:         row.ID,
		MessageID:  row.MessageID,
		UserID:     row.UserID,
		KeyVersion: row.KeyVersion,
		Ciphertext: row.Ciphertext,
		CreatedAt:  row.CreatedAt,
	}
}

// attachReactions fills in the reactions of messages, one page of a
// channel's messages sorted by id.
func attachReactions(ctx context.Context, queries db.Querier, channelID int64, messages []Message) error {
	if len(messages) == 0 {
		return nil
	}
	rows, err := queries.ListChatReactionsBetween(ctx, db.ListChatReactionsBetweenParams{
		ChannelID: channelID, FirstID: messages[0].ID, LastID: messages[len(messages)-1].ID,
	})
	if err != nil {
		return err
	}
	for _, row := range rows {
		i, found := slices.BinarySearchFunc(messages, row.MessageID, func(m Message, id int64) int { return cmp.Compare(m.ID, id) })
		if found {
			messages[i].Reactions = append(messages[i].Reactions, reactionFromRow(row))
		}
	}
	return nil
}

// attachBranches fills in the Branch of each of messages, one page of a
// channel's messages sorted by id, that has a live reply (#4346), with one
// query for the whole page. Its unread count and involvement are userID's.
func attachBranches(ctx context.Context, queries db.Querier, userID, channelID int64, messages []Message) error {
	if len(messages) == 0 {
		return nil
	}
	rows, err := queries.ListChatBranchSummariesBetween(ctx, db.ListChatBranchSummariesBetweenParams{
		UserID: userID, ChannelID: channelID, FirstID: messages[0].ID, LastID: messages[len(messages)-1].ID,
	})
	if err != nil {
		return err
	}
	for _, row := range rows {
		i, found := slices.BinarySearchFunc(messages, row.RootID, func(m Message, id int64) int { return cmp.Compare(m.ID, id) })
		if found {
			messages[i].Branch = &Branch{
				ReplyCount: row.ReplyCount, LastReplyAt: row.LastReplyAt, UnreadCount: row.UnreadCount, Involved: row.Involved,
			}
		}
	}
	return nil
}

// publishReaction tells a channel's readers a reaction on messageID was added,
// with the stored row, or removed, with reaction nil.
func publishReaction(ctx context.Context, queries db.Querier, bus *eventbus.Bus, channelID, messageID, reactionID int64, reaction *Reaction) error {
	if bus == nil {
		return nil
	}
	audience, err := readers(ctx, queries, channelID)
	if err != nil {
		return err
	}
	data := eventbus.ChatReactionChanged{ChannelID: channelID, MessageID: messageID, ReactionID: reactionID, Audience: audience}
	if reaction != nil {
		data.Reaction = *reaction
	}
	bus.Publish(eventbus.Event{Kind: eventbus.EventChatReactionChanged, Data: data})
	return nil
}

// repeatedPost answers a post that collided with a stored message. The
// caller's own message under the same client message id is a retry and comes
// back as it is. Otherwise the nonce is what collided: the caller's own live
// message with the same ciphertext is a retry too, and anything else is a
// replay.
func repeatedPost(params PostMessageParams) (PostMessageResult, error) {
	if params.ClientMessageID != "" {
		row, err := params.Database.Queries.GetChatMessageByClientID(params.Ctx, db.GetChatMessageByClientIDParams{
			ChannelID:       params.ChannelID,
			AuthorID:        sql.NullInt64{Int64: params.Principal.UserID, Valid: true},
			ClientMessageID: sql.NullString{String: params.ClientMessageID, Valid: true},
		})
		if err == nil {
			return PostMessageResult{Message: messageFromRow(row), Repeated: true}, nil
		}
		if !errors.Is(err, sql.ErrNoRows) {
			return PostMessageResult{}, err
		}
	}
	row, err := params.Database.Queries.GetChatMessageByNonce(params.Ctx, db.GetChatMessageByNonceParams{
		ChannelID: params.ChannelID, KeyVersion: params.KeyVersion, Nonce: params.Ciphertext[:NonceBytes],
	})
	if err != nil {
		return PostMessageResult{}, err
	}
	if row.AuthorID.Int64 != params.Principal.UserID || !bytes.Equal(row.Ciphertext, params.Ciphertext) {
		return PostMessageResult{}, ErrDuplicateMessage
	}
	return PostMessageResult{Message: messageFromRow(row), Repeated: true}, nil
}

// readPoll is a message's poll row, or ErrNotPoll.
func readPoll(ctx context.Context, queries db.Querier, messageID int64) (db.ChatPoll, error) {
	poll, err := queries.GetChatPoll(ctx, messageID)
	if errors.Is(err, sql.ErrNoRows) {
		return db.ChatPoll{}, ErrNotPoll
	}
	return poll, err
}

// pollClosesAt reports ErrPollClosesAt when at is set and is not after now,
// or is more than MaxPollClosesAfter after it (#3944). A nil close time never
// closes the poll on its own.
func pollClosesAt(at *time.Time, now time.Time) error {
	if at == nil {
		return nil
	}
	if !at.After(now) || at.After(now.Add(MaxPollClosesAfter)) {
		return ErrPollClosesAt
	}
	return nil
}

// pollClosed is whether a poll has stopped taking answers at now: its author
// closed it or its closing time has passed.
func pollClosed(poll db.ChatPoll, now time.Time) bool {
	return poll.ClosedAt.Valid || (poll.ClosesAt.Valid && !now.Before(poll.ClosesAt.Time))
}

// pollFromRow maps a chat_polls row, closed as of now.
func pollFromRow(row db.ChatPoll, now time.Time) Poll {
	poll := Poll{
		PollSettings: PollSettings{AllowChange: row.AllowChange, Anonymous: row.Anonymous, ResultsAfterClose: row.ResultsAfterClose},
		Closed:       pollClosed(row, now),
	}
	if row.ClosesAt.Valid {
		poll.ClosesAt = &row.ClosesAt.Time
	}
	if row.ClosedAt.Valid {
		poll.ClosedAt = &row.ClosedAt.Time
	}
	return poll
}

// answerFor maps an answer as viewer sees it: theirs or not, and nobody's on
// an anonymous poll. A viewer of 0 owns nothing. key is the poll voter key,
// which an anonymous poll needs to find the viewer's own answer; it is
// ignored otherwise.
func answerFor(poll db.ChatPoll, row db.ChatPollAnswer, viewer int64, key []byte) PollAnswer {
	answer := PollAnswer{
		ID:         row.ID,
		MessageID:  row.MessageID,
		UserID:     row.UserID.Int64,
		Mine:       viewer != 0 && row.UserID.Valid && row.UserID.Int64 == viewer,
		KeyVersion: row.KeyVersion,
		Ciphertext: row.Ciphertext,
		CreatedAt:  row.CreatedAt,
		UpdatedAt:  row.UpdatedAt,
	}
	if poll.Anonymous {
		tag := row.VoterTag
		if tag == nil {
			// Not converted yet (TagAnonymousPollAnswers): served the same.
			tag = voterTag(key, row.MessageID, row.UserID.Int64)
		}
		answer.UserID = 0
		answer.ID = anonymousAnswerID(tag)
		answer.Mine = viewer != 0 && hmac.Equal(tag, voterTag(key, row.MessageID, viewer))
		answer.CreatedAt = time.Time{}
		answer.UpdatedAt = time.Time{}
	}
	return answer
}

// anonymousAnswerID is an id for one account's answer on an anonymous poll,
// taken from its voter tag. It stays put when the answer changes, and it does
// not follow arrival order. A member cannot recompute it without the voter
// key, which the API never sends. The value stays inside a JSON number's
// exact integers, and is never 0.
func anonymousAnswerID(tag []byte) int64 {
	n := int64(binary.BigEndian.Uint64(tag[:8]) & ((1 << 52) - 1))
	if n == 0 {
		return 1
	}
	return n
}

// anonymousBatchDelay is how long an anonymous results-after-close poll waits
// before telling its author that answers changed. The note lands on a
// boundary of AnonymousResultsWindow at least one window away, so subtracting
// a fixed delay from it does not recover the second the answer arrived.
func anonymousBatchDelay(now time.Time) time.Duration {
	window := AnonymousResultsWindow
	if window <= 0 {
		return 0
	}
	now = now.UTC()
	return now.Add(window).Truncate(window).Add(window).Sub(now)
}

// visibleAnswers is the answers viewer may see: all of them, but only their
// own while a results-after-close poll is open and they didn't write it. An
// anonymous poll's answers are ordered by ciphertext, not by arrival.
// key is the poll voter key, ignored unless the poll is anonymous.
func visibleAnswers(poll db.ChatPoll, authorID, viewer int64, rows []db.ChatPollAnswer, now time.Time, key []byte) []PollAnswer {
	ownOnly := poll.ResultsAfterClose && !pollClosed(poll, now) && viewer != authorID
	answers := []PollAnswer{}
	for _, row := range rows {
		if answer := answerFor(poll, row, viewer, key); !ownOnly || answer.Mine {
			answers = append(answers, answer)
		}
	}
	if poll.Anonymous {
		slices.SortFunc(answers, func(a, b PollAnswer) int {
			if c := bytes.Compare(a.Ciphertext, b.Ciphertext); c != 0 {
				return c
			}
			return cmp.Compare(a.ID, b.ID)
		})
	}
	return answers
}

// withPoll is message with its poll, if it is one, as the viewer sees it.
func withPoll(ctx context.Context, queries db.Querier, dataDir string, viewer int64, message Message) (Message, error) {
	messages := []Message{message}
	err := attachPolls(ctx, queries, dataDir, message.ChannelID, viewer, messages)
	return messages[0], err
}

// attachPolls fills in the polls among messages, one page of a channel's
// messages sorted by id, with the answers viewer may see. dataDir holds the
// poll voter key, read only when a poll is anonymous.
func attachPolls(ctx context.Context, queries db.Querier, dataDir string, channelID, viewer int64, messages []Message) error {
	if len(messages) == 0 {
		return nil
	}
	first, last := messages[0].ID, messages[len(messages)-1].ID
	polls, err := queries.ListChatPollsBetween(ctx, db.ListChatPollsBetweenParams{ChannelID: channelID, FirstID: first, LastID: last})
	if err != nil || len(polls) == 0 {
		return err
	}
	rows, err := queries.ListChatPollAnswersBetween(ctx, db.ListChatPollAnswersBetweenParams{ChannelID: channelID, FirstID: first, LastID: last})
	if err != nil {
		return err
	}
	answers := map[int64][]db.ChatPollAnswer{}
	for _, row := range rows {
		answers[row.MessageID] = append(answers[row.MessageID], row)
	}
	var key []byte
	if slices.ContainsFunc(polls, func(p db.ChatPoll) bool { return p.Anonymous }) {
		if key, err = voterKey(dataDir); err != nil {
			return err
		}
	}
	now := time.Now()
	for _, row := range polls {
		i, found := slices.BinarySearchFunc(messages, row.MessageID, func(m Message, id int64) int { return cmp.Compare(m.ID, id) })
		if !found {
			continue
		}
		poll := pollFromRow(row, now)
		poll.Answers = visibleAnswers(row, messages[i].AuthorID, viewer, answers[row.MessageID], now, key)
		messages[i].Poll = &poll
	}
	return nil
}

// publishPollAnswer tells the readers who may see an answer that it changed.
// A poll that names who answered sends the answer itself, to every reader, or
// while a results-after-close poll is open only to its author and whoever
// answered. An anonymous poll sends no answer: a note that names the poll, so
// clients refetch. While a results-after-close anonymous poll is open, the
// person who answered hears that note at once and the author hears one note
// on a later clock boundary, so the arrival second is not the note's time.
// userID is who answered, which an anonymous poll's row does not hold. p is
// the channel's pseudonyms, which the answer is shown under.
func publishPollAnswer(ctx context.Context, queries db.Querier, bus *eventbus.Bus, p *pseudonyms, message db.ChatMessage, poll db.ChatPoll, row db.ChatPollAnswer, userID int64, now time.Time) error {
	if bus == nil {
		return nil
	}
	audience, err := readers(ctx, queries, message.ChannelID)
	if err != nil {
		return err
	}
	if poll.Anonymous {
		publishAnonymousPollNote(bus, message, poll, userID, audience, now)
		return nil
	}
	if poll.ResultsAfterClose && !pollClosed(poll, now) {
		audience = slices.DeleteFunc(audience, func(id int64) bool { return id != message.AuthorID.Int64 && id != userID })
	}
	answer := answerFor(poll, row, 0, nil)
	answer.UserID = p.id(answer.UserID)
	bus.Publish(eventbus.Event{Kind: eventbus.EventChatPollAnswerChanged, Data: eventbus.ChatPollAnswerChanged{
		ChannelID: message.ChannelID, MessageID: message.ID, Answer: answer, Audience: audience,
	}})
	return p.done()
}

// publishAnonymousPollNote sends chat_poll_answers_changed for one anonymous
// poll. who is the only argument that differs between the immediate note and
// the author's delayed one.
func publishAnonymousPollNote(bus *eventbus.Bus, message db.ChatMessage, poll db.ChatPoll, userID int64, audience []int64, now time.Time) {
	note := func(who []int64) eventbus.Event {
		return eventbus.Event{Kind: eventbus.EventChatPollAnswersChanged, Data: eventbus.ChatPollAnswersChanged{
			ChannelID: message.ChannelID, MessageID: message.ID, Audience: who,
		}}
	}
	if !poll.ResultsAfterClose || pollClosed(poll, now) {
		bus.Publish(note(audience))
		return
	}
	bus.Publish(note([]int64{userID}))
	if userID == message.AuthorID.Int64 {
		return
	}
	bus.PublishOnceAfter("anon-poll:"+strconv.FormatInt(message.ID, 10), anonymousBatchDelay(now), note([]int64{message.AuthorID.Int64}))
}
