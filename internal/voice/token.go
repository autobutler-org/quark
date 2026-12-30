package voice

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"strconv"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/chat"
)

// apiKey names the one secret a LiveKit process knows.
const apiKey = "quark"

var errToken = errors.New("invalid LiveKit token")

// claims is a LiveKit access token's payload, as far as Quark uses it.
type claims struct {
	Issuer    string `json:"iss"`
	Subject   string `json:"sub,omitempty"`
	NotBefore int64  `json:"nbf"`
	Expires   int64  `json:"exp"`
	Video     grant  `json:"video,omitzero"`
	// Sha256 is the hash of a webhook's body.
	Sha256 string `json:"sha256,omitempty"`
}

// grant is what a token's holder may do. LiveKit reads a missing canPublish,
// canSubscribe or canPublishData as allowed, so those are always written.
type grant struct {
	RoomCreate        bool     `json:"roomCreate,omitempty"`
	RoomAdmin         bool     `json:"roomAdmin,omitempty"`
	RoomJoin          bool     `json:"roomJoin,omitempty"`
	Room              string   `json:"room,omitempty"`
	CanSubscribe      bool     `json:"canSubscribe"`
	CanPublish        bool     `json:"canPublish"`
	CanPublishData    bool     `json:"canPublishData"`
	CanPublishSources []string `json:"canPublishSources,omitempty"`
}

var jwtHeader = base64.RawURLEncoding.EncodeToString([]byte(`{"alg":"HS256","typ":"JWT"}`))

// sign makes a token good for tokenLife.
func sign(secret, subject string, video grant, now time.Time) string {
	// Marshaling strings, numbers and booleans can't fail.
	payload, _ := json.Marshal(claims{
		Issuer: apiKey, Subject: subject, NotBefore: now.Unix(), Expires: now.Add(tokenLife).Unix(), Video: video,
	})
	signed := jwtHeader + "." + base64.RawURLEncoding.EncodeToString(payload)
	return signed + "." + base64.RawURLEncoding.EncodeToString(mac(secret, signed))
}

// verify checks a token Quark or LiveKit signed with secret. It allows no
// leeway on the expiry; LiveKit itself allows a minute.
func verify(secret, token string, now time.Time) (claims, error) {
	var c claims
	dot := strings.LastIndexByte(token, '.')
	if dot < 0 {
		return c, errToken
	}
	signature, err := base64.RawURLEncoding.DecodeString(token[dot+1:])
	if err != nil || !hmac.Equal(signature, mac(secret, token[:dot])) {
		return c, errToken
	}
	_, payload, _ := strings.Cut(token[:dot], ".")
	raw, err := base64.RawURLEncoding.DecodeString(payload)
	if err != nil || json.Unmarshal(raw, &c) != nil || c.Issuer != apiKey || now.Unix() >= c.Expires {
		return claims{}, errToken
	}
	return c, nil
}

func mac(secret, signed string) []byte {
	h := hmac.New(sha256.New, []byte(secret))
	h.Write([]byte(signed))
	return h.Sum(nil)
}

// roomName is what LiveKit calls a channel's room.
func roomName(channelID int64) string { return strconv.FormatInt(channelID, 10) }

// identity is what LiveKit calls a join: <account id>:<joinId in hex>.
func identity(join chat.RoomJoin) string {
	raw, _ := base64.StdEncoding.DecodeString(join.JoinID)
	return strconv.FormatInt(join.UserID, 10) + ":" + hex.EncodeToString(raw)
}

// parseJoin reads back roomName and identity.
func parseJoin(room, who string) (chat.RoomJoin, bool) {
	user, joinID, _ := strings.Cut(who, ":")
	channel, err1 := strconv.ParseInt(room, 10, 64)
	userID, err2 := strconv.ParseInt(user, 10, 64)
	raw, err3 := hex.DecodeString(joinID)
	return chat.RoomJoin{ChannelID: channel, UserID: userID, JoinID: base64.StdEncoding.EncodeToString(raw)},
		errors.Join(err1, err2, err3) == nil && len(raw) == chat.JoinIDBytes
}
