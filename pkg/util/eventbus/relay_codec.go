package eventbus

import (
	"encoding/json"
	"fmt"
	"time"
)

const (
	// DefaultRelayChannel is the PostgreSQL LISTEN/NOTIFY channel name used to
	// relay events across Quark instances (#2965).
	DefaultRelayChannel = "quark_events"

	// MaxRelayPayloadBytes caps each PostgreSQL NOTIFY payload safely below
	// PostgreSQL's 8,000-byte limit. Larger events downgrade to a compact
	// resync envelope so no payload is truncated or rejected.
	MaxRelayPayloadBytes = 7500
)

// RelayEnvelope is the explicit wire representation sent over PostgreSQL
// NOTIFY (#2965). Fields marked json:"-" on Event payloads (Audience, Direct,
// UserID, and per-feed FeedSyncResult.UserID) are hoisted here so peer
// instances reconstruct exact concrete types for FilterEvent (audit E3).
type RelayEnvelope struct {
	OriginID     string          `json:"originId"`
	Schema       string          `json:"schema,omitempty"`
	Kind         EventKind       `json:"kind"`
	Path         string          `json:"path,omitempty"`
	NewPath      string          `json:"newPath,omitempty"`
	DeviceSerial string          `json:"deviceSerial,omitempty"`
	Data         json.RawMessage `json:"data,omitempty"`
	Audience     []int64         `json:"audience,omitempty"`
	Direct       bool            `json:"direct,omitempty"`
	UserID       int64           `json:"userId,omitempty"`
	FeedUserIDs  []int64         `json:"feedUserIds,omitempty"`
}

// EncodeRelayPayload serializes e into a PostgreSQL NOTIFY payload tagged with
// originID and schema. If the encoded payload would exceed
// MaxRelayPayloadBytes, it downgrades to a compact resync envelope.
func EncodeRelayPayload(originID, schema string, e Event) ([]byte, error) {
	env := RelayEnvelope{
		OriginID:     originID,
		Schema:       schema,
		Kind:         e.Kind,
		Path:         e.Path,
		NewPath:      e.NewPath,
		DeviceSerial: e.DeviceSerial,
	}
	attachPrivateFields(&env, e.Data)
	if e.Data != nil {
		raw, err := json.Marshal(e.Data)
		if err != nil {
			return nil, fmt.Errorf("marshal event %q data: %w", e.Kind, err)
		}
		env.Data = raw
	}
	encoded, err := json.Marshal(env)
	if err != nil {
		return nil, fmt.Errorf("marshal relay envelope %q: %w", e.Kind, err)
	}
	if len(encoded) > MaxRelayPayloadBytes {
		dropped := 1
		if e.Kind == EventResync {
			if r, ok := e.Data.(Resync); ok && r.Dropped > 1 {
				dropped = r.Dropped
			}
		}
		return EncodeResyncPayload(originID, schema, dropped)
	}
	return encoded, nil
}

// EncodeResyncPayload builds a compact resync notification payload.
func EncodeResyncPayload(originID, schema string, dropped int) ([]byte, error) {
	if dropped <= 0 {
		dropped = 1
	}
	data, err := json.Marshal(Resync{Dropped: dropped})
	if err != nil {
		return nil, fmt.Errorf("marshal resync data: %w", err)
	}
	env := RelayEnvelope{
		OriginID: originID,
		Schema:   schema,
		Kind:     EventResync,
		Data:     data,
	}
	return json.Marshal(env)
}

// DecodeRelayPayload decodes a PostgreSQL NOTIFY payload and reconstructs
// the Event with its concrete Go Data type and private scoping fields.
func DecodeRelayPayload(raw []byte) (RelayEnvelope, Event, error) {
	var env RelayEnvelope
	if err := json.Unmarshal(raw, &env); err != nil {
		return RelayEnvelope{}, Event{}, fmt.Errorf("unmarshal relay envelope: %w", err)
	}
	evt := Event{
		Kind:         env.Kind,
		Path:         env.Path,
		NewPath:      env.NewPath,
		DeviceSerial: env.DeviceSerial,
	}
	if len(env.Data) > 0 && string(env.Data) != "null" {
		data, err := decodeEventData(env)
		if err != nil {
			return RelayEnvelope{}, Event{}, fmt.Errorf("decode event %q data: %w", env.Kind, err)
		}
		evt.Data = data
	}
	return env, evt, nil
}

// attachPrivateFields copies json:"-" scoping fields from concrete Event.Data
// payloads onto env so they survive JSON transport across instances.
func attachPrivateFields(env *RelayEnvelope, data any) {
	switch d := data.(type) {
	case ChatChannelChanged:
		env.Audience = d.Audience
		env.Direct = d.Direct
	case ChatMessageChanged:
		env.Audience = d.Audience
	case ChatReactionChanged:
		env.Audience = d.Audience
	case ChatBranchChanged:
		env.Audience = d.Audience
	case ChatPinsChanged:
		env.Audience = d.Audience
	case ChatResourcesChanged:
		env.Audience = d.Audience
	case ChatSystemNoticeChanged:
		env.Audience = d.Audience
	case ChatPollAnswerChanged:
		env.Audience = d.Audience
	case ChatPollAnswersChanged:
		env.Audience = d.Audience
	case ChatTyping:
		env.Audience = d.Audience
	case ChatPresenceChanged:
		env.Audience = d.Audience
	case ChatRoomChanged:
		env.Audience = d.Audience
	case ChatReadMarkerChanged:
		env.UserID = d.UserID
	case ChatSavedChanged:
		env.UserID = d.UserID
	case VaultChanged:
		env.UserID = d.UserID
	case FeedChanged:
		env.UserID = d.UserID
	case FeedStateChanged:
		env.UserID = d.UserID
	case FeedSynced:
		if len(d.Feeds) > 0 {
			env.FeedUserIDs = make([]int64, len(d.Feeds))
			for i, f := range d.Feeds {
				env.FeedUserIDs[i] = f.UserID
			}
		}
	case PhotoTagsChanged:
		env.UserID = d.UserID
	case MusicCommand:
		env.UserID = d.UserID
	case UploadSessionChanged:
		env.UserID = d.UserID
	case ShareLinksChanged:
		env.UserID = d.UserID
	case AlbumsChanged:
		env.Audience = d.Audience
	case PhotoCommentsChanged:
		env.Audience = d.Audience
	case Job:
		env.UserID = d.UserID
	}
}

type wireChatMessageChanged struct {
	ChannelID int64           `json:"channelId"`
	MessageID int64           `json:"messageId"`
	RootID    int64           `json:"rootId,omitempty"`
	Message   json.RawMessage `json:"message,omitempty"`
}

type wireChatReactionChanged struct {
	ChannelID  int64           `json:"channelId"`
	MessageID  int64           `json:"messageId"`
	ReactionID int64           `json:"reactionId"`
	Reaction   json.RawMessage `json:"reaction,omitempty"`
}

type wireChatPollAnswerChanged struct {
	ChannelID int64           `json:"channelId"`
	MessageID int64           `json:"messageId"`
	Answer    json.RawMessage `json:"answer,omitempty"`
}

type wireChatBranchChanged struct {
	ChannelID   int64      `json:"channelId"`
	MessageID   int64      `json:"messageId"`
	ReplyCount  int64      `json:"replyCount"`
	LastReplyAt *time.Time `json:"lastReplyAt,omitempty"`
}

type wireChatSystemNoticeChanged struct {
	ChannelID int64           `json:"channelId"`
	NoticeID  int64           `json:"noticeId"`
	Notice    json.RawMessage `json:"notice,omitempty"`
}

func decodeEventData(env RelayEnvelope) (any, error) {
	switch env.Kind {
	case EventBackupStarted, EventBackupProgress, EventBackupCompleted, EventBackupFailed:
		var d BackupProgressData
		return d, json.Unmarshal(env.Data, &d)
	case EventBackupDeleted:
		var d BackupDeleted
		return d, json.Unmarshal(env.Data, &d)
	case EventBackupScheduleChanged:
		var d BackupScheduleChanged
		return d, json.Unmarshal(env.Data, &d)
	case EventBackupChecked:
		var d BackupChecked
		return d, json.Unmarshal(env.Data, &d)
	case EventJobQueued, EventJobStarted, EventJobProgress, EventJobCompleted, EventJobFailed, EventJobCanceled:
		var d Job
		if err := json.Unmarshal(env.Data, &d); err != nil {
			return nil, err
		}
		if string(d.Params) == "null" {
			d.Params = nil
		}
		if string(d.Detail) == "null" {
			d.Detail = nil
		}
		d.UserID = env.UserID
		return d, nil
	case EventVaultChanged:
		var d VaultChanged
		if err := json.Unmarshal(env.Data, &d); err != nil {
			return nil, err
		}
		d.UserID = env.UserID
		return d, nil
	case EventFeedChanged:
		var d FeedChanged
		if err := json.Unmarshal(env.Data, &d); err != nil {
			return nil, err
		}
		d.UserID = env.UserID
		return d, nil
	case EventFeedSynced:
		var d FeedSynced
		if err := json.Unmarshal(env.Data, &d); err != nil {
			return nil, err
		}
		for i := range d.Feeds {
			if i < len(env.FeedUserIDs) {
				d.Feeds[i].UserID = env.FeedUserIDs[i]
			}
		}
		return d, nil
	case EventFeedStateChanged:
		var d FeedStateChanged
		if err := json.Unmarshal(env.Data, &d); err != nil {
			return nil, err
		}
		d.UserID = env.UserID
		return d, nil
	case EventUploadSessionChanged:
		var d UploadSessionChanged
		if err := json.Unmarshal(env.Data, &d); err != nil {
			return nil, err
		}
		d.UserID = env.UserID
		return d, nil
	case EventHostnameChanged:
		var d HostnameChanged
		return d, json.Unmarshal(env.Data, &d)
	case EventChatChannelChanged, EventChatKeyNeeded, EventChatKeyGranted:
		var d ChatChannelChanged
		if err := json.Unmarshal(env.Data, &d); err != nil {
			return nil, err
		}
		d.Audience = env.Audience
		d.Direct = env.Direct
		return d, nil
	case EventChatMessageCreated, EventChatMessageDeleted, EventChatMessageEdited, EventChatPollClosed:
		var raw wireChatMessageChanged
		if err := json.Unmarshal(env.Data, &raw); err != nil {
			return nil, err
		}
		d := ChatMessageChanged{
			ChannelID: raw.ChannelID,
			MessageID: raw.MessageID,
			RootID:    raw.RootID,
			Audience:  env.Audience,
		}
		if len(raw.Message) > 0 && string(raw.Message) != "null" {
			d.Message = raw.Message
		}
		return d, nil
	case EventChatReactionChanged:
		var raw wireChatReactionChanged
		if err := json.Unmarshal(env.Data, &raw); err != nil {
			return nil, err
		}
		d := ChatReactionChanged{
			ChannelID:  raw.ChannelID,
			MessageID:  raw.MessageID,
			ReactionID: raw.ReactionID,
			Audience:   env.Audience,
		}
		if len(raw.Reaction) > 0 && string(raw.Reaction) != "null" {
			d.Reaction = raw.Reaction
		}
		return d, nil
	case EventChatBranchChanged:
		var raw wireChatBranchChanged
		if err := json.Unmarshal(env.Data, &raw); err != nil {
			return nil, err
		}
		return ChatBranchChanged{
			ChannelID:   raw.ChannelID,
			MessageID:   raw.MessageID,
			ReplyCount:  raw.ReplyCount,
			LastReplyAt: raw.LastReplyAt,
			Audience:    env.Audience,
		}, nil
	case EventChatPollAnswerChanged:
		var raw wireChatPollAnswerChanged
		if err := json.Unmarshal(env.Data, &raw); err != nil {
			return nil, err
		}
		d := ChatPollAnswerChanged{
			ChannelID: raw.ChannelID,
			MessageID: raw.MessageID,
			Audience:  env.Audience,
		}
		if len(raw.Answer) > 0 && string(raw.Answer) != "null" {
			d.Answer = raw.Answer
		}
		return d, nil
	case EventChatPollAnswersChanged:
		var d ChatPollAnswersChanged
		if err := json.Unmarshal(env.Data, &d); err != nil {
			return nil, err
		}
		d.Audience = env.Audience
		return d, nil
	case EventChatReadMarkerChanged:
		var d ChatReadMarkerChanged
		if err := json.Unmarshal(env.Data, &d); err != nil {
			return nil, err
		}
		d.UserID = env.UserID
		return d, nil
	case EventChatSavedChanged:
		var d ChatSavedChanged
		if err := json.Unmarshal(env.Data, &d); err != nil {
			return nil, err
		}
		d.UserID = env.UserID
		return d, nil
	case EventChatPinsChanged:
		var d ChatPinsChanged
		if err := json.Unmarshal(env.Data, &d); err != nil {
			return nil, err
		}
		d.Audience = env.Audience
		return d, nil
	case EventChatResourcesChanged:
		var d ChatResourcesChanged
		if err := json.Unmarshal(env.Data, &d); err != nil {
			return nil, err
		}
		d.Audience = env.Audience
		return d, nil
	case EventChatSystemNotice:
		var raw wireChatSystemNoticeChanged
		if err := json.Unmarshal(env.Data, &raw); err != nil {
			return nil, err
		}
		d := ChatSystemNoticeChanged{
			ChannelID: raw.ChannelID,
			NoticeID:  raw.NoticeID,
			Audience:  env.Audience,
		}
		if len(raw.Notice) > 0 && string(raw.Notice) != "null" {
			d.Notice = raw.Notice
		}
		return d, nil
	case EventChatEmojiChanged, EventChatNicknamesChanged, EventChatAreasChanged:
		return nil, nil
	case EventChatTyping:
		var d ChatTyping
		if err := json.Unmarshal(env.Data, &d); err != nil {
			return nil, err
		}
		d.Audience = env.Audience
		return d, nil
	case EventChatRoomChanged:
		var d ChatRoomChanged
		if err := json.Unmarshal(env.Data, &d); err != nil {
			return nil, err
		}
		d.Audience = env.Audience
		return d, nil
	case EventChatPresenceChanged:
		var d ChatPresenceChanged
		if err := json.Unmarshal(env.Data, &d); err != nil {
			return nil, err
		}
		d.Audience = env.Audience
		return d, nil
	case EventResync:
		var d Resync
		return d, json.Unmarshal(env.Data, &d)
	case EventCalendarChanged:
		var id int64
		return id, json.Unmarshal(env.Data, &id)
	case EventMusicCommand:
		var d MusicCommand
		if err := json.Unmarshal(env.Data, &d); err != nil {
			return nil, err
		}
		d.UserID = env.UserID
		return d, nil
	case EventPhotoTagsChanged:
		var d PhotoTagsChanged
		if err := json.Unmarshal(env.Data, &d); err != nil {
			return nil, err
		}
		d.UserID = env.UserID
		return d, nil
	case EventPhotosChanged:
		var d PhotosChanged
		return d, json.Unmarshal(env.Data, &d)
	case EventShareLinksChanged:
		var d ShareLinksChanged
		if err := json.Unmarshal(env.Data, &d); err != nil {
			return nil, err
		}
		d.UserID = env.UserID
		return d, nil
	case EventAlbumsChanged:
		var d AlbumsChanged
		if err := json.Unmarshal(env.Data, &d); err != nil {
			return nil, err
		}
		d.Audience = env.Audience
		return d, nil
	case EventPhotoCommentsChanged:
		var d PhotoCommentsChanged
		if err := json.Unmarshal(env.Data, &d); err != nil {
			return nil, err
		}
		d.Audience = env.Audience
		return d, nil
	default:
		return env.Data, nil
	}
}
