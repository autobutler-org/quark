package chatutil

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
	"log"
	"math"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/avatarutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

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
	}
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
// server's clock does not enter into it.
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
	if message.CreatedAt.Before(next) {
		return &SlowModeError{NextPostAt: next}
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
	// ponytail: one stat per account shown, everyone listing every account.
	// Cache versions in memory if a household grows enough for it to show.
	users := map[int64][]MemberUser{}
	for _, row := range groupUsers {
		users[row.GroupID.Int64] = append(users[row.GroupID.Int64], MemberUser{
			ID:              row.UserID,
			Username:        row.Username,
			AvatarUpdatedAt: avatarVersion(dataDir, row.UserID),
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

// callerSignKey is the caller's published Ed25519 key, or ErrKeysNotFound. In
// an anonymous channel, whose pseudonyms p holds, it is the key the caller
// published for that channel alone (#2949).
func callerSignKey(ctx context.Context, queries db.Querier, principal accessutil.Principal, p *pseudonyms) ([]byte, error) {
	if p != nil {
		if key := p.byUser[principal.UserID].SignPublicKey; key != nil {
			return key, nil
		}
		return nil, ErrKeysNotFound
	}
	row, err := queries.GetUserChatPublicKeys(ctx, principal.UserID)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrKeysNotFound
	}
	if err != nil {
		return nil, err
	}
	return row.SignPublicKey, nil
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
		boxKeys:  map[int64][]byte{},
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
			if state.members[userID] && row.BoxPublicKey != nil {
				state.boxKeys[userID] = row.BoxPublicKey
			}
		}
	} else {
		published, err := queries.ListActiveUserChatPublicKeys(ctx)
		if err != nil {
			return keyState{}, err
		}
		for _, row := range published {
			if state.members[row.UserID] {
				state.boxKeys[row.UserID] = row.BoxPublicKey
			}
		}
	}
	for _, row := range recipients {
		if row.Version == state.current && (!row.UserID.Valid || !state.members[row.UserID.Int64]) {
			state.strangers = true
		}
		if row.UserID.Valid && state.members[row.UserID.Int64] {
			state.holders[row.Version][row.UserID.Int64] = true
		}
	}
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

// attachReadState sets UnreadCount, the branch counts (#4349) and
// LastReadMessageID on each channel the account reads.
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
