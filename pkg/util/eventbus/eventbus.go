// Package eventbus is the in-process publish/subscribe bus behind /api/v1/events. Anything that changes the file
// tree publishes an Event, and each connected client holds a subscription.
package eventbus

import (
	"encoding/json"
	"sync"
	"sync/atomic"
	"time"
)

type EventKind string

const (
	EventUpload    EventKind = "upload"
	EventDelete    EventKind = "delete"
	EventMove      EventKind = "move"
	EventNewFolder EventKind = "new_folder"
	// EventTrashChanged fires whenever a device's trash gains or loses items:
	// a delete, a restore, a permanent delete, emptying it, or the hourly
	// purge. DeviceSerial names the device; Path is empty.
	EventTrashChanged EventKind = "trash_changed"

	// Snapshot backups. SnapshotBackup publishes backup_completed and
	// backup_failed when a run finishes, which is the cue to refetch
	// GET /storage/protection.
	EventBackupStarted   EventKind = "backup_started"
	EventBackupProgress  EventKind = "backup_progress"
	EventBackupCompleted EventKind = "backup_completed"
	EventBackupFailed    EventKind = "backup_failed"
	// EventBackupDeleted fires when a run is deleted from a backup drive, by
	// hand or pruned to make room for a new one (#4044). Data is a
	// BackupDeleted; Path is empty. Like the other backup events it reaches
	// admins only.
	EventBackupDeleted EventKind = "backup_deleted"
	// EventBackupScheduleChanged fires when an admin sets a backup drive's
	// schedule (#3984). Data is a BackupScheduleChanged; Path is empty. Like
	// the other backup events it reaches admins only.
	EventBackupScheduleChanged EventKind = "backup_schedule_changed"
	// EventBackupChecked fires when the Quark finishes its own check of a
	// backup drive's newest run (#4447). Data is a BackupChecked; Path is
	// empty. Unlike the other backup events it reaches every account, since
	// everyone sees the protection line it changes.
	EventBackupChecked EventKind = "backup_checked"
	// EventBackupKeyConfirmed fires when an admin confirms they wrote down
	// this Quark's Backup Key (#6086), so every admin session clears its
	// reminder and Storage protection card prompt. Path and Data are empty.
	// Like the other backup events it reaches admins only.
	EventBackupKeyConfirmed EventKind = "backup_key_confirmed"
	// EventDevicesChanged fires when a drive is plugged in, mounted, ejected
	// or removed, so an admin's app can offer a camera card's photos at once
	// (#4186). Path and Data are empty. Like the backup events it reaches
	// admins only.
	EventDevicesChanged EventKind = "devices_changed"

	// EventAutoUpdateSettingsChanged fires when an admin changes automatic
	// update settings (enabled or quiet hour) (#3113). Data is an
	// AutoUpdateSettingsChanged; Path is empty. Reaches admins only.
	EventAutoUpdateSettingsChanged EventKind = "auto_update_settings_changed"

	// EventAutoUpdateStatusChanged fires when an automatic update run starts,
	// defers, stages an update, finishes, or fails (#3113). Data is an
	// AutoUpdateStatusChanged; Path is empty. Reaches admins only.
	EventAutoUpdateStatusChanged EventKind = "auto_update_status_changed"

	// EventBluetoothChanged fires when the Bluetooth speaker state changes: a
	// scan starts or stops, a pairing window opens or closes, or a speaker is
	// connected, disconnected or forgotten (#5465). Path and Data are empty;
	// refetch GET /system/bluetooth. Reaches admins only.
	EventBluetoothChanged EventKind = "bluetooth_changed"

	// EventBluetoothChime asks the display kiosk to play its 1-second test
	// chime on the connected Bluetooth speaker, so the person can confirm it
	// is the speaker in the room (#5465). Path and Data are empty. It reaches
	// every signed-in app, because the kiosk may be signed in as any account;
	// an app with no speaker of its own ignores it.
	EventBluetoothChime EventKind = "bluetooth_chime"

	// Background job lifecycle (jobutil). Data is the jobutil.Job as it stands
	// after the change; Path is empty. A job that changes the file tree also
	// publishes the file event for what it changed.
	EventJobQueued    EventKind = "job_queued"
	EventJobStarted   EventKind = "job_started"
	EventJobProgress  EventKind = "job_progress"
	EventJobCompleted EventKind = "job_completed"
	EventJobFailed    EventKind = "job_failed"
	EventJobCanceled  EventKind = "job_canceled"

	// EventVaultChanged fires when an account's vault key is created or
	// re-wrapped, an item is created, updated or deleted, or the whole vault
	// is deleted (#3459), so that account's other sessions refetch. Data is a
	// VaultChanged; Path is empty.
	EventVaultChanged EventKind = "vault_changed"

	// EventFeedChanged fires when an account subscribes to a feed, renames it,
	// files it in a folder, hides or shows a published feed, or unsubscribes
	// (#3714). Data is a FeedChanged; Path is empty. It reaches only that
	// account's sessions, or, for a feed published to groups, its Audience:
	// the publisher, admins and the members of its groups (#5175). A feed URL
	// can carry a private token, and the event never carries the URL.
	EventFeedChanged EventKind = "feed_changed"
	// EventFeedSynced fires when a feed sync run finishes (#3715). Data is a
	// FeedSynced carrying only IDs, booleans, and counts — never feed URLs,
	// tokens, or article titles. Access filtering slices it to each
	// account's own feeds and the published feeds whose Audience it is in.
	EventFeedSynced EventKind = "feed_synced"
	// EventFeedStateChanged fires when an account marks feed entries read/unread,
	// toggles entry stars, reconciles offline state, or marks entries read in
	// bulk (#3719). Data is a FeedStateChanged carrying only IDs, booleans,
	// optional folder/before scope, and counts — never feed URLs or article
	// titles. It reaches only that account's sessions.
	EventFeedStateChanged EventKind = "feed_state_changed"
	// EventUploadSessionChanged fires when a resumable upload session opens,
	// commits a chunk at most once per uploadutil.ProgressInterval, finishes,
	// fails or is canceled (#3971). Data is an UploadSessionChanged; Path is
	// empty. It reaches only the session's owner, and it is a hint:
	// GET /files/upload-sessions is the source of truth.
	EventUploadSessionChanged EventKind = "upload_session_changed"

	// EventAccountChanged fires when an account's role changes (promoted or
	// demoted), so signed-in apps refetch what they are allowed to show.
	EventAccountChanged EventKind = "account_changed"

	// EventFeatureFlagChanged fires when an admin turns a beta feature flag on
	// or off (#2542), so every signed-in app reloads /settings/features and
	// hides or shows the feature. Path is empty.
	EventFeatureFlagChanged EventKind = "feature_flag_changed"

	// EventPublicSettingsChanged fires when an admin changes something
	// GET /settings/public reports, such as the Quark's theme color (#2740), so
	// every signed-in app fetches it again. Path and Data are empty.
	EventPublicSettingsChanged EventKind = "public_settings_changed"

	// EventHostnameChanged fires when an admin renames the device (#2344), so
	// an app that saved the old <name>.local address can move to the new one.
	// Data is a HostnameChanged; Path is empty.
	EventHostnameChanged EventKind = "hostname_changed"

	// EventAccessChanged fires when access rows moved with a path or were
	// deleted with it (#1905). Path and DeviceSerial name where the rows are
	// now, or where they were deleted from.
	EventAccessChanged EventKind = "access_changed"

	// EventChatChannelChanged fires when a chat channel is created, renamed,
	// deleted, or its members change (#2415). Data is a ChatChannelChanged;
	// Path is empty.
	EventChatChannelChanged EventKind = "chat_channel_changed"

	// EventChatKeyNeeded fires when a channel has members waiting for a key
	// grant, or its key needs rotating (#2417). Data is a ChatChannelChanged
	// whose Audience is the members who hold a version and can fill it.
	EventChatKeyNeeded EventKind = "chat_key_needed"

	// EventChatKeyGranted fires when grants were stored for members (#2417).
	// Data is a ChatChannelChanged whose Audience is the recipients.
	EventChatKeyGranted EventKind = "chat_key_granted"

	// EventChatMessageCreated fires when a chat message is posted (#2418).
	// Data is a ChatMessageChanged carrying the stored ciphertext row.
	EventChatMessageCreated EventKind = "chat_message_created"
	// EventChatMessageDeleted fires when a chat message is deleted (#2418).
	// Data is a ChatMessageChanged with no Message.
	EventChatMessageDeleted EventKind = "chat_message_deleted"
	// EventChatMessageEdited fires when a chat message's author replaces its
	// ciphertext (#2426). Data is a ChatMessageChanged carrying the edited
	// row, without its reactions.
	EventChatMessageEdited EventKind = "chat_message_edited"
	// EventChatReactionChanged fires when a reaction is added to or removed
	// from a chat message (#2426). Data is a ChatReactionChanged.
	EventChatReactionChanged EventKind = "chat_reaction_changed"
	// EventChatBranchChanged fires when a reply in a message's side
	// conversation is posted or deleted (#4346). Data is a ChatBranchChanged.
	EventChatBranchChanged EventKind = "chat_branch_changed"
	// EventChatPollAnswerChanged fires when an account answers a chat poll that
	// names who answered, or changes its answer (#3893). Data is a
	// ChatPollAnswerChanged. An anonymous poll fires EventChatPollAnswersChanged
	// instead (#3943).
	EventChatPollAnswerChanged EventKind = "chat_poll_answer_changed"
	// EventChatPollAnswersChanged fires when an anonymous poll's answers change
	// (#3943). Data is a ChatPollAnswersChanged with no answer: clients refetch.
	EventChatPollAnswersChanged EventKind = "chat_poll_answers_changed"
	// EventChatPollClosed fires when a poll's author closes it (#3893). Data
	// is a ChatMessageChanged with no Message. A poll that closes by time
	// fires nothing.
	EventChatPollClosed EventKind = "chat_poll_closed"
	// EventChatReadMarkerChanged fires when an account's read marker in a
	// channel, or in a side conversation (#4349), moves forward (#2424), so
	// its other sessions clear their unread count. Data is a ChatReadMarkerChanged.
	EventChatReadMarkerChanged EventKind = "chat_read_marker_changed"
	// EventChatSavedChanged fires when an account saves a chat message or
	// takes one off its saved list (#3562), so its other sessions follow.
	// Data is a ChatSavedChanged.
	EventChatSavedChanged EventKind = "chat_saved_changed"
	// EventChatPinsChanged fires when a message is pinned or unpinned in a
	// channel (#5497), or when a pinned message is deleted for everyone.
	// Data is a ChatPinsChanged.
	EventChatPinsChanged EventKind = "chat_pins_changed"
	// EventChatResourcesChanged fires when a standing resource is attached to
	// or removed from a channel (#5537). Data is a ChatResourcesChanged.
	EventChatResourcesChanged EventKind = "chat_resources_changed"
	// EventChatSystemNotice fires when the Quark posts a local system notice to
	// a channel (#3566, #5550). Data is a ChatSystemNoticeChanged. Like a
	// message or resource event it reaches only the channel's readers, admins
	// included.
	EventChatSystemNotice EventKind = "chat_system_notice"
	// EventChatEmojiChanged fires when a household emoji is added or removed
	// (#5366). Path and Data are empty: it never says which, only "fetch GET
	// /chat/emoji again".
	EventChatEmojiChanged EventKind = "chat_emoji_changed"
	// EventChatNicknamesChanged fires when an account's chat nickname is set or
	// cleared (#5386). Path and Data are empty: it goes to everyone and never
	// says whose, only "fetch GET /chat/nicknames again".
	EventChatNicknamesChanged EventKind = "chat_nicknames_changed"
	// EventChatAreasChanged fires when household chat channel areas are
	// created, renamed, reordered or deleted, or when a channel moves between
	// areas (#3560, #5535). Path and Data are empty: it carries no area names
	// or ids, only "fetch GET /chat/areas again".
	EventChatAreasChanged EventKind = "chat_areas_changed"
	// EventChatTyping fires when a member says they are typing in a channel
	// (#2426). Data is a ChatTyping. Nothing about it is stored or logged.
	EventChatTyping EventKind = "chat_typing"
	// EventChatPresenceChanged fires when an account comes online, its first
	// live events socket, or goes offline, a grace period after its last
	// (#4636). Data is a ChatPresenceChanged. Nothing about it is stored or
	// logged.
	EventChatPresenceChanged EventKind = "chat_presence_changed"
	// EventChatRoomChanged fires when someone joins or leaves a channel's
	// voice room (#5934). Data is a ChatRoomChanged. Nothing about it is
	// stored or logged.
	EventChatRoomChanged EventKind = "chat_room_changed"

	// EventResync tells a subscriber it missed events and should refetch or
	// reconcile everything it holds (#2753). Data is a Resync; Path is empty.
	EventResync EventKind = "resync"

	// EventCalendarChanged fires when a calendar event is created, updated
	// or deleted. Data is the event's id (or 0 for batch/followed/private
	// changes, so no private event detail leaks, #4840); Path is empty. Every
	// client hears it and fetches again what it may see.
	EventCalendarChanged EventKind = "calendar_changed"

	// EventMusicLibraryChanged fires when the music library's rows on a device
	// changed (#2982): tracks were indexed, moved or dropped, or a scan
	// finished. DeviceSerial names the device; Path and Data are empty. It is
	// debounced to at most one per device every two seconds while changes keep
	// landing, and only says "fetch again": the fetch is access-filtered.
	EventMusicLibraryChanged EventKind = "music_library_changed"

	// EventBookLibraryChanged fires when the book library's rows on a device
	// changed (#4884): books were indexed, moved or dropped, or a scan
	// finished. DeviceSerial names the device; Path and Data are empty. Like
	// music_library_changed it is debounced per device and only says "fetch
	// again": the fetch is access-filtered.
	EventBookLibraryChanged EventKind = "book_library_changed"

	// EventMusicCommand asks the account's player to play or pause, or to
	// move on to its next track (#4730). A photo frame showing what the
	// account plays sends it. Data is a MusicCommand; Path is empty. It
	// reaches only that account's sessions, and only the player playing the
	// track it names acts on it.
	EventMusicCommand EventKind = "music_command"

	// EventPhotoIndexChanged fires when the photo library index pass starts,
	// finishes, is paused or resumed, or makes progress (#3556); progress is
	// throttled to at most one every two seconds. Path and Data are empty: it
	// only says "fetch GET /photos/index-status again", which is admin-only.
	EventPhotoIndexChanged EventKind = "photo_index_changed"

	// EventMapPackChanged fires when the offline map tile pack is installed,
	// updated or removed (#4278). Path and Data are empty: it only says "fetch
	// GET /photos/map-pack again".
	EventMapPackChanged EventKind = "map_pack_changed"

	// EventDictionaryPacksChanged fires when an offline book dictionary pack
	// is installed, updated or removed (#4879). Path and Data are empty: it
	// only says "fetch GET /books/dictionaries again".
	EventDictionaryPacksChanged EventKind = "dictionary_packs_changed"

	// EventPhotoTagsChanged fires when an account creates, renames or deletes
	// one of its photo tags, or applies or removes its tags on photos (#4550).
	// Data is a PhotoTagsChanged; Path is empty. It reaches only that
	// account's sessions, and only says "fetch GET /photos/tags again".
	EventPhotoTagsChanged EventKind = "photo_tags_changed"

	// EventPhotosChanged fires when a photo edit stored beside the photos
	// changes them, such as a location set, removed or reverted by hand
	// (#4175), once per request however many photos it changed. Data is a PhotosChanged; Path is empty. Each
	// account hears it with only the photos it can read, and not at all when
	// it can read none.
	EventPhotosChanged EventKind = "photos_changed"

	// EventShareLinksChanged fires when an expiring public share link is
	// created, extended, revoked, or cleaned up (#1338). Data is a
	// ShareLinksChanged; Path is empty. It reaches the link's creator and
	// admins, and never carries a share token or password.
	EventShareLinksChanged EventKind = "share_links_changed"

	// EventAlbumsChanged fires when a shared album's membership, name, items,
	// or existence changes (#1952). Data is an AlbumsChanged; Path is empty.
	// It reaches only the accounts in its Audience (never admins outside it).
	EventAlbumsChanged EventKind = "albums_changed"

	// EventPhotoCommentsChanged fires when a comment or a reaction on a photo
	// in a shared album is added, edited or removed, or when an account marks
	// a photo's comments seen (#4182). Data is a PhotoCommentsChanged; Path is
	// empty. It reaches only the accounts in its Audience (never admins
	// outside it) and never carries comment text.
	EventPhotoCommentsChanged EventKind = "photo_comments_changed"
)

// HostnameChanged is the data of a hostname_changed event.
type HostnameChanged struct {
	// Hostname is the device's new hostname.
	Hostname string `json:"hostname"`
	// AdvertisedHostname is the name it answers to on the network without the
	// .local suffix, when Avahi says: it differs from Hostname when another
	// device already had the name.
	AdvertisedHostname string `json:"advertisedHostname,omitempty"`
}

// ChatChannelChanged is the data of a chat_channel_changed, chat_key_needed or
// chat_key_granted event. It lives here
// rather than in chatutil so accessutil can filter on it without importing the
// package that imports accessutil.
type ChatChannelChanged struct {
	ChannelID int64 `json:"channelId"`
	// Audience is every account with a non-empty set on the channel before
	// the change or after it, the only non-admins who hear the event. It is
	// never sent.
	Audience []int64 `json:"-"`
	// Direct marks a direct message (#2423), which only its Audience hears,
	// admins included. It is never sent.
	Direct bool `json:"-"`
}

// ChatMessageChanged is the data of a chat_message_created,
// chat_message_edited or chat_message_deleted event. Unlike every other chat event it reaches only
// the channel's members, admins included: an admin who isn't a member hears
// nothing.
type ChatMessageChanged struct {
	ChannelID int64 `json:"channelId"`
	MessageID int64 `json:"messageId"`
	// RootID is the root of the side conversation the message is a reply in
	// (#4345), absent on a channel message, so a client keeps a reply out of
	// the channel's timeline even when the event carries no message.
	RootID int64 `json:"rootId,omitempty"`
	// Message is the stored row, a chatutil.Message, on chat_message_created
	// and chat_message_edited.
	// It is ciphertext and capped at 16 KiB, so it rides the event whole.
	Message any `json:"message,omitempty"`
	// Audience is the channel's readers, the accounts holding read_messages.
	// It is never sent.
	Audience []int64 `json:"-"`
}

// ChatReactionChanged is the data of a chat_reaction_changed event. Like a
// message event it reaches only the channel's readers.
type ChatReactionChanged struct {
	ChannelID  int64 `json:"channelId"`
	MessageID  int64 `json:"messageId"`
	ReactionID int64 `json:"reactionId"`
	// Reaction is the stored row, a chatutil.Reaction, when it was added, and
	// absent when it was removed.
	Reaction any `json:"reaction,omitempty"`
	// Audience is the channel's readers, the accounts holding read_messages.
	// It is never sent.
	Audience []int64 `json:"-"`
}

// ChatBranchChanged is the data of a chat_branch_changed event: a channel
// message's side conversation as the channel shows it now (#4346). Like a
// message event it reaches only the channel's readers.
type ChatBranchChanged struct {
	ChannelID int64 `json:"channelId"`
	// MessageID is the side conversation's root.
	MessageID int64 `json:"messageId"`
	// ReplyCount is how many of its replies are live; 0 when none is left.
	ReplyCount int64 `json:"replyCount"`
	// LastReplyAt is when the newest live reply was posted, absent when none
	// is left.
	LastReplyAt *time.Time `json:"lastReplyAt,omitempty"`
	// Audience is the channel's readers, the accounts holding read_messages.
	// It is never sent.
	Audience []int64 `json:"-"`
}

// ChatPollAnswerChanged is the data of a chat_poll_answer_changed event. It
// reaches only the readers allowed to see the answer: every reader, or while
// a results-after-close poll is open only its author and the one who
// answered. An anonymous poll uses ChatPollAnswersChanged instead.
type ChatPollAnswerChanged struct {
	ChannelID int64 `json:"channelId"`
	MessageID int64 `json:"messageId"`
	// Answer is the stored row, a chatutil.PollAnswer.
	Answer any `json:"answer"`
	// Audience is who may see the answer. It is never sent.
	Audience []int64 `json:"-"`
}

// ChatPollAnswersChanged is the data of a chat_poll_answers_changed event
// (#3943). It names the poll and carries no answer, so a client reads the
// answers again rather than learning which one just arrived. It reaches only
// Audience.
type ChatPollAnswersChanged struct {
	ChannelID int64 `json:"channelId"`
	MessageID int64 `json:"messageId"`
	// Audience is who may hear that the answers changed. It is never sent.
	Audience []int64 `json:"-"`
}

// ChatReadMarkerChanged is the data of a chat_read_marker_changed event. It
// reaches only the sessions of the account whose marker moved: no other
// member hears it, and neither does an admin.
type ChatReadMarkerChanged struct {
	ChannelID int64 `json:"channelId"`
	// RootID names the side conversation whose marker moved (#4349); absent
	// for a channel's marker.
	RootID int64 `json:"rootId,omitempty"`
	// LastReadMessageID is where the marker stands now.
	LastReadMessageID int64 `json:"lastReadMessageId"`
	// UnreadCount is the account's unread count in the channel, or in the
	// side conversation of RootID, after the move.
	UnreadCount int64 `json:"unreadCount"`
	// UserID is the account whose marker moved. It is never sent.
	UserID int64 `json:"-"`
}

// ChatSavedChanged is the data of a chat_saved_changed event. It reaches
// only the sessions of the account whose saved list changed: no other
// member hears it, and neither does an admin.
type ChatSavedChanged struct {
	MessageID int64 `json:"messageId"`
	// ChannelID is the message's channel; absent when the message was
	// unsaved, which needs no read of the channel.
	ChannelID int64 `json:"channelId,omitempty"`
	// Saved is whether the message is on the list now.
	Saved bool `json:"saved"`
	// UserID is the account whose list changed. It is never sent.
	UserID int64 `json:"-"`
}

// ChatPinsChanged is the data of a chat_pins_changed event (#5497). Like a
// message event it reaches only the channel's readers, admins included.
type ChatPinsChanged struct {
	ChannelID int64 `json:"channelId"`
	MessageID int64 `json:"messageId,omitempty"`
	Pinned    bool  `json:"pinned"`
	// Audience is the channel's readers, the accounts holding read_messages.
	// It is never sent.
	Audience []int64 `json:"-"`
}

// ChatResourcesChanged is the data of a chat_resources_changed event (#5537).
// Like a message or pin event it reaches only the channel's readers, admins
// included.
type ChatResourcesChanged struct {
	ChannelID  int64 `json:"channelId"`
	ResourceID int64 `json:"resourceId,omitempty"`
	Added      bool  `json:"added"`
	// Audience is the channel's readers, the accounts holding read_messages.
	// It is never sent.
	Audience []int64 `json:"-"`
}

// ChatSystemNoticeChanged is the data of a chat_system_notice event (#3566, #5550).
// Like a message or resource event it reaches only the channel's readers,
// admins included.
type ChatSystemNoticeChanged struct {
	ChannelID int64 `json:"channelId"`
	NoticeID  int64 `json:"noticeId"`
	// Notice is the stored row, a chat.SystemNotice, which carries
	// encrypted: false.
	Notice any `json:"notice,omitempty"`
	// Audience is the channel's readers, the accounts holding read_messages.
	// It is never sent.
	Audience []int64 `json:"-"`
}

// ChatTyping is the data of a chat_typing event: who is typing where, and
// nothing of what. It reaches only the channel's other readers.
type ChatTyping struct {
	ChannelID int64 `json:"channelId"`
	UserID    int64 `json:"userId"`
	// Audience is the channel's readers but the typist. It is never sent.
	Audience []int64 `json:"-"`
}

// ChatPresenceChanged is the data of a chat_presence_changed event: whether
// an account is online now. It reaches only the accounts that share a
// channel or direct message with it, outside anonymous channels.
type ChatPresenceChanged struct {
	UserID int64 `json:"userId"`
	Online bool  `json:"online"`
	// Audience is the account's presence peers. It is never sent.
	Audience []int64 `json:"-"`
}

// ChatRoomChanged is the data of a chat_room_changed event: who is in a
// channel's voice room now. It reaches only the channel's readers.
type ChatRoomChanged struct {
	ChannelID int64 `json:"channelId"`
	// UserIDs are the accounts in the room in the order they joined, empty
	// once the last one left.
	UserIDs []int64 `json:"userIds"`
	// Audience is the channel's readers. It is never sent.
	Audience []int64 `json:"-"`
}

// BackupProgressData is the data of backup_started, backup_progress,
// backup_completed and backup_failed events.
type BackupProgressData struct {
	JobID       string  `json:"jobId"`
	Progress    float64 `json:"progress"`
	FilesCopied int     `json:"filesCopied"`
	TotalFiles  int     `json:"totalFiles"`
	BytesCopied int64   `json:"bytesCopied"`
	TotalBytes  int64   `json:"totalBytes"`
	CurrentFile string  `json:"currentFile,omitempty"`
}

// JobStatus is where a background Job is in its lifecycle.
type JobStatus string

// Job is a background job as clients see it, carried as the Data of job_*
// events. It lives here (aliased by jobutil.Job) so the cross-instance event
// relay can encode and decode its concrete type, including UserID (json:"-"),
// without a circular import (#2965).
type Job struct {
	ID   int64  `json:"id"`
	Kind string `json:"kind"`
	// Lane is the concurrency lane within Kind the job runs in, such as "copy"
	// for a transcode that only copies streams. It is "" for a kind with one
	// lane.
	Lane string `json:"lane"`
	// Name is display text, such as "Convert vacation.mkv to MOV".
	Name string `json:"name"`
	// Params is the kind-specific JSON object the job was enqueued with, so a
	// client can build its own label from Kind and Params.
	Params json.RawMessage `json:"params"`
	// Detail is the kind-specific JSON object the handler last saved with
	// UpdateJobDetail, "{}" before it saves one: a backup's file counts while
	// it runs, or a trim's clip once it lands.
	Detail   json.RawMessage `json:"detail"`
	Status   JobStatus       `json:"status" enum:"pending,running,completed,failed,canceled"`
	Progress float64         `json:"progress"`
	// Attempts is how many times the job has started running: 0 before its
	// first run. A retry leaves it alone; the next run bumps it.
	Attempts int64 `json:"attempts"`
	// CreatedAt is when the job was queued.
	CreatedAt time.Time `json:"createdAt"`
	// StartedAt is null until the job starts running.
	StartedAt *time.Time `json:"startedAt"`
	// FinishedAt is null until the job completes, fails, or is canceled.
	FinishedAt *time.Time `json:"finishedAt"`
	// Error is diagnostic text for a failed job, not copy for a user.
	Error string `json:"error"`
	// UserID is the account that queued the job, whose access it runs with. It
	// is 0 for a job queued by the system or before jobs recorded who queued
	// them, which only admins see (#1979).
	UserID int64 `json:"-"`
}

// Source is the file a job works on, read from the serial and relPath its
// params carry. It is empty for a job whose params name no file.
func (j Job) Source() (serial, relPath string) {
	var source struct {
		Serial  string `json:"serial"`
		RelPath string `json:"relPath"`
	}
	// Params the job could not have been queued with decode to no source.
	_ = json.Unmarshal(j.Params, &source)
	return source.Serial, source.RelPath
}

// BackupDeleted is the data of a backup_deleted event.
type BackupDeleted struct {
	// DeviceSerial is the backup drive the run was on, "" for built-in
	// storage.
	DeviceSerial string `json:"deviceSerial"`
	// Run is the deleted run's folder under backups/.
	Run string `json:"run"`
}

// BackupScheduleChanged is the data of a backup_schedule_changed event.
type BackupScheduleChanged struct {
	// DeviceSerial is the backup drive whose schedule changed, "" for
	// built-in storage.
	DeviceSerial string `json:"deviceSerial"`
}

// AutoUpdateSettingsChanged is the data of an auto_update_settings_changed event (#3113).
type AutoUpdateSettingsChanged struct {
	Enabled   bool `json:"enabled"`
	QuietHour int  `json:"quietHour"`
}

// AutoUpdateStatusChanged is the data of an auto_update_status_changed event (#3113).
type AutoUpdateStatusChanged struct {
	State   string `json:"state"`
	Message string `json:"message"`
	Version string `json:"version,omitempty"`
	JobID   int64  `json:"jobId,omitempty"`
}

// BackupChecked is the data of a backup_checked event.
type BackupChecked struct {
	// DeviceSerial is the backup drive that was checked, "" for built-in
	// storage.
	DeviceSerial string `json:"deviceSerial"`
	// Passed is false when the check found anything wrong.
	Passed bool `json:"passed"`
}

// VaultChanged is the data of a vault_changed event. Like a read marker it
// reaches only the sessions of the account whose vault changed: nobody else
// hears it, an admin included.
type VaultChanged struct {
	// ItemID is the item created, updated or deleted, and 0 when the change was
	// to the key or the whole vault.
	ItemID int64 `json:"itemId"`
	// UserID is the account whose vault changed. It is never sent.
	UserID int64 `json:"-"`
}

// PhotoTagsChanged is the data of a photo_tags_changed event. Like a feed
// event it reaches only the sessions of the account whose tags changed.
type PhotoTagsChanged struct {
	// UserID is the account whose tags changed. It is never sent.
	UserID int64 `json:"-"`
}

// MusicCommand is the data of a music_command event. Like a feed event it
// reaches only the sessions of the account it is for.
type MusicCommand struct {
	// Action is "toggle" (play or pause) or "next".
	Action string `json:"action"`
	// Serial is the device holding the track, '' for the internal drive.
	Serial string `json:"serial"`
	// RelPath is the track the command is for, so a player that has moved on
	// to another track ignores it.
	RelPath string `json:"relPath"`
	// UserID is the account whose player it is for. It is never sent.
	UserID int64 `json:"-"`
}

// PhotosChanged is the data of a photos_changed event.
type PhotosChanged struct {
	// Photos are the photos an edit changed.
	Photos []PhotoRef `json:"photos"`
}

// PhotoRef names one photo: the device it is on, "" for the internal drive,
// and its path there.
type PhotoRef struct {
	Serial  string `json:"serial"`
	RelPath string `json:"relPath"`
}

// FeedChanged is the data of a feed_changed event. Like a vault event it
// reaches only the sessions of the account whose subscription changed, or of
// the accounts in Audience.
type FeedChanged struct {
	// FeedID is the subscription created, updated or deleted, or 0 when
	// several may have changed.
	FeedID int64 `json:"feedId"`
	// UserID is the account whose subscription changed. It is never sent.
	UserID int64 `json:"-"`
	// Audience, when set, is every account the change reaches instead of
	// UserID: everyone who saw a published feed before or after it (#5175).
	// It is never sent.
	Audience []int64 `json:"-"`
}

// FeedSyncResult is the per-feed outcome inside a feed_synced event (#3715).
// It carries IDs, booleans, and counts only — never feed URLs, tokens, or
// article titles.
type FeedSyncResult struct {
	FeedID        int64 `json:"feedId"`
	UserID        int64 `json:"-"`
	NewEntries    int   `json:"newEntries"`
	FirstSync     bool  `json:"firstSync"`
	NotModified   bool  `json:"notModified"`
	Failed        bool  `json:"failed"`
	Failing       bool  `json:"failing"`
	DedupeAnomaly bool  `json:"dedupeAnomaly"`
	// Audience, when set, is every account the result reaches instead of
	// UserID: everyone who sees a published feed (#5175). It is never sent.
	Audience []int64 `json:"-"`
}

// FeedSynced is the data of a feed_synced event (#3715). It carries per-run
// summary counts and per-feed results. Access filtering restricts Feeds and
// recomputes totals per account so no account sees another's sync activity.
type FeedSynced struct {
	StartedAt   time.Time        `json:"startedAt"`
	FinishedAt  time.Time        `json:"finishedAt"`
	FeedsPolled int              `json:"feedsPolled"`
	NotModified int              `json:"notModified"`
	NewEntries  int              `json:"newEntries"`
	Failures    int              `json:"failures"`
	Feeds       []FeedSyncResult `json:"feeds"`
}

// FeedEntryStateChange is a single entry's read/starred state change inside a
// feed_state_changed event (#3719). It carries only IDs and booleans — never
// feed URLs, tokens, or article titles.
type FeedEntryStateChange struct {
	FeedID  int64 `json:"feedId"`
	EntryID int64 `json:"entryId"`
	Read    bool  `json:"read"`
	Starred bool  `json:"starred"`
}

// FeedStateChanged is the data of a feed_state_changed event (#3719). It
// reaches only the sessions of the account whose entry states changed.
type FeedStateChanged struct {
	UserID       int64                  `json:"-"`
	Entries      []FeedEntryStateChange `json:"entries,omitempty"`
	MarkAllRead  bool                   `json:"markAllRead,omitempty"`
	FeedID       int64                  `json:"feedId,omitempty"`
	Folder       *string                `json:"folder,omitempty"`
	Before       *time.Time             `json:"before,omitempty"`
	MarkedCount  int64                  `json:"markedCount,omitempty"`
	UnreadCounts map[int64]int64        `json:"unreadCounts,omitempty"`
}

// UploadSessionChanged is the data of an upload_session_changed event.
type UploadSessionChanged struct {
	// SessionID is the session that changed.
	SessionID string `json:"sessionId"`
	// UserID is the session's owner. It is never sent.
	UserID int64 `json:"-"`
}

// ShareLinksChanged is the data of a share_links_changed event (#1338).
// It reaches the link's creator and admins, and never carries a share token
// or password.
type ShareLinksChanged struct {
	// LinkID is the share link created, extended, or removed, or 0 when
	// several may have changed (such as cleanup or a folder delete).
	LinkID int64 `json:"linkId,omitempty"`
	// DeviceSerial names the device the link points to, when scoped to one path.
	DeviceSerial string `json:"deviceSerial,omitempty"`
	// RelPath names the path the link points to, when scoped to one path.
	RelPath string `json:"relPath,omitempty"`
	// UserID is the account that created the link, or 0 when multiple accounts
	// may be affected. Admins always hear it. It is never sent.
	UserID int64 `json:"-"`
}

// AlbumsChanged is the data of an albums_changed event (#1952). It reaches
// only the accounts in Audience (the album owner and current recipients, plus a
// recipient just removed), never non-members or admins outside the album.
type AlbumsChanged struct {
	// AlbumID is the album that changed, or 0 for a broad change.
	AlbumID int64 `json:"albumId,omitempty"`
	// Audience is every account that should hear this event. It is never sent.
	Audience []int64 `json:"-"`
}

// PhotoCommentsChanged is the data of a photo_comments_changed event (#4182).
// It names the album and the album item whose comments or reactions changed
// and nothing else: no text, no author. It reaches only the accounts in
// Audience.
type PhotoCommentsChanged struct {
	// AlbumID is the album the photo sits in.
	AlbumID int64 `json:"albumId"`
	// ItemID is the album item whose comments or reactions changed.
	ItemID int64 `json:"itemId"`
	// Audience is every account that should hear this event. It is never sent.
	Audience []int64 `json:"-"`
}

type Event struct {
	Kind         EventKind   `json:"kind"`
	Path         string      `json:"path,omitempty"`
	NewPath      string      `json:"newPath,omitempty"`
	Data         interface{} `json:"data,omitempty"`
	DeviceSerial string      `json:"deviceSerial,omitempty"` // serial of the device this event originated from; empty = internal
	// Seq is the bus's sequence number for the event, stamped by Publish. A
	// resync carries the newest Seq of the events it stands in for. A
	// subscriber compares it with [Bus.Seq] read before it loaded something,
	// to know whether what it loaded already reflects the event (#2764). It is
	// never sent.
	Seq uint64 `json:"-"`
}

// Resync is the data of a resync event: how many events the subscriber missed.
type Resync struct {
	Dropped int `json:"dropped"`
}

// Relay forwards locally published events to peer instances (#2965).
// Implementations must never block Enqueue.
type Relay interface {
	Enqueue(Event)
}

// Bus fans every published Event out to its subscribers. Publish never
// blocks; what happens to a subscriber that falls behind depends on how it
// subscribed.
type Bus struct {
	mu          sync.RWMutex
	subscribers map[string]subscriber
	// maxPending bounds each Subscribe queue; tests lower it.
	maxPending int
	seq        atomic.Uint64
	// waiting holds PublishOnceAfter timers by the caller's key.
	waiting map[string]*time.Timer
	relay   Relay
}

// SetRelay attaches a cross-instance relay that receives every locally
// published event. Passing nil detaches any active relay.
func (b *Bus) SetRelay(r Relay) {
	b.mu.Lock()
	b.relay = r
	b.mu.Unlock()
}

// clearRelay detaches r only if it is still the active relay.
func (b *Bus) clearRelay(r Relay) {
	b.mu.Lock()
	if b.relay == r {
		b.relay = nil
	}
	b.mu.Unlock()
}

// Seq is the sequence number of the newest event published. A publisher
// commits its change before it publishes, so whatever is read from the
// database after Seq returns n reflects every event up to n.
func (b *Bus) Seq() uint64 { return b.seq.Load() }

func New() *Bus { return &Bus{subscribers: map[string]subscriber{}, maxPending: defaultMaxPending} }

// Subscribe registers a subscriber that must not lose a change: backup sync,
// the indexers, caches. Its events queue in order however far it falls
// behind, and repeats of one event for one path collapse into the latest, so
// the queue holds at most one entry per changed path. If it still outgrows
// its bound, the backlog is replaced by one EventResync, and the subscriber
// must reconcile from what is on disk.
//
// It returns the subscriber's channel and an unsubscribe func that closes it.
func (b *Bus) Subscribe(id string) (<-chan Event, func()) {
	return b.add(id, newQueuedSubscriber(b.maxPending))
}

// SubscribeLossy registers a subscriber that would rather skip ahead than
// hold events: an app's socket, which can refetch. It gets a small buffer;
// when that is full, the backlog is discarded and replaced by one
// EventResync carrying how many events were dropped, so the app refreshes
// once instead of going quietly stale.
func (b *Bus) SubscribeLossy(id string) (<-chan Event, func()) {
	return b.add(id, newLossySubscriber())
}

// PublishLocal stamps an event with this bus's next sequence number and hands
// it to every local subscriber without forwarding it to the cross-instance
// relay. Remote events arriving from a relay enter here so Bus.Seq stays
// monotonic per instance (multi-instance audit E2). It never blocks.
func (b *Bus) PublishLocal(e Event) {
	e.Seq = b.seq.Add(1)
	b.mu.RLock()
	defer b.mu.RUnlock()
	for _, s := range b.subscribers {
		s.deliver(e)
	}
}

// Publish stamps an event with the next sequence number, hands it to every
// local subscriber, and forwards it to the cross-instance relay when one is
// attached. It never blocks.
func (b *Bus) Publish(e Event) {
	e.Seq = b.seq.Add(1)
	b.mu.RLock()
	relay := b.relay
	for _, s := range b.subscribers {
		s.deliver(e)
	}
	b.mu.RUnlock()
	if relay != nil {
		relay.Enqueue(e)
	}
}

// PublishOnceAfter publishes event after delay, and not again for key until
// that one has gone out. A later call with the same key before then changes
// nothing: the first event is the one that is sent, which is enough when
// every one of them only says "this changed, refetch". A delay of 0 or less
// publishes now, without coalescing. A nil bus does nothing.
func (b *Bus) PublishOnceAfter(key string, delay time.Duration, event Event) {
	if b == nil {
		return
	}
	if delay <= 0 || key == "" {
		b.Publish(event)
		return
	}
	b.mu.Lock()
	if b.waiting == nil {
		b.waiting = map[string]*time.Timer{}
	}
	if _, ok := b.waiting[key]; ok {
		b.mu.Unlock()
		return
	}
	// The callback takes the lock only to drop its own timer, then publishes
	// after releasing it: Publish needs the read lock.
	b.waiting[key] = time.AfterFunc(delay, func() {
		b.mu.Lock()
		delete(b.waiting, key)
		b.mu.Unlock()
		b.Publish(event)
	})
	b.mu.Unlock()
}
