// cspell:words apns

// Package push manages zero-knowledge APNs wake token registration, scoped
// wake-summary reads for the iOS NotificationServiceExtension, and outbound
// wake-ping dispatch on new chat messages (#5523).
package push

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"net/http"
	"slices"
	"strings"
	"unicode"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

const (
	// DefaultRelayURL is the default stateless zero-knowledge APNs wake relay.
	// Quark never contacts it unless at least one Apple device has registered a token.
	DefaultRelayURL = "https://quark.push.autobutler.org"

	// PlatformIOS and PlatformMacOS are the remote-push platforms Quark supports,
	// both through APNs under one bundle ID; Android stays Google-free (#1602).
	PlatformIOS   = "ios"
	PlatformMacOS = "macos"

	maxDeviceIDLen = 128
	minTokenHexLen = 64
	maxTokenHexLen = 256
	wakeTokenBytes = 32
)

var (
	// ErrInvalidDeviceID reports a missing or malformed device identifier.
	ErrInvalidDeviceID error = serverutil.NewHttpError(http.StatusBadRequest, "deviceId must be 1 to 128 printable characters with no whitespace")
	// ErrUnsupportedPlatform reports a push platform other than ios or macos.
	ErrUnsupportedPlatform error = serverutil.NewHttpError(http.StatusBadRequest, "platform must be ios or macos")
	// ErrInvalidToken reports a device push token that is not valid hex.
	ErrInvalidToken error = serverutil.NewHttpError(http.StatusBadRequest, "token must be 64 to 256 hex characters")
	// ErrInvalidWakeToken reports a missing, unknown, or revoked wake secret.
	ErrInvalidWakeToken error = serverutil.NewHttpError(http.StatusUnauthorized, "invalid wake token")
)

// ResolveRelayURL normalizes QUARK_PUSH_RELAY_URL. Empty uses DefaultRelayURL;
// "off", "disabled", "none", or "false" disables outbound wakes completely.
func ResolveRelayURL(raw string) string {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return DefaultRelayURL
	}
	switch strings.ToLower(trimmed) {
	case "off", "disabled", "none", "false":
		return ""
	default:
		return strings.TrimRight(trimmed, "/")
	}
}

// RegisterTokenInput is the request payload for PUT /api/v1/push/tokens.
type RegisterTokenInput struct {
	DeviceID string `json:"deviceId"`
	Platform string `json:"platform" enum:"ios,macos"`
	Token    string `json:"token"`
	Sandbox  bool   `json:"sandbox,omitempty"`
}

// RegisterTokenResult is returned once by PUT /api/v1/push/tokens. WakeToken is
// the narrow, read-only secret that only GET /api/v1/push/wake-summary accepts.
type RegisterTokenResult struct {
	DeviceID  string `json:"deviceId"`
	Platform  string `json:"platform"`
	WakeToken string `json:"wakeToken"`
}

// StatusResult is returned by GET /api/v1/push/status without revealing raw tokens.
type StatusResult struct {
	RelayConfigured   bool  `json:"relayConfigured"`
	RegisteredDevices int64 `json:"registeredDevices"`
}

// WakeSummaryResult is returned by GET /api/v1/push/wake-summary to a
// NotificationServiceExtension waking on an empty APNs ping. It carries only
// display labels (channel or direct-message names) and never message ciphertext.
type WakeSummaryResult struct {
	Title       string `json:"title"`
	Body        string `json:"body"`
	Link        string `json:"link,omitempty"`
	UnreadCount int64  `json:"unreadCount"`
	Suppress    bool   `json:"suppress"`
}

// RegisterToken validates input, transfers ownership if another account held
// the same APNs token, stores only the SHA-256 hash of a fresh wake secret, and
// returns that secret once.
func RegisterToken(ctx context.Context, database *db.DatabaseSqlc, userID int64, input RegisterTokenInput) (RegisterTokenResult, error) {
	if database == nil {
		return RegisterTokenResult{}, accessutil.ErrNoDatabase
	}
	deviceID, err := validateDeviceID(input.DeviceID)
	if err != nil {
		return RegisterTokenResult{}, err
	}
	platform := strings.ToLower(strings.TrimSpace(input.Platform))
	if platform != PlatformIOS && platform != PlatformMacOS {
		return RegisterTokenResult{}, ErrUnsupportedPlatform
	}
	token, err := normalizeHexToken(input.Token)
	if err != nil {
		return RegisterTokenResult{}, err
	}

	wakeToken, wakeHash, err := generateWakeToken()
	if err != nil {
		return RegisterTokenResult{}, err
	}

	err = db.InTx(ctx, database.Db, func(q db.Querier) error {
		if err := q.DeleteConflictingPushToken(ctx, db.DeleteConflictingPushTokenParams{
			Platform: platform,
			Token:    token,
			UserID:   userID,
			DeviceID: deviceID,
		}); err != nil {
			return err
		}
		_, err := q.UpsertPushToken(ctx, db.UpsertPushTokenParams{
			UserID:        userID,
			DeviceID:      deviceID,
			Platform:      platform,
			Token:         token,
			Sandbox:       input.Sandbox,
			WakeTokenHash: wakeHash,
		})
		return err
	})
	if err != nil {
		return RegisterTokenResult{}, err
	}

	return RegisterTokenResult{
		DeviceID:  deviceID,
		Platform:  platform,
		WakeToken: wakeToken,
	}, nil
}

// UnregisterToken deletes a device's push token and immediately invalidates its
// wake secret. Deleting an absent device is a no-op.
func UnregisterToken(ctx context.Context, database *db.DatabaseSqlc, userID int64, deviceID string) error {
	if database == nil {
		return accessutil.ErrNoDatabase
	}
	clean, err := validateDeviceID(deviceID)
	if err != nil {
		return err
	}
	_, err = database.Queries.DeletePushTokenForDevice(ctx, db.DeletePushTokenForDeviceParams{
		UserID:   userID,
		DeviceID: clean,
	})
	return err
}

// Status reports whether a push relay is configured and how many devices this
// account currently has registered.
func Status(ctx context.Context, database *db.DatabaseSqlc, userID int64, relayURL string) (StatusResult, error) {
	if database == nil {
		return StatusResult{}, accessutil.ErrNoDatabase
	}
	count, err := database.Queries.CountPushTokensForUser(ctx, userID)
	if err != nil {
		return StatusResult{}, err
	}
	return StatusResult{
		RelayConfigured:   strings.TrimSpace(relayURL) != "",
		RegisteredDevices: count,
	}, nil
}

// WakeSummary authenticates the caller strictly via a per-device wake secret
// and returns minimal display labels for the account's newest unread chat
// channel that is neither muted nor mentions-only. It never reads or returns
// encrypted message content.
func WakeSummary(ctx context.Context, database *db.DatabaseSqlc, wakeToken string) (WakeSummaryResult, error) {
	if database == nil {
		return WakeSummaryResult{}, accessutil.ErrNoDatabase
	}
	trimmed := strings.TrimSpace(wakeToken)
	if trimmed == "" {
		return WakeSummaryResult{}, ErrInvalidWakeToken
	}

	row, err := database.Queries.GetPushTokenByWakeHash(ctx, hashWakeToken(trimmed))
	if errors.Is(err, sql.ErrNoRows) {
		return WakeSummaryResult{}, ErrInvalidWakeToken
	}
	if err != nil {
		return WakeSummaryResult{}, err
	}

	user, err := database.Queries.GetUserByID(ctx, row.UserID)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && user.Status != "active") {
		return WakeSummaryResult{}, ErrInvalidWakeToken
	}
	if err != nil {
		return WakeSummaryResult{}, err
	}

	apps, err := authutil.ListUserApps(ctx, database.Queries, user.ID)
	if err != nil {
		return WakeSummaryResult{}, err
	}
	if !slices.Contains(apps, authutil.AppChat) {
		return WakeSummaryResult{Title: "Quark", Body: "New activity", Suppress: true}, nil
	}

	settings, err := usersettingsutil.Load(ctx, usersettingsutil.LoadParams{
		Queries: database.Queries,
		UserID:  user.ID,
	})
	if err != nil {
		return WakeSummaryResult{}, err
	}
	if settings.Settings.ChatDoNotDisturb {
		return WakeSummaryResult{Title: "Quark", Body: "New activity", Suppress: true}, nil
	}

	channelsRes, err := chat.ListChannels(chat.ListChannelsParams{
		Ctx:      ctx,
		Database: database,
		Principal: accessutil.Principal{
			UserID:  user.ID,
			IsAdmin: user.IsAdmin != 0,
		},
	})
	if err != nil {
		return WakeSummaryResult{}, err
	}

	var (
		totalUnread int64
		best        *chat.Channel
	)
	for i := range channelsRes.Channels {
		ch := &channelsRes.Channels[i]
		if !ch.Permissions.Has(chat.PermReadMessages) {
			continue
		}
		if !settings.Settings.PushesChatChannel(ch.ID) {
			continue
		}
		unread := ch.UnreadCount + ch.BranchUnreadCount
		if unread <= 0 {
			continue
		}
		totalUnread += unread
		if best == nil || isMoreRecent(ch, best) {
			best = ch
		}
	}

	if best == nil {
		return WakeSummaryResult{Title: "Quark", Body: "New activity", UnreadCount: 0, Suppress: true}, nil
	}

	if settings.Settings.ChatAlertsHideNames {
		return WakeSummaryResult{
			Title:       "Quark",
			Body:        "You have chat updates",
			Link:        fmt.Sprintf("quark://app/chat/%d", best.ID),
			UnreadCount: totalUnread,
		}, nil
	}

	nicknames := map[int64]string{}
	if best.Kind == chat.KindDirect {
		if list, err := chat.ListNicknames(ctx, database); err == nil {
			for _, n := range list.Nicknames {
				if n.Nickname != "" {
					nicknames[n.UserID] = n.Nickname
				}
			}
		}
	}

	return WakeSummaryResult{
		Title:       "Quark",
		Body:        wakeLabel(best, user.ID, best.UnreadCount+best.BranchUnreadCount, nicknames),
		Link:        fmt.Sprintf("quark://app/chat/%d", best.ID),
		UnreadCount: totalUnread,
	}, nil
}

func isMoreRecent(candidate, current *chat.Channel) bool {
	if candidate.LastMessageAt != nil && current.LastMessageAt != nil {
		if !candidate.LastMessageAt.Equal(*current.LastMessageAt) {
			return candidate.LastMessageAt.After(*current.LastMessageAt)
		}
	} else if candidate.LastMessageAt != nil {
		return true
	} else if current.LastMessageAt != nil {
		return false
	}
	if candidate.LastMessageID != current.LastMessageID {
		return candidate.LastMessageID > current.LastMessageID
	}
	return candidate.ID > current.ID
}

// wakeLabel says where the unread messages are, such as "New messages in
// #family" or "New message from Ada". A chat with several people names them all
// rather than the sender. ChatAlertsController.alertFor words the app's own
// alerts the same way.
func wakeLabel(ch *chat.Channel, me, unread int64, nicknames map[int64]string) string {
	noun := "message"
	if unread > 1 {
		noun = "messages"
	}
	if ch.Kind != chat.KindDirect {
		return "New " + noun + " in #" + ch.Name
	}
	others := make([]string, 0, len(ch.Members))
	for _, m := range ch.Members {
		if m.ID == me {
			continue
		}
		if nick := nicknames[m.ID]; nick != "" {
			others = append(others, nick)
		} else if m.Username != "" {
			others = append(others, m.Username)
		}
	}
	slices.Sort(others)
	switch len(others) {
	case 0:
		return "New direct " + noun
	case 1:
		return "New " + noun + " from " + others[0]
	case 2:
		return "New " + noun + " in your chat with " + others[0] + " and " + others[1]
	default:
		last := len(others) - 1
		return "New " + noun + " in your chat with " + strings.Join(others[:last], ", ") + ", and " + others[last]
	}
}

func validateDeviceID(raw string) (string, error) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" || len(trimmed) > maxDeviceIDLen {
		return "", ErrInvalidDeviceID
	}
	for _, r := range trimmed {
		if unicode.IsSpace(r) || !unicode.IsPrint(r) {
			return "", ErrInvalidDeviceID
		}
	}
	return trimmed, nil
}

func normalizeHexToken(raw string) (string, error) {
	trimmed := strings.TrimSpace(raw)
	if len(trimmed) < minTokenHexLen || len(trimmed) > maxTokenHexLen || len(trimmed)%2 != 0 {
		return "", ErrInvalidToken
	}
	if _, err := hex.DecodeString(trimmed); err != nil {
		return "", ErrInvalidToken
	}
	return strings.ToLower(trimmed), nil
}

func generateWakeToken() (plain, hash string, err error) {
	buf := make([]byte, wakeTokenBytes)
	if _, err := rand.Read(buf); err != nil {
		return "", "", err
	}
	plain = base64.RawURLEncoding.EncodeToString(buf)
	return plain, hashWakeToken(plain), nil
}

func hashWakeToken(plain string) string {
	sum := sha256.Sum256([]byte(plain))
	return hex.EncodeToString(sum[:])
}
