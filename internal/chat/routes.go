package chat

import (
	"bytes"
	"encoding/json"
	"errors"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
	"io"
	"log"
	"math"
	"net/http"
	"strconv"
	"time"
)

// Deps holds the dependencies for the /api/v1/chat router.
type Deps struct {
	ChatRateLimiter *ratelimitutil.Limiter
	Database        *db.DatabaseSqlc
	EventBus        *eventbus.Bus
	// Presence says who is online for GET /chat/presence. Nil reports no one.
	Presence *PresenceTracker
	// Rooms says who is in each voice room (#5934). Nil gives the router a
	// tracker of its own.
	Rooms *RoomTracker
	// MultiInstance says several instances serve at once, which turns voice
	// rooms off: who is in one lives in one process.
	MultiInstance bool
	// DataDir overrides the Quark's data directory, where attachments and emoji
	// are kept.
	DataDir string
}

// NewRouter returns the chat routes.
func NewRouter(deps Deps) serverutil.Router {
	if deps.ChatRateLimiter == nil {
		deps.ChatRateLimiter = ratelimitutil.NewWithRate(10, 100)
	}
	if deps.Rooms == nil {
		deps.Rooms = NewRoomTracker(NewRoomTrackerParams{Database: deps.Database, EventBus: deps.EventBus})
	}
	return &router{deps: deps}
}

// dataDir is the Quark's data directory.
func (r *router) dataDir() string {
	if r.deps.DataDir != "" {
		return r.deps.DataDir
	}
	return storageutil.GetDataDir()
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /chat/emoji": {
		Summary:     "List the household's emoji",
		Description: "Returns every household emoji (#5366), sorted by name, each with its version, and never who added it. An app downloads the whole set ahead of time and draws from its own copy: fetching one because a message shows it would tell the Quark which emoji that message holds.",
		Tags:        []string{"chat"},
		Response:    ListEmojiResult{},
		Errors:      []int{401, 403, 500},
	},
	"GET /chat/emoji/{name}": {
		Summary:     "Get a household emoji's picture",
		Description: "Serves the emoji's PNG, at most 128x128, with an ETag derived from its version; a matching If-None-Match gets 304. Clients add the emoji's updatedAt as the v query parameter: when it is current the response is cacheable as immutable, and without it, or with a stale one, it must be revalidated. A name with no emoji is a 404.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "name", In: "path", Required: true, Description: "The emoji's name"},
			{Name: "v", In: "query", Type: "integer", Description: "The emoji's updatedAt; when current, the response is cacheable as immutable"},
		},
		ResponseType: "image/png",
		Errors:       []int{304, 401, 403, 404, 500},
	},
	"PUT /chat/emoji/{name}": {
		Summary:     "Add a household emoji",
		Description: "Stores the image in the multipart field \"file\" (at most 10 MiB and 64 million pixels) as a new emoji. Anyone with Chat may. The name is 2 to 32 of a-z, 0-9, _ and -. The Quark turns the picture upright, shrinks it to fit 128x128 without cropping or enlarging, and keeps only the re-encoded PNG: transparency stays, EXIF and location data are dropped, and an animated image becomes a still. It never overwrites: a taken name is a 409, and so is a 201st emoji. Publishes chat_emoji_changed, which does not say which emoji changed.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "name", In: "path", Required: true, Description: "The new emoji's name"},
			{Name: "file", In: "formData", Type: "file", Required: true, Description: "The image"},
		},
		Response: Emoji{},
		Errors:   []int{400, 401, 403, 409, 413, 500},
	},
	"DELETE /chat/emoji/{name}": {
		Summary:     "Remove a household emoji",
		Description: "Deletes an emoji; messages that used it show its :name: as text. Admins with Chat only. A name with no emoji is a 404. Publishes chat_emoji_changed, which does not say which emoji changed.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "name", In: "path", Required: true, Description: "The emoji's name"},
		},
		ResponseStatus: 204,
		Errors:         []int{401, 403, 404, 500},
	},
	"GET /chat/areas": {
		Summary:     "List the household's chat channel areas",
		Description: "Returns household areas (#3560, #5535) ordered by (position, id), plus canManage reporting whether the caller may create, rename, reorder and delete areas. An area is a visual grouping only and grants no channel access: callers who cannot manage areas receive only areas containing at least one channel visible to them, while area managers (admins and holders of manage_channel on any named channel) receive every area so newly created empty areas can be populated.",
		Tags:        []string{"chat"},
		Response:    ListAreasResult{},
		Errors:      []int{401, 403, 500},
	},
	"POST /chat/areas": {
		Summary:         "Create a household chat channel area",
		Description:     "Creates a household area (#3560, #5535) at the next position on the chat server. Needs an admin or a holder of manage_channel on a named channel. The name is trimmed, has 1 to 48 characters and no line breaks or tabs, and is unique ignoring case. Publishes chat_areas_changed.",
		Tags:            []string{"chat"},
		Request:         createAreaBody{},
		RequestRequired: true,
		RequestDesc:     "The new area's name",
		ResponseStatus:  201,
		Response:        Area{},
		Errors:          []int{400, 401, 403, 409, 429, 500},
	},
	"PATCH /chat/areas/{areaId}": {
		Summary:     "Rename a household chat channel area",
		Description: "Renames an existing household area (#3560, #5535). Needs an admin or a holder of manage_channel on a named channel. The name rules match POST /chat/areas. Publishes chat_areas_changed.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "areaId", In: "path", Type: "integer", Required: true, Description: "Area id"},
		},
		Request:         renameAreaBody{},
		RequestRequired: true,
		RequestDesc:     "The area's new name",
		Response:        Area{},
		Errors:          []int{400, 401, 403, 404, 409, 429, 500},
	},
	"PUT /chat/areas/order": {
		Summary:         "Reorder the household's chat channel areas",
		Description:     "Atomically assigns positions 0..N-1 to every household area on the chat server in the order given by areaIds (#3560, #5535). areaIds must list each existing area once. Needs an admin or a holder of manage_channel on a named channel. Publishes chat_areas_changed.",
		Tags:            []string{"chat"},
		Request:         reorderAreasBody{},
		RequestRequired: true,
		RequestDesc:     "Every area id in its new display order",
		Response:        ListAreasResult{},
		Errors:          []int{400, 401, 403, 429, 500},
	},
	"DELETE /chat/areas/{areaId}": {
		Summary:     "Delete a household chat channel area",
		Description: "Deletes a household area (#3560, #5535) without deleting any channel; channels in the area become ungrouped. Needs an admin or a holder of manage_channel on a named channel. Publishes chat_areas_changed.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "areaId", In: "path", Type: "integer", Required: true, Description: "Area id"},
		},
		ResponseStatus: 204,
		Errors:         []int{401, 403, 404, 429, 500},
	},
	"GET /chat/channels": {
		Summary:     "List the caller's chat channels",
		Description: "Returns the channels the caller is a member of, directly, through a group, or through everyone, general first and then by name, each with the caller's effective permissions there: the union of every row that reaches them, and unreadCount: the messages after the caller's read marker (PUT /chat/channels/{id}/read) that someone else wrote and nobody deleted, 0 on a channel the caller lacks read_messages on, and lastReadMessageId: the caller's read marker there, so a session that missed chat_read_marker_changed can restore it, 0 before the first read and without read_messages. branchUnreadCount counts the side-conversation replies the caller has not read in branches they wrote the root of or replied in, and otherBranchUnreadCount those in every other branch, both 0 without read_messages. lastMessageId and lastMessageAt name the newest message the caller can read there that is not a side-conversation reply and not deleted, for a preview the caller's device decrypts itself; the Quark sends no text. Both are absent with no such message and without read_messages. A channel on which that set is empty is left out. Admins get only their own channels too, unless they pass all=1: then the channels they are not in follow, in the same order, with an empty set.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "all", In: "query", Description: "1 adds the channels an admin is not in; refused for anyone else"},
		},
		Response: ListChannelsResult{},
		Errors:   []int{401, 403, 500},
	},
	"POST /chat/channels": {
		Summary:         "Create a chat channel",
		Description:     "Creates a private channel and gives the caller every permission on it. Any signed-in account may. With anonymous set the channel is anonymous for good (#2949): its members see each other only by per-channel pseudonym and alias, and the result carries the caller's own pseudonym as selfId. areaId optionally places the channel in an existing household area (#3560). The name is trimmed, has 1 to 64 characters and no line breaks or tabs, and is unique ignoring case; the topic has at most 512 characters. Publishes chat_channel_changed, and chat_areas_changed when placed in an area.",
		Tags:            []string{"chat"},
		Request:         createChannelBody{},
		RequestRequired: true,
		RequestDesc:     "The name, an optional topic, and an optional household area",
		ResponseStatus:  201,
		Response:        Channel{},
		Errors:          []int{400, 401, 404, 409, 500},
	},
	"DELETE /chat/channels/{id}": {
		Summary:     "Delete a chat channel",
		Description: "Deletes a channel, its members and its attachment files. Needs manage_channel, or an admin, and general can't be deleted. Publishes chat_channel_changed to everyone who had a non-empty set on it.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		ResponseStatus: 204,
		Errors:         []int{400, 401, 403, 404, 500},
	},
	"PATCH /chat/channels/{id}": {
		Summary:     "Rename a chat channel, change its topic, set its slow mode, hide its history, or move its area",
		Description: "Changes a channel's name, topic, slow mode, whether its new members see earlier messages, its household area (#3560), or any of them; a field left out is unchanged. areaId moves a non-default channel into an area, and clearArea (or areaId null/0) moves it back to ungrouped; general and direct messages cannot be placed in an area (400). slowModeSeconds is how long each member waits between two posts there, 0 to 21600, and 0 turns it off; admins and holders of manage_channel or delete_messages are exempt. With hideHistory on, a member who joins from then on is granted only key versions made after they joined, and served only messages sealed under them; everyone already in keeps the whole history. Turning it off makes those members pending for the earlier versions. Needs manage_channel, or an admin; a direct message is refused with 400. The name rules are create's. permissions in the answer is empty for an admin who isn't a member. Publishes chat_channel_changed, chat_areas_changed when the channel's area changes, and chat_key_needed when members are owed versions.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Request:         updateChannelBody{},
		RequestRequired: true,
		RequestDesc:     "The new name, topic, slow mode, history setting, household area, or any of them",
		Response:        Channel{},
		Errors:          []int{400, 401, 403, 404, 409, 500},
	},
	"PUT /chat/channels/{id}/retention": {
		Summary:     "Set how long a chat channel keeps its messages",
		Description: "Sets a channel's or direct message's auto-delete period (#4361): days is 1 to 3650, or 0 to keep messages forever, which every channel starts on. Within about an hour of a message being older than that, counted from when it was sent, the Quark deletes it for everyone exactly as DELETE /chat/messages/{id} does: its ciphertext is wiped, its attachments, reactions and poll go, and chat_message_deleted is published. Needs manage_channel, or an admin; in a direct message either member may, and nobody else. A change records a retention_set event with payload {\"days\"}, returned for the caller's client to sign; setting the period it already has records nothing and returns no event. Publishes chat_channel_changed on a change.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Request:         setRetentionBody{},
		RequestRequired: true,
		RequestDesc:     "The new period in days, 0 for forever",
		Response:        SetRetentionResult{},
		Errors:          []int{400, 401, 403, 404, 500},
	},
	"GET /chat/channels/{id}/attachments/{attachmentId}": {
		Summary:     "Download a chat attachment's ciphertext",
		Description: "Serves the ciphertext, honoring HTTP range requests. An attachment no message is bound to is readable by its uploader only; anyone else gets 404, so the answer does not reveal that the id exists. A bound attachment needs read_messages, and anyone without it gets 404, delegated managers and admins included. The response is not cached.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
			{Name: "attachmentId", In: "path", Required: true, Description: "Attachment id, 64 lowercase hex characters"},
		},
		ResponseDesc: "the ciphertext",
		ResponseType: "application/octet-stream",
		Responses: []serverutil.ResponseSpec{
			{Status: 206, Description: "a byte range of the ciphertext", ContentType: "application/octet-stream"},
		},
		Errors: []int{400, 401, 404, 500},
	},
	"PUT /chat/channels/{id}/attachments/{attachmentId}": {
		Summary:     "Upload a chat attachment's ciphertext",
		Description: "Stores the raw body as an attachment's ciphertext. The id is 64 lowercase hex characters chosen by the client. The Quark does not see the file name, the media type or the key. Needs attach_files. A reader without it gets 403, and anyone without read_messages gets 404, delegated managers and admins included. A second upload of the same id is 409. The body may be at most 4 GiB, which is the server's disk cap. Nothing is published: the bytes are not a message until a post names this id.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
			{Name: "attachmentId", In: "path", Required: true, Description: "Attachment id, 64 lowercase hex characters"},
		},
		Request:         "",
		RequestRequired: true,
		RequestDesc:     "Ciphertext",
		RequestType:     "application/octet-stream",
		ResponseStatus:  201,
		Response:        PutAttachmentResult{},
		Errors:          []int{400, 401, 403, 404, 409, 413, 500},
	},
	"GET /chat/channels/{id}/branches": {
		Summary:     "Page a chat channel's side conversations",
		Description: "Returns the channel's messages that have at least one reply that is not deleted, each with its branch summary as GET /chat/channels/{id}/messages gives it, newest last reply first. A deleted message with live replies comes back as a tombstone. Reactions and poll answers are left out. nextBefore, present on a full page, is the before of the next. Needs read_messages; anyone else gets 404, delegated managers and admins included.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
			{Name: "before", In: "query", Type: "integer", Description: "Page from the branches whose newest reply is older than this message id"},
			{Name: "limit", In: "query", Type: "integer", Description: "At most this many, 50 by default, capped at 200"},
		},
		Response: ListBranchesResult{},
		Errors:   []int{401, 404, 500},
	},
	"GET /chat/channels/{id}/events": {
		Summary:     "List a chat channel's system events",
		Description: "Pages the channel's membership, key and auto-delete events oldest first: member_set, member_removed, key_created and retention_set. Each has the JSON payload its signature covers; signature and signerSignKey are absent until the actor's client signs it, and an unsigned event is shown as unverified. Needs read_messages; anyone else, delegated managers included, gets 404.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
			{Name: "after", In: "query", Type: "integer", Description: "The last event id already seen"},
			{Name: "limit", In: "query", Type: "integer", Description: "At most this many, capped at 200"},
		},
		Response: ListEventsResult{},
		Errors:   []int{401, 404, 500},
	},
	"PUT /chat/channels/{id}/events/{eventId}/signature": {
		Summary:     "Sign a chat channel event the caller made",
		Description: "Stores the caller's 64-byte Ed25519 signature, base64, over an event's canonical bytes, with the caller's published signing key beside it. Only the event's actor may sign it, and only once, whether or not they are still a member. The channel's members hear chat_channel_changed, so they can show it as verified.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
			{Name: "eventId", In: "path", Type: "integer", Required: true, Description: "Event id"},
		},
		Request:         signEventBody{},
		RequestRequired: true,
		RequestDesc:     "The signature",
		Response:        ChannelEvent{},
		Errors:          []int{400, 401, 404, 409, 500},
	},
	"GET /chat/channels/{id}/keys": {
		Summary:     "Get a chat channel's key versions and the caller's grants",
		Description: "Returns the channel's key versions, the newest (0 before any exists, when the first member to open the channel creates version 1), the caller's own key grants, and whether the key needs rotating because someone without read_messages holds the current version. Needs read_messages: anyone else, delegated managers and admins included, gets 404.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Response: GetChannelKeysResult{},
		Errors:   []int{401, 404, 500},
	},
	"POST /chat/channels/{id}/keys": {
		Summary:     "Create the next version of a chat channel's key",
		Description: "Starts a channel's key (version 1) or rotates it once rotationNeeded is true, storing the caller's own grant of the new key: sealedKey is the 1168-byte grant sealing the key to the caller's X-Wing key (docs/chat-security.md) and signature the caller's 64-byte Ed25519 signature over the grant, both base64. The caller then fills the other members' grants. Any member with published chat keys may do it. Returns the key_created event for the caller to sign. Publishes chat_key_needed to key holders when members lack the new version.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Request:         createKeyVersionBody{},
		RequestRequired: true,
		RequestDesc:     "The version and the caller's grant of it",
		Response:        CreateKeyVersionResult{},
		Errors:          []int{400, 401, 404, 409, 429, 500},
	},
	"POST /chat/channels/{id}/keys/grants": {
		Summary:     "Upload key grants for other members",
		Description: "Stores up to 256 grants, each a version of the channel key the caller holds, sealed (1168 bytes) to a member's X-Wing key and signed (64 bytes) by the caller, base64. The Quark verifies each signature against the caller's published signing key before storing anything. The first grant for a member and version wins: a later one is ignored and the stored one returned. Publishes chat_key_granted to the recipients.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Request:         uploadGrantsBody{},
		RequestRequired: true,
		RequestDesc:     "The grants",
		Response:        UploadGrantsResult{},
		Errors:          []int{400, 401, 403, 404, 429, 500},
	},
	"DELETE /chat/channels/{id}/keys/grants/{version}": {
		Summary:     "Reject your own key grant",
		Description: "Deletes the caller's own grant of one version of the channel key, for a grant the caller's app couldn't open or verify. Grants are first-write-wins, so this is how a recipient clears a useless one. The caller is pending again, and the key holders hear chat_key_needed so one of them refills it. Only the recipient can delete a grant. The caller must send format=2, the grant format it read (X-Wing, #5244): an app from before then can't open the current grants, and without the marker its request is refused with 400 rather than deleting a grant its newer devices can open.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
			{Name: "version", In: "path", Type: "integer", Required: true, Description: "Key version"},
			{Name: "format", In: "query", Type: "integer", Required: true, Description: "The grant format the caller's app reads; must be 2"},
		},
		Response: RejectGrantResult{},
		Errors:   []int{400, 401, 404, 500},
	},
	"PUT /chat/channels/{id}/keys/me": {
		Summary:     "Publish the caller's keys for an anonymous chat channel",
		Description: "Stores the X25519, Ed25519 and X-Wing public keys (32, 32 and 1216 bytes, base64) the caller's app derived for one anonymous channel (#2949), against the caller's pseudonym there, made if they have none, and returns that pseudonym. In an anonymous channel grants are sealed to these keys and grants and events are checked against them, never the account's. Publishing the keys already stored does nothing; other keys are refused until the caller's chat identity changes, which clears them. Anyone the channel's rows give a set may publish, and an admin in any channel but a direct message. Publishes chat_key_needed to the channel's key holders.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Request:         putMyChannelKeysBody{},
		RequestRequired: true,
		RequestDesc:     "The caller's public keys for this channel",
		Response:        PutChannelKeysResult{},
		Errors:          []int{400, 401, 404, 409, 500},
	},
	"GET /chat/channels/{id}/keys/pending": {
		Summary:     "List the key grants the caller can fill",
		Description: "Lists the holders of read_messages, direct or through a group or everyone, who have published chat keys but lack a version of the channel's key that the caller holds, each with the X-Wing key to seal it to; a member who has published no X-Wing key yet is not listed. Also says whether the key needs rotating. Needs read_messages; anyone else, delegated managers included, gets 404.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Response: ListPendingGrantsResult{},
		Errors:   []int{401, 404, 500},
	},
	"POST /chat/channels/{id}/keys/regenerate": {
		Summary:     "Regenerate a chat channel's key",
		Description: "Creates the next version of a channel's key even when rotationNeeded is false, storing the caller's own grant of the new key: sealedKey is the 1168-byte grant sealing the key to the caller's X-Wing key (docs/chat-security.md) and signature the caller's 64-byte Ed25519 signature over the grant, both base64. The caller then fills the other members' grants, so a channel stuck on an offline holder can open. Admin only, and the admin must already hold read_messages: another member gets 403, and anyone without read_messages gets 404. Returns the key_created event for the caller to sign. Shares the key-version rate limit. Publishes chat_key_needed to key holders when members lack the new version.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Request:         createKeyVersionBody{},
		RequestRequired: true,
		RequestDesc:     "The version and the caller's grant of it",
		Response:        CreateKeyVersionResult{},
		Errors:          []int{400, 401, 403, 404, 409, 429, 500},
	},
	"DELETE /chat/channels/{id}/members": {
		Summary:     "Remove a chat channel member",
		Description: "Removes one account's or group's row from a channel and returns the channel's members as they now stand, shown by the set the caller holds after the change. Any member may remove their own account's row, which is leaving. Removing anyone else needs manage_members and a target whose effective set is a strict subset of the caller's, unless the caller holds manage_channel; only an admin may remove the channel's creator or skip those rules. everyone can't be removed from general. Publishes chat_channel_changed to everyone who was or now is a member.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Request:         removeMemberBody{},
		RequestRequired: true,
		RequestDesc:     "One account or group",
		Response:        ListMembersResult{},
		Errors:          []int{400, 401, 403, 404, 500},
	},
	"GET /chat/channels/{id}/members": {
		Summary:     "List a chat channel's members",
		Description: "Returns a channel's rows, groups first and then accounts, each by name. A group carries the active accounts in it, everyone's being every active account. Each account carries avatarUpdatedAt (Unix milliseconds) when it has a profile picture, the v parameter for /users/{id}/avatar. Each row carries its own permissions. Anyone with a non-empty set on the channel, a delegated manager included, or an admin may list them. In an anonymous channel (#2949) every account carries pseudonymId and alias; to a caller who is neither an admin nor a holder of manage_members those replace the account's id and username, no account carries avatarUpdatedAt, no group carries users, and every active account the rows reach is an account row with its effective set, ordered by alias.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Response: ListMembersResult{},
		Errors:   []int{401, 404, 500},
	},
	"PUT /chat/channels/{id}/members": {
		Summary:     "Add a chat channel member or change its permissions",
		Description: "Gives one active account or existing group a set of permissions on a channel, replacing the set its row had, and returns the channel's members as they now stand, shown by the set the caller holds after the change. Needs manage_members, or an admin. A caller may grant only permissions they hold, and may take permissions away only from a principal whose effective set is a strict subset of theirs unless they hold manage_channel; only an admin may demote the channel's creator. everyone keeps read_messages on general. Publishes chat_channel_changed to everyone who was or now is a member.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Request:         setMemberBody{},
		RequestRequired: true,
		RequestDesc:     "One account or group, and its permissions",
		Response:        ListMembersResult{},
		Errors:          []int{400, 401, 403, 404, 422, 500},
	},
	"PUT /chat/channels/{id}/label": {
		Summary:     "Set your label in a chat",
		Description: "Puts a label beside the caller's name in this channel or direct message only (#5386), or clears it when label is blank, and returns it as stored. A label has at most 32 characters, with no line breaks and nothing invisible, and need not be unique. An anonymous channel has none, so there it is 400. 404 to anyone who isn't in the channel. Publishes chat_channel_changed to the channel's members, whose member list then carries it.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Request:         setLabelBody{},
		RequestRequired: true,
		RequestDesc:     "The label, blank for none",
		Response:        SetLabelResult{},
		Errors:          []int{400, 401, 404, 429, 500},
	},
	"DELETE /chat/channels/{id}/labels/{userId}": {
		Summary:     "Clear someone's label in a chat",
		Description: "Takes an account's label in this channel or direct message away (#5386). Admins only: anyone else in the channel gets 403, and nobody can set another account's. Clearing none does nothing. A direct message is 404 to an admin outside it, and an anonymous channel 400 whatever account is named. Publishes chat_channel_changed to the channel's members when it cleared one.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
			{Name: "userId", In: "path", Type: "integer", Required: true, Description: "Account id"},
		},
		ResponseStatus: 204,
		Errors:         []int{400, 401, 403, 404, 500},
	},
	"GET /chat/nicknames": {
		Summary:     "List everyone's chat nickname",
		Description: "Returns the nickname of each active account that has one (#5386), with its id and username. This is the only route that serves nicknames: no channel, member, message or event carries one, so an anonymous channel never does.",
		Tags:        []string{"chat"},
		Response:    ListNicknamesResult{},
		Errors:      []int{401, 403, 500},
	},
	"PUT /chat/nickname": {
		Summary:         "Set your chat nickname",
		Description:     "Sets the name the caller goes by in every chat but anonymous channels (#5386), or clears it when nickname is blank, and returns it as stored. It is normalized (NFKC), its spaces are tidied, and it has 1 to 32 letters, numbers, spaces, and . ' - _, each word in one alphabet; a word chat uses, such as everyone, is refused. 409 when it is, in any case, another account's username or nickname, or an alias in an anonymous channel, without saying which. Publishes chat_nicknames_changed, which does not say whose changed.",
		Tags:            []string{"chat"},
		Request:         setNicknameBody{},
		RequestRequired: true,
		RequestDesc:     "The nickname, blank for none",
		Response:        Nickname{},
		Errors:          []int{400, 401, 403, 409, 429, 500},
	},
	"DELETE /chat/nicknames/{userId}": {
		Summary:     "Clear someone's chat nickname",
		Description: "Takes an account's nickname away (#5386), so it goes by its username again. Admins only, except for the caller's own; nobody can set another account's. Clearing none does nothing. Publishes chat_nicknames_changed when it cleared one.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "userId", In: "path", Type: "integer", Required: true, Description: "Account id"},
		},
		ResponseStatus: 204,
		Errors:         []int{401, 403, 500},
	},
	"PUT /chat/channels/{id}/members/alias": {
		Summary:     "Set a member's alias in an anonymous chat channel",
		Description: "Renames the pseudonym one account goes by in an anonymous channel (#2949) and returns the channel's members as they now stand, as the member list shows them to the caller: real accounts included for a holder of manage_members or an admin. The account is named by its id or its pseudonym, and must be one the channel's rows reach or one that already has a pseudonym there. Any member may rename themselves; renaming anyone else needs manage_members, or an admin. The alias is trimmed, has 1 to 32 characters and no line breaks or tabs, and is unique in the channel and no account's username or nickname, in any case. Publishes chat_channel_changed to the channel's members.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Request:         setMemberAliasBody{},
		RequestRequired: true,
		RequestDesc:     "The account, by id or pseudonym, and its new alias",
		Response:        ListMembersResult{},
		Errors:          []int{400, 401, 403, 404, 409, 500},
	},
	"GET /chat/channels/{id}/messages": {
		Summary:     "Page a chat channel's encrypted messages",
		Description: "Returns messages oldest first. With after, the page starts after that id (after=0 is the beginning), which is how a client catches up on anything the events socket dropped. Otherwise it ends before before, or at the newest message when before is left out. Deleted messages come back as tombstones with deletedAt and no ciphertext. A side conversation's replies are left out: GET /chat/messages/{id}/replies pages them. A message with at least one reply that is not deleted carries branch, its reply count, when the newest reply was posted, how many replies past the caller's marker there someone else wrote (unreadCount), and whether the caller wrote the message or a live reply (involved). Needs read_messages; anyone else gets 404, delegated managers and admins included.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
			{Name: "before", In: "query", Type: "integer", Description: "Page backward from this message id"},
			{Name: "after", In: "query", Type: "integer", Description: "Page forward from this message id"},
			{Name: "limit", In: "query", Type: "integer", Description: "At most this many, 50 by default, capped at 200"},
		},
		Response: ListMessagesResult{},
		Errors:   []int{401, 404, 500},
	},
	"POST /chat/channels/{id}/messages": {
		Summary:     "Post an encrypted message to a chat channel",
		Description: "Stores ciphertext, base64, that the caller's client encrypted under the channel key of keyVersion, and sends the stored row to the channel's readers as chat_message_created. The Quark never sees the text. A ciphertext's 24-byte nonce is taken once per channel and key version: repeating your own live post byte for byte returns it with 200 and stores nothing, and any other reuse is 409. clientMessageId, up to 64 bytes, names the send: a retry encrypts again under a fresh nonce, so it carries the same clientMessageId, and one the caller already sent to this channel returns that message with 200 and stores nothing, whatever the ciphertext. attachmentIds, when set, names up to 10 attachments the caller already uploaded to this channel and has not bound to a message. Each id is 64 lowercase hex characters, sent in the clear so the Quark can delete the files with the message; the name, the media type and the key stay in the ciphertext. They are bound to this message in the same transaction. A retry of this clientMessageId or ciphertext still returns the stored message when those ids are already bound to it. More than 10, or an id that is not 64 lowercase hex characters, is 400. An id the caller cannot bind is 404 and the message is not stored. Ciphertext is at most 16 KiB. poll, when set, makes the message a poll whose question and options are in the ciphertext: closesAt, when set, is when it stops taking answers and has to be in the future and at most a year after the post; allowChange lets an account replace its answer; anonymous serves answers without who gave them, to everyone; resultsAfterClose shows answers only to the author until it closes. A poll field of the wrong type, or one the Quark does not know, is refused. rootId, when set, posts the message as a reply in the side conversation of that channel message, which the channel's message list leaves out and GET /chat/messages/{id}/replies pages, and tells the readers the root's new count with chat_branch_changed: a root that does not exist or is in another channel is 404, a root that is itself a reply is 409, and a poll is 400. A deleted root is fine. In a channel with slow mode, a post sooner than slowModeSeconds after the caller's previous one there, replies and deleted messages included, is 429 with Retry-After and stores nothing, unless the caller is exempt: an admin, or a holder of manage_channel or delete_messages. A retry of a stored post is still 200. Needs send_messages, and attach_files when attachmentIds is set; a reader without the one it needs gets 403, and anyone without read_messages 404, delegated managers and admins included.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Request:         postMessageBody{},
		RequestRequired: true,
		RequestDesc:     "The encrypted message",
		ResponseStatus:  201,
		Response:        Message{},
		Responses: []serverutil.ResponseSpec{
			{Status: 200, Description: "the caller already posted this clientMessageId or exactly this ciphertext; nothing new was stored", Body: Message{}},
		},
		Errors: []int{400, 401, 403, 404, 409, 413, 429, 500},
	},
	"PUT /chat/channels/{id}/read": {
		Summary:     "Mark a chat channel read up to a message",
		Description: "Moves the caller's read marker in the channel to messageId, the newest message they have read there, and returns where the marker stands with the unread count past it: the messages after it that someone else wrote and nobody deleted. The marker never moves backward: an id at or before it changes nothing and still answers 200 with the marker as it stands. A move publishes chat_read_marker_changed with {channelId, lastReadMessageId, unreadCount} to the caller's own sessions alone, so their other devices clear the count. Needs read_messages; anyone else gets 404, delegated managers and admins included.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Request:         markReadBody{},
		RequestRequired: true,
		RequestDesc:     "The newest message read",
		Response:        MarkReadResult{},
		Errors:          []int{400, 401, 404, 429, 500},
	},
	"GET /chat/presence": {
		Summary:     "List the online accounts the caller shares a chat with",
		Description: "Returns the ids of the accounts online now that share at least one channel or direct message with the caller, both holding read_messages there, for the first paint and to catch up after a reconnect: the socket has no replay. An account is online while it has a live /api/v1/events socket, and for a grace period of about 30 seconds after its last one closes. An anonymous channel shares nobody, and an admin who reads none of an account's channels does not see it. chat_presence_changed with {userId, online} reaches the same accounts when someone comes or goes. Nothing about presence is stored or logged.",
		Tags:        []string{"chat"},
		Response:    PresenceResult{},
		Errors:      []int{401, 500},
	},
	"POST /chat/channels/{id}/typing": {
		Summary:     "Say the caller is typing in a chat channel",
		Description: "Sends chat_typing with {channelId, userId} to the channel's other readers, the holders of read_messages, and to no one else. It is ephemeral: nothing is stored or logged, there is no body, and it carries nothing of what is typed. A client sends it every few seconds while its user types and readers let it lapse on their own. Needs send_messages; a reader without it gets 403, and anyone without read_messages 404, delegated managers and admins included.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		ResponseStatus: 204,
		Errors:         []int{401, 403, 404, 429, 500},
	},
	"GET /chat/rooms": {
		Summary:     "List the occupied voice rooms the caller may see",
		Description: "Returns the voice rooms (#5934) with someone in them, of the channels and direct messages the caller holds read_messages on, each with the account ids in it in the order they joined, for the first paint and to catch up after a reconnect: the events socket has no replay. available is false in multi-instance mode, where joining is refused and an app offers no rooms, unless QUARK_VOICE_SINGLE_SERVING says one instance serves at a time. An admin does not see the rooms of channels they do not read. chat_room_changed with {channelId, userIds} reaches a channel's readers when its room changes. Nothing about rooms is stored or logged, and a restart empties them.",
		Tags:        []string{"chat"},
		Response:    ListRoomsResult{},
		Errors:      []int{401, 500},
	},
	"GET /chat/rooms/signal/{path}": {
		Summary:        "Open a voice room's audio connection",
		Description:    "Where a LiveKit client connects with the url and token POST /chat/channels/{id}/room/join answered (#5935). It adds rtc or rtc/v1 to the url and upgrades to a WebSocket, or adds rtc/validate or rtc/v1/validate to ask why that failed; any other path is a 404. The LiveKit token goes in the Authorization header or as access_token. The caller's session goes in the session cookie, because the client drops the url's own query and needs the header for its token. 403 unless the token is unexpired, the caller's own, and for a join that is still in its room and may do what the token allows. The Quark passes the connection to a server only it can reach, without the caller's session or address.",
		Tags:           []string{"chat"},
		ResponseStatus: 101,
		ResponseDesc:   "Switching Protocols",
		Response:       "",
		Params: []serverutil.ParamSpec{
			{Name: "path", In: "path", Required: true, Description: "rtc, rtc/v1, rtc/validate or rtc/v1/validate"},
			{Name: "access_token", In: "query", Description: "The LiveKit token, from a browser, which can't set the header"},
		},
		Errors: []int{401, 403, 404, 409, 502},
	},
	"GET /chat/channels/{id}/room": {
		Summary:     "Get who is in a chat channel's voice room",
		Description: "Returns who is in the channel's or direct message's voice room (#5934), in the order they joined, each with the joinId and the sealed announcement their app joined with, which the Quark can't read. An empty room has no members. Needs read_messages; anyone else gets 404, delegated managers and admins included.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Response: Room{},
		Errors:   []int{401, 404, 500},
	},
	"POST /chat/channels/{id}/room/join": {
		Summary:     "Join a chat channel's voice room",
		Description: "Puts the caller in the channel's or direct message's voice room (#5934). joinId is 16 random bytes, new for each join, and announcement is sealed by the caller's app, at most 2 KiB. An account is in one room at a time: joining another, or from another device, removes it from the first. A join whose audio does not connect within 30 seconds is dropped. canTalk is whether the caller holds send_messages; without it they only listen. postMessage asks the app to post the message saying the caller is in voice: true only in a direct message whose room was empty, when rejoin is not set, and at most once in five minutes. url and token connect the app to the room's audio with a LiveKit client: url is a path on this Quark, and token opens this one room for this one join, for a minute, to listen and, when canTalk is true, to publish a microphone. The first join starts the audio server, so it takes a few seconds. Needs read_messages; anyone else gets 404, delegated managers and admins included. 409 in an anonymous channel, when GET /chat/rooms says rooms are not available, when the room is full, and when someone else in it has that joinId; with reason voice_unavailable when the audio server isn't installed or doesn't start; and with reason taken_out when rejoin is set and someone took the caller out of this room since their last join without it. Publishes chat_room_changed.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Request:         joinRoomBody{},
		RequestRequired: true,
		RequestDesc:     "The joinId, the sealed announcement, and whether the app is reconnecting",
		Response:        JoinRoomResult{},
		Errors:          []int{400, 401, 404, 409, 429, 500},
	},
	"POST /chat/channels/{id}/room/leave": {
		Summary:     "Leave a chat channel's voice room",
		Description: "Ends the caller's join named by joinId (#5934). Leaving a room the caller is not in, or naming a join that has already ended, changes nothing and still answers 204. Needs read_messages; anyone else gets 404, delegated managers and admins included. Publishes chat_room_changed when it removes the caller.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Request:         leaveRoomBody{},
		RequestRequired: true,
		RequestDesc:     "The join to end",
		ResponseStatus:  204,
		Errors:          []int{400, 401, 404, 500},
	},
	"POST /chat/channels/{id}/room/remove": {
		Summary:     "Take someone out of a chat channel's voice room",
		Description: "Ends the join joinId of the account userId, both as GET /chat/channels/{id}/room lists them, on whichever device it is (#6011). It is not a ban: they can join again at once, but their app can't by itself, because a join with rejoin set answers 409 with reason taken_out until they do. Naming a join that has already ended changes nothing and still answers 204, and a later join of theirs is left alone. Needs send_messages, in the room or not; 403 with read_messages alone, and anyone else gets 404, delegated managers and admins included. Shares the limit on joins. Publishes chat_room_changed when it removes someone.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Request:         removeFromRoomBody{},
		RequestRequired: true,
		RequestDesc:     "The account and its join to end",
		ResponseStatus:  204,
		Errors:          []int{400, 401, 403, 404, 429, 500},
	},
	"POST /chat/dms": {
		Summary:         "Open a direct message",
		Description:     "Opens the direct message (#2423) between the caller and the accounts named: the one these exact people already have, or a new one, which has no name, isn't listed to anyone outside it (admins included), and whose people never change. To add someone, open one with the bigger set. Each member holds the Member set. 1 to 15 other active accounts; repeats and the caller's own id are ignored. A new one publishes chat_channel_changed to its members. With fromChannelId, the caller is adding people to that direct message: they must be in it, and the set must keep everyone in it and add someone; a new one is then marked forked, so its members are told it started from an earlier conversation. Which one isn't stored.",
		Tags:            []string{"chat"},
		Request:         openDirectMessageBody{},
		RequestRequired: true,
		RequestDesc:     "The other accounts",
		ResponseDesc:    "the direct message these people already had",
		Response:        Channel{},
		Responses: []serverutil.ResponseSpec{
			{Status: 201, Description: "a new direct message", Body: Channel{}},
		},
		Errors: []int{400, 401, 404, 500},
	},
	"GET /chat/keys/me": {
		Summary:     "Get the caller's chat identity",
		Description: "Returns the caller's chat public keys and the private seeds wrapped on the client under the login password and, when present, the recovery phrase. Byte fields are base64. The Quark never opens them. 404 means the caller has no chat keys yet and the client should generate them.",
		Tags:        []string{"chat"},
		Response:    Keys{},
		Errors:      []int{401, 404, 500},
	},
	"PUT /chat/keys/me": {
		Summary:         "Create or replace the caller's chat identity",
		Description:     "Stores the caller's chat public keys (X25519 and Ed25519 of 32 bytes, X-Wing of 1216) and private seeds wrapped on the client (at most 512 bytes each), with 16-byte Argon2id salts and the client's kdfParams object. wrappedByPhrase and saltRp are both present or both absent. Byte fields are base64 and the body is at most 8 KiB. kemPublicKey may be left out only with the stored X25519 key, as an app from before #5244 sends it, and the stored X-Wing key is kept; otherwise it is required, and without it the request is refused with 400. Replaces any keys the caller had; a new identity drops the caller's channel key grants, which were sealed to the old X-Wing key, and asks members to refill them with chat_key_needed. Adding an X-Wing key to a row stored without one, with the same X25519 and Ed25519 keys, keeps them.",
		Tags:            []string{"chat"},
		Request:         Keys{},
		RequestRequired: true,
		RequestDesc:     "The caller's chat identity; createdAt and updatedAt are ignored",
		Response:        Keys{},
		Errors:          []int{400, 401, 500},
	},
	"GET /chat/keys/{userId}": {
		Summary:     "Get an account's public chat keys",
		Description: "Returns an active account's X25519 box, Ed25519 signing and, once published, X-Wing public keys, base64, and never its wrapped private seeds. Any signed-in account may ask. 404 means the account doesn't exist, isn't active, or has no chat keys yet.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "userId", In: "path", Type: "integer", Required: true, Description: "Account id"},
		},
		Response: PublicKeys{},
		Errors:   []int{401, 404, 500},
	},
	"DELETE /chat/messages/{id}": {
		Summary:     "Delete a chat message",
		Description: "Wipes the message's ciphertext, deletes the attachment files bound to it, and sets deletedAt, leaving a tombstone so paging stays contiguous, and tells the channel's readers with chat_message_deleted, and with chat_branch_changed when it was a reply in a side conversation. Allowed for the message's author or a holder of delete_messages, either of whom must hold read_messages now; another reader gets 403 and anyone without read_messages 404, delegated managers, demoted authors and admins included.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Message id"},
		},
		Response: Message{},
		Errors:   []int{401, 403, 404, 500},
	},
	"PUT /chat/messages/{id}": {
		Summary:     "Edit a chat message",
		Description: "Replaces the message's ciphertext with new base64 ciphertext the author's client encrypted under the channel key of keyVersion, sets editedAt, and sends the edited row, without its reactions, to the channel's readers as chat_message_edited. No earlier version is kept. Only the author may edit, and only while they hold read_messages; send_messages is not needed. Another reader gets 403, and anyone without read_messages 404, delegated managers, demoted authors and admins included. The ciphertext follows a post's rules: at most 16 KiB, and a nonce the channel already holds under keyVersion on another message is 409. A deleted message or a poll is 409.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Message id"},
		},
		Request:         editMessageBody{},
		RequestRequired: true,
		RequestDesc:     "The new encrypted message",
		Response:        Message{},
		Errors:          []int{400, 401, 403, 404, 409, 413, 429, 500},
	},
	"PUT /chat/messages/{id}/answer": {
		Summary:     "Answer a chat poll",
		Description: "Stores the caller's answer to a poll, base64 ciphertext of the answer padded to 4 KiB and encrypted under the channel key of keyVersion, so it is exactly 4136 bytes. When the poll allows changing an answer a second one replaces the first; otherwise it is 409. On a poll that names who answered, the stored row goes as chat_poll_answer_changed to the readers who may see it: everyone, or while a results-after-close poll is open only its author and the caller. An anonymous poll sends chat_poll_answers_changed with no answer instead, and while a results-after-close anonymous poll is open that note reaches the author on a delay. The returned answer of an anonymous poll has no timestamps and an id that does not follow arrival order. The Quark never sees the answer. Needs read_messages and add_reactions; a reader without add_reactions gets 403, and anyone without read_messages 404.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Poll message id"},
		},
		Request:         pollAnswerBody{},
		RequestRequired: true,
		RequestDesc:     "The encrypted answer",
		Response:        PollAnswer{},
		Errors:          []int{400, 401, 403, 404, 409, 500},
	},
	"GET /chat/messages/{id}/answers": {
		Summary:     "List the answers to a chat poll the caller may see",
		Description: "Returns the answers the caller may see, as ciphertext: oldest first, or by ciphertext when the poll is anonymous. An anonymous poll's answers carry no userId, createdAt or updatedAt, for the author too, and an id that does not follow arrival order; the caller's own is marked mine. While a results-after-close poll is open, anyone but its author gets only their own answer. Needs read_messages; anyone else gets 404.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Poll message id"},
		},
		Response: ListPollAnswersResult{},
		Errors:   []int{401, 404, 500},
	},
	"POST /chat/messages/{id}/close": {
		Summary:     "Close a chat poll",
		Description: "Stops the poll taking answers and tells the channel's readers with chat_poll_closed. Closing a closed poll returns it unchanged and announces nothing. Only the poll's author may close it, and only while they hold read_messages; anyone else who reads the channel gets 403, and anyone without read_messages 404.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Poll message id"},
		},
		Response: Poll{},
		Errors:   []int{401, 403, 404, 500},
	},
	"POST /chat/messages/{id}/reactions": {
		Summary:     "React to a chat message",
		Description: "Stores a reaction, base64 ciphertext the caller's client encrypted under the channel key of keyVersion, and sends the stored row to the channel's readers as chat_reaction_changed. The Quark never sees the emoji. Ciphertext is at most 256 bytes, and an account may hold at most 20 reactions on one message. Needs add_reactions; a reader without it gets 403, and anyone without read_messages 404, delegated managers and admins included.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Message id"},
		},
		Request:         reactionBody{},
		RequestRequired: true,
		RequestDesc:     "The encrypted reaction",
		ResponseStatus:  201,
		Response:        Reaction{},
		Errors:          []int{400, 401, 403, 404, 409, 500},
	},
	"PUT /chat/messages/{id}/read": {
		Summary:     "Mark a chat message's side conversation read up to a reply",
		Description: "Moves the caller's read marker in the side conversation of the message to messageId, the newest reply they have read there, and returns where the marker stands with rootId and the branch's unread count past it: the live replies after it that someone else wrote. As on PUT /chat/channels/{id}/read, the marker never moves backward, and a move publishes chat_read_marker_changed, with rootId and the branch's unreadCount, to the caller's own sessions alone. Needs read_messages on the message's channel; anyone else gets 404, delegated managers and admins included.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Root message id"},
		},
		Request:         markReadBody{},
		RequestRequired: true,
		RequestDesc:     "The newest reply read",
		Response:        MarkReadResult{},
		Errors:          []int{400, 401, 404, 429, 500},
	},
	"GET /chat/channels/{id}/pins": {
		Summary:     "List a chat channel's pinned messages",
		Description: "Returns the channel's live pinned messages (#5497), most recently pinned first, capped at 25: each with pinnedAt, pinnedBy, pinnedByName, and the sealed message as GET /chat/channels/{id}/messages serves it, plus pinnedMessageIds and maxPins. The Quark stores zero plaintext: each message's ciphertext stays sealed as its author's client wrote it, and the caller's device opens it under the channel key. Needs read_messages; anyone else gets 404, delegated managers and admins included. In an anonymous channel (#2949), pinnedBy and pinnedByName are the pinner's pseudonym and alias.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Response: ListPinsResult{},
		Errors:   []int{401, 404, 500},
	},
	"POST /chat/channels/{id}/pins": {
		Summary:     "Pin a chat message in its channel",
		Description: "Adds messageId to the channel's shared pin list (#5497), up to 25 live pins per channel, and returns the pinned entry. The Quark stores only which message, who pinned it, and when, never plaintext. Pinning an already-pinned message returns it unchanged and announces nothing. At 25 pins, pinning another message is refused with 409. Needs read_messages and one of send_messages, delete_messages or manage_channel; a read-only Viewer gets 403, and anyone without read_messages 404, admins included. Publishes chat_pins_changed to the channel's readers on a new pin.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Request:         pinMessageBody{},
		RequestRequired: true,
		RequestDesc:     "The message to pin",
		Response:        PinnedMessage{},
		Errors:          []int{400, 401, 403, 404, 409, 429, 500},
	},
	"DELETE /chat/channels/{id}/pins/{messageId}": {
		Summary:     "Unpin a chat message in its channel",
		Description: "Removes messageId from the channel's shared pin list (#5497), freeing a slot toward the 25-pin cap. Unpinning a message in the channel that is not pinned changes nothing and announces nothing. Needs read_messages and one of send_messages, delete_messages or manage_channel; a read-only Viewer gets 403, and anyone without read_messages 404, admins included. Publishes chat_pins_changed to the channel's readers when a pin was removed.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
			{Name: "messageId", In: "path", Type: "integer", Required: true, Description: "Message id"},
		},
		ResponseStatus: 204,
		Errors:         []int{401, 403, 404, 429, 500},
	},
	"GET /chat/channels/{id}/resources": {
		Summary:     "List a chat channel's standing resources",
		Description: "Returns the channel's standing resources (#5537), most recently attached first, capped at 25: each with id, channelId, addedBy, addedByName, keyVersion, ciphertext, nonce, optional signature and signingPubKey, and createdAt, plus maxResources. Each resource's reference and title stay encrypted on the client under keyVersion, so the Quark stores zero plaintext paths or titles, and Files or Photos checks the reader's access independently when opened. Needs read_messages; anyone else gets 404, delegated managers and non-member admins included. In an anonymous channel (#2949), addedBy and addedByName are the attacher's pseudonym and alias.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Response: ListResourcesResult{},
		Errors:   []int{401, 404, 500},
	},
	"POST /chat/channels/{id}/resources": {
		Summary:     "Attach a sealed standing resource to a chat channel",
		Description: "Stores a client-encrypted resource reference (base64 ciphertext of at most 8 KiB, 24-byte nonce, keyVersion, and optional 64-byte Ed25519 signature and signingPubKey) in the channel's standing resource list (#5537), up to 25 resources per channel, and returns the stored entry. The Quark stores zero plaintext paths or titles, and attaching an item never grants access to the underlying file or album. At 25 resources, attaching another is refused with 409. Needs read_messages and manage_channel (or an admin reading a non-DM channel); readers without manage_channel get 403, and anyone without read_messages 404, non-member admins and delegated managers included. Publishes chat_resources_changed to the channel's readers.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Request:         addResourceBody{},
		RequestRequired: true,
		RequestDesc:     "The encrypted resource reference",
		ResponseStatus:  201,
		Response:        ChannelResource{},
		Errors:          []int{400, 401, 403, 404, 409, 413, 429, 500},
	},
	"DELETE /chat/channels/{id}/resources/{resourceId}": {
		Summary:     "Remove a standing resource from a chat channel",
		Description: "Removes resourceId from the channel's standing resource list (#5537), freeing a slot toward the 25-resource cap without modifying or deleting any underlying file, folder, or album. Needs read_messages and manage_channel (or an admin reading a non-DM channel); readers without manage_channel get 403, and anyone without read_messages 404, non-member admins and delegated managers included. Publishes chat_resources_changed to the channel's readers.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
			{Name: "resourceId", In: "path", Type: "integer", Required: true, Description: "Resource id"},
		},
		ResponseStatus: 204,
		Errors:         []int{401, 403, 404, 429, 500},
	},
	"GET /chat/notices/settings": {
		Summary:     "Get household chat system notice settings",
		Description: "Returns whether local Quark system notices in chat (#3566, #5550) are enabled (false by default), the configured target channelId and channelName (defaulting to general; channelName is blank for a non-admin outside a private target channel), the per-category toggles (backup, updates, sharing, calendar), and canManage (true for admins).",
		Tags:        []string{"chat"},
		Response:    SystemNoticeSettings{},
		Errors:      []int{401, 403, 500},
	},
	"PUT /chat/notices/settings": {
		Summary:         "Update household chat system notice settings",
		Description:     "Updates whether local Quark system notices in chat (#3566, #5550) are enabled, which named non-anonymous channel receives them, and which categories (backup, updates, sharing, calendar) post notices. Admin only (403 for non-admins). Direct messages, anonymous channels, and nonexistent channel ids are refused with 400.",
		Tags:            []string{"chat"},
		Request:         updateNoticeSettingsBody{},
		RequestRequired: true,
		RequestDesc:     "Household system notice settings",
		Response:        SystemNoticeSettings{},
		Errors:          []int{400, 401, 403, 429, 500},
	},
	"GET /chat/channels/{id}/notices": {
		Summary:     "List a chat channel's local system notices",
		Description: "Pages local system notices (#3566, #5550) posted by the Quark itself to the channel, newest first (50 by default, capped at 100). System notices live outside chat_messages, never use a channel key, have no external or webhook ingress, and are always returned with encrypted: false so clients label them distinctly from end-to-end encrypted member messages. Needs read_messages on the channel (404 otherwise, non-member admins and delegated managers included; 400 on direct messages).",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
			{Name: "before", In: "query", Type: "integer", Description: "Page from notices older than this notice id"},
			{Name: "limit", In: "query", Type: "integer", Description: "At most this many, 50 by default, capped at 100"},
		},
		Response: ListSystemNoticesResult{},
		Errors:   []int{400, 401, 403, 404, 500},
	},
	"PUT /chat/messages/{id}/saved": {
		Summary:     "Save a chat message to the caller's private list",
		Description: "Adds the message to the caller's saved list (#3562), a list only the caller's own requests read: no route reads another account's, admins included. The Quark stores which message, not its text: the list serves the ciphertext as the channel holds it, for the caller's device to open. Saving one already saved changes nothing. Needs read_messages on the message's channel, and the message must be live and within the history the caller is served there; anything else gets 404, delegated managers and admins included. A change publishes chat_saved_changed with {messageId, channelId, saved} to the caller's own sessions alone.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Message id"},
		},
		ResponseStatus: 204,
		Errors:         []int{401, 404, 429, 500},
	},
	"DELETE /chat/messages/{id}/saved": {
		Summary:     "Take a chat message off the caller's saved list",
		Description: "Removes the message from the caller's saved list (#3562). It touches only the caller's own list, so it needs no access to the channel, and removing one that is not there changes nothing. A change publishes chat_saved_changed with {messageId, saved: false} to the caller's own sessions alone.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Message id"},
		},
		ResponseStatus: 204,
		Errors:         []int{401, 404, 429, 500},
	},
	"GET /chat/saved": {
		Summary:     "Page the caller's saved chat messages",
		Description: "Returns the caller's saved list (#3562), most recently saved first: each save's id and time, and the message as GET /chat/channels/{id}/messages gives it, without reactions, poll or side conversation. The ciphertext is the channel's; the caller's device opens it. A message deleted for everyone has left the list, and one in a channel where the caller no longer holds read_messages, or sealed before the history the caller is served there, is left out; an account removed from a channel loses its saves there. nextBefore, present on a full page, is the before of the next; a page can hold fewer than limit and still have one. The list is the caller's alone: no route reads another account's, admins included.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "before", In: "query", Type: "integer", Description: "Page from the saves older than this save id"},
			{Name: "limit", In: "query", Type: "integer", Description: "At most this many, 50 by default, capped at 200"},
		},
		Response: ListSavedResult{},
		Errors:   []int{401, 500},
	},
	"GET /chat/messages/{id}/replies": {
		Summary:     "Page the encrypted replies in a chat message's side conversation",
		Description: "Returns the replies posted with this message as their rootId, oldest first, each with its reactions. before, after and limit work as they do on GET /chat/channels/{id}/messages. Deleted replies come back as tombstones. A message no one replied to, a deleted one among them, has an empty page. Needs read_messages on the message's channel; anyone else gets 404, delegated managers and admins included.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Root message id"},
			{Name: "before", In: "query", Type: "integer", Description: "Page backward from this message id"},
			{Name: "after", In: "query", Type: "integer", Description: "Page forward from this message id"},
			{Name: "limit", In: "query", Type: "integer", Description: "At most this many, 50 by default, capped at 200"},
		},
		Response: ListMessagesResult{},
		Errors:   []int{401, 404, 500},
	},
	"DELETE /chat/reactions/{id}": {
		Summary:     "Remove a reaction from a chat message",
		Description: "Deletes the reaction and tells the channel's readers with a chat_reaction_changed that carries no reaction. Removing your own needs add_reactions, and removing someone else's manage_reactions; either way the caller must hold read_messages now, and anyone without it gets 404, delegated managers and admins included.",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Reaction id"},
		},
		Response: Reaction{},
		Errors:   []int{401, 403, 404, 500},
	},
	"GET /chat/admin/overview": {
		Summary:     "Get the household chat admin overview",
		Description: "Returns metadata, aggregate storage, and key-grant health for every named chat channel (#3555, #5552), household summary totals across named channels, and active household accounts with their direct non-default channel counts. Admins only (403 otherwise). Never returns message text, direct messages, or private read markers.",
		Tags:        []string{"chat"},
		Response:    AdminOverviewResult{},
		Errors:      []int{401, 403, 500},
	},
	"GET /chat/admin/events": {
		Summary:     "List recent household chat channel events",
		Description: "Pages membership, key, and auto-delete metadata events across named chat channels (#3555, #5552), newest first, bounded by a 90-day retention window. Unsigned events report verified: false, and events in anonymous channels omit actor identity. Direct messages are excluded. Admins only (403 otherwise).",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "before", In: "query", Type: "integer", Description: "Page events older than this event id"},
			{Name: "limit", In: "query", Type: "integer", Description: "At most this many events, 50 by default, capped at 200"},
		},
		Response: ListAdminEventsResult{},
		Errors:   []int{401, 403, 500},
	},
	"POST /chat/admin/channels/{id}/transfer-ownership": {
		Summary:     "Transfer or assign ownership of a named chat channel",
		Description: "Grants full Owner permissions on named channel id to an active household account (#3555, #5552), recording a visible member_set channel event so the change is never silent, and publishes chat_channel_changed. Direct messages and missing channels are refused. Admins only (403 otherwise).",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Channel id"},
		},
		Request:         transferChannelOwnershipBody{},
		RequestRequired: true,
		RequestDesc:     "The active account receiving full Owner permissions",
		Response:        TransferChannelOwnershipResult{},
		Errors:          []int{400, 401, 403, 404, 500},
	},
	"POST /chat/admin/users/{userId}/remove-from-channels": {
		Summary:     "Remove an account from all non-default named chat channels",
		Description: "Removes userId's direct membership rows, key grants, and history join points across every non-default named channel (#3555, #5552), recording visible member_removed events and publishing chat_channel_changed. Refuses with 409 Conflict when removal would leave any channel without an active manage_channel holder unless transferOwnershipToUserId names another active account to receive Owner permissions there first. Admins only (403 otherwise).",
		Tags:        []string{"chat"},
		Params: []serverutil.ParamSpec{
			{Name: "userId", In: "path", Type: "integer", Required: true, Description: "Account id"},
		},
		Request:         removeUserFromChannelsBody{},
		RequestRequired: false,
		RequestDesc:     "Optional active account id to receive ownership on channels where userId is the sole owner",
		Response:        RemoveUserFromChannelsResult{},
		Errors:          []int{400, 401, 403, 404, 409, 500},
	},
}

// errTooManyRequests is a rate-limited chat write's error, written for the
// app to show like chatutil's sentinels.
var errTooManyRequests = errors.New("you're sending these too quickly; wait a moment and try again")

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/chat/admin/overview", r.getAdminOverview),
		serverutil.ApiRoute("GET", "/chat/admin/events", r.listAdminEvents),
		serverutil.ApiRoute("POST", "/chat/admin/channels/:id/transfer-ownership", r.transferChannelOwnership),
		serverutil.ApiRoute("POST", "/chat/admin/users/:userId/remove-from-channels", r.removeUserFromChannels),
		serverutil.ApiRoute("GET", "/chat/areas", r.listAreas),
		serverutil.ApiRoute("POST", "/chat/areas", r.createArea),
		serverutil.ApiRoute("PUT", "/chat/areas/order", r.reorderAreas),
		serverutil.ApiRoute("PATCH", "/chat/areas/:areaId", r.renameArea),
		serverutil.ApiRoute("DELETE", "/chat/areas/:areaId", r.deleteArea),
		serverutil.ApiRoute("GET", "/chat/channels", r.listChannels),
		serverutil.ApiRoute("POST", "/chat/channels", r.createChannel),
		serverutil.ApiRoute("POST", "/chat/dms", r.openDirectMessage),
		serverutil.ApiRoute("PATCH", "/chat/channels/:id", r.updateChannel),
		serverutil.ApiRoute("DELETE", "/chat/channels/:id", r.deleteChannel),
		serverutil.ApiRoute("PUT", "/chat/channels/:id/retention", r.setRetention),
		serverutil.ApiRoute("GET", "/chat/channels/:id/members", r.listMembers),
		serverutil.ApiRoute("PUT", "/chat/channels/:id/members", r.setMember),
		serverutil.ApiRoute("PUT", "/chat/channels/:id/members/alias", r.setMemberAlias),
		serverutil.ApiRoute("DELETE", "/chat/channels/:id/members", r.removeMember),
		serverutil.ApiRoute("GET", "/chat/keys/me", r.getMyKeys),
		serverutil.ApiRoute("PUT", "/chat/keys/me", r.putMyKeys),
		serverutil.ApiRoute("GET", "/chat/keys/:userId", r.getUserKeys),
		serverutil.ApiRoute("GET", "/chat/channels/:id/keys", r.getChannelKeys),
		serverutil.ApiRoute("PUT", "/chat/channels/:id/keys/me", r.putMyChannelKeys),
		serverutil.ApiRoute("POST", "/chat/channels/:id/keys", r.createKeyVersion),
		serverutil.ApiRoute("POST", "/chat/channels/:id/keys/regenerate", r.regenerateKeyVersion),
		serverutil.ApiRoute("GET", "/chat/channels/:id/keys/pending", r.listPendingGrants),
		serverutil.ApiRoute("POST", "/chat/channels/:id/keys/grants", r.uploadGrants),
		serverutil.ApiRoute("DELETE", "/chat/channels/:id/keys/grants/:version", r.deleteKeyGrant),
		serverutil.ApiRoute("GET", "/chat/channels/:id/events", r.listChannelEvents),
		serverutil.ApiRoute("PUT", "/chat/channels/:id/events/:eventId/signature", r.signChannelEvent),
		serverutil.ApiRoute("POST", "/chat/channels/:id/messages", r.postMessage),
		serverutil.ApiRoute("PUT", "/chat/channels/:id/attachments/:attachmentId", r.putAttachment),
		serverutil.ApiRoute("GET", "/chat/channels/:id/attachments/:attachmentId", r.getAttachment),
		serverutil.ApiRoute("GET", "/chat/channels/:id/messages", r.listMessages),
		serverutil.ApiRoute("GET", "/chat/messages/:id/replies", r.listReplies),
		serverutil.ApiRoute("GET", "/chat/channels/:id/branches", r.listBranches),
		serverutil.ApiRoute("PUT", "/chat/messages/:id", r.editMessage),
		serverutil.ApiRoute("DELETE", "/chat/messages/:id", r.deleteMessage),
		serverutil.ApiRoute("PUT", "/chat/channels/:id/read", r.markRead),
		serverutil.ApiRoute("PUT", "/chat/messages/:id/read", r.markBranchRead),
		serverutil.ApiRoute("PUT", "/chat/messages/:id/saved", r.saveMessage),
		serverutil.ApiRoute("DELETE", "/chat/messages/:id/saved", r.saveMessage),
		serverutil.ApiRoute("GET", "/chat/saved", r.listSaved),
		serverutil.ApiRoute("GET", "/chat/channels/:id/pins", r.listPins),
		serverutil.ApiRoute("POST", "/chat/channels/:id/pins", r.pinMessage),
		serverutil.ApiRoute("DELETE", "/chat/channels/:id/pins/:messageId", r.unpinMessage),
		serverutil.ApiRoute("GET", "/chat/channels/:id/resources", r.listResources),
		serverutil.ApiRoute("POST", "/chat/channels/:id/resources", r.addResource),
		serverutil.ApiRoute("DELETE", "/chat/channels/:id/resources/:resourceId", r.removeResource),
		serverutil.ApiRoute("GET", "/chat/notices/settings", r.getNoticeSettings),
		serverutil.ApiRoute("PUT", "/chat/notices/settings", r.putNoticeSettings),
		serverutil.ApiRoute("GET", "/chat/channels/:id/notices", r.listNotices),
		serverutil.ApiRoute("POST", "/chat/channels/:id/typing", r.postTyping),
		serverutil.ApiRoute("GET", "/chat/presence", r.getPresence),
		serverutil.ApiRoute("GET", "/chat/rooms", r.listRooms),
		serverutil.ApiRoute("GET", "/chat/rooms/signal/*path", r.signalRoom),
		serverutil.ApiRoute("GET", "/chat/channels/:id/room", r.getRoom),
		serverutil.ApiRoute("POST", "/chat/channels/:id/room/join", r.joinRoom),
		serverutil.ApiRoute("POST", "/chat/channels/:id/room/leave", r.leaveRoom),
		serverutil.ApiRoute("POST", "/chat/channels/:id/room/remove", r.removeFromRoom),
		serverutil.ApiRoute("PUT", "/chat/channels/:id/label", r.setLabel),
		serverutil.ApiRoute("DELETE", "/chat/channels/:id/labels/:userId", r.clearLabel),
		serverutil.ApiRoute("GET", "/chat/nicknames", r.listNicknames),
		serverutil.ApiRoute("PUT", "/chat/nickname", r.setNickname),
		serverutil.ApiRoute("DELETE", "/chat/nicknames/:userId", r.clearNickname),
		serverutil.ApiRoute("GET", "/chat/emoji", r.listEmoji),
		serverutil.ApiRoute("GET", "/chat/emoji/:name", r.getEmoji, serverutil.WithQueryToken()),
		serverutil.ApiRoute("PUT", "/chat/emoji/:name", r.putEmoji, serverutil.WithQueryToken()),
		serverutil.ApiRoute("DELETE", "/chat/emoji/:name", r.deleteEmoji, serverutil.WithQueryToken()),
		serverutil.ApiRoute("POST", "/chat/messages/:id/reactions", r.addReaction),
		serverutil.ApiRoute("DELETE", "/chat/reactions/:id", r.deleteReaction),
		serverutil.ApiRoute("PUT", "/chat/messages/:id/answer", r.answerPoll),
		serverutil.ApiRoute("GET", "/chat/messages/:id/answers", r.listPollAnswers),
		serverutil.ApiRoute("POST", "/chat/messages/:id/close", r.closePoll),
	}, routeOps)
}

// createAreaBody names a new household area (#3560).
type createAreaBody struct {
	Name string `json:"name"`
}

// transferChannelOwnershipBody names the active account receiving Owner
// permissions on a named channel (#3555, #5552).
type transferChannelOwnershipBody struct {
	UserID int64 `json:"userId"`
}

// removeUserFromChannelsBody optionally names the active account receiving
// Owner permissions on any channel where the removed user was the sole owner (#5552).
type removeUserFromChannelsBody struct {
	TransferOwnershipToUserID *int64 `json:"transferOwnershipToUserId,omitempty"`
}

// renameAreaBody renames an existing household area (#3560).
type renameAreaBody struct {
	Name string `json:"name"`
}

// reorderAreasBody lists every household area id in its new display order (#3560).
type reorderAreasBody struct {
	AreaIDs []int64 `json:"areaIds"`
}

// createChannelBody names a new channel. Anonymous makes it an anonymous
// channel (#2949), which it stays.
type createChannelBody struct {
	Name         string `json:"name"`
	Topic        string `json:"topic"`
	Anonymous    bool   `json:"anonymous,omitempty"`
	AreaID       *int64 `json:"areaId,omitempty"`
	AreaPosition *int32 `json:"areaPosition,omitempty" minimum:"0"`
}

// openDirectMessageBody names the other accounts in a direct message.
type openDirectMessageBody struct {
	UserIDs []int64 `json:"userIds"`
	// FromChannelID is the direct message the caller is adding people to,
	// which marks a new one as forked from it.
	FromChannelID int64 `json:"fromChannelId,omitempty"`
}

// updateChannelBody changes a channel's name, topic, slow mode, history
// setting, or any of them. A field left out is unchanged.
type updateChannelBody struct {
	Name  *string `json:"name,omitempty"`
	Topic *string `json:"topic,omitempty"`
	// SlowModeSeconds is how long each member waits between two posts, 0 to
	// 21600; 0 turns slow mode off (#4434).
	SlowModeSeconds *int64 `json:"slowModeSeconds,omitempty" minimum:"0" maximum:"21600"`
	// HideHistory, when true, gives a member who joins from now on only the
	// messages sent from when they joined (#4426); false gives them the
	// whole history again.
	HideHistory *bool `json:"hideHistory,omitempty"`
	// AreaID moves the channel into that household area (#3560); 0 or clearArea
	// moves it back to ungrouped.
	AreaID       *int64 `json:"areaId,omitempty"`
	ClearArea    bool   `json:"clearArea,omitempty"`
	AreaPosition *int32 `json:"areaPosition,omitempty" minimum:"0"`
}

// setRetentionBody sets how many days a channel keeps its messages (#4361).
type setRetentionBody struct {
	// Days is 1 to 3650, or 0 to keep messages forever.
	Days int64 `json:"days" minimum:"0" maximum:"3650"`
}

// setMemberBody gives one account or group a set of permissions on a
// channel. Exactly one of userId and groupId is set.
type setMemberBody struct {
	UserID  int64 `json:"userId,omitempty"`
	GroupID int64 `json:"groupId,omitempty"`
	// Permissions is the whole set the row carries, by name.
	Permissions []string `json:"permissions" enum:"read_messages,send_messages,add_reactions,delete_messages,manage_channel,manage_members,manage_reactions,attach_files,mention_everyone"`
}

// setMemberAliasBody renames one account's pseudonym in an anonymous
// channel. userId is the account's id or its pseudonym.
type setMemberAliasBody struct {
	UserID int64  `json:"userId"`
	Alias  string `json:"alias"`
}

// setNicknameBody is the caller's new nickname, blank for none.
type setNicknameBody struct {
	Nickname string `json:"nickname"`
}

// setLabelBody is the caller's new label in one chat, blank for none.
type setLabelBody struct {
	Label string `json:"label"`
}

// putMyChannelKeysBody is the public keys the caller's app derived for one
// anonymous channel. Byte fields are base64.
type putMyChannelKeysBody struct {
	BoxPublicKey  []byte `json:"boxPublicKey"`
	SignPublicKey []byte `json:"signPublicKey"`
	KemPublicKey  []byte `json:"kemPublicKey"`
}

// removeMemberBody removes one account's or group's row from a channel.
// Exactly one of userId and groupId is set.
type removeMemberBody struct {
	UserID  int64 `json:"userId,omitempty"`
	GroupID int64 `json:"groupId,omitempty"`
}

// createKeyVersionBody is the next key version and the caller's grant of it.
// Byte fields are base64.
type createKeyVersionBody struct {
	Version   int64  `json:"version"`
	SealedKey []byte `json:"sealedKey"`
	Signature []byte `json:"signature"`
}

// uploadGrantsBody is grants the caller sealed and signed.
type uploadGrantsBody struct {
	Grants []GrantUpload `json:"grants"`
}

// signEventBody is the caller's signature over an event, base64.
type signEventBody struct {
	Signature []byte `json:"signature"`
}

// postMessageBody is a message the caller's client encrypted. Ciphertext is
// base64 nonce || XChaCha20-Poly1305 output. ClientMessageID is optional, the
// client's own id for this send, kept the same across its retries (#3531).
// Poll, when set, makes the message a poll with those settings (#3893).
// AttachmentIDs names ciphertext already uploaded to the channel, bound to
// this message. RootID, when set, posts it as a reply in that channel
// message's side conversation (#4345).
type postMessageBody struct {
	Ciphertext      []byte        `json:"ciphertext"`
	KeyVersion      int64         `json:"keyVersion"`
	ClientMessageID string        `json:"clientMessageId,omitempty"`
	AttachmentIDs   []string      `json:"attachmentIds,omitempty"`
	RootID          int64         `json:"rootId,omitempty"`
	Poll            *PollSettings `json:"poll,omitempty"`
}

// editMessageBody is the new ciphertext of a message, encrypted by its
// author's client. Ciphertext is base64 nonce || XChaCha20-Poly1305 output.
type editMessageBody struct {
	Ciphertext []byte `json:"ciphertext"`
	KeyVersion int64  `json:"keyVersion"`
}

// markReadBody names the newest message the caller has read in a channel.
type markReadBody struct {
	MessageID int64 `json:"messageId"`
}

// pinMessageBody names the message to pin in a channel (#5497).
type pinMessageBody struct {
	MessageID int64 `json:"messageId"`
}

// addResourceBody is a standing resource reference encrypted by the caller's
// client under a channel key version (#5537). Byte fields are base64.
type addResourceBody struct {
	KeyVersion    int64  `json:"keyVersion"`
	Ciphertext    []byte `json:"ciphertext"`
	Nonce         []byte `json:"nonce"`
	Signature     []byte `json:"signature,omitempty"`
	SigningPubKey []byte `json:"signingPubKey,omitempty"`
}

// updateNoticeSettingsBody configures local Quark system notices in chat (#5550).
type updateNoticeSettingsBody struct {
	Enabled    bool                    `json:"enabled"`
	ChannelID  int64                   `json:"channelId"`
	Categories *SystemNoticeCategories `json:"categories,omitempty"`
}

// pollAnswerBody is a poll answer the caller's client padded to 4 KiB and
// encrypted. Ciphertext is base64 nonce || XChaCha20-Poly1305 output.
type pollAnswerBody struct {
	Ciphertext []byte `json:"ciphertext"`
	KeyVersion int64  `json:"keyVersion"`
}

// reactionBody is a reaction the caller's client encrypted. Ciphertext is
// base64 nonce || XChaCha20-Poly1305 output.
type reactionBody struct {
	Ciphertext []byte `json:"ciphertext"`
	KeyVersion int64  `json:"keyVersion"`
}

// rateLimited is a 429 once the caller has spent its budget for route on
// the chat limiter, and nil otherwise (#2485). Each route has its own bucket.
func (r *router) rateLimited(principal accessutil.Principal, route string) *serverutil.Response {
	if r.deps.ChatRateLimiter.Allow(strconv.FormatInt(principal.UserID, 10) + " " + route) {
		return nil
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusTooManyRequests).WithError(errTooManyRequests)
}

// retryAfter is a Retry-After header's whole seconds for wait, at least 1.
func retryAfter(wait time.Duration) string {
	return strconv.FormatInt(max(1, int64(math.Ceil(wait.Seconds()))), 10)
}

// bindPostMessage reads a post. The poll object, when set, rejects a field of
// the wrong type or one the Quark does not know, as chatutil.ErrMalformedPoll
// (#3944). The rest of the body keeps the usual decoding: an unknown field
// there is ignored, and any other malformed body is the decoder's error.
func bindPostMessage(r io.Reader, body *postMessageBody) error {
	dec := json.NewDecoder(r)
	var raw struct {
		Ciphertext      []byte          `json:"ciphertext"`
		KeyVersion      int64           `json:"keyVersion"`
		ClientMessageID string          `json:"clientMessageId"`
		AttachmentIDs   []string        `json:"attachmentIds"`
		RootID          int64           `json:"rootId"`
		Poll            json.RawMessage `json:"poll"`
	}
	if err := dec.Decode(&raw); err != nil {
		return err
	}
	if _, err := dec.Token(); !errors.Is(err, io.EOF) {
		if err == nil {
			return errors.New("more than one JSON value")
		}
		return err
	}
	body.Ciphertext = raw.Ciphertext
	body.KeyVersion = raw.KeyVersion
	body.ClientMessageID = raw.ClientMessageID
	body.AttachmentIDs = raw.AttachmentIDs
	body.RootID = raw.RootID
	pollJSON := bytes.TrimSpace(raw.Poll)
	if len(pollJSON) == 0 || bytes.Equal(pollJSON, []byte("null")) {
		return nil
	}
	pollDec := json.NewDecoder(bytes.NewReader(pollJSON))
	pollDec.DisallowUnknownFields()
	var poll PollSettings
	if err := pollDec.Decode(&poll); err != nil {
		return ErrMalformedPoll
	}
	body.Poll = &poll
	return nil
}

// channelID reads the :id path parameter. One that isn't a positive integer
// names no channel.
func channelID(c *gin.Context) (int64, *serverutil.Response) {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		return 0, serverutil.NotFound(ErrChannelNotFound)
	}
	return id, nil
}

// messageID reads the :id path parameter of a message route. One that isn't
// a positive integer names no message.
func messageID(c *gin.Context) (int64, *serverutil.Response) {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		return 0, serverutil.NotFound(ErrMessageNotFound)
	}
	return id, nil
}

// chatError delegates typed domain HTTP errors to serverutil.ErrorResponse.
// Anything else is logged and answered with a generic 500, because its text
// can carry host paths (#4050).
func chatError(err error) *serverutil.Response {
	if serverutil.HTTPStatusOf(err) != 0 {
		return serverutil.ErrorResponse(err)
	}
	log.Printf("[chat] %v", err)
	return serverutil.InternalServerError(errors.New("internal server error"))
}
