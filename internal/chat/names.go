package chat

import (
	"context"
	"net/http"
	"regexp"
	"slices"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"golang.org/x/text/unicode/norm"
)

// MaxNicknameLength and MaxLabelLength cap a nickname and a label, in
// characters. A username has at most 32 too.
const (
	MaxNicknameLength = 32
	MaxLabelLength    = 32
)

// maxStackedMarks is how many combining marks may follow one another, which
// every written language fits in and text drawn over its neighbors does not.
const maxStackedMarks = 3

var (
	// ErrInvalidNickname reports a nickname cleanNickname refuses.
	ErrInvalidNickname error = serverutil.NewHttpError(http.StatusBadRequest, "a nickname has 1 to 32 letters, numbers, spaces, and . ' - _, and each word keeps to one alphabet")
	// ErrReservedNickname reports a nickname chat already gives a meaning.
	ErrReservedNickname error = serverutil.NewHttpError(http.StatusBadRequest, "chat uses that name for something else; pick another")
	// ErrNicknameTaken reports a nickname that is another account's username
	// or nickname, or an alias in an anonymous channel. It never says which: that
	// an alias exists is all a refusal may give away (docs/chat-security.md).
	ErrNicknameTaken error = serverutil.NewHttpError(http.StatusConflict, "that name is already in use")
	// ErrInvalidLabel reports a label cleanLabel refuses.
	ErrInvalidLabel error = serverutil.NewHttpError(http.StatusBadRequest, "a label has at most 32 characters, with no line breaks and nothing invisible")
	// ErrAnonymousLabel reports a label in an anonymous channel, which could
	// say who is behind an alias.
	ErrAnonymousLabel error = serverutil.NewHttpError(http.StatusBadRequest, "an anonymous channel has no labels")
	// ErrNamesAdminOnly reports clearing somebody else's nickname or label
	// without being an admin.
	ErrNamesAdminOnly error = serverutil.NewHttpError(http.StatusForbidden, "only an admin can clear someone else's nickname or label")
)

// reservedNickname is what no nickname may be, folded: @everyone with
// anything after it, the words the app shows in place of a name, and the
// aliases an anonymous channel draws, so that asking for one can't count them.
var reservedNickname = regexp.MustCompile(`^(everyone( .*)?|you|only you|someone|former member|deleted account|anonymous( \d+)?)$`)

// Nickname is what one account goes by in chat (#5386).
type Nickname struct {
	UserID   int64  `json:"userId"`
	Username string `json:"username"`
	// Nickname is empty when the account has none.
	Nickname string `json:"nickname"`
}

// ListNicknamesResult is every active account that has a nickname.
type ListNicknamesResult struct {
	Nicknames []Nickname `json:"nicknames"`
}

// ListNicknames lists the nicknames of the active accounts, whose ids and
// usernames any signed-in account can already list. This is the only place a
// nickname is served: a channel's own responses and events never hold one, so
// an anonymous channel has none to give away.
func ListNicknames(ctx context.Context, database *db.DatabaseSqlc) (ListNicknamesResult, error) {
	rows, err := database.Queries.ListChatNicknames(ctx)
	if err != nil {
		return ListNicknamesResult{}, err
	}
	result := ListNicknamesResult{Nicknames: make([]Nickname, 0, len(rows))}
	for _, row := range rows {
		result.Nicknames = append(result.Nicknames, Nickname(row))
	}
	return result, nil
}

// SetNicknameParams changes the caller's own nickname.
type SetNicknameParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_nicknames_changed. Nil skips it.
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	// Nickname is the new one; blank clears it.
	Nickname string
}

// SetNickname gives the caller a nickname in every chat but an anonymous
// channel, or clears it. It is tidied by cleanNickname, and may not be, in any
// case, somebody else's nickname or username, one of a pending account or an
// open invitation included, or an alias in any anonymous channel, the caller's
// own alias too (ErrNicknameTaken).
func SetNickname(params SetNicknameParams) (Nickname, error) {
	user, err := params.Database.Queries.GetUserByID(params.Ctx, params.Principal.UserID)
	if err != nil {
		return Nickname{}, err
	}
	result := Nickname{UserID: user.ID, Username: user.Username}
	if strings.TrimSpace(params.Nickname) == "" {
		return result, ClearNickname(params.Ctx, params.Database, params.EventBus, params.Principal, user.ID)
	}
	if result.Nickname, err = cleanNickname(params.Nickname); err != nil {
		return Nickname{}, err
	}
	key := nameKey(result.Nickname)
	err = db.InTx(params.Ctx, params.Database.Db, func(q db.Querier) error {
		if err := q.LockChatNames(params.Ctx); err != nil {
			return err
		}
		// ponytail: folds every username and alias on the Quark. Store a folded
		// key beside each if a household ever has enough for it to show.
		names, err := q.ListNamesUserMayNotTake(params.Ctx, db.ListNamesUserMayNotTakeParams{UserID: user.ID, Now: time.Now().UTC()})
		if err != nil {
			return err
		}
		if slices.ContainsFunc(names, func(name string) bool { return nameKey(name) == key }) {
			return ErrNicknameTaken
		}
		return q.SetChatNickname(params.Ctx, db.SetChatNicknameParams{UserID: user.ID, Nickname: result.Nickname, NameKey: key})
	})
	if sqlutil.IsUniqueConstraintErr(err) {
		return Nickname{}, ErrNicknameTaken
	}
	if err != nil {
		return Nickname{}, err
	}
	publishNicknamesChanged(params.EventBus)
	return result, nil
}

// ClearNickname takes an account's nickname away: the caller's own, or
// anyone's for an admin. Nobody can set another account's. Clearing none does
// nothing.
func ClearNickname(ctx context.Context, database *db.DatabaseSqlc, bus *eventbus.Bus, principal accessutil.Principal, userID int64) error {
	if userID != principal.UserID && !principal.IsAdmin {
		return ErrNamesAdminOnly
	}
	cleared, err := database.Queries.DeleteChatNickname(ctx, userID)
	if err == nil && cleared > 0 {
		publishNicknamesChanged(bus)
	}
	return err
}

// publishNicknamesChanged tells open apps to fetch the nicknames again. It
// goes to everyone and says nothing about whose changed. It is never
// chat_channel_changed for the channels the account is in, which would tie the
// account to an anonymous one.
func publishNicknamesChanged(bus *eventbus.Bus) {
	if bus != nil {
		bus.Publish(eventbus.Event{Kind: eventbus.EventChatNicknamesChanged})
	}
}

// SetLabelParams changes the caller's own label in one chat.
type SetLabelParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_channel_changed. Nil skips it.
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	ChannelID int64
	// Label is the new one; blank clears it.
	Label string
}

// SetLabelResult is the label as stored, empty when there is none.
type SetLabelResult struct {
	Label string `json:"label"`
}

// SetLabel puts a label beside the caller's name in one channel or direct
// message they are in, or clears it (#5386). It names nobody and grants
// nothing, so it need not be unique. An anonymous channel is
// ErrAnonymousLabel, and an admin outside the channel ErrMemberNotFound; other
// access errors are authorize's.
func SetLabel(params SetLabelParams) (SetLabelResult, error) {
	label, err := cleanLabel(params.Label)
	if err != nil {
		return SetLabelResult{}, err
	}
	queries := params.Database.Queries
	channel, perms, err := authorize(params.Ctx, queries, params.Principal, params.ChannelID, 0)
	if err != nil {
		return SetLabelResult{}, err
	}
	if perms == 0 {
		return SetLabelResult{}, ErrMemberNotFound
	}
	if channel.Anonymous != 0 {
		return SetLabelResult{}, ErrAnonymousLabel
	}
	if label == "" {
		_, err = queries.DeleteChatChannelLabel(params.Ctx, db.DeleteChatChannelLabelParams{ChannelID: channel.ID, UserID: params.Principal.UserID})
	} else {
		err = queries.SetChatChannelLabel(params.Ctx, db.SetChatChannelLabelParams{ChannelID: channel.ID, UserID: params.Principal.UserID, Label: label})
	}
	if err != nil {
		return SetLabelResult{}, err
	}
	return SetLabelResult{Label: label}, announceMembers(params.Ctx, queries, params.EventBus, channel.ID)
}

// ClearLabel takes an account's label in one chat away, for an admin the chat
// is open to: any channel, and only their own direct messages. An anonymous
// channel is ErrAnonymousLabel whatever account is named, so the answer says
// nothing about who is in it.
func ClearLabel(ctx context.Context, database *db.DatabaseSqlc, bus *eventbus.Bus, principal accessutil.Principal, channelID, userID int64) error {
	channel, _, err := authorize(ctx, database.Queries, principal, channelID, 0)
	if err != nil {
		return err
	}
	if !principal.IsAdmin {
		return ErrNamesAdminOnly
	}
	if channel.Anonymous != 0 {
		return ErrAnonymousLabel
	}
	cleared, err := database.Queries.DeleteChatChannelLabel(ctx, db.DeleteChatChannelLabelParams{ChannelID: channelID, UserID: userID})
	if err != nil || cleared == 0 {
		return err
	}
	return announceMembers(ctx, database.Queries, bus, channelID)
}

// announceMembers is announce to everyone who sees the channel.
func announceMembers(ctx context.Context, queries db.Querier, bus *eventbus.Bus, channelID int64) error {
	audience, err := memberIDs(ctx, queries, channelID)
	if err == nil {
		announce(ctx, queries, bus, channelID, audience)
	}
	return err
}

// nameKey is a name as it is compared: letters that only differ in width,
// case or how an accent is spelled are the same.
func nameKey(name string) string {
	return norm.NFKC.String(strings.ToLower(norm.NFKC.String(name)))
}

// cleanNickname is nickname normalized, with its spaces tidied, or
// ErrInvalidNickname or ErrReservedNickname. Only letters, their marks,
// numbers, spaces and . ' - _ are let in: that keeps out everything invisible
// or reordering, "@", the comma that separates people in a direct message's
// name, and a symbol that could pass for a badge. A word that mixes Latin
// with Cyrillic or Greek letters is refused too, since those have letters that
// look the same.
func cleanNickname(nickname string) (string, error) {
	if !utf8.ValidString(nickname) || strings.ContainsFunc(nickname, unicode.IsControl) {
		return "", ErrInvalidNickname
	}
	words := strings.Fields(norm.NFKC.String(nickname))
	clean := strings.Join(words, " ")
	if utf8.RuneCountInString(clean) > MaxNicknameLength || stacksMarks(clean) ||
		!strings.ContainsFunc(clean, func(r rune) bool { return unicode.IsLetter(r) || unicode.IsNumber(r) }) ||
		strings.ContainsFunc(clean, func(r rune) bool {
			return invisible(r) || !unicode.IsLetter(r) && !unicode.IsMark(r) && !unicode.IsNumber(r) && !strings.ContainsRune(" .'’-_", r)
		}) {
		return "", ErrInvalidNickname
	}
	for _, word := range words {
		if strings.ContainsFunc(word, func(r rune) bool { return unicode.Is(unicode.Latin, r) }) &&
			strings.ContainsFunc(word, func(r rune) bool { return unicode.In(r, unicode.Cyrillic, unicode.Greek) }) {
			return "", ErrInvalidNickname
		}
	}
	if reservedNickname.MatchString(nameKey(clean)) {
		return "", ErrReservedNickname
	}
	return clean, nil
}

// cleanLabel is label with its spaces tidied, or ErrInvalidLabel. Anything
// that can be seen is let in, emoji included, so the joiners and the variation
// selector they are built with are too.
func cleanLabel(label string) (string, error) {
	if !utf8.ValidString(label) || strings.ContainsFunc(label, unicode.IsControl) {
		return "", ErrInvalidLabel
	}
	clean := strings.Join(strings.Fields(norm.NFC.String(label)), " ")
	if clean == "" {
		return "", nil
	}
	joins := func(r rune) bool { return r == '\u200c' || r == '\u200d' || r == '\ufe0f' }
	if utf8.RuneCountInString(clean) > MaxLabelLength || stacksMarks(clean) ||
		strings.ContainsFunc(clean, func(r rune) bool { return !joins(r) && r != ' ' && (invisible(r) || !unicode.IsGraphic(r)) }) ||
		!strings.ContainsFunc(clean, func(r rune) bool { return !joins(r) && r != ' ' && !unicode.IsMark(r) }) {
		return "", ErrInvalidLabel
	}
	return clean, nil
}

// invisible is whether a character is drawn as nothing though Unicode calls
// it a letter, a mark or a symbol.
func invisible(r rune) bool {
	return r == '\u2800' || unicode.In(r, unicode.Other_Default_Ignorable_Code_Point, unicode.Variation_Selector)
}

// stacksMarks is whether text piles more than maxStackedMarks combining marks
// on one letter.
func stacksMarks(text string) bool {
	marks := 0
	for _, r := range norm.NFD.String(text) {
		if !unicode.In(r, unicode.Mn, unicode.Me) {
			marks = 0
		} else if marks++; marks > maxStackedMarks {
			return true
		}
	}
	return false
}
